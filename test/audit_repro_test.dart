import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/features/home/app_shell.dart';
import 'package:ohda/core/utils/money.dart';
import 'package:ohda/features/customers/customer_form_screen.dart';
import 'package:ohda/features/orders/new_order_screen.dart';
import 'package:ohda/models.dart';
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
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final role in [Role.rep, Role.supplier, null]) {
    testWidgets('sale flow $role', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final c = AppController(database: AppDatabase.memory());
      await tester.runAsync(() => c.enterDemoForTest(role));
      c.loading = false;
      await tester.pumpWidget(wrap(c));
      await settle(tester);
      if (role != Role.rep) {
        await tester.scrollUntilVisible(find.text('إنشاء طلب توصيل'), 300,
            scrollable: find.byType(Scrollable).first);
        expect(find.text('فاتورة بيع'), findsNothing);
        expect(find.text('إنشاء طلب توصيل'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        c.dispose();
        await tester.pump(const Duration(seconds: 3));
        return;
      }
      await tester.scrollUntilVisible(
          find.byIcon(Icons.point_of_sale_outlined), 300,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('فاتورة بيع'), findsWidgets);
      await tester.tap(find.text('فاتورة بيع').first);
      await settle(tester);
      expect(find.textContaining('اختار العميل'), findsOneWidget);
      await tester.tap(find.text('سوبر ماركت السلام').last);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('طلب —'), findsOneWidget);
      if (role != Role.rep) {
        expect(find.textContaining('مفيش عهدة على حسابك'), findsOneWidget);
      }
      final scrollables = tester
          .stateList<ScrollableState>(find.descendant(
              of: find.byType(NewOrderScreen),
              matching: find.byType(Scrollable)))
          .where((s) => s.position.maxScrollExtent > 0)
          .toList();
      expect(scrollables, isNotEmpty);
      scrollables.first.position.jumpTo(500);
      await settle(tester);
      expect(find.byIcon(Icons.add), findsWidgets);
      if (role != Role.rep) return;
      await tester.ensureVisible(find.byIcon(Icons.add).first);
      await settle(tester);
      await tester.tap(find.byIcon(Icons.add).first);
      await settle(tester);
      expect(find.text('مراجعة وتأكيد'), findsOneWidget);
      await tester.tap(find.text('مراجعة وتأكيد'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('تأكيد الطلب'), findsOneWidget);
      final before = c.orders.length;
      await tester.tap(find.text('تأكيد الطلب'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(c.orders.length, before + 1);
    });
  }

  test('huge money input does not throw', () {
    expect(parsePiasters('999999999999999999999999999999'), isNull);
    expect(parsePiasters('١٢٫٥٠'), 1250);
  });

  testWidgets('add customer closes immediately while sync hangs',
      (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.rep));
    c.demoMode = false;
    c.loading = false;
    // السيرفر معلّق: الإضافة المحلية وإغلاق الشاشة ما يستنوش.
    final gate = Completer<void>();
    c.sync.setExecutor((_) => gate.future);
    await tester.pumpWidget(wrap(c,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const CustomerFormScreen())),
                child: const Text('افتح إضافة عميل'),
              ),
            ),
          ),
        )));
    await settle(tester);
    await tester.tap(find.text('افتح إضافة عميل'));
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, 'عميل اختبار فوري');
    await tester.tap(find.text('حفظ العميل'));
    await tester.tap(find.text('حفظ العميل'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(CustomerFormScreen), findsNothing);
    expect(
        c.customers.where((x) => x.name == 'عميل اختبار فوري'), hasLength(1));
    expect(c.sync.pending.where((o) => o.type == 'customer'), hasLength(1));
    gate.complete();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('all main tabs and more pages open without exception',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.supplier));
    c.loading = false;
    await tester.pumpWidget(wrap(c));
    await settle(tester);
    for (final label in ['العملاء', 'العهدة', 'السجل', 'المزيد', 'الرئيسية']) {
      await tester.tap(find.text(label).last);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: label);
    }
    await tester.tap(find.text('المزيد').last);
    await settle(tester);
    // المزيد ستة عناصر فقط؛ المصاريف/الحركات/اليومية في إدارة النشاط.
    for (final label in [
      'إدارة النشاط',
      'إقفال اليوم',
      'طريقة الاستخدام',
      'التحديثات',
    ]) {
      await tester.scrollUntilVisible(find.text(label), 250,
          scrollable: find.byType(Scrollable).last);
      await tester.tap(find.text(label).last);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: label);
      await tester.tap(find.byIcon(Icons.arrow_back).last);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: 'back $label');
    }
  });
}
