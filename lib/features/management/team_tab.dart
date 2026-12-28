/// الفريق والمناديب: بحث، زر دعوة واحد (Bottom Sheet: كود 48 ساعة
/// أو إيميل)، كروت اسم/إيميل/شارات دور وحالة، والصلاحيات في ⋮
/// Bottom Sheet آمن:
/// - المندوب: عرض فقط.
/// - مدير النشاط: تفعيل/إيقاف المناديب فقط (لا نفسه ولا المدراء).
/// - السوبر أدمن: ترقية/تنزيل، تفعيل/إيقاف، منح/سحب سوبر — بتأكيد،
///   ولا يمسّ حسابه هو (لا تنزيل ولا إيقاف ولا سحب سوبر عن نفسه).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';
import 'invite_sheet.dart';

class TeamTab extends ConsumerStatefulWidget {
  const TeamTab({super.key});
  @override
  ConsumerState<TeamTab> createState() => _TeamTabState();
}

class _TeamTabState extends ConsumerState<TeamTab> {
  String _query = '';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// إيميلات معروفة من نظرة السوبر (admin_overview) لو متاحة.
  Map<String, String> _knownEmails(AppController c) {
    final users = (c.adminOverview?['users'] as List?) ?? const [];
    return {
      for (final u in users)
        if (u is Map && (u['email']?.toString().isNotEmpty ?? false))
          u['id'].toString(): u['email'].toString(),
    };
  }

  Set<String> _superIds(AppController c) {
    final users = (c.adminOverview?['users'] as List?) ?? const [];
    return {
      for (final u in users)
        if (u is Map && u['is_super_admin'] == true) u['id'].toString(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return const EmptyView(
        icon: Icons.lock_outline,
        title: 'الفريق والمناديب للمدير بس',
        subtitle: 'المندوب بيتابع شغله من تبويباته الأساسية.',
      );
    }
    final emails = _knownEmails(c);
    final supers = _superIds(c);
    String emailOf(Member m) =>
        m.email ??
        emails[m.userId] ??
        (m.userId == c.me?.userId ? (c.currentEmail ?? '') : '');
    bool isSuperMember(Member m) =>
        supers.contains(m.userId) ||
        (m.userId == c.me?.userId && c.isSuperAdmin);

    final q = _query.trim();
    bool matches(String text) => arabicSearchMatches(text, q);
    final members = c.members
        .where((m) => matches(m.displayName) || matches(emailOf(m)))
        .toList()
      ..sort((a, b) {
        int rank(Member m) => isSuperMember(m)
            ? 0
            : m.role == Role.supplier
                ? 1
                : 2;
        final byRank = rank(a).compareTo(rank(b));
        return byRank != 0 ? byRank : a.displayName.compareTo(b.displayName);
      });
    final invites = c.pendingRepInvites
        .where((inv) => matches(inv['email']?.toString() ?? ''))
        .toList();

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'دوّر بالاسم أو الإيميل',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'مسح البحث',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(() {
                              _query = '';
                              _search.clear();
                            }),
                          ),
                  ),
                ),
              ),
              if (c.isManagerOnly) ...[
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: () => showInviteRepSheet(context),
                  icon: const Icon(Icons.person_add_outlined),
                  label: const Text('دعوة'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          if (members.isEmpty && invites.isEmpty)
            EmptyView(
              icon: Icons.people_outline,
              title: q.isEmpty ? 'لسه مفيش فريق' : 'مفيش نتيجة للبحث',
              subtitle: q.isEmpty
                  ? 'ادعُ أول مندوب بكود 48 ساعة أو بإيميله.'
                  : 'جرّب اسم أو إيميل تاني.',
            )
          else ...[
            for (final m in members) ...[
              _MemberCard(
                member: m,
                email: emailOf(m),
                isSuperMember: isSuperMember(m),
                isMe: m.userId == c.me?.userId,
                onPermissions: () => _showPermissions(
                    context, c, m, emailOf(m), isSuperMember(m)),
              ).staggerIn(members.indexOf(m)),
              const SizedBox(height: 10),
            ],
            for (final inv in invites) ...[
              Card(
                child: ListTile(
                  leading: const Icon(Icons.mark_email_unread_outlined,
                      color: AppColors.amber),
                  title: Text(inv['email']?.toString() ?? '',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(inv['pending'] == true
                      ? 'دعوة معلقة — لسه ما سجلش'
                      : 'اتفعّلت الدعوة'),
                  trailing: inv['pending'] == true && c.isManagerOnly
                      ? BusyIconButton(
                          busy: c.isBusyPrefix(
                              'admin-manager_cancel_rep_invite-${inv['id']}'),
                          tooltip: 'إلغاء الدعوة',
                          icon: const Icon(Icons.close),
                          onPressed: () async {
                            final err = await c
                                .managerCancelRepInvite(inv['id'].toString());
                            if (context.mounted) {
                              showAppMsg(context, err ?? 'اتلغت الدعوة',
                                  error: err != null);
                            }
                          },
                        )
                      : const _Badge(label: 'دعوة', color: AppColors.amber),
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _showPermissions(BuildContext context, AppController c, Member m,
      String email, bool memberIsSuper) {
    return showAppSheet<void>(
      context,
      _PermissionsSheet(member: m, email: email, memberIsSuper: memberIsSuper),
    );
  }
}

class _Badge extends StatelessWidget {
  final String label;
  final Color color;
  const _Badge({required this.label, required this.color});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsetsDirectional.fromSTEB(9, 4, 9, 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(label,
            maxLines: 1,
            style: TextStyle(
                color: color, fontWeight: FontWeight.w700, fontSize: 12)),
      );
}

class _MemberCard extends StatelessWidget {
  final Member member;
  final String email;
  final bool isSuperMember;
  final bool isMe;
  final VoidCallback onPermissions;
  const _MemberCard({
    required this.member,
    required this.email,
    required this.isSuperMember,
    required this.isMe,
    required this.onPermissions,
  });

  @override
  Widget build(BuildContext context) {
    final roleLabel = isSuperMember
        ? 'سوبر أدمن'
        : member.role == Role.supplier
            ? 'مدير'
            : 'مندوب';
    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 6, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              backgroundColor: AppColors.navy.withValues(alpha: 0.08),
              child: Icon(
                  isSuperMember
                      ? Icons.admin_panel_settings_outlined
                      : member.role == Role.supplier
                          ? Icons.warehouse_outlined
                          : Icons.local_shipping_outlined,
                  color: AppColors.navy),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      isMe ? '${member.displayName} (إنت)' : member.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 16)),
                  const SizedBox(height: 2),
                  Text(email.isEmpty ? 'الإيميل غير متاح' : email,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: email.isEmpty ? null : TextDirection.ltr,
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    _Badge(
                        label: roleLabel,
                        color:
                            isSuperMember ? AppColors.amber : AppColors.navy),
                    _Badge(
                        label: member.active ? 'نشط' : 'موقوف',
                        color: member.active
                            ? AppColors.emerald
                            : AppColors.danger),
                  ]),
                ],
              ),
            ),
            IconButton(
              tooltip: 'صلاحيات ${member.displayName}',
              icon: const Icon(Icons.more_vert),
              onPressed: onPermissions,
            ),
          ],
        ),
      ),
    );
  }
}

