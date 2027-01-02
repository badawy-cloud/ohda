/// طلبات العملاء وطلبات التوصيل وبنودها.
/// فلوس قروش صحيحة، كميات وحدات صحيحة، والمخزون بالقطعة.
/// لا خصومات في طلبات العملاء — تسعير سيرفر من وحدات البيع.
/// الاستثناء الوحيد: طلب التوصيل، المدير/السوبر يقدر يعدّل سعر بند
/// للطلب الحالي فقط ([OrderItem.customUnitPricePiasters]) من غير ما
/// يلمس سعر المنتج الأساسي، والسيرفر يتحقق ويحفظه في بند التوصيل.
library;

import 'catalog.dart';

/// سقف سعر وحدة واحد في طلب توصيل (قروش) — نفس سقف السيرفر بالظبط
/// (ohda_parse_delivery_items) حتى لا يُرفض الطلب عند المزامنة.
const maxDeliveryUnitPricePiasters = 100000000; // 1,000,000 ج

DateTime _t(Object? v) =>
    DateTime.tryParse(v?.toString() ?? '')?.toLocal() ?? DateTime.now();
int _p(Map<String, dynamic> j, String piastersKey, [String? _]) =>
    (j[piastersKey] as num?)?.toInt() ?? 0;

class OrderItem {
  final String productId;
  final String? productUnitId;
  final String productName;
  final String unitName;
  final int quantity; // بالوحدة المختارة
  final int piecesPerUnit; // قطعة=1 دستة=12 كرتونة=حسب الصنف

  /// السعر الفعلي للبند في هذا الطلب (قروش/وحدة).
  final int unitPricePiasters;

  /// سعر الوحدة الأساسي وقت إنشاء البند (لقطة للمراجعة، لا يُرسل
  /// للسيرفر — السيرفر يقرأ الأساسي بنفسه من product_units).
  final int? baseUnitPricePiasters;

  /// سعر خاص بهذا الطلب فقط (توصيل، مدير/سوبر). null = السعر الأساسي
  /// كما يحسبه السيرفر وقت المزامنة. لا يغيّر سعر المنتج أبدًا.
  final int? customUnitPricePiasters;

  const OrderItem({
    required this.productId,
    this.productUnitId,
    this.productName = '',
    required this.unitName,
    required this.quantity,
    this.piecesPerUnit = 1,
    required this.unitPricePiasters,
    this.baseUnitPricePiasters,
    this.customUnitPricePiasters,
  });

  bool get isPriceOverridden => customUnitPricePiasters != null;

  OrderItem copyWith({
    int? quantity,
    int? unitPricePiasters,
    int? baseUnitPricePiasters,
    int? customUnitPricePiasters,
    bool clearCustomPrice = false,
  }) =>
      OrderItem(
        productId: productId,
        productUnitId: productUnitId,
        productName: productName,
        unitName: unitName,
        quantity: quantity ?? this.quantity,
        piecesPerUnit: piecesPerUnit,
        unitPricePiasters: unitPricePiasters ?? this.unitPricePiasters,
        baseUnitPricePiasters:
            baseUnitPricePiasters ?? this.baseUnitPricePiasters,
        customUnitPricePiasters: clearCustomPrice
            ? null
            : (customUnitPricePiasters ?? this.customUnitPricePiasters),
      );

  int get baseQuantity => quantity * piecesPerUnit; // قطع
  int get lineTotalPiasters => quantity * unitPricePiasters;

  factory OrderItem.fromJson(Map<String, dynamic> j) {
    final qty = ((j['quantity_units'] ?? j['quantity']) as num?)?.round() ?? 0;
    final base =
        ((j['base_quantity_pieces'] ?? j['base_quantity']) as num?)?.round() ??
            0;
    final name = (j['unit_name'] ?? 'قطعة').toString();
    final pieces = j['pieces_per_unit'] != null
        ? ProductUnit.normalizePieces(
            name, (j['pieces_per_unit'] as num).toInt())
        : (qty > 0 && base > 0
            ? ProductUnit.normalizePieces(name, (base / qty).round())
            : ProductUnit.normalizePieces(name, null));
    final unitPrice = _p(j, 'unit_price_piasters', 'unit_price');
    // محلي/طابور: custom_unit_price_piasters صريح. سيرفر: price_overridden
    // + unit_price هو السعر الخاص نفسه وbase_unit_price الأساسي.
    final custom = (j['custom_unit_price_piasters'] ??
        j['order_unit_price_piasters']) as num?;
    return OrderItem(
      productId: j['product_id']?.toString() ?? '',
      productUnitId: (j['unit_id'] ?? j['product_unit_id'])?.toString(),
      productName: (j['product_name'] ?? '').toString(),
      unitName: name,
      quantity: qty,
      piecesPerUnit: pieces,
      unitPricePiasters: unitPrice,
      baseUnitPricePiasters: (j['base_unit_price_piasters'] as num?)?.toInt(),
      customUnitPricePiasters:
          custom?.toInt() ?? (j['price_overridden'] == true ? unitPrice : null),
    );
  }

