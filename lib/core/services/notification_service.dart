/// إشعارات عهدة:
/// - FCM (firebase_messaging) لو Firebase مهيأ + تسجيل التوكن
///   عبر RPC `register_device_token` في Supabase.
/// - إشعارات محلية (flutter_local_notifications) لقنوات Android
///   بأصوات مميزة واهتزاز لكل نوع: توصيل/عهدة/تقفل/مخزون/مزامنة.
/// - foreground: إشعار محلي؛ tap يفتح الشاشة الصحيحة عبر callback.
/// - فشل/رفض مزامنة: إشعار محلي على قناة sync.
/// google-services.json مضمّن لمشروع ohda-6957d وحزمة com.badawy.ohda.
library;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../constants/app_constants.dart';
import 'crash_reporting.dart';

/// وجهة فتح عند الضغط على إشعار.
class NotificationTarget {
  final String type; // delivery|custody|closing|stock|sync|...
  final String? entityId;
  const NotificationTarget(this.type, {this.entityId});

  String toPayload() => jsonEncode({'type': type, 'entity_id': entityId});

  factory NotificationTarget.fromData(Map<String, dynamic> data) {
    final entity = data['entity_id'] ??
        data['delivery_id'] ??
        data['order_id'] ??
        data['closing_id'] ??
        data['id'];
    return NotificationTarget(data['type']?.toString() ?? 'sync',
        entityId: entity?.toString());
  }
  static NotificationTarget? fromPayload(String? payload) {
    if (payload == null || payload.isEmpty) return null;
    try {
      final j = Map<String, dynamic>.from(jsonDecode(payload) as Map);
      return NotificationTarget(j['type']?.toString() ?? 'sync',
          entityId: j['entity_id']?.toString());
    } catch (_) {
      return NotificationTarget(payload);
    }
  }
}

typedef DeviceTokenRegistrar = Future<void> Function(String token);
typedef NotificationTapHandler = void Function(NotificationTarget target);

@pragma('vm:entry-point')
Future<void> ohdaFcmBackgroundHandler(RemoteMessage message) async {
  // isolate الخلفية مستقل، فلازم Firebase يتهيأ هنا قبل أي استخدام.
  try {
    await Firebase.initializeApp();
  } catch (_) {
    // لو مهيأ أصلًا أو غير متاح، لا نكسر معالجة الرسالة.
  }
  Crash.breadcrumb('fcm_background',
      data: {'type': message.data['type']?.toString() ?? 'unknown'});
  // notification payload يعرضه النظام على القناة/الصوت المرسلين من السيرفر.
  // data-only فقط نعرضه محليًا هنا عشان ما يحصلش إشعار مكرر.
  if (message.notification == null &&
      (message.data['title'] != null || message.data['body'] != null)) {
    final target = NotificationTarget.fromData(message.data);
    await NotificationService.instance.showLocal(
      type: target.type,
      title: message.data['title']?.toString() ?? 'عهدة',
      body: message.data['body']?.toString() ?? '',
      entityId: target.entityId,
    );
  }
}

class NotificationService {
  NotificationService._();
  static final instance = NotificationService._();

  final _local = FlutterLocalNotificationsPlugin();
  bool _localReady = false;
  bool _fcmReady = false;
  String? _token;
  NotificationTapHandler? onTap;
  DeviceTokenRegistrar? _registrar;
  NotificationTarget? pendingTarget; // ضغطة قبل ما الواجهة تجهز

  bool get fcmReady => _fcmReady;
  String? get token => _token;

  static const _channelSpecs =
      <String, ({String name, String sound, List<int> vibration})>{
    NotificationChannels.delivery: (
      name: 'طلبات التوصيل',
      sound: 'ohda_delivery',
      vibration: [0, 250, 120, 250]
    ),
    NotificationChannels.custody: (
      name: 'العهدة والتحميل',
      sound: 'ohda_custody',
      vibration: [0, 180, 100, 180, 100, 320]
    ),
    NotificationChannels.closing: (
      name: 'تقفل اليوم',
      sound: 'ohda_closing',
      vibration: [0, 400, 150, 400]
    ),
    NotificationChannels.stock: (
      name: 'تنبيهات المخزون',
      sound: 'ohda_stock',
      vibration: [0, 120, 80, 120, 80, 120]
    ),
    NotificationChannels.sync: (
      name: 'المزامنة',
      sound: 'ohda_sync',
      vibration: [0, 150, 100, 150]
    ),
  };

  Future<void> init({required bool firebaseReady}) async {
    await _initLocal();
    if (firebaseReady && !kIsWeb) {
      try {
        FirebaseMessaging.onBackgroundMessage(ohdaFcmBackgroundHandler);
        await FirebaseMessaging.instance.setAutoInitEnabled(true);
        await FirebaseMessaging.instance
            .setForegroundNotificationPresentationOptions(
          alert: true,
          badge: true,
          sound: true,
        );
        final settings = await FirebaseMessaging.instance
            .requestPermission(alert: true, badge: true, sound: true);
        Crash.breadcrumb('fcm_permission',
            data: {'status': settings.authorizationStatus.name});
        // ignore: deprecated_member_use
        _token = await FirebaseMessaging.instance.getToken();
        _fcmReady = _token != null;
        // ignore: deprecated_member_use
        FirebaseMessaging.instance.onTokenRefresh.listen((t) {
          _token = t;
          unawaited(_register());
        });
        FirebaseMessaging.onMessage.listen(_onForeground);
        FirebaseMessaging.onMessageOpenedApp
            .listen((m) => _handleTap(NotificationTarget.fromData(m.data)));
        final initial = await FirebaseMessaging.instance.getInitialMessage();
        if (initial != null) {
          _handleTap(NotificationTarget.fromData(initial.data));
        }
        await _register();
      } catch (e, st) {
        _fcmReady = false;
        await Crash.recordError(e, st, reason: 'fcm_init');
      }
    }
  }

