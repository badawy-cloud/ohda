// قسم فواتير المحل: المدير يعمل ويسند، والمندوب يحصّل. ورقة
// مسطّرة + دمج فاتورة تانية لنفس الشخص.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/features/home/home_screen.dart';
import 'package:ohda/features/shop_invoices/shop_invoices_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget wrap(Widget child) => MaterialApp(
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light(),
      home: child,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('merge opens second sheet same customer, combined total saves',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.supplier));
    final customer = c.customers.firstWhere(
        (cu) => cu.active && cu.belongsTo('demo-rep'),
        orElse: () => c.customers.first);
    final movementsBefore = c.movements.length;

    tester.view.physicalSize = const Size(412, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(
        ShopInvoiceEditorPage(c: c, repId: 'demo-rep', date: cairoNow())));
    await tester.pumpAndSettle();

    // المندوب الممرّر متعلم جاهز في قائمة «المندوب اللي هيحصّل»
    expect(find.text('المندوب اللي هيحصّل *'), findsOneWidget);
    expect(find.text(c.memberName('demo-rep')), findsOneWidget);

    // اختيار العميل (القائمة التانية بعد قائمة المندوب)
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(customer.name).last);
    await tester.pumpAndSettle();

    // ورقة 1: صنف × كمية عربية × سعر عربي = ٢ × ٥٠ = 100
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'سكر');
    await tester.enterText(fields.at(1), '٢');
    await tester.enterText(fields.at(2), '٥٠');
    await tester.pump();
    expect(find.text('100 ج'), findsWidgets);

    // ادمج فاتورة جديدة لنفس الشخص
    await tester.ensureVisible(find.text('ادمج معاها فاتورة جديدة'));
    await tester.tap(find.text('ادمج معاها فاتورة جديدة'));
    await tester.pumpAndSettle();
    expect(find.textContaining('فاتورة محل 2'), findsOneWidget);
    expect(find.textContaining(customer.name), findsWidgets);

    // ورقة 2 أول سطر: 3 × 10 = 30 → المجمّع 130
    final fields2 = find.byType(TextField);
    // 9 حقول ورقة1 (3 سطور × 3) ثم أول سطر ورقة2
    await tester.ensureVisible(fields2.at(9));
    await tester.enterText(fields2.at(9), 'شاي');
    await tester.enterText(fields2.at(10), '3');
    await tester.enterText(fields2.at(11), '10');
    await tester.pump();
    expect(find.text('130 ج'), findsWidgets);
    expect(find.textContaining('الإجمالي المجمّع'), findsOneWidget);

    await tester.tap(find.text('سجّل الفاتورة'));
    await tester.pumpAndSettle();

    final inv = c.invoices.first;
    expect(inv.repId, 'demo-rep', reason: 'مسندة للمندوب المختار');
    expect(inv.customerId, customer.id);
    expect(inv.totalPiasters, 13000);
    expect(shopInvoiceSheetCount(inv), 2);
    expect(inv.manualItems.length, 2);
    expect(inv.isUnsettled, isTrue);
    expect(c.movements.length, movementsBefore,
        reason: 'المدمجة لا تخصم عهدة العربية');
    c.dispose();
  });

  testWidgets('rep sees assigned invoices to collect, no create button',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.rep));
    c.invoices = [
      Invoice(
        id: 'assigned-1',
        repId: c.me!.userId,
        shopName: 'محل للتحصيل',
        settlementStatus: 'unsettled',
        date: cairoNow(),
        totalPiasters: 10000,
        paidPiasters: 0,
      ),
    ];
    tester.view.physicalSize = const Size(700, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(ShopInvoicesScreen(c: c)));
    await tester.pumpAndSettle();
    expect(find.text('فواتير المحل'), findsWidgets);
    expect(find.text('فاتورة محل جديدة'), findsNothing,
        reason: 'المندوب ما يعملش فاتورة محل');
    expect(find.text('فاتورة محل للتحصيل'), findsWidgets);
    expect(find.textContaining('بانتظار التحصيل'), findsWidgets);
    expect(find.text('تحصيل وتسجيل — كاش/تحويل/آجل'), findsOneWidget);
    expect(find.text('تغيير المندوب'), findsNothing);
    c.dispose();
  });

  testWidgets('manager sees create button and reassign action',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.supplier));
    c.invoices = [
      Invoice(
        id: 'assigned-2',
        repId: 'demo-rep',
        shopName: 'محل مسند',
        settlementStatus: 'unsettled',
        date: cairoNow(),
        totalPiasters: 10000,
        paidPiasters: 0,
      ),
    ];
    tester.view.physicalSize = const Size(700, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(ShopInvoicesScreen(c: c)));
    await tester.pumpAndSettle();
    expect(find.text('فاتورة محل جديدة'), findsOneWidget);
    expect(find.textContaining('المندوب: ${c.memberName('demo-rep')}'),
        findsWidgets);
    expect(find.text('تغيير المندوب'), findsOneWidget);
    c.dispose();
  });

  testWidgets('rep opening the editor gets the lock message',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.rep));
    await tester.pumpWidget(wrap(
        ShopInvoiceEditorPage(c: c, repId: c.me!.userId, date: cairoNow())));
    await tester.pumpAndSettle();
    expect(
        find.text('فاتورة المحل المدير بس هو اللي يعملها ويختار المندوب'),
        findsOneWidget);
    expect(find.text('سجّل الفاتورة'), findsNothing);
    c.dispose();
  });

  testWidgets('rejected shop invoice stays listed but out of day totals',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.rep));
    final today = cairoNow();
    Invoice inv(String id, String shop, int total,
            {int paid = 0,
            String settlement = 'unsettled',
            InvoiceStatus status = InvoiceStatus.pending}) =>
        Invoice(
          id: id,
          repId: c.me!.userId,
          shopName: shop,
          settlementStatus: settlement,
          date: today,
          totalPiasters: total,
          paidPiasters: paid,
          status: status,
        );
    c.invoices = [
      inv('ok', 'محل محسوب', 10000),
      inv('rej-open', 'محل مرفوض مفتوح', 50000, status: InvoiceStatus.rejected),
      inv('rej-settled', 'محل مرفوض مسوّى', 40000,
          paid: 30000, settlement: 'settled', status: InvoiceStatus.rejected),
    ];
    tester.view.physicalSize = const Size(700, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(ShopInvoicesScreen(c: c)));
    await tester.pumpAndSettle();
    // المرفوضة ظاهرة بسببها في القائمة...
    expect(find.text('محل مرفوض مفتوح'), findsOneWidget);
    // ...بس الإجمالي و«لسه ما اتسوتش» من المحسوبة بس، زي التقفيل.
    expect(
        find.textContaining(
            '1 فاتورة • الإجمالي 100 ج • اتسوى مدفوع 0 ج • لسه ما اتسوتش 100 ج'),
        findsOneWidget);
    c.dispose();
  });

  testWidgets('initialDay opens on that day so yesterday invoice shows',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.rep));
    final yesterday = cairoNow().subtract(const Duration(days: 1));
    c.invoices = [
      Invoice(
        id: 'yesterday-1',
        repId: c.me!.userId,
        shopName: 'محل إمبارح للتحصيل',
        settlementStatus: 'unsettled',
        date: yesterday,
        totalPiasters: 10000,
        paidPiasters: 0,
      ),
    ];
    tester.view.physicalSize = const Size(700, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        wrap(ShopInvoicesScreen(c: c, initialDay: yesterday)));
    await tester.pumpAndSettle();
    expect(find.text('محل إمبارح للتحصيل'), findsOneWidget);
    expect(find.text('تحصيل وتسجيل — كاش/تحويل/آجل'), findsOneWidget);
    c.dispose();
  });

  testWidgets('manager home lists unsettled shop invoices with rep name',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.supplier));
    c.invoices = [
      Invoice(
        id: 'mgr-unsettled-1',
        repId: 'demo-rep',
        shopName: 'محل متابعة المدير',
        settlementStatus: 'unsettled',
        date: cairoNow().subtract(const Duration(days: 1)),
        totalPiasters: 10000,
        paidPiasters: 0,
      ),
    ];
    tester.view.physicalSize = const Size(700, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [appControllerProvider.overrideWith((ref) => c)],
      child: wrap(HomeScreen(onTab: (_) {})),
    ));
    await tester.pumpAndSettle();
    expect(find.text('فواتير محل للتحصيل'), findsOneWidget);
    expect(find.text('محل متابعة المدير'), findsOneWidget);
    expect(find.textContaining('مع ${c.memberName('demo-rep')}'),
        findsOneWidget);
    c.dispose();
  });
}