  /// كاش محلي + حمولة طابور (قروش؛ التحويل للجنيه عند RPC فقط).
  Map<String, dynamic> toJson() => {
        'product_id': productId,
        'unit_id': (productUnitId?.startsWith('base-') ?? false)
            ? null
            : productUnitId,
        'product_name': productName,
        'unit_name': unitName,
        'quantity': quantity,
        'pieces_per_unit': piecesPerUnit,
        'base_quantity': baseQuantity,
        'unit_price_piasters': unitPricePiasters,
        'base_unit_price_piasters': baseUnitPricePiasters,
        'custom_unit_price_piasters': customUnitPricePiasters,
        'price_overridden': isPriceOverridden,
        'line_total_piasters': lineTotalPiasters,
      };

  /// بند RPC لطلب عميل/عهدة: تسعير سيرفر — لا سعر ولا خصم من العميل
  /// إطلاقًا. أي مفتاح سعر/خصم مخالف يرفضه السيرفر.
  Map<String, dynamic> toRpcJson() => {
        'product_id': productId,
        'unit_id': (productUnitId?.startsWith('base-') ?? false)
            ? null
            : productUnitId,
        'quantity_units': quantity,
      };

  /// بند RPC لطلب توصيل فقط: مثل [toRpcJson] + السعر الخاص بالطلب
  /// الحالي إن وُجد. السيرفر (create_delivery_order، مدير/سوبر فقط)
  /// يتحقق منه ويحفظه في delivery_order_items مع الأساسي، ولا يغيّر
  /// product_units. غياب المفتاح = السيرفر يسعّر بالأساسي الحالي.
  Map<String, dynamic> toDeliveryRpcJson() => {
        ...toRpcJson(),
        if (customUnitPricePiasters != null)
          'order_unit_price_piasters': customUnitPricePiasters,
      };
}

List<OrderItem> _items(Object? v) => ((v as List?) ?? const [])
    // بنود معدّلة قديمة superseded لا تظهر ولا تتحسب
    .where((e) => (e as Map)['superseded_at'] == null)
    .map((e) => OrderItem.fromJson(Map<String, dynamic>.from(e as Map)))
    .toList();

class CustomerOrder {
  final String id;
  final String customerId;
  final String customerName;
  final String repId;
  final List<OrderItem> items;
  final int totalPiasters;
  final int paidPiasters; // مدفوع من إجمالي الطلب نفسه فقط
  final String paymentType; // cash | transfer | credit | partial
  final String? paidMethod; // cash | transfer للجزء المدفوع
  final int oldDebtCollectedPiasters; // تحصيل دين قديم منفصل عن المدفوع
  final String status; // completed | cancelled
  final String? note;
  final String? clientOpId;
  final DateTime createdAt;
  final bool pendingSync;
  final String? syncError;

  const CustomerOrder({
    required this.id,
    required this.customerId,
    this.customerName = '',
    required this.repId,
    required this.items,
    required this.totalPiasters,
    required this.paidPiasters,
    required this.paymentType,
    this.paidMethod,
    this.oldDebtCollectedPiasters = 0,
    this.status = 'completed',
    this.note,
    this.clientOpId,
    required this.createdAt,
    this.pendingSync = false,
    this.syncError,
  });

  int get debtAddedPiasters => totalPiasters - paidPiasters;
  int get cashCollectedPiasters => paidPiasters + oldDebtCollectedPiasters;
  bool get isCancelled => status == 'cancelled';

  factory CustomerOrder.fromJson(Map<String, dynamic> j) => CustomerOrder(
        id: j['id']?.toString() ?? '',
        customerId: j['customer_id']?.toString() ?? '',
        customerName: (j['customer_name'] ?? '').toString(),
        repId: (j['rep_id'] ?? '').toString(),
        items: _items(j['order_items'] ?? j['items']),
        totalPiasters: _p(j, 'total_piasters', 'total'),
        paidPiasters: _p(j, 'paid_piasters', 'paid'),
        paymentType: (j['payment_type'] ?? 'cash').toString(),
        paidMethod: j['paid_method'] as String?,
        oldDebtCollectedPiasters:
            _p(j, 'old_debt_collected_piasters', 'old_debt_collected'),
        status: (j['status'] ?? 'completed').toString(),
        note: j['note'] as String?,
        clientOpId: (j['client_op_id'] ?? j['id'])?.toString(),
        createdAt: _t(j['created_at']),
        pendingSync: j['pending_sync'] as bool? ?? false,
        syncError: j['sync_error'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'customer_id': customerId,
        'customer_name': customerName,
        'rep_id': repId,
        'order_items': items.map((i) => i.toJson()).toList(),
        'total_piasters': totalPiasters,
        'paid_piasters': paidPiasters,
        'payment_type': paymentType,
        'paid_method': paidMethod,
        'old_debt_collected_piasters': oldDebtCollectedPiasters,
        'status': status,
        'note': note,
        'client_op_id': clientOpId,
        'created_at': createdAt.toIso8601String(),
        'pending_sync': pendingSync,
        'sync_error': syncError,
      };

  CustomerOrder copyWith({
    bool? pendingSync,
    String? status,
    String? syncError,
    bool clearSyncError = false,
    List<OrderItem>? items,
    int? totalPiasters,
    int? paidPiasters,
    String? paymentType,
    String? paidMethod,
    bool clearPaidMethod = false,
    int? oldDebtCollectedPiasters,
    String? note,
  }) =>
      CustomerOrder(
        id: id,
        customerId: customerId,
        customerName: customerName,
        repId: repId,
        items: items ?? this.items,
        totalPiasters: totalPiasters ?? this.totalPiasters,
        paidPiasters: paidPiasters ?? this.paidPiasters,
        paymentType: paymentType ?? this.paymentType,
        paidMethod: clearPaidMethod ? null : (paidMethod ?? this.paidMethod),
        oldDebtCollectedPiasters:
            oldDebtCollectedPiasters ?? this.oldDebtCollectedPiasters,
        status: status ?? this.status,
        note: note ?? this.note,
        clientOpId: clientOpId,
        createdAt: createdAt,
        pendingSync: pendingSync ?? this.pendingSync,
        syncError: clearSyncError ? null : (syncError ?? this.syncError),
      );
}

class DeliveryOrder {
  final String id;
  final String customerId;
  final String customerName;
  final String repId;
  final List<OrderItem> items;
  final int totalPiasters;
  final int paidPiasters;
  final String? paymentType;
  final String? paidMethod;
  final String status; // pending | delivered | cancelled
  final String? note;
  final String? clientOpId;
  final DateTime createdAt;
  final DateTime? deliveredAt;
  final bool pendingSync;

