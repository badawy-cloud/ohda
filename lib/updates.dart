import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shorebird_code_push/shorebird_code_push.dart';

import 'core/utils/arabic_search.dart';

/// منطق التحديثات الداخلية والباتشات.
///
/// مصدر الحقيقة الأول هو جدول `app_releases` في Supabase (قراءة عامة
/// للإصدار المنشور فقط، وكتابة للسوبر أدمن فقط). لو تعذّر الوصول له،
/// التطبيق يجرّب Cloudflare `/api/version` كبديل. لا يتم تثبيت أي APK
/// قبل التحقق من SHA-256 المنشور مع بيانات الإصدار.

const ohdaVersionUrl = String.fromEnvironment(
  'OHDA_VERSION_URL',
  defaultValue: 'https://ohda.youssefbadawy5002.workers.dev/api/version',
);

class AppUpdateException implements Exception {
  final String message;
  final Object? cause;
  const AppUpdateException(this.message, [this.cause]);

  @override
  String toString() => message;
}

class AppVersion implements Comparable<AppVersion> {
  final int major;
  final int minor;
  final int patch;
  final int build;
  final String? prerelease;

  const AppVersion(
    this.major,
    this.minor,
    this.patch, {
    this.build = 0,
    this.prerelease,
  });

  factory AppVersion.parse(String raw, {int? buildOverride}) {
    // رقم إصدار مكتوب بأرقام عربية/فارسية (٠.٤.٤+٩) يتقرأ زي العادي.
    final value = normalizeArabicDigits(raw).replaceFirst(RegExp(r'^[vV]'), '');
    if (value.isEmpty) {
      throw const AppUpdateException('رقم الإصدار فاضي');
    }
    final plus = value.split('+');
    if (plus.length > 2) {
      throw AppUpdateException('رقم الإصدار مش مفهوم: $raw');
    }
    final coreAndPre = plus.first.split('-');
    final core = coreAndPre.first.split('.');
    if (core.isEmpty || core.length > 3) {
      throw AppUpdateException('رقم الإصدار مش مفهوم: $raw');
    }
    int part(int index) {
      if (index >= core.length) return 0;
      final parsed = int.tryParse(core[index]);
      if (parsed == null || parsed < 0) {
        throw AppUpdateException('رقم الإصدار مش مفهوم: $raw');
      }
      return parsed;
    }

    final buildFromText = plus.length == 2 ? int.tryParse(plus[1]) : null;
    if (plus.length == 2 && (buildFromText == null || buildFromText < 0)) {
      throw AppUpdateException('رقم البناء مش مفهوم: $raw');
    }
    return AppVersion(
      part(0),
      part(1),
      part(2),
      build: buildOverride ?? buildFromText ?? 0,
      prerelease:
          coreAndPre.length > 1 ? coreAndPre.sublist(1).join('-') : null,
    );
  }

  String get version => '$major.$minor.$patch';
  String get full => build > 0 ? '$version+$build' : version;

  @override
  int compareTo(AppVersion other) {
    var result = major.compareTo(other.major);
    if (result != 0) return result;
    result = minor.compareTo(other.minor);
    if (result != 0) return result;
    result = patch.compareTo(other.patch);
    if (result != 0) return result;

    // الإصدار التجريبي أقدم من نفس الإصدار النهائي.
    if (prerelease == null && other.prerelease != null) return 1;
    if (prerelease != null && other.prerelease == null) return -1;
    if (prerelease != null && other.prerelease != null) {
      result = prerelease!.compareTo(other.prerelease!);
      if (result != 0) return result;
    }
    return build.compareTo(other.build);
  }

  bool operator >(AppVersion other) => compareTo(other) > 0;
  bool operator <(AppVersion other) => compareTo(other) < 0;
  bool operator >=(AppVersion other) => compareTo(other) >= 0;
  bool operator <=(AppVersion other) => compareTo(other) <= 0;

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, build, prerelease);

  @override
  String toString() => full;
}

enum ReleaseNoteCategory {
  addition('addition', 'إضافة'),
  update('update', 'تحديث'),
  fix('fix', 'إصلاح'),
  security('security', 'تحديث أمني');

  final String key;
  final String label;
  const ReleaseNoteCategory(this.key, this.label);

