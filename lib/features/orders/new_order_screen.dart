/// طلب سريع: كتالوج بحث + ‎+/−‎ مباشر + اختيار وحدة (كرتونة/دستة/قطعة)
/// بتحويل وسعر، منع تجاوز عهدة العربية، وإجمالي ثابت تحت.
/// الطلب المعتاد: ‎+/−‎ ثم «مراجعة» ثم تأكيد — أقل من 3 ضغطات بعد الفتح.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../data/models/orders.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';
import 'order_summary_screen.dart';

class NewOrderScreen extends ConsumerStatefulWidget {
  final Customer customer;
  const NewOrderScreen({super.key, required this.customer});
  @override
  ConsumerState<NewOrderScreen> createState() => _State();
}

class _State extends ConsumerState<NewOrderScreen> {
  String query = '';
  final Map<String, String> selectedUnit = {}; // productId -> unitId

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final cart = ref.watch(cartProvider(widget.customer.id));
    final repId = c.me!.userId;

    final products = c.activeProducts.where((p) {
      if (query.isEmpty) return true;
      return p.name.contains(query.trim());
    }).toList();

    // إجمالي السلة وبنودها
    final items = <OrderItem>[];
    var total = 0;
    var pieces = 0;
    for (final line in cart.values) {
      final product = c.productById(line.productId);
      if (product == null) continue;
      final unit =
          c.unitsFor(product).where((u) => u.id == line.unitId).firstOrNull;
      if (unit == null) continue;
      final item = OrderItem(
        productId: product.id,
        productUnitId: unit.id,
        productName: product.name,
        unitName: unit.unitName,
        quantity: line.quantity,
        piecesPerUnit: unit.piecesPerUnit,
        unitPricePiasters: unit.pricePiasters,
      );
      items.add(item);
      total += item.lineTotalPiasters;
      pieces += line.quantity;
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('طلب — ${widget.customer.name}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            Text('آجل العميل ${fmtMoney2(widget.customer.currentDebtPiasters)}',
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
      body: ContentWidth(
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 24),
          children: [
            if (ref.watch(appControllerProvider).fetching) ...[
              const FetchingSkeleton(label: 'بنجيب الكتالوج والأسعار…'),
              const SizedBox(height: 12),
            ],
            TextField(
              onChanged: (v) => setState(() => query = v),
              decoration: const InputDecoration(
                hintText: 'دوّر على صنف',
                prefixIcon: Icon(Icons.search),
              ),
            ),
            const SizedBox(height: 14),
            if (products.isEmpty)
              const EmptyView(
                  icon: Icons.inventory_2_outlined,
                  title: 'مفيش أصناف',
                  subtitle: 'المدير يضيف الأصناف ووحداتها من «عهدتي».')
            else
              for (var i = 0; i < products.length; i++) ...[
                _ProductOrderTile(
                  product: products[i],
                  customerId: widget.customer.id,
                  repId: repId,
                  selectedUnitId: selectedUnit[products[i].id],
                  onUnitChanged: (unitId) =>
                      setState(() => selectedUnit[products[i].id] = unitId),
                ).staggerIn(i),
                const SizedBox(height: 10),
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
                  Text(
                      pieces == 0
                          ? 'لسه ما اخترتش حاجة'
                          : '${fmtQty2(pieces)} وحدة • ${items.length} صنف',
                      style: Theme.of(context).textTheme.bodySmall),
                  AnimatedCounter(
                    value: total,
                    suffix: ' ج',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              onPressed: items.isEmpty
                  ? null
                  : () => Navigator.push(
                        context,
                        sharedAxisRoute(OrderSummaryScreen(
                          customer: widget.customer,
                          items: items,
                        )),
                      ),
              icon: const Icon(Icons.receipt_long_outlined),
              label: const Text('مراجعة وتأكيد'),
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

class _ProductOrderTile extends ConsumerWidget {
  final Product product;
  final String customerId;
  final String repId;
  final String? selectedUnitId;
  final ValueChanged<String> onUnitChanged;
  const _ProductOrderTile({
    required this.product,
    required this.customerId,
    required this.repId,
    required this.selectedUnitId,
    required this.onUnitChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final cart = ref.watch(cartProvider(customerId));
    final units = c.unitsFor(product);
    final unit =
        units.where((u) => u.id == selectedUnitId).firstOrNull ?? units.first;
    final qty = cart['${product.id}|${unit.id}']?.quantity ?? 0;
    final available = c.availablePieces(repId, product.id);
    // محجوز في السلة بوحدات تانية لنفس الصنف
    var otherBase = 0;
    for (final line in cart.values) {
      if (line.productId != product.id || line.unitId == unit.id) continue;
      final u = units.where((x) => x.id == line.unitId).firstOrNull;
      if (u != null) otherBase += line.quantity * u.piecesPerUnit;
    }
    final maxQty = unit.piecesPerUnit <= 0
        ? 0
        : ((available - otherBase) ~/ unit.piecesPerUnit).clamp(0, 1 << 30);
    final inCartBase = qty * unit.piecesPerUnit + otherBase;

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(product.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium),
                      Text(
                        available <= 0
                            ? 'مش موجود في العربية'
                            : 'في العربية ${fmtQty2(available - inCartBase)} قطعة متاح',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: available - inCartBase <= 0
                                ? Theme.of(context).colorScheme.error
                                : null),
                      ),
                    ],
                  ),
                ),
                Text(fmtMoney2(unit.pricePiasters),
                    style: Theme.of(context).textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final u in units)
                  ChoiceChip(
                    label:
                        Text('${u.unitName} • ${fmtMoney2(u.pricePiasters)}'),
                    selected: u.id == unit.id,
                    onSelected: (_) => onUnitChanged(u.id),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                QtyStepper2(
                  value: qty,
                  max: maxQty,
                  onChanged: (v) => ref
                      .read(cartProvider(customerId).notifier)
                      .setQty(product.id, unit.id, v),
                ),
                const Spacer(),
                if (qty > 0)
                  Text(fmtMoney2(qty * unit.pricePiasters),
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w800)),
              ],
            ),
            if (qty > 0 && unit.piecesPerUnit != 1)
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 6),
                child: Text(
                    '= ${fmtQty2(qty * unit.piecesPerUnit)} قطعة من العربية',
                    style: Theme.of(context).textTheme.bodySmall),
              ),
          ],
        ),
      ),
    );
  }
}
