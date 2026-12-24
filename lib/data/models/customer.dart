/// عميل على خط سير المندوب. الدين قروش صحيحة.
/// قاعدة ملزمة: العميل للمندوب صاحبه فقط (assigned_rep_id إن وُجد،
/// وإلا created_by) — المدير/السوبر يشوفوا الكل.
library;

String _s(Object? v) => v?.toString() ?? '';
String? _sn(Object? v) {
  final s = v?.toString().trim();
  return (s == null || s.isEmpty) ? null : s;
}

class Customer {
  final String id;
  final String businessId;
  final String name;
  final String? phone;
  final String? whatsapp;
  final String? address;
  final int currentDebtPiasters;
  final int routeOrder;
  final String? assignedRepId;
  final String? createdBy;
  final bool active;
  final double? latitude;
  final double? longitude;
  final bool pendingSync;
  final String? syncError;

  const Customer({
    required this.id,
    required this.businessId,
    required this.name,
    this.phone,
    this.whatsapp,
    this.address,
    this.currentDebtPiasters = 0,
    this.routeOrder = 0,
    this.assignedRepId,
    this.createdBy,
    this.active = true,
    this.latitude,
    this.longitude,
    this.pendingSync = false,
    this.syncError,
  });

  /// صاحب العميل من المناديب (للتصفية في الواجهة؛ RLS هي الحارس الحقيقي).
  String? get ownerRepId => assignedRepId ?? createdBy;
  bool belongsTo(String repId) => ownerRepId == repId;

  factory Customer.fromJson(Map<String, dynamic> j) => Customer(
        id: _s(j['id']),
        businessId: _s(j['business_id']),
        name: _s(j['name']).isEmpty ? 'عميل بدون اسم' : _s(j['name']),
        phone: _sn(j['phone']),
        whatsapp: _sn(j['whatsapp']),
        address: _sn(j['address']),
        currentDebtPiasters: (j['current_debt_piasters'] as num?)?.toInt() ?? 0,
        routeOrder: (j['route_order'] as num?)?.toInt() ?? 0,
        assignedRepId: _sn(j['assigned_rep_id'] ?? j['rep_id']),
        createdBy: _sn(j['created_by']),
        active: j['active'] as bool? ?? true,
        latitude: (j['latitude'] as num?)?.toDouble(),
        longitude: (j['longitude'] as num?)?.toDouble(),
        pendingSync: j['pending_sync'] as bool? ?? false,
        syncError: _sn(j['sync_error']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'business_id': businessId,
        'name': name,
        'phone': phone,
        'whatsapp': whatsapp,
        'address': address,
        'current_debt_piasters': currentDebtPiasters,
        'route_order': routeOrder,
        'assigned_rep_id': assignedRepId,
        'created_by': createdBy,
        'active': active,
        'latitude': latitude,
        'longitude': longitude,
        'pending_sync': pendingSync,
        'sync_error': syncError,
      };

  Customer copyWith({
    String? name,
    String? phone,
    String? whatsapp,
    String? address,
    int? currentDebtPiasters,
    int? routeOrder,
    String? assignedRepId,
    String? createdBy,
    bool? active,
    bool? pendingSync,
    String? syncError,
    bool clearSyncError = false,
  }) =>
      Customer(
        id: id,
        businessId: businessId,
        name: name ?? this.name,
        phone: phone ?? this.phone,
        whatsapp: whatsapp ?? this.whatsapp,
        address: address ?? this.address,
        currentDebtPiasters: currentDebtPiasters ?? this.currentDebtPiasters,
        routeOrder: routeOrder ?? this.routeOrder,
        assignedRepId: assignedRepId ?? this.assignedRepId,
        createdBy: createdBy ?? this.createdBy,
        active: active ?? this.active,
        latitude: latitude,
        longitude: longitude,
        pendingSync: pendingSync ?? this.pendingSync,
        syncError: clearSyncError ? null : syncError ?? this.syncError,
      );
}
