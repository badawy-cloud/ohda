// تنقّل وإدارة: خمسة تبويبات، شارة مزامنة واحدة في الشريط العلوي،
// المزيد ستة عناصر، إدارة النشاط بتبويبات مقسّمة وصلاحيات آمنة.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/services/sync_service.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/features/home/app_shell.dart';
import 'package:ohda/data/models/operations.dart';
import 'package:ohda/features/management/overview_tab.dart';
import 'package:ohda/features/management/products_tab.dart';
import 'package:ohda/data/models/orders.dart';
import 'package:ohda/models.dart';
import 'package:ohda/shared_widgets/app_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget wrap(AppController c) => ProviderScope(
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
        home: const AppShell(),
      ),
    );

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 14; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<AppController> demo(WidgetTester tester, Role? role,
    {Size size = const Size(390, 844)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final c = AppController(database: AppDatabase.memory());
  await tester.runAsync(() => c.enterDemoForTest(role));
  c.loading = false;
  return c;
}

Future<void> cleanup(WidgetTester tester, AppController c) async {
  await tester.pumpWidget(const SizedBox());
  c.dispose();
  await tester.pump(const Duration(seconds: 3));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sync badge does not claim synced while photos still queue',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SyncBadge(state: SyncState(pendingImages: 2)),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('2 صورة بانتظار الرفع'), findsOneWidget);
    expect(find.text('متزامن'), findsNothing);
  });

  testWidgets('five bottom destinations, one sync badge in app bar',
      (tester) async {
    final c = await demo(tester, Role.rep, size: const Size(340, 700));
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    final bar = find.byType(NavigationBar);
    expect(bar, findsOneWidget);
    for (final label in ['الرئيسية', 'العملاء', 'العهدة', 'السجل', 'المزيد']) {
      expect(
          find.descendant(of: bar, matching: find.text(label)), findsOneWidget,
          reason: label);
    }
    expect(find.byType(SyncBadge), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AppBar), matching: find.byType(SyncBadge)),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await cleanup(tester, c);
  });

  testWidgets('more has exactly six items; management tabs open',
      (tester) async {
    final c = await demo(tester, Role.supplier);
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    await tester.tap(find.text('المزيد').last);
    await settle(tester);
    for (final label in [
      'إدارة النشاط',
      'إقفال اليوم',
      'طريقة الاستخدام',
      'التحديثات',
      'صوت بيع الفاتورة',
      'تسجيل خروج',
    ]) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    for (final gone in ['المصاريف', 'الحركات', 'اليومية والفواتير']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    expect(find.byType(Switch), findsOneWidget);

    await tester.tap(find.text('إدارة النشاط').first);
    await settle(tester);
    // نظرة عامة 2×2 + تحميلات + دعوة/منتج
    for (final label in [
      'نظرة عامة',
      'الفريق والمناديب',
      'المنتجات',
      'عملاء',
      'إجمالي الآجل',
      'تنبيهات نقص',
      'توصيلات مفتوحة',
      'تحميلات بانتظار التأكيد',
      'دعوة مندوب',
    ]) {
      expect(find.text(label), findsWidgets, reason: label);
    }
    expect(find.text('السوبر أدمن'), findsNothing,
        reason: 'تبويب السوبر للصلاحية الأعلى فقط');
    expect(tester.takeException(), isNull);

    // الفريق: بحث + زر دعوة واحد + كروت + صلاحيات آمنة للمدير
    await tester.ensureVisible(find.text('الفريق والمناديب').first);
    await settle(tester);
    await tester.tap(find.text('الفريق والمناديب').first);
    await settle(tester);
    expect(find.text('دعوة'), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsWidgets);
    await tester.tap(find.byIcon(Icons.more_vert).last);
    await settle(tester);
    expect(find.textContaining('إيقاف المندوب'), findsWidgets);
    expect(find.text('ارفع لمدير'), findsNothing);
    await tester.tap(find.byIcon(Icons.close).last);
    await settle(tester);

    // دعوة: شيت واحد فيه كود 48 ساعة وإيميل
    await tester.tap(find.text('دعوة'));
    await settle(tester);
    expect(find.text('كود دعوة'), findsOneWidget);
    expect(find.textContaining('48 ساعة'), findsWidgets);
    expect(find.text('بالإيميل'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close).last);
    await settle(tester);

    // المنتجات: الاسم عريض والكود تحته + تفعيل/تعديل للمدير
    await tester.ensureVisible(find.text('المنتجات').first);
    await settle(tester);
    await tester.tap(find.text('المنتجات').first);
    await settle(tester);
    expect(find.byType(ProductsTab), findsOneWidget);
    await tester.scrollUntilVisible(find.text(c.products.first.name), 250,
        scrollable: find
            .descendant(
                of: find.byType(ProductsTab), matching: find.byType(Scrollable))
            .first);
    expect(find.text(c.products.first.name), findsWidgets);
    expect(find.text(c.products.first.displayCode), findsWidgets);
    expect(find.text('تعديل'), findsWidgets);
    expect(tester.takeException(), isNull);
    await cleanup(tester, c);
  });

  testWidgets('super admin sees super tab with activities and releases',
      (tester) async {
    final c = await demo(tester, null);
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    await tester.tap(find.text('المزيد').last);
    await settle(tester);
    await tester.tap(find.text('إدارة النشاط').first);
    await settle(tester);
    expect(find.text('السوبر أدمن'), findsWidgets);
    await tester.ensureVisible(find.text('السوبر أدمن').first);
    await tester.tap(find.text('السوبر أدمن').first);
    await settle(tester);
    expect(find.text('النشاطات'), findsWidgets);
    expect(tester.takeException(), isNull);
    await cleanup(tester, c);
  });

  testWidgets('rep never sees or opens business management', (tester) async {
    final c = await demo(tester, Role.rep);
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    // مدخل مصاريف واضح للمندوب من الرئيسية يفتح نموذج التسجيل.
    await tester.scrollUntilVisible(find.text('تسجيل مصروف'), 200,
        scrollable: find.byType(Scrollable).first);
    await settle(tester);
    await tester.tap(find.text('تسجيل مصروف'));
    await settle(tester);
    expect(find.text('مصروف جديد'), findsOneWidget);
    expect(find.text('سجّل المصروف'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back).last);
    await settle(tester);

    // مدخل مرتجع/تالف للمندوب من الرئيسية يفتح تسجيل الحركة.
    await tester.scrollUntilVisible(find.text('مرتجع / تالف'), 200,
        scrollable: find.byType(Scrollable).first);
    await settle(tester);
    await tester.tap(find.text('مرتجع / تالف'));
    await settle(tester);
    expect(find.text('تسجيل حركة'), findsOneWidget);
    expect(find.text('مرتجع من عميل'), findsOneWidget);
    expect(find.text('تالف'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back).last);
    await settle(tester);

    await tester.tap(find.text('المزيد').last);
    await settle(tester);
    expect(find.text('إدارة النشاط'), findsNothing);
    for (final label in [
      'المصاريف',
      'فاتورة زبون',
      'فواتير المحل',
      'إقفال اليوم',
      'طريقة الاستخدام',
      'التحديثات',
      'صوت بيع الفاتورة',
    ]) {
      await tester.scrollUntilVisible(find.text(label).first, 200,
          scrollable: find.byType(Scrollable).last);
      expect(find.text(label), findsWidgets, reason: label);
    }
    await tester.scrollUntilVisible(find.text('تسجيل خروج'), 200,
        scrollable: find.byType(Scrollable).last);
    expect(find.text('تسجيل خروج'), findsWidgets);
    // ومدخل ثانٍ من «المزيد» بدل إدارة النشاط المخفية عنه.
    await tester.drag(find.byType(Scrollable).last, const Offset(0, 900));
    await settle(tester);
    await tester.tap(find.text('المصاريف').first);
    await settle(tester);
    expect(find.text('مصروف جديد'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back).last);
    await settle(tester);

    await tester.tap(find.text('طريقة الاستخدام').first);
    await settle(tester);
    expect(find.text('السوبر أدمن'), findsNothing);
    expect(find.text('المدير والمناديب والدعوات'), findsNothing);
    expect(find.text('الأصناف والكود والأسعار'), findsNothing);
    expect(tester.takeException(), isNull);
    await cleanup(tester, c);
  });

  testWidgets('rep home shows open delivery orders prominently',
      (tester) async {
    final c = await demo(tester, Role.rep);
    c.deliveryOrders = [
      DeliveryOrder(
        id: 'd-open-1',
        customerId: 'cust-1',
        customerName: 'محل النور',
        repId: c.me!.userId,
        items: const [],
        totalPiasters: 15000,
        createdAt: DateTime.now().subtract(const Duration(days: 1)),
      ),
      DeliveryOrder(
        id: 'd-done-1',
        customerId: 'cust-2',
        customerName: 'محل اتسلم',
        repId: c.me!.userId,
        items: const [],
        totalPiasters: 5000,
        status: 'delivered',
        createdAt: DateTime.now(),
      ),
    ];
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    expect(find.text('طلبات توصيل مفتوحة'), findsOneWidget);
    expect(find.text('محل النور'), findsOneWidget);
    expect(find.text('محل اتسلم'), findsNothing);
    expect(tester.takeException(), isNull);
    await cleanup(tester, c);
  });

  testWidgets('acknowledged stock alert stays visible until resolved',
      (tester) async {
    final c = await demo(tester, Role.supplier, size: const Size(390, 1600));
    c.stockAlerts = [
      StockAlert(
          id: 'ack-1',
          repId: 'demo-rep',
          productId: 'p1',
          productName: 'صنف مستلم',
          quantityLeftPieces: 3,
          status: 'acknowledged',
          createdAt: DateTime.now()),
      StockAlert(
          id: 'done-1',
          repId: 'demo-rep',
          productId: 'p2',
          productName: 'صنف اتحل',
          quantityLeftPieces: 0,
          status: 'resolved',
          createdAt: DateTime.now()),
    ];
    await tester.pumpWidget(ProviderScope(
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
        home: const Scaffold(body: BusinessOverviewTab()),
      ),
    ));
    await settle(tester);
    expect(find.textContaining('صنف مستلم'), findsOneWidget);
    expect(find.textContaining('استلمته ولسه ما اتحلش'), findsOneWidget);
    expect(find.textContaining('صنف اتحل'), findsNothing);
    expect(find.byTooltip('اتحل'), findsOneWidget);
    expect(find.byTooltip('استلمت التنبيه'), findsNothing);
    expect(tester.takeException(), isNull);
    await cleanup(tester, c);
  });
}
