/// سجل يومي مدمج: طلبات + توصيل + تحصيل/زيارات + مصاريف + فواتير + حركات،
/// مع ✅ متزامن / ⏳ بانتظار المزامنة، وتنقّل بين الأيام.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart';
import '../../screens.dart' show DailyPage, InvoiceTile;
import '../../shared_widgets/app_widgets.dart';
import '../../shared_widgets/horizontal_filter_row.dart';
import '../customers/customer_detail_screen.dart';
import '../orders/delivery_screen.dart';
import '../orders/order_detail_screen.dart';

class _Entry {
  final DateTime at;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool pending;
  final String kind;
  final VoidCallback? onTap;
  const _Entry(this.at, this.icon, this.title, this.subtitle, this.pending,
      {this.kind = 'other', this.onTap});
}

Color _kindColor(String kind) => switch (kind) {
      'collect' => AppColors.emerald,
      'delivery' => AppColors.amber,
      'expenses' => AppColors.danger,
      'invoices' => AppColors.muted,
      _ => AppColors.navy,
    };

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});
  @override
  ConsumerState<HistoryScreen> createState() => _State();
}

class _State extends ConsumerState<HistoryScreen> {
  DateTime day = cairoNow();
  String query = '';
  String filter = 'all';
  final searchController = TextEditingController();

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final repId = c.me?.userId ?? '';
    bool mine(String id) => c.isManager || id == repId;
    final entries = <_Entry>[];

