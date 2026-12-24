/// سجل يومي مدمج: طلبات + توصيل + تحصيل/زيارات + مصاريف + فواتير + حركات،
/// مع ✅ متزامن / ⏳ بانتظار المزامنة، وتنقّل بين الأيام.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart';
import '../../screens.dart' show DailyPage;
import '../../shared_widgets/app_widgets.dart';

class _Entry {
  final DateTime at;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool pending;
  const _Entry(this.at, this.icon, this.title, this.subtitle, this.pending);
}

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});
  @override
  ConsumerState<HistoryScreen> createState() => _State();
}

class _State extends ConsumerState<HistoryScreen> {
  DateTime day = cairoNow();

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final repId = c.me?.userId ?? '';
    bool mine(String id) => c.isManager || id == repId;
    final entries = <_Entry>[];

    for (final o in c.orders) {
      if (!mine(o.repId) || !sameDay(o.createdAt, day)) continue;
      entries.add(_Entry(
        o.createdAt,
        Icons.shopping_bag_outlined,
        'طلب — ${o.customerName} • ${fmtMoney2(o.totalPiasters)}',
        '${o.isCancelled ? 'ملغي' : PaymentTypes.labels[o.paymentType] ?? o.paymentType} • مدفوع ${fmtMoney2(o.paidPiasters)}'
            '${o.oldDebtCollectedPiasters > 0 ? ' • تحصيل قديم ${fmtMoney2(o.oldDebtCollectedPiasters)}' : ''}'
            '${o.syncError != null ? '\n${o.syncError}' : ''}',
        o.pendingSync,
      ));
    }
    for (final d in c.deliveryOrders) {
      final at = d.deliveredAt ?? d.createdAt;
      if (!mine(d.repId) || !sameDay(at, day)) continue;
      entries.add(_Entry(
        at,
        Icons.local_shipping_outlined,
        '${d.isCancelled ? 'توصيل ملغي' : d.isOpen ? 'طلب توصيل' : 'توصيل اتسلّم'} — ${d.customerName} • ${fmtMoney2(d.totalPiasters)}',
        d.conflictError ??
            (d.isOpen
                ? 'بانتظار التسليم — لا يخصم عهدة'
                : '${PaymentTypes.labels[d.paymentType] ?? ''} • محصّل ${fmtMoney2(d.paidPiasters)}'),
        d.pendingSync,
      ));
    }
    for (final v in c.routeVisits) {
      if (!mine(v.repId) || !sameDay(v.createdAt, day)) continue;
      if (v.outcome == 'ordered' || v.outcome == 'purchased') continue;
      entries.add(_Entry(
        v.createdAt,
        v.outcome == 'collected'
            ? Icons.payments_outlined
            : Icons.event_busy_outlined,
        '${v.outcome == 'collected' ? 'تحصيل' : 'زيارة بلا شراء'} — ${v.customerName}',
        v.reason ?? v.note ?? '',
        v.pendingSync,
      ));
    }
    for (final e in c.expenses) {
      if (!mine(e.repId) || !sameDay(e.createdAt, day)) continue;
      entries.add(_Entry(
        e.createdAt,
        Icons.receipt_outlined,
        'مصروف ${ExpenseCategories.labels[e.category] ?? e.category} • ${fmtMoney2(e.amountPiasters)}',
        e.note ?? '',
        e.pendingSync,
      ));
    }
    for (final inv in c.invoices) {
      if (!mine(inv.repId) || !sameDay(inv.date, day)) continue;
      entries.add(_Entry(
        inv.date,
        Icons.description_outlined,
        'فاتورة — ${inv.shopName} • ${fmtMoney2(inv.totalPiasters)}',
        '${inv.status.label} • مدفوع ${fmtMoney2(inv.paidPiasters)}',
        inv.pendingSync,
      ));
    }
    for (final m in c.movements) {
      if (!mine(m.repId) || !sameDay(m.createdAt, day)) continue;
      entries.add(_Entry(
        m.createdAt,
        Icons.swap_horiz_outlined,
        '${m.type.label} — ${c.productById(m.productId)?.name ?? ''} ${fmtQty2(m.quantity)}',
        m.customerName ?? m.note ?? '',
        m.pendingSync,
      ));
    }
    entries.sort((a, b) => b.at.compareTo(a.at));
    final isToday = sameDay(day, cairoNow());

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'اليوم اللي قبله',
                icon: const Icon(Icons.chevron_right),
                onPressed: () =>
                    setState(() => day = day.subtract(const Duration(days: 1))),
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(isToday ? 'النهارده' : fmtDateShort(day),
                        style: Theme.of(context).textTheme.titleLarge),
                    Text(fmtDateShort(day),
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'اليوم اللي بعده',
                icon: const Icon(Icons.chevron_left),
                onPressed: isToday
                    ? null
                    : () =>
                        setState(() => day = day.add(const Duration(days: 1))),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Chip(
                  avatar: const Text('✅'),
                  label: Text(
                      '${entries.where((e) => !e.pending).length} متزامن')),
              Chip(
                  avatar: const Text('⏳'),
                  label: Text(
                      '${entries.where((e) => e.pending).length} بانتظار المزامنة')),
              ActionChip(
                avatar: const Icon(Icons.calendar_month_outlined, size: 18),
                label: const Text('السجل اليومي والإقفال'),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: const Text('اليومية')),
                      body: DailyPage(c: c),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (c.sync.rejected.isNotEmpty) ...[
            const SectionHeader(title: 'عمليات مرفوضة — محتاجة قرارك'),
            for (final op in c.sync.rejected) ...[
              Card(
                child: ListTile(
                  leading:
                      const Icon(Icons.error_outline, color: AppColors.danger),
                  title: Text(SyncOpTypes.labels[op.type] ?? op.type),
                  subtitle: Text(
                      '${op.lastError ?? 'اترفضت من السيرفر'}\n${fmtDateShort(op.createdAt)} ${fmtTime12(op.createdAt)}'),
                  isThreeLine: true,
                  trailing: Wrap(spacing: 4, children: [
                    IconButton(
                      tooltip: 'إعادة محاولة',
                      icon: const Icon(Icons.refresh),
                      onPressed: () => c.sync.retryRejected(op.clientOpId),
                    ),
                    IconButton(
                      tooltip: 'إخفاء بعد المراجعة',
                      icon: const Icon(Icons.close),
                      onPressed: () => c.sync.dismissRejected(op.clientOpId),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
          if (c.sync.state.pendingCount > 0) ...[
            Card(
              child: ListTile(
                leading:
                    const Icon(Icons.schedule_outlined, color: AppColors.amber),
                title:
                    Text('${c.sync.state.pendingCount} عملية بانتظار المزامنة'),
                subtitle: const Text(
                    'بالترتيب. لو اتزامنت بكره هتقع بتاريخ يوم المزامنة بتوقيت القاهرة.'),
                trailing: IconButton(
                  tooltip: 'مزامنة دلوقتي',
                  icon: const Icon(Icons.sync),
                  onPressed: () => c.sync.flush(),
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 14),
          if (entries.isEmpty)
            const EmptyView(
                icon: Icons.history_outlined,
                title: 'مفيش حاجة في اليوم ده',
                subtitle: 'الطلبات والمصاريف والفواتير هتظهر هنا.')
          else
            for (var i = 0; i < entries.length; i++) ...[
              Card(
                child: ListTile(
                  leading: Icon(entries[i].icon,
                      color: entries[i].pending
                          ? AppColors.amber
                          : AppColors.navy),
                  title: Text(entries[i].title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                      '${entries[i].subtitle}\n${fmtTime12(entries[i].at)}'),
                  isThreeLine: true,
                  trailing: Text(entries[i].pending ? '⏳' : '✅',
                      style: const TextStyle(fontSize: 18)),
                ),
              ).staggerIn(i),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}
