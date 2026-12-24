/// قراءة جداول المبيعات الميدانية وكتابة إدارة المدير/السوبر المباشرة.
/// أعمدة مطابقة للـ migration: product_units(name, conversion_to_base,
/// price)، customers(..., current_debt بالجنيه → قروش في النموذج).
/// الأسعار والوحدات: مدير/سوبر فقط (RLS + واجهة).
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/catalog.dart';
import '../models/customer.dart';
import '../models/operations.dart';
import '../models/orders.dart';

class OhdaSnapshot {
  final List<Customer> customers;
  final List<ProductUnit> productUnits;
  final List<CustomerOrder> orders;
  final List<DeliveryOrder> deliveryOrders;
  final List<Expense> expenses;
  final List<StockAlert> stockAlerts;
  final List<RouteVisit> routeVisits;
  final List<LedgerEntry> ledger;
  final bool backendReady;

  const OhdaSnapshot({
    this.customers = const [],
    this.productUnits = const [],
    this.orders = const [],
    this.deliveryOrders = const [],
    this.expenses = const [],
    this.stockAlerts = const [],
    this.routeVisits = const [],
    this.ledger = const [],
    this.backendReady = false,
  });
}

class OhdaRepository {
  final SupabaseClient sb;
  const OhdaRepository(this.sb);

