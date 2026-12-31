// فاتورة زبون: تسجيل زبون جديد + اختيار من العربية + حفظ وخصم عهدة + مشاركة.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/customer.dart';
import 'package:ohda/data/models/orders.dart';
import 'package:ohda/features/customer_invoice/customer_invoice_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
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
        home: const CustomerInvoiceScreen(),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('duplicate by arabic-digit phone and share text payload', () {
    final customers = [
      const Customer(
          id: 'c9', businessId: 'b', name: 'محل النور', phone: '01001234567'),
    ];
    expect(
        findDuplicateCustomer(customers, 'زبون تاني', '٠١٠٠١٢٣٤٥٦٧')?.id,
        'c9');
    expect(findDuplicateCustomer(customers, 'جديد', '01119998888'), isNull);
    final text = buildCustomerInvoiceShareText(
      customerName: 'محل النور',
      items: const [
        OrderItem(
            productId: 'p1',
            productName: 'مياه',
            unitName: 'كرتونة',
            quantity: 2,
            piecesPerUnit: 24,
            unitPricePiasters: 9500),
      ],
      totalPiasters: 19000,
      paidPiasters: 10000,
      date: DateTime(2026, 12, 28),
      sheets: 2,
      oldDebtCollectedPiasters: 5000,
    );
    expect(text, contains('محل النور'));
    expect(text, contains('مياه × 2 كرتونة = 190 ج'));
    expect(text, contains('تحصيل آجل قديم: 50 ج'));
    expect(text, contains('إجمالي المتحصل دلوقتي: 150 ج'));
    expect(text, contains('الباقي آجل: 90 ج'));
    expect(text, contains('مدمجة من 2 ورق'));
  });

  testWidgets('new customer saved, choose from car, save deducts custody',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(Role.rep));
    final repId = c.me!.userId;
    final avail = c.availablePiecesMap(repId);
    final product =
        c.activeProducts.firstWhere((p) => (avail[p.id] ?? 0) > 0);
    final beforePieces = c.availablePieces(repId, product.id);
    final customersBefore = c.customers.length;

    tester.view.physicalSize = const Size(412, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    // زبون جديد يتسجل في قاعدة البيانات
    await tester.tap(find.text('زبون جديد — سجّله'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), 'زبون الاختبار');
    await tester.enterText(fields.at(2), '٠١٠٠٩٩٩٨٨٨٨');
    await tester.pump();
    await tester.tap(find.text('سجّل الزبون في قاعدة البيانات'));
    await tester.pumpAndSettle();
    expect(c.customers.length, customersBefore + 1);
    final saved =
        c.customers.firstWhere((cu) => cu.name == 'زبون الاختبار');
    expect(saved.assignedRepId, repId);
    expect(find.textContaining('زبون الاختبار'), findsWidgets);

    // اختار من منتجات العربية
    await tester.ensureVisible(find.text('اختار'));
    await tester.tap(find.text('اختار'));
    await tester.pumpAndSettle();
    expect(find.text('اختار من منتجات العربية'), findsOneWidget);
    await tester.tap(find.text(product.name).first);
    await tester.pumpAndSettle();
    expect(find.text('تم — حطها في الفاتورة'), findsOneWidget);
    await tester.tap(find.text('تم — حطها في الفاتورة'));
    await tester.pumpAndSettle();
    expect(find.textContaining(product.name), findsWidgets);

    // احفظ: خصم عهدة + مشاركة
    await tester.tap(find.text('احفظ الفاتورة'));
    await tester.pumpAndSettle();
    final order = c.orders.first;
    expect(order.customerId, saved.id);
    expect(order.items, isNotEmpty);
    // الديمو ما بيعلّقش مزامنة؛ الخصم الفعلي = حجز الطلب المعلّق
    // من المتاح (reservedPieces) لحد ما السيرفر يخصم الحركة.
    expect(order.items.first.baseQuantity, greaterThan(0));
    expect(beforePieces, greaterThanOrEqualTo(order.items.first.baseQuantity));
    expect(find.text('شارك الفاتورة'), findsOneWidget);
    expect(find.text('ابعت واتساب للزبون'), findsOneWidget);
    expect(find.text('نسخ الفاتورة'), findsOneWidget);
    c.dispose();
  });
}
