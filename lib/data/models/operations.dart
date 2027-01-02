/// مصاريف، تنبيهات نقص، زيارات خط سير، ودفتر حساب العميل (ledger).
/// فلوس قروش صحيحة.
library;

DateTime _t(Object? v) =>
    DateTime.tryParse(v?.toString() ?? '')?.toLocal() ?? DateTime.now();
int _p(Map<String, dynamic> j, String piastersKey, [String? _]) =>
    (j[piastersKey] as num?)?.toInt() ?? 0;

class Expense {
  final String id;
  final String repId;
  final String category; // fuel | toll | maintenance | other
  final int amountPiasters;
  final String? note;
  final String? imagePath;
  final DateTime expenseDate;
  final String status; // submitted | approved | rejected
  final String? clientOpId;
  final DateTime createdAt;
  final bool pendingSync;
  final bool imagePending; // الصورة في طابور الصور المنفصل لسه

  const Expense({
    required this.id,
    required this.repId,
    required this.category,
    required this.amountPiasters,
    this.note,
    this.imagePath,
    required this.expenseDate,
    this.status = 'submitted',
    this.clientOpId,
    required this.createdAt,
    this.pendingSync = false,
    this.imagePending = false,
  });

  factory Expense.fromJson(Map<String, dynamic> j) => Expense(
        id: j['id']?.toString() ?? '',
        repId: (j['rep_id'] ?? '').toString(),
        category: (j['category'] ?? 'other').toString(),
        amountPiasters: _p(j, 'amount_piasters', 'amount'),
        note: j['note'] as String?,
        imagePath: j['image_path'] as String?,
        expenseDate: _t(j['expense_date'] ?? j['created_at']),
        status: (j['status'] ?? 'submitted').toString(),
        clientOpId: (j['client_op_id'] ?? j['id'])?.toString(),
        createdAt: _t(j['created_at']),
        pendingSync: j['pending_sync'] as bool? ?? false,
        imagePending: j['image_pending'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'category': category,
        'amount_piasters': amountPiasters,
        'note': note,
        'image_path': imagePath,
        'expense_date': expenseDate.toIso8601String().substring(0, 10),
        'status': status,
        'client_op_id': clientOpId,
        'created_at': createdAt.toIso8601String(),
        'pending_sync': pendingSync,
        'image_pending': imagePending,
      };

  Expense copyWith(
          {bool? pendingSync,
          String? status,
          String? imagePath,
          bool clearImagePath = false,
          bool? imagePending}) =>
      Expense(
        id: id,
        repId: repId,
        category: category,
        amountPiasters: amountPiasters,
        note: note,
        imagePath: clearImagePath ? null : (imagePath ?? this.imagePath),
        expenseDate: expenseDate,
        status: status ?? this.status,
        clientOpId: clientOpId,
        createdAt: createdAt,
        pendingSync: pendingSync ?? this.pendingSync,
        imagePending: imagePending ?? this.imagePending,
      );
}

class StockAlert {
  final String id;
  final String repId;
  final String productId;
  final String productName;
  final String unitName;
  final int quantityLeftPieces;
  final String? note;
  final String status; // open | acknowledged | resolved
  final String? clientOpId;
  final DateTime createdAt;
  final bool pendingSync;

  const StockAlert({
    required this.id,
    required this.repId,
    required this.productId,
    this.productName = '',
    this.unitName = 'قطعة',
    this.quantityLeftPieces = 0,
    this.note,
    this.status = 'open',
    this.clientOpId,
    required this.createdAt,
    this.pendingSync = false,
  });

  StockAlert copyWith({String? status, bool? pendingSync, String? note}) =>
      StockAlert(
        id: id,
        repId: repId,
        productId: productId,
        productName: productName,
        unitName: unitName,
        quantityLeftPieces: quantityLeftPieces,
        note: note ?? this.note,
        status: status ?? this.status,
        clientOpId: clientOpId,
        createdAt: createdAt,
        pendingSync: pendingSync ?? this.pendingSync,
      );

  String get message =>
      note?.isNotEmpty == true ? note! : 'المتبقي $quantityLeftPieces قطعة';

