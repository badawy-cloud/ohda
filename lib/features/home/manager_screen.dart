/// مركز المدير/السوبر: تنبيهات نقص، مصاريف المناديب، دفتر العملاء،
/// إدارة عملاء وأصناف/وحدات، إنشاء توصيل. بلا عمولات/تارجت/مخزن.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart' show ClosingStatus, LoadStatus;
import '../../screens.dart' show AdminPage, ClosingPage, MorePage;
import '../../shared_widgets/app_widgets.dart';
import '../expenses/expenses_screen.dart';
import '../history/ledger_screen.dart';
import '../orders/create_delivery_screen.dart';
import '../orders/delivery_screen.dart';

class ManagerScreen extends ConsumerWidget {
  const ManagerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return const EmptyView(
          icon: Icons.lock_outline,
          title: 'للمدير بس',
          subtitle: 'الشاشة دي لإدارة النشاط.');
    }
    final openAlerts = c.stockAlerts.where((a) => a.status == 'open').toList();
    final submittedExpenses =
        c.expenses.where((e) => e.status == 'submitted').toList();
    final sortedExpenses = [...c.expenses]..sort((a, b) {
        int rank(String status) => status == 'submitted' ? 0 : 1;
        final byStatus = rank(a.status).compareTo(rank(b.status));
        return byStatus != 0 ? byStatus : b.createdAt.compareTo(a.createdAt);
      });
    final submittedClosings = c.closings
        .where((x) => x.status == ClosingStatus.submitted || x.needsReapproval)
        .toList();
    final waitingLoads =
        c.loads.where((l) => l.status == LoadStatus.pending).toList();
    final openDeliveries = c.deliveryOrders.where((d) => d.isOpen).toList();
    final totalDebt =
        c.customers.fold(0, (s, cu) => s + cu.currentDebtPiasters);

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          AdaptiveGrid(
            minTileWidth: 150,
            mainAxisExtent: 96,
            children: [
              _tile(context, Icons.storefront_outlined, 'عملاء',
                  c.customers.length),
              _tile(context, Icons.schedule_outlined, 'إجمالي الآجل', totalDebt,
                  suffix: ' ج', color: AppColors.amber),
              _tile(context, Icons.notification_important_outlined,
                  'تنبيهات نقص مفتوحة', openAlerts.length,
                  color: AppColors.amber),
              _tile(context, Icons.receipt_outlined, 'مصاريف بانتظار مراجعة',
                  submittedExpenses.length),
              _tile(context, Icons.fact_check_outlined, 'تقفل بانتظار مراجعة',
                  submittedClosings.length,
                  color: submittedClosings.isEmpty ? null : AppColors.amber),
              _tile(context, Icons.local_shipping_outlined,
                  'توصيلات مفتوحة', openDeliveries.length),
            ],
          ).staggerIn(0),
          const SectionHeader(title: 'إجراءات سريعة'),
          AdaptiveGrid(
            minTileWidth: 160,
            mainAxisExtent: 56,
            children: [
              FilledButton.icon(
                onPressed: () => Navigator.push(
                    context, sharedAxisRoute(const CreateDeliveryScreen())),
                icon: const Icon(Icons.local_shipping_outlined),
                label: const Text('طلب توصيل جديد'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                    context, sharedAxisRoute(const LedgerScreen())),
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text('دفتر العملاء'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => Scaffold(
                              appBar: AppBar(title: const Text('إدارة النشاط')),
                              body: MorePage(c: c),
                            ))),
                icon: const Icon(Icons.people_outline),
                label: const Text('المناديب والدعوات'),
              ),
              if (c.isSuperAdmin)
                OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => Scaffold(
                                appBar: AppBar(
                                    title: const Text('لوحة السوبر أدمن')),
                                body: AdminPage(c: c),
                              ))),
                  icon: const Icon(Icons.admin_panel_settings_outlined),
                  label: const Text('لوحة السوبر أدمن'),
                ),
            ],
          ).staggerIn(1),

          if (submittedClosings.isNotEmpty) ...[
            const SectionHeader(title: 'تقفل بانتظار مراجعتك'),
            for (final closing in submittedClosings) ...[
              Card(
                child: ListTile(
                  leading: const Icon(Icons.fact_check_outlined,
                      color: AppColors.amber),
                  title: Text(
                      '${c.memberName(closing.repId)} • ${fmtDateShort(closing.date)}'),
                  subtitle: Text(closing.needsReapproval
                      ? 'اتعدلت فاتورة بعد الاعتماد — محتاج إعادة اعتماد'
                      : 'راجع الكاش والمصاريف وباقي العربية'),
                  trailing: const Icon(Icons.chevron_left),
                  onTap: () => Navigator.push(
                      context,
                      sharedAxisRoute(Scaffold(
                        appBar: AppBar(title: const Text('إقفال اليوم')),
                        body: ClosingPage(c: c),
                      ))),
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
          if (waitingLoads.isNotEmpty) ...[
            const SectionHeader(title: 'تحميلات لسه ما اتأكدتش'),
            for (final load in waitingLoads) ...[
              Card(
                child: ListTile(
                  leading: const Icon(Icons.add_box_outlined,
                      color: AppColors.amber),
                  title: Text(c.memberName(load.repId)),
                  subtitle: Text(load.items
                      .map((i) =>
                          '${c.productById(i.productId)?.name ?? ''} × ${fmtQty2(i.quantity)}')
                      .join('، ')),
                  trailing: c.isManagerOnly
                      ? BusyIconButton(
                          busy: c.isBusy('load-cancel-${load.id}'),
                          tooltip: 'إلغاء التحميل قبل تأكيد المندوب',
                          icon: const Icon(Icons.cancel_outlined),
                          onPressed: () async {
                            final err = await c.cancelLoad(load);
                            if (context.mounted) {
                              showAppMsg(context, err ?? 'اتلغى التحميل',
                                  error: err != null);
                            }
                          },
                        )
                      : Text(fmtTime12(load.createdAt)),
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
          if (openDeliveries.isNotEmpty) ...[
            const SectionHeader(title: 'طلبات توصيل مفتوحة'),
            for (final d in openDeliveries) ...[
              Card(
                child: ListTile(
                  leading: const Icon(Icons.local_shipping_outlined,
                      color: AppColors.amber),
                  title: Text(d.customerName),
                  subtitle: Text(
                      '${c.memberName(d.repId)} • ${d.items.length} صنف • ${fmtTime12(d.createdAt)}'),
                  trailing: Text(fmtMoney2(d.totalPiasters),
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  onTap: () => Navigator.push(context,
                      sharedAxisRoute(DeliveryDetailScreen(deliveryId: d.id))),
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
          const SectionHeader(title: 'تنبيهات النقص'),
          if (openAlerts.isEmpty)
            const EmptyView(
                icon: Icons.notifications_none_outlined,
                title: 'مفيش تنبيهات مفتوحة',
                subtitle: 'لما مندوب يبلّغ عن نقص هيظهر هنا.')
          else
            for (final a in openAlerts) ...[
              Card(
                child: ListTile(
                  leading: const Icon(Icons.notification_important_outlined,
                      color: AppColors.amber),
                  title: Text(a.productName.isEmpty
                      ? a.message
                      : '${a.productName} — ${a.message}'),
                  subtitle: Text(
                      '${c.memberName(a.repId)} • المتبقي ${a.quantityLeftPieces} قطعة • ${fmtDateShort(a.createdAt)} ${fmtTime12(a.createdAt)}'
                      '${a.pendingSync ? ' • ⏳' : ''}'),
                  trailing: c.isManagerOnly
                      ? Wrap(spacing: 4, children: [
                          if (c.isBusy('stock-alert-${a.id}'))
                            const PendingConfirmationChip(),
                          BusyIconButton(
                            busy: c.isBusy('stock-alert-${a.id}'),
                            tooltip: 'استلمت التنبيه',
                            icon: const Icon(Icons.visibility_outlined),
                            onPressed: () async {
                              final err = await c.setStockAlertStatus(
                                  a, 'acknowledged');
                              if (context.mounted && err != null) {
                                showAppMsg(context, err, error: true);
                              }
                            },
                          ),
                          BusyIconButton(
                            busy: c.isBusy('stock-alert-${a.id}'),
                            tooltip: 'اتحل',
                            icon: const Icon(Icons.check_circle_outline),
                            onPressed: () async {
                              final err =
                                  await c.setStockAlertStatus(a, 'resolved');
                              if (context.mounted && err != null) {
                                showAppMsg(context, err, error: true);
                              }
                            },
                          ),
                        ])
                      : null,
                ),
              ),
              const SizedBox(height: 10),
            ],
          const SectionHeader(title: 'أحدث المصاريف'),
          if (c.expenses.isEmpty)
            const EmptyView(
                icon: Icons.receipt_long_outlined,
                title: 'مفيش مصاريف',
                subtitle: 'مصاريف المناديب هتظهر هنا بحالتها.')
          else
            for (final e in sortedExpenses.take(20)) ...[
              Card(
                child: ListTile(
                  leading: const Icon(Icons.receipt_outlined),
                  title: Text(
                      '${ExpenseCategories.labels[e.category] ?? e.category} — ${fmtMoney2(e.amountPiasters)}'),
                  subtitle: Text(
                      '${c.memberName(e.repId)} • ${expenseStatusLabels[e.status] ?? e.status} • ${fmtDateShort(e.createdAt)}'
                      '${e.imagePending ? ' • صورة بانتظار الرفع' : ''}'),
                  trailing: c.isManagerOnly && e.status == 'submitted'
                      ? Wrap(spacing: 4, children: [
                          if (c.isBusy('expense-review-${e.id}'))
                            const PendingConfirmationChip(),
                          BusyIconButton(
                            busy: c.isBusy('expense-review-${e.id}'),
                            tooltip: 'اعتماد المصروف',
                            icon: const Icon(Icons.check_circle_outline),
                            onPressed: () async {
                              final err = await c.reviewExpense(e, true);
                              if (context.mounted && err != null) {
                                showAppMsg(context, err, error: true);
                              }
                            },
                          ),
                          BusyIconButton(
                            busy: c.isBusy('expense-review-${e.id}'),
                            tooltip: 'رفض المصروف',
                            icon: const Icon(Icons.cancel_outlined),
                            onPressed: () async {
                              final err = await c.reviewExpense(e, false);
                              if (context.mounted && err != null) {
                                showAppMsg(context, err, error: true);
                              }
                            },
                          ),
                        ])
                      : null,
                ),
              ),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, IconData icon, String label, int value,
      {String suffix = '', Color? color}) {
    final col = color ?? AppColors.navy;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: col, size: 24),
            const SizedBox(height: 6),
            AnimatedCounter(
                value: value,
                suffix: suffix,
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(color: col)),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
