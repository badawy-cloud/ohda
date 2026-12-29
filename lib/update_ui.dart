import 'package:flutter/material.dart';

import 'core/utils/arabic_search.dart';
import 'shared_widgets/app_widgets.dart';
import 'store.dart';
import 'updates.dart';
import 'widgets.dart';

String fmtBytes(int? bytes) {
  if (bytes == null) return 'غير معروف';
  if (bytes < 1024) return '$bytes بايت';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} ك.ب';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} م.ب';
}

class ReleaseNotesView extends StatelessWidget {
  final List<ReleaseNote> notes;
  const ReleaseNotesView({super.key, required this.notes});

  @override
  Widget build(BuildContext context) {
    if (notes.isEmpty) {
      return const Text('مفيش ملاحظات إصدار مكتوبة للإصدار ده.');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final category in ReleaseNoteCategory.values)
          if (notes.any((n) => n.category == category)) ...[
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Text(
                category.label,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            for (final note in notes.where((n) => n.category == category))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('• '),
                    Expanded(child: Text(note.text)),
                  ],
                ),
              ),
          ],
      ],
    );
  }
}

class UpdatePanel extends StatelessWidget {
  final AppController c;
  final bool forced;
  const UpdatePanel({super.key, required this.c, this.forced = false});

  Future<void> _downloadAndInstall(BuildContext context) async {
    final err = await c.downloadAndInstallUpdate();
    if (context.mounted && err != null) showMsg(context, err, error: true);
  }

