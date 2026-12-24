import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/shared_widgets/app_widgets.dart';
import 'package:ohda/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Optimistic UI', () {
    test('يطبّق محليًا فورًا قبل تأكيد السيرفر ويقفل التكرار', () async {
      SharedPreferences.setMockInitialValues({});
      final c = AppController(database: AppDatabase.memory());
      var value = 'قبل';
      final gate = Completer<String?>();

      final err = c.runOptimistic(
        key: 'test-op',
        label: 'عملية اختبار',
        apply: () => value = 'بعد',
        rollback: () => value = 'قبل',
        confirm: () => gate.future,
      );

      expect(err, isNull);
      expect(value, 'بعد');
      expect(c.isBusy('test-op'), isTrue);
      expect(c.isPendingConfirmation('test-op'), isTrue);
      expect(c.pendingConfirmationLabel('test-op'), 'عملية اختبار');

      final duplicate = c.runOptimistic(
        key: 'test-op',
        label: 'عملية اختبار',
        apply: () => value = 'تكرار',
        rollback: () {},
        confirm: () async => null,
      );
      expect(duplicate, contains('جارٍ التأكيد'));
      expect(value, 'بعد');

      gate.complete(null);
      await c.pendingConfirmationFutures['test-op'];
      expect(value, 'بعد');
      expect(c.isBusy('test-op'), isFalse);
      expect(c.isPendingConfirmation('test-op'), isFalse);
      expect(c.optimisticRejection, isNull);
    });

    test('رفض السيرفر يعمل rollback ويعرض السبب', () async {
      SharedPreferences.setMockInitialValues({});
      final c = AppController(database: AppDatabase.memory());
      var value = 10;
      final gate = Completer<String?>();

      final err = c.runOptimistic(
        key: 'reject-op',
        label: 'حفظ المنتج',
        apply: () => value = 20,
        rollback: () => value = 10,
        confirm: () => gate.future,
      );

      expect(err, isNull);
      expect(value, 20);
      gate.complete('الكود مستخدم');
      await c.pendingConfirmationFutures['reject-op'];

      expect(value, 10);
      expect(c.isBusy('reject-op'), isFalse);
      expect(c.optimisticRejection, contains('حفظ المنتج اترفض'));
      expect(c.optimisticRejection, contains('الكود مستخدم'));

      c.dismissOptimisticRejection();
      expect(c.optimisticRejection, isNull);
    });

    testWidgets('الزر المشغول يعرض spinner ويتعطل', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BusyFilledButton(
              busy: true,
              onPressed: () => taps++,
              icon: const Icon(Icons.save_outlined),
              label: const Text('جارٍ التأكيد…'),
            ),
          ),
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('جارٍ التأكيد…'), findsOneWidget);
      await tester.tap(find.text('جارٍ التأكيد…'));
      await tester.pump();
      expect(taps, 0);
    });

    testWidgets('شارة جارٍ التأكيد ظاهرة على العنصر', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: PendingConfirmationChip()),
        ),
      );

      expect(find.text('جارٍ التأكيد'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });
  });
}
