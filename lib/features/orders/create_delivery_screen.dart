/// طلب توصيل جديد (مدير/سوبر): عميل ومندوب مسؤول في صف واحد مدمج،
/// بحث سريع وفلاتر تصنيفات أفقية، وكروت أصناف بسعر واحد واضح.
/// قلم السعر يعدّل سعر البند في الطلب الحالي فقط — سعر المنتج
/// الأساسي لا يتغيّر، والسعر الخاص يتحفظ في بند الطلب وعند السيرفر.
/// توصيل منفصل لا يخصم عهدة؛ عميل غير مسند يُسند لمندوب التوصيل،
/// ومسند لغيره يرفض (الواجهة تقفل المندوب على المسند، والسيرفر يحكم).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/catalog.dart';
import '../../data/models/customer.dart';
import '../../data/models/orders.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';

/// ذهبي الهوية — لمسات صغيرة (فلتر/سعر خاص/قلم) فوق الكحلي والفاتح.
const _gold = Color(0xFFC9A227);
const _goldInk = Color(0xFF8A6D1F);

/// تصنيفات احتياطية لو الأصناف مالهاش تصنيفات حقيقية مسجلة:
/// تُطابَق من اسم الصنف/تصنيفه، وتختفي أول ما توجد تصنيفات حقيقية.
const _fallbackCategories = ['مخمرية', 'بخور', 'شاور', 'فريدا'];

class CreateDeliveryScreen extends ConsumerStatefulWidget {
  final Customer? customer;
  const CreateDeliveryScreen({super.key, this.customer});
  @override
  ConsumerState<CreateDeliveryScreen> createState() => _State();
}

class _State extends ConsumerState<CreateDeliveryScreen> {
  String? customerId;
  String? repId;
  String? category; // null = الكل
  final Map<String, int> qty = {}; // productId|unitId -> qty
  final Map<String, String> selectedUnit = {}; // productId -> unitId
  final Map<String, int> priceOverride = {}; // productId|unitId -> piasters
  final search = TextEditingController();
  final note = TextEditingController();
  bool busy = false;

  @override
  void initState() {
    super.initState();
    customerId = widget.customer?.id;
    repId = widget.customer?.assignedRepId;
  }

  @override
  void dispose() {
    search.dispose();
    note.dispose();
    super.dispose();
  }

  /// تطبيع عربي خفيف للبحث/الفلترة: تشكيل وتطويل وة/ه وى/ي وهمزات.
  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[ً-ٰٟـ]'), '')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll(RegExp(r'[إأآ]'), 'ا')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  List<OrderItem> _items(AppController c) {
    final items = <OrderItem>[];
    qty.forEach((key, q) {
      if (q <= 0) return;
      final parts = key.split('|');
      final product = c.productById(parts[0]);
      if (product == null) return;
      final unit =
          c.unitsFor(product).where((u) => u.id == parts[1]).firstOrNull;
      if (unit == null) return;
      final override = priceOverride[key];
      final custom = (override != null && override != unit.pricePiasters)
          ? override
          : null;
      items.add(OrderItem(
        productId: product.id,
        productUnitId: unit.id,
        productName: product.name,
        unitName: unit.unitName,
        quantity: q,
        piecesPerUnit: unit.piecesPerUnit,
        unitPricePiasters: custom ?? unit.pricePiasters,
        baseUnitPricePiasters: unit.pricePiasters,
        customUnitPricePiasters: custom,
      ));
    });
    return items;
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final items = _items(c);
    final total = items.fold(0, (s, i) => s + i.lineTotalPiasters);

