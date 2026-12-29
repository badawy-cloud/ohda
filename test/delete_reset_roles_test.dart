import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/theme/app_theme.dart';
import 'package:ohda/data/local_db/app_database.dart';
import 'package:ohda/features/customers/customers_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/screens.dart' show AdminPage;
import 'package:shared_preferences/shared_preferences.dart';

Widget wrap(AppController c, Widget child) => ProviderScope(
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
        home: Scaffold(body: child),
      ),
    );

Future<AppController> demo(Role? role) async {
  SharedPreferences.setMockInitialValues({});
  final c = AppController(database: AppDatabase.memory());
  await c.enterDemoForTest(role);
  c.loading = false;
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('manager sees delete-all, rep only one-by-one', (tester) async {
    final m = await demo(Role.supplier);
    await tester.pumpWidget(wrap(m, const CustomersScreen()));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('مسح كل العملاء'), findsOneWidget);
    expect(find.byTooltip('مسح العميل'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    final r = await demo(Role.rep);
    await tester.pumpWidget(wrap(r, const CustomersScreen()));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('مسح كل العملاء'), findsNothing);
    expect(find.byTooltip('مسح العميل'), findsWidgets);
    expect(await r.managerDeleteAllCustomers(), contains('للمدير بس'));
    expect(await r.superResetCategory('customers'), contains('للسوبر'));
  });

  testWidgets('super reset each category separate button', (tester) async {
    final c = await demo(null);
    c.isSuperAdmin = true;
    await tester.pumpWidget(wrap(c, AdminPage(c: c)));
    await tester.pump(const Duration(milliseconds: 300));
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(c, AdminPage(c: c)));
    await tester.pump(const Duration(milliseconds: 300));
    for (final label in [
      'تصفير العملاء',
      'تصفير السجلات والفواتير',
      'تصفير العهدة والتحميلات',
      'تصفير الديون',
      'تصفير المصاريف',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('تصفير كل حاجه'), findsNothing);
  });
}
