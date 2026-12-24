/// عهدتي: أرصدة العربية بالوحدات والكميات + تنبيه نقص للمدير.
/// للمدير: أصناف/وحدات بلا كميات (كل منتج له وحدة أساسية تلقائيًا،
/// والوحدة المستعملة تُعطَّل لا تُحذف) + عهد المناديب.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/catalog.dart';
import '../../models.dart';
import '../../screens.dart' show CreateLoadPage;
import '../../shared_widgets/app_widgets.dart';
import 'product_edit_sheet.dart';

class MyStockScreen extends ConsumerWidget {
  const MyStockScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final repId = c.me?.userId ?? '';
    final pendingLoads =
        c.isManagerOnly ? const <LoadOrder>[] : c.pendingLoadsFor(repId);

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          if (c.fetching) ...[
            const FetchingSkeleton(label: 'بنحسب عهدتك…'),
            const SizedBox(height: 12),
          ],
          if (pendingLoads.isNotEmpty) ...[
            const SectionHeader(title: 'تحميلات بانتظار تأكيدك'),
            for (final load in pendingLoads)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                          load.items
                              .map((i) =>
                                  '${c.productById(i.productId)?.name ?? ''} × ${fmtQty2(i.quantity)}')
                              .join('، '),
                          style: Theme.of(context).textTheme.titleMedium),
                      if (load.note != null) Text(load.note!),
                      const SizedBox(height: 12),
                      BusyFilledButton(
                        busy: c.isBusy('load-confirm-${load.id}'),
                        onPressed: () async {
                          final err = await c.confirmLoad(load);
                          if (context.mounted) {
                            showAppMsg(context, err ?? 'استلمت التحميل ✅',
                                error: err != null);
                          }
                        },
                        icon: const Icon(Icons.check_circle_outline),
                        label: Text(c.isBusy('load-confirm-${load.id}')
                            ? 'جارٍ التأكيد…'
                            : 'أكّد الاستلام'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          SectionHeader(
            title: c.isManager ? 'عهد المناديب' : 'اللي في عربيتك',
            action: c.isManagerOnly
                ? FilledButton.tonalIcon(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => CreateLoadPage(c: c))),
                    icon: const Icon(Icons.add_box_outlined, size: 18),
                    label: const Text('تحميل عربية'),
                  )
                : null,
          ),
          if (c.isManager)
            for (final rep in c.reps) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(rep.displayName,
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      if (c.balancesFor(rep.userId).isEmpty)
                        Text('العربية فاضية',
                            style: Theme.of(context).textTheme.bodySmall)
                      else
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final e in c.balancesFor(rep.userId).entries)
                              Chip(
                                  label: Text(
                                      '${e.key.name}: ${fmtQty2(e.value)} قطعة')),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ]
          else if (c.activeProducts.isEmpty)
            const EmptyView(
                icon: Icons.local_shipping_outlined,
                title: 'العربية فاضية',
                subtitle: 'لما المدير يحمّلك هتظهر عهدتك هنا.')
          else
            for (var i = 0; i < c.activeProducts.length; i++) ...[
              _StockTile(product: c.activeProducts[i], repId: repId)
                  .staggerIn(i),
              const SizedBox(height: 10),
            ],
          if (c.isManager) ...[
            const SectionHeader(title: 'الأصناف والوحدات'),
            const Card(
              child: Padding(
                padding: EdgeInsets.all(14),
                child: Text(
                    'المخزون بالقطعة. الدستة 12 دايمًا، والكرتونة تحويلها لكل صنف. المدير أو السوبر يقدر يعدّل تفاصيل وأسعار أي منتج من زر «تعديل»، وإنشاء الصنف للسوبر بس. مفيش خصومات — التسعير من السيرفر.'),
              ),
            ),
            const SizedBox(height: 12),
            for (final p in c.products) ...[
              _ProductUnitsCard(product: p),
              const SizedBox(height: 10),
            ],
            if (c.isSuperAdmin)
              OutlinedButton.icon(
                onPressed: () => _addProduct(context, ref),
                icon: const Icon(Icons.add),
                label: const Text('منتج جديد (سوبر)'),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _addProduct(BuildContext context, WidgetRef ref) async {
    final name = TextEditingController();
    final unit = TextEditingController(text: 'قطعة');
    final price = TextEditingController();
    final c = ref.read(appControllerProvider);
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
              Text('منتج جديد', style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 14),
              TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'اسم المنتج')),
              const SizedBox(height: 12),
              TextField(
                  controller: unit,
                  decoration: const InputDecoration(
                      labelText: 'الوحدة الأساسية (قطعة)')),
              const SizedBox(height: 12),
              TextField(
                  controller: price,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                      labelText: 'سعر القطعة', suffixText: 'ج')),
              const SizedBox(height: 18),
              BusyFilledButton(
                busy: busy,
                onPressed: () async {
                  if (busy) return;
                  setState(() => busy = true);
                  final err = await c.addProduct(name.text.trim(),
                      unit.text.trim(), parsePiasters(price.text));
                  if (!ctx.mounted) return;
                  setState(() => busy = false);
                  if (err != null) {
                    showAppMsg(ctx, err, error: true);
                  } else {
                    Navigator.pop(ctx, true);
                  }
                },
                icon: const Icon(Icons.add),
                label: Text(busy ? 'جارٍ التأكيد…' : 'ضيف المنتج'),
              ),
            ],
          ),
        );
      }),
    );
    if (done == true && context.mounted) showAppMsg(context, 'اتضاف المنتج');
  }
}

