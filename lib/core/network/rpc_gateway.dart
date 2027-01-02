/// عقد الباك إند (113 اختبار): تحويل عملية الطابور إلى RPC واحد.
/// - فلوس piasters bigint في كل RPC جديد؛ فواتير المحلات القديمة
///   numeric جنيهات فتُحوَّل عند هذا الحد فقط.
/// - تسعير سيرفر: البنود {product_id, unit_id, quantity_units} فقط،
///   لا سعر ولا خصم — السعر المخالف/الخصم يرفضه السيرفر. الاستثناء
///   الوحيد طلب التوصيل: order_unit_price_piasters اختياري لسعر بند
///   خاص بالطلب الحالي (مدير/سوبر فقط عند السيرفر، لا يغيّر الأساسي).
/// - حدود اليوم بتوقيت سيرفر Africa/Cairo: عملية اتزامنت تاني يوم
///   تقع في يوم المزامنة؛ client_created_at للتدقيق فقط.
/// - إرسال التقفيل يقفل يوم المندوب لحد إرجاع المدير (day_closed).
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../data/models/orders.dart';
import '../../data/models/sync_op.dart';
import '../constants/app_constants.dart';
import '../services/sync_service.dart';

class RpcGateway {
  final SupabaseClient sb;
  const RpcGateway(this.sb);

  int _p(Map<String, dynamic> p, String key) => (p[key] as num?)?.toInt() ?? 0;

  String _clientTime(SyncOp op) =>
      op.payload['client_created_at']?.toString() ??
      op.createdAt.toUtc().toIso8601String();

  List<Map<String, dynamic>> _itemsRpc(Object? raw) => ((raw as List?) ??
          const [])
      .map((e) =>
          OrderItem.fromJson(Map<String, dynamic>.from(e as Map)).toRpcJson())
      .toList();

  /// بنود التوصيل: تحمل السعر الخاص بالطلب إن وُجد في حمولة الطابور
  /// (offline-safe — الحمولة محفوظة في drift بنفس client_op_id).
  List<Map<String, dynamic>> _deliveryItemsRpc(Object? raw) =>
      ((raw as List?) ?? const [])
          .map((e) => OrderItem.fromJson(Map<String, dynamic>.from(e as Map))
              .toDeliveryRpcJson())
          .toList();

