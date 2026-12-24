/// تفاصيل عميل: current_debt فقط للمندوب، بدء طلب، تحصيل مستقل،
/// سبب عدم شراء، تواصل. دفتر الحساب (ledger) وتعديل الدين للمدير/السوبر فقط.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';
import '../history/ledger_screen.dart';
import '../orders/create_delivery_screen.dart';
import '../orders/edit_order_screen.dart';
import '../orders/new_order_screen.dart';
import '../orders/order_detail_screen.dart';
import 'customer_actions.dart';
import 'customer_form_screen.dart';

class CustomerDetailScreen extends ConsumerWidget {
  final String customerId;
  const CustomerDetailScreen({super.key, required this.customerId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final customer = c.customerById(customerId);
    if (customer == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('عميل')),
        body: const EmptyView(
            icon: Icons.person_off_outlined,
            title: 'العميل مش موجود',
            subtitle: 'يمكن اتشال من خط السير.'),
      );
    }
    final orders = c.orders.where((o) => o.customerId == customer.id).toList();
    final visits =
        c.routeVisits.where((v) => v.customerId == customer.id).toList();

    return Scaffold(
      appBar: AppBar(
        title: Hero(
          tag: 'customer-name-${customer.id}',
          child: Material(
              color: Colors.transparent,
              child: Text(customer.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
        ),
        actions: [
          if (c.isManager || customer.belongsTo(c.me?.userId ?? ''))
            IconButton(
              tooltip: 'تعديل العميل',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => Navigator.push(context,
                  sharedAxisRoute(CustomerFormScreen(customer: customer))),
            ),
        ],
      ),
      body: ContentWidth(
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 32),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('الآجل الحالي',
                                  style: Theme.of(context).textTheme.bodySmall),
                              AnimatedCounter(
                                value: customer.currentDebtPiasters,
                                suffix: ' ج',
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineMedium
                                    ?.copyWith(
                                        color: customer.currentDebtPiasters > 0
                                            ? AppColors.amber
                                            : AppColors.emerald),
                              ),
                            ],
                          ),
                        ),
                        CustomerContactButtons(customer: customer),
                      ],
                    ),
                    if ((customer.address ?? '').isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Row(children: [
                        const Icon(Icons.place_outlined,
                            size: 18, color: AppColors.muted),
                        const SizedBox(width: 6),
                        Expanded(child: Text(customer.address!)),
                      ]),
                    ],
                    if ((customer.phone ?? '').isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Row(children: [
                        const Icon(Icons.phone_outlined,
                            size: 18, color: AppColors.muted),
                        const SizedBox(width: 6),
                        Expanded(
                            child: Text(customer.phone!,
                                textDirection: TextDirection.ltr,
                                textAlign: TextAlign.end)),
                      ]),
                    ],
                  ],
                ),
              ),
            ).staggerIn(0),
            const SizedBox(height: 14),
            AdaptiveGrid(
              minTileWidth: 150,
              mainAxisExtent: 56,
              maxColumns: 2,
              children: [
                if (c.isRepRole)
                  FilledButton.icon(
                  onPressed: () => Navigator.push(context,
                      sharedAxisRoute(NewOrderScreen(customer: customer))),
                  icon: const Icon(Icons.shopping_bag_outlined),
                  label: const Text('بدء طلب'),
                ),
                if (c.isRepRole)
                  OutlinedButton.icon(
                  onPressed: customer.currentDebtPiasters > 0
                      ? () => showCollectSheet(context, ref, customer)
                      : null,
                  icon: const Icon(Icons.payments_outlined),
                  label: const Text('تحصيل آجل'),
                ),
                if (c.isRepRole)
                  OutlinedButton.icon(
                  onPressed: () => showNoPurchaseSheet(context, ref, customer),
                  icon: const Icon(Icons.event_busy_outlined),
                  label: const Text('ما اشتراش'),
                ),
                if (c.isManager)
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                        context,
                        sharedAxisRoute(
                            CreateDeliveryScreen(customer: customer))),
                    icon: const Icon(Icons.local_shipping_outlined),
                    label: const Text('طلب توصيل'),
                  ),
              ],
            ).staggerIn(1),
            if (c.isManager) ...[
              const SectionHeader(title: 'إدارة المدير'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.menu_book_outlined),
                      title: const Text('دفتر حساب العميل'),
                      subtitle: const Text('للمدير والسوبر فقط'),
                      trailing: const Icon(Icons.chevron_left),
                      onTap: () => Navigator.push(
                          context,
                          sharedAxisRoute(
                              LedgerScreen(customerId: customer.id))),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.tune_outlined),
                      title: const Text('تعديل الدين'),
                      subtitle: const Text(
                          'مدير/سوبر فقط — الرصيد الافتتاحي وقت الإنشاء'),
                      trailing: const Icon(Icons.chevron_left),
                      onTap: () => _adjustDebt(context, ref, customer.id),
                    ),
                  ],
                ),
              ),
            ],
            const SectionHeader(title: 'آخر الطلبات'),
            if (orders.isEmpty)
              const EmptyView(
                  icon: Icons.receipt_long_outlined,
                  title: 'مفيش طلبات لسه',
                  subtitle: 'أول طلب للعميل هيظهر هنا.')
            else
              for (final o in orders.take(10))
                Card(
                  child: ListTile(
                    onTap: () => Navigator.push(context,
                        sharedAxisRoute(OrderDetailScreen(orderId: o.id))),
                    leading: Icon(
                        o.isCancelled
                            ? Icons.cancel_outlined
                            : o.syncError != null
                                ? Icons.error_outline
                                : o.pendingSync
                                    ? Icons.hourglass_top_outlined
                                    : Icons.check_circle_outline,
                        color: o.isCancelled || o.syncError != null
                            ? AppColors.danger
                            : o.pendingSync
                                ? AppColors.amber
                                : AppColors.navy),
                    title: Text(
                        '${fmtMoney2(o.totalPiasters)} — ${o.isCancelled ? 'ملغي' : PaymentTypes.labels[o.paymentType] ?? o.paymentType}'),
                    subtitle: Text(
                        '${fmtDateShort(o.createdAt)} ${fmtTime12(o.createdAt)}'
                        '${o.pendingSync ? ' • ⏳ بانتظار المزامنة' : ' • ✅'}'
                        '${o.syncError != null ? '\n${o.syncError}' : ''}'
                        '${c.canEditOrder(o) && !c.isManager ? '\n⏱ تعديل متاح ${c.orderEditRemaining(o)!.inMinutes}:${(c.orderEditRemaining(o)!.inSeconds % 60).toString().padLeft(2, '0')}' : ''}'),
                    isThreeLine: o.syncError != null ||
                        (c.canEditOrder(o) && !c.isManager),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Text(fmtMoney2(o.paidPiasters),
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                      if (c.canEditOrder(o))
                        IconButton(
                          tooltip: c.isManager
                              ? 'تعديل الفاتورة (مدير/سوبر أي وقت)'
                              : 'تعديل الفاتورة خلال 10 دقائق',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => Navigator.push(context,
                              sharedAxisRoute(EditOrderScreen(order: o))),
                        ),
                      if (!o.isCancelled &&
                          sameDay(o.createdAt, cairoNow()) &&
                          !c.closingSubmittedToday(o.repId))
                        BusyIconButton(
                          busy: c.isBusy('order-cancel-${o.id}'),
                          tooltip: 'إلغاء الطلب (نفس اليوم قبل التقفيل)',
                          icon: const Icon(Icons.cancel_outlined),
                          onPressed: () async {
                            final ok = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('إلغاء الطلب؟'),
                                content: const Text(
                                    'الفاتورة هتتلغي وترجع العهدة والآجل لما قبلها، وهتفضل باينة في السجل.'),
                                actions: [
                                  TextButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, false),
                                      child: const Text('رجوع')),
                                  FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(ctx, true),
                                      child: const Text('إلغاء الطلب')),
                                ],
                              ),
                            );
                            if (ok != true) return;
                            final err = await c.cancelCustomerOrder(o);
                            if (context.mounted) {
                              showAppMsg(context, err ?? 'اتلغى الطلب',
                                  error: err != null);
                            }
                          },
                        ),
                    ]),
                  ),
                ),
            const SectionHeader(title: 'الزيارات'),
            if (visits.isEmpty)
              const EmptyView(
                  icon: Icons.route_outlined,
                  title: 'مفيش زيارات مسجلة',
                  subtitle: 'طلب أو تحصيل أو «ما اشتراش» هيتسجل هنا.')
            else
              for (final v in visits.take(10))
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.route_outlined),
                    title: Text(switch (v.outcome) {
                      'purchased' || 'ordered' => 'طلب',
                      'collected' => 'تحصيل',
                      'delivered' => 'توصيل',
                      _ => 'ما اشتراش',
                    }),
                    subtitle: Text(
                        '${v.reason ?? v.note ?? ''} • ${fmtDateShort(v.createdAt)} ${fmtTime12(v.createdAt)}'),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Future<void> _adjustDebt(
      BuildContext context, WidgetRef ref, String customerId) async {
    final c = ref.read(appControllerProvider);
    final customer = c.customerById(customerId)!;
    final amount = TextEditingController(
        text: piastersToText(customer.currentDebtPiasters));
    final note = TextEditingController();
    var busy = false;
    final done = await showAppSheet<bool>(
      context,
      StatefulBuilder(builder: (ctx, setState) {
        return Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('تعديل دين — ${customer.name}',
                  style: Theme.of(context).textTheme.titleLarge),
              Text('الدين الحالي ${fmtMoney2(customer.currentDebtPiasters)} — '
                  'اكتب الدين الجديد كله، والتغيير بيتسجل في الدفتر.'),
              const SizedBox(height: 14),
              TextField(
                controller: amount,
                keyboardType: const TextInputType.numberWithOptions(
                    decimal: true, signed: true),
                decoration: const InputDecoration(
                    labelText: 'الدين الجديد', suffixText: 'ج'),
              ),
              const SizedBox(height: 12),
              TextField(
                  controller: note,
                  decoration: const InputDecoration(labelText: 'السبب')),
              const SizedBox(height: 18),
              BusyFilledButton(
                busy: busy,
                onPressed: () async {
                  final value = parsePiasters(amount.text);
                  if (value == null) {
                    showAppMsg(ctx, 'اكتب مبلغ صحيح', error: true);
                    return;
                  }
                  if (busy) return;
                  setState(() => busy = true);
                  final err = await c.adjustCustomerDebt(
                    customer: customer,
                    newDebtPiasters: value,
                    note: note.text.trim().isEmpty ? null : note.text.trim(),
                  );
                  if (!ctx.mounted) return;
                  setState(() => busy = false);
                  if (err != null) {
                    showAppMsg(ctx, err, error: true);
                  } else {
                    Navigator.pop(ctx, true);
                  }
                },
                icon: const Icon(Icons.tune_outlined),
                label: Text(busy ? 'جارٍ التأكيد…' : 'سجّل التعديل'),
              ),
            ],
          ),
        );
      }),
    );
    if (done == true && context.mounted) showAppMsg(context, 'اتسجل التعديل');
  }
}