  factory StockAlert.fromJson(Map<String, dynamic> j) => StockAlert(
        id: j['id']?.toString() ?? '',
        repId: (j['rep_id'] ?? '').toString(),
        productId: j['product_id']?.toString() ?? '',
        productName: (j['product_name'] ?? '').toString(),
        unitName: (j['unit_name'] ?? 'قطعة').toString(),
        quantityLeftPieces:
            ((j['quantity_left_pieces'] ?? j['quantity_left']) as num?)
                    ?.round() ??
                0,
        note: (j['note'] ?? j['message']) as String?,
        status: (j['status'] ?? 'open').toString(),
        // صف السيرفر بيحمل آخر عملية في last_client_op_id،
        // والكاش المحلي في client_op_id.
        clientOpId: (j['client_op_id'] ?? j['last_client_op_id'])?.toString(),
        createdAt: _t(j['created_at']),
        pendingSync: j['pending_sync'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'rep_id': repId,
        'product_id': productId,
        'product_name': productName,
        'unit_name': unitName,
        'quantity_left_pieces': quantityLeftPieces,
        'note': note,
        'status': status,
        'client_op_id': clientOpId,
        'created_at': createdAt.toIso8601String(),
        'pending_sync': pendingSync,
      };
}

class RouteVisit {
  final String id;
  final String customerId;
  final String customerName;
  final String repId;
  final String outcome; // purchased | no_purchase | ordered | collected
  final String? reason;
  final String? note;
  final String? clientOpId;
  final DateTime createdAt;
  final bool pendingSync;

  const RouteVisit({
    required this.id,
    required this.customerId,
    this.customerName = '',
    required this.repId,
    required this.outcome,
    this.reason,
    this.note,
    this.clientOpId,
    required this.createdAt,
    this.pendingSync = false,
  });

  factory RouteVisit.fromJson(Map<String, dynamic> j) => RouteVisit(
        id: j['id']?.toString() ?? '',
        customerId: j['customer_id']?.toString() ?? '',
        customerName: (j['customer_name'] ?? '').toString(),
        repId: (j['rep_id'] ?? '').toString(),
        outcome: (j['result'] ?? j['outcome'] ?? 'no_purchase').toString(),
        reason: j['reason'] as String?,
        note: j['note'] as String?,
        clientOpId: j['client_op_id'] as String?,
        createdAt: _t(j['visited_at'] ?? j['created_at']),
        pendingSync: j['pending_sync'] as bool? ?? false,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'customer_id': customerId,
        'customer_name': customerName,
        'rep_id': repId,
        'outcome': outcome,
        'reason': reason,
        'note': note,
        'client_op_id': clientOpId,
        'created_at': createdAt.toIso8601String(),
        'pending_sync': pendingSync,
      };
}

/// قيد في دفتر العميل — للمدير/السوبر فقط، لا يظهر للمندوب (RLS).
class LedgerEntry {
  final String id;
  final String customerId;
  final String customerName;
  final String type; // sale | collection | adjustment | delivery
  final int amountPiasters; // موجب يزوّد الدين، سالب ينقصه
  final int? balanceAfterPiasters;
  final String? note;
  final String? createdBy;
  final String? clientOpId;
  final DateTime createdAt;

  const LedgerEntry({
    required this.id,
    required this.customerId,
    this.customerName = '',
    required this.type,
    required this.amountPiasters,
    this.balanceAfterPiasters,
    this.note,
    this.createdBy,
    this.clientOpId,
    required this.createdAt,
  });

  factory LedgerEntry.fromJson(Map<String, dynamic> j) => LedgerEntry(
        id: j['id']?.toString() ?? '',
        customerId: j['customer_id']?.toString() ?? '',
        customerName: (j['customer_name'] ?? '').toString(),
        type: (j['type'] ?? 'adjustment').toString(),
        amountPiasters: _p(j, 'amount_piasters', 'amount'),
        balanceAfterPiasters: (j['balance_after_piasters'] as num?)?.toInt(),
        note: j['note'] as String?,
        createdBy: j['created_by']?.toString(),
        clientOpId: j['client_op_id']?.toString(),
        createdAt: _t(j['created_at']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'customer_id': customerId,
        'customer_name': customerName,
        'type': type,
        'amount_piasters': amountPiasters,
        'balance_after_piasters': balanceAfterPiasters,
        'note': note,
        'created_by': createdBy,
        'client_op_id': clientOpId,
        'created_at': createdAt.toIso8601String(),
      };
}
