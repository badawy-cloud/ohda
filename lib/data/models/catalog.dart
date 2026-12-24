/// وحدات بيع الصنف (كرتونة/دستة/قطعة).
///
/// المخزون دايمًا **بالقطعة**. `piecesPerUnit` = كم قطعة في الوحدة:
/// قطعة=1، دستة=12 دايمًا، كرتونة = رقم يحدده المدير/السوبر لكل صنف.
/// السعر `pricePiasters` قروش صحيحة لسعر الوحدة الواحدة،
/// ويحدده المدير/السوبر فقط (RLS على product_units).
library;

import '../../models.dart';

class ProductUnit {
  final String id;
  final String productId;
  final String unitName;
  final int piecesPerUnit;
  final int pricePiasters;
  final bool active;
  final String unitKind; // piece | dozen | carton
  final int? piecesPerCarton;
  final double? dozensPerCarton;

  const ProductUnit({
    required this.id,
    required this.productId,
    required this.unitName,
    required this.piecesPerUnit,
    required this.pricePiasters,
    this.active = true,
    this.unitKind = 'piece',
    this.piecesPerCarton,
    this.dozensPerCarton,
  });

  static String kindForName(String name) => name.trim() == 'دستة'
      ? 'dozen'
      : name.trim() == 'كرتونة'
          ? 'carton'
          : 'piece';

  /// الدستة ثابتة: 12 قطعة مهما قال السيرفر/المدير.
  static int normalizePieces(String unitName, num? raw) {
    if (unitName.trim() == 'دستة') return 12;
    if (unitName.trim() == 'قطعة') return 1;
    final v = raw?.round() ?? 1;
    return v < 1 ? 1 : v;
  }

  /// وحدة القطعة الافتراضية من الصنف نفسه لو لسه مفيش product_units.
  factory ProductUnit.baseOf(Product p) => ProductUnit(
        id: 'base-${p.id}',
        productId: p.id,
        unitName: 'قطعة',
        piecesPerUnit: 1,
        pricePiasters: p.salePricePiasters ?? 0,
      );

  bool get isSynthetic => id.startsWith('base-');

  int baseQty(int qty) => qty * piecesPerUnit;
  int lineTotalPiasters(int qty) => qty * pricePiasters;

  factory ProductUnit.fromJson(Map<String, dynamic> j) {
    final name = (j['name'] ?? j['unit_name'] ?? 'قطعة').toString();
    return ProductUnit(
      id: j['id']?.toString() ?? '',
      productId: j['product_id']?.toString() ?? '',
      unitName: name,
      piecesPerUnit: normalizePieces(
          name,
          (j['conversion_to_base'] ??
              j['pieces_per_unit'] ??
              j['conversion_factor']) as num?),
      pricePiasters: (j['price_piasters'] as num?)?.toInt() ?? 0,
      active: j['active'] as bool? ?? true,
      unitKind: j['unit_kind']?.toString() ?? kindForName(name),
      piecesPerCarton: (j['pieces_per_carton'] as num?)?.round(),
      dozensPerCarton: (j['dozens_per_carton'] as num?)?.toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'product_id': productId,
        'name': unitName,
        'conversion_to_base': piecesPerUnit,
        'price_piasters': pricePiasters,
        'active': active,
        'unit_kind': unitKind,
        'pieces_per_carton': piecesPerCarton,
        'dozens_per_carton': dozensPerCarton,
      };

  ProductUnit copyWith(
          {String? unitName,
          int? piecesPerUnit,
          int? pricePiasters,
          bool? active}) =>
      ProductUnit(
        id: id,
        productId: productId,
        unitName: unitName ?? this.unitName,
        piecesPerUnit: normalizePieces(
            unitName ?? this.unitName, piecesPerUnit ?? this.piecesPerUnit),
        pricePiasters: pricePiasters ?? this.pricePiasters,
        active: active ?? this.active,
        unitKind: kindForName(unitName ?? this.unitName),
        piecesPerCarton: piecesPerCarton,
        dozensPerCarton: dozensPerCarton,
      );
}