  Future<OhdaSnapshot> fetchAll(String businessId,
      {required bool includeLedger}) async {
    var ready = true;
    Future<List<Map<String, dynamic>>> guarded(
        Future<dynamic> Function() q) async {
      try {
        final res = await q();
        return (res as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      } catch (_) {
        ready = false;
        return const [];
      }
    }

    final results = await Future.wait([
      guarded(() => sb
          .from('customers')
          .select()
          .eq('business_id', businessId)
          .order('route_order')
          .limit(1000)),
      guarded(() => sb
          .from('product_units')
          .select()
          .eq('business_id', businessId)
          .limit(2000)),
      guarded(() => sb
          .from('orders')
          .select('*, order_items(*)')
          .eq('business_id', businessId)
          .order('created_at', ascending: false)
          .limit(500)),
      guarded(() => sb
          .from('delivery_orders')
          .select('*, delivery_order_items(*)')
          .eq('business_id', businessId)
          .order('created_at', ascending: false)
          .limit(500)),
      guarded(() => sb
          .from('expenses')
          .select()
          .eq('business_id', businessId)
          .order('created_at', ascending: false)
          .limit(500)),
      guarded(() => sb
          .from('stock_alerts')
          .select()
          .eq('business_id', businessId)
          .order('created_at', ascending: false)
          .limit(200)),
      guarded(() => sb
          .from('route_visits')
          .select()
          .eq('business_id', businessId)
          .order('created_at', ascending: false)
          .limit(500)),
      if (includeLedger)
        guarded(() => sb
            .from('customer_ledger')
            .select()
            .eq('business_id', businessId)
            .order('created_at', ascending: false)
            .limit(1000))
      else
        Future.value(<Map<String, dynamic>>[]),
    ]);

    final customers = results[0].map(Customer.fromJson).toList();
    final customerName = {for (final c in customers) c.id: c.name};
    CustomerOrder withName(CustomerOrder o) => o.customerName.isNotEmpty
        ? o
        : CustomerOrder(
            id: o.id,
            customerId: o.customerId,
            customerName: customerName[o.customerId] ?? '',
            repId: o.repId,
            items: o.items,
            totalPiasters: o.totalPiasters,
            paidPiasters: o.paidPiasters,
            paymentType: o.paymentType,
            paidMethod: o.paidMethod,
            oldDebtCollectedPiasters: o.oldDebtCollectedPiasters,
            status: o.status,
            note: o.note,
            clientOpId: o.clientOpId,
            createdAt: o.createdAt,
            pendingSync: o.pendingSync,
            syncError: o.syncError,
          );

    DeliveryOrder deliveryWithName(DeliveryOrder d) =>
        d.customerName.isNotEmpty
            ? d
            : DeliveryOrder(
                id: d.id,
                customerId: d.customerId,
                customerName: customerName[d.customerId] ?? '',
                repId: d.repId,
                items: d.items,
                totalPiasters: d.totalPiasters,
                paidPiasters: d.paidPiasters,
                paymentType: d.paymentType,
                paidMethod: d.paidMethod,
                status: d.status,
                note: d.note,
                clientOpId: d.clientOpId,
                createdAt: d.createdAt,
                deliveredAt: d.deliveredAt,
                pendingSync: d.pendingSync,
                conflictError: d.conflictError,
              );

    return OhdaSnapshot(
      customers: customers,
      productUnits: results[1].map(ProductUnit.fromJson).toList(),
      orders: results[2].map(CustomerOrder.fromJson).map(withName).toList(),
      deliveryOrders:
          results[3].map(DeliveryOrder.fromJson).map(deliveryWithName).toList(),
      expenses: results[4].map(Expense.fromJson).toList(),
      stockAlerts: results[5].map(StockAlert.fromJson).toList(),
      routeVisits: results[6].map(RouteVisit.fromJson).toList(),
      ledger: results[7].map(LedgerEntry.fromJson).toList(),
      backendReady: ready,
    );
  }

  // ---------- إدارة مباشرة (أونلاين) ----------
  /// تعديل عميل موجود (المدير أو منشئه — RLS). الإنشاء عبر الطابور.
  Future<void> updateCustomer(Customer c) async {
    await sb.from('customers').update({
      'name': c.name,
      'phone': c.phone,
      'whatsapp': c.whatsapp,
      'address': c.address,
      'route_order': c.routeOrder,
      'assigned_rep_id': c.assignedRepId,
      'active': c.active,
    }).eq('id', c.id);
  }

  /// وحدة/سعر صنف — مدير/سوبر فقط عبر RPC. دستة=12 وقطعة=1 إجباري،
  /// كرتونة pieces_per_carton (وdozens اختياري بشرط dozens*12=pieces).
  Future<void> upsertProductUnit(String businessId, ProductUnit u) async {
    await sb.rpc('upsert_product_unit', params: {
      'p_business_id': businessId,
      'p_product_id': u.productId,
      'p_unit_kind': u.unitKind,
      'p_name': u.unitName,
      'p_price_piasters': u.pricePiasters,
      'p_pieces_per_carton': u.unitKind == 'carton' ? u.piecesPerUnit : null,
      'p_dozens_per_carton': u.dozensPerCarton,
      'p_active': u.active,
      'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// تعديل تفاصيل المنتج ووحداته ذريًا — مدير/سوبر فقط عبر RPC.
  /// الأسعار الجديدة للعمليات الجديدة فقط؛ المخزون بالقطعة لا يتغير.
  Future<Map<String, dynamic>> updateProductDetails({
    required String businessId,
    required String productId,
    required String name,
    required String code,
    String? category,
    String? barcode,
    required String baseUnit,
    required bool active,
    required int piecePricePiasters,
    int? dozenPricePiasters,
    required bool dozenActive,
    int? cartonPricePiasters,
    required bool cartonActive,
    int? piecesPerCarton,
    double? dozensPerCarton,
  }) async {
    final res = await sb.rpc('update_product_details', params: {
      'p_business_id': businessId,
      'p_product_id': productId,
      'p_name': name,
      'p_sku': code,
      'p_category': category,
      'p_barcode': barcode,
      'p_base_unit': baseUnit,
      'p_active': active,
      'p_piece_price_piasters': piecePricePiasters,
      'p_dozen_price_piasters': dozenPricePiasters,
      'p_dozen_active': dozenActive,
      'p_carton_price_piasters': cartonPricePiasters,
      'p_carton_active': cartonActive,
      'p_pieces_per_carton': piecesPerCarton,
      'p_dozens_per_carton': dozensPerCarton,
      'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
    });
    return Map<String, dynamic>.from(res as Map);
  }

  /// إلغاء طلب توصيل معلّق (مدير/سوبر) — المندوب يشوفه ملغيًا ولا يسلّمه.
  Future<void> cancelDeliveryOrder(String deliveryId) async {
    await sb
        .from('delivery_orders')
        .update({'status': 'cancelled'})
        .eq('id', deliveryId)
        .eq('status', 'pending');
  }

  /// مراجعة مصروف (مدير).
  Future<void> reviewExpense(String expenseId, bool approve) async {
    await sb.from('expenses').update(
        {'status': approve ? 'approved' : 'rejected'}).eq('id', expenseId);
  }

  /// إقرار/حل تنبيه نقص (مدير).
  Future<void> setStockAlertStatus(String alertId, String status) async {
    await sb.from('stock_alerts').update({'status': status}).eq('id', alertId);
  }
}
