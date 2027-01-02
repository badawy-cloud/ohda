/// نماذج بيانات «عهدة».
library;

import 'dart:typed_data';

import 'core/utils/arabic_search.dart';
import 'core/utils/money.dart';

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
  int get balanceSign => switch (this) {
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

  /// إيميل العضو لو السيرفر/نظرة السوبر رجّعته — جدول العضوية نفسه
  /// قد لا يحمله، فغيابه لا يكسر شيئًا ويُعرض كغير متاح في الإدارة.
  final String? email;
  final Role role;
  final bool active;
  const Member(
      {required this.userId,
      required this.displayName,
      this.email,
      required this.role,
      this.active = true});
  factory Member.fromJson(Map<String, dynamic> j) => Member(
      userId: (j['user_id'] ?? j['id']) as String,
      displayName: j['display_name'] as String? ?? 'بدون اسم',
      email: (j['email'] as String?)?.trim().isEmpty ?? true
          ? null
          : (j['email'] as String).trim(),
      role: RoleX.fromDb(j['role'] as String?),
      active: j['active'] as bool? ?? true);
  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'display_name': displayName,
        'email': email,
        'role': role.db,
        'active': active
      };
  Member copyWith({Role? role, bool? active, String? email}) => Member(
      userId: userId,
      displayName: displayName,
      email: email ?? this.email,
      role: role ?? this.role,
      active: active ?? this.active);
}

class Product {
  final String id, name, unit;

  /// كود قصير فريد داخل النشاط (P-001) — للبحث والعرض السريع.
  final String? code;
  final String? category;
  final String? barcode;
  final String? baseUnit;

  /// سعر القطعة بالقروش (الوحدات وأسعارها في product_units).
  final int? salePricePiasters;
  final bool active;
  const Product(
      {required this.id,
      required this.name,
      required this.unit,
      this.code,
      this.category,
      this.barcode,
      this.baseUnit,
      this.salePricePiasters,
      this.active = true});
  factory Product.fromJson(Map<String, dynamic> j) => Product(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        unit: j['unit'] as String? ?? 'قطعة',
        code: (j['sku'] ?? j['code'])?.toString(),
        category: j['category']?.toString(),
        barcode: j['barcode']?.toString(),
        baseUnit: (j['base_unit'] ?? j['unit'])?.toString(),
        // sale_price مهجور في السيرفر (null دايمًا) — الأسعار في product_units
        salePricePiasters: (j['sale_price_piasters'] as num?)?.toInt(),
        active: j['active'] as bool? ?? true,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'unit': unit,
        'sku': code,
        'category': category,
        'barcode': barcode,
        'base_unit': baseUnit ?? unit,
        'sale_price_piasters': salePricePiasters,
        'active': active
      };
  String get displayCode => code ?? '—';
  // البحث يشمل الباركود والتصنيف كمان، عشان المندوب يلاقي الصنف
  // برقم الباركود أو اسم التصنيف في الفاتورة والعهدة والمنتجات،
  // مش بس في شاشة التوصيل.
  String get searchText =>
      normalizeArabicSearch('$name ${code ?? ''} ${barcode ?? ''} '
          '${category ?? ''}');
  bool matches(String query) => arabicSearchMatches(
      '$name ${code ?? ''} ${barcode ?? ''} ${category ?? ''}', query);

  Product copyWith(
          {String? name,
          String? unit,
          String? code,
          String? category,
          String? barcode,
          String? baseUnit,
          int? salePricePiasters,
          bool? active}) =>
      Product(
          id: id,
          name: name ?? this.name,
          unit: unit ?? this.unit,
          code: code ?? this.code,
          category: category ?? this.category,
          barcode: barcode ?? this.barcode,
          baseUnit: baseUnit ?? this.baseUnit,
          salePricePiasters: salePricePiasters ?? this.salePricePiasters,
          active: active ?? this.active);
}

class LoadItem {
  final String productId;
  final int quantity; // قطع
  final String? unitId;
  final String? unitName;
  final int? quantityUnits;
  const LoadItem(
      {required this.productId,
      required this.quantity,
      this.unitId,
      this.unitName,
      this.quantityUnits});
  factory LoadItem.fromJson(Map<String, dynamic> j) => LoadItem(
      productId: j['product_id'] as String,
      quantity: ((j['quantity_pieces'] ?? j['quantity']) as num?)?.round() ?? 0,
      unitId: j['unit_id'] as String?,
      unitName: j['unit_name'] as String?,
      quantityUnits: (j['quantity_units'] as num?)?.round());
  Map<String, dynamic> toJson() => {
        'product_id': productId,
        'quantity': quantity,
        'unit_id': unitId,
        'unit_name': unitName,
        'quantity_units': quantityUnits,
      };
}

