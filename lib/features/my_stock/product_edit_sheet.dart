/// تعديل تفاصيل المنتج للمدير/السوبر فقط: الاسم والكود والتصنيف
/// والباركود وأسعار الكرتونة والدستة والقطعة والتفعيل، في شيت واحد.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/money.dart';
import '../../data/models/catalog.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';

Future<bool?> showProductEditSheet(BuildContext context, Product product) {
  return showAppSheet<bool>(
    context,
    ProductEditSheet(product: product),
  );
}

class ProductEditSheet extends ConsumerStatefulWidget {
  final Product product;
  const ProductEditSheet({super.key, required this.product});

  @override
  ConsumerState<ProductEditSheet> createState() => _ProductEditSheetState();
}

class _ProductEditSheetState extends ConsumerState<ProductEditSheet> {
  late final TextEditingController _name;
  late final TextEditingController _code;
  late final TextEditingController _category;
  late final TextEditingController _barcode;
  late final TextEditingController _baseUnit;
  late final TextEditingController _piecePrice;
  late final TextEditingController _dozenPrice;
  late final TextEditingController _cartonPrice;
  late final TextEditingController _piecesPerCarton;
  late final TextEditingController _dozensPerCarton;
  late bool _active;
  late bool _dozenActive;
  late bool _cartonActive;
  bool _saving = false;
  String? _error;

  ProductUnit? _unit(String kind) {
    final c = ref.read(appControllerProvider);
    return c.productUnits
        .where((u) => u.productId == widget.product.id && u.unitKind == kind)
        .firstOrNull;
  }

  @override
  void initState() {
    super.initState();
    final p = widget.product;
    final piece = _unit('piece');
    final dozen = _unit('dozen');
    final carton = _unit('carton');
    _name = TextEditingController(text: p.name);
    _code = TextEditingController(text: p.code ?? '');
    _category = TextEditingController(text: p.category ?? '');
    _barcode = TextEditingController(text: p.barcode ?? '');
    _baseUnit = TextEditingController(text: p.baseUnit ?? p.unit);
    _piecePrice = TextEditingController(
        text: piastersToText(piece?.pricePiasters ?? p.salePricePiasters ?? 0));
    _dozenPrice = TextEditingController(
        text: dozen == null ? '' : piastersToText(dozen.pricePiasters));
    _cartonPrice = TextEditingController(
        text: carton == null ? '' : piastersToText(carton.pricePiasters));
    _piecesPerCarton = TextEditingController(
        text: carton == null
            ? ''
            : '${carton.piecesPerCarton ?? carton.piecesPerUnit}');
    _dozensPerCarton = TextEditingController(
        text: carton?.dozensPerCarton == null
            ? ''
            : _trimNumber(carton!.dozensPerCarton!));
    _active = p.active;
    _dozenActive = dozen?.active ?? false;
    _cartonActive = carton?.active ?? false;
  }

  String _trimNumber(double v) =>
      v == v.roundToDouble() ? '${v.round()}' : '$v';