    for (final o in c.orders) {
      if (!mine(o.repId) || !onCairoDay(o.createdAt, day)) continue;
      entries.add(_Entry(
        o.createdAt,
        Icons.shopping_bag_outlined,
        'طلب — ${o.customerName} • ${fmtMoney2(o.totalPiasters)}',
        '${c.isManager ? '${c.memberName(o.repId)} • ' : ''}${o.isCancelled ? 'ملغي' : PaymentTypes.labels[o.paymentType] ?? o.paymentType} • مدفوع ${fmtMoney2(o.paidPiasters)}'
            '${o.oldDebtCollectedPiasters > 0 ? ' • تحصيل قديم ${fmtMoney2(o.oldDebtCollectedPiasters)}' : ''}'
            '${o.syncError != null ? '\n${o.syncError}' : ''}',
        o.pendingSync,
        kind: 'orders',
        onTap: () => Navigator.push(
            context, sharedAxisRoute(OrderDetailScreen(orderId: o.id))),
      ));
    }
    for (final d in c.deliveryOrders) {
      final at = d.deliveredAt ?? d.createdAt;
      if (!mine(d.repId) || !onCairoDay(at, day)) continue;
      entries.add(_Entry(
        at,
        Icons.local_shipping_outlined,
        '${d.isCancelled ? 'توصيل ملغي' : d.isOpen ? 'طلب توصيل' : 'توصيل اتسلّم'} — ${d.customerName} • ${fmtMoney2(d.totalPiasters)}',
        (c.isManager ? '${c.memberName(d.repId)} • ' : '') +
            (d.conflictError ??
                (d.isOpen
                    ? 'بانتظار التسليم — لا يخصم عهدة'
                    : '${PaymentTypes.labels[d.paymentType] ?? ''} • محصّل ${fmtMoney2(d.paidPiasters)}')),
        d.pendingSync,
        kind: 'delivery',
        onTap: () => Navigator.push(
            context, sharedAxisRoute(DeliveryDetailScreen(deliveryId: d.id))),
      ));
    }
    for (final v in c.routeVisits) {
      if (!mine(v.repId) || !onCairoDay(v.createdAt, day)) continue;
      if (v.outcome == 'ordered' || v.outcome == 'purchased') continue;
      entries.add(_Entry(
        v.createdAt,
        v.outcome == 'collected'
            ? Icons.payments_outlined
            : Icons.event_busy_outlined,
        '${v.outcome == 'collected' ? 'تحصيل' : 'زيارة بلا شراء'} — ${v.customerName}',
        v.reason ?? v.note ?? '',
        v.pendingSync,
        kind: 'collect',
        onTap: () => Navigator.push(context,
            sharedAxisRoute(CustomerDetailScreen(customerId: v.customerId))),
      ));
    }
    for (final e in c.expenses) {
      if (!mine(e.repId) || !onCairoDay(e.createdAt, day)) continue;
      entries.add(_Entry(
        e.createdAt,
        Icons.receipt_outlined,
        'مصروف ${ExpenseCategories.labels[e.category] ?? e.category} • ${fmtMoney2(e.amountPiasters)}',
        e.note ?? '',
        e.pendingSync,
        kind: 'expenses',
      ));
    }
    for (final inv in c.invoices) {
      if (!mine(inv.repId) || !sameDay(inv.date, day)) continue;
      entries.add(_Entry(
        inv.date,
        Icons.description_outlined,
        'فاتورة محل يدوية — ${inv.shopName} • ${fmtMoney2(inv.totalPiasters)}',
        !inv.countsInTotals
            ? '${inv.status.label}${inv.reviewNote != null && inv.reviewNote!.isNotEmpty ? ' — ${inv.reviewNote}' : ''}'
            : inv.isUnsettled
                ? 'لسه ما اتسوتش — اضغط للتسوية'
                : inv.isSettled
                    ? 'اتسوت • مدفوع ${fmtMoney2(inv.paidPiasters)} • آجل ${fmtMoney2(inv.remainingPiasters)}'
                    : '${inv.status.label} • مدفوع ${fmtMoney2(inv.paidPiasters)}',
        inv.pendingSync,
        kind: 'invoices',
        onTap: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => Padding(
            padding: const EdgeInsets.all(12),
            child: InvoiceTile(c: c, inv: inv),
          ),
        ),
      ));
    }
    // التحصيل المستقل بيتسجل حركة + زيارة بنفس clientOpId؛ الزيارة
    // ظاهرة فوق بالمبلغ، فالحركة ما تتكررش هنا كـ«تحصيل — 0».
    // صف حركة السيرفر client_op_id بتاعه مبدوء بـ «collect:»
    // فبنقارن بالمعرّف الخام بعد شيل البادئة.
    final collectedVisitOps = {
      for (final v in c.routeVisits)
        if (v.outcome == 'collected' && v.clientOpId != null) v.clientOpId,
    };
    for (final m in c.movements) {
      if (!mine(m.repId) || !onCairoDay(m.createdAt, day)) continue;
      final bareOpId = m.clientOpId?.startsWith('collect:') ?? false
          ? m.clientOpId!.substring('collect:'.length)
          : m.clientOpId;
      if (m.type == MovementType.collection &&
          bareOpId != null &&
          collectedVisitOps.contains(bareOpId)) {
        continue;
      }
      final isCollection = m.type == MovementType.collection;
      entries.add(_Entry(
        m.createdAt,
        isCollection ? Icons.payments_outlined : Icons.swap_horiz_outlined,
        isCollection
            ? 'تحصيل — ${m.customerName ?? ''} • ${fmtMoney2(m.totalPiastersCalc)}'
            : '${m.type.label} — ${c.productById(m.productId)?.name ?? ''} ${fmtQty2(m.quantity)}',
        isCollection ? (m.note ?? '') : (m.customerName ?? m.note ?? ''),
        m.pendingSync,
        kind: isCollection ? 'collect' : 'movements',
      ));
    }
    entries.sort((a, b) => b.at.compareTo(a.at));
    final visibleEntries = entries.where((e) {
      if (filter != 'all' && e.kind != filter) return false;
      if (query.trim().isEmpty) return true;
      return arabicSearchMatches(e.title, query) ||
          arabicSearchMatches(e.subtitle, query);
    }).toList();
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
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ActionChip(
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
          ),
          const SizedBox(height: 12),
          TextField(
            controller: searchController,
            onChanged: (v) => setState(() => query = v),
            decoration: InputDecoration(
              hintText: 'دوّر في سجل اليوم بالعميل أو الصنف أو المبلغ',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'مسح البحث',
                      onPressed: () => setState(() {
                        query = '';
                        searchController.clear();
                      }),
                      icon: const Icon(Icons.close),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          HorizontalFilterRow(
            options: const {
              'all': 'الكل',
              'orders': 'طلبات',
              'collect': 'تحصيل وزيارات',
              'delivery': 'توصيل',
              'expenses': 'مصاريف',
              'invoices': 'فواتير',
              'movements': 'حركات',
            },
            selected: filter,
            onSelected: (v) => setState(() => filter = v),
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
          if (visibleEntries.isEmpty)
            const EmptyView(
                icon: Icons.history_outlined,
                title: 'مفيش حاجة في اليوم ده',
                subtitle: 'الطلبات والمصاريف والفواتير هتظهر هنا.')
          else
            for (var i = 0; i < visibleEntries.length; i++) ...[
              Card(
                child: ListTile(
                  leading: CircleAvatar(
                    radius: 20,
                    backgroundColor: _kindColor(visibleEntries[i].kind)
                        .withValues(alpha: 0.12),
                    child: Icon(visibleEntries[i].icon,
                        size: 20, color: _kindColor(visibleEntries[i].kind)),
                  ),
                  title: Text(visibleEntries[i].title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                      '${visibleEntries[i].subtitle}\n${fmtTime12(visibleEntries[i].at)}'),
                  isThreeLine: true,
                  trailing: Text(visibleEntries[i].pending ? '⏳' : '✅',
                      style: const TextStyle(fontSize: 18)),
                  onTap: visibleEntries[i].onTap,
                ),
              ).staggerIn(i),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}