    final products = c.activeProducts;
    final realCategories = <String>[];
    for (final p in products) {
      final cat = p.category?.trim();
      if (cat != null && cat.isNotEmpty && !realCategories.contains(cat)) {
        realCategories.add(cat);
      }
    }
    final usingFallback = realCategories.isEmpty;
    final categories = usingFallback ? _fallbackCategories : realCategories;
    final activeCategory = categories.contains(category) ? category : null;
    final query = _norm(search.text);
    final filtered = products.where((p) {
      if (activeCategory != null) {
        final matchesCategory = usingFallback
            ? _norm('${p.name} ${p.category ?? ''}')
                .contains(_norm(activeCategory))
            : p.category?.trim() == activeCategory;
        if (!matchesCategory) return false;
      }
      if (query.isEmpty) return true;
      return p.matches(search.text.trim()) ||
          _norm('${p.name} ${p.code ?? ''} ${p.category ?? ''} '
                  '${p.barcode ?? ''}')
              .contains(query);
    }).toList();

    final customers = [...c.routeCustomers];
    if (widget.customer != null &&
        !customers.any((cu) => cu.id == widget.customer!.id)) {
      customers.insert(0, widget.customer!);
    }
    final customer = customers.where((cu) => cu.id == customerId).firstOrNull;
    final assignedRepId = customer?.assignedRepId;
    final effectiveRepId = assignedRepId ?? repId;
    final reps = c.reps;

