import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/orders.dart';
import 'package:ohda/features/customers/customers_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/screens.dart' show AdminPage;
import 'package:shared_preferences/shared_preferences.dart';

Widget wrap(AppController c, Widget child) => ProviderScope(
      overrides: [appControllerProvider.overrideWith((ref) => c)],
      child: MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: AppTheme.light(),
        home: Scaffold(body: child),
      ),
    );

Future<AppController> demo(Role? role) async {
  SharedPreferences.setMockInitialValues({});
  final c = AppController(database: AppDatabase.memory());
  await c.enterDemoForTest(role);
  c.loading = false;
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('manager sees delete-all, rep only one-by-one', (tester) async {
    final m = await demo(Role.supplier);
    await tester.pumpWidget(wrap(m, const CustomersScreen()));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('مسح كل العملاء'), findsOneWidget);
    expect(find.byTooltip('مسح العميل'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    final r = await demo(Role.rep);
    await tester.pumpWidget(wrap(r, const CustomersScreen()));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('مسح كل العملاء'), findsNothing);
    expect(find.byTooltip('مسح العميل'), findsWidgets);
    expect(await r.managerDeleteAllCustomers(), contains('للمدير بس'));
    expect(await r.superResetCategory('customers'), contains('للسوبر'));
  });

  testWidgets('super reset each category separate button', (tester) async {
    final c = await demo(null);
    c.isSuperAdmin = true;
    await tester.pumpWidget(wrap(c, AdminPage(c: c)));
    await tester.pump(const Duration(milliseconds: 300));
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(c, AdminPage(c: c)));
    await tester.pump(const Duration(milliseconds: 300));
    for (final label in [
      'تصفير العملاء',
      'تصفير السجلات والفواتير',
      'تصفير العهدة والتحميلات',
      'تصفير الديون',
      'تصفير المصاريف',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('تصفير كل حاجه'), findsNothing);
  });

  test('delete/reset blocked while sync queue has pending ops', () async {
    final m = await demo(Role.supplier);
    final customer = m.customers.first;
    m.sync.enqueueNow(
      type: 'collection',
      payload: {'customer_id': customer.id},
    );
    expect(await m.deleteCustomer(customer.id), contains('ما اتزامنتش'));
    expect(m.customers.any((e) => e.id == customer.id), isTrue);
    expect(await m.managerDeleteAllCustomers(), contains('ما اتزامنتش'));
    expect(m.customers, isNotEmpty);

    m.isSuperAdmin = true;
    expect(await m.superResetCategory('expenses'), contains('ما اتزامنتش'));
    expect(await m.superResetCategory('bogus'), contains('مش معروف'));
  });

  test('sameCairoDay uses Cairo day boundary for instants', () {
    // 23:30 UTC = 01:30 صباحًا في القاهرة اليوم اللي بعده.
    final lateUtc = DateTime.utc(2026, 12, 30, 23, 30);
    expect(sameCairoDay(lateUtc, DateTime.utc(2026, 12, 31, 10)), isTrue);
    expect(sameCairoDay(lateUtc, DateTime.utc(2026, 12, 30, 10)), isFalse);
  });

  test('dayTotals buckets instants by Cairo business day', () async {
    final c = await demo(Role.rep);
    // 23:30 UTC يوم 30 = 01:30 صباحًا في القاهرة يوم 31:
    // البيع يتحسب في يوم 31 القاهري مهما كانت منطقة الجهاز.
    c.movements = [
      Movement(
        id: 'cairo-late-sale',
        repId: 'demo-rep',
        productId: 'p1',
        type: MovementType.sale,
        quantity: 7,
        unitPricePiasters: 100,
        paymentType: 'cash',
        createdAt: DateTime.utc(2026, 12, 30, 23, 30),
      ),
    ];
    c.orders = [];
    c.deliveryOrders = [];
    c.invoices = [];
    c.expenses = [];
    c.loads = [];
    final day31 = c.dayTotals('demo-rep', DateTime(2026, 12, 31));
    final day30 = c.dayTotals('demo-rep', DateTime(2026, 12, 30));
    expect(day31['sold'], 7);
    expect(day31['cash_piasters'], 700);
    expect(day30['sold'], 0);
    expect(day30['cash_piasters'], 0);
  });

  test('dayTotals counts completed order carrying a sync error', () async {
    final c = await demo(Role.rep);
    // رفض تعديل/إلغاء في المزامنة بيرجّع الفاتورة completed وبيعلّمها
    // syncError — لسه بيع على السيرفر، يدخل التقفيل زي الرئيسية.
    // أما إنشاء اترفض فبيتعلّم cancelled ويخرج من الحساب.
    CustomerOrder order(String id, String status) => CustomerOrder(
          id: id,
          customerId: 'cust-1',
          repId: 'demo-rep',
          items: const [
            OrderItem(
              productId: 'p1',
              unitName: 'قطعة',
              quantity: 3,
              unitPricePiasters: 1000,
            ),
          ],
          totalPiasters: 3000,
          paidPiasters: 2000,
          paymentType: 'partial',
          oldDebtCollectedPiasters: 500,
          status: status,
          createdAt: DateTime.utc(2026, 12, 31, 10),
          syncError: 'اترفض التعديل',
        );
    c.movements = [];
    c.orders = [order('kept', 'completed'), order('gone', 'cancelled')];
    c.deliveryOrders = [];
    c.invoices = [];
    c.expenses = [];
    c.loads = [];
    final totals = c.dayTotals('demo-rep', DateTime(2026, 12, 31));
    expect(totals['sold'], 3);
    expect(totals['cash_piasters'], 2500);
    expect(totals['credit_piasters'], 1000);
    expect(totals['collected_piasters'], 500);
  });

  test('rep cannot delete another rep customer or missing one', () async {
    final r = await demo(Role.rep);
    final other = r.customers.first.copyWith(assignedRepId: 'someone-else');
    r.customers = [other, ...r.customers.skip(1)];
    expect(await r.deleteCustomer(other.id), contains('مفيش صلاحية'));
    expect(r.customers.any((e) => e.id == other.id), isTrue);
    expect(await r.deleteCustomer('missing-id'), contains('مش موجود'));
  });
}