  static ReleaseNoteCategory fromKey(Object? raw) {
    final value = raw?.toString().trim().toLowerCase();
    return switch (value) {
      'addition' || 'add' || 'feature' || 'إضافة' => addition,
      'update' || 'change' || 'تحديث' => update,
      'fix' || 'bugfix' || 'إصلاح' => fix,
      'security' || 'تحديث أمني' || 'أمني' => security,
      _ => update,
    };
  }
}

class ReleaseNote {
  final ReleaseNoteCategory category;
  final String text;
  const ReleaseNote(this.category, this.text);

  Map<String, dynamic> toJson() => {
        'category': category.key,
        'text': text,
      };

  static List<ReleaseNote> parseList(Object? raw) {
    final notes = <ReleaseNote>[];
    void add(ReleaseNoteCategory category, Object? text) {
      final value = text?.toString().trim() ?? '';
      if (value.isNotEmpty) notes.add(ReleaseNote(category, value));
    }

    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          add(
            ReleaseNoteCategory.fromKey(item['category'] ?? item['type']),
            item['text'] ?? item['note'] ?? item['title'],
          );
        } else {
          add(ReleaseNoteCategory.update, item);
        }
      }
    } else if (raw is Map) {
      for (final entry in raw.entries) {
        final category = ReleaseNoteCategory.fromKey(entry.key);
        final value = entry.value;
        if (value is List) {
          for (final item in value) {
            add(category, item);
          }
        } else {
          add(category, value);
        }
      }
    } else if (raw is String && raw.trim().isNotEmpty) {
      for (final line in raw.split('\n')) {
        add(ReleaseNoteCategory.update,
            line.replaceFirst(RegExp(r'^[-•]\s*'), ''));
      }
    }
    return notes;
  }
}

enum UpdateDecision { none, optional, forced }

class AppReleaseInfo {
  final String? id;
  final AppVersion version;
  final AppVersion? minSupportedVersion;
  final bool forceUpdate;
  final String downloadUrl;
  final String sha256;
  final int? sizeBytes;
  final List<ReleaseNote> notes;
  final bool published;
  final DateTime? publishedAt;
  final String source;

  const AppReleaseInfo({
    this.id,
    required this.version,
    this.minSupportedVersion,
    this.forceUpdate = false,
    required this.downloadUrl,
    required this.sha256,
    this.sizeBytes,
    this.notes = const [],
    this.published = true,
    this.publishedAt,
    this.source = 'supabase',
  });

  bool get hasValidDownloadUrl {
    final uri = Uri.tryParse(downloadUrl);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  bool get hasValidSha256 =>
      RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(sha256.trim());

  bool get canInstall => hasValidDownloadUrl && hasValidSha256;

  UpdateDecision decisionFor(AppVersion current) {
    final belowMinimum =
        minSupportedVersion != null && current < minSupportedVersion!;
    if (version <= current) {
      // لو النسخة الحالية أقل من الحد الأدنى لكن لا يوجد APK أحدث منشور،
      // نظهر حالة إجبارية مع سبب واضح بدل ما نعمل downgrade.
      return belowMinimum ? UpdateDecision.forced : UpdateDecision.none;
    }
    if (forceUpdate || belowMinimum) return UpdateDecision.forced;
    return UpdateDecision.optional;
  }

  Map<String, dynamic> toSupabaseJson() => {
        if (id != null && id!.isNotEmpty) 'id': id,
        'version': version.version,
        'build_number': version.build,
        'min_version': minSupportedVersion?.version,
        'min_build_number': minSupportedVersion?.build ?? 0,
        'force_update': forceUpdate,
        'download_url': downloadUrl,
        'sha256': sha256.toLowerCase(),
        'size_bytes': sizeBytes,
        'release_notes': notes.map((n) => n.toJson()).toList(),
        'published': published,
      };

  factory AppReleaseInfo.fromJson(
    Map<String, dynamic> json, {
    String source = 'supabase',
  }) {
    Object? pick(List<String> keys) {
      for (final key in keys) {
        if (json.containsKey(key) && json[key] != null) return json[key];
      }
      return null;
    }

    int? asInt(Object? value) {
      if (value is int) return value;
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '');
    }

    bool asBool(Object? value) =>
        value == true || value?.toString().toLowerCase() == 'true';

    final versionText =
        pick(['version', 'latest_version', 'app_version'])?.toString() ?? '';
    final build = asInt(pick(['build_number', 'build', 'latest_build'])) ?? 0;
    final minText =
        pick(['min_version', 'minimum_version', 'min_supported_version'])
            ?.toString();
    final minBuild =
        asInt(pick(['min_build_number', 'min_build', 'minimum_build'])) ?? 0;

    return AppReleaseInfo(
      id: pick(['id'])?.toString(),
      version: AppVersion.parse(versionText, buildOverride: build),
      minSupportedVersion: minText == null || minText.trim().isEmpty
          ? null
          : AppVersion.parse(minText, buildOverride: minBuild),
      forceUpdate: asBool(pick(['force_update', 'forced', 'mandatory'])),
      downloadUrl:
          pick(['download_url', 'apk_url', 'url'])?.toString().trim() ?? '',
      sha256: pick(['sha256', 'sha_256', 'checksum'])
              ?.toString()
              .trim()
              .toLowerCase() ??
          '',
      sizeBytes: asInt(pick(['size_bytes', 'size', 'apk_size'])),
      notes:
          ReleaseNote.parseList(pick(['release_notes', 'notes', 'changelog'])),
      published:
          json.containsKey('published') ? asBool(json['published']) : true,
      publishedAt: DateTime.tryParse(
              pick(['published_at', 'created_at'])?.toString() ?? '')
          ?.toLocal(),
      source: source,
    );
  }
}

