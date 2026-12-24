import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('تنسيق الكميات', () {
    expect(fmtQty(12), '12');
    expect(fmtQty(12.5), '12.5');
    expect(fmtQty(0), '0');
  });

  test('الوضع التجريبي: الرصيد والبيع ومنع البيع فوق المتاح', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    // مياه: تحميل مؤكد 40 - بيع 12 = 28 (التحميل المعلّق 10 لا يُحسب)
    expect(c.balance('demo-rep', 'p1'), 28);
    // عصير: 25 - 8 = 17
    expect(c.balance('demo-rep', 'p2'), 17);

    final water = c.productById('p1')!;
    final err = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.sale,
      quantity: 100,
    );
    expect(err, isNotNull);
    expect(c.balance('demo-rep', 'p1'), 28);

    final ok = await c.recordMovement(
      repId: 'demo-rep',
      product: water,
      type: MovementType.sale,
      quantity: 8,
      paymentType: 'cash',
    );
    expect(ok, isNull);
    expect(c.balance('demo-rep', 'p1'), 20);
  });

  test('تأكيد التحميل المعلّق يضيفه للعهدة', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final pending = c.pendingLoadsFor('demo-rep');
    expect(pending.length, 1);
    expect(c.balance('demo-rep', 'p5'), 0);
    await c.confirmLoad(pending.first);
    expect(c.balance('demo-rep', 'p5'), 15);
    expect(c.balance('demo-rep', 'p1'), 38);
  });

  test('إلغاء حركة بحركة عكسية يرجّع الرصيد', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final sale = c.movements.firstWhere((m) => m.id == 'm1');
    await c.reverseMovement(sale, null);
    expect(c.balance('demo-rep', 'p1'), 40);
    expect(c.isReversed(sale), isTrue);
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
    expect(c.balanceAt('demo-rep', 'p1', endToday), 28);
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    expect(c.balanceAt('demo-rep', 'p1', yesterday), 0);
  });

  test('فواتير اليوم: إضافة واعتماد ورفض وإلغاء', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final today = DateTime.now();
    expect(c.invoicesForDay('demo-rep', today).length, 2);
    final err = await c.submitInvoice(
      repId: 'demo-rep',
      date: today,
      shopName: 'محل جديد',
      totalAmount: 100,
      paidAmount: 150,
    );
    expect(err, isNotNull);
    await c.submitInvoice(
      repId: 'demo-rep',
      date: today,
      shopName: 'محل جديد',
      invoiceNumber: '55',
      totalAmount: 300,
      paidAmount: 100,
    );
    final list = c.invoicesForDay('demo-rep', today);
    expect(list.length, 3);
    expect(list.first.remaining, 200);
    await c.reviewInvoice(list.first, true, null);
    expect(c.invoices.first.status, InvoiceStatus.approved);
    final rejectErr = await c.reviewInvoice(list.first, false, null);
    expect(rejectErr, isNotNull);
    await c.cancelInvoice(list.first, 'غلط في الإدخال');
    expect(c.invoicesForDay('demo-rep', today).length, 2);
  });

  test('إقفال اليومية يجمع أرقام النهارده', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    await c.enterDemoForTest(Role.rep);
    final totals = c.dayTotals('demo-rep', DateTime.now());
    expect(totals['sold'], 30); // 12 + 8 + 10
    expect(totals['cash'], 12 * 95 + 10 * 180);
    expect(totals['credit'], 8 * 240);
  });
}
