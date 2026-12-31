import 'updates.dart';

class DownloadCancellation {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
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
  // يقبل نفس واجهة نسخة IO عشان الاختبارات والتحليل على المنصات غير الأصلية.
  UpdateInstaller({Object? client, Duration? stallTimeout});

  Future<DownloadedUpdate> download(
    AppReleaseInfo release, {
    required DownloadCancellation cancellation,
    void Function(int received, int? total)? onProgress,
  }) async {
    throw const AppUpdateException(
      'تحميل APK داخل التطبيق متاح في نسخة أندرويد بس',
    );
  }

  Future<bool> canRequestPackageInstalls() async => false;

  Future<void> openInstallPermissionSettings() async {
    throw const AppUpdateException(
      'إعداد إذن تثبيت التطبيقات متاح في أندرويد بس',
    );
  }

  Future<void> installApk(String path) async {
    throw const AppUpdateException('تثبيت APK متاح في أندرويد بس');
  }

  Future<void> restartApp() async {
    throw const AppUpdateException(
      'اقفل التطبيق وافتحه تاني عشان الباتش يشتغل',
    );
  }
}
