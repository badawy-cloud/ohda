/// دفتر آجل العميل (customer_ledger) — قسم معياري يتركّب جوه ملف العميل
/// وشاشة دفتر مستقلة للمدير من إدارة النشاط.
///
/// خصوصية ملزمة: تفاصيل الدفتر (حركات/ملاحظات/تعديلات/رصيد افتتاحي)
/// للمدير والسوبر فقط — RLS على السيرفر و`ledger` لا تُحمَّل للمندوب أصلًا.
/// المندوب يشوف إجمالي الآجل الحالي فقط، حتى لو وصلت قيود محليًا لأي سبب.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../data/models/operations.dart';
import '../../shared_widgets/app_widgets.dart';

const ledgerTypeLabels = {
  'sale': 'طلب آجل',
  'order': 'طلب آجل',
  'cancellation': 'إلغاء طلب',
  'collection': 'تحصيل',
  'adjustment': 'تعديل دين',
  'delivery': 'توصيل آجل',
  'opening': 'رصيد افتتاحي',
  'opening_balance': 'رصيد افتتاحي',
  'edit_reversal': 'عكس تعديل فاتورة',
  'edit_sale': 'بيع بعد تعديل فاتورة',
  'edit_collection': 'تحصيل بعد تعديل فاتورة',
};

/// شكل حركة الدفتر: سهم ولون حسب معناها.
/// دين بيزيد (طلب/توصيل) أحمر، تعديل دين يدوي برتقالي،
/// تحصيل/نقصان أخضر، رصيد افتتاحي رمادي.
class LedgerMovementStyle {
  final Color color;
  final IconData icon;
  final String label;
  const LedgerMovementStyle(this.color, this.icon, this.label);
}

LedgerMovementStyle ledgerMovementStyle(String type, int amountPiasters) {
  final label = ledgerTypeLabels[type] ?? type;
  if (type == 'opening' || type == 'opening_balance') {
    return LedgerMovementStyle(
      AppColors.muted,
      amountPiasters < 0 ? Icons.arrow_downward : Icons.arrow_upward,
      label,
    );
  }
  if (amountPiasters == 0) {
    return LedgerMovementStyle(AppColors.muted, Icons.arrow_forward, label);
  }
  if (amountPiasters < 0 || type == 'collection' || type == 'edit_collection') {
    return LedgerMovementStyle(AppColors.emerald, Icons.arrow_downward, label);
  }
  if (type == 'adjustment') {
    return LedgerMovementStyle(AppColors.amber, Icons.arrow_upward, label);
  }
  return LedgerMovementStyle(AppColors.danger, Icons.arrow_upward, label);
}

/// الرصيد بعد كل قيد، بنفس ترتيب [entriesDesc] (الأحدث أولًا).
/// القيد المخزّن `balanceAfterPiasters` هو المرجع؛ ولو ناقص (قيد محلي
/// لسه ما اتزامنش) بنكمله بالرجوع من الآجل الحالي للعميل.
List<int> ledgerDisplayBalances(
  List<LedgerEntry> entriesDesc,
  int Function(String customerId) currentDebtOf,
) {
  final running = <String, int>{};
  final out = <int>[];
  for (final e in entriesDesc) {
    final anchor =
        running.putIfAbsent(e.customerId, () => currentDebtOf(e.customerId));
    final shown = e.balanceAfterPiasters ?? anchor;
    out.add(shown);
    running[e.customerId] = shown - e.amountPiasters;
  }
  return out;
}

/// سطر حركة واحدة في الدفتر. للمدير/السوبر فقط — لا يُعرض للمندوب.
class LedgerMovementTile extends StatelessWidget {
  final LedgerEntry entry;
  final int balanceAfterPiasters;
  final bool showCustomerName;
  final String? actorName;

  const LedgerMovementTile({
    super.key,
    required this.entry,
    required this.balanceAfterPiasters,
    this.showCustomerName = false,
    this.actorName,
  });

