@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/features/auth/auth_screen.dart';
import 'package:ohda/features/customer_invoice/customer_invoice_screen.dart';
import 'package:ohda/features/customers/customer_form_screen.dart';
import 'package:ohda/features/customers/customers_screen.dart';
import 'package:ohda/features/help/usage_guide_screen.dart';
import 'package:ohda/features/history/history_screen.dart';
import 'package:ohda/features/home/app_shell.dart';
import 'package:ohda/features/customers/customer_detail_screen.dart';
import 'package:ohda/features/management/business_management_screen.dart';
import 'package:ohda/features/my_stock/my_stock_screen.dart';
import 'package:ohda/features/orders/create_delivery_screen.dart';
import 'package:ohda/features/orders/new_order_screen.dart';
import 'package:ohda/features/orders/order_detail_screen.dart';
import 'package:ohda/features/orders/order_summary_screen.dart';
import 'package:ohda/features/shop_invoices/shop_invoices_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/screens.dart';
import 'package:ohda/update_ui.dart';
import 'package:ohda/updates.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> loadCairo() async {
  final loader = FontLoader('Cairo');
  for (final f in [
    'Cairo-Regular.ttf',
    'Cairo-SemiBold.ttf',
    'Cairo-Bold.ttf',
    'Cairo-ExtraBold.ttf',
  ]) {
    loader.addFont(File('assets/fonts/$f')
        .readAsBytes()
        .then((b) => ByteData.sublistView(b)));
  }
  await loader.load();
}

