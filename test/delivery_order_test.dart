import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/constants/app_constants.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/catalog.dart';
import 'package:ohda/data/models/orders.dart';
import 'package:ohda/features/orders/create_delivery_screen.dart';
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
        home: const CreateDeliveryScreen(),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppController> demo(Role role) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(role);
    return c;
  }

  group('سعر بند التوصيل الخاص بالطلب', () {
    test('RPC التوصيل يحمل السعر الخاص، وRPC البيع لا يحمل أي سعر', () {
      const custom = OrderItem(
        productId: 'p1',
        productUnitId: 'u1',
        productName: 'صنف',
        unitName: 'قطعة',
        quantity: 2,
        unitPricePiasters: 10000,
        baseUnitPricePiasters: 12000,
        customUnitPricePiasters: 10000,
      );
      expect(custom.toDeliveryRpcJson(), {
        'product_id': 'p1',
        'unit_id': 'u1',
        'quantity_units': 2,
        'order_unit_price_piasters': 10000,
      });
      expect(custom.toRpcJson().keys,
          isNot(contains('order_unit_price_piasters')));
      expect(custom.toRpcJson().keys, isNot(contains('unit_price_piasters')));

      const plain = OrderItem(
        productId: 'p1',
        productUnitId: 'u1',
        unitName: 'قطعة',
        quantity: 1,
        unitPricePiasters: 12000,
        baseUnitPricePiasters: 12000,
      );
      expect(plain.toDeliveryRpcJson().keys,
          isNot(contains('order_unit_price_piasters')));

      // حمولة الطابور الأوفلاين: roundtrip يحفظ السعر الخاص والأساسي.
      final restored = OrderItem.fromJson(custom.toJson());
      expect(restored.customUnitPricePiasters, 10000);
      expect(restored.baseUnitPricePiasters, 12000);
      expect(restored.isPriceOverridden, isTrue);

      // صف السيرفر: price_overridden + لقطة الأساسي.
      final fromServer = OrderItem.fromJson(const {
        'product_id': 'p1',
        'unit_id': 'u1',
        'unit_name': 'قطعة',
        'quantity_units': 2,
        'base_quantity_pieces': 2,
        'unit_price_piasters': 10000,
        'base_unit_price_piasters': 12000,
        'price_overridden': true,
      });
      expect(fromServer.customUnitPricePiasters, 10000);
      expect(fromServer.baseUnitPricePiasters, 12000);
      expect(fromServer.lineTotalPiasters, 20000);
    });

    test('إنشاء توصيل بسعر خاص لا يغيّر الأساسي، والتحقق يرفض الغلط', () async {
      final manager = await demo(Role.supplier);
      final customer = manager.customerById('c1')!;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u1',
        productName: 'مياه معدنية ٦٠٠ مل',
        unitName: 'كرتونة',
        quantity: 2,
        piecesPerUnit: 24,
        unitPricePiasters: 8000,
        baseUnitPricePiasters: 9500,
        customUnitPricePiasters: 8000,
      );
      expect(
          await manager.createDeliveryOrder(
              customer: customer, repId: 'demo-rep', items: [item]),
          isNull);
      final order = manager.deliveryOrders.first;
      expect(order.totalPiasters, 16000);
      expect(order.items.single.customUnitPricePiasters, 8000);
      expect(order.items.single.baseUnitPricePiasters, 9500);
      expect(manager.productUnits.firstWhere((u) => u.id == 'u1').pricePiasters,
          9500);

      // سعر خاص لا يساوي سعر البند / فوق السقف / مكرر: يترفض محليًا
      // قبل الطابور بنفس حدود السيرفر.
      expect(
          await manager.createDeliveryOrder(
              customer: customer,
              repId: 'demo-rep',
              items: [item.copyWith(customUnitPricePiasters: 7000)]),
          isNotNull);
      expect(
          await manager.createDeliveryOrder(
              customer: customer,
              repId: 'demo-rep',
              items: [
                item.copyWith(
                    unitPricePiasters: maxDeliveryUnitPricePiasters + 1,
                    customUnitPricePiasters: maxDeliveryUnitPricePiasters + 1)
              ]),
          isNotNull);
      expect(
          await manager.createDeliveryOrder(
              customer: customer, repId: 'demo-rep', items: [item, item]),
          isNotNull);

      final rep = await demo(Role.rep);
      expect(
          await rep.createDeliveryOrder(
              customer: rep.customerById('c1')!,
              repId: 'demo-rep',
              items: [item]),
          isNotNull);
    });

    test('توصيل ببند قديم: سعر اتغيّر أو صنف موقوف ما يتسجلش', () async {
      final manager = await demo(Role.supplier);
      final customer = manager.customerById('c1')!;
      const plain = OrderItem(
        productId: 'p1',
        productUnitId: 'u1',
        productName: 'مياه معدنية ٦٠٠ مل',
        unitName: 'كرتونة',
        quantity: 1,
        piecesPerUnit: 24,
        unitPricePiasters: 9500,
        baseUnitPricePiasters: 9500,
      );
      final before = manager.deliveryOrders.length;
      // الأساسي اتغيّر بعد اختيار البند وبلا سعر خاص: السيرفر
      // هيسعّر بالجديد، فالتسجيل المحلي بالقديم إجماليه غلط.
      manager.productUnits = manager.productUnits
          .map((u) => u.id == 'u1'
              ? ProductUnit(
                  id: u.id,
                  productId: u.productId,
                  unitName: u.unitName,
                  piecesPerUnit: u.piecesPerUnit,
                  pricePiasters: 9900)
              : u)
          .toList();
      expect(
          await manager.createDeliveryOrder(
              customer: customer, repId: 'demo-rep', items: [plain]),
          isNotNull);
      // السعر الخاص بالطلب يثبت كما هو رغم تغيّر الأساسي.
      expect(
          await manager.createDeliveryOrder(
              customer: customer,
              repId: 'demo-rep',
              items: [
                plain.copyWith(
                    unitPricePiasters: 8000, customUnitPricePiasters: 8000)
              ]),
          isNull);
      // صنف اتوقف بعد فتح الشاشة ما يتعملوش توصيل.
      manager.products = manager.products
          .map((p) => p.id == 'p1'
              ? Product(
                  id: p.id,
                  name: p.name,
                  unit: p.unit,
                  code: p.code,
                  category: p.category,
                  barcode: p.barcode,
                  baseUnit: p.baseUnit,
                  salePricePiasters: p.salePricePiasters,
                  active: false)
              : p)
          .toList();
      expect(
          await manager.createDeliveryOrder(
              customer: customer,
              repId: 'demo-rep',
              items: [
                plain.copyWith(
                    unitPricePiasters: 9900, baseUnitPricePiasters: 9900)
              ]),
          isNotNull);
      expect(manager.deliveryOrders.length, before + 1);
    });
  });

  testWidgets('شاشة التوصيل: صف عميل/مندوب، فلاتر احتياطية، بحث، سعر واحد',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await demo(Role.supplier);
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    // العميل والمندوب المسؤول في صف أفقي واحد.
    final customerTop =
        tester.getTopLeft(find.byKey(const ValueKey('delivery-customer')));
    final repTop =
        tester.getTopLeft(find.byKey(const ValueKey('delivery-rep-null')));
    expect((customerTop.dy - repTop.dy).abs(), lessThan(1));
    expect(repTop.dx, isNot(customerTop.dx));

    // مفيش تصنيفات حقيقية في الديمو: الفلاتر الاحتياطية تظهر.
    for (final label in ['الكل', 'مخمرية', 'بخور', 'شاور', 'فريدا']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    // كرت أول صنف: سعر واحد واضح، والوحدات بلا أسعار مكررة.
    expect(find.text('95 ج / كرتونة'), findsOneWidget);
    expect(find.text('P-001 • كرتونة'), findsOneWidget);
    expect(find.textContaining('50 ج'), findsNothing);
    expect(find.text('متابعة الطلب'), findsOneWidget);
    expect(find.text('لسه مفيش أصناف'), findsOneWidget);

    // فلتر احتياطي بلا مطابقة، ثم مسح.
    await tester.tap(find.byKey(const ValueKey('delivery-filter-بخور')));
    await tester.pumpAndSettle();
    expect(find.text('مفيش صنف مطابق'), findsOneWidget);
    await tester.tap(find.text('مسح البحث والفلتر'));
    await tester.pumpAndSettle();
    expect(find.text('مياه معدنية ٦٠٠ مل'), findsOneWidget);

    // بحث سريع بالاسم.
    await tester.enterText(
        find.byKey(const ValueKey('delivery-search')), 'شيبس');
    await tester.pumpAndSettle();
    expect(find.text('شيبس ملح'), findsOneWidget);
    expect(find.text('مياه معدنية ٦٠٠ مل'), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('delivery-search')), '');
    await tester.pumpAndSettle();
  });

  testWidgets('تصنيفات حقيقية تحل محل الاحتياطية، وقلم السعر للطلب بس',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await demo(Role.supplier);
    c.products = [
      for (final p in c.products)
        p.id == 'p1' ? p.copyWith(category: 'مشروبات') : p,
    ];
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    expect(find.text('مشروبات'), findsOneWidget);
    expect(find.text('فريدا'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('delivery-filter-مشروبات')));
    await tester.pumpAndSettle();
    expect(find.text('مياه معدنية ٦٠٠ مل'), findsOneWidget);
    expect(find.text('شيبس ملح'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('delivery-filter-all')));
    await tester.pumpAndSettle();

    // كمية ثم تعديل سعر الطلب الحالي فقط.
    await tester.tap(find.byIcon(Icons.add).first);
    await tester.pumpAndSettle();
    expect(find.text('1 صنف'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('delivery-price-edit-p1-u1')));
    await tester.pumpAndSettle();
    expect(find.textContaining('مش هيغيّر سعر المنتج الأساسي'), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('delivery-price-field')), '80');
    await tester.pumpAndSettle();
    await tester.tap(find.text('حفظ'));
    await tester.pumpAndSettle();
    expect(find.text('80 ج / كرتونة'), findsOneWidget);
    expect(find.text('سعر خاص بالطلب'), findsOneWidget);
    expect(find.text('95 ج / كرتونة'), findsNothing);
    expect(c.productUnits.firstWhere((u) => u.id == 'u1').pricePiasters, 9500);

    // اختيار عميل مسند يقفل المندوب عليه، ثم متابعة وتأكيد.
    await tester.tap(find.byKey(const ValueKey('delivery-customer')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('سوبر ماركت السلام').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delivery-rep-demo-rep')), findsOneWidget);
    await tester.tap(find.text('متابعة الطلب'));
    await tester.pumpAndSettle();
    expect(find.text('مراجعة طلب التوصيل'), findsOneWidget);
    expect(find.textContaining('سعر خاص بالطلب'), findsWidgets);
    await tester.tap(find.text('تأكيد إنشاء الطلب'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));

    final order = c.deliveryOrders.first;
    expect(order.customerId, 'c1');
    expect(order.repId, 'demo-rep');
    expect(order.totalPiasters, 8000);
    expect(order.items.single.customUnitPricePiasters, 8000);
    expect(order.items.single.baseUnitPricePiasters, 9500);
    expect(c.productUnits.firstWhere((u) => u.id == 'u1').pricePiasters, 9500);
  });

  test('cancelling a not-yet-synced delivery/load drops its create op',
      () async {
    final c = await demo(Role.supplier);
    // توصيل اتعمل أوفلاين ولسه عملية إنشائه في الطابور: إلغاؤه
    // المباشر على السيرفر بيحدّث صفر صف، وبعدين الإنشاء يتزامن
    // فيرجع الطلب حي للمندوب رغم إن المدير لغاه.
    final delivery = c.deliveryOrders.firstWhere((d) => d.isOpen);
    c.deliveryOrders = c.deliveryOrders
        .map((d) => d.id == delivery.id
            ? d.copyWith(pendingSync: true, clientOpId: 'op-delivery-1')
            : d)
        .toList();
    c.sync.enqueueNow(
        type: SyncOpTypes.deliveryCreate,
        clientOpId: 'op-delivery-1',
        payload: const {});
    // وتحميل عهدة اتصرف أوفلاين ولسه عملية إنشائه في الطابور.
    final load = c.loads.firstWhere((l) => l.status == LoadStatus.pending);
    c.sync.enqueueNow(
        type: SyncOpTypes.custody, clientOpId: load.id, payload: const {});
    c.demoMode = false;

    expect(await c.cancelDeliveryOrder(delivery), isNull);
    final cancelledDelivery =
        c.deliveryOrders.firstWhere((d) => d.id == delivery.id);
    expect(cancelledDelivery.isCancelled, isTrue);
    expect(cancelledDelivery.pendingSync, isFalse);
    expect(c.sync.isPending('op-delivery-1'), isFalse,
        reason: 'عملية إنشاء التوصيل الملغي ما تتزامنش وترجّعه حي');

    expect(await c.cancelLoad(load), isNull);
    expect(c.loads.firstWhere((l) => l.id == load.id).status,
        LoadStatus.cancelled);
    expect(c.sync.isPending(load.id), isFalse,
        reason: 'عملية صرف العهدة الملغية ما تتزامنش وترجّع التحميل');
    c.dispose();
  });

  test('cancel load after issue synced but before reload waits', () async {
    final c = await demo(Role.supplier);
    // صرف العهدة اتزامن وخرج من الطابور، بس التحديث اللي بيبدّل
    // المعرّف المحلي بمعرّف السيرفر لسه ما وصلش: الإلغاء المباشر
    // بالمعرّف المحلي بيحدّث صفر صف وينجح شكليًا، والتحميل يفضل
    // حي على السيرفر والمندوب يقدر يأكّد استلامه رغم إلغائه.
    final load = c.loads.firstWhere((l) => l.status == LoadStatus.pending);
    final local = LoadOrder(
      id: load.id,
      repId: load.repId,
      status: load.status,
      items: load.items,
      note: load.note,
      createdAt: load.createdAt,
      clientOpId: load.id,
    );
    c.loads = c.loads.map((l) => l.id == load.id ? local : l).toList();
    c.demoMode = false;

    final err = await c.cancelLoad(local);
    expect(err, contains('لسه ما اتزامنش'));
    expect(c.loads.firstWhere((l) => l.id == load.id).status,
        LoadStatus.pending);
    c.dispose();
  });

  testWidgets('responsive: موبايل صغير وتابلت بلا overflow', (tester) async {
    addTearDown(tester.view.reset);
    final c = await demo(Role.supplier);
    for (final size in [const Size(320, 640), const Size(1024, 768)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(wrap(c));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$size');
      expect(find.text('متابعة الطلب'), findsOneWidget);
    }
  });
}
