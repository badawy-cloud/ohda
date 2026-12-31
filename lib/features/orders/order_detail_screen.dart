/// تفاصيل فاتورة بيع واحدة: بنود ودفع وآجل ومزامنة وتعديل/إلغاء ومشاركة.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart' show sameCairoDay;
import '../../shared_widgets/app_widgets.dart';
import 'edit_order_screen.dart';

class OrderDetailScreen extends ConsumerWidget {
  final String orderId;
  const OrderDetailScreen({super.key, required this.orderId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final order = c.orders.where((o) => o.id == orderId).firstOrNull;
    if (order == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('فاتورة')),
        body: const EmptyView(
            icon: Icons.receipt_long_outlined,
            title: 'الفاتورة مش موجودة',
            subtitle: 'يمكن لسه ما اتزامنتش على الجهاز ده.'),
      );
    }
    if (!c.isManager && order.repId != c.me?.userId) {
      return Scaffold(
        appBar: AppBar(title: const Text('فاتورة')),
        body: const EmptyView(
            icon: Icons.lock_outline,
            title: 'الفاتورة دي مش بتاعتك',
            subtitle: 'تفاصيلها للمندوب صاحبها والمدير بس.'),
      );
    }
    final customer = c.customerById(order.customerId);
    return Scaffold(
      appBar: AppBar(title: Text('فاتورة — ${order.customerName}')),
      body: ContentWidth(
        maxWidth: AppSpacing.maxFormWidth + 120,
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 32),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      Icon(
                          order.isCancelled
                              ? Icons.cancel_outlined
                              : order.syncError != null
                                  ? Icons.error_outline
                                  : order.pendingSync
                                      ? Icons.hourglass_top_outlined
                                      : Icons.check_circle_outline,
                          color: order.isCancelled || order.syncError != null
                              ? AppColors.danger
                              : order.pendingSync
                                  ? AppColors.amber
                                  : AppColors.emerald),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                            order.isCancelled
                                ? 'فاتورة ملغية'
                                : order.syncError != null
                                    ? 'اترفضت المزامنة'
                                    : order.pendingSync
                                        ? 'بانتظار المزامنة'
                                        : 'متزامنة',
                            style: Theme.of(context).textTheme.titleMedium),
                      ),
                      Text(
                          '${fmtDateShort(order.createdAt)} ${fmtTime12(order.createdAt)}',
                          style: Theme.of(context).textTheme.bodySmall),
                    ]),
                    if (c.isManager) ...[
                      const SizedBox(height: 6),
                      Text('المندوب: ${c.memberName(order.repId)}'),
                    ],
                    if (order.syncError != null) ...[
                      const SizedBox(height: 8),
                      Text(order.syncError!,
                          style: const TextStyle(color: AppColors.danger)),
                    ],
                    const Divider(height: 24),
                    for (final i in order.items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(children: [
                          Expanded(
                              child: Text(
                                  '${i.productName} — ${fmtQty2(i.quantity)} ${i.unitName}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 10),
                          Text(fmtMoney2(i.lineTotalPiasters),
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700)),
                        ]),
                      ),
                    const Divider(height: 22),
                    _row(context, 'إجمالي الفاتورة', order.totalPiasters,
                        bold: true),
                    _row(context, 'المدفوع من الفاتورة', order.paidPiasters),
                    if (order.oldDebtCollectedPiasters > 0)
                      _row(context, 'تحصيل آجل قديم',
                          order.oldDebtCollectedPiasters),
                    _row(context, 'اتحصّل دلوقتي', order.cashCollectedPiasters,
                        bold: true, color: AppColors.emerald),
                    _row(context, 'آجل جديد من الفاتورة',
                        order.debtAddedPiasters,
                        color: order.debtAddedPiasters > 0
                            ? AppColors.amber
                            : null),
                    const SizedBox(height: 8),
                    Text(
                        'طريقة الدفع: ${PaymentTypes.labels[order.paymentType] ?? order.paymentType}'
                        '${order.paidMethod != null ? ' • ${PaymentTypes.labels[order.paidMethod] ?? order.paidMethod}' : ''}'),
                    if (customer != null)
                      Text(
                          'آجل العميل الحالي: ${fmtMoney2(customer.currentDebtPiasters)}'),
                    if (order.note != null && order.note!.isNotEmpty)
                      Text('ملاحظة: ${order.note}'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(spacing: 10, runSpacing: 10, children: [
              OutlinedButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(
                      text: _shareText(c.business?.name, order,
                          customer?.currentDebtPiasters)));
                  if (context.mounted) {
                    showAppMsg(context,
                        'اتنسخ ملخص الفاتورة، الصقه في واتساب أو أي مكان');
                  }
                },
                icon: const Icon(Icons.share_outlined),
                label: const Text('نسخ / مشاركة'),
              ),
              if (c.canEditOrder(order))
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.push(
                      context, sharedAxisRoute(EditOrderScreen(order: order))),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(c.isManager
                      ? 'تعديل الفاتورة'
                      : 'تعديل خلال ${c.orderEditRemaining(order)?.inMinutes ?? 0} د'),
                ),
              if (!order.isCancelled &&
                  (c.isManager || order.repId == c.me?.userId) &&
                  sameCairoDay(order.createdAt, DateTime.now()) &&
                  !c.closingSubmittedToday(order.repId))
                BusyOutlinedButton(
                  busy: c.isBusy('order-cancel-${order.id}'),
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('إلغاء الفاتورة؟'),
                        content: const Text(
                            'المخزون والآجل هيرجعوا بحركة عكسية، والفاتورة هتفضل باينة كملغية في السجل.'),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(ctx, false),
                              child: const Text('رجوع')),
                          FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('إلغاء الفاتورة')),
                        ],
                      ),
                    );
                    if (ok != true || !context.mounted) return;
                    final err = await c.cancelCustomerOrder(order);
                    if (context.mounted) {
                      showAppMsg(context, err ?? 'اتلغت الفاتورة',
                          error: err != null);
                    }
                  },
                  icon: const Icon(Icons.cancel_outlined),
                  label: const Text('إلغاء'),
                ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, int value,
      {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label)),
        Text(fmtMoney2(value),
            style: TextStyle(
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                color: color,
                fontSize: bold ? 17 : 15)),
      ]),
    );
  }

  String _shareText(String? business, dynamic order, int? currentDebt) {
    return [
      'فاتورة ${business ?? 'عهدة'} — ${order.customerName}',
      '${fmtDateShort(order.createdAt)} ${fmtTime12(order.createdAt)}',
      for (final i in order.items)
        '${i.productName}: ${fmtQty2(i.quantity)} ${i.unitName} = ${fmtMoney2(i.lineTotalPiasters)}',
      'الإجمالي: ${fmtMoney2(order.totalPiasters)}',
      'المدفوع من الفاتورة: ${fmtMoney2(order.paidPiasters)}',
      if (order.oldDebtCollectedPiasters > 0) ...[
        'تحصيل آجل قديم: ${fmtMoney2(order.oldDebtCollectedPiasters)}',
        'إجمالي المتحصل دلوقتي: ${fmtMoney2(order.cashCollectedPiasters)}',
      ],
      'آجل من الفاتورة: ${fmtMoney2(order.debtAddedPiasters)}',
      if (currentDebt != null)
        'الآجل الحالي على العميل: ${fmtMoney2(currentDebt)}',
    ].join('\n');
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
