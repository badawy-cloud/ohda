import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/constants/app_constants.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/operations.dart';
import 'package:ohda/features/customers/customer_detail_screen.dart';
import 'package:ohda/features/customers/customers_screen.dart';
import 'package:ohda/features/history/history_screen.dart';
import 'package:ohda/features/history/ledger_screen.dart';
import 'package:ohda/features/my_stock/my_stock_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/shared_widgets/horizontal_filter_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget wrap(AppController c, Widget home) => ProviderScope(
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
  for (var i = 0; i < 20; i++) {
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

  test('أسهم الدفتر: دين أحمر، تعديل برتقالي، تحصيل أخضر، افتتاحي رمادي', () {
    final sale = ledgerMovementStyle('sale', 10000);
    expect(sale.color, AppColors.danger);
    expect(sale.icon, Icons.arrow_upward);
    final adjust = ledgerMovementStyle('adjustment', 10000);
    expect(adjust.color, AppColors.amber);
    expect(adjust.icon, Icons.arrow_upward);
    final collect = ledgerMovementStyle('collection', -5000);
    expect(collect.color, AppColors.emerald);
    expect(collect.icon, Icons.arrow_downward);
    final opening = ledgerMovementStyle('opening_balance', 20000);
    expect(opening.color, AppColors.muted);
    expect(opening.label, 'رصيد افتتاحي');
  });

  test('الرصيد بعد كل حركة يُكمل من الآجل الحالي لو القيد بلا رصيد مخزن', () {
    final now = DateTime(2026, 12, 24);
    final entries = [
      LedgerEntry(
          id: 'a',
          customerId: 'c',
          type: 'collection',
          amountPiasters: -5000,
          createdAt: now),
      LedgerEntry(
          id: 'b',
          customerId: 'c',
          type: 'sale',
          amountPiasters: 20000,
          createdAt: now.subtract(const Duration(days: 1))),
    ];
    expect(ledgerDisplayBalances(entries, (_) => 15000), [15000, 20000]);
  });

  testWidgets('ملف العميل للمدير: كرت ثابت ودفتر آجل بالحركات والرصيد',
      (tester) async {
    final c = await demo(tester, Role.supplier);
    await tester
        .pumpWidget(wrap(c, const CustomerDetailScreen(customerId: 'c2')));
    await settle(tester);
    expect(find.text('كشك الحاج علي'), findsWidgets);
    expect(
        find.textContaining('المندوب المسؤول: محمود المندوب'), findsOneWidget);
    expect(find.textContaining('إجمالي الآجل'), findsWidgets);
    expect(find.text('تحصيل دفعة'), findsOneWidget);
    // التحصيل للمندوب المسؤول — الزر معطّل عند المدير.
    final collect = tester.widget<FilledButton>(find.ancestor(
        of: find.text('تحصيل دفعة'), matching: find.byWidgetPredicate((w) => w is FilledButton)));
    expect(collect.onPressed, isNull);
    expect(find.text('دفتر الآجل'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('تحصيل كاش'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('الرصيد بعدها'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ملف العميل للمندوب: إجمالي فقط بلا تفاصيل دفتر محظورة',
      (tester) async {
    final c = await demo(tester, Role.rep);
    await tester
        .pumpWidget(wrap(c, const CustomerDetailScreen(customerId: 'c2')));
    await settle(tester);
    expect(find.textContaining('إجمالي الآجل'), findsWidgets);
    final collect = tester.widget<FilledButton>(find.ancestor(
        of: find.text('تحصيل دفعة'), matching: find.byWidgetPredicate((w) => w is FilledButton)));
    expect(collect.onPressed, isNotNull);
    expect(find.text('دفتر الآجل'), findsOneWidget);
    expect(
        find.textContaining('تفاصيل حركات الدفتر للمدير بس'), findsOneWidget);
    // قيود الدفتر وملاحظاتها لا تظهر للمندوب حتى لو موجودة محليًا (ديمو).
    expect(find.textContaining('تحصيل كاش'), findsNothing);
    expect(find.textContaining('الرصيد بعدها'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('العملاء: بحث وفلاتر والضغط يفتح ملف العميل', (tester) async {
    final c = await demo(tester, Role.rep);
    await tester.pumpWidget(wrap(c, const Scaffold(body: CustomersScreen())));
    await settle(tester);
    expect(find.byType(HorizontalFilterRow), findsOneWidget);
    await tester.tap(find.text('عليهم آجل'));
    await settle(tester);
    expect(find.textContaining('خط السير ('), findsOneWidget);
    await tester.tap(find.text('كشك الحاج علي'));
    await settle(tester);
    expect(find.byType(CustomerDetailScreen), findsOneWidget);
    expect(find.text('تحصيل دفعة'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('السجل: الفلاتر سطر أفقي واحد قابل للتمرير', (tester) async {
    final c = await demo(tester, Role.rep);
    await tester.pumpWidget(wrap(c, const Scaffold(body: HistoryScreen())));
    await settle(tester);
    final row = find.byType(HorizontalFilterRow);
    expect(row, findsOneWidget);
    final list = tester.widget<ListView>(
        find.descendant(of: row, matching: find.byType(ListView)));
    expect(list.scrollDirection, Axis.horizontal);
    await tester.tap(find.text('طلبات'));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('السجل: التحصيل المستقل ما يتكررش كحركة بصفر', (tester) async {
    final c = await demo(tester, Role.rep);
    final repId = c.me!.userId;
    c.movements = [
      Movement(
        id: 'op-1',
        repId: repId,
        productId: '',
        type: MovementType.collection,
        quantity: 0,
        totalPiasters: 50000,
        customerName: 'عميل التحصيل',
        clientOpId: 'op-1',
        createdAt: DateTime.now(),
      ),
    ];
    c.routeVisits = [
      RouteVisit(
        id: 'local-visit-op-1',
        customerId: 'c1',
        customerName: 'عميل التحصيل',
        repId: repId,
        outcome: 'collected',
        note: 'تحصيل 500 ج',
        clientOpId: 'op-1',
        createdAt: DateTime.now(),
      ),
    ];
    await tester.pumpWidget(wrap(c, const Scaffold(body: HistoryScreen())));
    await settle(tester);
    expect(find.textContaining('تحصيل — عميل التحصيل'), findsOneWidget);
    expect(find.textContaining('—  0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('العهدة للمدير: عربيات ومناديب وتحميل عربية بلا أصناف',
      (tester) async {
    final c = await demo(tester, Role.supplier);
    await tester.pumpWidget(wrap(c, const Scaffold(body: MyStockScreen())));
    await settle(tester);
    expect(find.text('عربيات المناديب'), findsOneWidget);
    expect(find.text('تحميل عربية'), findsOneWidget);
    expect(find.text('محمود المندوب'), findsOneWidget);
    expect(find.text('الأصناف والوحدات'), findsNothing);
    expect(find.text('منتج جديد (سوبر)'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('العهدة للمندوب: عربيته وتنبيه النقص بلا تحميل عربية',
      (tester) async {
    final c = await demo(tester, Role.rep);
    await tester.pumpWidget(wrap(c, const Scaffold(body: MyStockScreen())));
    await settle(tester);
    expect(find.text('اللي في عربيتك'), findsOneWidget);
    expect(find.text('تحميل عربية'), findsNothing);
    expect(find.byIcon(Icons.notification_important_outlined), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('شاشات النطاق بلا overflow على عرض صغير 320', (tester) async {
    final c = await demo(tester, Role.supplier);
    tester.view.physicalSize = const Size(320, 700);
    for (final home in <Widget>[
      const Scaffold(body: CustomersScreen()),
      const CustomerDetailScreen(customerId: 'c2'),
      const Scaffold(body: HistoryScreen()),
      const Scaffold(body: MyStockScreen()),
    ]) {
      await tester.pumpWidget(wrap(c, home));
      await settle(tester);
      expect(tester.takeException(), isNull);
    }
  });
}
