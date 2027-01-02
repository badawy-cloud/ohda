import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/constants/app_constants.dart';
import 'package:ohda/data/models/operations.dart';
import 'package:ohda/data/models/orders.dart';
import 'package:ohda/data/repositories/ohda_repository.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('وقت السيرفر UTC يتعرض بتوقيت الجهاز مش متأخر ساعتين', () {
    // السيرفر بيبعت timestamptz بـ +00:00؛ من غير toLocal كانت
    // الشاشات بتعرض حقول UTC نفسها (متأخرة عن القاهرة ساعتين،
    // وبعد نص الليل بتاريخ امبارح) رغم إن الإجماليات صح.
    const raw = '2026-12-31T22:30:00+00:00';
    final m =
        Movement.fromJson({'id': 'm1', 'rep_id': 'r1', 'created_at': raw});
    final local = DateTime.parse(raw).toLocal();
    expect(m.createdAt.isUtc, isFalse);
    expect(m.createdAt, local);
    expect(m.createdAt.toUtc(), DateTime.parse(raw));
    expect(fmtTime(m.createdAt), fmtTime(local));
    expect(fmtDate(m.createdAt), fmtDate(local));
    // رايح جاي من الكاش المحلي: نفس اللحظة ونفس العرض.
    final back = Movement.fromJson(m.toJson());
    expect(back.createdAt, m.createdAt);
  });

  test('تنسيق الكميات', () {
    expect(fmtQty(12), '12');
    expect(fmtQty(12.5), '12.5');
    expect(fmtQty(0), '0');
  });

  test('الوضع التجريبي: الرصيد والبيع ومنع البيع فوق المتاح', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    // بالقطعة: مياه 960 - بيع 288 = 672 (التحميل المعلّق لا يُحسب)
    expect(c.balance('demo-rep', 'p1'), 672);
    // عصير 300 - 96 = 204
    expect(c.balance('demo-rep', 'p2'), 204);

    final water = c.productById('p1')!;
    final err = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.sale,
      quantity: 100,
    );
    expect(err, isNotNull); // البيع من طلب العميل، لا حركة مباشرة
    expect(c.balance('demo-rep', 'p1'), 672);

    final ok = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.damaged,
      quantity: 8,
    );
    expect(ok, isNull);
    expect(c.balance('demo-rep', 'p1'), 664);
  });

  test('تسوية النقصان تنقص الرصيد وما تنزلش تحت الصفر', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.supplier);
    final water = c.productById('p1')!;
    expect(c.balance('demo-rep', 'p1'), 672);
    final ok = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.adjustment,
      quantity: -12,
    );
    expect(ok, isNull);
    expect(c.balance('demo-rep', 'p1'), 660);
    final tooMuch = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.adjustment,
      quantity: -9999,
    );
    expect(tooMuch, isNotNull);
    expect(c.balance('demo-rep', 'p1'), 660);
    final zero = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.adjustment,
      quantity: 0,
    );
    expect(zero, isNotNull);
  });

  test('حركة على مندوب مش نشط أو عربية غيره تترفض محليًا زي السيرفر',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.supplier);
    final water = c.productById('p1')!;
    // مستهدف مش مندوب نشط (المدير نفسه أو حد متشال): السيرفر
    // بيرفض rep_not_active فما تتطبقش محليًا أصلًا.
    expect(
        await c.recordMovement(
          repId: 'demo-supplier',
          product: water,
          type: MovementType.adjustment,
          quantity: 5,
        ),
        isNotNull);
    expect(
        await c.recordMovement(
          repId: 'gone-rep',
          product: water,
          type: MovementType.damaged,
          quantity: 1,
        ),
        isNotNull);
    expect(c.balance('demo-rep', 'p1'), 672);
    // والمدير يقدر يسوّي عربية مندوب نشط فعلًا.
    expect(
        await c.recordMovement(
          repId: 'demo-rep',
          product: water,
          type: MovementType.adjustment,
          quantity: 5,
        ),
        isNull);
    expect(c.balance('demo-rep', 'p1'), 677);
  });

  test('حركة المرتجع: سعر حالي وحد البيع وكمية معقولة', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final water = c.productById('p1')!;
    // بيع p1 للمندوب 288: مرتجع أكبر منه يترفض محليًا زي السيرفر.
    final tooMuch = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.customerReturn,
      quantity: 289,
    );
    expect(tooMuch, isNotNull);
    expect(c.balance('demo-rep', 'p1'), 672);
    // نسخة شاشة قديمة بسعر مختلف: الحركة تتسجل بسعر المنتج الحالي.
    final stale = water.copyWith(salePricePiasters: 1);
    final ok = await c.recordMovement(
      repId: 'demo-rep',
      product: stale,
      type: MovementType.customerReturn,
      quantity: 10,
    );
    expect(ok, isNull);
    expect(c.movements.first.unitPricePiasters, water.salePricePiasters);
    expect(c.balance('demo-rep', 'p1'), 682);
    // منتج اتمسح بعد فتح الشاشة ما يتسجلش عليه حركة.
    final gone = Product(id: 'gone', name: water.name, unit: water.unit);
    expect(
        await c.recordMovement(
          repId: 'demo-rep',
          product: gone,
          type: MovementType.damaged,
          quantity: 1,
        ),
        isNotNull);
    // كمية لا نهائية تترفض من غير ما تكسر round().
    expect(
        await c.recordMovement(
          repId: 'demo-rep',
          product: water,
          type: MovementType.damaged,
          quantity: double.infinity,
        ),
        isNotNull);
    expect(c.balance('demo-rep', 'p1'), 682);
  });

  test('تأكيد التحميل المعلّق يضيفه للعهدة', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final pending = c.pendingLoadsFor('demo-rep');
    expect(pending.length, 1);
    expect(c.balance('demo-rep', 'p5'), 0);
    await c.confirmLoad(pending.first);
    expect(c.balance('demo-rep', 'p5'), 360);
    expect(c.balance('demo-rep', 'p1'), 912);
    // تأكيد تاني بنفس النسخة القديمة ما يزوّدش العهدة مرة تانية.
    expect(await c.confirmLoad(pending.first), isNull);
    expect(c.balance('demo-rep', 'p5'), 360);
  });

  test('التحميل الملغي أو بتاع مندوب تاني ما يتأكدش', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final pending = c.pendingLoadsFor('demo-rep').first;
    // المدير لغاه بعد ما الشاشة اتفتحت: النسخة القديمة لسه pending.
    c.loads = c.loads
        .map((l) =>
            l.id == pending.id ? l.copyWith(status: LoadStatus.cancelled) : l)
        .toList();
    expect(await c.confirmLoad(pending), isNotNull);
    expect(c.loads.firstWhere((l) => l.id == pending.id).status,
        LoadStatus.cancelled);
    expect(c.balance('demo-rep', 'p5'), 0);
    // تحميل مندوب تاني ما يتأكدش من حسابي.
    final other = LoadOrder(
      id: 'other-load',
      repId: 'demo-rep-2',
      status: LoadStatus.pending,
      items: pending.items,
      createdAt: DateTime.now(),
    );
    c.loads = [...c.loads, other];
    expect(await c.confirmLoad(other), isNotNull);
    expect(c.loads.firstWhere((l) => l.id == 'other-load').status,
        LoadStatus.pending);
  });

  test('التحميل المؤكد ما يتلغيش بنسخة قديمة والملغي إلغاؤه نجاح', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final pending = c.pendingLoadsFor('demo-rep').first;
    await c.confirmLoad(pending);
    expect(c.balance('demo-rep', 'p5'), 360);
    // شاشة المدير لسه شايفة النسخة المعلّقة ودوست إلغاء.
    expect(await c.cancelLoad(pending), isNotNull);
    expect(c.loads.firstWhere((l) => l.id == pending.id).status,
        LoadStatus.confirmed);
    expect(c.balance('demo-rep', 'p5'), 360);
    // الملغي أصلًا: إلغاؤه تاني نجاح من غير تغيير.
    c.loads = c.loads
        .map((l) =>
            l.id == pending.id ? l.copyWith(status: LoadStatus.cancelled) : l)
        .toList();
    expect(await c.cancelLoad(pending), isNull);
  });

  test('إلغاء حركة بحركة عكسية يرجّع الرصيد', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final sale = c.movements.firstWhere((m) => m.id == 'm1');
    await c.reverseMovement(sale, null);
    expect(c.balance('demo-rep', 'p1'), 960);
    expect(c.isReversed(sale), isTrue);
  });

  test('الحركة الملغاة ما تدخلش إجماليات اليوم والتقفيل', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final before = c.dayTotals('demo-rep', cairoNow());
    final sale = c.movements.firstWhere((m) => m.id == 'm1');
    await c.reverseMovement(sale, null);
    final after = c.dayTotals('demo-rep', cairoNow());
    // بيع m1: 288 قطعة كاش × 500 قرش — يتشال من المباع والكاش والتقفيل.
    expect(after['sold'], (before['sold'] as num) - 288);
    expect(
        after['cash_piasters'], (before['cash_piasters'] as num) - 288 * 500);
    expect(after['closing_cash_piasters'],
        (before['closing_cash_piasters'] as num) - 288 * 500);
  });

  test('حركة عكسية اترفضت في المزامنة ما تلغيش الأصلية من الإجماليات',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final before = c.dayTotals('demo-rep', cairoNow());
    final sale = c.movements.firstWhere((m) => m.id == 'm1');
    await c.reverseMovement(sale, null);
    expect(c.isReversed(sale), isTrue);
    // السيرفر رفض الإلغاء نفسه: الحركة العكسية تتعلم مرفوضة،
    // والبيع الأصلي يرجع محسوبًا في كاش التقفيل زي ما هو عند
    // السيرفر، بدل ما يفضل ملغيًا محليًا بس.
    c.movements = c.movements
        .map((m) => m.type == MovementType.reversal && m.reversesId == 'm1'
            ? Movement(
                id: m.id,
                repId: m.repId,
                productId: m.productId,
                type: m.type,
                quantity: m.quantity,
                note: '[اترفضت: اليوم اتقفل]',
                reversesId: m.reversesId,
                clientOpId: m.clientOpId,
                createdAt: m.createdAt,
              )
            : m)
        .toList();
    expect(c.isReversed(sale), isFalse);
    final after = c.dayTotals('demo-rep', cairoNow());
    expect(after['sold'], before['sold']);
    expect(after['cash_piasters'], before['cash_piasters']);
    expect(after['closing_cash_piasters'], before['closing_cash_piasters']);
  });

  test('إلغاء الحركة يرفض النسخة القديمة والحالات الممنوعة محليًا', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    Movement mv(String id, MovementType type,
            {String repId = 'demo-rep',
            int quantity = 10,
            String? orderId,
            bool pendingSync = false}) =>
        Movement(
            id: id,
            repId: repId,
            productId: 'p1',
            type: type,
            quantity: quantity,
            orderId: orderId,
            pendingSync: pendingSync,
            createdAt: DateTime.now());
    final extra = [
      mv('x-reversal', MovementType.reversal),
      mv('x-order', MovementType.sale, orderId: 'o1'),
      mv('x-pending', MovementType.sale, pendingSync: true),
      mv('x-adjustment', MovementType.adjustment),
      mv('x-other', MovementType.sale, repId: 'demo-rep2'),
      // مرتجع عميل اتباع بعده: إلغاؤه دلوقتي يخلي الرصيد بالسالب.
      mv('x-return', MovementType.customerReturn, quantity: 100000),
      mv('x-big-sale', MovementType.sale, quantity: 100500),
    ];
    c.movements = [...extra, ...c.movements];
    final before = c.movements.length;
    for (final m in extra.where((m) => m.id != 'x-big-sale')) {
      expect(await c.reverseMovement(m, null), isNotNull, reason: m.id);
    }
    // حركة مش موجودة في القائمة الحالية (اتمسحت/اتصفّرت بعد فتح الشاشة).
    expect(await c.reverseMovement(mv('x-gone', MovementType.sale), null),
        isNotNull);
    expect(c.movements.length, before);
    // يوم الحركة مقفول بتقفيل مبعوت: الإلغاء مرفوض لحد إرجاع المدير.
    final sale = c.movements.firstWhere((m) => m.id == 'm1');
    c.closings = [
      DayClosing(
          id: 'cl1',
          repId: 'demo-rep',
          date: sale.createdAt,
          status: ClosingStatus.submitted,
          totals: const {}),
      ...c.closings,
    ];
    expect(await c.reverseMovement(sale, null), isNotNull);
    expect(c.isReversed(sale), isFalse);
  });

  test('السوبر أدمن التجريبي يرقّي وينزّل ويوقف', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(null);
    expect(c.isSuperAdmin, isTrue);
    await c.adminPromote('demo-rep', 'demo-biz');
    expect(c.members.firstWhere((m) => m.userId == 'demo-rep').role,
        Role.supplier);
    await c.adminDemote('demo-rep', 'demo-biz');
    expect(c.members.firstWhere((m) => m.userId == 'demo-rep').role, Role.rep);
    await c.adminSetMemberActive('demo-rep', 'demo-biz', false);
    expect(c.members.firstWhere((m) => m.userId == 'demo-rep').active, isFalse);
    expect(c.auditEntries.length, 3);
  });

  test('رصيد نهاية اليوم للسجل اليومي', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final endToday = DateTime.now().add(const Duration(hours: 1));
    expect(c.balanceAt('demo-rep', 'p1', endToday), 672);
    // حركة اترفضت في المزامنة أثرها ما يتحسبش في باقي آخر اليوم،
    // زي الرصيد الحي بالظبط، وما ينفعش تتلغي بحركة عكسية.
    c.movements = [
      ...c.movements,
      Movement(
        id: 'rejected-return',
        repId: 'demo-rep',
        productId: 'p1',
        type: MovementType.customerReturn,
        quantity: 10,
        note: '[اترفضت: اليوم اتقفل]',
        createdAt: DateTime.now(),
      ),
    ];
    expect(c.balanceAt('demo-rep', 'p1', endToday), 672);
    expect(await c.reverseMovement(c.movements.last, null), isNotNull);
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    expect(c.balanceAt('demo-rep', 'p1', yesterday), 0);
  });

  test('بيع أوفلاين معلّق: مرتجع العميل يمشي وباقي آخر اليوم يخصمه',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    // p4 محمّلة 20 للمندوب وما اتباعتش قبل كده بحركة.
    expect(c.balanceAt('demo-rep', 'p4', DateTime.now()), 20);
    c.orders = [
      CustomerOrder(
        id: 'pending-order-1',
        customerId: 'c1',
        repId: 'demo-rep',
        items: const [
          OrderItem(
              productId: 'p4',
              unitName: 'قطعة',
              quantity: 10,
              unitPricePiasters: 1000),
        ],
        totalPiasters: 10000,
        paidPiasters: 10000,
        paymentType: 'cash',
        createdAt: DateTime.now(),
        pendingSync: true,
      ),
      ...c.orders,
    ];
    // البيع المعلّق مالوش حركة بيع لسه، بس القطع خرجت من العربية.
    expect(c.balanceAt('demo-rep', 'p4', DateTime.now()), 10);
    // ومرتجع جزء منه ما يترفضش بحجة إنه ما اتباعش.
    final ok = await c.recordMovement(
      repId: 'demo-rep',
      product: c.productById('p4')!,
      type: MovementType.customerReturn,
      quantity: 4,
    );
    expect(ok, isNull);
    expect(c.balanceAt('demo-rep', 'p4', DateTime.now()), 14);
    // والمرتجع فوق اللي اتباع معلّقًا (10 − 4) لسه مرفوض.
    final err = await c.recordMovement(
      repId: 'demo-rep',
      product: c.productById('p4')!,
      type: MovementType.customerReturn,
      quantity: 7,
    );
    expect(err, isNotNull);
  });

  test('تعديل/إلغاء معلّق لطلب متزامن ما يخصمش البيع مرتين', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    // p4 محمّلة 20؛ طلب اتزامن وباع 10 بحركة بيع على السيرفر.
    c.movements = [
      Movement(
        id: 'synced-sale-1',
        repId: 'demo-rep',
        productId: 'p4',
        type: MovementType.sale,
        quantity: 10,
        orderId: 'synced-order-1',
        createdAt: DateTime.now(),
      ),
      ...c.movements,
    ];
    CustomerOrder pendingOrder(int qty, {String status = 'completed'}) =>
        CustomerOrder(
          id: 'synced-order-1',
          customerId: 'c1',
          repId: 'demo-rep',
          items: [
            OrderItem(
                productId: 'p4',
                unitName: 'قطعة',
                quantity: qty,
                unitPricePiasters: 1000),
          ],
          totalPiasters: qty * 1000,
          paidPiasters: qty * 1000,
          paymentType: 'cash',
          status: status,
          createdAt: DateTime.now(),
          pendingSync: true,
        );
    // تعديل معلّق قلّل الكمية من 10 لـ6: المتاح 14 مش 4
    // (الحركة خصمت 10، والتعديل بيرجّع 4 لحد ما يتزامن).
    c.orders = [pendingOrder(6), ...c.orders];
    expect(c.availablePieces('demo-rep', 'p4'), 14);
    expect(c.availablePiecesMap('demo-rep')['p4'], 14);
    expect(c.balanceAt('demo-rep', 'p4', DateTime.now()), 14);
    // تعديل معلّق زوّدها لـ12: المتاح 8 (الزيادة بس محجوزة).
    c.orders = [pendingOrder(12), ...c.orders.skip(1)];
    expect(c.availablePieces('demo-rep', 'p4'), 8);
    expect(c.balanceAt('demo-rep', 'p4', DateTime.now()), 8);
    // إلغاء معلّق: القطع رجعت للعربية محليًا على طول.
    c.orders = [pendingOrder(12, status: 'cancelled'), ...c.orders.skip(1)];
    expect(c.availablePieces('demo-rep', 'p4'), 20);
    expect(c.balanceAt('demo-rep', 'p4', DateTime.now()), 20);
  });

  test('صنف موقوف لسه في العربية يفضل في العهدة وينفع يرجع', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    expect(c.balance('demo-rep', 'p1'), 672);
    // المدير وقف الصنف وهو لسه في عربية المندوب: الإيقاف يمنع
    // البيع بس، العهدة ما تختفيش من الأرصدة والتقفيل.
    c.products = c.products
        .map((p) => p.id == 'p1' ? p.copyWith(active: false) : p)
        .toList();
    expect(c.activeProducts.any((p) => p.id == 'p1'), isFalse);
    final balances = c.balancesFor('demo-rep');
    expect(balances.entries.firstWhere((e) => e.key.id == 'p1').value, 672);
    expect(c.dayTotals('demo-rep', cairoNow())['remaining'],
        balances.values.fold(0, (s, v) => s + v));
    // ومرتجع للمورد عليه يشتغل عشان العهدة تتصفّى.
    final err = await c.recordMovement(
      repId: 'demo-rep',
      product: c.productById('p1')!,
      type: MovementType.supplierReturn,
      quantity: 672,
    );
    expect(err, isNull);
    expect(c.balance('demo-rep', 'p1'), 0);
    expect(c.balancesFor('demo-rep').keys.any((p) => p.id == 'p1'), isFalse);
  });

  test('فواتير اليوم: إضافة واعتماد ورفض وإلغاء', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    // المدير يعمل فاتورة المحل ويسندها للمندوب؛ الإلغاء له بس.
    await c.enterDemoForTest(Role.supplier);
    final today = cairoNow();
    expect(c.invoicesForDay('demo-rep', today).length, 2);
    final err = await c.submitInvoice(
      repId: 'demo-rep',
      date: today,
      shopName: 'محل جديد',
      totalPiasters: 100,
      paidPiasters: 150,
    );
    expect(err, isNotNull);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    await c.submitInvoice(
      repId: 'demo-rep',
      date: today,
      shopName: customer.name,
      customerId: customer.id,
      manualItems: const [
        {
          'description': 'بند يدوي',
          'quantity': 1,
          'unit_price_piasters': 300,
          'line_total_piasters': 300
        },
      ],
      invoiceNumber: '55',
      totalPiasters: 300,
    );
    final list = c.invoicesForDay('demo-rep', today);
    expect(list.length, 3);
    expect(list.first.isUnsettled, isTrue);
    await c.settleInvoice(list.first, 100, 'cash');
    expect(c.invoices.first.remainingPiasters, 200);
    await c.reviewInvoice(list.first, true, null);
    expect(c.invoices.first.status, InvoiceStatus.approved);
    final rejectErr = await c.reviewInvoice(list.first, false, null);
    expect(rejectErr, isNotNull);
    // المعتمدة ما تترفضش بعد اعتمادها، والمسوّاة ما تتلغيش
    // بالنسخة القديمة اللي مع الشاشة (دينها اتسجل خلاص).
    expect(await c.reviewInvoice(list.first, false, 'سبب'), isNotNull);
    expect(c.invoices.first.status, InvoiceStatus.approved);
    expect(await c.cancelInvoice(list.first, 'غلط في الإدخال'), isNotNull);
    expect(c.invoicesForDay('demo-rep', today).length, 3);
    // إلغاء فاتورة لسه ما اتسوتش شغال، وتكراره ما يعملش حاجة.
    final unsettled =
        c.invoicesForDay('demo-rep', today).firstWhere((i) => i.id == 'inv2');
    expect(await c.cancelInvoice(unsettled, 'غلط في الإدخال'), isNull);
    expect(await c.cancelInvoice(unsettled, 'غلط في الإدخال'), isNull);
    expect(c.invoicesForDay('demo-rep', today).length, 2);
    // الملغاة ما تتعتمدش بعد إلغائها.
    expect(await c.reviewInvoice(unsettled, true, null), isNotNull);
  });

  test('إقفال اليومية يجمع أرقام النهارده', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final totals = c.dayTotals('demo-rep', cairoNow());
    // حركات قديمة + طلب ميداني، بلا ازدواج؛ فلوس قروش
    expect(totals['sold'], 288 + 96 + 240 + 120);
    expect(totals['cash_piasters'], 288 * 500 + 240 * 800 + 47500);
    expect(totals['credit_piasters'], 96 * 2200);
    expect(totals['expenses_piasters'], 25000);
    expect(totals['closing_cash_piasters'],
        (totals['cash_piasters'] as int) - 25000);
  });

  test('مراجعة التقفيل والمصروف والتنبيه ما تتقلبش بالنسخة القديمة', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.supplier);
    // تقفيل: اعتماد ثم محاولة إرجاع بالنسخة القديمة تترفض،
    // وتكرار الاعتماد ما يعملش حاجة.
    final closing = DayClosing(
      id: 'cl-review',
      repId: 'demo-rep',
      date: DateTime.now(),
      status: ClosingStatus.submitted,
      totals: const {},
    );
    c.closings = [closing, ...c.closings];
    expect(await c.reviewClosing(closing, true, null), isNull);
    expect(await c.reviewClosing(closing, true, null), isNull);
    expect(await c.reviewClosing(closing, false, 'سبب'), isNotNull);
    expect(c.closings.first.status, ClosingStatus.approved);
    // مصروف: اعتماد ثم رفض بالنسخة القديمة يترفض.
    final expense = c.expenses.first;
    expect(await c.reviewExpense(expense, true), isNull);
    expect(await c.reviewExpense(expense, true), isNull);
    expect(await c.reviewExpense(expense, false), isNotNull);
    expect(c.expenses.first.status, 'approved');
    // تنبيه نقص: الحل نهائي، ما يرجعش مفتوح بالنسخة القديمة.
    final alert = c.stockAlerts.first;
    expect(await c.setStockAlertStatus(alert, 'resolved'), isNull);
    expect(await c.setStockAlertStatus(alert, 'resolved'), isNull);
    expect(await c.setStockAlertStatus(alert, 'open'), isNotNull);
    expect(c.stockAlerts.first.status, 'resolved');
  });

  test('زيارة ومصروف وتنبيه نقص ما يتسجلوش ببيانات قديمة أو غلط', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    // عميل مسند لمندوب تاني (c4) زيارته تترفض زي السيرفر.
    final other = c.customerById('c4')!;
    expect(await c.recordNoPurchase(customer: other, reason: 'المحل مقفول'),
        isNotNull);
    // وعميله هو بتتسجل عادي.
    final mine = c.customerById('c1')!;
    expect(await c.recordNoPurchase(customer: mine, reason: 'المحل مقفول'),
        isNull);
    // نوع مصروف مش معروف يترفض، والصح يعدّي.
    expect(await c.submitExpense(category: 'coffee', amountPiasters: 1000),
        isNotNull);
    expect(
        await c.submitExpense(category: 'fuel', amountPiasters: 1000), isNull);
    // كمية متبقية سالبة تترفض، وصنف مش موجود يترفض.
    final water = c.productById('p1')!;
    expect(await c.createStockAlert(product: water, quantityLeftPieces: -1),
        isNotNull);
    expect(
        await c.createStockAlert(
            product: const Product(id: 'gone', name: 'راح', unit: 'قطعة'),
            quantityLeftPieces: 0),
        isNotNull);
    // تنبيه المدير شافه (acknowledged) بيتحدّث مش بيتعمل واحد جديد.
    c.stockAlerts = [
      StockAlert(
          id: 'ack1',
          repId: 'demo-rep',
          productId: 'p1',
          productName: water.name,
          quantityLeftPieces: 5,
          status: 'acknowledged',
          createdAt: DateTime.now()),
      ...c.stockAlerts.where((a) => a.productId != 'p1'),
    ];
    expect(await c.createStockAlert(product: water, quantityLeftPieces: 2),
        isNull);
    final alerts = c.stockAlerts.where((a) => a.productId == 'p1').toList();
    expect(alerts.length, 1);
    expect(alerts.first.status, 'acknowledged');
    expect(alerts.first.quantityLeftPieces, 2);
  });

  test('تحديث تنبيه نقص معلّق ما يتكررش عند تحديث السيرفر', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final water = c.productById('p1')!;
    c.stockAlerts = [
      StockAlert(
          id: 'ack1',
          repId: 'demo-rep',
          productId: 'p1',
          productName: water.name,
          quantityLeftPieces: 5,
          status: 'acknowledged',
          createdAt: DateTime.now()),
      ...c.stockAlerts.where((a) => a.productId != 'p1'),
    ];
    expect(await c.createStockAlert(product: water, quantityLeftPieces: 2),
        isNull);
    // التحديث لسه في الطابور، والسيرفر لسه شايف الكمية القديمة:
    // التحديث من السيرفر ما يعملش تنبيه تاني بنفس المعرّف والكمية
    // القديمة جنب الجديد.
    c.stockAlerts = c.stockAlerts
        .map((a) => a.id == 'ack1' ? a.copyWith(pendingSync: true) : a)
        .toList();
    c.applySnapshotForTest(OhdaSnapshot(stockAlerts: [
      StockAlert(
          id: 'ack1',
          repId: 'demo-rep',
          productId: 'p1',
          productName: water.name,
          quantityLeftPieces: 5,
          status: 'acknowledged',
          createdAt: DateTime.now()),
    ]));
    final alerts = c.stockAlerts.where((a) => a.id == 'ack1').toList();
    expect(alerts.length, 1,
        reason: 'تنبيه واحد بس، مش نسخة قديمة ونسخة جديدة');
    expect(alerts.first.quantityLeftPieces, 2);
    // صف السيرفر بيحمل العملية في last_client_op_id مش client_op_id.
    final parsed = StockAlert.fromJson({
      'id': 's1',
      'rep_id': 'demo-rep',
      'product_id': 'p1',
      'last_client_op_id': 'op-9',
      'created_at': DateTime.now().toIso8601String(),
    });
    expect(parsed.clientOpId, 'op-9');
    c.dispose();
  });

  test('إعادة إرسال إقفال مرجّع معلّقة ما تتكررش عند تحديث السيرفر',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final today = cairoNow();
    // المدير رجّع إقفال النهارده، والمندوب أعاد إرساله أوفلاين:
    // المحلي المعلّق حلّ محل المرجّع، وعمليته لسه في الطابور.
    c.closings = [
      DayClosing(
          id: 'op-closing-2',
          repId: 'demo-rep',
          date: today,
          status: ClosingStatus.submitted,
          totals: const {},
          clientOpId: 'op-closing-2'),
    ];
    c.sync.enqueueNow(
        type: SyncOpTypes.closing,
        clientOpId: 'op-closing-2',
        payload: const {});
    // تحديث من السيرفر قبل المزامنة: السيرفر لسه شايف المرجّع
    // بس، فما يظهرش جنب إعادة الإرسال كإقفال تاني لنفس اليوم.
    final merged = c.mergeServerClosings([
      DayClosing(
          id: 'srv-closing-1',
          repId: 'demo-rep',
          date: today,
          status: ClosingStatus.returned,
          totals: const {},
          clientOpId: 'op-closing-1'),
      DayClosing(
          id: 'srv-closing-old',
          repId: 'demo-rep',
          date: today.subtract(const Duration(days: 1)),
          status: ClosingStatus.approved,
          totals: const {}),
    ]);
    final todays = merged
        .where((x) => x.repId == 'demo-rep' && sameDay(x.date, today))
        .toList();
    expect(todays.length, 1,
        reason: 'إقفال واحد لليوم، مش مرجّع وإعادة إرسال مع بعض');
    expect(todays.first.status, ClosingStatus.submitted);
    expect(merged.length, 2, reason: 'إقفال امبارح المعتمد يفضل ظاهر');
    c.dispose();
  });

  test('تحصيل دين وصل السيرفر وعمليته لسه في الطابور ما يتكررش', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final now = DateTime.now();
    // تحصيل مستقل معلّق محليًا: id وclientOpId هما opId نفسه.
    c.movements = [
      Movement(
          id: 'op-collect-1',
          repId: 'demo-rep',
          productId: '',
          type: MovementType.collection,
          quantity: 0,
          totalPiasters: 7000,
          paymentType: 'cash',
          clientOpId: 'op-collect-1',
          createdAt: now,
          pendingSync: true),
    ];
    c.sync.enqueueNow(
        type: SyncOpTypes.collection,
        clientOpId: 'op-collect-1',
        payload: const {});
    // السيرفر بيخزّن حركة التحصيل بـ client_op_id مبدوء بـ
    // «collect:» (collect_customer_debt)، فصفّه لما يوصل في
    // تحديث والعملية لسه في الطابور ما يظهرش جنب المحلي
    // وإلا التحصيل يتحسب مرتين في كاش التقفيل.
    final merged = c.mergeServerMovements([
      Movement(
          id: 'srv-mov-1',
          repId: 'demo-rep',
          productId: '',
          type: MovementType.collection,
          quantity: 0,
          totalPiasters: 7000,
          paymentType: 'cash',
          clientOpId: 'collect:op-collect-1',
          createdAt: now),
    ]);
    expect(merged.length, 1,
        reason: 'حركة تحصيل واحدة، مش محلية ونسخة سيرفر مع بعض');
    expect(merged.first.id, 'srv-mov-1');
    c.dispose();
  });

  test('طلب بيع/توصيل وصل السيرفر وعمليته لسه في الطابور ما يتكررش',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final now = DateTime.now();
    // إنشاء محلي معلّق: id الطلب هو opId نفسه، وصف السيرفر لما
    // يوصل بيبقى بمعرّف تاني وبيحمل نفس client_op_id.
    c.orders = [
      CustomerOrder(
          id: 'op-order-1',
          customerId: 'cust-1',
          repId: 'demo-rep',
          items: const [],
          totalPiasters: 5000,
          paidPiasters: 5000,
          paymentType: 'cash',
          clientOpId: 'op-order-1',
          createdAt: now,
          pendingSync: true),
    ];
    c.deliveryOrders = [
      DeliveryOrder(
          id: 'op-delivery-1',
          customerId: 'cust-1',
          repId: 'demo-rep',
          items: const [],
          totalPiasters: 7000,
          clientOpId: 'op-delivery-1',
          createdAt: now,
          pendingSync: true),
    ];
    c.sync.enqueueNow(
        type: SyncOpTypes.order,
        clientOpId: 'op-order-1',
        payload: const {'customer_id': 'cust-1'});
    c.sync.enqueueNow(
        type: SyncOpTypes.deliveryCreate,
        clientOpId: 'op-delivery-1',
        payload: const {'customer_id': 'cust-1'});
    // تحديث من السيرفر والعمليتين لسه في الطابور (بيتبعتوا):
    // الصفين وصلوا خلاص، فالمحلي ما يظهرش جنبهم مرة تانية
    // وإلا الكاش/العهدة يتحسبوا مرتين.
    c.applySnapshotForTest(OhdaSnapshot(
      orders: [
        CustomerOrder(
            id: 'srv-order-1',
            customerId: 'cust-1',
            repId: 'demo-rep',
            items: const [],
            totalPiasters: 5000,
            paidPiasters: 5000,
            paymentType: 'cash',
            clientOpId: 'op-order-1',
            createdAt: now),
      ],
      deliveryOrders: [
        DeliveryOrder(
            id: 'srv-delivery-1',
            customerId: 'cust-1',
            repId: 'demo-rep',
            items: const [],
            totalPiasters: 7000,
            clientOpId: 'op-delivery-1',
            createdAt: now),
      ],
    ));
    expect(c.orders.length, 1,
        reason: 'طلب بيع واحد، مش المحلي وصف السيرفر مع بعض');
    expect(c.orders.first.id, 'srv-order-1');
    expect(c.deliveryOrders.length, 1,
        reason: 'طلب توصيل واحد، مش المحلي وصف السيرفر مع بعض');
    expect(c.deliveryOrders.first.id, 'srv-delivery-1');
    c.dispose();
  });


  test('قيد تعديل دين معلّق ما يختفيش مع تحديث السيرفر ولا يتكرر', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.supplier);
    final now = DateTime.now();
    c.ledger = [
      LedgerEntry(
          id: 'local-op-debt-1',
          customerId: 'cust-1',
          customerName: 'عميل',
          type: 'adjustment',
          amountPiasters: 5000,
          balanceAfterPiasters: 5000,
          clientOpId: 'op-debt-1',
          createdAt: now),
    ];
    c.sync.enqueueNow(
        type: SyncOpTypes.debtAdjust,
        clientOpId: 'op-debt-1',
        payload: const {'customer_id': 'cust-1'});
    // تحديث قبل ما التعديل يوصل السيرفر: القيد المحلي يفضل ظاهر
    // جنب الدين المعدّل، مش الدين يتغيّر والسجل فاضي.
    c.applySnapshotForTest(const OhdaSnapshot());
    expect(c.ledger.length, 1,
        reason: 'قيد التعديل المعلّق يفضل في سجل الدين لحد المزامنة');
    // ولما يوصل وصف السيرفر يظهر بنفس client_op_id ما يتكررش.
    c.applySnapshotForTest(OhdaSnapshot(ledger: [
      LedgerEntry(
          id: 'srv-ledger-1',
          customerId: 'cust-1',
          customerName: 'عميل',
          type: 'adjustment',
          amountPiasters: 5000,
          balanceAfterPiasters: 5000,
          clientOpId: 'op-debt-1',
          createdAt: now),
    ]));
    expect(c.ledger.length, 1, reason: 'قيد واحد، مش المحلي وصف السيرفر');
    expect(c.ledger.first.id, 'srv-ledger-1');
    c.dispose();
  });

  test('تعديل الدين يبعت client_op_id للسيرفر عشان القيد ما يتكررش', () {
    // صف السيرفر كان بيحمل client_op_id عشوائي (gen_random_uuid)
    // لأن adjust_customer_debt ما بياخدش p_client_op_id، فدمج
    // السجل ما يعرفش يطابق القيد المحلي المعلّق بصف السيرفر
    // ويظهر القيد مرتين طول ما العملية في الطابور والسيرفر نفّذها.
    final gateway =
        File('lib/core/network/rpc_gateway.dart').readAsStringSync();
    final adjustCall = gateway.substring(
        gateway.indexOf("sb.rpc('adjust_customer_debt'"));
    expect(adjustCall.substring(0, adjustCall.indexOf('});')),
        contains("'p_client_op_id': op.clientOpId"));
    final sql = File('supabase/ohda-all.sql').readAsStringSync();
    final fn = sql.substring(
        sql.lastIndexOf('create or replace function public.adjust_customer_debt'));
    expect(fn, contains('p_client_op_id uuid default null'));
    expect(fn, contains('coalesce(p_client_op_id, gen_random_uuid())'));
  });

  test('تحصيل الدين يسجل زيارة collected على السيرفر عشان ما تختفيش', () {
    // زيارة «تحصيل» كانت محلية بس: collect_customer_debt ما
    // بيكتبش route_visit وجدول الزيارات ما بيقبلش collected،
    // فبعد المزامنة الزيارة بتختفي من ملف العميل وعداد زيارات
    // اليوم و«اتزار النهاردة»، والمدير ما يشوفهاش أصلًا.
    final sql = File('supabase/ohda-all.sql').readAsStringSync();
    final start =
        sql.lastIndexOf('create or replace function public.collect_customer_debt');
    final next = sql.indexOf('create or replace function', start + 10);
    final fn = next < 0 ? sql.substring(start) : sql.substring(start, next);
    expect(fn, contains('insert into public.route_visits'));
    expect(fn, contains("'collected'"));
    expect(sql, contains("'purchased', 'no_purchase', 'collected'"));
  });

  test('إنشاء نشاط وانضمام بكود يترفضوا محليًا لو البيانات ناقصة', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    // من غير تسجيل دخول/اتصال: التحقق المحلي يسبق أي نداء سيرفر،
    // فالرسالة واضحة بدل خطأ خام أو كراش على _sb الفاضي.
    expect(await c.createBusiness('  ', 'يوسف'), contains('اسم النشاط'));
    expect(await c.createBusiness('نشاطي', ' '), contains('اسمك'));
    expect(await c.createBusiness('ن' * 121, 'يوسف'), contains('طويل'));
    expect(await c.createBusiness('نشاطي', 'ي' * 81), contains('طويل'));
    expect(await c.joinBusiness('', 'يوسف'), contains('كود الدعوة'));
    expect(await c.joinBusiness('AB-12', 'يوسف'), contains('كود الدعوة'));
    // كود كامل الشكل يعدّي التحقق المحلي ويقف عند تسجيل الدخول.
    expect(await c.joinBusiness('abcd-1234', 'يوسف'), contains('سجّل دخول'));
    expect(await c.createBusiness('نشاطي', 'يوسف'), contains('سجّل دخول'));
  });
}
