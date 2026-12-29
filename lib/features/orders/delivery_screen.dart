/// تفاصيل طلب توصيل وتسليمه مع تحصيل كاش/تحويل/جزئي/آجل.
/// التسليم لا يخصم من عهدة العربية (قرار الباك إند).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../shared_widgets/app_widgets.dart';
import '../customers/customer_actions.dart';

class DeliveryDetailScreen extends ConsumerStatefulWidget {
  final String deliveryId;
  const DeliveryDetailScreen({super.key, required this.deliveryId});
  @override
  ConsumerState<DeliveryDetailScreen> createState() => _State();
}

class _State extends ConsumerState<DeliveryDetailScreen> {
  String payment = PaymentTypes.cash;
  String partialChannel = PaymentTypes.cash;
  final partial = TextEditingController();
  bool busy = false;

  @override
  void dispose() {
    partial.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final order =
        c.deliveryOrders.where((d) => d.id == widget.deliveryId).firstOrNull;
    if (order == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('طلب توصيل')),
        body: const EmptyView(
            icon: Icons.local_shipping_outlined,
            title: 'الطلب مش موجود',
            subtitle: 'يمكن اتسلّم أو اتلغى.'),
      );
    }
    if (!c.isManager && order.repId != c.me?.userId) {
      return Scaffold(
        appBar: AppBar(title: const Text('طلب توصيل')),
        body: const EmptyView(
            icon: Icons.lock_outline,
            title: 'الطلب ده مش بتاعك',
            subtitle: 'تفاصيله للمندوب المسؤول عنه والمدير بس.'),
      );
    }
    final customer = c.customerById(order.customerId);
    final paid = switch (payment) {
      PaymentTypes.cash || PaymentTypes.transfer => order.totalPiasters,
      PaymentTypes.partial => parsePiasters(partial.text) ?? 0,
      _ => 0,
    };

    return Scaffold(
      appBar: AppBar(title: Text('توصيل — ${order.customerName}')),
      body: ContentWidth(
        maxWidth: AppSpacing.maxFormWidth + 120,
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 24),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          order.isOpen
                              ? Icons.local_shipping_outlined
                              : Icons.check_circle_outline,
                          color: order.isOpen
                              ? AppColors.amber
                              : AppColors.emerald,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            order.isCancelled
                                ? 'اتلغى من المدير — ما يتسلّمش'
                                : order.isOpen
                                    ? 'بانتظار التسليم'
                                    : 'اتسلّم — ${PaymentTypes.labels[order.paymentType] ?? ''}',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (order.pendingSync)
                          const Text('⏳', style: TextStyle(fontSize: 16)),
                      ],
                    ),
                    if (customer?.address != null) ...[
                      const SizedBox(height: 8),
                      Text(customer!.address!),
                    ],
                    if (order.conflictError != null) ...[
                      const SizedBox(height: 8),
                      Text(order.conflictError!,
                          style: const TextStyle(
                              color: AppColors.danger,
                              fontWeight: FontWeight.w700)),
                    ],
                    if (order.note != null && order.note!.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(order.note!,
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                    const Divider(height: 24),
                    for (final i in order.items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                                child: Text(
                                    '${i.productName} — ${fmtQty2(i.quantity)} ${i.unitName}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis)),
                            Text(fmtMoney2(i.lineTotalPiasters),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    const Divider(height: 22),
                    Row(
                      children: [
                        const Expanded(child: Text('إجمالي الطلب')),
                        Text(fmtMoney2(order.totalPiasters),
                            style: Theme.of(context).textTheme.titleLarge),
                      ],
                    ),
                    if (c.isManager) ...[
                      const SizedBox(height: 8),
                      Text('المندوب المسؤول: ${c.memberName(order.repId)}'),
                    ],
                    if (customer != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          DebtChip(debt: customer.currentDebtPiasters),
                          const Spacer(),
                          CustomerContactButtons(customer: customer),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ).staggerIn(0),
            if (order.isOpen && c.isManager) ...[
              const SizedBox(height: 14),
              BusyOutlinedButton(
                busy: c.isBusy('delivery-cancel-${order.id}'),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('إلغاء طلب التوصيل؟'),
                      content: const Text(
                          'المندوب هيشوفه ملغي ومش هيقدر يسلّمه. لو سلّمه أوفلاين قبل ما يشوف الإلغاء، التعارض هيظهر للمراجعة والفلوس مش هتضيع.'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('رجوع')),
                        FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('إلغاء الطلب')),
                      ],
                    ),
                  );
                  if (ok != true || !context.mounted) return;
                  final err = await c.cancelDeliveryOrder(order);
                  if (context.mounted) {
                    showAppMsg(context, err ?? 'اتلغى طلب التوصيل',
                        error: err != null);
                  }
                },
                icon: const Icon(Icons.cancel_outlined),
                label: const Text('إلغاء الطلب (مدير/سوبر)'),
              ),
            ],
            if (order.isOpen && c.isRepRole && order.repId == c.me?.userId) ...[
              const SectionHeader(title: 'التحصيل عند التسليم'),
              PaymentSelector(
                value: payment,
                onChanged: (v) => setState(() => payment = v),
              ).staggerIn(1),
              if (payment == PaymentTypes.partial) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: partial,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'المبلغ المحصّل',
                    suffixText: 'ج',
                    helperText:
                        'من ${fmtMoney2(order.totalPiasters)} والباقي آجل على العميل',
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(spacing: 8, children: [
                  for (final ch in [PaymentTypes.cash, PaymentTypes.transfer])
                    ChoiceChip(
                      label: Text('الجزء المدفوع ${PaymentTypes.labels[ch]}'),
                      selected: partialChannel == ch,
                      onSelected: (_) => setState(() => partialChannel = ch),
                    ),
                ]),
              ],
            ],
          ],
        ),
      ),
      bottomNavigationBar:
          order.isOpen && c.isRepRole && order.repId == c.me?.userId
              ? GlassBottomBar(
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('هيتحصّل دلوقتي',
                                style: Theme.of(context).textTheme.bodySmall),
                            AnimatedCounter(
                              value: paid,
                              suffix: ' ج',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      BusyFilledButton(
                        busy: busy,
                        locked: c.actionsLocked,
                        onPressed: () async {
                          if (paid > order.totalPiasters) {
                            showAppMsg(context,
                                'المدفوع لا يزيد عن إجمالي الطلب ${fmtMoney2(order.totalPiasters)}',
                                error: true);
                            return;
                          }
                          if (payment == PaymentTypes.partial &&
                              !parsePartialPayment(partial.text,
                                      totalPiasters: order.totalPiasters)
                                  .valid) {
                            showAppMsg(context,
                                'اكتب المبلغ المحصّل صح — الجزئي لازم يكون جزء من الإجمالي والباقي آجل',
                                error: true);
                            return;
                          }
                          if (busy) return;
                          setState(() => busy = true);
                          final err = await c.deliverDeliveryOrder(
                            order: order,
                            paymentChannel: payment == PaymentTypes.partial
                                ? partialChannel
                                : payment,
                            paidPiasters: paid,
                          );
                          if (!context.mounted) return;
                          setState(() => busy = false);
                          if (err != null) {
                            showAppMsg(context, err, error: true);
                          } else {
                            showAppMsg(context, 'اتسلّم الطلب ✅');
                            Navigator.pop(context);
                          }
                        },
                        icon: const Icon(Icons.check_circle_outline),
                        label: const Text('تأكيد التسليم'),
                      ),
                    ],
                  ),
                )
              : null,
    );
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
