/// تعديل فاتورة: المندوب صاحبها خلال 10 دقائق بعدّاد متبقي،
/// المدير/السوبر أي وقت. الحفظ عبر sync queue (edit_customer_order)
/// ورفض السيرفر يظهر على الفاتورة ويرجع الحالة.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/orders.dart';
import '../../shared_widgets/app_widgets.dart';

class EditOrderScreen extends ConsumerStatefulWidget {
  final CustomerOrder order;
  const EditOrderScreen({super.key, required this.order});
  @override
  ConsumerState<EditOrderScreen> createState() => _State();
}

class _State extends ConsumerState<EditOrderScreen> {
  late List<OrderItem> items;
  late String payment;
  late String partialChannel;
  final partialAmount = TextEditingController();
  final oldAmount = TextEditingController();
  final note = TextEditingController();
  Timer? _ticker;
  bool busy = false;

  int get total => items.fold(0, (s, i) => s + i.lineTotalPiasters);

  int get paid => switch (payment) {
        PaymentTypes.credit => 0,
        PaymentTypes.partial => parsePiasters(partialAmount.text) ?? 0,
        _ => total,
      };

  String get channel =>
      payment == PaymentTypes.partial ? partialChannel : payment;

  @override
  void initState() {
    super.initState();
    final o = widget.order;
    items = List.of(o.items);
    payment = o.paymentType;
    partialChannel = o.paidMethod ?? PaymentTypes.cash;
    if (o.paymentType == PaymentTypes.partial) {
      partialAmount.text = piastersToText(o.paidPiasters);
    }
    if (o.oldDebtCollectedPiasters > 0) {
      oldAmount.text = piastersToText(o.oldDebtCollectedPiasters);
    }
    // سبب التعديل إلزامي عند السيرفر — ما نملاهوش من ملاحظة الفاتورة
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    partialAmount.dispose();
    oldAmount.dispose();
    note.dispose();
    super.dispose();
  }

