/// نظرة عامة إدارة النشاط: شبكة 2×2 (عملاء / إجمالي آجل / تنبيهات
/// نقص / توصيلات مفتوحة)، تحميلات بانتظار التأكيد، دعوة مندوب /
/// إضافة منتج — وتحتَها متابعة محفوظة من شاشة المدير القديمة
/// (مراجعات تقفيل ومصاريف، تنبيهات، توصيلات، دفتر، حركات، يومية)
/// حتى لا تضيع أي وظيفة كانت في «المزيد» أو مركز المدير.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart' show ClosingStatus, LoadStatus;
import '../../screens.dart'
    show ClosingPage, CreateLoadPage, DailyPage, MovementsPage;
import '../../shared_widgets/app_widgets.dart';
import '../expenses/expenses_screen.dart';
import '../history/ledger_screen.dart';
import '../orders/create_delivery_screen.dart';
import '../orders/delivery_screen.dart';
import 'add_product_sheet.dart';
import 'invite_sheet.dart';

class BusinessOverviewTab extends ConsumerWidget {
  /// الانتقال لتبويب آخر داخل إدارة النشاط: 1 فريق، 2 منتجات.
  final ValueChanged<int>? onTab;
  const BusinessOverviewTab({super.key, this.onTab});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return const EmptyView(
        icon: Icons.lock_outline,
        title: 'نظرة النشاط للمدير بس',
        subtitle: 'المندوب بيتابع شغله من تبويباته الأساسية.',
      );
    }
    // التنبيه اللي المدير استلمه (acknowledged) لسه ما اتحلش: كان بيختفي
    // من القائمة أول ما يدوس «استلمت التنبيه» ومبيعرفش يحلّه بعد كده.
    final openAlerts = c.stockAlerts
        .where((a) => a.status == 'open' || a.status == 'acknowledged')
        .toList()
      ..sort((a, b) {
        int rank(String status) => status == 'open' ? 0 : 1;
        final byStatus = rank(a.status).compareTo(rank(b.status));
        return byStatus != 0 ? byStatus : b.createdAt.compareTo(a.createdAt);
      });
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
    final waitingLoads = c.isManager
        ? c.loads.where((l) => l.status == LoadStatus.pending).toList()
        : c.pendingLoadsFor(c.me?.userId ?? '');
    final openDeliveries = c.isManager
        ? c.deliveryOrders.where((d) => d.isOpen).toList()
        : c.openDeliveriesFor(c.me?.userId ?? '');
    final totalDebt =
        c.customers.fold(0, (s, cu) => s + cu.currentDebtPiasters);

    void push(Widget page) => Navigator.push(context, sharedAxisRoute(page));
    Widget page(String title, Widget body) =>
        Scaffold(appBar: AppBar(title: Text(title)), body: body);

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          // شبكة 2×2 ثابتة كما هو مطلوب، بعرض متاح فعليًا.
          LayoutBuilder(builder: (context, constraints) {
            const spacing = 12.0;
            final tileWidth = (constraints.maxWidth - spacing) / 2;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: [
                SizedBox(
                    width: tileWidth,
                    child: _tile(context, Icons.storefront_outlined, 'عملاء',
                        c.customers.length)),
                SizedBox(
                    width: tileWidth,
                    child: _tile(context, Icons.schedule_outlined,
                        'إجمالي الآجل', totalDebt,
                        suffix: ' ج', color: AppColors.amber)),
                SizedBox(
                    width: tileWidth,
                    child: _tile(context, Icons.notification_important_outlined,
                        'تنبيهات نقص', openAlerts.length,
                        color: AppColors.amber)),
                SizedBox(
                    width: tileWidth,
                    child: _tile(context, Icons.local_shipping_outlined,
                        'توصيلات مفتوحة', openDeliveries.length)),
              ],
            );
          }).staggerIn(0),
          const SectionHeader(title: 'تحميلات بانتظار التأكيد'),
          if (waitingLoads.isEmpty)
            const EmptyView(
                icon: Icons.add_box_outlined,
                title: 'مفيش تحميلات معلقة',
                subtitle: 'أي تحميل لسه المندوب ما أكدوش هيظهر هنا.')
          else
            for (final load in waitingLoads) ...[
              Card(
                color: AppColors.amber.withValues(alpha: 0.06),
                child: ListTile(
                  leading: const Icon(Icons.add_box_outlined,
                      color: AppColors.amber),
                  title: Text(c.isManager
                      ? c.memberName(load.repId)
                      : 'تحميل بانتظار تأكيدك'),
                  subtitle: Text(
                      '${load.items.map((i) => '${c.productById(i.productId)?.name ?? ''} × ${fmtQty2(i.quantity)}').join('، ')}'
                      ' • ${fmtTime12(load.createdAt)}'
                      '${c.isManager ? '' : '\nأكّد الاستلام من تبويب العهدة'}'),
                  isThreeLine: !c.isManager,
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
                      : null,
                ),
              ),
              const SizedBox(height: 10),
            ],
          const SizedBox(height: 6),
          LayoutBuilder(builder: (context, constraints) {
            final stacked = constraints.maxWidth < 420;
            final invite = c.isManagerOnly
                ? FilledButton.icon(
                    onPressed: () => showInviteRepSheet(context),
                    icon: const Icon(Icons.person_add_outlined),
                    label: const Text('دعوة مندوب'),
                  )
                : const SizedBox.shrink();
            final addProduct = c.isSuperAdmin
                ? OutlinedButton.icon(
                    onPressed: () => showAddProductSheet(context),
                    icon: const Icon(Icons.inventory_2_outlined),
                    label: const Text('إضافة منتج'),
                  )
                : const SizedBox.shrink();
            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [invite, const SizedBox(height: 10), addProduct],
              );
            }
            return Row(children: [
              Expanded(child: invite),
              const SizedBox(width: 12),
              Expanded(child: addProduct),
            ]);
          }).staggerIn(1),

          // ---- متابعة محفوظة: كل ما كان في مركز المدير / المزيد ----
          const SectionHeader(title: 'متابعة وإجراءات'),
          AdaptiveGrid(
            minTileWidth: 160,
            mainAxisExtent: 56,
            children: [
              if (c.isManager)
                FilledButton.tonalIcon(
                  onPressed: () => push(const CreateDeliveryScreen()),
                  icon: const Icon(Icons.local_shipping_outlined),
                  label: const Text('طلب توصيل جديد'),
                ),
              if (c.isManagerOnly)
                OutlinedButton.icon(
                  onPressed: () => Navigator.push(context,
                      MaterialPageRoute(builder: (_) => CreateLoadPage(c: c))),
                  icon: const Icon(Icons.add_box_outlined),
                  label: const Text('تحميل عربية'),
                ),
              OutlinedButton.icon(
                onPressed: () => push(page('المصاريف', const ExpensesScreen())),
                icon: const Icon(Icons.receipt_outlined),
                label: Text(submittedExpenses.isEmpty
                    ? 'المصاريف'
                    : 'المصاريف (${submittedExpenses.length} للمراجعة)'),
              ),
              OutlinedButton.icon(
                onPressed: () => push(page('الحركات', MovementsPage(c: c))),
                icon: const Icon(Icons.swap_horiz_outlined),
                label: const Text('الحركات'),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    push(page('اليومية والفواتير', DailyPage(c: c))),
                icon: const Icon(Icons.calendar_month_outlined),
                label: const Text('اليومية والفواتير'),
              ),
              if (c.isManager)
                OutlinedButton.icon(
                  onPressed: () => push(const LedgerScreen()),
                  icon: const Icon(Icons.menu_book_outlined),
                  label: const Text('دفتر العملاء'),
                ),
              OutlinedButton.icon(
                onPressed: () => onTab?.call(1),
                icon: const Icon(Icons.people_outline),
                label: const Text('الفريق والمناديب'),
              ),
              OutlinedButton.icon(
                onPressed: () => onTab?.call(2),
                icon: const Icon(Icons.inventory_2_outlined),
                label: const Text('المنتجات'),
              ),
            ],
          ).staggerIn(2),

          if (c.isManager && submittedClosings.isNotEmpty) ...[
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
                  onTap: () => push(page('إقفال اليوم', ClosingPage(c: c))),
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
                  title: Text(d.customerName,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                      '${c.isManager ? '${c.memberName(d.repId)} • ' : ''}${d.items.length} صنف • ${fmtTime12(d.createdAt)}'),
                  trailing: Text(fmtMoney2(d.totalPiasters),
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  onTap: () => push(DeliveryDetailScreen(deliveryId: d.id)),
                ),
              ),
              const SizedBox(height: 10),
            ],
          ],
          const SectionHeader(title: 'تنبيهات النقص'),
          if (openAlerts.isEmpty)
            const EmptyView(
                icon: Icons.notifications_none_outlined,
                title: 'مفيش تنبيهات نقص لسه ما اتحلتش',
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
                      '${a.status == 'acknowledged' ? ' • استلمته ولسه ما اتحلش' : ''}'
                      '${a.pendingSync ? ' • ⏳' : ''}'),
                  trailing: c.isManagerOnly
                      ? Wrap(spacing: 4, children: [
                          if (c.isBusy('stock-alert-${a.id}'))
                            const PendingConfirmationChip(),
                          if (a.status == 'open')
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
          if (sortedExpenses
              .where((e) => c.isManager || e.repId == c.me?.userId)
              .isEmpty)
            const EmptyView(
                icon: Icons.receipt_long_outlined,
                title: 'مفيش مصاريف',
                subtitle: 'المصاريف هتظهر هنا بحالتها.')
          else
            for (final e in sortedExpenses
                .where((e) => c.isManager || e.repId == c.me?.userId)
                .take(20)) ...[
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
