/// ملخص الطلب: دفع كاش/تحويل/جزئي/آجل، تحصيل آجل قديم لو debt>0،
/// إجمالي مطلوب = فاتورة مستحقة + تحصيل قديم، تأكيد offline queue.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../data/models/orders.dart';
import '../../shared_widgets/app_widgets.dart';

class OrderSummaryScreen extends ConsumerStatefulWidget {
  final Customer customer;
  final List<OrderItem> items;
  const OrderSummaryScreen(
      {super.key, required this.customer, required this.items});
  @override
  ConsumerState<OrderSummaryScreen> createState() => _State();
}

class _State extends ConsumerState<OrderSummaryScreen> {
  String payment = PaymentTypes.cash;
  String partialChannel = PaymentTypes.cash;
  bool collectOld = false;
  final oldAmount = TextEditingController();
  final partialAmount = TextEditingController();
  final note = TextEditingController();
  bool busy = false;

  int get invoiceTotal =>
      widget.items.fold(0, (s, i) => s + i.lineTotalPiasters);
  int get oldCollection =>
      collectOld ? (parsePiasters(oldAmount.text) ?? 0) : 0;

  /// المدفوع من إجمالي الطلب نفسه فقط (قاعدة السيرفر).
  int get paid => switch (payment) {
        PaymentTypes.cash || PaymentTypes.transfer => invoiceTotal,
        PaymentTypes.partial => parsePiasters(partialAmount.text) ?? 0,
        _ => 0,
      };
  int get cashNow => paid + oldCollection;
  int get debtAdded => invoiceTotal - paid;

  @override
  void initState() {
    super.initState();
    oldAmount.text = piastersToText(widget.customer.currentDebtPiasters);
    // طريقة الدفع المعتادة لهذا العميل من آخر فاتورة، وإلا آخر طريقة عمومًا.
    final c = ref.read(appControllerProvider);
    final mine = c.orders
        .where((o) =>
            o.customerId == widget.customer.id && o.status != 'cancelled')
        .toList();
    if (mine.isNotEmpty) {
      payment = mine.first.paymentType;
    } else {
      SharedPreferences.getInstance().then((prefs) {
        final saved = prefs.getString('ohda_last_payment');
        if (saved != null && mounted) setState(() => payment = saved);
      });
    }
  }

  @override
  void dispose() {
    oldAmount.dispose();
    partialAmount.dispose();
    note.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (!parseOldDebtCollection(oldAmount.text, collecting: collectOld)
        .valid) {
      showAppMsg(context,
          'اكتب مبلغ تحصيل الآجل القديم صح أو اقفل تحصيل الآجل',
          error: true);
      return;
    }
    if (collectOld && oldCollection > widget.customer.currentDebtPiasters) {
      showAppMsg(context,
          'تحصيل الآجل القديم أكبر من الدين الحالي ${fmtMoney2(widget.customer.currentDebtPiasters)}',
          error: true);
      return;
    }
    if (paid > invoiceTotal) {
      showAppMsg(
          context, 'المدفوع لا يزيد عن إجمالي الطلب ${fmtMoney2(invoiceTotal)}',
          error: true);
      return;
    }
    if (payment == PaymentTypes.partial &&
        (paid <= 0 || paid >= invoiceTotal)) {
      showAppMsg(context, 'الجزئي لازم يكون جزء من الإجمالي والباقي آجل',
          error: true);
      return;
    }
    if (busy) return;
    setState(() => busy = true);
    final err = await ref.read(appControllerProvider).submitCustomerOrder(
          customer: widget.customer,
          items: widget.items,
          paymentChannel:
              payment == PaymentTypes.partial ? partialChannel : payment,
          paidPiasters: paid,
          oldDebtCollectionPiasters: oldCollection,
          note: note.text.trim().isEmpty ? null : note.text.trim(),
        );
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      showAppMsg(context, err, error: true);
      return;
    }
    ref.read(cartProvider(widget.customer.id).notifier).clear();
    final online = ref.read(appControllerProvider).sync.state.online;
    showAppMsg(context,
        online ? 'اتسجل الطلب ✅' : 'اتحفظ الطلب ⏳ وهيتزامن لما النت يرجع');
    Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final debt = widget.customer.currentDebtPiasters;
    return Scaffold(
      appBar: AppBar(title: Text('ملخص طلب — ${widget.customer.name}')),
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
                  children: [
                    for (final i in widget.items)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                  '${i.productName} — ${fmtQty2(i.quantity)} ${i.unitName}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis),
                            ),
                            const SizedBox(width: 10),
                            Text(fmtMoney2(i.lineTotalPiasters),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    const Divider(height: 22),
                    _row(context, 'إجمالي الفاتورة', invoiceTotal, bold: true),
                    if (collectOld)
                      _row(context, 'تحصيل آجل قديم', oldCollection),
                    _row(context, 'هيتحصّل دلوقتي', cashNow,
                        bold: true, color: AppColors.emerald),
                    _row(context, 'هيتبقى آجل من الطلب', debtAdded,
                        color: debtAdded > 0 ? AppColors.amber : null),
                  ],
                ),
              ),
            ).staggerIn(0),
            if (debt > 0) ...[
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.history_outlined,
                              color: AppColors.amber),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                                'على العميل آجل قديم ${fmtMoney2(debt)}',
                                style: Theme.of(context).textTheme.titleMedium),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: () =>
                            setState(() => collectOld = !collectOld),
                        icon: Icon(collectOld
                            ? Icons.check_circle
                            : Icons.add_circle_outline),
                        label: Text(collectOld
                            ? 'هنحصّل آجل قديم مع الطلب'
                            : 'تحصيل آجل قديم مع الطلب'),
                      ),
                      if (collectOld) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: oldAmount,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: 'مبلغ التحصيل القديم',
                            suffixText: 'ج',
                            helperText:
                                'أقصى حاجة الدين الحالي ${fmtMoney2(debt)}',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ).staggerIn(1),
            ],
            const SectionHeader(title: 'طريقة الدفع'),
            PaymentSelector(
              value: payment,
              onChanged: (v) {
                        setState(() => payment = v);
                        SharedPreferences.getInstance().then(
                            (prefs) => prefs.setString('ohda_last_payment', v));
                      },
            ).staggerIn(2),
            if (payment == PaymentTypes.partial) ...[
              const SizedBox(height: 14),
              TextField(
                controller: partialAmount,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'المدفوع من الطلب دلوقتي',
                  suffixText: 'ج',
                  helperText:
                      'من إجمالي الطلب ${fmtMoney2(invoiceTotal)} والباقي آجل',
                ),
              ),
            ],
            if (payment == PaymentTypes.partial) ...[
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
            const SizedBox(height: 14),
            TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
            ),
          ],
        ),
      ),
      bottomNavigationBar: GlassBottomBar(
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
                    value: cashNow,
                    suffix: ' ج',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            BusyFilledButton(
              busy: busy,
              locked: ref.watch(appControllerProvider).actionsLocked,
              onPressed: _confirm,
              icon: const Icon(Icons.check_circle_outline),
              label: Text(busy ? 'لحظة…' : 'تأكيد الطلب'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, int value,
      {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(fmtMoney2(value),
              style: TextStyle(
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
                  color: color,
                  fontSize: bold ? 17 : 15)),
        ],
      ),
    );
  }
}
