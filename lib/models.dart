/// نماذج بيانات «عهدة».
library;

import 'dart:typed_data';

enum Role { supplier, rep }

extension RoleX on Role {
  String get label => this == Role.supplier ? 'مورد' : 'مندوب';
  String get db => name;
  static Role fromDb(String? v) => v == 'supplier' ? Role.supplier : Role.rep;
}

enum LoadStatus { pending, confirmed, cancelled }

extension LoadStatusX on LoadStatus {
  String get label => switch (this) {
        LoadStatus.pending => 'بانتظار تأكيد المندوب',
        LoadStatus.confirmed => 'مستلمة',
        LoadStatus.cancelled => 'ملغاة',
      };
  static LoadStatus fromDb(String? v) => switch (v) {
        'confirmed' => LoadStatus.confirmed,
        'cancelled' => LoadStatus.cancelled,
        _ => LoadStatus.pending,
      };
}

enum MovementType {
  sale,
  customerReturn,
  supplierReturn,
  damaged,
  collection,
  adjustment,
  reversal
}

extension MovementTypeX on MovementType {
  String get label => switch (this) {
        MovementType.sale => 'بيع',
        MovementType.customerReturn => 'مرتجع من عميل',
        MovementType.supplierReturn => 'مرتجع للمورد',
        MovementType.damaged => 'تالف',
        MovementType.collection => 'تحصيل',
        MovementType.adjustment => 'تسوية',
        MovementType.reversal => 'إلغاء حركة',
      };
  String get db => switch (this) {
        MovementType.sale => 'sale',
        MovementType.customerReturn => 'customer_return',
        MovementType.supplierReturn => 'supplier_return',
        MovementType.damaged => 'damaged',
        MovementType.collection => 'collection',
        MovementType.adjustment => 'adjustment',
        MovementType.reversal => 'reversal',
      };
  static MovementType fromDb(String? v) => switch (v) {
        'customer_return' => MovementType.customerReturn,
        'supplier_return' => MovementType.supplierReturn,
        'damaged' => MovementType.damaged,
        'collection' => MovementType.collection,
        'adjustment' => MovementType.adjustment,
        'reversal' => MovementType.reversal,
        _ => MovementType.sale,
      };

  /// أثر الحركة على رصيد العربية (للكمية الواحدة).
  double get balanceSign => switch (this) {
        MovementType.sale => -1,
        MovementType.customerReturn => 1,
        MovementType.supplierReturn => -1,
        MovementType.damaged => -1,
        MovementType.collection => 0,
        MovementType.adjustment => 1,
        MovementType.reversal => 0, // تُحسب من الحركة الأصلية
      };
}

class Business {
  final String id, name, inviteCode;
  final bool active;
  const Business(
      {required this.id,
      required this.name,
      required this.inviteCode,
      this.active = true});
  factory Business.fromJson(Map<String, dynamic> j) => Business(
      id: j['id'] as String,
      name: j['name'] as String? ?? '',
      inviteCode: j['invite_code'] as String? ?? '',
      active: j['active'] as bool? ?? true);
  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'invite_code': inviteCode, 'active': active};
  Business copyWith({bool? active}) => Business(
      id: id,
      name: name,
      inviteCode: inviteCode,
      active: active ?? this.active);
}

class Member {
  final String userId, displayName;
  final Role role;
  final bool active;
  const Member(
      {required this.userId,
      required this.displayName,
      required this.role,
      this.active = true});
  factory Member.fromJson(Map<String, dynamic> j) => Member(
      userId: j['user_id'] as String,
      displayName: j['display_name'] as String? ?? 'بدون اسم',
      role: RoleX.fromDb(j['role'] as String?),
      active: j['active'] as bool? ?? true);
  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'display_name': displayName,
        'role': role.db,
        'active': active
      };
  Member copyWith({Role? role, bool? active}) => Member(
      userId: userId,
      displayName: displayName,
      role: role ?? this.role,
      active: active ?? this.active);
}

class Product {
  final String id, name, unit;
  final double? salePrice;
  final bool active;
  const Product(
      {required this.id,
      required this.name,
      required this.unit,
      this.salePrice,
      this.active = true});
  factory Product.fromJson(Map<String, dynamic> j) => Product(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        unit: j['unit'] as String? ?? 'قطعة',
        salePrice: (j['sale_price'] as num?)?.toDouble(),
        active: j['active'] as bool? ?? true,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'unit': unit,
        'sale_price': salePrice,
        'active': active
      };
  Product copyWith(
          {String? name, String? unit, double? salePrice, bool? active}) =>
      Product(
          id: id,
          name: name ?? this.name,
          unit: unit ?? this.unit,
          salePrice: salePrice ?? this.salePrice,
          active: active ?? this.active);
}

