import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/features/customers/customers_screen.dart';
import 'package:ohda/features/history/history_screen.dart';
import 'package:ohda/features/home/app_shell.dart';
import 'package:ohda/features/orders/order_detail_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/screens.dart' show ClosingPage;
import 'package:shared_preferences/shared_preferences.dart';

Widget wrap(AppController c, {Widget home = const AppShell()}) => ProviderScope(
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
        home: home,
      ),
    );

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<AppController> demo(WidgetTester tester, Role? role) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final c = AppController(database: AppDatabase.memory());
  await tester.runAsync(() => c.enterDemoForTest(role));
  c.loading = false;
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('manager home: summary + one delivery primary action',
      (tester) async {
    final c = await demo(tester, Role.supplier);
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    expect(find.text('فاتورة بيع'), findsNothing);
    expect(find.text('ملخص النهارده'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('إنشاء طلب توصيل'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('إنشاء طلب توصيل'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('rep home: summary + one sale-invoice primary action',
      (tester) async {
    final c = await demo(tester, Role.rep);
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    expect(find.text('ملخص النهارده'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('فاتورة بيع'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('فاتورة بيع'), findsOneWidget);
    expect(find.text('إنشاء طلب توصيل'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('customers debt filter and history search/filter work',
      (tester) async {
    final c = await demo(tester, Role.rep);
    await tester
        .pumpWidget(wrap(c, home: const Scaffold(body: CustomersScreen())));
    await settle(tester);
    await tester.tap(find.text('عليهم آجل'));
    await settle(tester);
    expect(find.textContaining('خط السير ('), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester
        .pumpWidget(wrap(c, home: const Scaffold(body: HistoryScreen())));
    await settle(tester);
    expect(find.text('دوّر في سجل اليوم بالعميل أو الصنف أو المبلغ'),
        findsOneWidget);
    await tester.tap(find.text('طلبات'));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('order detail shows items payment and share action',
      (tester) async {
    final c = await demo(tester, Role.rep);
    expect(c.orders, isNotEmpty);
    await tester.pumpWidget(
        wrap(c, home: OrderDetailScreen(orderId: c.orders.first.id)));
    await settle(tester);
    expect(find.text('إجمالي الفاتورة'), findsOneWidget);
    expect(find.text('نسخ / مشاركة'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('closing return requires a reason', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.supplier);
    final closing = DayClosing(
      id: 'closing-test',
      repId: c.reps.first.userId,
      date: DateTime.now(),
      status: ClosingStatus.submitted,
      totals: const {},
    );
    expect(await c.reviewClosing(closing, false, '  '),
        contains('سبب إرجاع التقفيل'));
  });

  test('today summary does not double count order old-debt collection',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.rep);
    final before = c.todaySummary(c.me!.userId)['collected'] ?? 0;
    c.movements = [
      Movement(
        id: 'order-collection',
        repId: c.me!.userId,
        productId: '',
        type: MovementType.collection,
        quantity: 0,
        totalPiasters: 99900,
        paymentType: 'cash',
        orderId: 'some-order',
        createdAt: DateTime.now(),
      ),
      ...c.movements,
    ];
    expect(c.todaySummary(c.me!.userId)['collected'], before);
  });

  test('pending independent collection counts in today and closing', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.rep);
    final customer = c.customers.firstWhere((x) => x.currentDebtPiasters > 0);
    final before = c.todaySummary(c.me!.userId)['closing_cash'] ?? 0;
    final err =
        await c.collectCustomerDebt(customer: customer, amountPiasters: 1000);
    expect(err, isNull);
    expect(c.todaySummary(c.me!.userId)['closing_cash'], before + 1000);
    expect(c.dayTotals(c.me!.userId, cairoNow())['closing_cash_piasters'],
        isNotNull);
  });

  test('day totals separate cash and transfer', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.rep);
    final totals = c.dayTotals(c.me!.userId, cairoNow());
    expect(totals.containsKey('transfer_piasters'), isTrue);
    expect(totals['closing_cash_piasters'],
        (totals['cash_piasters'] ?? 0) - (totals['expenses_piasters'] ?? 0));
    final before = c.todaySummary(c.me!.userId);
    c.movements = [
      Movement(
        id: 'collection-test',
        repId: c.me!.userId,
        productId: c.products.first.id,
        type: MovementType.collection,
        quantity: 0,
        totalPiasters: 12300,
        paymentType: 'transfer',
        createdAt: DateTime.now(),
      ),
      ...c.movements,
    ];
    final after = c.todaySummary(c.me!.userId);
    expect(after['collected'], (before['collected'] ?? 0) + 12300);
    expect(after['transfer_collected'],
        (before['transfer_collected'] ?? 0) + 12300);
    expect(after['closing_cash'], before['closing_cash']);
  });

  testWidgets('closing button disables after submit, re-enables if returned',
      (tester) async {
    final c = await demo(tester, Role.rep);
    // شاشة طويلة عشان زر الإقفال تحت كارت الإجماليات يتبني من غير
    // تمرير (التمرير في الاختبار كان هشًّا على CI).
    tester.view.physicalSize = const Size(412, 2600);
    Future<FilledButton> buttonFor(String label) async {
      await tester.pumpWidget(wrap(c, home: Scaffold(body: ClosingPage(c: c))));
      await settle(tester);
      expect(find.text(label), findsOneWidget);
      // byWidgetPredicate مش byType: FilledButton.icon نوعه الفرعي
      // بيختلف بين إصدارات Flutter (محلي/CI).
      return tester.widget<FilledButton>(find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is FilledButton)));
    }

    expect(
        (await buttonFor('اقفل اليومية وابعتها للمورد')).onPressed, isNotNull);
    await tester.runAsync(() => c.submitClosing(null));
    expect((await buttonFor('التقفيل اتبعت — بانتظار مراجعة المدير')).onPressed,
        isNull);
    c.closings = [
      c.closings.first.copyWith(status: ClosingStatus.approved),
      ...c.closings.skip(1),
    ];
    expect((await buttonFor('تقفل النهارده معتمد خلاص')).onPressed, isNull);
    c.closings = [
      c.closings.first.copyWith(status: ClosingStatus.returned),
      ...c.closings.skip(1),
    ];
    expect(
        (await buttonFor('اقفل اليومية وابعتها للمورد')).onPressed, isNotNull);
  });

  testWidgets('home day-locked banner wording follows closing status',
      (tester) async {
    final c = await demo(tester, Role.rep);
    tester.view.physicalSize = const Size(412, 2600);
    await tester.runAsync(() => c.submitClosing(null));
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    expect(find.text('تقفل النهارده اتبعت — اليوم مقفول لحد مراجعة المدير.'),
        findsOneWidget);
    c.closings = [
      c.closings.first.copyWith(status: ClosingStatus.approved),
      ...c.closings.skip(1),
    ];
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    expect(
        find.text('تقفل النهارده اتعتمد — اليوم مقفول خلاص.'), findsOneWidget);
    expect(find.textContaining('لحد ما المدير يرجّعه'), findsNothing);
  });
}
// journey critical fixes are covered in field_sales_test additions below