  @override
  void dispose() {
    for (final c in [
      _name,
      _code,
      _category,
      _barcode,
      _baseUnit,
      _piecePrice,
      _dozenPrice,
      _cartonPrice,
      _piecesPerCarton,
      _dozensPerCarton,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final c = ref.read(appControllerProvider);
    final piecePrice = parsePiasters(_piecePrice.text);
    final dozenPrice = _dozenPrice.text.trim().isEmpty
        ? null
        : parsePiasters(_dozenPrice.text);
    final cartonPrice = _cartonPrice.text.trim().isEmpty
        ? null
        : parsePiasters(_cartonPrice.text);
    final carton =
        parseCartonCounts(_piecesPerCarton.text, _dozensPerCarton.text);
    final pieces = carton.pieces;
    final dozens = carton.dozens;
    String? error;
    if (_name.text.trim().isEmpty) {
      error = 'اكتب اسم المنتج';
    } else if (_code.text.trim().isEmpty) {
      error = 'اكتب كود المنتج';
    } else if (piecePrice == null) {
      error = 'اكتب سعر القطعة صح';
    } else if (_dozenActive && dozenPrice == null) {
      error = 'اكتب سعر الدستة صح';
    } else if (_cartonActive && cartonPrice == null) {
      error = 'اكتب سعر الكرتونة صح';
    } else if (_cartonActive && !carton.valid) {
      error = 'اكتب قطع/دستات الكرتونة صح';
    } else if (_cartonActive && pieces == null && dozens == null) {
      error = 'حدد القطع أو الدستات في الكرتونة';
    } else if (_cartonActive &&
        pieces != null &&
        dozens != null &&
        pieces != dozens * 12) {
      error = 'تعارض: القطع في الكرتونة لازم تساوي الدستات × 12';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await c.updateProductDetails(
      product: widget.product,
      name: _name.text,
      code: _code.text,
      category: _category.text,
      barcode: _barcode.text,
      baseUnit: _baseUnit.text,
      active: _active,
      piecePricePiasters: piecePrice!,
      dozenPricePiasters: dozenPrice,
      dozenActive: _dozenActive,
      cartonPricePiasters: cartonPrice,
      cartonActive: _cartonActive,
      piecesPerCarton: pieces,
      dozensPerCarton: dozens,
    );
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }
    Navigator.pop(context, true);
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    String? suffix,
    TextInputType? keyboardType,
    bool enabled = true,
    TextCapitalization capitalization = TextCapitalization.none,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled && !_saving,
      keyboardType: keyboardType,
      textCapitalization: capitalization,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixText: suffix,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final locked = _saving || c.actionsLocked;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: AppColors.navy.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.edit_outlined, color: AppColors.navy),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('تعديل المنتج',
                          style: Theme.of(context).textTheme.titleLarge),
                      Text(
                        '${widget.product.displayCode} • ${widget.product.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'إغلاق',
                  onPressed: _saving ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _field(_name, 'اسم المنتج'),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _field(_code, 'كود المنتج',
                      hint: 'P-001',
                      capitalization: TextCapitalization.characters),
                ),
                const SizedBox(width: 12),
                Expanded(child: _field(_baseUnit, 'الوحدة الأساسية')),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _field(_category, 'التصنيف (اختياري)')),
                const SizedBox(width: 12),
                Expanded(child: _field(_barcode, 'الباركود (اختياري)')),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('المنتج مفعّل'),
              subtitle: const Text('الموقوف ما يظهرش في البيع الجديد'),
              value: _active,
              onChanged: locked ? null : (v) => setState(() => _active = v),
            ),
            const Divider(height: 28),
            Text('أسعار وحدات البيع',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'الأسعار الجديدة للمبيعات الجديدة فقط، والمخزون الحالي بالقطعة والفواتير القديمة ما يتغيروش.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 14),
            _field(_piecePrice, 'سعر القطعة',
                suffix: 'ج',
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true)),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('بيع بالدستة'),
              subtitle: const Text('الدستة دائمًا 12 قطعة'),
              value: _dozenActive,
              onChanged:
                  locked ? null : (v) => setState(() => _dozenActive = v),
            ),
            if (_dozenActive) ...[
              _field(_dozenPrice, 'سعر الدستة',
                  suffix: 'ج',
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true)),
              const SizedBox(height: 8),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('بيع بالكرتونة'),
              subtitle: const Text('حدد القطع أو الدستات، ولازم يتطابقوا'),
              value: _cartonActive,
              onChanged:
                  locked ? null : (v) => setState(() => _cartonActive = v),
            ),
            if (_cartonActive) ...[
              _field(_cartonPrice, 'سعر الكرتونة',
                  suffix: 'ج',
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true)),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _field(_piecesPerCarton, 'قطع الكرتونة',
                        keyboardType: TextInputType.number),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _field(_dozensPerCarton, 'دستات الكرتونة',
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true)),
                  ),
                ],
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.danger.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: AppColors.danger.withValues(alpha: 0.2)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.error_outline, color: AppColors.danger),
                    const SizedBox(width: 10),
                    Expanded(child: Text(_error!)),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: locked ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(_saving ? 'بيتحفظ…' : 'حفظ التعديل'),
            ),
          ],
        ),
      ),
    );
  }
}