class LoadOrder {
  final String id, repId;
  final LoadStatus status;
  final List<LoadItem> items;
  final String? note;
  final DateTime createdAt;
  final DateTime? confirmedAt;

  /// عملية صرف العهدة اللي عملت التحميل. التحميل المحلي قبل
  /// المزامنة id بتاعه هو clientOpId نفسه، والسيرفر بيولّد id
  /// مختلف — فتساويهم معناه إن المعرّف المحلي لسه ما اتبدلش
  /// بمعرّف السيرفر ومينفعش يتبعت للسيرفر مباشرة.
  final String? clientOpId;
  const LoadOrder({
    required this.id,
    required this.repId,
    required this.status,
    required this.items,
    this.note,
    required this.createdAt,
    this.confirmedAt,
    this.clientOpId,
  });
  int get totalQty => items.fold(0, (s, i) => s + i.quantity);
  factory LoadOrder.fromJson(Map<String, dynamic> j) => LoadOrder(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        status: LoadStatusX.fromDb(j['status'] as String?),
        items: ((j['load_items'] as List?) ?? const [])
            .map((e) => LoadItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        note: j['note'] as String?,
        createdAt:
            DateTime.tryParse(j['created_at'] as String? ?? '')?.toLocal() ??
                DateTime.now(),
        confirmedAt:
            DateTime.tryParse(j['confirmed_at'] as String? ?? '')?.toLocal(),
        clientOpId: j['client_op_id'] as String?,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'status': status.name,
        'note': note,
        'created_at': createdAt.toIso8601String(),
        'confirmed_at': confirmedAt?.toIso8601String(),
        'client_op_id': clientOpId,
        'load_items': items.map((i) => i.toJson()).toList(),
      };
  LoadOrder copyWith({LoadStatus? status, DateTime? confirmedAt}) => LoadOrder(
      id: id,
      repId: repId,
      status: status ?? this.status,
      items: items,
      note: note,
      createdAt: createdAt,
      confirmedAt: confirmedAt ?? this.confirmedAt,
      clientOpId: clientOpId);
}

class Movement {
  final String id, repId, productId;
  final MovementType type;
  final int quantity; // قطع صحيحة (موقعة في reversal/adjustment)
  final int? unitPricePiasters;
  final int? totalPiasters;
  final String? paymentType; // cash | credit
  final String? customerName, note, reversesId, clientOpId;
  final String? orderId, customerId, deliveryOrderId;
  final DateTime createdAt;
  final bool pendingSync;
  const Movement({
    required this.id,
    required this.repId,
    required this.productId,
    required this.type,
    required this.quantity,
    this.unitPricePiasters,
    this.totalPiasters,
    this.paymentType,
    this.customerName,
    this.note,
    this.reversesId,
    this.clientOpId,
    this.orderId,
    this.customerId,
    this.deliveryOrderId,
    required this.createdAt,
    this.pendingSync = false,
  });
  int get totalPiastersCalc =>
      totalPiasters ?? (unitPricePiasters ?? 0) * quantity;
  // حركة اترفضت نهائيًا في المزامنة: باينة في السجل بسببها،
  // بس أثرها ما يتحسبش في أي رصيد أو إجمالي.
  bool get isSyncRejected => note?.contains('[اترفضت:') ?? false;
  factory Movement.fromJson(Map<String, dynamic> j) => Movement(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        productId: j['product_id'] as String? ?? '',
        type: MovementTypeX.fromDb(j['type'] as String?),
        quantity:
            ((j['quantity_pieces'] ?? j['quantity']) as num?)?.round() ?? 0,
        // unit_price في السيرفر bigint قروش
        unitPricePiasters:
            ((j['unit_price_piasters'] ?? j['unit_price']) as num?)?.toInt(),
        totalPiasters: ((j['total_piasters'] ??
                j['total_amount_piasters'] ??
                j['total_amount']) as num?)
            ?.toInt(),
        paymentType: j['payment_type'] as String?,
        customerName: j['customer_name'] as String?,
        note: j['note'] as String?,
        reversesId: j['reverses_id'] as String?,
        clientOpId: j['client_op_id'] as String?,
        orderId: j['order_id'] as String?,
        customerId: j['customer_id'] as String?,
        deliveryOrderId: j['delivery_order_id'] as String?,
        createdAt:
            DateTime.tryParse(j['created_at'] as String? ?? '')?.toLocal() ??
                DateTime.now(),
        pendingSync: j['pending_sync'] as bool? ?? false,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'product_id': productId,
        'type': type.db,
        'quantity': quantity,
        'unit_price_piasters': unitPricePiasters,
        'total_piasters': totalPiasters,
        'payment_type': paymentType,
        'customer_name': customerName,
        'note': note,
        'reverses_id': reversesId,
        'client_op_id': clientOpId,
        'order_id': orderId,
        'customer_id': customerId,
        'delivery_order_id': deliveryOrderId,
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
  final String? note, reviewNote, clientOpId;
  final bool needsReapproval;
  const DayClosing({
    required this.id,
    required this.repId,
    required this.date,
    required this.status,
    required this.totals,
    this.note,
    this.reviewNote,
    this.clientOpId,
    this.needsReapproval = false,
  });
  DayClosing copyWith(
          {ClosingStatus? status,
          String? reviewNote,
          bool clearReviewNote = false}) =>
      DayClosing(
        id: id,
        repId: repId,
        date: date,
        status: status ?? this.status,
        totals: totals,
        note: note,
        reviewNote: clearReviewNote ? null : (reviewNote ?? this.reviewNote),
        clientOpId: clientOpId,
        needsReapproval: needsReapproval,
      );
  factory DayClosing.fromJson(Map<String, dynamic> j) => DayClosing(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        date: DateTime.tryParse(j['closing_date'] as String? ?? '') ??
            DateTime.now(),
        status: ClosingStatusX.fromDb(j['status'] as String?),
        totals: {
          ...Map<String, dynamic>.from(j['totals'] as Map? ?? const {}),
          for (final k in const [
            'cash_sales_piasters',
            'transfer_sales_piasters',
            'credit_sales_piasters',
            'delivery_cash_piasters',
            'delivery_transfer_piasters',
            'delivery_credit_piasters',
            'collections_cash_piasters',
            'collections_transfer_piasters',
            'collections_total_piasters',
            'expenses_piasters',
            'expenses_submitted_piasters',
            'expenses_approved_piasters',
            'gross_cash_piasters',
            'net_cash_due_piasters',
            'transfer_total_piasters',
            'credit_total_piasters'
          ])
            if (j[k] != null) k: (j[k] as num).toInt(),
          if (j['custody_snapshot'] != null)
            'custody_snapshot': j['custody_snapshot'],
        },
        note: j['note'] as String?,
        reviewNote: j['review_note'] as String?,
        clientOpId: j['client_op_id'] as String?,
        needsReapproval: j['needs_reapproval'] == true,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'closing_date': date.toIso8601String(),
        'status': status.name,
        'totals': totals,
        'note': note,
        'review_note': reviewNote,
        'client_op_id': clientOpId,
        'needs_reapproval': needsReapproval,
      };
}

/// تنسيق أرقام عربي مبسط: 12 / 12.5 من غير كسور زائدة.
String fmtQty(num v) {
  if (v == v.round()) return v.toInt().toString();
  return v
      .toStringAsFixed(2)
      .replaceAll(RegExp(r'0+$'), '')
      .replaceAll(RegExp(r'\.$'), '');
}

String fmtMoney(int piasters) => '${piastersToText(piasters)} ج';

String fmtDate(DateTime d) => '${d.day}/${d.month}/${d.year}';
String fmtTime(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${d.hour < 12 ? 'صباحًا' : 'مساءً'}';
}

bool sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// وقت القاهرة (UTC+2 شتاءً، UTC+3 صيفًا — تقريب عملي لحد اليوم)
/// كلحظة معيّنة على ساعة حائط القاهرة.
DateTime cairoWall(DateTime t) {
  final utc = t.toUtc();
  final dst = (utc.month > 4 && utc.month < 10) ||
      (utc.month == 4 && utc.day >= 24) ||
      (utc.month == 10 && utc.day <= 29);
  return utc.add(Duration(hours: dst ? 3 : 2));
}

DateTime cairoNow() => cairoWall(DateTime.now());

/// نفس يوم العمل (القاهرة) للحظتين حقيقيتين، مهما كانت منطقة
/// الجهاز: مقارنة createdAt المحلي بـ cairoNow() كانت بترفض
/// إلغاء طلب اتعمل من دقائق بين 12 و2 صباحًا على جهاز مش قاهري.
bool sameCairoDay(DateTime a, DateTime b) =>
    sameDay(cairoWall(a), cairoWall(b));

/// هل اللحظة الحقيقية دي وقعت في يوم العمل القاهري [cairoDay]
/// (تاريخ بحقول ساعة حائط القاهرة زي cairoNow() أو يوم مختار)؟
/// إجماليات اليوم والسجل بياخدوا اليوم بالمعنى ده، فالحركات
/// والطلبات بتتحسب بيوم القاهرة مهما كانت منطقة الجهاز — زي
/// ملخص الرئيسية وتقفيل السيرفر، مش بيوم الجهاز.
bool onCairoDay(DateTime instant, DateTime cairoDay) =>
    sameDay(cairoWall(instant), cairoDay);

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
  final String? customerId;
  final List<Map<String, dynamic>> manualItems;
  final String settlementStatus;
  final String? paidMethod;
  final DateTime? settledAt;
  final DateTime date;
  final String? invoiceNumber, note, imagePath, reviewNote, clientOpId;
  final int totalPiasters, paidPiasters;
  final InvoiceStatus status;
  final bool pendingSync;
  final Uint8List? imageBytes;
  const Invoice({
    required this.id,
    required this.repId,
    required this.shopName,
    this.customerId,
    this.manualItems = const [],
    this.settlementStatus = 'legacy',
    this.paidMethod,
    this.settledAt,
    required this.date,
    this.invoiceNumber,
    this.note,
    this.imagePath,
    this.reviewNote,
    this.clientOpId,
    required this.totalPiasters,
    required this.paidPiasters,
    this.status = InvoiceStatus.pending,
    this.pendingSync = false,
    this.imageBytes,
  });
  int get remainingPiasters => totalPiasters - paidPiasters;

