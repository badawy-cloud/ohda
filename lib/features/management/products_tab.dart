/// المنتجات داخل إدارة النشاط: إدارة أصناف ووحدات وأسعار وتفعيل.
/// الاسم عريض والكود صغير رمادي تحته. التعديل (وحدات/أسعار/تفعيل)
/// للمدير أو السوبر عبر شيت التعديل الحالي، وإنشاء صنف للسوبر بس،
/// والمندوب يعرض فقط.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';
import '../my_stock/product_edit_sheet.dart';
import 'add_product_sheet.dart';

class ProductsTab extends ConsumerStatefulWidget {
  const ProductsTab({super.key});
  @override
  ConsumerState<ProductsTab> createState() => _ProductsTabState();
}

class _ProductsTabState extends ConsumerState<ProductsTab> {
  String _query = '';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return const EmptyView(
        icon: Icons.lock_outline,
        title: 'إدارة المنتجات للمدير بس',
        subtitle: 'المندوب بيتابع شغله من تبويباته الأساسية.',
      );
    }
    final products = c.products.where((p) => p.matches(_query)).toList()
      ..sort((a, b) {
        if (a.active != b.active) return a.active ? -1 : 1;
        return a.name.compareTo(b.name);
      });

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'دوّر بالاسم أو الكود',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'مسح البحث',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(() {
                              _query = '';
                              _search.clear();
                            }),
                          ),
                  ),
                ),
              ),
              if (c.isSuperAdmin) ...[
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: () => showAddProductSheet(context),
                  icon: const Icon(Icons.add),
                  label: const Text('منتج'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(
            c.isManager
                ? 'المخزون بالقطعة، والدستة 12 دايمًا. عدّل الوحدات والأسعار من «تعديل»، وفعّل أو وقّف الصنف من المفتاح.'
                : 'الأسعار والوحدات للعرض — تعديلها لمدير النشاط أو السوبر أدمن.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 14),
          if (products.isEmpty)
            EmptyView(
              icon: Icons.inventory_2_outlined,
              title: _query.isEmpty ? 'مفيش منتجات' : 'مفيش نتيجة للبحث',
              subtitle: _query.isEmpty
                  ? 'السوبر أدمن يضيف أول منتج عشان تقدر تحمّل العربيات.'
                  : 'جرّب اسم أو كود تاني.',
            )
          else
            for (var i = 0; i < products.length; i++) ...[
              _ProductCard(product: products[i]).staggerIn(i),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}

class _ProductCard extends ConsumerWidget {
  final Product product;
  const _ProductCard({required this.product});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final units = c.productUnits
        .where((u) => u.productId == product.id)
        .toList()
      ..sort((a, b) => a.piecesPerUnit.compareTo(b.piecesPerUnit));
    final prices = units.isEmpty
        ? (product.salePricePiasters == null
            ? 'من غير سعر'
            : 'قطعة ${fmtMoney2(product.salePricePiasters!)}')
        : units
            .map((u) =>
                '${u.unitName} ${fmtMoney2(u.pricePiasters)}${u.active ? '' : ' (موقوفة)'}')
            .join(' • ');
    final busy = c.isBusy('product-edit-${product.id}');

    return Card(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 10, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: AppColors.navy.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
              ),
              child:
                  const Icon(Icons.inventory_2_outlined, color: AppColors.navy),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(product.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 16.5)),
                  const SizedBox(height: 1),
                  Text(product.displayCode,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(
                      [
                        if ((product.category ?? '').isNotEmpty)
                          product.category!,
                        product.baseUnit ?? product.unit,
                        prices,
                      ].join(' • '),
                      style: Theme.of(context).textTheme.bodySmall),
                  if (!product.active) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsetsDirectional.fromSTEB(9, 4, 9, 4),
                      decoration: BoxDecoration(
                        color: AppColors.danger.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text('موقوف — ما يظهرش في البيع الجديد',
                          style: TextStyle(
                              color: AppColors.danger,
                              fontWeight: FontWeight.w700,
                              fontSize: 12)),
                    ),
                  ],
                ],
              ),
            ),
            if (c.isManager)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: product.active,
                    onChanged: busy || c.actionsLocked
                        ? null
                        : (v) async {
                            final err = await c.setProductActive(product, v);
                            if (context.mounted && err != null) {
                              showAppMsg(context, err, error: true);
                            }
                          },
                  ),
                  BusyTextButton(
                    busy: busy,
                    onPressed: c.actionsLocked
                        ? null
                        : () async {
                            final done =
                                await showProductEditSheet(context, product);
                            if (done == true && context.mounted) {
                              showAppMsg(context, 'اتحفظ تعديل المنتج');
                            }
                          },
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('تعديل'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