class _StockTile extends ConsumerWidget {
  final Product product;
  final String repId;
  const _StockTile({required this.product, required this.repId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final balance = c.balance(repId, product.id);
    final available = c.availablePieces(repId, product.id);
    final units = c.unitsFor(product);
    final low = available <= 2;
    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 14, 12, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${product.displayCode} • ${product.name}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final u in units)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                              '${fmtQty2(u.piecesPerUnit == 0 ? 0 : available ~/ u.piecesPerUnit)} ${u.unitName} كاملة'),
                        ),
                    ],
                  ),
                  if (balance != available)
                    Text(
                        'منها ${fmtQty2(balance - available)} قطعة محجوزة بطلبات لسه ما اتزامنتش',
                        style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
            Column(
              children: [
                AnimatedCounter(
                  value: available,
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(color: low ? AppColors.amber : AppColors.navy),
                ),
                Text('قطعة', style: Theme.of(context).textTheme.bodySmall),
                BusyIconButton(
                  busy: c.isBusy('stock-alert-create-${product.id}'),
                  tooltip: 'تنبيه نقص للمدير',
                  icon: Icon(Icons.notification_important_outlined,
                      color: low ? AppColors.amber : AppColors.muted),
                  onPressed: () async {
                    final err = await c.createStockAlert(
                      product: product,
                      quantityLeftPieces: available,
                      note: '${product.name} قرب يخلص',
                    );
                    if (context.mounted) {
                      showAppMsg(context, err ?? 'اتبعت تنبيه النقص للمدير',
                          error: err != null);
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ProductUnitsCard extends ConsumerWidget {
  final Product product;
  const _ProductUnitsCard({required this.product});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final units =
        c.productUnits.where((u) => u.productId == product.id).toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${product.displayCode} • ${product.name}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium),
                ),
                if (c.isManager) ...[
                  if (c.isBusy('product-edit-${product.id}'))
                    const PendingConfirmationChip(),
                  Switch(
                    value: product.active,
                    onChanged: c.isBusy('product-edit-${product.id}')
                        ? null
                        : (v) => c.setProductActive(product, v),
                  ),
                ],
              ],
            ),
            if (product.category != null || product.barcode != null)
              Text(
                  [product.category, product.barcode]
                      .whereType<String>()
                      .join(' • '),
                  style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 10),
            if (c.isManager)
              BusyFilledButton(
                busy: c.isBusy('product-edit-${product.id}'),
                locked: c.actionsLocked,
                onPressed: () async {
                  final done = await showProductEditSheet(context, product);
                  if (done == true && context.mounted) {
                    showAppMsg(context, 'اتحفظ تعديل المنتج');
                  }
                },
                icon: const Icon(Icons.edit_outlined),
                label: Text(c.isBusy('product-edit-${product.id}')
                    ? 'جارٍ التأكيد'
                    : 'تعديل'),
              ),
            const SizedBox(height: 10),
            if (units.isEmpty)
              Text('لسه مفيش وحدات بيع إضافية',
                  style: Theme.of(context).textTheme.bodySmall),
            for (final u in units)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                    '${u.unitName} — ${fmtMoney2(u.pricePiasters)}${u.active ? '' : ' (معطّلة)'}'),
                subtitle: Text('الوحدة = ${fmtQty2(u.piecesPerUnit)} قطعة'),
                trailing: BusyTextButton(
                  busy: c.isBusy('product-unit-${product.id}-${u.unitKind}'),
                  onPressed: () async {
                    final err = await c.saveProductUnit(ProductUnit(
                      id: u.id,
                      productId: u.productId,
                      unitName: u.unitName,
                      piecesPerUnit: u.piecesPerUnit,
                      pricePiasters: u.pricePiasters,
                      unitKind: u.unitKind,
                      piecesPerCarton: u.piecesPerCarton,
                      dozensPerCarton: u.dozensPerCarton,
                      active: !u.active,
                    ));
                    if (context.mounted && err != null) {
                      showAppMsg(context, err, error: true);
                    }
                  },
                  icon: Icon(u.active
                      ? Icons.cancel_outlined
                      : Icons.check_circle_outline),
                  label: Text(
                      c.isBusy('product-unit-${product.id}-${u.unitKind}')
                          ? 'جارٍ التأكيد'
                          : (u.active ? 'تعطيل' : 'تفعيل')),
                ),
              ),
            OutlinedButton.icon(
              onPressed: () => _addUnit(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('وحدة بيع جديدة'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addUnit(BuildContext context, WidgetRef ref) async {
    final name = TextEditingController();
    final factor = TextEditingController();
    final price = TextEditingController();
    final c = ref.read(appControllerProvider);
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
              Text('وحدة بيع — ${product.displayCode} ${product.name}',
                  style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 14),
              Wrap(spacing: 8, children: [
                for (final preset in ['كرتونة', 'دستة', 'قطعة'])
                  ActionChip(
                      label: Text(preset), onPressed: () => name.text = preset),
              ]),
              const SizedBox(height: 12),
              TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'اسم الوحدة')),
              const SizedBox(height: 12),
              TextField(
                  controller: factor,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'فيها كام قطعة؟',
                    helperText: 'دستة = 12 دايمًا، قطعة = 1، كرتونة حسب الصنف.',
                  )),
              const SizedBox(height: 12),
              TextField(
                  controller: price,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                      labelText: 'سعر الوحدة', suffixText: 'ج')),
              const SizedBox(height: 18),
              BusyFilledButton(
                busy: busy,
                onPressed: () async {
                  final pieces = int.tryParse(factor.text.trim()) ??
                      (name.text.trim() == 'دستة'
                          ? 12
                          : name.text.trim() == 'قطعة'
                              ? 1
                              : null);
                  final pricePiasters = parsePiasters(price.text);
                  if (name.text.trim().isEmpty ||
                      pieces == null ||
                      pricePiasters == null) {
                    showAppMsg(ctx, 'اكتب الوحدة وعدد القطع والسعر صح',
                        error: true);
                    return;
                  }
                  if (busy) return;
                  setState(() => busy = true);
                  final err = await c.saveProductUnit(ProductUnit(
                    id: '',
                    productId: product.id,
                    unitName: name.text.trim(),
                    piecesPerUnit: pieces,
                    pricePiasters: pricePiasters,
                    unitKind: ProductUnit.kindForName(name.text.trim()),
                    piecesPerCarton:
                        name.text.trim() == 'كرتونة' ? pieces : null,
                    dozensPerCarton:
                        name.text.trim() == 'كرتونة' && pieces % 12 == 0
                            ? pieces / 12
                            : null,
                  ));
                  if (!ctx.mounted) return;
                  setState(() => busy = false);
                  if (err != null) {
                    showAppMsg(ctx, err, error: true);
                  } else {
                    Navigator.pop(ctx, true);
                  }
                },
                icon: const Icon(Icons.save_outlined),
                label: Text(busy ? 'جارٍ التأكيد…' : 'حفظ الوحدة'),
              ),
            ],
          ),
        );
      }),
    );
    if (done == true && context.mounted) showAppMsg(context, 'اتحفظت الوحدة');
  }
}
