import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'updates.dart';

class DownloadCancellation {
  bool _cancelled = false;
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _cancelled;
  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (!_completer.isCompleted) _completer.complete();
  }
}

class DownloadedUpdate {
  final String path;
  final int sizeBytes;
  final String sha256;
  const DownloadedUpdate({
    required this.path,
    required this.sizeBytes,
    required this.sha256,
  });
}

class UpdateInstaller {
  static const _channel = MethodChannel('com.badawy.ohda/app_update');
  final http.Client _client;

  /// أقصى سكوت مقبول من السيرفر أثناء التنزيل قبل اعتبار الاتصال واقف.
  final Duration stallTimeout;

  UpdateInstaller({
    http.Client? client,
    this.stallTimeout = const Duration(seconds: 45),
  }) : _client = client ?? http.Client();

  Future<DownloadedUpdate> download(
    AppReleaseInfo release, {
    required DownloadCancellation cancellation,
    void Function(int received, int? total)? onProgress,
  }) async {
    if (!release.hasValidDownloadUrl) {
      throw const AppUpdateException(
        'رابط تحميل الإصدار مش رابط HTTPS صحيح، فمش هنزّل حاجة',
      );
    }
    if (!release.hasValidSha256) {
      throw const AppUpdateException(
        'بيانات الإصدار ناقصها SHA-256 صحيح، فمش هنثبّت ملف من غير تحقق',
      );
    }

    final directory = await getApplicationSupportDirectory();
    final updateDir = Directory('${directory.path}/updates');
    await updateDir.create(recursive: true);
    final safeVersion = release.version.full.replaceAll('+', '-');
    final partial = File('${updateDir.path}/ohda-$safeVersion.apk.part');
    final target = File('${updateDir.path}/ohda-$safeVersion.apk');
    if (await partial.exists()) await partial.delete();

    final request = http.Request('GET', Uri.parse(release.downloadUrl))
      ..headers['Accept'] = 'application/vnd.android.package-archive,*/*'
      ..headers['User-Agent'] = 'Ohda/${release.version.full}';
    http.StreamedResponse response;
    try {
      response = await _client.send(request).timeout(
            const Duration(seconds: 30),
            onTimeout: () => throw const AppUpdateException(
              'السيرفر ما ردش خلال 30 ثانية عند بدء تحميل التحديث',
            ),
          );
    } on AppUpdateException {
      rethrow;
    } catch (e) {
      throw AppUpdateException('مش قادر أوصل لرابط تحميل التحديث: $e', e);
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppUpdateException(
        'رابط تحميل التحديث رجع HTTP ${response.statusCode}. '
        'اتأكد إن رابط APK عام وإن الإصدار منشور فعلًا.',
      );
    }

    final total = response.contentLength ?? release.sizeBytes;
    var received = 0;
    IOSink? sink;
    StreamSubscription<List<int>>? subscription;
    Timer? stallTimer;
    final done = Completer<void>();

    // لو الاتصال وقف من غير خطأ ولا بيانات، التنزيل كان بيعلّق للأبد.
    void armStallTimer() {
      stallTimer?.cancel();
      stallTimer = Timer(stallTimeout, () {
        if (!done.isCompleted) {
          done.completeError(const AppUpdateException(
            'تحميل التحديث وقف: مفيش بيانات وصلت من فترة. '
            'اتأكد من النت وحاول تاني.',
          ));
        }
      });
    }

    Future<void> cleanupPartial() async {
      stallTimer?.cancel();
      try {
        await subscription?.cancel();
      } catch (_) {}
      try {
        await sink?.close();
      } catch (_) {}
      if (await partial.exists()) await partial.delete();
    }

    try {
      sink = partial.openWrite();
      armStallTimer();
      subscription = response.stream.listen(
        (chunk) {
          if (cancellation.isCancelled) return;
          armStallTimer();
          received += chunk.length;
          sink!.add(chunk);
          onProgress?.call(received, total);
        },
        onError: (Object error, StackTrace stack) {
          stallTimer?.cancel();
          if (!done.isCompleted) done.completeError(error, stack);
        },
        onDone: () {
          stallTimer?.cancel();
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await Future.any([done.future, cancellation.whenCancelled]);
      stallTimer?.cancel();
      if (cancellation.isCancelled) {
        await cleanupPartial();
        throw const AppUpdateException('اتلغى تحميل التحديث');
      }
      await sink.flush();
      await sink.close();
      sink = null;
    } on AppUpdateException {
      // وقوف الاتصال أو الإلغاء: نمسح الجزئي ونقفل الاشتراك قبل ما نرمي.
      await cleanupPartial();
      rethrow;
    } catch (e) {
      await cleanupPartial();
      throw AppUpdateException('تحميل التحديث وقف قبل ما يكمل: $e', e);
    }

    final actualSize = await partial.length();
    if (release.sizeBytes != null && actualSize != release.sizeBytes) {
      await partial.delete();
      throw AppUpdateException(
        'حجم ملف التحديث مش مطابق للمنشور: وصل $actualSize بايت '
        'والمفروض ${release.sizeBytes} بايت. الملف اتمسح ومش هيتثبّت.',
      );
    }

    final digest = await sha256.bind(partial.openRead()).first;
    final actualSha = digest.toString().toLowerCase();
    final expectedSha = release.sha256.trim().toLowerCase();
    if (actualSha != expectedSha) {
      await partial.delete();
      throw AppUpdateException(
        'بصمة SHA-256 للملف مش مطابقة للمنشورة، فالملف اتمسح ومش هيتثبّت. '
        'المتوقعة: $expectedSha — اللي وصلت: $actualSha',
      );
    }

    if (await target.exists()) await target.delete();
    await partial.rename(target.path);
    onProgress?.call(actualSize, total ?? actualSize);
    return DownloadedUpdate(
      path: target.path,
      sizeBytes: actualSize,
      sha256: actualSha,
    );
  }

  Future<bool> canRequestPackageInstalls() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'canRequestPackageInstalls',
          ) ??
          false;
    } on PlatformException catch (e) {
      throw AppUpdateException(
        'مش قادر أتحقق من إذن تثبيت التطبيقات: ${e.message ?? e.code}',
        e,
      );
    }
  }

  Future<void> openInstallPermissionSettings() async {
    if (!Platform.isAndroid) {
      throw const AppUpdateException(
        'إعداد إذن تثبيت التطبيقات متاح في أندرويد بس',
      );
    }
    try {
      await _channel.invokeMethod<void>('openInstallPermissionSettings');
    } on PlatformException catch (e) {
      throw AppUpdateException(
        'مش قادر أفتح إعداد إذن التثبيت: ${e.message ?? e.code}',
        e,
      );
    }
  }

  Future<void> installApk(String path) async {
    if (!Platform.isAndroid) {
      throw const AppUpdateException('تثبيت APK متاح في أندرويد بس');
    }
    final file = File(path);
    if (!await file.exists()) {
      throw const AppUpdateException(
        'ملف التحديث اللي اتحمّل مش موجود على الجهاز، نزّله تاني',
      );
    }
    try {
      await _channel.invokeMethod<void>('installApk', {'path': path});
    } on PlatformException catch (e) {
      if (e.code == 'install_permission_denied') {
        throw AppUpdateException(
          'أندرويد مانع عهدة من طلب تثبيت التحديث. فعّل «السماح بتثبيت تطبيقات غير معروفة» لعهدة وبعدين ارجع اضغط تثبيت.',
          e,
        );
      }
      throw AppUpdateException(
        'مش قادر أفتح مثبت أندرويد: ${e.message ?? e.code}',
        e,
      );
    }
  }

  Future<void> restartApp() async {
    if (!Platform.isAndroid) {
      throw const AppUpdateException(
        'اقفل التطبيق وافتحه تاني عشان الباتش يشتغل',
      );
    }
    try {
      await _channel.invokeMethod<void>('restartApp');
    } on PlatformException catch (e) {
      throw AppUpdateException(
        'مش قادر أعيد فتح التطبيق تلقائيًا: ${e.message ?? e.code}. اقفله وافتحه يدويًا.',
        e,
      );
    }
  }
}
