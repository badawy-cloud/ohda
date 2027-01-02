import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/constants/app_constants.dart';
import 'package:ohda/core/services/crash_reporting.dart';
import 'package:ohda/core/services/notification_service.dart';
import 'package:ohda/core/services/sync_service.dart';
import 'package:ohda/core/utils/arabic_search.dart';
import 'package:ohda/core/utils/money.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/data/models/catalog.dart';
import 'package:ohda/data/models/customer.dart';
import 'package:ohda/data/models/operations.dart';
import 'package:ohda/data/models/orders.dart';
import 'package:ohda/data/models/sync_op.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('فلوس قروش صحيحة', () {
    test('parse/format عربي وغربي ورفض كسور زائدة/سالب', () {
      expect(parsePiasters('12'), 1200);
      expect(parsePiasters('12.5'), 1250);
      expect(parsePiasters('12,50'), 1250);
      expect(parsePiasters('١٢٫٥٠'), 1250);
      expect(parsePiasters('۱۲٫۵۰'), 1250);
      expect(parsePiasters('12.345'), isNull);
      expect(parsePiasters('-1'), isNull);
      expect(parsePiasters('abc'), isNull);
      expect(piastersToText(1250), '12.5');
      expect(piastersToText(1200), '12');
      // سعر اختياري: فاضي صالح من غير قيمة، ومكتوب غلط مش صالح
      // عشان ما يبقاش صفر بصمت عند إنشاء المنتج.
      expect(parseOptionalPiasters(''), (valid: true, piasters: null));
      expect(parseOptionalPiasters(' ١٢٫٥٠ '), (valid: true, piasters: 1250));
      expect(parseOptionalPiasters('12.345').valid, isFalse);
      expect(parseOptionalPiasters('abc').valid, isFalse);
      // تحصيل آجل قديم مفعّل: فاضي/غلط مش صالح بدل صفر بصمت،
      // ومش مفعّل صفر دايمًا مهما كان المكتوب.
      expect(parseOldDebtCollection('', collecting: true).valid, isFalse);
      expect(parseOldDebtCollection('12.345', collecting: true).valid, isFalse);
      expect(parseOldDebtCollection('٥٠', collecting: true),
          (valid: true, piasters: 5000));
      expect(parseOldDebtCollection('12.345', collecting: false),
          (valid: true, piasters: 0));
      // دفع جزئي عند التسليم: فاضي/غلط/صفر/الإجمالي كله مش صالح
      // بدل صفر بصمت يخلي كل الطلب آجل.
      expect(parsePartialPayment('', totalPiasters: 10000).valid, isFalse);
      expect(
          parsePartialPayment('12.345', totalPiasters: 10000).valid, isFalse);
      expect(parsePartialPayment('0', totalPiasters: 10000).valid, isFalse);
      expect(parsePartialPayment('100', totalPiasters: 10000).valid, isFalse);
      expect(parsePartialPayment('٤٠', totalPiasters: 10000),
          (valid: true, piasters: 4000));
    });

    test('كود الدعوة بأرقام عربية/فارسية ومسافات يتنضّف', () {
      expect(normalizeInviteCode('nour-٢٠٢٦'), 'NOUR-2026');
      expect(normalizeInviteCode(' NOUR ۲۰۲۶ '), 'NOUR2026');
      expect(normalizeInviteCode('NOUR-2026'), 'NOUR-2026');
    });

    test('الإيميل بأرقام عربية/فارسية وحروف كبيرة ومسافات يتنضّف', () {
      expect(normalizeEmail('Ahmed٢٠٢٦@Gmail.com'), 'ahmed2026@gmail.com');
      expect(normalizeEmail(' ahmed۲۰۲۶ @gmail.com '), 'ahmed2026@gmail.com');
      expect(normalizeEmail('ahmed2026@gmail.com'), 'ahmed2026@gmail.com');
      // إيميل ناقص يترفض محليًا قبل دعوة متفائلة/خطأ إنجليزي.
      expect(isValidEmail('ahmed٢٠٢٦@gmail.com'), isTrue);
      expect(isValidEmail('ahmed@gmail'), isFalse);
      expect(isValidEmail('ahmedgmail.com'), isFalse);
      expect(isValidEmail(''), isFalse);
      expect(isValidEmail('@gmail.com'), isFalse);
    });

    test('ترتيب خط السير الغلط ما يبقاش صفر بصمت', () {
      expect(parseRouteOrder(''), 0);
      expect(parseRouteOrder('٥'), 5);
      expect(parseRouteOrder('٣أ'), isNull);
      expect(parseRouteOrder('1.5'), isNull);
      expect(parseRouteOrder('-2'), isNull);
    });

    test('قطع/دستات الكرتونة الغلط ما تتجاهلش بصمت', () {
      expect(parseCartonCounts('٣٦', '').pieces, 36);
      expect(parseCartonCounts('', '٢٫٥').dozens, 2.5);
      expect(parseCartonCounts('', '').valid, isTrue);
      expect(parseCartonCounts('٣٦أ', '3').valid, isFalse);
      expect(parseCartonCounts('36', 'تلاتة').valid, isFalse);
      expect(parseCartonCounts('0', '').valid, isFalse);
      expect(parseCartonCounts('', '-2').valid, isFalse);
    });

    test('دفع كاش/تحويل/آجل/جزئي', () {
      expect(
          PaymentTypes.derive(
              totalPiasters: 1000, paidPiasters: 1000, channel: 'cash'),
          'cash');
      expect(
          PaymentTypes.derive(
              totalPiasters: 1000, paidPiasters: 1000, channel: 'transfer'),
          'transfer');
      expect(
          PaymentTypes.derive(totalPiasters: 1000, paidPiasters: 0), 'credit');
      expect(PaymentTypes.derive(totalPiasters: 1000, paidPiasters: 400),
          'partial');
    });
  });

  group('وحدات وتسعير سيرفر', () {
    test('دستة 12 دايمًا وكرتونة حسب الصنف', () {
      expect(ProductUnit.normalizePieces('دستة', 99), 12);
      expect(ProductUnit.normalizePieces('قطعة', 99), 1);
      expect(ProductUnit.normalizePieces('كرتونة', 24), 24);
    });

    test('بند RPC بلا سعر ولا خصم', () {
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u1',
        unitName: 'كرتونة',
        quantity: 2,
        piecesPerUnit: 24,
        unitPricePiasters: 9500,
      );
      expect(item.baseQuantity, 48);
      expect(item.toRpcJson(), {
        'product_id': 'p1',
        'unit_id': 'u1',
        'quantity_units': 2,
      });
      expect(item.toRpcJson().keys, isNot(contains('discount')));
      expect(item.toRpcJson().keys, isNot(contains('price_piasters')));
    });
  });

  group('طابور مزامنة drift', () {
    test('FIFO صارم ورفض ظاهر ويكمل وidempotent enqueue', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final seen = <String>[];
      final sync = SyncService(
        db: db,
        notifyOnReject: false,
        connectivityStream: const Stream.empty(),
        executor: (op) async {
          seen.add(op.type);
          if (op.type == 'bad') {
            throw const SyncRejectedException('مرفوضة للاختبار');
          }
        },
      );
      addTearDown(sync.dispose);
      await sync.start();
      final a = await sync.enqueue(
          type: 'first', payload: const {}, clientOpId: 'op-a');
      final dup = await sync.enqueue(
          type: 'first', payload: const {}, clientOpId: 'op-a');
      expect(dup.clientOpId, a.clientOpId);
      await sync.enqueue(type: 'bad', payload: const {}, clientOpId: 'op-b');
      await sync.enqueue(type: 'last', payload: const {}, clientOpId: 'op-c');
      for (var i = 0; i < 50 && sync.pending.isNotEmpty; i++) {
        await sync.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(seen, ['first', 'bad', 'last']);
      expect(sync.pending, isEmpty);
      expect(sync.rejected.single.clientOpId, 'op-b');
      expect(sync.rejected.single.lastError, contains('مرفوضة'));
      expect((await db.loadSyncOps()).single.status, SyncStatus.rejected);
    });

    test('إعادة محاولة المرفوضة تمشي بعد العمليات الأحدث منها', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final seen = <String>[];
      var collectRejected = true;
      var saleBlocked = true;
      final sync = SyncService(
        db: db,
        notifyOnReject: false,
        connectivityStream: const Stream.empty(),
        executor: (op) async {
          seen.add(op.type);
          if (op.type == 'collect' && collectRejected) {
            collectRejected = false;
            throw const SyncRejectedException('التحصيل أكبر من الدين');
          }
          if (op.type == 'sale' && saleBlocked) {
            throw StateError('offline');
          }
        },
      );
      addTearDown(sync.dispose);
      await sync.start();
      // تحصيل اترفض لأن الدين لسه ما اتسجلش، وبعده بيع آجل معلّق
      // هو اللي هيعمل الدين — إعادة التحصيل لازم تمشي بعد البيع،
      // مش ترجع برقمها القديم وتقفز قبله فتترفض تاني.
      await sync.enqueue(
          type: 'collect', payload: const {}, clientOpId: 'op-collect');
      for (var i = 0; i < 50 && sync.rejected.isEmpty; i++) {
        await sync.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(sync.rejected.single.clientOpId, 'op-collect');
      await sync.enqueue(
          type: 'sale', payload: const {}, clientOpId: 'op-sale');
      await sync.retryRejected('op-collect');
      expect(sync.pending.map((o) => o.type), ['sale', 'collect']);
      saleBlocked = false;
      for (var i = 0; i < 50 && sync.pending.isNotEmpty; i++) {
        await sync.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(sync.pending, isEmpty);
      expect(seen.sublist(seen.length - 2), ['sale', 'collect']);
    });

    test('خطأ عابر يقف عند الرأس ولا يتخطى الترتيب', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final seen = <String>[];
      var fail = true;
      final sync = SyncService(
        db: db,
        notifyOnReject: false,
        connectivityStream: const Stream.empty(),
        executor: (op) async {
          seen.add(op.type);
          if (fail && op.type == 'first') throw StateError('offline');
        },
      );
      addTearDown(sync.dispose);
      await sync.start();
      await sync.enqueue(type: 'first', payload: const {}, clientOpId: 'a');
      await sync.enqueue(type: 'second', payload: const {}, clientOpId: 'b');
      await sync.flush();
      // الرأس العابر يوقف الطابور: الثاني ما يتنفذش قبله أبدًا
      // (مؤقّت backoff ممكن يعيد محاولة الرأس أثناء الاختبار)
      expect(seen, isNot(contains('second')));
      expect(sync.pending.map((o) => o.type), ['first', 'second']);
      fail = false;
      for (var i = 0; i < 50 && sync.pending.isNotEmpty; i++) {
        await sync.flush();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(seen.last, 'second');
      expect(sync.pending, isEmpty);
    });

    test('إلغاء عملية أثناء إرسالها لا يحذف العملية اللي بعدها', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      late SyncService sync;
      final seen = <String>[];
      sync = SyncService(
        db: db,
        notifyOnReject: false,
        connectivityStream: const Stream.empty(),
        executor: (op) async {
          seen.add(op.clientOpId);
          if (op.clientOpId == 'a') sync.removePendingNow('a');
        },
      );
      addTearDown(sync.dispose);
      await sync.start();
      await sync.enqueue(type: 'first', payload: const {}, clientOpId: 'a');
      await sync.enqueue(type: 'second', payload: const {}, clientOpId: 'b');
      for (var i = 0; i < 50 && sync.pending.isNotEmpty; i++) {
        await sync.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(seen, ['a', 'b']);
      expect(sync.pending, isEmpty);
    });

    test('عملية مندوب ما تتنفذش ولا تظهر تحت حساب مندوب تاني', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final seen = <String>[];
      var offline = true;
      final sync = SyncService(
        db: db,
        notifyOnReject: false,
        connectivityStream: const Stream.empty(),
        executor: (op) async {
          if (offline) throw StateError('offline');
          seen.add(op.clientOpId);
        },
      );
      addTearDown(sync.dispose);
      await sync.start();
      // المندوب الأول يعمل عملية أوفلاين وبعدين يخرج.
      sync.setCurrentOwner('rep-1');
      await sync.enqueue(
          type: 'order', payload: const {}, clientOpId: 'op-rep1');
      await sync.flush();
      sync.setCurrentOwner(null);
      offline = false;
      await sync.flush();
      expect(seen, isEmpty);
      expect(sync.pending, isEmpty);
      expect(sync.state.pendingCount, 0);
      // مندوب تاني يدخل على نفس الجهاز: عمليته هو بس اللي تمشي،
      // وعملية الأول تفضل محفوظة ومش ظاهرة له.
      sync.setCurrentOwner('rep-2');
      await sync.enqueue(
          type: 'order', payload: const {}, clientOpId: 'op-rep2');
      for (var i = 0; i < 50 && seen.isEmpty; i++) {
        await sync.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(seen, ['op-rep2']);
      expect(sync.pending, isEmpty);
      expect((await db.loadSyncOps()).map((o) => o.clientOpId), ['op-rep1']);
      // الأول يرجع: عمليته تتزامن تحت حسابه هو.
      sync.setCurrentOwner('rep-1');
      expect(sync.pending.map((o) => o.clientOpId), ['op-rep1']);
      for (var i = 0; i < 50 && sync.pending.isNotEmpty; i++) {
        await sync.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(seen, ['op-rep2', 'op-rep1']);
      expect(sync.pending, isEmpty);
    });

    test('صورة فاتورة مندوب ما تترفعش ولا تظهر تحت حساب مندوب تاني', () async {
      final tempDir =
          await Directory.systemTemp.createTemp('ohda-image-owner-');
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );
      final db = AppDatabase.memory();
      addTearDown(db.close);
      var offline = true;
      final uploaded = <String>[];
      final sync = SyncService(
        db: db,
        notifyOnReject: false,
        connectivityStream: const Stream.empty(),
        imageExecutor: (op) async {
          if (offline) throw StateError('offline');
          uploaded.add(op.id);
        },
      );
      addTearDown(sync.dispose);
      await sync.start();
      // المندوب الأول يصوّر فاتورة أوفلاين وبعدين يخرج. الصورة
      // بتتختم بصاحبها نفسه، مش بتتستنتج من العملية المرتبطة.
      sync.setCurrentOwner('rep-1');
      final image = await sync.enqueueImage(
        kind: 'invoice',
        storagePath: 'biz/rep-1/inv.jpg',
        bytes: Uint8List.fromList([1, 2, 3]),
        linkedOpId: 'op-gone',
      );
      await sync.flushImages();
      expect(uploaded, isEmpty);
      expect((await db.loadImageOps()).single.ownerUserId, 'rep-1');
      sync.setCurrentOwner(null);
      offline = false;
      // مندوب تاني يدخل على نفس الجهاز: الصورة مش بتاعته،
      // ما تترفعش تحت حسابه ولا تظهر له.
      sync.setCurrentOwner('rep-2');
      await sync.flushImages();
      expect(uploaded, isEmpty);
      expect(sync.pendingImages, isEmpty);
      expect(sync.state.pendingImages, 0);
      expect((await db.loadImageOps()).single.id, image.id);
      // الأول يرجع: صورته تترفع تحت حسابه هو.
      sync.setCurrentOwner('rep-1');
      for (var i = 0; i < 50 && uploaded.isEmpty; i++) {
        await sync.flushImages();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(uploaded, [image.id]);
      expect(sync.pendingImages, isEmpty);
      expect(await db.loadImageOps(), isEmpty);
    });

    test('صورة مرفوضة نهائيًا ما تقفلش اللي وراها وبتبلّغ المتجر', () async {
      final tempDir =
          await Directory.systemTemp.createTemp('ohda-image-reject-');
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => tempDir.path,
      );
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final uploaded = <String>[];
      final rejected = <String>[];
      final sync = SyncService(
        db: db,
        notifyOnReject: false,
        connectivityStream: const Stream.empty(),
        imageExecutor: (op) async {
          if (op.storagePath.contains('big')) {
            throw const SyncRejectedException('الصورة أكبر من الحد المسموح');
          }
          uploaded.add(op.id);
        },
      );
      addTearDown(sync.dispose);
      sync.onImageRejected = (op, error) => rejected.add(op.id);
      await sync.start();
      final big = await sync.enqueueImage(
        kind: 'expense',
        storagePath: 'biz/big.jpg',
        bytes: Uint8List.fromList([1]),
        linkedOpId: 'exp-1',
      );
      final ok = await sync.enqueueImage(
        kind: 'invoice',
        storagePath: 'biz/ok.jpg',
        bytes: Uint8List.fromList([2]),
        linkedOpId: 'inv-1',
      );
      for (var i = 0; i < 50 && sync.pendingImages.isNotEmpty; i++) {
        await sync.flushImages();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(rejected, [big.id]);
      expect(uploaded, [ok.id]);
      expect(sync.pendingImages, isEmpty);
    });

    test('كاش جلسة/لقطة في drift', () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      await db.putCache(CacheKeys.session, {'user_id': 'u1'});
      expect(await db.getCache<Map<String, dynamic>>(CacheKeys.session),
          {'user_id': 'u1'});
      await db.deleteCache(CacheKeys.session);
      expect(await db.getCache(CacheKeys.session), isNull);
    });
  });

  group('قواعد ميدانية demo', () {
    Future<AppController> demo(Role role) async {
      SharedPreferences.setMockInitialValues({});
      final c = AppController(database: AppDatabase.memory());
      await c.enterDemoForTest(role);
      return c;
    }

    test('تحصيل اترفض في المزامنة: الدين يرجع والكاش ما يزيدش', () async {
      final c = await demo(Role.rep);
      final customer =
          c.customers.firstWhere((cu) => cu.currentDebtPiasters >= 1000);
      final debtBefore = customer.currentDebtPiasters;
      final totalsBefore = c.dayTotals(c.me!.userId, cairoNow());
      final summaryBefore = c.todaySummary(c.me!.userId);

      expect(
          await c.collectCustomerDebt(customer: customer, amountPiasters: 1000),
          isNull);
      final movement = c.movements.first;
      expect(movement.type, MovementType.collection);
      expect(
          c.customerById(customer.id)!.currentDebtPiasters, debtBefore - 1000);

      c.handleSyncRejectedForTest(
        SyncOp(
          clientOpId: movement.clientOpId!,
          type: SyncOpTypes.collection,
          payload: {'customer_id': customer.id, 'amount_piasters': 1000},
          createdAt: DateTime.now(),
        ),
        const SyncRejectedException('التحصيل أكبر من الدين'),
      );

      expect(c.customerById(customer.id)!.currentDebtPiasters, debtBefore);
      final rejected =
          c.movements.firstWhere((m) => m.clientOpId == movement.clientOpId);
      expect(rejected.isSyncRejected, isTrue);
      expect(rejected.pendingSync, isFalse);
      expect(c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'],
          totalsBefore['cash_piasters'],
          reason: 'كاش تحصيل مرفوض ما يدخلش تقفيل اليوم');
      expect(c.todaySummary(c.me!.userId)['collected'],
          summaryBefore['collected']);
    });

    test('صورة مرفوضة نهائيًا: المسار المكسور يتمسح محليًا ومن العملية',
        () async {
      final c = await demo(Role.rep);
      final now = DateTime.now();
      c.expenses = [
        Expense(
          id: 'exp-img',
          repId: c.me!.userId,
          category: 'fuel',
          amountPiasters: 5000,
          imagePath: 'biz/expenses/exp-img.jpg',
          expenseDate: now,
          clientOpId: 'exp-img',
          createdAt: now,
          pendingSync: true,
          imagePending: true,
        ),
        ...c.expenses,
      ];
      c.invoices = [
        Invoice(
          id: 'inv-img',
          repId: c.me!.userId,
          shopName: 'محل',
          settlementStatus: 'unsettled',
          date: now,
          imagePath: 'biz/rep/inv-img.jpg',
          clientOpId: 'inv-img',
          totalPiasters: 10000,
          paidPiasters: 0,
          pendingSync: true,
        ),
        ...c.invoices,
      ];
      c.sync.enqueueNow(
        type: SyncOpTypes.expense,
        clientOpId: 'exp-img',
        payload: {'image_path': 'biz/expenses/exp-img.jpg'},
      );
      c.sync.enqueueNow(
        type: SyncOpTypes.invoice,
        clientOpId: 'inv-img',
        payload: {'image_path': 'biz/rep/inv-img.jpg'},
      );

      c.handleImageRejectedForTest(
        ImageOp(
          id: 'img-1',
          kind: 'expense',
          storagePath: 'biz/expenses/exp-img.jpg',
          localPath: '/tmp/exp-img.jpg',
          linkedOpId: 'exp-img',
          createdAt: now,
        ),
        const SyncRejectedException('رفع الصورة اترفض'),
      );
      c.handleImageRejectedForTest(
        ImageOp(
          id: 'img-2',
          kind: 'invoice',
          storagePath: 'biz/rep/inv-img.jpg',
          localPath: '/tmp/inv-img.jpg',
          linkedOpId: 'inv-img',
          createdAt: now,
        ),
        const SyncRejectedException('رفع الصورة اترفض'),
      );

      final expense = c.expenses.firstWhere((e) => e.id == 'exp-img');
      expect(expense.imagePending, isFalse);
      expect(expense.imagePath, isNull,
          reason: 'زر صورة إيصال مكسور ما يفضلش ظاهر بعد رفض الرفع');
      final invoice = c.invoices.firstWhere((i) => i.id == 'inv-img');
      expect(invoice.imagePath, isNull,
          reason: 'فاتورة المحل ما تشاورش على صورة ما اترفعتش');
      for (final op in c.sync.pending) {
        expect(op.payload['image_path'], isNull,
            reason: 'العملية المعلّقة ما تبعتش مسار صورة مرفوضة للسيرفر');
      }
    });

    test('تحصيل لا يتجاوز الدين وطلب جزئي وتحصيل قديم منفصل', () async {
      final c = await demo(Role.rep);
      final customer = c.customerById('c1')!;
      expect(
          await c.collectCustomerDebt(
              customer: customer, amountPiasters: 85001),
          isNotNull);
      final item = OrderItem(
        productId: 'p1',
        productUnitId: 'u1',
        productName: 'مياه',
        unitName: 'كرتونة',
        quantity: 1,
        piecesPerUnit: 24,
        unitPricePiasters: 9500,
      );
      expect(
          await c.submitCustomerOrder(
            customer: customer,
            items: [item],
            paymentChannel: PaymentTypes.transfer,
            paidPiasters: 4500,
            oldDebtCollectionPiasters: 85001,
          ),
          isNotNull);
      expect(
          await c.submitCustomerOrder(
            customer: customer,
            items: [item],
            paymentChannel: PaymentTypes.transfer,
            paidPiasters: 4500,
            oldDebtCollectionPiasters: 5000,
          ),
          isNull);
      final order = c.orders.first;
      expect(order.paymentType, PaymentTypes.partial);
      expect(order.paidPiasters, 4500);
      expect(order.oldDebtCollectedPiasters, 5000);
      expect(order.cashCollectedPiasters, 9500);
      expect(c.customerById('c1')!.currentDebtPiasters, 85000 + 5000 - 5000);
    });

    test('إلغاء طلب دينه اتحصّل يرفض لو الدين يبقى سالب', () async {
      final c = await demo(Role.rep);
      final customer = c.customerById('c3')!;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      await c.submitCustomerOrder(
          customer: customer,
          items: [item],
          paymentChannel: PaymentTypes.cash,
          paidPiasters: 0);
      final order = c.orders.first;
      await c.collectCustomerDebt(
          customer: c.customerById('c3')!, amountPiasters: 500);
      expect(await c.cancelCustomerOrder(order), isNotNull);
      expect(c.orders.first.isCancelled, isFalse);
    });

    test('نسخة قديمة: إلغاء وتعديل وتحصيل ما يتكرروش', () async {
      final c = await demo(Role.rep);
      final staleCustomer = c.customerById('c3')!;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      await c.submitCustomerOrder(
          customer: staleCustomer,
          items: [item],
          paymentChannel: PaymentTypes.cash,
          paidPiasters: 0);
      final staleOrder = c.orders.first;
      final customerWithOrder = c.customerById('c3')!;
      final debtWithOrder = customerWithOrder.currentDebtPiasters;
      // إلغاء ناجح، وبعده نفس النسخة القديمة ما تلغيش تاني ولا
      // تعدّل الطلب الملغي وترجّعه.
      expect(await c.cancelCustomerOrder(staleOrder), isNull);
      final debtAfterCancel = c.customerById('c3')!.currentDebtPiasters;
      expect(debtAfterCancel, debtWithOrder - 500);
      expect(await c.cancelCustomerOrder(staleOrder), isNotNull);
      expect(
          await c.editCustomerOrder(
              order: staleOrder,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500,
              note: 'سبب'),
          isNotNull);
      expect(c.orders.first.isCancelled, isTrue);
      expect(c.customerById('c3')!.currentDebtPiasters, debtAfterCancel);
      // تحصيل بحد نسخة قديمة قبل ما الدين يقل ما يعدّيش الدين الحالي.
      expect(
          await c.collectCustomerDebt(
              customer: customerWithOrder, amountPiasters: debtWithOrder),
          isNotNull);
      expect(c.customerById('c3')!.currentDebtPiasters, debtAfterCancel);
    });

    test('نسخة قديمة: إنشاء طلب وتوصيل بالحالة الحالية للعميل والمندوب',
        () async {
      final c = await demo(Role.rep);
      final stale = c.customerById('c1')!;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      // الدين قلّ بعد فتح الشاشة: تحصيل قديم بحد النسخة القديمة يترفض.
      await c.collectCustomerDebt(customer: stale, amountPiasters: 80000);
      expect(
          await c.submitCustomerOrder(
              customer: stale,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500,
              oldDebtCollectionPiasters: 80000),
          isNotNull);
      // عميل اتمسح من القائمة ما يتعملوش طلب.
      c.customers = c.customers.where((e) => e.id != 'c1').toList();
      expect(
          await c.submitCustomerOrder(
              customer: stale,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500),
          isNotNull);

      final manager = await demo(Role.supplier);
      final staleCustomer = manager.customerById('c4')!;
      // مندوب مش موجود في النشاط ما يعدّيش.
      expect(
          await manager.createDeliveryOrder(
              customer: staleCustomer, repId: 'ghost-rep', items: [item]),
          isNotNull);
      // إسناد العميل اتغيّر بعد فتح الشاشة: التوصيل لصاحبه الحالي بس.
      manager.customers = manager.customers
          .map((e) => e.id == 'c4' ? e.copyWith(assignedRepId: 'demo-rep') : e)
          .toList();
      expect(
          await manager.createDeliveryOrder(
              customer: staleCustomer, repId: 'demo-rep2', items: [item]),
          isNotNull);
    });

    test('نسخة قديمة: بيع بسعر اتغيّر أو صنف موقوف ما يتسجلش', () async {
      final c = await demo(Role.rep);
      final customer = c.customerById('c3')!;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        productName: 'مياه',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      final ordersBefore = c.orders.length;
      final debtBefore = customer.currentDebtPiasters;
      // السعر اتغيّر بعد اختيار البند: السيرفر يسعّر بنفسه، فالتسجيل
      // المحلي بالسعر القديم كان هيطلع إجمالي ومدفوع غير الحقيقي.
      c.productUnits = c.productUnits
          .map((u) => u.id == 'u3'
              ? ProductUnit(
                  id: u.id,
                  productId: u.productId,
                  unitName: u.unitName,
                  piecesPerUnit: u.piecesPerUnit,
                  pricePiasters: 600)
              : u)
          .toList();
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500),
          isNotNull);
      // صنف اتوقف بعد فتح الشاشة.
      c.productUnits = c.productUnits
          .map((u) => u.id == 'u3'
              ? ProductUnit(
                  id: u.id,
                  productId: u.productId,
                  unitName: u.unitName,
                  piecesPerUnit: u.piecesPerUnit,
                  pricePiasters: 500)
              : u)
          .toList();
      c.products = c.products
          .map((p) => p.id == 'p1' ? p.copyWith(active: false) : p)
          .toList();
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500),
          isNotNull);
      expect(c.orders.length, ordersBefore);
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore);
      // البيع الصح بالسعر الحالي لسه بيعدي.
      c.products = c.products
          .map((p) => p.id == 'p1' ? p.copyWith(active: true) : p)
          .toList();
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500),
          isNull);
      expect(c.orders.length, ordersBefore + 1);
    });

    test('تحميل عربية: مندوب موقوف أو صنف موقوف ما يتحمّلش', () async {
      final manager = await demo(Role.supplier);
      const loadItem = LoadItem(
          productId: 'p1',
          quantity: 48,
          unitId: 'u1',
          unitName: 'كرتونة',
          quantityUnits: 2);
      final loadsBefore = manager.loads.length;
      // مندوب مش موجود في النشاط.
      expect(
          await manager.createLoad('ghost-rep', [loadItem], null), isNotNull);
      // مندوب اتوقف بعد فتح الشاشة.
      manager.members = manager.members
          .map((m) => m.userId == 'demo-rep' ? m.copyWith(active: false) : m)
          .toList();
      expect(await manager.createLoad('demo-rep', [loadItem], null), isNotNull);
      manager.members = manager.members
          .map((m) => m.userId == 'demo-rep' ? m.copyWith(active: true) : m)
          .toList();
      // صنف اتوقف، وكمية صفر، وقطع مش مطابقة لمعامل الوحدة الحالي.
      final p1 = manager.productById('p1')!;
      manager.products = manager.products
          .map((p) => p.id == 'p1' ? p.copyWith(active: false) : p)
          .toList();
      expect(await manager.createLoad('demo-rep', [loadItem], null), isNotNull);
      manager.products =
          manager.products.map((p) => p.id == 'p1' ? p1 : p).toList();
      expect(
          await manager.createLoad(
              'demo-rep',
              const [
                LoadItem(
                    productId: 'p1',
                    quantity: 0,
                    unitId: 'u1',
                    unitName: 'كرتونة',
                    quantityUnits: 0)
              ],
              null),
          isNotNull);
      expect(
          await manager.createLoad(
              'demo-rep',
              const [
                LoadItem(
                    productId: 'p1',
                    quantity: 10,
                    unitId: 'u1',
                    unitName: 'كرتونة',
                    quantityUnits: 2)
              ],
              null),
          isNotNull);
      expect(manager.loads.length, loadsBefore);
      // التحميل الصح لسه بيعدي.
      expect(await manager.createLoad('demo-rep', [loadItem], null), isNull);
      expect(manager.loads.length, loadsBefore + 1);
      expect(manager.loads.first.repId, 'demo-rep');
    });

    test('توصيل منفصل لا يخصم عهدة وملغي لا يسلّم وإسناد عميل', () async {
      final manager = await demo(Role.supplier);
      final unassigned = const Customer(
          id: 'cx', businessId: 'demo-biz', name: 'عميل غير مسند');
      manager.customers = [unassigned, ...manager.customers];
      const item = OrderItem(
        productId: 'p3',
        productUnitId: 'u6',
        unitName: 'كرتونة',
        quantity: 1,
        piecesPerUnit: 24,
        unitPricePiasters: 18000,
      );
      expect(
          await manager.createDeliveryOrder(
              customer: manager.customerById('c4')!,
              repId: 'demo-rep',
              items: [item]),
          isNotNull); // c4 لdemo-rep2
      expect(
          await manager.createDeliveryOrder(
              customer: unassigned, repId: 'demo-rep', items: [item]),
          isNull);
      expect(manager.customerById('cx')!.assignedRepId, 'demo-rep');

      final rep = await demo(Role.rep);
      final before = rep.balance('demo-rep', 'p3');
      final delivery = rep.deliveryOrders.firstWhere((d) => d.id == 'd1');
      expect(
          await rep.deliverDeliveryOrder(
              order: delivery,
              paymentChannel: PaymentTypes.cash,
              paidPiasters: delivery.totalPiasters),
          isNull);
      expect(rep.balance('demo-rep', 'p3'), before);
      final cancelled = delivery.copyWith(status: 'cancelled');
      expect(
          await rep.deliverDeliveryOrder(
              order: cancelled,
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNotNull);
      // تسليم تاني بنفس النسخة القديمة ما يزوّدش دين العميل مرة تانية.
      final debtBefore =
          rep.customerById(delivery.customerId)!.currentDebtPiasters;
      expect(
          await rep.deliverDeliveryOrder(
              order: delivery,
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNotNull);
      expect(rep.customerById(delivery.customerId)!.currentDebtPiasters,
          debtBefore);
      // وطلب اتسلّم ما يتلغيش من المدير بنسخة قديمة.
      manager.deliveryOrders = manager.deliveryOrders
          .map((d) => d.id == delivery.id ? d.copyWith(status: 'delivered') : d)
          .toList();
      expect(await manager.cancelDeliveryOrder(delivery), isNotNull);
      expect(
          manager.deliveryOrders.firstWhere((d) => d.id == delivery.id).status,
          'delivered');
    });

    test('رصيد افتتاحي أي حد وتعديل دين بعد الإنشاء مدير/سوبر فقط', () async {
      final rep = await demo(Role.rep);
      expect(
          await rep.saveCustomer(
              const Customer(id: '', businessId: 'demo-biz', name: 'جديد'),
              openingDebtPiasters: 12345),
          isNull);
      final created = rep.customers.firstWhere((cu) => cu.name == 'جديد');
      expect(created.currentDebtPiasters, 12345);
      expect(created.assignedRepId, 'demo-rep');
      expect(
          await rep.adjustCustomerDebt(customer: created, newDebtPiasters: 1),
          isNotNull);
      final manager = await demo(Role.supplier);
      final stale = manager.customerById('c1')!;
      expect(
          await manager.adjustCustomerDebt(
              customer: stale, newDebtPiasters: 80000),
          isNull);
      // تعديل تاني بنفس النسخة القديمة: الفرق يتحسب من الدين الحالي
      // (80000) مش من نسخة الشاشة، وإلا الرصيد المحلي يطلع غلط.
      expect(
          await manager.adjustCustomerDebt(
              customer: stale, newDebtPiasters: 90000),
          isNull);
      expect(manager.customerById('c1')!.currentDebtPiasters, 90000);
      // عميل اتمسح بعد ما الشاشة فتحت ما يتعدّلش دينه.
      expect(
          await manager.adjustCustomerDebt(
              customer: const Customer(
                  id: 'gone', businessId: 'demo-biz', name: 'راح'),
              newDebtPiasters: 100),
          isNotNull);
      // تعديل بيانات العميل بنسخة قديمة ما يرجّعش الدين لرقمه
      // القديم، وعميل اتمسح ما يرجعش للحياة بالتعديل.
      expect(await manager.saveCustomer(stale.copyWith(name: 'السلام الجديد')),
          isNull);
      expect(manager.customerById('c1')!.name, 'السلام الجديد');
      expect(manager.customerById('c1')!.currentDebtPiasters, 90000);
      expect(
          await manager.saveCustomer(
              const Customer(id: 'gone', businessId: 'demo-biz', name: 'راح')),
          isNotNull);
      expect(manager.customerById('gone'), isNull);
      // المندوب بيعدّل الاسم بس: إسناد/تفعيل غيّره المدير بعد ما
      // الشاشة فتحت ما يرجعش لنسخة المندوب القديمة.
      final repStale = rep.customerById('c1')!;
      rep.customers = rep.customers
          .map((cu) => cu.id == 'c1'
              ? cu.copyWith(assignedRepId: 'demo-rep2', active: false)
              : cu)
          .toList();
      expect(await rep.saveCustomer(repStale.copyWith(name: 'اسم من المندوب')),
          isNull);
      expect(rep.customerById('c1')!.name, 'اسم من المندوب');
      expect(rep.customerById('c1')!.assignedRepId, 'demo-rep2');
      expect(rep.customerById('c1')!.active, isFalse);
      // إسناد عميل جديد لمندوب موقوف/متشال يترفض محليًا بدل ما
      // يتحفظ ويضيع عند رفض السيرفر في المزامنة، والمندوب ما
      // يسندش عميله الجديد لحد تاني.
      manager.members = manager.members
          .map((m) => m.userId == 'demo-rep2' ? m.copyWith(active: false) : m)
          .toList();
      expect(
          await manager.saveCustomer(const Customer(
              id: '',
              businessId: 'demo-biz',
              name: 'لموقوف',
              assignedRepId: 'demo-rep2')),
          isNotNull);
      expect(manager.customers.any((cu) => cu.name == 'لموقوف'), isFalse);
      expect(
          await manager.saveCustomer(const Customer(
              id: '',
              businessId: 'demo-biz',
              name: 'لمتشال',
              assignedRepId: 'gone-rep')),
          isNotNull);
      expect(
          await rep.saveCustomer(const Customer(
              id: '',
              businessId: 'demo-biz',
              name: 'لغيري',
              assignedRepId: 'demo-rep2')),
          isNotNull);
      // تغيير إسناد موجود لموقوف يترفض، لكن تعديل الاسم من غير
      // تغيير الإسناد يعدّي حتى لو المندوب الحالي اتوقف.
      final c1 = manager.customerById('c1')!;
      expect(
          await manager.saveCustomer(c1.copyWith(assignedRepId: 'demo-rep2')),
          isNotNull);
      manager.members = manager.members
          .map((m) =>
              m.userId == c1.assignedRepId ? m.copyWith(active: false) : m)
          .toList();
      expect(await manager.saveCustomer(c1.copyWith(name: 'اسم بعد الوقف')),
          isNull);
      expect(manager.customerById('c1')!.name, 'اسم بعد الوقف');
    });

    test('تعديل عميل إنشاؤه لسه في طابور المزامنة يعدّل عملية الإنشاء',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      // عملية واقفة في أول الطابور (أوفلاين) فإنشاء العميل يفضل
      // معلّق وراها وما يوصلش السيرفر.
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      expect(
          await c.saveCustomer(const Customer(
              id: '',
              businessId: 'demo-biz',
              name: 'اسم قديم',
              phone: '01000000000')),
          isNull);
      final created = c.customers.firstWhere((cu) => cu.name == 'اسم قديم');
      expect(created.pendingSync, isTrue);
      // التعديل قبل المزامنة كان تحديثًا مباشرًا على صف مش موجود
      // على السيرفر: ينجح شكليًا وبعدين الإنشاء يتزامن بالقديم.
      expect(
          await c.saveCustomer(
              created.copyWith(name: 'اسم جديد', phone: '01111111111')),
          isNull);
      final op = c.sync.pending
          .firstWhere((o) => o.type == SyncOpTypes.customer);
      expect(op.payload['name'], 'اسم جديد');
      expect(op.payload['phone'], '01111111111');
      expect(c.customerById(created.id)!.name, 'اسم جديد');
      gate.complete();
    });

    test('رفض إنشاء عميل يشيل طلبه المعلّق ويرجع دينه وكاشه', () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      // عملية واقفة في أول الطابور (أوفلاين) فإنشاء العميل وطلبه
      // يفضلوا معلّقين وراها وما يوصلوا السيرفر.
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      expect(
          await c.saveCustomer(const Customer(
              id: '', businessId: 'demo-biz', name: 'عميل سريع')),
          isNull);
      final created = c.customers.firstWhere((cu) => cu.name == 'عميل سريع');
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      expect(
          await c.submitCustomerOrder(
              customer: created,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 200),
          isNull);
      final order = c.orders.first;
      expect(c.customerById(created.id)!.currentDebtPiasters, 300);
      final totalsBefore = c.dayTotals('demo-rep', cairoNow());

      // السيرفر رفض إنشاء العميل نفسه رفضًا دائمًا.
      c.handleSyncRejectedForTest(
        SyncOp(
          clientOpId: created.id,
          type: SyncOpTypes.customer,
          payload: {'customer_id': created.id},
          createdAt: DateTime.now(),
        ),
        const SyncRejectedException('العميل مرفوض'),
      );

      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.order), isEmpty,
          reason: 'طلب عميل ما وصلش السيرفر ما يتزامنش وراه');
      final cancelled = c.orders.firstWhere((o) => o.id == order.id);
      expect(cancelled.isCancelled, isTrue);
      expect(cancelled.pendingSync, isFalse);
      expect(c.customerById(created.id)!.currentDebtPiasters, 0,
          reason: 'دين الطلب يتشال مع رفض إنشاء العميل فورًا');
      expect(c.dayTotals('demo-rep', cairoNow())['cash_piasters'],
          (totalsBefore['cash_piasters'] as int) - 200,
          reason: 'كاش طلب عميل مرفوض إنشاؤه ما يدخلش تقفيل اليوم');
      gate.complete();
    });

    test('رفض إنشاء عميل يشيل تحصيله المعلّق ويصفّر رصيده الافتتاحي',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      // عملية واقفة في أول الطابور (أوفلاين) فإنشاء العميل برصيده
      // الافتتاحي وتحصيله يفضلوا معلّقين وراها.
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      expect(
          await c.saveCustomer(
              const Customer(
                  id: '', businessId: 'demo-biz', name: 'عميل برصيد'),
              openingDebtPiasters: 1000),
          isNull);
      final created = c.customers.firstWhere((cu) => cu.name == 'عميل برصيد');
      expect(created.currentDebtPiasters, 1000);
      expect(
          await c.collectCustomerDebt(customer: created, amountPiasters: 400),
          isNull);
      expect(c.customerById(created.id)!.currentDebtPiasters, 600);
      final totalsBefore = c.dayTotals('demo-rep', cairoNow());

      // السيرفر رفض إنشاء العميل نفسه رفضًا دائمًا.
      c.handleSyncRejectedForTest(
        SyncOp(
          clientOpId: created.id,
          type: SyncOpTypes.customer,
          payload: {'customer_id': created.id},
          createdAt: DateTime.now(),
        ),
        const SyncRejectedException('العميل مرفوض'),
      );

      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.collection),
          isEmpty,
          reason: 'تحصيل عميل ما وصلش السيرفر ما يتزامنش وراه');
      expect(c.customerById(created.id)!.currentDebtPiasters, 0,
          reason: 'رصيد افتتاحي لعميل مرفوض إنشاؤه ما يفضلش ظاهر');
      expect(c.dayTotals('demo-rep', cairoNow())['cash_piasters'],
          (totalsBefore['cash_piasters'] as int) - 400,
          reason: 'كاش تحصيل عميل مرفوض إنشاؤه ما يدخلش تقفيل اليوم');
      gate.complete();
    });

    test('إلغاء طلب أوفلاين اتعدّل يشيل إنشاءه وتعديله من الطابور',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      // عملية واقفة في أول الطابور (أوفلاين) فإنشاء الطلب وتعديله
      // يفضلوا معلّقين وراها وما يوصلوا السيرفر.
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      final debtBefore = customer.currentDebtPiasters;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final order = c.orders.first;
      expect(
          await c.editCustomerOrder(
              order: order,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 200,
              note: 'تصحيح المدفوع'),
          isNull);
      expect(
          c.sync.pending.where((o) =>
              o.type == SyncOpTypes.order ||
              o.type == SyncOpTypes.orderEdit),
          hasLength(2));
      // الإلغاء كان يشيل عملية الإنشاء بس ويسيب التعديل: يتزامن
      // على طلب مش موجود فيترفض، ورفضه يرجّع الطلب حي غير ملغي
      // ويبوّظ الدين.
      expect(await c.cancelCustomerOrder(c.orders.first), isNull);
      expect(c.orders.first.isCancelled, isTrue);
      expect(c.orders.first.pendingSync, isFalse);
      expect(
          c.sync.pending.where((o) =>
              o.type == SyncOpTypes.order ||
              o.type == SyncOpTypes.orderEdit ||
              o.type == SyncOpTypes.orderCancel),
          isEmpty,
          reason: 'لا إنشاء ولا تعديل ولا إلغاء يوصلوا السيرفر لطلب '
              'ما اتزامنش أصلًا');
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore);
      gate.complete();
    });

    test('إلغاء طلب متزامن له تعديل معلّق يشيل التعديل ويرجع الأصلي',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      final debtBefore = customer.currentDebtPiasters;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final order = c.orders.first;
      // الإنشاء وصل السيرفر خلاص، والتعديل هو اللي لسه معلّق.
      expect(c.sync.removePendingNow(order.clientOpId!), isTrue);
      expect(
          await c.editCustomerOrder(
              order: order,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 200,
              note: 'تصحيح المدفوع'),
          isNull);
      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.orderEdit),
          hasLength(1));
      // الإلغاء كان يسيب التعديل في الطابور: لو اترفض بعد الإلغاء
      // يرجّع الطلب حي فوق الملغي ويبوّظ الدين.
      expect(await c.cancelCustomerOrder(c.orders.first), isNull);
      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.orderEdit),
          isEmpty);
      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.orderCancel),
          hasLength(1));
      expect(c.orders.first.isCancelled, isTrue);
      expect(c.orders.first.paidPiasters, 0,
          reason: 'الملغي هو نسخة السيرفر الأصلية مش المعدّلة');
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore);
      gate.complete();
    });

    test('رفض إنشاء طلب أوفلاين اتعدّل يشيل تعديله من الطابور',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      final debtBefore = customer.currentDebtPiasters;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final order = c.orders.first;
      expect(
          await c.editCustomerOrder(
              order: order,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 200,
              note: 'تصحيح المدفوع'),
          isNull);
      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.orderEdit),
          hasLength(1));
      // السيرفر رفض الإنشاء نفسه (يوم مقفول مثلًا): التعديل اللي
      // وراه كان يفضل في الطابور، يتزامن على طلب مش موجود
      // فيترفض، ورفضه يرجّع نسخة ما قبل التعديل حيّة ويبوّظ الدين.
      c.handleSyncRejectedForTest(
        SyncOp(
          clientOpId: order.clientOpId!,
          type: SyncOpTypes.order,
          payload: const {},
          createdAt: DateTime.now(),
        ),
        const SyncRejectedException('اليوم اتقفل'),
      );
      expect(c.orders.first.isCancelled, isTrue);
      expect(c.orders.first.pendingSync, isFalse);
      expect(c.orders.first.syncError, 'اليوم اتقفل');
      expect(
          c.sync.pending.where((o) =>
              o.type == SyncOpTypes.orderEdit ||
              o.type == SyncOpTypes.orderCancel),
          isEmpty,
          reason: 'لا تعديل ولا إلغاء يوصلوا السيرفر لطلب إنشاؤه اترفض');
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore);
      gate.complete();
    });

    test('رفض تعديل أول من تعديلين معلّقين ما يرجّعش فوق التاني',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      final debtBefore = customer.currentDebtPiasters;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final order = c.orders.first;
      // الإنشاء وصل السيرفر، والتعديلان هما اللي معلّقين ورا بعض.
      expect(c.sync.removePendingNow(order.clientOpId!), isTrue);
      expect(
          await c.editCustomerOrder(
              order: order,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 200,
              note: 'تصحيح أول'),
          isNull);
      expect(
          await c.editCustomerOrder(
              order: c.orders.first,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500,
              note: 'تصحيح تاني'),
          isNull);
      final edits = c.sync.pending
          .where((o) => o.type == SyncOpTypes.orderEdit)
          .toList();
      expect(edits, hasLength(2));
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore);

      // السيرفر رفض التعديل الأول بس: التاني لسه معلّق وحالته
      // المطلقة (مدفوع 500) لازم تفضل، والدين ما يتحركش.
      expect(c.sync.removePendingNow(edits[0].clientOpId), isTrue);
      c.handleSyncRejectedForTest(
          edits[0], const SyncRejectedException('التعديل مرفوض'));
      expect(c.orders.first.paidPiasters, 500,
          reason: 'رفض التعديل الأول ما يرجّعش الأصل فوق التاني المعلّق');
      expect(c.orders.first.pendingSync, isTrue);
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore);
      final chained = c.sync.pending
          .singleWhere((o) => o.type == SyncOpTypes.orderEdit);
      expect(
          (chained.payload['_restore_order'] as Map)['paid_piasters'], 0,
          reason: 'لقطة استرجاع التاني تبقى ما قبل الأول المرفوض');
      expect(chained.payload['_debt_delta'], -500);

      // ولو التاني اترفض كمان يرجع الأصل الصح والدين كامل.
      expect(c.sync.removePendingNow(chained.clientOpId), isTrue);
      c.handleSyncRejectedForTest(
          chained, const SyncRejectedException('التعديل مرفوض'));
      expect(c.orders.first.paidPiasters, 0);
      expect(c.orders.first.pendingSync, isFalse);
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore + 500);
      gate.complete();
    });

    test('رفض تعديل وراه إلغاء معلّق ما يرجّعش الفاتورة حيّة', () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      final debtBefore = customer.currentDebtPiasters;
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final order = c.orders.first;
      expect(c.sync.removePendingNow(order.clientOpId!), isTrue);
      expect(
          await c.editCustomerOrder(
              order: order,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 200,
              note: 'تصحيح'),
          isNull);
      final edit = c.sync.pending
          .singleWhere((o) => o.type == SyncOpTypes.orderEdit);
      // الإلغاء ركب الطابور ورا التعديل (إنشاء الفاتورة كان
      // بيتبعت وقتها): الفاتورة ملغية محليًا ودين النسخة
      // المعدّلة (300) اتشال من دين العميل.
      c.orders = c.orders
          .map((o) => o.copyWith(status: 'cancelled', pendingSync: true))
          .toList();
      c.customers = c.customers
          .map((cu) => cu.id == 'c3'
              ? cu.copyWith(currentDebtPiasters: debtBefore)
              : cu)
          .toList();
      final cancel = c.sync.enqueueNow(
        type: SyncOpTypes.orderCancel,
        payload: {'order_id': order.id, 'customer_id': 'c3'},
      );

      // السيرفر رفض التعديل: الأصلية ترجع بس تفضل ملغية
      // والدين ما يتحركش، والإلغاء لسه معلّق وراها.
      expect(c.sync.removePendingNow(edit.clientOpId), isTrue);
      c.handleSyncRejectedForTest(
          edit, const SyncRejectedException('التعديل مرفوض'));
      expect(c.orders.first.isCancelled, isTrue,
          reason: 'رفض التعديل ما يرجّعش الفاتورة حيّة فوق الإلغاء المعلّق');
      expect(c.orders.first.paidPiasters, 0);
      expect(c.orders.first.pendingSync, isTrue);
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore);

      // ولو الإلغاء اترفض بعدها، دين الأصلية (500) يرجع كامل.
      expect(c.sync.removePendingNow(cancel.clientOpId), isTrue);
      c.handleSyncRejectedForTest(
          cancel, const SyncRejectedException('الإلغاء مرفوض'));
      expect(c.orders.first.isCancelled, isFalse);
      expect(c.customerById('c3')!.currentDebtPiasters, debtBefore + 500);
      gate.complete();
    });

    test('رفض فاتورة آجلة اتحصّل دينها أوفلاين ما يسيبش دين وهمي',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      expect(customer.currentDebtPiasters, 0);
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final orderOp = c.sync.pending
          .singleWhere((o) => o.type == SyncOpTypes.order);
      expect(c.customerById('c3')!.currentDebtPiasters, 500);
      // تحصيل دين الفاتورة نفسها وهي لسه معلّقة أوفلاين.
      expect(
          await c.collectCustomerDebt(
              customer: c.customerById('c3')!, amountPiasters: 500),
          isNull);
      expect(c.customerById('c3')!.currentDebtPiasters, 0);
      final cashBefore = c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'];

      // السيرفر رفض إنشاء الفاتورة: التحصيل المعلّق وراها لازم
      // يتشال معاها، وإلا هيترفض هو كمان ويرجّع 500 دين وهمي.
      expect(c.sync.removePendingNow(orderOp.clientOpId), isTrue);
      c.handleSyncRejectedForTest(
          orderOp, const SyncRejectedException('الفاتورة مرفوضة'));
      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.collection),
          isEmpty,
          reason: 'تحصيل الدين الوهمي ما يفضلش في الطابور');
      expect(c.customerById('c3')!.currentDebtPiasters, 0);
      expect(c.orders.first.isCancelled, isTrue);
      expect(
          c.movements
              .where((m) => m.type == MovementType.collection)
              .every((m) => m.note?.contains('[اترفضت:') ?? false),
          isTrue,
          reason: 'حركة التحصيل تتعلم مرفوضة فكاشها يخرج من التقفيل');
      expect(c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'],
          (cashBefore as int) - 500);
      gate.complete();
    });

    test('بيع آجل بعد التحصيل ما يخبيش تحصيل الدين الوهمي', () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      expect(customer.currentDebtPiasters, 0);
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      // فاتورة آجلة، تحصيل دينها، وبعدين فاتورة آجلة تانية:
      // الدين النهائي 500 شكله سليم، بس التحصيل اللي في النص
      // اتحصّل من دين الأولى الوهمي لو الأولى اترفضت.
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final firstOp =
          c.sync.pending.singleWhere((o) => o.type == SyncOpTypes.order);
      expect(
          await c.collectCustomerDebt(
              customer: c.customerById('c3')!, amountPiasters: 500),
          isNull);
      expect(
          await c.submitCustomerOrder(
              customer: c.customerById('c3')!,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      expect(c.customerById('c3')!.currentDebtPiasters, 500);
      final cashBefore = c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'];

      expect(c.sync.removePendingNow(firstOp.clientOpId), isTrue);
      c.handleSyncRejectedForTest(
          firstOp, const SyncRejectedException('الفاتورة مرفوضة'));
      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.collection),
          isEmpty,
          reason: 'التحصيل الوهمي يتشال رغم البيع اللي بعده');
      expect(c.customerById('c3')!.currentDebtPiasters, 500,
          reason: 'دين الفاتورة التانية يفضل كامل');
      expect(c.orders.where((o) => o.isCancelled), hasLength(1),
          reason: 'الأولى بس اللي اتلغت والتانية عايشة');
      expect(c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'],
          (cashBefore as int) - 500);
      gate.complete();
    });

    test('تعديل فاتورة حصّل دين وهمي يتشال مع رفض الفاتورة الآجلة',
        () async {
      final c = await demo(Role.rep);
      c.demoMode = false;
      final gate = Completer<void>();
      c.sync.setExecutor((_) => gate.future);
      c.sync.enqueueNow(type: 'first', payload: const {}, clientOpId: 'blk');
      final customer = c.customerById('c3')!;
      expect(customer.currentDebtPiasters, 0);
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u3',
        unitName: 'قطعة',
        quantity: 1,
        piecesPerUnit: 1,
        unitPricePiasters: 500,
      );
      // فاتورة مدفوعة متزامنة (نشيل عملية إنشائها من الطابور).
      expect(
          await c.submitCustomerOrder(
              customer: customer,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500),
          isNull);
      final paidOrder = c.orders.first;
      expect(c.sync.removePendingNow(paidOrder.clientOpId!), isTrue);
      // فاتورة آجلة أوفلاين: الدين المحلي بقى 500 وهمي لسه.
      expect(
          await c.submitCustomerOrder(
              customer: c.customerById('c3')!,
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 0),
          isNull);
      final creditOp =
          c.sync.pending.singleWhere((o) => o.type == SyncOpTypes.order);
      expect(c.customerById('c3')!.currentDebtPiasters, 500);
      // تعديل المدفوعة لتحصيل الدين الوهمي كله كدين قديم.
      expect(
          await c.editCustomerOrder(
              order: c.orders.firstWhere((o) => o.id == paidOrder.id),
              items: [item],
              paymentChannel: PaymentTypes.cash,
              paidPiasters: 500,
              oldDebtCollectionPiasters: 500,
              note: 'تحصيل قديم'),
          isNull);
      expect(c.customerById('c3')!.currentDebtPiasters, 0);
      final cashBefore = c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'];

      // السيرفر رفض الآجلة: التعديل المعلّق وراها لازم يتشال
      // وترجع المدفوعة لأصلها، وإلا هيترفض هو كمان ويرجّع
      // 500 دين وهمي على عميل دينه صفر.
      expect(c.sync.removePendingNow(creditOp.clientOpId), isTrue);
      c.handleSyncRejectedForTest(
          creditOp, const SyncRejectedException('الفاتورة مرفوضة'));
      expect(
          c.sync.pending.where((o) => o.type == SyncOpTypes.orderEdit),
          isEmpty,
          reason: 'تعديل حصّل دين وهمي ما يفضلش في الطابور');
      final restored = c.orders.firstWhere((o) => o.id == paidOrder.id);
      expect(restored.oldDebtCollectedPiasters, 0);
      expect(restored.isCancelled, isFalse);
      expect(c.customerById('c3')!.currentDebtPiasters, 0);
      expect(c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'],
          (cashBefore as int) - 500,
          reason: 'كاش تحصيل الدين الوهمي يخرج من التقفيل');
      gate.complete();
    });

    test('إرسال التقفيل يقفل اليوم والمصاريف من الكاش', () async {
      final c = await demo(Role.rep);
      final totals = c.dayTotals('demo-rep', cairoNow());
      expect(totals['closing_cash_piasters'],
          (totals['cash_piasters'] as int) - 25000);
      expect(await c.submitClosing(null), isNull);
      expect(c.closingSubmittedToday('demo-rep'), isTrue);
      // الإقفال المحلي لازم يرتبط بعملية المزامنة، وإلا بيضيع عند
      // التحديث قبل المزامنة ورفض السيرفر ما بيفكش قفل اليوم.
      expect(c.closings.first.clientOpId, isNotNull);
      expect(c.closings.first.clientOpId, c.closings.first.id);
      final customer = c.customerById('c1')!;
      expect(
          await c.collectCustomerDebt(customer: customer, amountPiasters: 100),
          isNotNull);
    });

    test('عميل اتنقل لمندوب تاني: لا بيع ولا تحصيل محلي قبل رفض السيرفر',
        () async {
      final c = await demo(Role.rep);
      // المدير نقل العميل لمندوب تاني والشاشة لسه شايفة النسخة
      // القديمة: السيرفر بيرفض البيع والتحصيل (customer_not_assigned)
      // فالمحلي لازم يرفض قبل ما الكاش والدين والعربية يتحركوا.
      c.customers = c.customers
          .map((cu) =>
              cu.id == 'c1' ? cu.copyWith(assignedRepId: 'other-rep') : cu)
          .toList();
      final stale = c.customerById('c1')!;
      final debtBefore = stale.currentDebtPiasters;
      final cashBefore =
          c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'];
      final ordersBefore = c.orders.length;

      expect(
          await c.collectCustomerDebt(customer: stale, amountPiasters: 1000),
          isNotNull,
          reason: 'تحصيل من عميل مش مسند للمندوب يترفض محليًا');
      const item = OrderItem(
        productId: 'p1',
        productUnitId: 'u1',
        productName: 'مياه',
        unitName: 'كرتونة',
        quantity: 1,
        piecesPerUnit: 24,
        unitPricePiasters: 9500,
      );
      expect(
          await c.submitCustomerOrder(
            customer: stale,
            items: [item],
            paymentChannel: PaymentTypes.cash,
            paidPiasters: 9500,
          ),
          isNotNull,
          reason: 'بيع لعميل مش مسند للمندوب يترفض محليًا');
      expect(c.customerById('c1')!.currentDebtPiasters, debtBefore);
      expect(c.orders.length, ordersBefore);
      expect(c.dayTotals(c.me!.userId, cairoNow())['cash_piasters'],
          cashBefore);
    });
  });

  group('إشعارات وcrash آمن', () {
    test('قنوات الأنواع وpayload الهدف', () {
      expect(NotificationChannels.forType('delivery_new'),
          NotificationChannels.delivery);
      expect(NotificationChannels.forType('custody_issued'),
          NotificationChannels.custody);
      expect(NotificationChannels.forType('closing_returned'),
          NotificationChannels.closing);
      expect(NotificationChannels.forType('stock_alert'),
          NotificationChannels.stock);
      expect(NotificationChannels.forType('sync_rejected'),
          NotificationChannels.sync);
      const target = NotificationTarget('delivery_new', entityId: 'd1');
      final parsed = NotificationTarget.fromPayload(target.toPayload());
      expect(parsed?.type, 'delivery_new');
      expect(parsed?.entityId, 'd1');
      final fromFcm = NotificationTarget.fromData(
          {'type': 'delivery_cancelled', 'delivery_id': 'd2'});
      expect(fromFcm.type, 'delivery_cancelled');
      expect(fromFcm.entityId, 'd2');
    });

    test('breadcrumbs تحجب الأسرار والهواتف', () {
      final safe = sanitizeBreadcrumb({
        'type': 'order',
        'token': 'secret-value',
        'phone': '01012345678',
      });
      expect(safe['type'], 'order');
      expect(safe['token'], '[redacted]');
      expect(safe['phone'], '[redacted]');
    });
  });
}

// ملحوظة: اختبارات تعديل الفاتورة والصوت والskeleton في ملف منفصل
// test/edit_sound_skeleton_test.dart
