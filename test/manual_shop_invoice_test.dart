// فاتورة محل يدوية: بنود بإيد المندوب، لا تخصم عهدة، تسوية مرة واحدة.
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('manual shop invoice settles partial once, debt once, no custody',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.rep);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo(c.me!.userId),
        orElse: () => c.customers.first);
    final debtBefore = customer.currentDebtPiasters;
    final movementsBefore = c.movements.length;
    final summaryBefore = c.todaySummary(c.me!.userId);
    final totalsBefore = c.dayTotals(c.me!.userId, cairoNow());

    final err = await c.submitInvoice(
      repId: c.me!.userId,
      date: cairoNow(),
      shopName: customer.name,
      customerId: customer.id,
      manualItems: const [
        {
          'description': 'كرتونة من المحل',
          'quantity': 2,
          'unit_price_piasters': 15000,
          'line_total_piasters': 30000
        },
      ],
      totalPiasters: 30000,
    );
    expect(err, isNull);
    final inv = c.invoices.first;
    expect(inv.isUnsettled, isTrue);
    expect(inv.paidPiasters, 0);
    expect(c.movements.length, movementsBefore,
        reason: 'فاتورة المحل لا تخصم عهدة العربية');
    expect(
        c.todaySummary(c.me!.userId)['collected'], summaryBefore['collected'],
        reason: 'غير المسوّاة لا تدخل التحصيل');

    final settleErr = await c.settleInvoice(inv, 10000, 'cash');
    expect(settleErr, isNull);
    final settled = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(settled.isSettled, isTrue);
    expect(settled.remainingPiasters, 20000);
    expect(
        c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000);
    final summary = c.todaySummary(c.me!.userId);
    expect(summary['collected'], (summaryBefore['collected'] ?? 0) + 10000);
    expect(summary['debt_added'], (summaryBefore['debt_added'] ?? 0) + 20000);
    // التقفيل بيحسب كاش فاتورة المحل المسوّاة زي السيرفر وملخص
    // الرئيسية — كان بيطلب من المندوب كاش أقل من اللي المدير شايفه.
    final totals = c.dayTotals(c.me!.userId, cairoNow());
    expect(totals['cash_piasters'],
        (totalsBefore['cash_piasters'] ?? 0) + 10000);
    expect(totals['closing_cash_piasters'],
        (totalsBefore['closing_cash_piasters'] ?? 0) + 10000);
    expect(
        totals['credit_piasters'], (totalsBefore['credit_piasters'] ?? 0) + 20000);

    final again = await c.settleInvoice(settled, 30000, 'cash');
    expect(again, isNotNull, reason: 'التسوية مرة واحدة بس');
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000,
        reason: 'الدين لا يتضاعف');

    // نفس النسخة القديمة قبل التسوية (ضغطة مزدوجة/شاشة قديمة):
    // ما تتسوش تاني ولا الدين يزيد مرة تانية.
    final staleAgain = await c.settleInvoice(inv, 10000, 'cash');
    expect(staleAgain, isNotNull, reason: 'النسخة القديمة ما تسوّيش تاني');
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000,
        reason: 'الدين لا يتضاعف بالنسخة القديمة');

    // فاتورة اتلغت بعد ما الشاشة خدت نسختها: التسوية بالنسخة
    // القديمة مرفوضة والدين ما يتغيرش.
    expect(
        await c.submitInvoice(
          repId: c.me!.userId,
          date: cairoNow(),
          shopName: customer.name,
          customerId: customer.id,
          manualItems: const [
            {
              'description': 'بضاعة ملغاة',
              'quantity': 1,
              'unit_price_piasters': 5000,
              'line_total_piasters': 5000
            },
          ],
          totalPiasters: 5000,
        ),
        isNull);
    final toCancel = c.invoices.first;
    expect(await c.cancelInvoice(toCancel, 'غلط'), isNull);
    expect(await c.settleInvoice(toCancel, 0, 'cash'), isNotNull,
        reason: 'الملغاة ما تتسوش بنسخة قديمة');
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000,
        reason: 'تسوية الملغاة ما تزودش الدين');
    c.dispose();
  });

  test('manual shop invoice requires customer and items or photo', () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.rep);
    expect(
        await c.submitInvoice(
            repId: c.me!.userId,
            date: cairoNow(),
            shopName: 'محل',
            totalPiasters: 1000,
            note: 'x'),
        isNotNull);
    final customer = c.customers.first;
    expect(
        await c.submitInvoice(
            repId: c.me!.userId,
            date: cairoNow(),
            shopName: customer.name,
            customerId: customer.id,
            totalPiasters: 1000),
        isNotNull);
    c.dispose();
  });

  test('shop invoice rejects stale customer/rep/date/items mismatch',
      () async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController(database: AppDatabase.memory());
    await c.enterDemoForTest(Role.rep);
    final mine = c.customers.firstWhere((cu) => cu.belongsTo(c.me!.userId));
    final other = c.customers.firstWhere((cu) => !cu.belongsTo(c.me!.userId));
    final before = c.invoices.length;
    const items = [
      {
        'description': 'بضاعة',
        'quantity': 1,
        'unit_price_piasters': 5000,
        'line_total_piasters': 5000
      },
    ];
    // عميل اتمسح / مش في خط سير المندوب / تاريخ بكرة / مجموع
    // البنود غير الإجمالي: كلها كانت بتتعمل محليًا والسيرفر
    // يرفضها في المزامنة.
    expect(
        await c.submitInvoice(
            repId: c.me!.userId,
            date: cairoNow(),
            shopName: 'محل',
            customerId: 'deleted-customer',
            manualItems: items,
            totalPiasters: 5000),
        isNotNull);
    expect(
        await c.submitInvoice(
            repId: c.me!.userId,
            date: cairoNow(),
            shopName: other.name,
            customerId: other.id,
            manualItems: items,
            totalPiasters: 5000),
        isNotNull);
    expect(
        await c.submitInvoice(
            repId: c.me!.userId,
            date: cairoNow().add(const Duration(days: 1)),
            shopName: mine.name,
            customerId: mine.id,
            manualItems: items,
            totalPiasters: 5000),
        isNotNull);
    expect(
        await c.submitInvoice(
            repId: c.me!.userId,
            date: cairoNow(),
            shopName: mine.name,
            customerId: mine.id,
            manualItems: items,
            totalPiasters: 4000),
        isNotNull);
    expect(c.invoices.length, before);
    c.dispose();
  });
}