  String _mmss(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _addItem() async {
    final c = ref.read(appControllerProvider);
    final picked = await showAppSheet<OrderItem>(
      context,
      Builder(
          builder: (sheetContext) => ListView(
                shrinkWrap: true,
                children: [
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('إضافة صنف',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w800)),
                  ),
                  for (final product in c.products.where((p) => p.active))
                    for (final unit in c.unitsFor(product))
                      ListTile(
                        minTileHeight: 56,
                        title: Text('${product.name} — ${unit.unitName}'),
                        subtitle: Text(fmtMoney2(unit.pricePiasters)),
                        onTap: () => Navigator.pop(
                          sheetContext,
                          OrderItem(
                            productId: product.id,
                            productUnitId: unit.isSynthetic ? null : unit.id,
                            productName: product.name,
                            unitName: unit.unitName,
                            quantity: 1,
                            piecesPerUnit: unit.piecesPerUnit,
                            unitPricePiasters: unit.pricePiasters,
                          ),
                        ),
                      ),
                ],
              )),
    );
    if (picked == null) return;
    setState(() {
      final i = items.indexWhere((e) =>
          e.productId == picked.productId &&
          e.productUnitId == picked.productUnitId &&
          e.unitName == picked.unitName);
      if (i >= 0) {
        items[i] = items[i].copyWith(quantity: items[i].quantity + 1);
      } else {
        items.add(picked);
      }
    });
  }

  Future<void> _save() async {
    final c = ref.read(appControllerProvider);
    if (busy) return;
    // مبلغ آجل قديم مكتوب غلط ما يبقاش صفر بصمت ويمسح تحصيلًا موجودًا.
    final oldParsed = parseOptionalPiasters(oldAmount.text);
    if (!oldParsed.valid) {
      showAppMsg(context,
          'اكتب تحصيل الآجل القديم صح أو سيبه فاضي لو مفيش تحصيل',
          error: true);
      return;
    }
    if (payment == PaymentTypes.partial &&
        parsePiasters(partialAmount.text) == null) {
      showAppMsg(context, 'اكتب المبلغ الجزئي المدفوع صح', error: true);
      return;
    }
    setState(() => busy = true);
    final err = await c.editCustomerOrder(
      order: widget.order,
      items: items.where((i) => i.quantity > 0).toList(),
      paymentChannel: channel,
      paidPiasters: paid,
      oldDebtCollectionPiasters: oldParsed.piasters ?? 0,
      note: note.text.trim().isEmpty ? null : note.text.trim(),
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      showAppMsg(context, err, error: true);
    } else {
      showAppMsg(context, 'اتحفظ تعديل الفاتورة وهيتزامن بالترتيب');
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final remaining = c.orderEditRemaining(widget.order);
    final expired = remaining != null && remaining <= Duration.zero;
    return Scaffold(
      appBar: AppBar(title: Text('تعديل فاتورة ${widget.order.customerName}')),
      body: ContentWidth(
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 120),
          children: [
            Card(
              color: expired
                  ? AppColors.danger.withValues(alpha: 0.08)
                  : AppColors.amber.withValues(alpha: 0.10),
              child: ListTile(
                leading: Icon(Icons.timer_outlined,
                    color: expired ? AppColors.danger : AppColors.amber),
                title: Text(c.isManager
                    ? 'تعديل مدير/سوبر — متاح أي وقت'
                    : expired
                        ? 'مهلة التعديل خلصت — المدير يقدر يعدلها'
                        : 'متبقي لتعديل الفاتورة ${_mmss(remaining!)}'),
                subtitle: const Text(
                    'التسعير من السيرفر، ورفضه هيظهر على الفاتورة ويرجعها زي ما كانت.'),
              ),
            ),
            const SectionHeader(title: 'البنود'),
            for (var i = 0; i < items.length; i++)
              Card(
                child: ListTile(
                  title: Text('${items[i].productName} — ${items[i].unitName}'),
                  subtitle: Text(
                      '${fmtMoney2(items[i].unitPricePiasters)} × ${items[i].quantity}'
                      ' = ${fmtMoney2(items[i].lineTotalPiasters)}'),
                  trailing: QtyStepper2(
                    value: items[i].quantity,
                    onChanged: (q) => setState(() {
                      if (q <= 0) {
                        items.removeAt(i);
                      } else {
                        items[i] = items[i].copyWith(quantity: q);
                      }
                    }),
                  ),
                ),
              ),
            OutlinedButton.icon(
              onPressed: expired ? null : _addItem,
              icon: const Icon(Icons.add),
              label: const Text('إضافة صنف'),
            ),
            const SectionHeader(title: 'الدفع'),
            PaymentSelector(
                value: payment, onChanged: (v) => setState(() => payment = v)),
            if (payment == PaymentTypes.partial) ...[
              const SizedBox(height: 10),
              TextField(
                controller: partialAmount,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                    labelText: 'المدفوع الآن (جنيه)',
                    prefixIcon: Icon(Icons.payments_outlined)),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                ChoiceChip(
                  label: const Text('كاش'),
                  selected: partialChannel == PaymentTypes.cash,
                  onSelected: (_) =>
                      setState(() => partialChannel = PaymentTypes.cash),
                ),
                ChoiceChip(
                  label: const Text('تحويل'),
                  selected: partialChannel == PaymentTypes.transfer,
                  onSelected: (_) =>
                      setState(() => partialChannel = PaymentTypes.transfer),
                ),
              ]),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: oldAmount,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                  labelText: 'تحصيل آجل قديم (جنيه، اختياري)',
                  prefixIcon: Icon(Icons.account_balance_wallet_outlined)),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: note,
              decoration: const InputDecoration(
                  labelText: 'سبب التعديل (إلزامي)',
                  prefixIcon: Icon(Icons.note_outlined)),
            ),
          ],
        ),
      ),
      bottomNavigationBar: GlassBottomBar(
        child: Row(children: [
          Expanded(
            child: AnimatedCounter(
              value: total,
              suffix: ' ج',
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          BusyFilledButton(
            busy: busy,
            locked: c.actionsLocked,
            onPressed: expired || items.isEmpty ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('حفظ التعديل'),
          ),
        ]),
      ),
    );
  }
}
