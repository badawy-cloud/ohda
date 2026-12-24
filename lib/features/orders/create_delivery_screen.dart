/// مدير/سوبر ينشئ توصيل منفصل لا يخصم عهدة.
/// عميل غير مسند يُسند لمندوب التوصيل؛ مسند لغيره يرفض.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../data/models/orders.dart';
import '../../shared_widgets/app_widgets.dart';
import '../my_stock/product_edit_sheet.dart';

class CreateDeliveryScreen extends ConsumerStatefulWidget {
  final Customer? customer;
  const CreateDeliveryScreen({super.key, this.customer});
  @override
  ConsumerState<CreateDeliveryScreen> createState() => _State();
}

class _State extends ConsumerState<CreateDeliveryScreen> {
  String? customerId;
  String? repId;
  final Map<String, int> qty = {}; // productId|unitId -> qty
  final Map<String, String> selectedUnit = {};
  final note = TextEditingController();
  bool busy = false;

  @override
  void initState() {
    super.initState();
    customerId = widget.customer?.id;
  }

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final items = <OrderItem>[];
    var total = 0;
    qty.forEach((key, q) {
      if (q <= 0) return;
      final parts = key.split('|');
      final product = c.productById(parts[0]);
      if (product == null) return;
      final unit =
          c.unitsFor(product).where((u) => u.id == parts[1]).firstOrNull;
      if (unit == null) return;
      final item = OrderItem(
        productId: product.id,
        productUnitId: unit.id,
        productName: product.name,
        unitName: unit.unitName,
        quantity: q,
        piecesPerUnit: unit.piecesPerUnit,
        unitPricePiasters: unit.pricePiasters,
      );
      items.add(item);
      total += item.lineTotalPiasters;
    });

    return Scaffold(
      appBar: AppBar(title: const Text('طلب توصيل جديد')),
      body: ContentWidth(
        maxWidth: AppSpacing.maxFormWidth + 160,
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 24),
          children: [
            DropdownButtonFormField<String>(
              key: ValueKey('customer-$customerId'),
              initialValue: c.routeCustomers.any((cu) => cu.id == customerId) ? customerId : null,
              isExpanded: true,
              decoration: const InputDecoration(
                  labelText: 'العميل',
                  prefixIcon: Icon(Icons.storefront_outlined)),
              items: [
                for (final cu in c.routeCustomers)
                  DropdownMenuItem(value: cu.id, child: Text(cu.name)),
              ],
              onChanged: (v) => setState(() {
                customerId = v;
                final cu = v == null ? null : c.customerById(v);
                if (cu?.assignedRepId != null) repId = cu!.assignedRepId;
              }),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey('rep-$repId'),
              initialValue: c.reps.any((r) => r.userId == repId) ? repId : null,
              isExpanded: true,
              decoration: const InputDecoration(
                  labelText: 'المندوب المسؤول عن التوصيل',
                  prefixIcon: Icon(Icons.local_shipping_outlined)),
              items: [
                for (final r in c.reps)
                  DropdownMenuItem(value: r.userId, child: Text(r.displayName)),
              ],
              onChanged: (v) => setState(() => repId = v),
            ),
            const SectionHeader(title: 'الأصناف'),
            if (c.activeProducts.isEmpty)
              const EmptyView(
                  icon: Icons.inventory_2_outlined,
                  title: 'مفيش أصناف',
                  subtitle: 'ضيف أصناف ووحداتها الأول من «عهدتي».'),
            for (var i = 0; i < c.activeProducts.length; i++) ...[
              _tile(context, c.activeProducts[i]),
              const SizedBox(height: 10),
            ],
            TextField(
              controller: note,
              decoration:
                  const InputDecoration(labelText: 'ملاحظة للمندوب (اختياري)'),
            ),
            if (!c.sync.state.online) ...[
              const SizedBox(height: 12),
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(14),
                  child: Row(children: [
                    Icon(Icons.cloud_off_outlined, color: AppColors.amber),
                    SizedBox(width: 10),
                    Expanded(
                        child: Text(
                            'إنت أوفلاين — طلب التوصيل هيتحفظ في الطابور ويتزامن بالترتيب لما النت يرجع.')),
                  ]),
                ),
              ),
            ],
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
                  Text('${items.length} صنف',
                      style: Theme.of(context).textTheme.bodySmall),
                  AnimatedCounter(
                      value: total,
                      suffix: ' ج',
                      style: Theme.of(context).textTheme.titleLarge),
                ],
              ),
            ),
            const SizedBox(width: 12),
            BusyFilledButton(
              busy: busy,
              onPressed: items.isEmpty
                  ? null
                  : () async {
                      final customer = customerId == null
                          ? null
                          : c.customerById(customerId!);
                      if (customer == null) {
                        showAppMsg(context, 'اختار العميل', error: true);
                        return;
                      }
                      if (repId == null) {
                        showAppMsg(context, 'اختار المندوب', error: true);
                        return;
                      }
                      if (busy) return;
                      setState(() => busy = true);
                      final err = await c.createDeliveryOrder(
                        customer: customer,
                        repId: repId!,
                        items: items,
                        note:
                            note.text.trim().isEmpty ? null : note.text.trim(),
                      );
                      if (!context.mounted) return;
                      setState(() => busy = false);
                      if (err != null) {
                        showAppMsg(context, err, error: true);
                      } else {
                        showAppMsg(context, 'اتعمل طلب التوصيل وهيظهر للمندوب');
                        Navigator.pop(context);
                      }
                    },
              icon: const Icon(Icons.local_shipping_outlined),
              label: Text(busy ? 'جارٍ التأكيد…' : 'إنشاء الطلب'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, dynamic product) {
    final c = ref.watch(appControllerProvider);
    final units = c.unitsFor(product);
    final unit =
        units.where((u) => u.id == selectedUnit[product.id]).firstOrNull ??
            units.first;
    final key = '${product.id}|${unit.id}';
    final q = qty[key] ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                    child: Text('${product.displayCode} • ${product.name}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium)),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(fmtMoney2(unit.pricePiasters)),
                    if (c.isManager)
                      BusyTextButton(
                        busy: c.isBusy('product-edit-${product.id}'),
                        onPressed: c.actionsLocked
                            ? null
                            : () async {
                                final done = await showProductEditSheet(
                                    context, product);
                                if (done == true && context.mounted) {
                                  showAppMsg(context, 'اتحفظ تعديل المنتج');
                                }
                              },
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: Text(c.isBusy('product-edit-${product.id}')
                            ? 'جارٍ التأكيد'
                            : 'تعديل'),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final u in units)
                  ChoiceChip(
                    label:
                        Text('${u.unitName} • ${fmtMoney2(u.pricePiasters)}'),
                    selected: u.id == unit.id,
                    onSelected: (_) =>
                        setState(() => selectedUnit[product.id] = u.id),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                QtyStepper2(
                  value: q,
                  onChanged: (v) => setState(() => qty[key] = v),
                ),
                const Spacer(),
                if (q > 0)
                  Text(fmtMoney2(q * unit.pricePiasters),
                      style: const TextStyle(fontWeight: FontWeight.w800)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
