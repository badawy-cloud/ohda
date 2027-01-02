// إعادة محاولة عملية مرفوضة لازم ترجّع الحالة المحلية المتفائلة
// فورًا (مش بعد المزامنة وإعادة التحميل بس)، ولو اترفضت تاني
// الرجوع يحصل مرة واحدة من غير ما الدين يتحرك مرتين.
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/constants/app_constants.dart';
import 'package:ohda/core/services/sync_service.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/sync_op.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _items = [
  {
    'description': 'كرتونة من المحل',
    'quantity': 2,
    'unit_price_piasters': 15000,
    'line_total_piasters': 30000
  },
];

Future<AppController> _demo(Role role) async {
  SharedPreferences.setMockInitialValues({});
  final c = AppController(database: AppDatabase.memory());
  await c.enterDemoForTest(role);
  return c;
}

void _become(AppController c, String userId) {
  c.me = c.members.firstWhere((m) => m.userId == userId);
  c.isSuperAdmin = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('retrying a rejected settlement re-applies it locally at once',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final debtBefore = customer.currentDebtPiasters;
    final totalsBefore = c.dayTotals('demo-rep', cairoNow());

    expect(
        await c.submitInvoice(
          repId: 'demo-rep',
          date: cairoNow(),
          shopName: customer.name,
          customerId: customer.id,
          manualItems: _items,
          totalPiasters: 30000,
        ),
        isNull);
    final inv = c.invoices.first;
    _become(c, 'demo-rep');
    expect(await c.settleInvoice(inv, 10000, 'cash'), isNull);

    final op = SyncOp(
      clientOpId: 'settle-retry-1',
      type: SyncOpTypes.invoiceSettle,
      payload: {
        'invoice_id': inv.id,
        'customer_id': customer.id,
        'paid_piasters': 10000,
        'paid_method': 'cash',
      },
      createdAt: DateTime.now(),
    );
    c.handleSyncRejectedForTest(
        op, const SyncRejectedException('اليوم اتقفل'));
    expect(c.invoices.firstWhere((i) => i.id == inv.id).isUnsettled, isTrue);
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore);

    // المستخدم صحّح السبب وضغط إعادة محاولة وهو أوفلاين: التسوية
    // لازم ترجع ظاهرة ومحسوبة فورًا، مش تفضل مرفوضة لحد المزامنة.
    c.handleSyncRetryForTest(op);
    final retried = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(retried.isSettled, isTrue);
    expect(retried.paidPiasters, 10000);
    expect(retried.paidMethod, 'cash');
    expect(retried.pendingSync, isTrue);
    expect(c.customerById(customer.id)!.currentDebtPiasters,
        debtBefore + 20000);
    expect(c.dayTotals('demo-rep', cairoNow())['cash_piasters'],
        (totalsBefore['cash_piasters'] ?? 0) + 10000);

    // لو اترفضت تاني الرجوع يحصل مرة واحدة بس.
    c.handleSyncRejectedForTest(
        op, const SyncRejectedException('اليوم اتقفل تاني'));
    expect(c.invoices.firstWhere((i) => i.id == inv.id).isUnsettled, isTrue);
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore);
    c.dispose();
  });

  test('retrying a rejected expense counts it again, re-reject rolls back',
      () async {
    final c = await _demo(Role.supplier);
    _become(c, 'demo-rep');
    final totalsBefore = c.dayTotals('demo-rep', cairoNow());
    expect(
        await c.submitExpense(
            category: 'fuel', amountPiasters: 5000, note: 'بنزين'),
        isNull);
    final expense = c.expenses.first;
    final op = SyncOp(
      clientOpId: expense.clientOpId!,
      type: SyncOpTypes.expense,
      payload: const {},
      createdAt: DateTime.now(),
    );
    c.handleSyncRejectedForTest(
        op, const SyncRejectedException('اليوم اتقفل'));
    expect(c.expenses.firstWhere((e) => e.id == expense.id).status,
        'rejected');
    expect(c.dayTotals('demo-rep', cairoNow())['expenses_piasters'],
        totalsBefore['expenses_piasters']);

    c.handleSyncRetryForTest(op);
    final retried = c.expenses.firstWhere((e) => e.id == expense.id);
    expect(retried.status, 'submitted');
    expect(retried.pendingSync, isTrue);
    expect(c.dayTotals('demo-rep', cairoNow())['expenses_piasters'],
        (totalsBefore['expenses_piasters'] ?? 0) + 5000);

    c.handleSyncRejectedForTest(
        op, const SyncRejectedException('اليوم اتقفل تاني'));
    expect(c.expenses.firstWhere((e) => e.id == expense.id).status,
        'rejected');
    expect(c.dayTotals('demo-rep', cairoNow())['expenses_piasters'],
        totalsBefore['expenses_piasters']);
    c.dispose();
  });
}