  /// تعارض ظاهر: اتلغى من المدير وهو في الطابور — يظهر ولا يُسلَّم.
  final String? conflictError;

  const DeliveryOrder({
    required this.id,
    required this.customerId,
    this.customerName = '',
    required this.repId,
    required this.items,
    required this.totalPiasters,
    this.paidPiasters = 0,
    this.paymentType,
    this.paidMethod,
    this.status = 'pending',
    this.note,
    this.clientOpId,
    required this.createdAt,
    this.deliveredAt,
    this.pendingSync = false,
    this.conflictError,
  });

  bool get isOpen => status == 'pending';
  bool get isCancelled => status == 'cancelled';
  int get remainingPiasters => totalPiasters - paidPiasters;

  factory DeliveryOrder.fromJson(Map<String, dynamic> j) => DeliveryOrder(
        id: j['id']?.toString() ?? '',
        customerId: j['customer_id']?.toString() ?? '',
        customerName: (j['customer_name'] ?? '').toString(),
        repId: (j['assigned_rep_id'] ?? j['rep_id'] ?? '').toString(),
        items: _items(j['delivery_order_items'] ?? j['items']),
        totalPiasters: _p(j, 'total_piasters', 'total'),
        paidPiasters: _p(j, 'paid_piasters', 'paid'),
        paymentType: j['payment_type'] as String?,
        paidMethod: j['paid_method'] as String?,
        status: (j['status'] ?? 'pending').toString(),
        note: j['note'] as String?,
        clientOpId: j['client_op_id'] as String?,
        createdAt: _t(j['created_at']),
        deliveredAt:
            DateTime.tryParse(j['delivered_at']?.toString() ?? '')?.toLocal(),
        pendingSync: j['pending_sync'] as bool? ?? false,
        conflictError: j['conflict_error'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'customer_id': customerId,
        'customer_name': customerName,
        'assigned_rep_id': repId,
        'delivery_order_items': items.map((i) => i.toJson()).toList(),
        'total_piasters': totalPiasters,
        'paid_piasters': paidPiasters,
        'payment_type': paymentType,
        'paid_method': paidMethod,
        'status': status,
        'note': note,
        'client_op_id': clientOpId,
        'created_at': createdAt.toIso8601String(),
        'delivered_at': deliveredAt?.toIso8601String(),
        'pending_sync': pendingSync,
        'conflict_error': conflictError,
      };

  DeliveryOrder copyWith({
    String? status,
    int? paidPiasters,
    String? paymentType,
    String? paidMethod,
    bool clearPaidMethod = false,
    DateTime? deliveredAt,
    bool? pendingSync,
    String? clientOpId,
    String? conflictError,
    bool clearDeliveredAt = false,
    bool clearConflictError = false,
  }) =>
      DeliveryOrder(
        id: id,
        customerId: customerId,
        customerName: customerName,
        repId: repId,
        items: items,
        totalPiasters: totalPiasters,
        paidPiasters: paidPiasters ?? this.paidPiasters,
        paymentType: paymentType ?? this.paymentType,
        paidMethod: clearPaidMethod ? null : (paidMethod ?? this.paidMethod),
        status: status ?? this.status,
        note: note,
        clientOpId: clientOpId ?? this.clientOpId,
        createdAt: createdAt,
        deliveredAt:
            clearDeliveredAt ? null : (deliveredAt ?? this.deliveredAt),
        pendingSync: pendingSync ?? this.pendingSync,
        conflictError:
            clearConflictError ? null : (conflictError ?? this.conflictError),
      );
}
