import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/features/my_stock/my_stock_screen.dart';
import 'package:ohda/features/my_stock/product_edit_sheet.dart';
import 'package:ohda/models.dart';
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
        home: const Scaffold(body: MyStockScreen()),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppController> demo(WidgetTester tester, Role? role) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await tester.runAsync(() => c.enterDemoForTest(role));
    return c;
  }

  testWidgets('العهدة بلا أصناف/وحدات وشاشة تعديل المنتج تفتح كاملة',
      (tester) async {
    tester.view.physicalSize = const Size(412, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await demo(tester, Role.supplier);
    // الأصناف والوحدات انتقلت لإدارة النشاط — العهدة عربيات ومناديب فقط.
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();
    expect(find.text('الأصناف والوحدات'), findsNothing);
    expect(find.text('تعديل'), findsNothing);
    expect(find.text('تحميل عربية'), findsWidgets);
    // شاشة التعديل نفسها لسه شغالة من مكانها الجديد.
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
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showProductEditSheet(context, c.products.first),
              child: const Text('افتح التعديل'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('افتح التعديل'));
    await tester.pumpAndSettle();
    expect(find.text('تعديل المنتج'), findsOneWidget);
    expect(find.text('اسم المنتج'), findsOneWidget);
    expect(find.text('كود المنتج'), findsOneWidget);
    expect(find.text('سعر القطعة'), findsOneWidget);
    expect(find.text('بيع بالدستة'), findsOneWidget);
    expect(find.text('بيع بالكرتونة'), findsOneWidget);
    expect(find.text('حفظ التعديل'), findsOneWidget);
  });

  testWidgets('المندوب لا يرى زر تعديل المنتج', (tester) async {
    final c = await demo(tester, Role.rep);
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();
    expect(find.text('تعديل'), findsNothing);
  });

  test('حفظ تعديل المنتج يحدّث الاسم والكود والوحدات ويمنع التكرار', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.supplier);
    final product = c.products.first;
    final err = await c.updateProductDetails(
      product: product,
      name: 'مياه كبيرة',
      code: 'W-100',
      category: 'مشروبات',
      barcode: '622100',
      baseUnit: 'زجاجة',
      active: true,
      piecePricePiasters: 700,
      dozenPricePiasters: 7800,
      dozenActive: true,
      cartonPricePiasters: 15000,
      cartonActive: true,
      piecesPerCarton: 24,
      dozensPerCarton: 2,
    );
    expect(err, isNull);
    final saved = c.productById(product.id)!;
    expect(saved.name, 'مياه كبيرة');
    expect(saved.code, 'W-100');
    expect(saved.matches('w100'), isTrue);
    expect(
        c.productUnits
            .where((u) => u.productId == product.id && u.active)
            .length,
        3);

    final duplicate = await c.updateProductDetails(
      product: c.products[1],
      name: c.products[1].name,
      code: 'W-100',
      baseUnit: 'قطعة',
      active: true,
      piecePricePiasters: 100,
      dozenActive: false,
      cartonActive: false,
    );
    expect(duplicate, contains('مستخدم'));

    // نفس الكود/الباركود بأرقام عربية ما يعدّيش من منع التكرار.
    final duplicateArabic = await c.updateProductDetails(
      product: c.products[1],
      name: c.products[1].name,
      code: 'w-١٠٠',
      barcode: '٦٢٢١٠٠',
      baseUnit: 'قطعة',
      active: true,
      piecePricePiasters: 100,
      dozenActive: false,
      cartonActive: false,
    );
    expect(duplicateArabic, contains('مستخدم'));

    final conflict = await c.updateProductDetails(
      product: saved,
      name: saved.name,
      code: saved.code!,
      baseUnit: 'زجاجة',
      active: true,
      piecePricePiasters: 700,
      cartonPricePiasters: 15000,
      cartonActive: true,
      piecesPerCarton: 20,
      dozensPerCarton: 2,
      dozenActive: false,
    );
    expect(conflict, contains('تعارض'));

    // إيقاف الصنف بنسخة قديمة (قبل تعديل الاسم/الكود) ما يرجّعش
    // الاسم والكود القدام، بس يوقف الصنف.
    expect(await c.setProductActive(product, false), isNull);
    final stopped = c.productById(product.id)!;
    expect(stopped.active, isFalse);
    expect(stopped.name, 'مياه كبيرة');
    expect(stopped.code, 'W-100');
    // إعادة التفعيل بنفس النسخة القديمة برضه تحافظ على التعديل.
    expect(await c.setProductActive(product, true), isNull);
    expect(c.productById(product.id)!.active, isTrue);
    expect(c.productById(product.id)!.name, 'مياه كبيرة');

    // صنف اتمسح بعد فتح شاشة التعديل: الحفظ يترفض بوضوح وما
    // يرجّعش وحداته محليًا.
    final gone = c.products.last;
    c.products = c.products.where((p) => p.id != gone.id).toList();
    c.productUnits =
        c.productUnits.where((u) => u.productId != gone.id).toList();
    final goneErr = await c.updateProductDetails(
      product: gone,
      name: gone.name,
      code: gone.code ?? 'X-1',
      baseUnit: 'قطعة',
      active: true,
      piecePricePiasters: 100,
      dozenActive: false,
      cartonActive: false,
    );
    expect(goneErr, contains('مش موجود'));
    expect(c.productUnits.where((u) => u.productId == gone.id), isEmpty);

    // إضافة منتج باسم فاضي أو سعر سالب تترفض عند الحفظ نفسه.
    expect(await c.addProduct('  ', 'قطعة', 100), contains('اسم المنتج'));
    expect(await c.addProduct('جديد', 'قطعة', -5), contains('سالب'));
  });
}
