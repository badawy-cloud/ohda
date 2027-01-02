// فاتورة محل: المدير يعملها ويختار المندوب، والمندوب المسندة له
// بيحصّل ويسجّل. لا تخصم عهدة، والتسوية مرة واحدة.
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/constants/app_constants.dart';
import 'package:ohda/core/services/sync_service.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/sync_op.dart';
import 'package:ohda/data/repositories/ohda_repository.dart';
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

  test('manager creates for rep, rep collects partial once, no custody',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final debtBefore = customer.currentDebtPiasters;
    final movementsBefore = c.movements.length;
    final summaryBefore = c.todaySummary('demo-rep');
    final totalsBefore = c.dayTotals('demo-rep', cairoNow());

    final err = await c.submitInvoice(
      repId: 'demo-rep',
      date: cairoNow(),
      shopName: customer.name,
      customerId: customer.id,
      manualItems: _items,
      totalPiasters: 30000,
    );
    expect(err, isNull);
    final inv = c.invoices.first;
    expect(inv.repId, 'demo-rep', reason: 'مسندة للمندوب اللي المدير اختاره');
    expect(inv.isUnsettled, isTrue);
    expect(inv.paidPiasters, 0);
    expect(c.movements.length, movementsBefore,
        reason: 'فاتورة المحل لا تخصم عهدة العربية');
    expect(c.todaySummary('demo-rep')['collected'], summaryBefore['collected'],
        reason: 'غير المسوّاة لا تدخل التحصيل');

    // المندوب المسندة له هو اللي بيحصّل ويسجّل.
    _become(c, 'demo-rep');
    final settleErr = await c.settleInvoice(inv, 10000, 'cash');
    expect(settleErr, isNull);
    final settled = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(settled.isSettled, isTrue);
    expect(settled.remainingPiasters, 20000);
    expect(
        c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000);
    final summary = c.todaySummary('demo-rep');
    expect(summary['collected'], (summaryBefore['collected'] ?? 0) + 10000);
    expect(summary['debt_added'], (summaryBefore['debt_added'] ?? 0) + 20000);
    // التقفيل بيحسب كاش فاتورة المحل المسوّاة زي السيرفر وملخص
    // الرئيسية — كان بيطلب من المندوب كاش أقل من اللي المدير شايفه.
    final totals = c.dayTotals('demo-rep', cairoNow());
    expect(
        totals['cash_piasters'], (totalsBefore['cash_piasters'] ?? 0) + 10000);
    expect(totals['closing_cash_piasters'],
        (totalsBefore['closing_cash_piasters'] ?? 0) + 10000);
    expect(totals['credit_piasters'],
        (totalsBefore['credit_piasters'] ?? 0) + 20000);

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
    // القديمة مرفوضة والدين ما يتغيرش. الإلغاء للمدير بس.
    _become(c, 'demo-supplier');
    expect(
        await c.submitInvoice(
          repId: 'demo-rep',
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
    _become(c, 'demo-rep');
    expect(await c.cancelInvoice(toCancel, 'غلط'), isNotNull,
        reason: 'المندوب ما يلغيش فاتورة المحل');
    _become(c, 'demo-supplier');
    expect(await c.cancelInvoice(toCancel, 'غلط'), isNull);
    _become(c, 'demo-rep');
    expect(await c.settleInvoice(toCancel, 0, 'cash'), isNotNull,
        reason: 'الملغاة ما تتسوش بنسخة قديمة');
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000,
        reason: 'تسوية الملغاة ما تزودش الدين');
    c.dispose();
  });

  test('rep cannot create a shop invoice, manager can', () async {
    final c = await _demo(Role.rep);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo(c.me!.userId));
    final before = c.invoices.length;
    final err = await c.submitInvoice(
      repId: c.me!.userId,
      date: cairoNow(),
      shopName: customer.name,
      customerId: customer.id,
      manualItems: _items,
      totalPiasters: 30000,
    );
    expect(err, 'فاتورة المحل المدير بس هو اللي يعملها ويختار المندوب');
    expect(c.invoices.length, before, reason: 'ما اتعملتش فاتورة محلية');

    _become(c, 'demo-supplier');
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
    expect(c.invoices.first.repId, 'demo-rep');
    c.dispose();
  });

  test('only assigned rep (or manager) settles; reassign is manager-only',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.active);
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

    // مندوب تاني ما يحصّلش فاتورة مش مسندة له.
    _become(c, 'demo-rep2');
    expect(await c.settleInvoice(inv, 30000, 'cash'), isNotNull);
    expect(c.invoices.first.isUnsettled, isTrue);
    // ولا ينقلها لنفسه.
    expect(await c.reassignInvoice(inv, 'demo-rep2'), isNotNull);
    expect(c.invoices.first.repId, 'demo-rep');

    // المدير ينقلها، فالتحصيل يبقى للمندوب الجديد بس.
    _become(c, 'demo-supplier');
    expect(await c.reassignInvoice(inv, 'demo-rep2'), isNull);
    expect(c.invoices.first.repId, 'demo-rep2');
    _become(c, 'demo-rep');
    expect(await c.settleInvoice(c.invoices.first, 30000, 'cash'), isNotNull,
        reason: 'المندوب القديم ما يحصّلش بعد النقل');
    _become(c, 'demo-rep2');
    expect(await c.settleInvoice(c.invoices.first, 30000, 'cash'), isNull);

    // بعد التحصيل ما فيش نقل.
    _become(c, 'demo-supplier');
    expect(await c.reassignInvoice(c.invoices.first, 'demo-rep'), isNotNull);
    expect(c.invoices.first.repId, 'demo-rep2');
    c.dispose();
  });

  test('manual shop invoice requires customer and items or photo', () async {
    final c = await _demo(Role.supplier);
    expect(
        await c.submitInvoice(
            repId: 'demo-rep',
            date: cairoNow(),
            shopName: 'محل',
            totalPiasters: 1000,
            note: 'x'),
        isNotNull);
    final customer = c.customers.first;
    expect(
        await c.submitInvoice(
            repId: 'demo-rep',
            date: cairoNow(),
            shopName: customer.name,
            customerId: customer.id,
            totalPiasters: 1000),
        isNotNull);
    c.dispose();
  });

  test('shop invoice rejects stale customer/rep/date/items mismatch', () async {
    final c = await _demo(Role.supplier);
    final mine = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final before = c.invoices.length;
    const items = [
      {
        'description': 'بضاعة',
        'quantity': 1,
        'unit_price_piasters': 5000,
        'line_total_piasters': 5000
      },
    ];
    // عميل اتمسح / مندوب مش نشط أو مش موجود / تاريخ بكرة / مجموع
    // البنود غير الإجمالي: كلها كانت بتتعمل محليًا والسيرفر
    // يرفضها في المزامنة.
    expect(
        await c.submitInvoice(
            repId: 'demo-rep',
            date: cairoNow(),
            shopName: 'محل',
            customerId: 'deleted-customer',
            manualItems: items,
            totalPiasters: 5000),
        isNotNull);
    expect(
        await c.submitInvoice(
            repId: 'demo-supplier',
            date: cairoNow(),
            shopName: mine.name,
            customerId: mine.id,
            manualItems: items,
            totalPiasters: 5000),
        isNotNull,
        reason: 'المسند له لازم مندوب نشط، مش المدير نفسه');
    expect(
        await c.submitInvoice(
            repId: 'no-such-rep',
            date: cairoNow(),
            shopName: mine.name,
            customerId: mine.id,
            manualItems: items,
            totalPiasters: 5000),
        isNotNull);
    expect(
        await c.submitInvoice(
            repId: 'demo-rep',
            date: cairoNow().add(const Duration(days: 1)),
            shopName: mine.name,
            customerId: mine.id,
            manualItems: items,
            totalPiasters: 5000),
        isNotNull);
    expect(
        await c.submitInvoice(
            repId: 'demo-rep',
            date: cairoNow(),
            shopName: mine.name,
            customerId: mine.id,
            manualItems: items,
            totalPiasters: 4000),
        isNotNull);
    expect(c.invoices.length, before);
    c.dispose();
  });

  test('rejected settlement sync rolls back invoice and debt', () async {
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
    expect(c.invoices.first.isSettled, isTrue);
    expect(
        c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000);

    // السيرفر رفض التسوية رفضًا دائمًا (اتلغت أو اتسوّت من المدير).
    c.handleSyncRejectedForTest(
      SyncOp(
        clientOpId: 'settle-rejected-1',
        type: SyncOpTypes.invoiceSettle,
        payload: {'invoice_id': inv.id, 'paid_piasters': 10000},
        createdAt: DateTime.now(),
      ),
      const SyncRejectedException('الفاتورة اتلغت'),
    );

    final rolled = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(rolled.isUnsettled, isTrue);
    expect(rolled.paidPiasters, 0);
    expect(rolled.paidMethod, isNull);
    expect(rolled.settledAt, isNull);
    expect(rolled.pendingSync, isFalse);
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore,
        reason: 'الدين اللي اتزاد محليًا لازم يتشال مع الرفض');
    expect(c.dayTotals('demo-rep', cairoNow())['cash'], totalsBefore['cash'],
        reason: 'كاش التسوية المرفوضة ما يدخلش تقفيل اليوم');
    c.dispose();
  });


  test('queued debt adjust shifts when settlement before it is rejected',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final debtBefore = customer.currentDebtPiasters;
    expect(debtBefore, greaterThan(500));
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
    // المدير أوفلاين عدّل الدين بعد التسوية: خصم 500 من الدين الشامل
    // الجزء غير المدفوع، وهدف التعديل رقم مطلق معلّق ورا التسوية.
    _become(c, 'demo-supplier');
    expect(
        await c.adjustCustomerDebt(
            customer: c.customerById(customer.id)!,
            newDebtPiasters: debtBefore + 19500),
        isNull);
    expect(
        c.sync.pending
            .where((o) => o.type == SyncOpTypes.debtAdjust)
            .single
            .payload['new_debt_piasters'],
        debtBefore + 19500);

    // التسوية اترفضت (الفاتورة اتلغت على السيرفر): هدف التعديل لازم
    // ينقص بنفس الجزء غير المدفوع، وإلا هيتزامن ويرجّع دين وهمي.
    c.handleSyncRejectedForTest(
      SyncOp(
        clientOpId: 'settle-rejected-2',
        type: SyncOpTypes.invoiceSettle,
        payload: {'invoice_id': inv.id, 'paid_piasters': 10000},
        createdAt: DateTime.now(),
      ),
      const SyncRejectedException('الفاتورة اتلغت'),
    );

    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore - 500,
        reason: 'خصم المدير يفضل، ودين الفاتورة الملغية يتشال');
    expect(
        c.sync.pending
            .where((o) => o.type == SyncOpTypes.debtAdjust)
            .single
            .payload['new_debt_piasters'],
        debtBefore - 500,
        reason: 'هدف تعديل الدين المعلّق يتحرك مع رجوع التسوية');
    c.dispose();
  });

  test('rejected invoice creation drops queued settle and rolls back',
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
    // اتسوّت قبل ما إنشاؤها يتزامن: التسوية معلّقة ورا الإنشاء.
    expect(await c.settleInvoice(inv, 10000, 'cash'), isNull);
    c.sync.enqueueNow(
      type: SyncOpTypes.invoiceSettle,
      payload: {'invoice_id': inv.id, 'paid_piasters': 10000},
    );
    expect(
        c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000);

    // السيرفر رفض إنشاء الفاتورة نفسه رفضًا دائمًا.
    c.handleSyncRejectedForTest(
      SyncOp(
        clientOpId: inv.clientOpId!,
        type: SyncOpTypes.invoice,
        payload: const {},
        createdAt: DateTime.now(),
      ),
      const SyncRejectedException('اليوم اتقفل'),
    );

    final rejected = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(rejected.status, InvoiceStatus.rejected);
    expect(rejected.isUnsettled, isTrue);
    expect(rejected.paidPiasters, 0);
    expect(c.sync.pending.where((o) => o.type == SyncOpTypes.invoiceSettle),
        isEmpty,
        reason: 'تسوية فاتورة ما وصلتش السيرفر ما تتزامنش وراها');
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore,
        reason: 'دين التسوية يتشال مع رفض الإنشاء فورًا');
    expect(c.dayTotals('demo-rep', cairoNow())['cash'], totalsBefore['cash'],
        reason: 'كاش تسوية فاتورة مرفوضة ما يدخلش تقفيل اليوم');
    c.dispose();
  });

  test('settle blocked on approved closing day, allowed if reapproval',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final debtBefore = customer.currentDebtPiasters;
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
    // المدير اعتمد تقفيل اليوم والفاتورة لسه غير مسوّاة.
    c.closings = [
      DayClosing(
          id: 'closing-approved',
          repId: 'demo-rep',
          date: cairoNow(),
          status: ClosingStatus.approved,
          totals: const {}),
      ...c.closings,
    ];
    _become(c, 'demo-rep');
    expect(await c.settleInvoice(inv, 10000, 'cash'), isNotNull,
        reason: 'السيرفر بيرفضها closing_already_approved');
    expect(c.invoices.firstWhere((i) => i.id == inv.id).isUnsettled, isTrue);
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore,
        reason: 'دين العميل ما يزيدش على تسوية هتترفض');
    // تقفيل معتمد ومستني إعادة اعتماد: التسوية مسموحة زي السيرفر.
    c.closings = [
      DayClosing(
          id: 'closing-approved',
          repId: 'demo-rep',
          date: cairoNow(),
          status: ClosingStatus.approved,
          totals: const {},
          needsReapproval: true),
    ];
    expect(await c.settleInvoice(inv, 10000, 'cash'), isNull);
    expect(c.invoices.firstWhere((i) => i.id == inv.id).isSettled, isTrue);
    c.dispose();
  });

  test('old invoice settles after its day closing approved, counts today',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final debtBefore = customer.currentDebtPiasters;
    final yesterday = cairoNow().subtract(const Duration(days: 1));
    expect(
        await c.submitInvoice(
          repId: 'demo-rep',
          date: yesterday,
          shopName: customer.name,
          customerId: customer.id,
          manualItems: _items,
          totalPiasters: 30000,
        ),
        isNull);
    final inv = c.invoices.first;
    // يوم الفاتورة اتقفل واتعتمد وهي لسه ما اتحصّلتش: التحصيل
    // النهارده لازم يمشي وكاشه يدخل تقفيل النهارده مش امبارح.
    c.closings = [
      DayClosing(
          id: 'closing-yesterday',
          repId: 'demo-rep',
          date: yesterday,
          status: ClosingStatus.approved,
          totals: const {}),
    ];
    final todayBefore = c.dayTotals('demo-rep', cairoNow());
    final yesterdayBefore = c.dayTotals('demo-rep', yesterday);
    final summaryBefore = c.todaySummary('demo-rep');
    _become(c, 'demo-rep');
    expect(await c.settleInvoice(inv, 10000, 'cash'), isNull,
        reason: 'فاتورة قديمة ما تبقاش مستحيلة التسوية بعد اعتماد يومها');
    expect(c.customerById(customer.id)!.currentDebtPiasters,
        debtBefore + 20000);
    expect(c.dayTotals('demo-rep', cairoNow())['cash_piasters'],
        (todayBefore['cash_piasters'] as int) + 10000,
        reason: 'كاش التحصيل يدخل يوم التحصيل');
    expect(c.dayTotals('demo-rep', yesterday)['cash_piasters'],
        yesterdayBefore['cash_piasters'],
        reason: 'يوم الفاتورة المعتمد ما يتغيّرش');
    expect(c.todaySummary('demo-rep')['cash_collected'],
        summaryBefore['cash_collected']! + 10000);
    c.dispose();
  });

  test('pending settlement survives server reload before sync', () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final debtBefore = customer.currentDebtPiasters;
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
    // عملية التسوية في الطابور (من غير customer_id زي العمليات
    // القديمة) والسيرفر لسه شايف الفاتورة غير مسوّاة والدين قديم.
    c.sync.enqueueNow(
      type: SyncOpTypes.invoiceSettle,
      payload: {'invoice_id': inv.id, 'paid_piasters': 10000},
    );
    final serverInv = inv.copyWith(
        paidPiasters: 0, settlementStatus: 'unsettled', pendingSync: false);
    c.invoices = c.mergeServerInvoices([serverInv]);
    final merged = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(merged.isSettled, isTrue,
        reason: 'التحديث قبل المزامنة ما يرجّعش الفاتورة غير مسوّاة');
    expect(merged.paidPiasters, 10000);
    c.applySnapshotForTest(OhdaSnapshot(
        customers: [customer.copyWith(currentDebtPiasters: debtBefore)]));
    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore + 20000,
        reason: 'دين التسوية المعلّقة يفضل محلي لحد المزامنة');
    // وتسوية تانية مرفوضة لأنها لسه مسوّاة محليًا.
    expect(await c.settleInvoice(merged, 30000, 'cash'), isNotNull);
    c.dispose();
  });

  test('cancelling a not-yet-synced shop invoice drops its create op',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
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
    // فاتورة اتعملت أوفلاين ولسه عملية إنشائها في الطابور: إلغاؤها
    // المباشر على السيرفر بيترفض «مش موجودة»، وبعدين الإنشاء
    // يتزامن فترجع حيّة للمندوب رغم إن المدير لغاها.
    c.invoices = c.invoices
        .map((i) => i.id == inv.id ? i.copyWith(pendingSync: true) : i)
        .toList();
    c.sync.enqueueNow(
        type: SyncOpTypes.invoice,
        clientOpId: inv.clientOpId,
        payload: const {});
    c.demoMode = false;

    // المراجعة قبل المزامنة تستنى بدل ما تترفض وترجع الفاتورة
    // مستنية مراجعة بعد ما الإنشاء يوصل.
    final pending = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(await c.reviewInvoice(pending, true, null), isNotNull);
    expect(c.sync.isPending(inv.clientOpId!), isTrue,
        reason: 'المراجعة المرفوضة ما تشيلش عملية الإنشاء');

    expect(await c.cancelInvoice(pending, 'غلط'), isNull);
    final cancelled = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(cancelled.status, InvoiceStatus.cancelled);
    expect(cancelled.pendingSync, isFalse);
    expect(c.sync.isPending(inv.clientOpId!), isFalse,
        reason: 'عملية إنشاء الفاتورة الملغية ما تتزامنش وترجّعها حيّة');
    c.dispose();
  });

  test('review/cancel after create synced but before reload waits', () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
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
    // الإنشاء اتزامن وخرج من الطابور، بس التحديث اللي بيبدّل
    // المعرّف المحلي بمعرّف السيرفر لسه ما وصلش: المراجعة/الإلغاء
    // المباشرين بالمعرّف المحلي بيترفضوا «مش موجودة» رغم إن
    // الفاتورة موجودة على السيرفر، والإلغاء شكله فشل والفاتورة
    // تفضل حيّة للمندوب.
    c.invoices = c.invoices
        .map((i) => i.id == inv.id ? i.copyWith(pendingSync: true) : i)
        .toList();
    c.demoMode = false;
    final pending = c.invoices.firstWhere((i) => i.id == inv.id);
    expect(pending.id, pending.clientOpId);
    expect(c.sync.isPending(inv.clientOpId!), isFalse);

    final reviewErr = await c.reviewInvoice(pending, true, null);
    expect(reviewErr, contains('لسه ما اتزامنتش'));
    expect(c.invoices.firstWhere((i) => i.id == inv.id).status,
        InvoiceStatus.pending);

    final cancelErr = await c.cancelInvoice(pending, 'غلط');
    expect(cancelErr, contains('لسه ما اتزامنتش'));
    expect(c.invoices.firstWhere((i) => i.id == inv.id).status,
        InvoiceStatus.pending);
    c.dispose();
  });

  test('second queued debt adjust shifts when first adjust is rejected',
      () async {
    final c = await _demo(Role.supplier);
    final customer = c.customers.firstWhere((cu) => cu.belongsTo('demo-rep'));
    final debtBefore = customer.currentDebtPiasters;
    expect(debtBefore, greaterThan(500));
    // تعديلين دين أوفلاين ورا بعض: الأول +10000، والتاني خصم 500
    // من الرقم الشامل الأول، وهدفه المطلق معلّق ورا الأول.
    expect(
        await c.adjustCustomerDebt(
            customer: c.customerById(customer.id)!,
            newDebtPiasters: debtBefore + 10000),
        isNull);
    expect(
        await c.adjustCustomerDebt(
            customer: c.customerById(customer.id)!,
            newDebtPiasters: debtBefore + 9500),
        isNull);
    final adjusts = c.sync.pending
        .where((o) => o.type == SyncOpTypes.debtAdjust)
        .toList();
    expect(adjusts.length, 2);
    final first = adjusts.first;

    // السيرفر رفض التعديل الأول رفضًا دائمًا (اتشال من الطابور قبل
    // ما معالج الرفض يشتغل زي ما خدمة المزامنة بتعمل).
    expect(c.sync.removePendingNow(first.clientOpId), isTrue);
    c.handleSyncRejectedForTest(
        first, const SyncRejectedException('العميل اتحذف'));

    expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore - 500,
        reason: 'خصم المدير التاني يفضل، وزيادة التعديل المرفوض تتشال');
    expect(
        c.sync.pending
            .where((o) => o.type == SyncOpTypes.debtAdjust)
            .single
            .payload['new_debt_piasters'],
        debtBefore - 500,
        reason: 'هدف التعديل التاني يتحرك مع رفض الأول وإلا يرجّع دين وهمي');
    expect(
        c.ledger.any((e) => e.id == 'local-${first.clientOpId}'), isFalse,
        reason: 'قيد التعديل المرفوض ما يفضلش في دفتر العميل');
    c.dispose();
  });
}
