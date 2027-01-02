/// Riverpod providers — الشاشات تقرأ الحالة من هنا.
/// AppController طبقة التوافق (auth/roles/updates/Shorebird/invoices).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/customer.dart';
import '../../data/models/orders.dart';
import '../../store.dart';

export '../../store.dart' show AppController, OhdaOps;
import 'sync_service.dart';

final appControllerProvider = ChangeNotifierProvider<AppController>(
  (ref) => throw UnimplementedError('appControllerProvider must be overridden'),
);

final syncServiceProvider = Provider<SyncService>(
  (ref) => ref.watch(appControllerProvider).sync,
);

final syncStateProvider = Provider<SyncState>((ref) {
  final sync = ref.watch(syncServiceProvider);
  ref.watch(appControllerProvider);
  return sync.state;
});

final routeCustomersProvider = Provider<List<Customer>>(
  (ref) => ref.watch(appControllerProvider).routeCustomers,
);

final openDeliveriesProvider = Provider<List<DeliveryOrder>>((ref) {
  final c = ref.watch(appControllerProvider);
  return c.openDeliveriesFor(c.me?.userId ?? '');
});

/// ملخص اليوم بالقروش: sales/collected/expenses/debt_added + عدّادات.
final todaySummaryProvider = Provider<Map<String, int>>((ref) {
  final c = ref.watch(appControllerProvider);
  return c.todaySummary(c.me?.userId ?? '');
});

/// سلة طلب سريع لعميل: productId+unitId → كمية وحدات صحيحة.
/// طلب في 3 ضغطات من شاشة الطلب: صنف (+)، دفع، تأكيد.
class CartLine {
  final String productId;
  final String unitId;
  final int quantity;
  const CartLine(
      {required this.productId, required this.unitId, required this.quantity});
  String get key => '$productId|$unitId';
  CartLine copyWith({int? quantity}) => CartLine(
      productId: productId,
      unitId: unitId,
      quantity: quantity ?? this.quantity);
}

class CartNotifier extends StateNotifier<Map<String, CartLine>> {
  CartNotifier() : super(const {});

  void setQty(String productId, String unitId, int qty) {
    final key = '$productId|$unitId';
    final next = Map<String, CartLine>.of(state);
    if (qty <= 0) {
      next.remove(key);
    } else {
      next[key] = CartLine(productId: productId, unitId: unitId, quantity: qty);
    }
    state = next;
  }

  void increment(String productId, String unitId) =>
      setQty(productId, unitId, qtyOf(productId, unitId) + 1);

  int qtyOf(String productId, String unitId) =>
      state['$productId|$unitId']?.quantity ?? 0;

  void clear() => state = const {};
  void restore(Map<String, CartLine> snapshot) => state = Map.of(snapshot);
}

/// السلة مربوطة بصاحب الحساب الحالي: خروج أو انتهاء جلسة أو دخول
/// حساب تاني على نفس الجهاز يمسحها، فكميات مندوب ما تظهرش للي
/// بعده على نفس العميل (نفس قاعدة مسح الكاش في _clearAccountState).
final cartProvider =
    StateNotifierProvider.family<CartNotifier, Map<String, CartLine>, String>(
  (ref, customerId) {
    final notifier = CartNotifier();
    var ownerId = ref.read(appControllerProvider).me?.userId;
    ref.listen(appControllerProvider, (_, controller) {
      final nextOwnerId = controller.me?.userId;
      if (nextOwnerId != ownerId) {
        ownerId = nextOwnerId;
        notifier.clear();
      }
    });
    return notifier;
  },
);