  Future<void> execute(SyncOp op) async {
    final p = op.payload;
    final clientTime = _clientTime(op);
    try {
      switch (op.type) {
        case SyncOpTypes.customer:
          // إنشاء ذري: رصيد افتتاحي أي حد + ledger + إسناد للمندوب
          await sb.rpc('create_customer', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_name': p['name'],
            'p_phone': p['phone'],
            'p_whatsapp': p['whatsapp'],
            'p_address': p['address'],
            'p_latitude': p['latitude'],
            'p_longitude': p['longitude'],
            'p_route_order': p['route_order'] ?? 0,
            'p_opening_balance_piasters': _p(p, 'opening_balance_piasters'),
            'p_assigned_rep_id': p['assigned_rep_id'],
            'p_client_created_at': clientTime,
            'p_note': p['note'],
          });
        case SyncOpTypes.custody:
          // صرف عهدة للمدير فقط (manager_issue_custody)
          await sb.rpc('manager_issue_custody', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_rep_id': p['rep_id'],
            'p_items': _itemsRpc(p['items']),
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.custodyConfirm:
          await sb.rpc('confirm_load', params: {
            'p_load_id': p['load_id'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.order:
          await sb.rpc('create_customer_order', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_customer_id': p['customer_id'],
            'p_items': _itemsRpc(p['items']),
            'p_payment_type': p['payment_type'],
            'p_paid_piasters': _p(p, 'paid_piasters'),
            'p_paid_method': p['paid_method'],
            'p_old_debt_collection_piasters':
                _p(p, 'old_debt_collection_piasters'),
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.orderEdit:
          // تعديل فاتورة: تسعير سيرفر زي الإنشاء، بلا سعر/خصم من العميل.
          // المندوب صاحبها خلال 10 دقائق، المدير/السوبر أي وقت — السيرفر يحكم.
          // استبدال كامل لا patch؛ p_note سبب تعديل إلزامي؛
          // رد السيرفر فيه debt/closing/already_existed
          await sb.rpc('edit_customer_order', params: {
            'p_order_id': p['order_id'],
            'p_client_op_id': op.clientOpId,
            'p_items': _itemsRpc(p['items']),
            'p_payment_type': p['payment_type'],
            'p_paid_amount_piasters': _p(p, 'paid_piasters'),
            'p_paid_method': p['paid_method'],
            'p_old_debt_collection_piasters':
                _p(p, 'old_debt_collection_piasters'),
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.orderCancel:
          await sb.rpc('cancel_customer_order', params: {
            'p_client_op_id': op.clientOpId,
            'p_order_id': p['order_id'],
            'p_reason': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.collection:
          await sb.rpc('collect_customer_debt', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_customer_id': p['customer_id'],
            'p_amount_piasters': _p(p, 'amount_piasters'),
            'p_payment_type': p['payment_type'] ?? PaymentTypes.cash,
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.debtAdjust:
          // بعد الإنشاء: مدير/سوبر فقط
          await sb.rpc('adjust_customer_debt', params: {
            // client_op_id يتحفظ في قيد السجل على السيرفر، فدمج
            // السجل يطابق القيد المحلي المعلّق وما يظهرش مرتين.
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_customer_id': p['customer_id'],
            'p_new_debt_piasters': _p(p, 'new_debt_piasters'),
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.noPurchase:
          await sb.rpc('record_no_purchase', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_customer_id': p['customer_id'],
            'p_reason': p['reason'],
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.deliveryCreate:
          await sb.rpc('create_delivery_order', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_customer_id': p['customer_id'],
            'p_rep_id': p['rep_id'],
            'p_items': _deliveryItemsRpc(p['items']),
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.delivery:
          await sb.rpc('deliver_delivery_order', params: {
            'p_delivery_id': p['delivery_order_id'],
            'p_client_op_id': op.clientOpId,
            'p_payment_type': p['payment_type'],
            'p_paid_piasters': _p(p, 'paid_piasters'),
            'p_paid_method': p['paid_method'],
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.expense:
          await sb.rpc('submit_expense', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_category': p['category'],
            'p_amount_piasters': _p(p, 'amount_piasters'),
            'p_note': p['note'],
            'p_image_path': p['image_path'],
            // يوم المزامنة بتوقيت القاهرة هو الحاكم عند السيرفر
            'p_expense_date': null,
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.stockAlert:
          await sb.rpc('create_stock_alert', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_product_id': p['product_id'],
            'p_unit_name': p['unit_name'] ?? 'قطعة',
            'p_quantity_left_pieces': p['quantity_left_pieces'] ?? 0,
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.closing:
          await sb.rpc('submit_day_closing', params: {
            'p_client_op_id': op.clientOpId,
            'p_business_id': p['business_id'],
            'p_closing_date': p['closing_date'],
            'p_note': p['note'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.invoice:
          await sb.rpc('submit_shop_invoice', params: {
            'p_business_id': p['business_id'],
            'p_invoice_date': p['invoice_date'],
            'p_customer_id': p['customer_id'],
            'p_shop_name': p['shop_name'],
            'p_invoice_number': p['invoice_number'],
            'p_total_piasters': _p(p, 'total_piasters'),
            'p_manual_items': p['manual_items'] ?? const [],
            'p_note': p['note'],
            'p_image_path': p['image_path'],
            'p_client_op_id': op.clientOpId,
            'p_rep_id': p['rep_id'],
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.invoiceSettle:
          await sb.rpc('settle_shop_invoice', params: {
            'p_invoice_id': p['invoice_id'],
            'p_paid_piasters': _p(p, 'paid_piasters'),
            'p_paid_method': p['paid_method'],
            'p_client_op_id': op.clientOpId,
            'p_client_created_at': clientTime,
          });
        case SyncOpTypes.movement:
          await sb.rpc('record_movement', params: {
            // ختم صاحب العملية محلي بس، ما يروحش للسيرفر.
            ...Map<String, dynamic>.from(p)
              ..remove(SyncService.ownerKey),
            'p_client_created_at': clientTime,
          });
        default:
          throw SyncRejectedException('نوع عملية غير معروف: ${op.type}');
      }
    } on SyncRejectedException {
      rethrow;
    } on PostgrestException catch (e) {
      throw classifyPostgrest(e, opType: op.type);
    } on AuthException catch (e) {
      throw StateError('الجلسة محتاجة تسجيل دخول — الطابور واقف: ${e.message}');
    }
  }

  /// رفض دائم (قاعدة عمل/تعارض/يوم مقفول/موقوف) أم عابر (شبكة/5xx).
  static Object classifyPostgrest(PostgrestException e, {String? opType}) {
    final code = e.code ?? '';
    final msg = e.message;
    final lower = msg.toLowerCase();
    final hint = e.hint ?? '';
    final isConflict = hint.contains('cancel') ||
        lower.contains('cancel') ||
        msg.contains('ملغ') ||
        msg.contains('اتلغ') ||
        code == '23505';
    final permanent = code.startsWith('23') ||
        code == '42501' ||
        code == 'P0001' ||
        code == 'P0002' ||
        code == '22023' ||
        code == 'PGRST202' ||
        code == '42883' ||
        code == '22P02' ||
        lower.contains('not found in the schema cache');
    if (permanent) {
      return SyncRejectedException(
        opType == SyncOpTypes.delivery && isConflict
            ? 'طلب التوصيل اتلغى من المدير — ما اتسلّمش'
            : msg,
        isConflict: isConflict,
      );
    }
    return e;
  }

  /// تسجيل توكن الجهاز (notification outbox جاهز في الباك إند).
  Future<void> registerDeviceToken({
    required String? businessId,
    required String token,
    required String platform,
    String? appVersion,
  }) async {
    await sb.rpc('register_device_token', params: {
      'p_business_id': businessId,
      'p_token': token,
      'p_platform': platform,
      'p_app_version': appVersion,
      'p_client_created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> unregisterDeviceToken(String token) async {
    await sb.rpc('unregister_device_token', params: {'p_token': token});
  }
}