  /// المرفوضة/الملغاة تفضل ظاهرة في القوائم بسببها، بس ما تدخلش
  /// إجماليات اليوم ولا «لسه ما اتسوتش» — زي حساب التقفيل بالظبط،
  /// وهي أصلًا ما تتسواش (canSettle بيستبعد المرفوضة).
  bool get countsInTotals =>
      status != InvoiceStatus.cancelled && status != InvoiceStatus.rejected;
  bool get isSettled => settlementStatus == 'settled';
  bool get isUnsettled => settlementStatus == 'unsettled';
  factory Invoice.fromJson(Map<String, dynamic> j) => Invoice(
        id: j['id'] as String,
        repId: j['rep_id'] as String,
        shopName: j['shop_name'] as String? ?? '',
        customerId: j['customer_id'] as String?,
        manualItems: ((j['manual_items'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList(),
        settlementStatus: j['settlement_status'] as String? ?? 'legacy',
        paidMethod: j['paid_method'] as String?,
        settledAt:
            DateTime.tryParse(j['settled_at'] as String? ?? '')?.toLocal(),
        date: DateTime.tryParse(j['invoice_date'] as String? ?? '') ??
            DateTime.now(),
        invoiceNumber: j['invoice_number'] as String?,
        note: j['note'] as String?,
        imagePath: j['image_path'] as String?,
        reviewNote: j['review_note'] as String?,
        clientOpId: j['client_op_id'] as String?,
        totalPiasters: j['total_piasters'] != null
            ? (j['total_piasters'] as num).toInt()
            : piastersFromPounds(j['total_amount']),
        paidPiasters: j['paid_piasters'] != null
            ? (j['paid_piasters'] as num).toInt()
            : piastersFromPounds(j['paid_amount']),
        status: InvoiceStatusX.fromDb(j['status'] as String?),
        pendingSync: j['pending_sync'] as bool? ?? false,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'shop_name': shopName,
        'customer_id': customerId,
        'manual_items': manualItems,
        'settlement_status': settlementStatus,
        'paid_method': paidMethod,
        'settled_at': settledAt?.toIso8601String(),
        'invoice_date': date.toIso8601String(),
        'invoice_number': invoiceNumber,
        'note': note,
        'image_path': imagePath,
        'review_note': reviewNote,
        'client_op_id': clientOpId,
        'total_piasters': totalPiasters,
        'paid_piasters': paidPiasters,
        'status': status.name,
        'pending_sync': pendingSync,
      };
  Invoice copyWith(
          {String? repId,
          InvoiceStatus? status,
          String? reviewNote,
          bool? pendingSync,
          String? imagePath,
          int? paidPiasters,
          String? settlementStatus,
          String? paidMethod,
          DateTime? settledAt,
          bool clearPaidMethod = false,
          bool clearSettledAt = false,
          bool clearImagePath = false,
          bool clearReviewNote = false}) =>
      Invoice(
        id: id,
        repId: repId ?? this.repId,
        shopName: shopName,
        customerId: customerId,
        manualItems: manualItems,
        settlementStatus: settlementStatus ?? this.settlementStatus,
        paidMethod: clearPaidMethod ? null : (paidMethod ?? this.paidMethod),
        settledAt: clearSettledAt ? null : (settledAt ?? this.settledAt),
        date: date,
        invoiceNumber: invoiceNumber,
        note: note,
        imagePath: clearImagePath ? null : (imagePath ?? this.imagePath),
        reviewNote: clearReviewNote ? null : (reviewNote ?? this.reviewNote),
        clientOpId: clientOpId,
        totalPiasters: totalPiasters,
        paidPiasters: paidPiasters ?? this.paidPiasters,
        status: status ?? this.status,
        pendingSync: pendingSync ?? this.pendingSync,
        imageBytes: imageBytes,
      );
}
