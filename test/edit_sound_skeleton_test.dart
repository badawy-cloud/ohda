import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/constants/app_constants.dart';
import 'package:ohda/core/services/sale_sound_service.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/orders.dart';
import 'package:ohda/models.dart';
import 'package:ohda/shared_widgets/app_widgets.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppController> demo(Role role) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(role);
    return c;
  }

  const item = OrderItem(
    productId: 'p1',
    productUnitId: 'u3',
    productName: 'مياه',
    unitName: 'قطعة',
    quantity: 2,
    piecesPerUnit: 1,
    unitPricePiasters: 500,
  );

  test('صوت بيع عند حفظ فاتورة وكتم داخل التطبيق', () async {
    final sound = SaleSoundService.instance;
    sound.testMode = true;
    await sound.setMuted(false);
    final before = sound.playRequests;
    final c = await demo(Role.rep);
    await c.submitCustomerOrder(
      customer: c.customerById('c3')!,
      items: [item],
      paymentChannel: PaymentTypes.cash,
      paidPiasters: 1000,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sound.playRequests, before + 1);
    await sound.setMuted(true);
    await c.submitCustomerOrder(
      customer: c.customerById('c3')!,
      items: [item],
      paymentChannel: PaymentTypes.cash,
      paidPiasters: 1000,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sound.playRequests, before + 1); // مكتوم: لا صوت
    await sound.setMuted(false);
  });

  test('تعديل فاتورة: مندوب خلال 10 دقائق، بعده مرفوض، مدير أي وقت', () async {
    final rep = await demo(Role.rep);
    await rep.submitCustomerOrder(
      customer: rep.customerById('c3')!,
      items: [item],
      paymentChannel: PaymentTypes.cash,
      paidPiasters: 0,
    );
    final fresh = rep.orders.first;
    expect(rep.canEditOrder(fresh), isTrue);
    expect(rep.orderEditRemaining(fresh)!.inMinutes, inInclusiveRange(9, 10));
    expect(
        await rep.editCustomerOrder(
          order: fresh,
          items: [item.copyWith(quantity: 3)],
          paymentChannel: PaymentTypes.cash,
          paidPiasters: 1500,
          note: 'غلطة كمية',
        ),
        isNull);
    expect(rep.orders.first.totalPiasters, 1500);
    expect(rep.customerById('c3')!.currentDebtPiasters, 0);

    // فاتورة قديمة (أكتر من 10 دقائق): المندوب لا، المدير أيوه
    final old = CustomerOrder(
      id: 'old1',
      customerId: 'c3',
      customerName: 'محل النور',
      repId: 'demo-rep',
      items: [item],
      totalPiasters: 1000,
      paidPiasters: 1000,
      paymentType: PaymentTypes.cash,
      createdAt: DateTime.now().subtract(const Duration(minutes: 11)),
    );
    rep.orders = [old, ...rep.orders];
    expect(rep.canEditOrder(old), isFalse);
    expect(
        await rep.editCustomerOrder(
            order: old,
            items: [item],
            paymentChannel: PaymentTypes.cash,
            paidPiasters: 1000,
            note: 'سبب'),
        isNotNull);

    final manager = await demo(Role.supplier);
    manager.orders = [old, ...manager.orders];
    expect(manager.canEditOrder(old), isTrue);
    expect(manager.orderEditRemaining(old), isNull);
    expect(
        await manager.editCustomerOrder(
            order: old,
            items: [item.copyWith(quantity: 1)],
            paymentChannel: PaymentTypes.cash,
            paidPiasters: 500,
            note: 'تصحيح مدير'),
        isNull);
    expect(manager.orders.first.totalPiasters, 500);
  });

  testWidgets('skeleton أثناء الجلب وزر مقفول أثناء sync حرج', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          const FetchingSkeleton(label: 'بنجيب البيانات…'),
          BusyFilledButton(
            busy: false,
            locked: true,
            onPressed: () => taps++,
            icon: const Icon(Icons.check),
            label: const Text('تأكيد'),
          ),
          BusyFilledButton(
            busy: true,
            onPressed: () => taps++,
            icon: const Icon(Icons.check),
            label: const Text('إرسال'),
          ),
        ]),
      ),
    ));
    expect(find.text('بنجيب البيانات…'), findsOneWidget);
    expect(find.byType(SkeletonCard), findsWidgets);
    await tester.tap(find.text('تأكيد'));
    await tester.tap(find.text('إرسال'));
    await tester.pump();
    expect(taps, 0); // مقفول/مشغول: لا double-submit
  });

  test('actionsLocked مربوطة بالجلب فقط والتصفح متاح', () async {
    final c = await demo(Role.rep);
    expect(c.actionsLocked, isFalse);
    c.fetching = true;
    expect(c.actionsLocked, isTrue);
    expect(c.routeCustomers, isNotEmpty); // تصفح آمن أثناء الجلب
    c.fetching = false;
    expect(c.actionsLocked, isFalse);
  });
}
