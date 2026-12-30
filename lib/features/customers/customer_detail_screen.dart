/// ملف العميل: كرت علوي ثابت (الاسم + المندوب المسؤول + شارة إجمالي
/// الآجل + تحصيل دفعة)، وبداخله دفتر الآجل، ثم الطلبات والزيارات.
/// تفاصيل الدفتر للمدير/السوبر فقط؛ المندوب يشوف الإجمالي فقط.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';
import '../history/ledger_screen.dart';
import '../orders/create_delivery_screen.dart';
import '../orders/edit_order_screen.dart';
import '../customer_invoice/customer_invoice_screen.dart';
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
        appBar: AppBar(title: const Text('ملف العميل')),
        body: const EmptyView(
            icon: Icons.person_off_outlined,
            title: 'العميل مش موجود',
            subtitle: 'يمكن اتشال من خط السير.'),
      );
    }
    if (!c.isManager && !customer.belongsTo(c.me?.userId ?? '')) {
      return Scaffold(
        appBar: AppBar(title: const Text('ملف العميل')),
        body: const EmptyView(
            icon: Icons.lock_outline,
            title: 'العميل ده مش في خط سيرك',
            subtitle: 'بياناته وطلباته للمندوب المسؤول عنه والمدير بس.'),
      );
    }
    final orders = c.orders
        .where((o) =>
            o.customerId == customer.id &&
            (c.isManager || o.repId == c.me?.userId))
        .toList();
    final visits = c.routeVisits
        .where((v) =>
            v.customerId == customer.id &&
            (c.isManager || v.repId == c.me?.userId))
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('ملف العميل'),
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
      body: Column(
        children: [
          // كرت علوي ثابت: لا يتمرّر مع باقي الملف.
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
                context.pagePadding, 12, context.pagePadding, 4),
            child: ContentWidth(
              child: _CustomerHeaderCard(customer: customer),
            ),
          ),
          Expanded(
            child: ContentWidth(
              child: ListView(
                padding: EdgeInsetsDirectional.fromSTEB(
                    context.pagePadding, 8, context.pagePadding, 32),
                children: [
                  AdaptiveGrid(
                    minTileWidth: 150,
                    mainAxisExtent: 56,
                    maxColumns: 3,
                    children: [
                      if (c.isRepRole)
                        FilledButton.icon(
                          onPressed: () => Navigator.push(
                              context,
                              sharedAxisRoute(
                                  CustomerInvoiceScreen(initialCustomer: customer))),
                          icon: const Icon(Icons.shopping_bag_outlined),
                          label: const Text('بدء طلب'),
                        ),
                      if (c.isRepRole)
                        OutlinedButton.icon(
                          onPressed: () =>
                              showNoPurchaseSheet(context, ref, customer),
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
                  CustomerLedgerSection(customer: customer),
                  if (c.isManager) ...[
                    const SectionHeader(title: 'إدارة المدير'),
                    Card(
                      child: Column(
                        children: [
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
                          onTap: () => Navigator.push(
                              context,
                              sharedAxisRoute(
                                  OrderDetailScreen(orderId: o.id))),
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
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(fmtMoney2(o.paidPiasters),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700)),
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
                                sameCairoDay(o.createdAt, DateTime.now()) &&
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
          ),
        ],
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

/// الكرت العلوي الثابت في ملف العميل: الاسم، المندوب المسؤول،
/// شارة إجمالي الآجل، وزر تحصيل دفعة (للمندوب المسؤول صاحب التحصيل).
class _CustomerHeaderCard extends ConsumerWidget {
  final Customer customer;
  const _CustomerHeaderCard({required this.customer});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final ownerId = customer.ownerRepId;
    final ownerName = ownerId == null
        ? 'غير مسند لمندوب'
        : c.memberName(ownerId) + (ownerId == c.me?.userId ? ' (إنت)' : '');
    final canCollect = c.isRepRole && customer.currentDebtPiasters > 0;
    final debtBadge = Container(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: AppColors.amber,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.schedule_outlined,
              size: 18, color: AppColors.navyDeep),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              'إجمالي الآجل ${fmtMoney2(customer.currentDebtPiasters)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.navyDeep,
                fontWeight: FontWeight.w800,
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
    final collectButton = Tooltip(
      message: canCollect
          ? 'تحصيل دفعة من الآجل'
          : c.isRepRole
              ? 'مفيش آجل يتحصّل'
              : 'التحصيل للمندوب المسؤول عن العميل',
      child: FilledButton.icon(
        onPressed:
            canCollect ? () => showCollectSheet(context, ref, customer) : null,
        icon: const Icon(Icons.payments_outlined),
        label: const Text('تحصيل دفعة'),
        style: FilledButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: AppColors.navy,
          disabledBackgroundColor: Colors.white.withValues(alpha: 0.35),
          disabledForegroundColor: Colors.white.withValues(alpha: 0.85),
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppColors.navy, AppColors.navyDeep],
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.amber.withValues(alpha: 0.55)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: AppColors.amber.withValues(alpha: 0.22),
                child: Text(
                  customer.name.isEmpty ? '؟' : customer.name.characters.first,
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 20),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Hero(
                      tag: 'customer-name-${customer.id}',
                      child: Material(
                        color: Colors.transparent,
                        child: Text(
                          customer.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(color: Colors.white),
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text('المندوب المسؤول: $ownerName',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Color(0xFFCBD5E1), fontSize: 13)),
                    if ((customer.address ?? '').isNotEmpty)
                      Text(customer.address!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Color(0xFFCBD5E1), fontSize: 13)),
                    if (customer.syncError != null)
                      Text('اترفضت المزامنة: ${customer.syncError}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Color(0xFFFCA5A5), fontSize: 12.5))
                    else if (customer.pendingSync)
                      const Text('بانتظار المزامنة',
                          style: TextStyle(
                              color: Color(0xFFFCD34D), fontSize: 12.5)),
                  ],
                ),
              ),
              IconTheme(
                data: const IconThemeData(color: Colors.white),
                child: CustomerContactButtons(customer: customer),
              ),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(builder: (context, constraints) {
            if (constraints.maxWidth < 380) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: debtBadge),
                  const SizedBox(height: 10),
                  collectButton,
                ],
              );
            }
            return Row(
              children: [
                Flexible(child: debtBadge),
                const SizedBox(width: 10),
                collectButton,
              ],
            );
          }),
        ],
      ),
    );
  }
}
