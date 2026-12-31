import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sign out clears catalog/customers caches and recent shortcuts',
      () async {
    SharedPreferences.setMockInitialValues({
      'ohda_last_customer_id': 'cust-a',
      'ohda_last_product_id': 'prod-a',
    });
    final db = AppDatabase.memory();
    final c = AppController(database: db);
    await db.putCache(CacheKeys.catalog, {
      'user_id': 'user-a',
      'products': <dynamic>[],
      'product_units': <dynamic>[],
    });
    await db.putCache(CacheKeys.customers, <dynamic>[]);
    await db.putCache(CacheKeys.snapshot, {'user_id': 'user-a'});
    await db.putCache(CacheKeys.session, {'user_id': 'user-a'});
    c.lastCustomerId = 'cust-a';
    c.lastProductId = 'prod-a';
    c.signedIn = true;

    await c.signOut();
    // حذف الكاش غير متزامن داخل التنظيف؛ نديه فرصة يكمل.
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(await db.getCache<dynamic>(CacheKeys.catalog), isNull);
    expect(await db.getCache<dynamic>(CacheKeys.customers), isNull);
    expect(await db.getCache<dynamic>(CacheKeys.snapshot), isNull);
    expect(await db.getCache<dynamic>(CacheKeys.session), isNull);
    expect(c.lastCustomerId, isNull);
    expect(c.lastProductId, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('ohda_last_customer_id'), isNull);
    expect(prefs.getString('ohda_last_product_id'), isNull);
    c.dispose();
  });
}
