/// طلب سريع: كتالوج بحث + ‎+/−‎ مباشر + اختيار وحدة (كرتونة/دستة/قطعة)
/// بتحويل وسعر، منع تجاوز عهدة العربية، وإجمالي ثابت تحت.
/// الطلب المعتاد: ‎+/−‎ ثم «مراجعة» ثم تأكيد — أقل من 3 ضغطات بعد الفتح.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../data/models/orders.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';
import '../my_stock/product_edit_sheet.dart';
import 'order_summary_screen.dart';

class NewOrderScreen extends ConsumerStatefulWidget {
  final Customer customer;
  const NewOrderScreen({super.key, required this.customer});
  @override
  ConsumerState<NewOrderScreen> createState() => _State();
}

class _State extends ConsumerState<NewOrderScreen> {
  String query = '';
  final searchController = TextEditingController();
  final Map<String, String> selectedUnit = {}; // productId -> unitId

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final cart = ref.watch(cartProvider(widget.customer.id));
    final repId = c.me?.userId;
    if (repId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('طلب جديد')),
        body: const EmptyView(
          icon: Icons.person_off_outlined,
          title: 'الحساب لسه بيتحمّل',
          subtitle: 'ارجع وافتح الطلب تاني بعد ما بياناتك تظهر.',
        ),
      );
    }

    // الأكثر بيعًا لهذا العميل أولًا، ثم المتاح في العربية، ثم الكود.
    final freq = <String, int>{};
    for (final o in c.orders) {
      if (o.status == 'cancelled') continue;
      final weight = o.customerId == widget.customer.id ? 3 : 1;
      for (final it in o.items) {
        freq[it.productId] = (freq[it.productId] ?? 0) + weight;
      }
    }
    final avail0 = c.availablePiecesMap(repId);
    final products = c.activeProducts.where((p) => p.matches(query)).toList()
      ..sort((a, b) {
        final fa = freq[a.id] ?? 0, fb = freq[b.id] ?? 0;
        if (fa != fb) return fb.compareTo(fa);
        final aa = (avail0[a.id] ?? 0) > 0, ab = (avail0[b.id] ?? 0) > 0;
        if (aa != ab) return aa ? -1 : 1;
        if (a.id == c.lastProductId) return -1;
        if (b.id == c.lastProductId) return 1;
        return (a.code ?? '').compareTo(b.code ?? '');
      });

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

    final availableByProduct = c.availablePiecesMap(repId);
    final hasCustody =
        products.any((p) => (availableByProduct[p.id] ?? 0) > 0);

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
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsetsDirectional.fromSTEB(
                  context.pagePadding, 12, context.pagePadding, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (c.fetching) ...[
                      const FetchingSkeleton(label: 'بنجيب الكتالوج والأسعار…'),
                      const SizedBox(height: 12),
                    ],
                    TextField(
                      controller: searchController,
                      onChanged: (v) => setState(() => query = v),
                      decoration: InputDecoration(
                        hintText: 'دوّر بالاسم أو الكود، مثال P-001',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'مسح البحث',
                                onPressed: () => setState(() {
                                  query = '';
                                  searchController.clear();
                                }),
                                icon: const Icon(Icons.close),
                              ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    if (products.isNotEmpty && !hasCustody) ...[
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(children: [
                            const Icon(Icons.local_shipping_outlined,
                                color: AppColors.amber),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(c.isManager
                                  ? 'مفيش عهدة على حسابك إنت، فمش هتقدر تبيع من هنا. البيع بيخصم من عهدة المندوب بعد ما تحمّله ويأكد الاستلام، أو اعمل طلب توصيل من المحل.'
                                  : 'عربيتك فاضية دلوقتي. لما المدير يحمّلك وتأكد الاستلام هتقدر تبيع من هنا.'),
                            ),
                          ]),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (products.isEmpty)
                      const EmptyView(
                          icon: Icons.inventory_2_outlined,
                          title: 'مفيش أصناف',
                          subtitle: 'المدير يضيف الأصناف ووحداتها من «عهدتي».'),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsetsDirectional.fromSTEB(
                  context.pagePadding, 0, context.pagePadding, 24),
              sliver: SliverList.builder(
                itemCount: products.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _ProductOrderTile(
                    key: ValueKey(products[i].id),
                    product: products[i],
                    customerId: widget.customer.id,
                    repId: repId,
                    available: availableByProduct[products[i].id] ?? 0,
                    selectedUnitId: selectedUnit[products[i].id],
                    onUnitChanged: (unitId) =>
                        setState(() => selectedUnit[products[i].id] = unitId),
                  ),
                ),
              ),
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
            if (items.isNotEmpty)
              IconButton(
                tooltip: 'مسح السلة',
                onPressed: () {
                  final snapshot = Map.of(cart);
                  ref.read(cartProvider(widget.customer.id).notifier).clear();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: const Text('اتمسحت السلة'),
                      action: SnackBarAction(
                        label: 'تراجع',
                        onPressed: () => ref
                            .read(cartProvider(widget.customer.id).notifier)
                            .restore(snapshot),
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.delete_outline),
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
  final int available;
  final String? selectedUnitId;
  final ValueChanged<String> onUnitChanged;
  const _ProductOrderTile({
    required this.product,
    required this.customerId,
    super.key,
    required this.repId,
    required this.available,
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
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(product.displayCode),
                          ),
                          Text(product.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium),
                        ],
                      ),
                      const SizedBox(height: 4),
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
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(fmtMoney2(unit.pricePiasters),
                        style: Theme.of(context).textTheme.titleMedium),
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
            if (maxQty > 1) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final step in [5, 10])
                  ActionChip(
                    label: Text('+$step'),
                    onPressed: qty >= maxQty
                        ? null
                        : () => ref
                            .read(cartProvider(customerId).notifier)
                            .setQty(product.id, unit.id,
                                (qty + step).clamp(0, maxQty)),
                  ),
                ActionChip(
                  label: const Text('الكل'),
                  onPressed: qty >= maxQty
                      ? null
                      : () => ref
                          .read(cartProvider(customerId).notifier)
                          .setQty(product.id, unit.id, maxQty),
                ),
                if (qty > 0)
                  ActionChip(
                    label: const Text('تصفير'),
                    onPressed: () => ref
                        .read(cartProvider(customerId).notifier)
                        .setQty(product.id, unit.id, 0),
                  ),
              ]),
            ],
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