class ReleaseFetchResult {
  final AppReleaseInfo? release;
  final String source;
  final String? warning;
  const ReleaseFetchResult(this.release, this.source, {this.warning});
}

class ReleaseMetadataClient {
  final http.Client _client;
  final String supabaseUrl;
  final String supabaseAnonKey;
  final String cloudflareVersionUrl;
  final Duration timeout;

  ReleaseMetadataClient({
    http.Client? client,
    required this.supabaseUrl,
    required this.supabaseAnonKey,
    this.cloudflareVersionUrl = ohdaVersionUrl,
    this.timeout = const Duration(seconds: 12),
  }) : _client = client ?? http.Client();

  Future<ReleaseFetchResult> fetchLatest() async {
    Object? supabaseError;
    if (supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty) {
      try {
        final release = await _fetchFromSupabase();
        if (release != null) return ReleaseFetchResult(release, 'supabase');
        supabaseError = 'لا يوجد إصدار منشور في Supabase بعد';
      } catch (e) {
        supabaseError = e;
      }
    }

    try {
      final release = await _fetchFromCloudflare();
      if (release != null) {
        return ReleaseFetchResult(
          release,
          'cloudflare',
          warning: supabaseError == null
              ? null
              : 'Supabase لم يرد ببيانات إصدار، فاستخدمنا Cloudflare. السبب: $supabaseError',
        );
      }
    } catch (e) {
      throw AppUpdateException(
        'مش قادر أتحقق من التحديثات. Supabase: ${supabaseError ?? 'غير مضبوط'}؛ Cloudflare: $e',
        e,
      );
    }

    if (supabaseError != null) {
      throw AppUpdateException(
        'مش قادر أتحقق من التحديثات من Supabase، وCloudflare لم يرجع إصدارًا منشورًا. السبب: $supabaseError',
        supabaseError,
      );
    }
    return const ReleaseFetchResult(null, 'none');
  }

  Future<AppReleaseInfo?> _fetchFromSupabase() async {
    final base = supabaseUrl.replaceAll(RegExp(r'/$'), '');
    final uri = Uri.parse(
      '$base/rest/v1/app_releases?select=*&published=eq.true'
      '&order=build_number.desc,published_at.desc&limit=1',
    );
    final response = await _client.get(uri, headers: {
      'apikey': supabaseAnonKey,
      'Authorization': 'Bearer $supabaseAnonKey',
      'Accept': 'application/json',
    }).timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppUpdateException(
        'Supabase رجع HTTP ${response.statusCode} عند قراءة app_releases: ${_shortBody(response.body)}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is List) {
      if (decoded.isEmpty) return null;
      return AppReleaseInfo.fromJson(
        Map<String, dynamic>.from(decoded.first as Map),
        source: 'supabase',
      );
    }
    if (decoded is Map) {
      return AppReleaseInfo.fromJson(
        Map<String, dynamic>.from(decoded),
        source: 'supabase',
      );
    }
    throw const AppUpdateException('رد Supabase لبيانات الإصدار مش مفهوم');
  }

