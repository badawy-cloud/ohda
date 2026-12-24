/// تتبع أعطال قابل للتبديل (مرحلة 6):
/// Firebase Crashlytics لو Firebase مهيأ (google-services.json موجود)،
/// وإلا طبقة محلية صامتة. Breadcrumbs آمنة: أسماء أحداث فقط،
/// بلا أسرار/توكنات/أرقام هواتف/مبالغ عميل — أي قيمة مشبوهة تُحجب.
library;

import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

abstract interface class CrashReporter {
  bool get enabled;
  void breadcrumb(String event, {Map<String, Object?>? data});
  Future<void> recordError(Object error, StackTrace? stack,
      {String? reason, bool fatal = false});
  Future<void> setUserKey(String key, String value);
}

final _secretPattern = RegExp(
    r'(token|secret|password|passwd|api[_-]?key|authorization|bearer|'
    r'sb_publishable|eyJ[A-Za-z0-9_-]{10,}|\+?\d[\d\s-]{8,}\d)',
    caseSensitive: false);

/// تنقية breadcrumb: مفاتيح/قيم حساسة تتحول لـ [redacted]، وطول محدود.
Map<String, String> sanitizeBreadcrumb(Map<String, Object?>? data) {
  if (data == null) return const {};
  final out = <String, String>{};
  for (final e in data.entries.take(8)) {
    final key = e.key;
    var value = '${e.value}';
    if (_secretPattern.hasMatch(key) || _secretPattern.hasMatch(value)) {
      value = '[redacted]';
    }
    if (value.length > 80) value = '${value.substring(0, 80)}…';
    out[key] = value;
  }
  return out;
}

class NoopCrashReporter implements CrashReporter {
  final List<String> breadcrumbs = [];
  @override
  bool get enabled => false;
  @override
  void breadcrumb(String event, {Map<String, Object?>? data}) {
    breadcrumbs.add('$event ${sanitizeBreadcrumb(data)}');
    if (breadcrumbs.length > 50) breadcrumbs.removeAt(0);
    if (kDebugMode) debugPrint('[crash:noop] $event');
  }

  @override
  Future<void> recordError(Object error, StackTrace? stack,
      {String? reason, bool fatal = false}) async {
    if (kDebugMode) debugPrint('[crash:noop] $reason: $error');
  }

  @override
  Future<void> setUserKey(String key, String value) async {}
}

class FirebaseCrashReporter implements CrashReporter {
  FirebaseCrashlytics get _c => FirebaseCrashlytics.instance;
  @override
  bool get enabled => true;

  @override
  void breadcrumb(String event, {Map<String, Object?>? data}) {
    final safe = sanitizeBreadcrumb(data);
    unawaited(_c.log(safe.isEmpty ? event : '$event $safe'));
  }

  @override
  Future<void> recordError(Object error, StackTrace? stack,
      {String? reason, bool fatal = false}) async {
    // لا نرسل نصوص أخطاء فيها أسرار محتملة كسبب
    final safeReason =
        reason != null && _secretPattern.hasMatch(reason) ? 'error' : reason;
    await _c.recordError(error, stack, reason: safeReason, fatal: fatal);
  }

  @override
  Future<void> setUserKey(String key, String value) async {
    if (_secretPattern.hasMatch(key)) return;
    await _c.setCustomKey(
        key, value.length > 80 ? value.substring(0, 80) : value);
  }
}

/// نقطة الوصول العامة — تُستبدل بعد تهيئة Firebase الناجحة.
abstract final class Crash {
  static CrashReporter reporter = NoopCrashReporter();

  static void breadcrumb(String event, {Map<String, Object?>? data}) =>
      reporter.breadcrumb(event, data: data);

  static Future<void> recordError(Object error, StackTrace? stack,
          {String? reason, bool fatal = false}) =>
      reporter.recordError(error, stack, reason: reason, fatal: fatal);

  /// محاولة تهيئة Firebase (مشروع Ohda: ohda-6957d).
  /// google-services.json مضمّن لمشروع ohda-6957d. لو التهيئة فشلت
  /// لأي سبب يبقى Noop والتطبيق يكمل. يرجع true لو Firebase اشتغل.
  static Future<bool> tryInitFirebase() async {
    try {
      await Firebase.initializeApp();
      await FirebaseCrashlytics.instance
          .setCrashlyticsCollectionEnabled(!kDebugMode);
      reporter = FirebaseCrashReporter();
      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        unawaited(reporter.recordError(details.exception, details.stack,
            reason: 'flutter_error', fatal: true));
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        unawaited(reporter.recordError(error, stack,
            reason: 'platform_error', fatal: true));
        return true;
      };
      breadcrumb('firebase_ready');
      return true;
    } catch (e) {
      breadcrumb('firebase_unavailable',
          data: {'kind': e.runtimeType.toString()});
      return false;
    }
  }
}