class _PermissionsSheet extends ConsumerWidget {
  final Member member;
  final String email;
  final bool memberIsSuper;
  const _PermissionsSheet(
      {required this.member, required this.email, required this.memberIsSuper});

  Future<bool> _confirm(
      BuildContext context, String title, String body, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final isMe = member.userId == c.me?.userId;
    final businessId = c.business?.id ?? '';
    final roleLabel = memberIsSuper
        ? 'سوبر أدمن'
        : member.role == Role.supplier
            ? 'مدير النشاط'
            : 'مندوب';

    Future<void> run(Future<String?> action, String done) async {
      final err = await action;
      if (!context.mounted) return;
      if (err == null) Navigator.pop(context);
      showAppMsg(context, err ?? done, error: err != null);
    }

    Widget actionTile({
      required IconData icon,
      required String title,
      required String subtitle,
      required bool busy,
      required VoidCallback? onTap,
      Color? color,
    }) {
      return Card(
        child: ListTile(
          leading: Icon(icon, color: color),
          title: Text(title),
          subtitle: Text(subtitle),
          trailing: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.4))
              : null,
          onTap: busy ? null : onTap,
        ),
      );
    }

    final tiles = <Widget>[];
    if (c.isSuperAdmin && !isMe) {
      if (member.role != Role.supplier) {
        tiles.add(actionTile(
          icon: Icons.arrow_upward,
          title: 'ارفع لمدير',
          subtitle: 'يقدر يدير النشاط والمناديب والمنتجات',
          busy: c.isBusyPrefix('admin-admin_promote_manager-${member.userId}'),
          onTap: () async {
            if (await _confirm(
                context,
                'رفع لمدير؟',
                '${member.displayName} هيبقى مدير نشاط بصلاحيات كاملة على النشاط ده.',
                'ارفع لمدير')) {
              await run(c.adminPromote(member.userId, businessId), 'بقى مدير');
            }
          },
        ));
      } else {
        tiles.add(actionTile(
          icon: Icons.arrow_downward,
          title: 'نزّل لمندوب',
          subtitle: 'يفقد صلاحيات إدارة النشاط',
          busy: c.isBusyPrefix('admin-admin_demote_manager-${member.userId}'),
          onTap: () async {
            if (await _confirm(
                context,
                'تنزيل لمندوب؟',
                '${member.displayName} هيفقد صلاحيات المدير ويرجع مندوب.',
                'نزّل لمندوب')) {
              await run(c.adminDemote(member.userId, businessId), 'بقى مندوب');
            }
          },
        ));
      }
      tiles.add(actionTile(
        icon: member.active ? Icons.block_outlined : Icons.check_circle_outline,
        title: member.active ? 'إيقاف العضو' : 'تفعيل العضو',
        subtitle: member.active
            ? 'عملياته هتترفض طول ما هو موقوف'
            : 'يرجع يقدر يشتغل على النشاط',
        busy: c.isBusyPrefix('admin-admin_set_member_active-${member.userId}'),
        color: member.active ? AppColors.danger : AppColors.emerald,
        onTap: () async {
          if (await _confirm(
              context,
              member.active ? 'إيقاف العضو؟' : 'تفعيل العضو؟',
              member.active
                  ? '${member.displayName} مش هيقدر ينفذ عمليات لحد ما يتفعّل تاني.'
                  : '${member.displayName} هيرجع يقدر يشتغل على النشاط.',
              member.active ? 'إيقاف' : 'تفعيل')) {
            await run(
                c.adminSetMemberActive(
                    member.userId, businessId, !member.active),
                member.active ? 'اتوقف العضو' : 'اتفعّل العضو');
          }
        },
      ));
      tiles.add(actionTile(
        icon: Icons.admin_panel_settings_outlined,
        title: memberIsSuper ? 'سحب سوبر أدمن' : 'منح سوبر أدمن',
        subtitle: 'السوبر أدمن يدير كل النشاطات والصلاحيات والإصدارات',
        busy: c.isBusyPrefix('admin-admin_set_super_admin-${member.userId}'),
        color: AppColors.amber,
        onTap: () async {
          if (await _confirm(
              context,
              memberIsSuper ? 'سحب السوبر أدمن؟' : 'منح سوبر أدمن؟',
              'السوبر أدمن يقدر يدير كل النشاطات والصلاحيات. متأكد؟',
              'متأكد')) {
            await run(
                c.adminSetSuperAdmin(member.userId, !memberIsSuper), 'اتنفذت');
          }
        },
      ));
    } else if (c.isManagerOnly && !isMe && member.role == Role.rep) {
      tiles.add(actionTile(
        icon: member.active ? Icons.block_outlined : Icons.check_circle_outline,
        title: member.active ? 'إيقاف المندوب' : 'تفعيل المندوب',
        subtitle: member.active
            ? 'عملياته هتترفض طول ما هو موقوف'
            : 'يرجع يقدر يشتغل على النشاط',
        busy: c.isBusyPrefix('admin-manager_set_rep_active-${member.userId}'),
        color: member.active ? AppColors.danger : AppColors.emerald,
        onTap: () async {
          if (await _confirm(
              context,
              member.active ? 'إيقاف المندوب؟' : 'تفعيل المندوب؟',
              member.active
                  ? '${member.displayName} مش هيقدر ينفذ عمليات لحد ما تفعّله تاني.'
                  : '${member.displayName} هيرجع يقدر يشتغل على النشاط.',
              member.active ? 'إيقاف' : 'تفعيل')) {
            await run(c.managerSetRepActive(member.userId, !member.active),
                member.active ? 'اتوقف المندوب' : 'اتفعّل المندوب');
          }
        },
      ));
    }

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(member.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge),
                    Text(
                        '${email.isEmpty ? 'الإيميل غير متاح' : email} • $roleLabel • ${member.active ? 'نشط' : 'موقوف'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'إغلاق',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (tiles.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(children: [
                  const Icon(Icons.lock_outline, color: AppColors.amber),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text(isMe
                          ? 'ده حسابك — صلاحياتك ما تتعدلش من هنا.'
                          : c.isManagerOnly
                              ? 'تعديل صلاحيات المدراء والسوبر أدمن للسوبر أدمن بس.'
                              : 'تعديل الصلاحيات لمدير النشاط أو السوبر أدمن بس.')),
                ]),
              ),
            )
          else
            for (var i = 0; i < tiles.length; i++) ...[
              tiles[i],
              if (i != tiles.length - 1) const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}