  @override
  Widget build(BuildContext context) {
    final release = c.latestRelease;
    final hasFull = c.hasNewerFullUpdate;
    final patch = c.patchSnapshot;
    final busy = c.updateBusy;
    final title = forced || c.hasForcedUpdate
        ? 'لازم تحدّث عهدة عشان تكمل'
        : busy
            ? 'بنفحص التحديثات…'
            : hasFull
                ? 'في تحديث كامل جديد'
                : patch.status == PatchStatus.restartRequired
                    ? 'التحديث السريع جاهز'
                    : patch.status == PatchStatus.outdated
                        ? 'في تحديث سريع جديد'
                        : 'إنت على أحدث نسخة';
    final subtitle = hasFull
        ? 'نسختك ${c.currentAppVersion.full} • الجديد ${release!.version.full}'
        : 'نسختك ${c.currentAppVersion.full}';
    final error = c.unifiedUpdateError ?? c.updateError ?? c.patchError;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(
                    patch.status == PatchStatus.restartRequired
                        ? Icons.restart_alt
                        : Icons.system_update_alt,
                    size: 28,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold)),
                      Text(subtitle),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (busy) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              Text(c.updateDownloading
                  ? 'بينزّل التحديث الكامل…'
                  : patch.status == PatchStatus.downloading
                      ? 'بينزّل التحديث السريع…'
                      : 'بنفحص التحديث السريع والكامل معًا…'),
            ] else if (hasFull && release != null) ...[
              Text('تحديث كامل • حجم التحميل ${fmtBytes(release.sizeBytes)}'),
              ReleaseNotesView(notes: release.notes),
              if (!release.canInstall)
                Text(
                  'بيانات التحديث ناقصة، فالتثبيت مقفول لحد ما تتصلح.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ] else if (patch.status == PatchStatus.restartRequired) ...[
              const Text(
                  'نزل التحديث السريع. اقفل عهدة وافتحه تاني وهيشتغل على طول.'),
            ] else if (patch.status == PatchStatus.outdated) ...[
              const Text('التحديث السريع هينزل لوحده لما تضغط بحث.'),
            ] else if (c.hasForcedUpdate) ...[
              const Text(
                  'النسخة دي أقل من الحد الأدنى المدعوم، لكن مفيش تحديث كامل منشور دلوقتي. جرّب البحث تاني.'),
            ] else ...[
              const Text('مفيش تحديث سريع أو كامل جديد دلوقتي.'),
            ],
            if (c.updateWarning != null) ...[
              const SizedBox(height: 8),
              Text(c.updateWarning!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
            if (error != null && !busy) ...[
              const SizedBox(height: 10),
              Text(error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            if (c.updateDownloading || c.updateDownloadedBytes > 0) ...[
              const SizedBox(height: 14),
              LinearProgressIndicator(value: c.updateDownloadProgress),
              const SizedBox(height: 6),
              Text(c.updateDownloadProgress == null
                  ? 'اتحمّل ${fmtBytes(c.updateDownloadedBytes)}'
                  : 'اتحمّل ${fmtBytes(c.updateDownloadedBytes)} من ${fmtBytes(c.updateDownloadTotalBytes)} (${(c.updateDownloadProgress! * 100).toStringAsFixed(0)}٪)'),
            ],
            if (c.updateInstallError != null) ...[
              const SizedBox(height: 10),
              Text(c.updateInstallError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed:
                      busy ? null : () => c.checkAllUpdates(manual: true),
                  icon: busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.search),
                  label: Text(
                      error != null && !busy ? 'حاول تاني' : 'ابحث عن تحديث'),
                ),
                if (hasFull &&
                    release != null &&
                    release.canInstall &&
                    !c.updateDownloading)
                  FilledButton.icon(
                    onPressed: () => _downloadAndInstall(context),
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('نزّل وثبّت التحديث الكامل'),
                  ),
                if (c.updateDownloading)
                  OutlinedButton.icon(
                    onPressed: c.cancelUpdateDownload,
                    icon: const Icon(Icons.close),
                    label: const Text('إلغاء التحميل'),
                  ),
                if (c.downloadedUpdatePath != null && !c.updateDownloading)
                  FilledButton.tonalIcon(
                    onPressed: () async {
                      final err = await c.installDownloadedUpdate();
                      if (context.mounted && err != null) {
                        showMsg(context, err, error: true);
                      }
                    },
                    icon: const Icon(Icons.install_mobile_outlined),
                    label: const Text('افتح المثبت'),
                  ),
                if (!hasFull && patch.status == PatchStatus.restartRequired)
                  FilledButton.icon(
                    onPressed: () async {
                      final err = await c.restartForPatch();
                      if (context.mounted && err != null) {
                        showMsg(context, err, error: true);
                      }
                    },
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('أعد فتح التطبيق'),
                  ),
                if (c.updateInstallError != null &&
                    c.updateInstallError!.contains('إذن'))
                  OutlinedButton.icon(
                    onPressed: () async {
                      final err = await c.openInstallPermissionSettings();
                      if (context.mounted && err != null) {
                        showMsg(context, err, error: true);
                      }
                    },
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('إعداد إذن التثبيت'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// توافق قديم: مفيش بطاقة منفصلة للباتش بعد الدمج.
class PatchPanel extends StatelessWidget {
  final AppController c;
  const PatchPanel({super.key, required this.c});
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class UpdateSettingsPage extends StatefulWidget {
  final AppController c;
  const UpdateSettingsPage({super.key, required this.c});

  @override
  State<UpdateSettingsPage> createState() => _UpdateSettingsPageState();
}

class _UpdateSettingsPageState extends State<UpdateSettingsPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.c.checkAllUpdates();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return AnimatedBuilder(
      animation: c,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('التحديثات')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    UpdatePanel(c: c),
                    const SizedBox(height: 12),
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.info_outline),
                        title: Text('عهدة ${c.currentAppVersion.full}'),
                        subtitle: Text(c.lastUpdateCheck == null
                            ? 'لسه ما اتفحصش التحديث في الجلسة دي'
                            : 'آخر فحص: ${c.lastUpdateCheck}'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// بوابة التحديث الموحدة: الكامل الاختياري يظهر مرة، والسريع الجاهز
/// يطلب إعادة فتح، والإجباري يقفل الاستخدام.
class UpdateGate extends StatefulWidget {
  final AppController c;
  final Widget child;
  const UpdateGate({super.key, required this.c, required this.child});

  @override
  State<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends State<UpdateGate> {
  int? _shownOptionalBuild;
  int? _shownPatchRestart;

  @override
  void initState() {
    super.initState();
    widget.c.addListener(_maybeShowPrompts);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowPrompts());
  }

  @override
  void dispose() {
    widget.c.removeListener(_maybeShowPrompts);
    super.dispose();
  }

  void _maybeShowPrompts() {
    if (!mounted || widget.c.loading || widget.c.hasForcedUpdate) return;
    final release = widget.c.latestRelease;
    if (widget.c.hasOptionalUpdate &&
        release != null &&
        _shownOptionalBuild != release.version.build) {
      _shownOptionalBuild = release.version.build;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showOptionalDialog(release);
      });
      return;
    }
    final nextPatch = widget.c.patchSnapshot.nextPatch;
    if (!widget.c.hasNewerFullUpdate &&
        widget.c.patchSnapshot.status == PatchStatus.restartRequired &&
        nextPatch != null &&
        _shownPatchRestart != nextPatch) {
      _shownPatchRestart = nextPatch;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('نزل تحديث سريع، أعد فتح عهدة عشان يشتغل'),
            action: SnackBarAction(
              label: 'أعد الفتح',
              onPressed: () => widget.c.restartForPatch(),
            ),
          ),
        );
      });
    }
  }

  Future<void> _showOptionalDialog(AppReleaseInfo release) async {
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('في تحديث كامل جديد'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                  'نسختك ${widget.c.currentAppVersion.full} • الجديد ${release.version.full}'),
              ReleaseNotesView(notes: release.notes),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'later'),
            child: const Text('بعدين'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'update'),
            child: const Text('نزّل التحديث'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'later') {
      await widget.c.dismissOptionalUpdate();
    } else if (action == 'update') {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => UpdateSettingsPage(c: widget.c)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.c,
      builder: (context, _) {
        if (!widget.c.loading && widget.c.hasForcedUpdate) {
          return Scaffold(
            body: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Image.asset('assets/logo.png',
                              width: 96, height: 96, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)),
                        ),
                        const SizedBox(height: 12),
                        UpdatePanel(c: widget.c, forced: true),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }
        return widget.child;
      },
    );
  }
}

class AdminReleasesSection extends StatelessWidget {
  final AppController c;
  const AdminReleasesSection({super.key, required this.c});

  Future<void> _editRelease(
    BuildContext context, [
    AppReleaseInfo? existing,
  ]) async {
    final version = TextEditingController(
        text: existing?.version.version ?? c.currentAppVersion.version);
    final build = TextEditingController(
        text: '${existing?.version.build ?? c.currentAppVersion.build}');
    final minVersion = TextEditingController(
        text: existing?.minSupportedVersion?.version ?? '0.2.0');
    final minBuild = TextEditingController(
        text: '${existing?.minSupportedVersion?.build ?? 2}');
    final url = TextEditingController(text: existing?.downloadUrl ?? '');
    final sha = TextEditingController(text: existing?.sha256 ?? '');
    final size =
        TextEditingController(text: existing?.sizeBytes?.toString() ?? '');
    final noteControllers = {
      for (final category in ReleaseNoteCategory.values)
        category: TextEditingController(
          text: (existing?.notes ?? const [])
              .where((n) => n.category == category)
              .map((n) => n.text)
              .join('\n'),
        ),
    };
    var force = existing?.forceUpdate ?? false;
    var published = existing?.published ?? false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(existing == null ? 'إضافة إصدار تطبيق' : 'تعديل إصدار'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: version,
                        decoration: const InputDecoration(labelText: 'الإصدار'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: build,
                        keyboardType: TextInputType.number,
                        decoration:
                            const InputDecoration(labelText: 'رقم البناء'),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: minVersion,
                        decoration:
                            const InputDecoration(labelText: 'أقل إصدار مدعوم'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: minBuild,
                        keyboardType: TextInputType.number,
                        decoration:
                            const InputDecoration(labelText: 'أقل بناء مدعوم'),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  TextField(
                    controller: url,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'رابط APK العام',
                      helperText:
                          'استخدم ohda-releases العام أو Cloudflare، مش ريبو الكود الخاص',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: sha,
                    decoration: const InputDecoration(labelText: 'SHA-256'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: size,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: 'الحجم بالبايت'),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('تحديث إجباري'),
                    value: force,
                    onChanged: (v) => setLocal(() => force = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('منشور للمستخدمين'),
                    value: published,
                    onChanged: (v) => setLocal(() => published = v),
                  ),
                  for (final category in ReleaseNoteCategory.values) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: noteControllers[category],
                      minLines: 1,
                      maxLines: 4,
                      decoration: InputDecoration(
                        labelText: 'ملاحظات: ${category.label}',
                        helperText: 'كل سطر ملاحظة لوحده',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('احفظ الإصدار'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;

    try {
      final notes = <ReleaseNote>[];
      for (final category in ReleaseNoteCategory.values) {
        for (final line in noteControllers[category]!.text.split('\n')) {
          if (line.trim().isNotEmpty) {
            notes.add(ReleaseNote(category, line.trim()));
          }
        }
      }
      // أرقام عربية/فارسية في البناء/الحجم تتقرأ صح، والمكتوب غلط
      // يترفض بدل ما يبقى صفر أو «غير معروف» بصمت في إصدار منشور.
      int? releaseInt(String text, String label) {
        if (text.trim().isEmpty) return null;
        final value = parseArabicInt(text);
        if (value == null || value < 0) {
          throw AppUpdateException('اكتب $label صح');
        }
        return value;
      }

      final release = AppReleaseInfo(
        id: existing?.id,
        version: AppVersion.parse(
          version.text,
          buildOverride: releaseInt(build.text, 'رقم البناء'),
        ),
        minSupportedVersion: minVersion.text.trim().isEmpty
            ? null
            : AppVersion.parse(
                minVersion.text,
                buildOverride: releaseInt(minBuild.text, 'أقل بناء مدعوم'),
              ),
        forceUpdate: force,
        downloadUrl: url.text.trim(),
        sha256: sha.text.trim().toLowerCase(),
        sizeBytes: releaseInt(size.text, 'الحجم بالبايت'),
        notes: notes,
        published: published,
      );
      final err = await c.adminSaveAppRelease(release);
      if (context.mounted) {
        showMsg(context, err ?? 'اتحفظ إصدار التطبيق', error: err != null);
      }
    } catch (e) {
      if (context.mounted) {
        showMsg(context, e.toString(), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          'إصدارات التطبيق والتحديثات',
          action: BusyFilledButton(
            busy: c.isBusyPrefix('app-release-'),
            onPressed: () => _editRelease(context),
            icon: const Icon(Icons.add),
            label:
                Text(c.isBusyPrefix('app-release-') ? 'جارٍ التأكيد' : 'إصدار'),
          ),
        ),
        if (c.appReleases.isEmpty)
          const Card(
            child: ListTile(
              leading: Icon(Icons.system_update_outlined),
              title: Text('مفيش إصدارات محفوظة في Supabase'),
              subtitle: Text(
                  'أول إصدار هيتضاف تلقائيًا من workflow أو ضيفه يدويًا من هنا.'),
            ),
          )
        else
          for (final release in c.appReleases)
            Card(
              child: ListTile(
                leading: Icon(release.published
                    ? Icons.cloud_done_outlined
                    : Icons.cloud_off_outlined),
                title: Text(
                  'عهدة ${release.version.full}'
                  '${release.forceUpdate ? ' • إجباري' : ''}'
                  '${release.published ? ' • منشور' : ' • مسودة'}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  'أقل مدعوم ${release.minSupportedVersion?.full ?? 'غير محدد'}'
                  ' • ${fmtBytes(release.sizeBytes)}\n${release.downloadUrl}'
                  '${c.isBusy('app-release-${release.version.full}') || c.isBusy('app-release-delete-${release.id}') ? '\nجارٍ التأكيد' : ''}',
                ),
                isThreeLine: true,
                trailing: PopupMenuButton<String>(
                  enabled: !c.isBusy('app-release-${release.version.full}') &&
                      !c.isBusy('app-release-delete-${release.id}'),
                  onSelected: (value) async {
                    if (value == 'edit') {
                      await _editRelease(context, release);
                    } else if (value == 'toggle') {
                      final updated = AppReleaseInfo(
                        id: release.id,
                        version: release.version,
                        minSupportedVersion: release.minSupportedVersion,
                        forceUpdate: release.forceUpdate,
                        downloadUrl: release.downloadUrl,
                        sha256: release.sha256,
                        sizeBytes: release.sizeBytes,
                        notes: release.notes,
                        published: !release.published,
                        publishedAt: release.publishedAt,
                        source: release.source,
                      );
                      final err = await c.adminSaveAppRelease(updated);
                      if (context.mounted) {
                        showMsg(
                          context,
                          err ??
                              (updated.published
                                  ? 'اتنشر الإصدار'
                                  : 'اتسحب الإصدار من النشر'),
                          error: err != null,
                        );
                      }
                    } else if (value == 'delete') {
                      final confirmed = await confirmDialog(
                        context,
                        'حذف إصدار',
                        'تحذف بيانات إصدار ${release.version.full} من Supabase؟ ملف APK نفسه مش هيتمسح.',
                        'احذف',
                      );
                      if (!confirmed || !context.mounted) return;
                      final err = await c.adminDeleteAppRelease(release);
                      if (context.mounted) {
                        showMsg(context, err ?? 'اتحذف الإصدار',
                            error: err != null);
                      }
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('تعديل')),
                    PopupMenuItem(
                      value: 'toggle',
                      child: Text(release.published ? 'إلغاء النشر' : 'نشر'),
                    ),
                    const PopupMenuItem(value: 'delete', child: Text('حذف')),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}