Widget wrap(AppController c, Widget child, {bool dark = false}) {
  return ProviderScope(
    overrides: [appControllerProvider.overrideWith((ref) => c)],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: child,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('screenshots responsive صغير/كبير/تابلت', (tester) async {
    if (!File('assets/fonts/Cairo-Regular.ttf').existsSync()) {
      markTestSkipped('خط Cairo غير متاح');
      return;
    }
    await tester.runAsync(loadCairo);
    addTearDown(tester.view.reset);

    Future<void> shot(String name, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump(const Duration(milliseconds: 1600));
      await expectLater(
          find.byType(MaterialApp), matchesGoldenFile('screenshots/$name'));
    }

    Future<AppController> demo(Role? role) async {
      SharedPreferences.setMockInitialValues({});
      final c = AppController(database: AppDatabase.memory());
      await tester.runAsync(() => c.enterDemoForTest(role));
      return c;
    }

    const large = Size(412, 915);
    const small = Size(320, 640);
    const tablet = Size(1024, 768);

    final rep = await demo(Role.rep);
    await tester.pumpWidget(wrap(rep, const AuthScreen2()));
    await shot('01-auth.png', large);

    await tester.pumpWidget(wrap(rep, const AppShell()));
    await shot('02-rep-home.png', large);
    await shot('12-rep-home-small.png', small);
    await shot('13-rep-home-tablet.png', tablet);

    await tester.pumpWidget(wrap(rep, const Scaffold(body: CustomersScreen())));
    await shot('14-customers.png', large);
    await shot('15-customers-small.png', small);

    await tester.pumpWidget(wrap(rep, const Scaffold(body: MyStockScreen())));
    await shot('16-my-stock.png', large);

    await tester.pumpWidget(wrap(rep, const Scaffold(body: HistoryScreen())));
    await shot('17-history.png', large);
    await shot('18-history-tablet.png', tablet);

    await tester
        .pumpWidget(wrap(rep, NewOrderScreen(customer: rep.customers.first)));
    await shot('27-new-order.png', large);
    await shot('28-new-order-small.png', small);

    await tester.pumpWidget(wrap(
        rep,
        OrderSummaryScreen(
          customer: rep.customers.first,
          items: rep.orders.first.items,
        )));
    await shot('29-order-summary.png', large);
    await shot('30-order-summary-small.png', small);

    await tester.pumpWidget(wrap(rep, const CustomerFormScreen()));
    await shot('31-customer-form.png', large);
    await shot('32-customer-form-small.png', small);

    await tester
        .pumpWidget(wrap(rep, OrderDetailScreen(orderId: rep.orders.first.id)));
    await shot('33-order-detail.png', large);
    await shot('34-order-detail-small.png', small);

    await tester.pumpWidget(wrap(rep, RecordMovementPage(c: rep)));
    await shot('03-record-sale.png', large);

    await tester.pumpWidget(wrap(rep, Scaffold(body: ClosingPage(c: rep))));
    await shot('04-closing.png', large);
    await shot('19-closing-small.png', small);

    await tester.pumpWidget(wrap(rep, const AppShell()));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('المزيد').last);
    await shot('41-rep-more-no-management.png', large);

    // فاتورة المحل للمدير بس: اللقطات دي بدور المدير مسندة لمندوب.
    final repMe = rep.me;
    rep.me = rep.members.firstWhere((m) => m.role == Role.supplier);
    await tester.pumpWidget(wrap(
        rep, AddInvoicePage(c: rep, repId: 'demo-rep', date: DateTime.now())));
    await shot('42-manual-shop-invoice.png', large);
    await shot('43-manual-shop-invoice-small.png', small);

    await tester.pumpWidget(wrap(rep, ShopInvoicesScreen(c: rep)));
    await shot('44-shop-invoices-section.png', large);

    await tester.pumpWidget(wrap(
        rep,
        ShopInvoiceEditorPage(
            c: rep, repId: 'demo-rep', date: DateTime.now())));
    await shot('45-shop-invoice-sheet.png', large);
    // القائمة الأولى المندوب، والتانية العميل
    await tester.tap(find.byType(DropdownButtonFormField<String>).last);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.byType(DropdownMenuItem<String>).last);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.ensureVisible(find.text('ادمج معاها فاتورة جديدة'));
    await tester.tap(find.text('ادمج معاها فاتورة جديدة'));
    await tester.pump(const Duration(milliseconds: 800));
    await shot('46-shop-invoice-merged.png', large);
    rep.me = repMe;

    await tester.pumpWidget(wrap(rep, const CustomerInvoiceScreen()));
    await tester.tap(find.text('زبون جديد — سجّله'));
    await shot('47-customer-invoice-new-customer.png', large);
    final ciFields = find.byType(TextField);
    await tester.enterText(ciFields.at(1), 'محل النور');
    await tester.enterText(ciFields.at(2), '01001234567');
    await tester.tap(find.text('سجّل الزبون في قاعدة البيانات'));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.ensureVisible(find.text('اختار'));
    await tester.tap(find.text('اختار'));
    await shot('48-customer-invoice-choose-product.png', large);
    await tester.tap(find.textContaining('في العربية').first);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('تم — حطها في الفاتورة'));
    await shot('49-customer-invoice-sheet.png', large);
    await tester.tap(find.text('احفظ الفاتورة'));
    await shot('50-customer-invoice-share.png', large);
    await tester.tap(find.text('من غير مشاركة'));
    await tester.pump(const Duration(milliseconds: 800));

    final supplier = await demo(Role.supplier);
    rep.me = supplier.me;
    rep.isSuperAdmin = false;
    rep.refreshUi();
    await tester.pumpWidget(wrap(supplier, const AppShell()));
    await shot('05-supplier-home.png', large);
    await shot('20-supplier-tablet.png', tablet);

    await tester.pumpWidget(wrap(supplier, CreateLoadPage(c: supplier)));
    await shot('06-create-load.png', large);

    await tester.pumpWidget(
        wrap(supplier, const Scaffold(body: BusinessManagementScreen())));
    await shot('35-business-management.png', large);
    await shot('36-business-management-small.png', small);
    await tester.ensureVisible(find.text('المنتجات').first);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('المنتجات').first);
    await tester.pump(const Duration(milliseconds: 800));
    await shot('25-manager-products-edit.png', large);
    await tester.ensureVisible(find.text('تعديل').first);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('تعديل').first);
    await tester.pump(const Duration(milliseconds: 800));
    await shot('26-product-edit-sheet.png', large);
    await tester.tap(find.byTooltip('إغلاق'));
    await tester.pump(const Duration(milliseconds: 800));

    await tester.pumpWidget(wrap(supplier, const CreateDeliveryScreen()));
    await shot('37-create-delivery.png', large);
    await shot('38-create-delivery-small.png', small);

    await tester.pumpWidget(wrap(supplier,
        CustomerDetailScreen(customerId: supplier.customers.first.id)));
    await shot('39-customer-account.png', large);
    await shot('40-customer-account-small.png', small);

    await tester.pumpWidget(wrap(rep, Scaffold(body: DailyPage(c: rep))));
    await shot('08-daily.png', large);

    final admin = await demo(null);
    rep.me = admin.me;
    rep.isSuperAdmin = true;
    rep.adminOverview = admin.adminOverview;
    rep.refreshUi();
    await tester.pumpWidget(wrap(admin, Scaffold(body: AdminPage(c: admin))));
    await shot('09-admin.png', large);

    await tester.pumpWidget(wrap(admin, UpdateSettingsPage(c: admin)));
    await shot('10-updates.png', large);
    await shot('21-updates-small.png', small);

    await tester.pumpWidget(wrap(rep, const UsageGuideScreen()));
    await shot('22-usage-guide.png', large);
    await shot('23-usage-guide-small.png', small);
    await shot('24-usage-guide-tablet.png', tablet);

    admin.currentAppVersion = const AppVersion(0, 2, 0, build: 2);
    admin.latestRelease = const AppReleaseInfo(
      version: AppVersion(0, 3, 0, build: 3),
      minSupportedVersion: AppVersion(0, 3, 0, build: 3),
      forceUpdate: true,
      downloadUrl:
          'https://github.com/badawy-cloud/ohda-releases/releases/download/v0.3.0/ohda.apk',
      sha256:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      sizeBytes: 55443404,
      notes: [
        ReleaseNote(
            ReleaseNoteCategory.addition, 'تحديثات داخلية وباتشات Shorebird'),
        ReleaseNote(ReleaseNoteCategory.security,
            'توقيع إنتاج ثابت وتحقق SHA-256 قبل التثبيت'),
      ],
    );
    admin.updateDecision = UpdateDecision.forced;
    rep.currentAppVersion = admin.currentAppVersion;
    rep.latestRelease = admin.latestRelease;
    rep.updateDecision = admin.updateDecision;
    rep.loading = false;
    admin.loading = false;
    await tester.pumpWidget(wrap(
        admin,
        UpdateGate(
          c: admin,
          child: const Scaffold(body: Center(child: Text('المحتوى'))),
        )));
    await shot('11-forced-update.png', large);

    await tester.pumpWidget(wrap(rep, const AppShell(), dark: true));
    await shot('07-rep-home-dark.png', large);
  });
}