    return Scaffold(
      appBar: AppBar(title: const Text('طلب توصيل جديد')),
      body: ContentWidth(
        maxWidth: 860,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // العميل والمندوب المسؤول: صف أفقي مدمج واحد.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: const ValueKey('delivery-customer'),
                      initialValue: customer?.id,
                      isExpanded: true,
                      isDense: true,
                      decoration: const InputDecoration(
                        labelText: 'العميل',
                        prefixIcon: Icon(Icons.storefront_outlined, size: 20),
                        contentPadding:
                            EdgeInsetsDirectional.fromSTEB(10, 12, 10, 12),
                      ),
                      items: [
                        for (final cu in customers)
                          DropdownMenuItem(
                            value: cu.id,
                            child: Text(cu.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) => setState(() {
                        customerId = v;
                        final cu =
                            customers.where((e) => e.id == v).firstOrNull;
                        if (cu?.assignedRepId != null) {
                          repId = cu!.assignedRepId;
                        }
                      }),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('delivery-rep-$effectiveRepId'),
                      initialValue: effectiveRepId,
                      isExpanded: true,
                      isDense: true,
                      decoration: InputDecoration(
                        labelText: 'المندوب المسؤول',
                        prefixIcon: Icon(
                            assignedRepId != null
                                ? Icons.lock_outline
                                : Icons.local_shipping_outlined,
                            size: 20),
                        contentPadding: const EdgeInsetsDirectional.fromSTEB(
                            10, 12, 10, 12),
                      ),
                      items: [
                        for (final r in reps)
                          DropdownMenuItem(
                            value: r.userId,
                            child: Text(r.displayName,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                        if (effectiveRepId != null &&
                            !reps.any((r) => r.userId == effectiveRepId))
                          DropdownMenuItem(
                            value: effectiveRepId,
                            child: Text(c.memberName(effectiveRepId),
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      // عميل مسند: التوصيل لمندوبه فقط، فالمندوب مقفول عليه.
                      onChanged: assignedRepId != null
                          ? null
                          : (v) => setState(() => repId = v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('delivery-search'),
                controller: search,
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'بحث سريع بالاسم أو الكود…',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'مسح البحث',
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () => setState(search.clear),
                        ),
                  contentPadding:
                      const EdgeInsetsDirectional.fromSTEB(12, 12, 12, 12),
                ),
              ),
              const SizedBox(height: 10),
              // فلاتر تصنيفات أفقية: حقيقية من الأصناف، أو الاحتياطية.
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _filterChip(null, 'الكل', activeCategory),
                    for (final cat in categories) ...[
                      const SizedBox(width: 8),
                      _filterChip(cat, cat, activeCategory),
                    ],
                  ],
                ),
              ),
              if (!c.sync.state.online) ...[
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      const Icon(Icons.cloud_off_outlined,
                          color: AppColors.amber, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'إنت أوفلاين — طلب التوصيل هيتحفظ في الطابور '
                          'ويتزامن بالترتيب لما النت يرجع.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ]),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Expanded(
                child: products.isEmpty
                    ? const EmptyView(
                        icon: Icons.inventory_2_outlined,
                        title: 'مفيش أصناف',
                        subtitle: 'ضيف أصناف ووحداتها الأول من «عهدتي».')
                    : filtered.isEmpty
                        ? Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const EmptyView(
                                  icon: Icons.search_off_outlined,
                                  title: 'مفيش صنف مطابق',
                                  subtitle: 'جرّب كلمة تانية أو فلتر تاني.'),
                              TextButton.icon(
                                onPressed: () => setState(() {
                                  search.clear();
                                  category = null;
                                }),
                                icon: const Icon(Icons.restart_alt, size: 18),
                                label: const Text('مسح البحث والفلتر'),
                              ),
                            ],
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.only(bottom: 16),
                            itemCount: filtered.length,
                            separatorBuilder: (context, index) =>
                                const SizedBox(height: 10),
                            itemBuilder: (_, i) => _tile(c, filtered[i]),
                          ),
              ),
            ],
          ),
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
                  Text(items.isEmpty ? 'لسه مفيش أصناف' : '${items.length} صنف',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
              onPressed: items.isEmpty || busy
                  ? null
                  : () => _continue(c, customer, effectiveRepId, items, total),
              icon: const Icon(Icons.arrow_forward),
              label: const Text('متابعة الطلب'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(String? value, String label, String? activeCategory) {
    final selected = activeCategory == value;
    return ChoiceChip(
      key: ValueKey('delivery-filter-${value ?? 'all'}'),
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      selectedColor: AppColors.navy,
      backgroundColor: Theme.of(context).colorScheme.surface,
      side: BorderSide(
          color: selected ? _gold : Theme.of(context).colorScheme.outline),
      labelStyle: TextStyle(
        fontFamily: 'Cairo',
        fontSize: 13.5,
        fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
        color:
            selected ? Colors.white : Theme.of(context).colorScheme.onSurface,
      ),
      onSelected: (_) => setState(() => category = value),
    );
  }

  /// كرت صنف: اسم عريض، كود ووحدة رمادي صغير، سعر واحد واضح وقلم
  /// تعديل للطلب الحالي، stepper وإجمالي الصنف. الوحدات بلا أسعار
  /// حتى لا يتكرر السعر في الكرت.
  Widget _tile(AppController c, Product product) {
    final units = c.unitsFor(product);
    final unit =
        units.where((u) => u.id == selectedUnit[product.id]).firstOrNull ??
            units.first;
    final key = '${product.id}|${unit.id}';
    final q = qty[key] ?? 0;
    final base = unit.pricePiasters;
    final override = priceOverride[key];
    final overridden = override != null && override != base;
    final effective = overridden ? override : base;
    final theme = Theme.of(context);

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: q > 0 ? _gold : theme.colorScheme.outline,
          width: q > 0 ? 1.4 : 1,
        ),
      ),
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
                          style: theme.textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      Text(
                        product.code == null || product.code!.isEmpty
                            ? unit.unitName
                            : '${product.code} • ${unit.unitName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 200),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                                '${fmtMoney2(effective)} / ${unit.unitName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: theme.colorScheme.primary)),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            key: ValueKey(
                                'delivery-price-edit-${product.id}-${unit.id}'),
                            tooltip: 'تعديل سعر الطلب الحالي فقط',
                            visualDensity: VisualDensity.compact,
                            style: IconButton.styleFrom(
                              backgroundColor: _gold.withValues(alpha: 0.16),
                              foregroundColor: _goldInk,
                              minimumSize: const Size(40, 40),
                            ),
                            icon: const Icon(Icons.edit_outlined, size: 19),
                            onPressed: () =>
                                _editPrice(product, unit, effective),
                          ),
                        ],
                      ),
                      if (overridden) ...[
                        const SizedBox(height: 4),
                        Container(
                          padding:
                              const EdgeInsetsDirectional.fromSTEB(8, 2, 8, 2),
                          decoration: BoxDecoration(
                            color: _gold.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Text('سعر خاص بالطلب',
                              style: TextStyle(
                                  fontFamily: 'Cairo',
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: _goldInk)),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (units.length > 1) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final u in units)
                    ChoiceChip(
                      label: Text(u.unitName),
                      selected: u.id == unit.id,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      selectedColor: AppColors.navy,
                      side: BorderSide(
                          color: u.id == unit.id
                              ? _gold
                              : theme.colorScheme.outline),
                      labelStyle: TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 13,
                        fontWeight:
                            u.id == unit.id ? FontWeight.w800 : FontWeight.w600,
                        color: u.id == unit.id
                            ? Colors.white
                            : theme.colorScheme.onSurface,
                      ),
                      onSelected: (_) =>
                          setState(() => selectedUnit[product.id] = u.id),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                QtyStepper2(
                  value: q,
                  onChanged: (v) => setState(() => qty[key] = v),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('إجمالي الصنف',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall),
                      Text(fmtMoney2(q * effective),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: q > 0
                                ? AppColors.emerald
                                : theme.colorScheme.onSurfaceVariant,
                          )),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// قلم السعر: يغيّر سعر البند في الطلب الحالي فقط. الرجوع للأساسي
  /// يمسح السعر الخاص؛ مساواة الأساسي تمسحه أيضًا تلقائيًا.
  Future<void> _editPrice(
      Product product, ProductUnit unit, int effective) async {
    final key = '${product.id}|${unit.id}';
    final controller = TextEditingController(text: piastersToText(effective));
    // النص محدد كله: الكتابة تستبدل السعر الحالي على طول.
    controller.selection =
        TextSelection(baseOffset: 0, extentOffset: controller.text.length);
    String? error;
    // null = إلغاء، ‎-1 = رجوع للأساسي، ‎>=0 = سعر خاص بالقرش.
    final result = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('سعر ${product.name} في الطلب ده',
              maxLines: 2, overflow: TextOverflow.ellipsis),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'السعر الأساسي ${fmtMoney2(unit.pricePiasters)} / '
                '${unit.unitName}. التعديل للطلب الحالي بس ومش هيغيّر '
                'سعر المنتج الأساسي.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('delivery-price-field'),
                controller: controller,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.done,
                onSubmitted: (_) {
                  final v = parsePiasters(controller.text);
                  if (v == null || v > maxDeliveryUnitPricePiasters) {
                    setDialogState(() =>
                        error = 'اكتب سعر صحيح بالجنيه (لحد 1,000,000 ج)');
                  } else {
                    Navigator.pop(ctx, v);
                  }
                },
                decoration: InputDecoration(
                  labelText: 'السعر / ${unit.unitName}',
                  suffixText: 'ج',
                  errorText: error,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء')),
            if (priceOverride.containsKey(key))
              TextButton(
                  onPressed: () => Navigator.pop(ctx, -1),
                  child: const Text('رجوع للأساسي')),
            FilledButton(
              onPressed: () {
                final v = parsePiasters(controller.text);
                if (v == null || v > maxDeliveryUnitPricePiasters) {
                  setDialogState(
                      () => error = 'اكتب سعر صحيح بالجنيه (لحد 1,000,000 ج)');
                } else {
                  Navigator.pop(ctx, v);
                }
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    // التخلص بعد أنيميشن إغلاق الحوار حتى لا يُستخدم وهو مغلق.
    Future<void>.delayed(const Duration(milliseconds: 350), controller.dispose);
    if (result == null || !mounted) return;
    setState(() {
      if (result < 0 || result == unit.pricePiasters) {
        priceOverride.remove(key);
      } else {
        priceOverride[key] = result;
      }
    });
  }

  /// متابعة الطلب: مراجعة سريعة (عميل/مندوب/بنود/إجمالي/ملاحظة)
  /// ثم تأكيد الإنشاء — من نفس الشاشة، بلا لمس أي شاشة تانية.
  Future<void> _continue(AppController c, Customer? customer,
      String? effectiveRepId, List<OrderItem> items, int total) async {
    if (customer == null) {
      showAppMsg(context, 'اختار العميل', error: true);
      return;
    }
    if (effectiveRepId == null) {
      showAppMsg(context, 'اختار المندوب المسؤول', error: true);
      return;
    }
    if (customer.assignedRepId != null &&
        customer.assignedRepId != effectiveRepId) {
      showAppMsg(
          context,
          'العميل مسند لمندوب تاني (${c.memberName(customer.assignedRepId!)}) — '
          'التوصيل لازم يكون لمندوبه',
          error: true);
      return;
    }
    final theme = Theme.of(context);
    await showAppSheet<void>(
      context,
      StatefulBuilder(
        builder: (sheetCtx, setSheetState) => Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('مراجعة طلب التوصيل', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.storefront_outlined, size: 18),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(customer.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 12),
                  const Icon(Icons.local_shipping_outlined, size: 18),
                  const SizedBox(width: 6),
                  Expanded(
                      child: Text(c.memberName(effectiveRepId),
                          maxLines: 1, overflow: TextOverflow.ellipsis)),
                ],
              ),
              const SizedBox(height: 12),
              const Divider(height: 1),
              for (final item in items) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.productName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall),
                            Text(
                              '${item.quantity} × '
                              '${fmtMoney2(item.unitPricePiasters)} / '
                              '${item.unitName}'
                              '${item.isPriceOverridden ? ' • سعر خاص بالطلب' : ''}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                  color:
                                      item.isPriceOverridden ? _goldInk : null),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(fmtMoney2(item.lineTotalPiasters),
                          style: theme.textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w800)),
                    ],
                  ),
                ),
                const Divider(height: 1),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Text('${items.length} صنف',
                      style: theme.textTheme.bodyMedium),
                  const Spacer(),
                  Text('الإجمالي ${fmtMoney2(total)}',
                      style: theme.textTheme.titleLarge),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: note,
                decoration: const InputDecoration(
                    labelText: 'ملاحظة للمندوب (اختياري)'),
              ),
              if (!c.sync.state.online) ...[
                const SizedBox(height: 10),
                Text(
                  'إنت أوفلاين — الطلب هيتحفظ في الطابور ويتزامن '
                  'بالترتيب لما النت يرجع.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  OutlinedButton(
                    onPressed: busy ? null : () => Navigator.pop(sheetCtx),
                    child: const Text('رجوع'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: BusyFilledButton(
                      busy: busy,
                      onPressed: busy
                          ? null
                          : () => _confirm(c, customer, effectiveRepId, items,
                              sheetCtx, setSheetState),
                      icon: const Icon(Icons.local_shipping_outlined),
                      label: Text(busy ? 'جارٍ التأكيد…' : 'تأكيد إنشاء الطلب'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirm(
    AppController c,
    Customer customer,
    String repId,
    List<OrderItem> items,
    BuildContext sheetCtx,
    StateSetter setSheetState,
  ) async {
    if (busy) return;
    setState(() => busy = true);
    setSheetState(() {});
    final err = await c.createDeliveryOrder(
      customer: customer,
      repId: repId,
      items: items,
      note: note.text.trim().isEmpty ? null : note.text.trim(),
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      if (sheetCtx.mounted) setSheetState(() {});
      showAppMsg(context, err, error: true);
      return;
    }
    if (sheetCtx.mounted) Navigator.pop(sheetCtx);
    showAppMsg(context, 'اتعمل طلب التوصيل وهيظهر للمندوب');
    Navigator.pop(context);
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