  Future<AppReleaseInfo?> _fetchFromCloudflare() async {
    if (cloudflareVersionUrl.trim().isEmpty) return null;
    final response = await _client.get(Uri.parse(cloudflareVersionUrl),
        headers: {'Accept': 'application/json'}).timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppUpdateException(
        'Cloudflare رجع HTTP ${response.statusCode}: ${_shortBody(response.body)}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) {
      throw const AppUpdateException('رد Cloudflare لبيانات الإصدار مش مفهوم');
    }
    final map = Map<String, dynamic>.from(decoded);
    final nested = map['release'] ?? map['latest'];
    if (nested is Map) {
      return AppReleaseInfo.fromJson(
        Map<String, dynamic>.from(nested),
        source: 'cloudflare',
      );
    }
    if ((map['version']?.toString() ?? '').isEmpty) return null;
    return AppReleaseInfo.fromJson(map, source: 'cloudflare');
  }

  String _shortBody(String body) {
    final clean = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length <= 180 ? clean : '${clean.substring(0, 180)}…';
  }
}

enum PatchStatus {
  unavailable,
  upToDate,
  outdated,
  downloading,
  restartRequired,
  failed,
}

class PatchSnapshot {
  final PatchStatus status;
  final int? currentPatch;
  final int? nextPatch;
  final String? message;

  const PatchSnapshot({
    this.status = PatchStatus.unavailable,
    this.currentPatch,
    this.nextPatch,
    this.message,
  });

  String get statusLabel => switch (status) {
        PatchStatus.unavailable => 'التحديث السريع غير متاح في النسخة دي',
        PatchStatus.upToDate => 'مفيش تحديث سريع جديد',
        PatchStatus.outdated => 'في تحديث سريع جديد',
        PatchStatus.downloading => 'بينزّل التحديث السريع…',
        PatchStatus.restartRequired =>
          'التحديث السريع جاهز وهيشتغل بعد إعادة فتح التطبيق',
        PatchStatus.failed => 'فحص التحديث السريع فشل',
      };
}

abstract class PatchUpdater {
  bool get isAvailable;
  Future<int?> readCurrentPatch();
  Future<int?> readNextPatch();
  Future<PatchStatus> check();
  Future<void> download();
}

class ShorebirdPatchUpdater implements PatchUpdater {
  final ShorebirdUpdater _updater;
  ShorebirdPatchUpdater([ShorebirdUpdater? updater])
      : _updater = updater ?? ShorebirdUpdater();

  @override
  bool get isAvailable => _updater.isAvailable;

  @override
  Future<int?> readCurrentPatch() async =>
      (await _updater.readCurrentPatch())?.number;

  @override
  Future<int?> readNextPatch() async =>
      (await _updater.readNextPatch())?.number;

  @override
  Future<PatchStatus> check() async {
    final status = await _updater.checkForUpdate();
    return switch (status) {
      UpdateStatus.upToDate => PatchStatus.upToDate,
      UpdateStatus.outdated => PatchStatus.outdated,
      UpdateStatus.restartRequired => PatchStatus.restartRequired,
      UpdateStatus.unavailable => PatchStatus.unavailable,
    };
  }

  @override
  Future<void> download() => _updater.update();
}

String patchErrorMessage(Object error) {
  if (error is UpdateException) {
    final reason = switch (error.reason) {
      UpdateFailureReason.noUpdate => 'لا يوجد تحديث سريع جديد',
      UpdateFailureReason.downloadFailed => 'تنزيل التحديث السريع فشل',
      UpdateFailureReason.installFailed =>
        'تجهيز التحديث السريع على الجهاز فشل',
      UpdateFailureReason.unknown => 'سبب غير معروف في التحديث السريع',
    };
    final detail = error.message.trim();
    return detail.isEmpty ? reason : '$reason: $detail';
  }
  return error.toString();
}
