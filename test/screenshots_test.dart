import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/models.dart';
import 'package:ohda/screens.dart';
import 'package:ohda/store.dart';
import 'package:ohda/update_ui.dart';
import 'package:ohda/updates.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> loadFonts() async {
  final kufi = FontLoader('NotoKufi')
    ..addFont(File('/usr/share/fonts/truetype/noto/NotoKufiArabic-Regular.ttf')
        .readAsBytes()
        .then((b) => ByteData.sublistView(b)))
    ..addFont(File('/usr/share/fonts/truetype/noto/NotoKufiArabic-Bold.ttf')
        .readAsBytes()
        .then((b) => ByteData.sublistView(b)));
  await kufi.load();
}

Widget wrap(Widget child, {bool dark = false}) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0E6B5C),
    brightness: dark ? Brightness.dark : Brightness.light,
  ).copyWith(secondary: const Color(0xFFE07B39));
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: 'NotoKufi',
      scaffoldBackgroundColor:
          dark ? const Color(0xFF141816) : const Color(0xFFF7F4EE),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 54),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    ),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('screenshots', (tester) async {
    if (!File('/usr/share/fonts/truetype/noto/NotoKufiArabic-Regular.ttf')
        .existsSync()) {
      markTestSkipped('خط عربي محلي غير متاح — سكرين شوتس محلية فقط');
      return;
    }
    await tester.runAsync(loadFonts);
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final rep = AppController();
    await tester.runAsync(() => rep.enterDemoForTest(Role.rep));
    await tester.pumpWidget(wrap(AuthScreen(c: rep)));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/01-auth.png'));

    await tester.pumpWidget(wrap(Shell(c: rep)));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/02-rep-home.png'));

    await tester.pumpWidget(wrap(RecordMovementPage(c: rep)));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/03-record-sale.png'));

    await tester.pumpWidget(wrap(Scaffold(body: ClosingPage(c: rep))));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/04-closing.png'));

    SharedPreferences.setMockInitialValues({});
    final supplier = AppController();
    await tester.runAsync(() => supplier.enterDemoForTest(Role.supplier));
    await tester.pumpWidget(wrap(Shell(c: supplier)));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/05-supplier-home.png'));

    await tester.pumpWidget(wrap(CreateLoadPage(c: supplier)));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/06-create-load.png'));

    await tester.pumpWidget(wrap(Scaffold(body: DailyPage(c: rep))));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/08-daily.png'));

    SharedPreferences.setMockInitialValues({});
    final admin = AppController();
    await tester.runAsync(() => admin.enterDemoForTest(null));
    await tester.pumpWidget(wrap(Scaffold(body: AdminPage(c: admin))));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/09-admin.png'));

    await tester.pumpWidget(wrap(UpdateSettingsPage(c: admin)));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/10-updates.png'));

    admin.currentAppVersion = const AppVersion(0, 2, 0, build: 2);
    admin.latestRelease = const AppReleaseInfo(
      version: AppVersion(0, 3, 0, build: 3),
      minSupportedVersion: AppVersion(0, 3, 0, build: 3),
      forceUpdate: true,
      downloadUrl:
          'https://github.com/badawy-cloud/ohda-releases/releases/download/v0.3.0/ohda.apk',
      sha256:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      sizeBytes: 55443404,
      notes: [
        ReleaseNote(
            ReleaseNoteCategory.addition, 'تحديثات داخلية وباتشات Shorebird'),
        ReleaseNote(ReleaseNoteCategory.security,
            'توقيع إنتاج ثابت وتحقق SHA-256 قبل التثبيت'),
      ],
    );
    admin.updateDecision = UpdateDecision.forced;
    admin.loading = false;
    await tester.pumpWidget(wrap(UpdateGate(
      c: admin,
      child: const Scaffold(body: Center(child: Text('المحتوى'))),
    )));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/11-forced-update.png'));

    await tester.pumpWidget(wrap(Shell(c: rep), dark: true));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('../screenshots/07-rep-home-dark.png'));
  });
}
