import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:ohda/update_installer.dart';
import 'package:ohda/updates.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('مقارنة الإصدارات', () {
    test('version ثم build', () {
      expect(
          AppVersion.parse('0.3.0+3') > AppVersion.parse('0.2.9+99'), isTrue);
      expect(AppVersion.parse('0.3.0+4') > AppVersion.parse('0.3.0+3'), isTrue);
      expect(AppVersion.parse('v1.2') == const AppVersion(1, 2, 0), isTrue);
      expect(
          AppVersion.parse('1.0.0-beta') < AppVersion.parse('1.0.0'), isTrue);
    });

    test('إصدار غلط يترفض بسبب واضح', () {
      expect(
          () => AppVersion.parse('latest'), throwsA(isA<AppUpdateException>()));
    });
  });

  group('قرار التحديث', () {
    AppReleaseInfo release({
      String version = '0.3.0',
      int build = 3,
      bool force = false,
      String? minVersion,
      int minBuild = 0,
    }) {
      return AppReleaseInfo(
        version: AppVersion.parse(version, buildOverride: build),
        minSupportedVersion: minVersion == null
            ? null
            : AppVersion.parse(minVersion, buildOverride: minBuild),
        forceUpdate: force,
        downloadUrl: 'https://example.com/ohda.apk',
        sha256: 'a' * 64,
      );
    }

    test('اختياري لو في أحدث ومفيش إجبار', () {
      expect(
        release().decisionFor(const AppVersion(0, 2, 0, build: 2)),
        UpdateDecision.optional,
      );
    });

    test('إجباري بعلم force_update', () {
      expect(
        release(force: true).decisionFor(const AppVersion(0, 2, 0, build: 2)),
        UpdateDecision.forced,
      );
    });

    test('إجباري لو الحالي أقل من الحد الأدنى', () {
      expect(
        release(minVersion: '0.3.0', minBuild: 3)
            .decisionFor(const AppVersion(0, 2, 0, build: 2)),
        UpdateDecision.forced,
      );
    });

    test('مفيش تحديث لو الحالي هو الأحدث أو أحدث', () {
      expect(
        release().decisionFor(const AppVersion(0, 3, 0, build: 3)),
        UpdateDecision.none,
      );
      expect(
        release().decisionFor(const AppVersion(0, 4, 0, build: 4)),
        UpdateDecision.none,
      );
    });
  });

  test('ملاحظات الإصدار المصنفة', () {
    final notes = ReleaseNote.parseList([
      {'category': 'addition', 'text': 'ميزة جديدة'},
      {'category': 'security', 'text': 'إصلاح أمني'},
      {'category': 'fix', 'text': 'إصلاح خطأ'},
      {'category': 'update', 'text': 'تحسين'},
    ]);
    expect(notes.map((n) => n.category.label),
        ['إضافة', 'تحديث أمني', 'إصلاح', 'تحديث']);
  });

  test('قراءة بيانات Supabase وCloudflare', () {
    final fromSupabase = AppReleaseInfo.fromJson({
      'id': 'abc',
      'version': '0.3.0',
      'build_number': 3,
      'min_version': '0.2.0',
      'min_build_number': 2,
      'force_update': false,
      'download_url': 'https://example.com/ohda.apk',
      'sha256': 'A' * 64,
      'size_bytes': 123,
      'release_notes': [
        {'category': 'addition', 'text': 'جديد'}
      ],
      'published': true,
    });
    expect(fromSupabase.version.full, '0.3.0+3');
    expect(fromSupabase.sha256, 'a' * 64);
    expect(fromSupabase.canInstall, isTrue);

    final fromCloudflare = AppReleaseInfo.fromJson({
      'version': '0.3.1',
      'build_number': 4,
      'download_url': 'https://example.com/ohda.apk',
      'sha256': 'b' * 64,
      'release_notes': {
        'fix': ['إصلاح']
      },
    }, source: 'cloudflare');
    expect(fromCloudflare.version.full, '0.3.1+4');
    expect(fromCloudflare.notes.single.category, ReleaseNoteCategory.fix);
  });

  test('fallback لCloudflare لو Supabase فشل', () async {
    final client = MockClient((request) async {
      if (request.url.host.contains('supabase')) {
        return http.Response('{"message":"table missing"}', 404);
      }
      return http.Response(
        jsonEncode({
          'version': '0.3.0',
          'build_number': 3,
          'download_url': 'https://example.com/ohda.apk',
          'sha256': 'c' * 64,
          'release_notes': [],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final metadata = ReleaseMetadataClient(
      client: client,
      supabaseUrl: 'https://project.supabase.co',
      supabaseAnonKey: 'anon',
      cloudflareVersionUrl: 'https://worker.example/api/version',
    );
    final result = await metadata.fetchLatest();
    expect(result.source, 'cloudflare');
    expect(result.release?.version.full, '0.3.0+3');
    expect(result.warning, contains('Supabase'));
  });

  group('تحميل APK', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ohda-update-test-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    AppReleaseInfo releaseFor(List<int> bytes, {String? sha}) {
      return AppReleaseInfo(
        version: const AppVersion(0, 3, 0, build: 3),
        downloadUrl: 'https://example.com/ohda.apk',
        sha256: sha ?? sha256.convert(bytes).toString(),
        sizeBytes: bytes.length,
      );
    }

    test('ينزّل ويتحقق من SHA-256 والتقدم', () async {
      final bytes = List<int>.generate(2048, (i) => i % 251);
      final client = MockClient.streaming((request, body) async {
        return http.StreamedResponse(
          Stream.fromIterable([bytes.sublist(0, 1024), bytes.sublist(1024)]),
          200,
          contentLength: bytes.length,
        );
      });
      final installer = UpdateInstaller(client: client);
      final progress = <double?>[];
      final downloaded = await installer.download(
        releaseFor(bytes),
        cancellation: DownloadCancellation(),
        onProgress: (received, total) =>
            progress.add(total == null ? null : received / total),
      );
      expect(await File(downloaded.path).length(), bytes.length);
      expect(downloaded.sha256, sha256.convert(bytes).toString());
      expect(progress.last, 1);
    });

    test('يرفض ويمسح الملف لو SHA-256 غلط', () async {
      final bytes = utf8.encode('not-the-published-apk');
      final client = MockClient.streaming((request, body) async {
        return http.StreamedResponse(
          Stream.value(bytes),
          200,
          contentLength: bytes.length,
        );
      });
      final installer = UpdateInstaller(client: client);
      await expectLater(
        installer.download(
          releaseFor(bytes, sha: '0' * 64),
          cancellation: DownloadCancellation(),
        ),
        throwsA(isA<AppUpdateException>()),
      );
      final updatesDir = Directory('${tempDir.path}/updates');
      final leftovers = await updatesDir.list().toList();
      expect(leftovers, isEmpty);
    });

    test('الإلغاء يوقف التحميل ويمسح الجزئي', () async {
      final controller = StreamController<List<int>>();
      final client = MockClient.streaming((request, body) async {
        return http.StreamedResponse(controller.stream, 200);
      });
      final installer = UpdateInstaller(client: client);
      final cancellation = DownloadCancellation();
      final future = installer.download(
        AppReleaseInfo(
          version: const AppVersion(0, 3, 0, build: 3),
          downloadUrl: 'https://example.com/ohda.apk',
          sha256: 'a' * 64,
        ),
        cancellation: cancellation,
      );
      controller.add(List<int>.filled(128, 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      cancellation.cancel();
      await expectLater(future, throwsA(isA<AppUpdateException>()));
      await controller.close();
    });

    test('وقوف البيانات أثناء التحميل يفشل ويمسح الجزئي بدل التعليق',
        () async {
      final controller = StreamController<List<int>>();
      final client = MockClient.streaming((request, body) async {
        return http.StreamedResponse(controller.stream, 200);
      });
      final installer = UpdateInstaller(
        client: client,
        stallTimeout: const Duration(milliseconds: 100),
      );
      final future = installer.download(
        AppReleaseInfo(
          version: const AppVersion(0, 3, 0, build: 3),
          downloadUrl: 'https://example.com/ohda.apk',
          sha256: 'a' * 64,
        ),
        cancellation: DownloadCancellation(),
      );
      controller.add(List<int>.filled(128, 1));
      // مفيش بيانات تانية ولا قفل: لازم المهلة تنهي التحميل بخطأ واضح.
      await expectLater(future, throwsA(isA<AppUpdateException>()));
      final updatesDir = Directory('${tempDir.path}/updates');
      expect(await updatesDir.list().toList(), isEmpty);
      await controller.close();
    });
  });

  test('حفظ إصدار: حد أدنى أكبر من الإصدار أو إصدار محذوف يترفض',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.supplier);
    AppReleaseInfo rel({
      String? id,
      AppVersion version = const AppVersion(0, 5, 0, build: 10),
      AppVersion? min,
      int? size,
    }) =>
        AppReleaseInfo(
          id: id,
          version: version,
          minSupportedVersion: min,
          downloadUrl: 'https://example.com/ohda.apk',
          sha256: 'a' * 64,
          sizeBytes: size,
        );
    // حد أدنى أكبر من الإصدار نفسه = تحديث إجباري ما بيخلصش.
    expect(
        await c.adminSaveAppRelease(
            rel(min: const AppVersion(0, 6, 0, build: 11))),
        isNotNull);
    expect(await c.adminSaveAppRelease(rel(size: 0)), isNotNull);
    expect(
        await c.adminSaveAppRelease(
            rel(version: const AppVersion(0, 0, 0, build: 10))),
        isNotNull);
    // تعديل إصدار مش موجود في القائمة (اتحذف بعد فتح الشاشة).
    expect(await c.adminSaveAppRelease(rel(id: 'gone')), isNotNull);
    // السليم يتحفظ، وتعديله لرقم إصدار تاني موجود يترفض.
    expect(await c.adminSaveAppRelease(rel(id: null)), isNull);
    c.appReleases = [
      rel(id: 'r1'),
      rel(id: 'r2', version: const AppVersion(0, 5, 1, build: 11)),
    ];
    expect(
        await c.adminSaveAppRelease(
            rel(id: 'r2', version: const AppVersion(0, 5, 0, build: 10))),
        isNotNull);
    expect(
        await c.adminSaveAppRelease(
            rel(id: 'r2', version: const AppVersion(0, 5, 1, build: 11))),
        isNull);
  });

  test('حالة الباتش غير متاحة في بناء اختبار غير Shorebird', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.checkPatch();
    expect(c.patchSnapshot.status, PatchStatus.unavailable);
    expect(c.patchSnapshot.statusLabel, contains('غير متاح'));
  });
}