class LoadItem {
  final String productId;
  final double quantity;
  const LoadItem({required this.productId, required this.quantity});
  factory LoadItem.fromJson(Map<String, dynamic> j) => LoadItem(
      productId: j['product_id'] as String,
      quantity: (j['quantity'] as num?)?.toDouble() ?? 0);
  Map<String, dynamic> toJson() =>
      {'product_id': productId, 'quantity': quantity};
}

class LoadOrder {
  final String id, repId;
  final LoadStatus status;
  final List<LoadItem> items;
  final String? note;
  final DateTime createdAt;
  final DateTime? confirmedAt;
  const LoadOrder({
    required this.id,
    required this.repId,
    required this.status,
    required this.items,
    this.note,
    required this.createdAt,
    this.confirmedAt,
  });
  double get totalQty => items.fold(0, (s, i) => s + i.quantity);
  factory LoadOrder.fromJson(Map<String, dynamic> j) => LoadOrder(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        status: LoadStatusX.fromDb(j['status'] as String?),
        items: ((j['load_items'] as List?) ?? const [])
            .map((e) => LoadItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        note: j['note'] as String?,
        createdAt: DateTime.tryParse(j['created_at'] as String? ?? '') ??
            DateTime.now(),
        confirmedAt: DateTime.tryParse(j['confirmed_at'] as String? ?? ''),
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'status': status.name,
        'note': note,
        'created_at': createdAt.toIso8601String(),
        'confirmed_at': confirmedAt?.toIso8601String(),
        'load_items': items.map((i) => i.toJson()).toList(),
      };
  LoadOrder copyWith({LoadStatus? status, DateTime? confirmedAt}) => LoadOrder(
      id: id,
      repId: repId,
      status: status ?? this.status,
      items: items,
      note: note,
      createdAt: createdAt,
      confirmedAt: confirmedAt ?? this.confirmedAt);
}

class Movement {
  final String id, repId, productId;
  final MovementType type;
  final double quantity;
  final double? unitPrice;
  final double? totalAmount;
  final String? paymentType; // cash | credit
  final String? customerName, note, reversesId, clientOpId;
  final DateTime createdAt;
  final bool pendingSync;
  const Movement({
    required this.id,
    required this.repId,
    required this.productId,
    required this.type,
    required this.quantity,
    this.unitPrice,
    this.totalAmount,
    this.paymentType,
    this.customerName,
    this.note,
    this.reversesId,
    this.clientOpId,
    required this.createdAt,
    this.pendingSync = false,
  });
  double get total => totalAmount ?? (unitPrice ?? 0) * quantity;
  factory Movement.fromJson(Map<String, dynamic> j) => Movement(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        productId: j['product_id'] as String? ?? '',
        type: MovementTypeX.fromDb(j['type'] as String?),
        quantity: (j['quantity'] as num?)?.toDouble() ?? 0,
        unitPrice: (j['unit_price'] as num?)?.toDouble(),
        totalAmount: (j['total_amount'] as num?)?.toDouble(),
        paymentType: j['payment_type'] as String?,
        customerName: j['customer_name'] as String?,
        note: j['note'] as String?,
        reversesId: j['reverses_id'] as String?,
        clientOpId: j['client_op_id'] as String?,
        createdAt: DateTime.tryParse(j['created_at'] as String? ?? '') ??
            DateTime.now(),
        pendingSync: j['pending_sync'] as bool? ?? false,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'product_id': productId,
        'type': type.db,
        'quantity': quantity,
        'unit_price': unitPrice,
        'total_amount': totalAmount,
        'payment_type': paymentType,
        'customer_name': customerName,
        'note': note,
        'reverses_id': reversesId,
        'client_op_id': clientOpId,
        'created_at': createdAt.toIso8601String(),
        'pending_sync': pendingSync,
      };
}

enum ClosingStatus { submitted, approved, returned }

extension ClosingStatusX on ClosingStatus {
  String get label => switch (this) {
        ClosingStatus.submitted => 'بانتظار مراجعة المورد',
        ClosingStatus.approved => 'معتمدة',
        ClosingStatus.returned => 'مرجّعة بملاحظة',
      };
  static ClosingStatus fromDb(String? v) => switch (v) {
        'approved' => ClosingStatus.approved,
        'returned' => ClosingStatus.returned,
        _ => ClosingStatus.submitted,
      };
}

class DayClosing {
  final String id, repId;
  final DateTime date;
  final ClosingStatus status;
  final Map<String, dynamic> totals;
  final String? note, reviewNote;
  const DayClosing({
    required this.id,
    required this.repId,
    required this.date,
    required this.status,
    required this.totals,
    this.note,
    this.reviewNote,
  });
  factory DayClosing.fromJson(Map<String, dynamic> j) => DayClosing(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        date: DateTime.tryParse(j['closing_date'] as String? ?? '') ??
            DateTime.now(),
        status: ClosingStatusX.fromDb(j['status'] as String?),
        totals: Map<String, dynamic>.from(j['totals'] as Map? ?? const {}),
        note: j['note'] as String?,
        reviewNote: j['review_note'] as String?,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'closing_date': date.toIso8601String(),
        'status': status.name,
        'totals': totals,
        'note': note,
        'review_note': reviewNote,
      };
}

/// تنسيق أرقام عربي مبسط: 12 / 12.5 من غير كسور زائدة.
String fmtQty(double v) {
  if (v == v.roundToDouble()) return v.toInt().toString();
  return v
      .toStringAsFixed(2)
      .replaceAll(RegExp(r'0+$'), '')
      .replaceAll(RegExp(r'\.$'), '');
}

String fmtMoney(double v) => '${fmtQty(v)} ج';

String fmtDate(DateTime d) => '${d.day}/${d.month}/${d.year}';
String fmtTime(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${d.hour < 12 ? 'صباحًا' : 'مساءً'}';
}

bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// وقت القاهرة الآن (UTC+2 شتاءً، UTC+3 صيفًا — تقريب عملي لحد اليوم).
DateTime cairoNow() {
  final utc = DateTime.now().toUtc();
  final dst = (utc.month > 4 && utc.month < 10) ||
      (utc.month == 4 && utc.day >= 24) ||
      (utc.month == 10 && utc.day <= 29);
  return utc.add(Duration(hours: dst ? 3 : 2));
}

enum InvoiceStatus { pending, approved, rejected, cancelled }

extension InvoiceStatusX on InvoiceStatus {
  String get label => switch (this) {
        InvoiceStatus.pending => 'بانتظار مراجعة المدير',
        InvoiceStatus.approved => 'معتمدة',
        InvoiceStatus.rejected => 'مرفوضة',
        InvoiceStatus.cancelled => 'ملغاة',
      };
  static InvoiceStatus fromDb(String? v) => switch (v) {
        'approved' => InvoiceStatus.approved,
        'rejected' => InvoiceStatus.rejected,
        'cancelled' => InvoiceStatus.cancelled,
        _ => InvoiceStatus.pending,
      };
}

class Invoice {
  final String id, repId, shopName;
  final DateTime date;
  final String? invoiceNumber, note, imagePath, reviewNote, clientOpId;
  final double totalAmount, paidAmount;
  final InvoiceStatus status;
  final bool pendingSync;
  final Uint8List? imageBytes;
  const Invoice({
    required this.id,
    required this.repId,
    required this.shopName,
    required this.date,
    this.invoiceNumber,
    this.note,
    this.imagePath,
    this.reviewNote,
    this.clientOpId,
    required this.totalAmount,
    required this.paidAmount,
    this.status = InvoiceStatus.pending,
    this.pendingSync = false,
    this.imageBytes,
  });
  double get remaining => totalAmount - paidAmount;
  factory Invoice.fromJson(Map<String, dynamic> j) => Invoice(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        shopName: j['shop_name'] as String? ?? '',
        date: DateTime.tryParse(j['invoice_date'] as String? ?? '') ??
            DateTime.now(),
        invoiceNumber: j['invoice_number'] as String?,
        note: j['note'] as String?,
        imagePath: j['image_path'] as String?,
        reviewNote: j['review_note'] as String?,
        clientOpId: j['client_op_id'] as String?,
        totalAmount: (j['total_amount'] as num?)?.toDouble() ?? 0,
        paidAmount: (j['paid_amount'] as num?)?.toDouble() ?? 0,
        status: InvoiceStatusX.fromDb(j['status'] as String?),
        pendingSync: j['pending_sync'] as bool? ?? false,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'shop_name': shopName,
        'invoice_date': date.toIso8601String(),
        'invoice_number': invoiceNumber,
        'note': note,
        'image_path': imagePath,
        'review_note': reviewNote,
        'client_op_id': clientOpId,
        'total_amount': totalAmount,
        'paid_amount': paidAmount,
        'status': status.name,
        'pending_sync': pendingSync,
      };
  Invoice copyWith(
          {InvoiceStatus? status,
          String? reviewNote,
          bool? pendingSync,
          String? imagePath}) =>
      Invoice(
        id: id,
        repId: repId,
        shopName: shopName,
        date: date,
        invoiceNumber: invoiceNumber,
        note: note,
        imagePath: imagePath ?? this.imagePath,
        reviewNote: reviewNote ?? this.reviewNote,
        clientOpId: clientOpId,
        totalAmount: totalAmount,
        paidAmount: paidAmount,
        status: status ?? this.status,
        pendingSync: pendingSync ?? this.pendingSync,
        imageBytes: imageBytes,
      );
}