  /// طلب الإذن صراحة + إعادة جلب التوكن وتسجيله. يُنادى بعد الدخول
  /// ومن زر التجربة في «المزيد» — الإذن المرفوض مرة ما يفضلش صامت.
  Future<bool> ensurePermissionAndRegister() async {
    await _initLocal();
    if (kIsWeb) return false;
    try {
      final settings = await FirebaseMessaging.instance
          .requestPermission(alert: true, badge: true, sound: true);
      final android = _local.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final localGranted = await android?.requestNotificationsPermission();
      // ignore: deprecated_member_use
      _token = await FirebaseMessaging.instance.getToken();
      _fcmReady = _token != null;
      await _register();
      return _token != null &&
          (settings.authorizationStatus == AuthorizationStatus.authorized ||
              settings.authorizationStatus == AuthorizationStatus.provisional ||
              localGranted == true);
    } catch (e, st) {
      await Crash.recordError(e, st, reason: 'fcm_ensure_permission');
      return false;
    }
  }

  /// ربط تسجيل التوكن (RPC register_device_token) بعد تسجيل الدخول.
  void setRegistrar(DeviceTokenRegistrar registrar) {
    _registrar = registrar;
    unawaited(_register());
  }

  bool get hasRegistrar => _registrar != null;

  /// فك ربط التوكن عند الخروج/انتهاء الجلسة/تبديل الحساب: تجديد
  /// التوكن وانت بره الحساب كان بيبعت RPC من غير جلسة فيترفض،
  /// وضغطة إشعار معلّقة من الحساب اللي قبله كانت ممكن تفتح تحت
  /// الحساب اللي بعده على نفس الجهاز.
  void clearRegistrar() {
    _registrar = null;
    pendingTarget = null;
  }

  Future<void> _register() async {
    final token = _token;
    final registrar = _registrar;
    if (token == null || registrar == null) return;
    try {
      await registrar(token);
      Crash.breadcrumb('device_token_registered');
    } catch (e, st) {
      // RPC لسه مش موجود/رفض — ظاهر في breadcrumb، لا يكسر التطبيق
      await Crash.recordError(e, st, reason: 'register_device_token');
    }
  }

  Future<void> _initLocal() async {
    if (_localReady || kIsWeb) return;
    try {
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      await _local.initialize(
        settings: const InitializationSettings(android: androidInit),
        onDidReceiveNotificationResponse: (response) {
          final target = NotificationTarget.fromPayload(response.payload);
          if (target != null) _handleTap(target);
        },
      );
      final android = _local.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.requestNotificationsPermission();
      for (final entry in _channelSpecs.entries) {
        await android?.createNotificationChannel(AndroidNotificationChannel(
          entry.key,
          entry.value.name,
          description: 'إشعارات عهدة — ${entry.value.name}',
          importance: Importance.high,
          playSound: true,
          sound: RawResourceAndroidNotificationSound(entry.value.sound),
          enableVibration: true,
          vibrationPattern: Int64List.fromList(entry.value.vibration),
        ));
      }
      final launch = await _local.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true) {
        final target = NotificationTarget.fromPayload(
            launch!.notificationResponse?.payload);
        if (target != null) pendingTarget = target;
      }
      _localReady = true;
    } catch (e, st) {
      await Crash.recordError(e, st, reason: 'local_notifications_init');
    }
  }

  void _handleTap(NotificationTarget target) {
    Crash.breadcrumb('notification_tap', data: {'type': target.type});
    if (onTap != null) {
      onTap!(target);
    } else {
      pendingTarget = target;
    }
  }

  void _onForeground(RemoteMessage message) {
    final type = message.data['type']?.toString() ?? 'sync';
    final title =
        message.notification?.title ?? message.data['title'] ?? 'عهدة';
    final body = message.notification?.body ?? message.data['body'] ?? '';
    unawaited(showLocal(
      type: type,
      title: title.toString(),
      body: body.toString(),
      entityId: NotificationTarget.fromData(message.data).entityId,
    ));
  }

  /// إشعار محلي على قناة النوع بصوته واهتزازه.
  Future<void> showLocal({
    required String type,
    required String title,
    required String body,
    String? entityId,
  }) async {
    if (!_localReady) await _initLocal();
    if (!_localReady) return;
    final channelId = NotificationChannels.forType(type);
    final spec = _channelSpecs[channelId]!;
    try {
      await _local.show(
        id: DateTime.now().millisecondsSinceEpoch ~/ 1000 % 100000,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            spec.name,
            channelDescription: 'إشعارات عهدة — ${spec.name}',
            importance: Importance.high,
            priority: Priority.high,
            playSound: true,
            sound: RawResourceAndroidNotificationSound(spec.sound),
            enableVibration: true,
            vibrationPattern: Int64List.fromList(spec.vibration),
          ),
        ),
        payload: NotificationTarget(type, entityId: entityId).toPayload(),
      );
    } catch (e, st) {
      await Crash.recordError(e, st, reason: 'show_local_notification');
    }
  }

  /// إشعار فشل/رفض مزامنة — ظاهر للمستخدم دايمًا.
  Future<void> showSyncRejected(String opLabel, String reason) => showLocal(
        type: 'sync',
        title: 'عملية اترفضت في المزامنة',
        body: '$opLabel: $reason — افتح السجل للتفاصيل',
      );
}