  @override
  Widget build(BuildContext context) {
    final style = ledgerMovementStyle(entry.type, entry.amountPiasters);
    final signed =
        '${entry.amountPiasters > 0 ? '+' : ''}${fmtMoney2(entry.amountPiasters)}';
    final details = [
      if ((entry.note ?? '').isNotEmpty) entry.note!,
      if (actorName != null) 'بواسطة $actorName',
      '${fmtDateShort(entry.createdAt)} ${fmtTime12(entry.createdAt)}',
    ].join(' • ');
    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: style.color.withValues(alpha: 0.12),
              child: Icon(style.icon, size: 20, color: style.color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    showCustomerName
                        ? '${style.label} — ${entry.customerName}'
                        : style.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(details,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsetsDirectional.fromSTEB(8, 3, 8, 3),
                    decoration: BoxDecoration(
                      color: AppColors.navy.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'الرصيد بعدها ${fmtMoney2(balanceAfterPiasters)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.navy,
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              signed,
              style: TextStyle(
                color: style.color,
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// قسم «دفتر الآجل» جوه ملف العميل.
/// مدير/سوبر: الحركات كلها بأسهم ملونة والرصيد بعد كل حركة.
/// مندوب: إجمالي الآجل الحالي فقط — بلا أي تفاصيل محظورة.
class CustomerLedgerSection extends ConsumerWidget {
  final Customer customer;
  const CustomerLedgerSection({super.key, required this.customer});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionHeader(title: 'دفتر الآجل'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const CircleAvatar(
                    radius: 20,
                    backgroundColor: Color(0x1464748B),
                    child: Icon(Icons.lock_outline,
                        size: 20, color: AppColors.muted),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('إجمالي الآجل الحالي',
                            style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 2),
                        Text(
                          'تفاصيل حركات الدفتر للمدير بس — إنت شايف الإجمالي، '
                          'وطلباتك وتحصيلاتك باينة تحت في ملف العميل.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 8),
                        DebtChip(debt: customer.currentDebtPiasters),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    final entries = c.ledger.where((e) => e.customerId == customer.id).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final balances =
        ledgerDisplayBalances(entries, (_) => customer.currentDebtPiasters);
    String? actorOf(LedgerEntry e) {
      final id = e.createdBy;
      if (id == null || id.isEmpty) return null;
      return c.members.any((m) => m.userId == id) ? c.memberName(id) : null;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          title: 'دفتر الآجل',
          action: entries.isEmpty
              ? null
              : Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text('${entries.length} حركة'),
                ),
        ),
        if (entries.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                  'الدفتر فاضي لسه — الطلبات والتحصيلات والتعديلات هتتسجل هنا.'),
            ),
          )
        else
          for (var i = 0; i < entries.length; i++) ...[
            LedgerMovementTile(
              entry: entries[i],
              balanceAfterPiasters: balances[i],
              actorName: actorOf(entries[i]),
            ).staggerIn(i),
            const SizedBox(height: 10),
          ],
      ],
    );
  }
}

/// شاشة الدفتر المستقلة (من إدارة النشاط) — مدير/سوبر فقط.
class LedgerScreen extends ConsumerWidget {
  final String? customerId;
  const LedgerScreen({super.key, this.customerId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return Scaffold(
        appBar: AppBar(title: const Text('دفتر الآجل')),
        body: const EmptyView(
            icon: Icons.lock_outline,
            title: 'الدفتر للمدير بس',
            subtitle: 'المندوب بيشوف إجمالي الآجل الحالي للعميل فقط.'),
      );
    }
    final customer = customerId == null ? null : c.customerById(customerId!);
    final entries = c.ledger
        .where((e) => customerId == null || e.customerId == customerId)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final balances = ledgerDisplayBalances(
        entries, (id) => c.customerById(id)?.currentDebtPiasters ?? 0);

    return Scaffold(
      appBar: AppBar(
          title: Text(customer == null
              ? 'دفتر آجل العملاء'
              : 'دفتر الآجل — ${customer.name}')),
      body: ContentWidth(
        maxWidth: AppSpacing.maxFormWidth + 160,
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 32),
          children: [
            if (customer != null) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      const Expanded(child: Text('إجمالي الآجل الحالي')),
                      DebtChip(debt: customer.currentDebtPiasters),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (entries.isEmpty)
              const EmptyView(
                  icon: Icons.menu_book_outlined,
                  title: 'الدفتر فاضي',
                  subtitle: 'الطلبات والتحصيلات والتعديلات هتتسجل هنا.')
            else
              for (var i = 0; i < entries.length; i++) ...[
                LedgerMovementTile(
                  entry: entries[i],
                  balanceAfterPiasters: balances[i],
                  showCustomerName: customer == null,
                ).staggerIn(i),
                const SizedBox(height: 10),
              ],
          ],
        ),
      ),
    );
  }
}
