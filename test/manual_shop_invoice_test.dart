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

    final again = await c.settleInvoice(settled, 30000, 'cash');
    expect(again, isNotNull, reason: 'التسوية مرة واحدة بس');
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000,
        reason: 'الدين لا يتضاعف');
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
}
