import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/launcher_service.dart';
import 'package:ohda/core/services/providers.dart';
import 'package:ohda/core/utils/arabic_search.dart';
import 'package:ohda/features/help/usage_guide_screen.dart';
import 'package:ohda/models.dart';
import 'package:ohda/store.dart';
import 'package:ohda/update_ui.dart';
import 'package:ohda/updates.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('بحث الصنف بالاسم أو الكود بأشكال مختلفة', () {
    const p =
        Product(id: '1', code: 'P-001', name: 'مياه معدنية', unit: 'قطعة');
    expect(p.matches('مياه'), isTrue);
    expect(p.matches('P-001'), isTrue);
    expect(p.matches('p001'), isTrue);
    expect(p.matches('001'), isTrue);
    expect(p.matches('عصير'), isFalse);
    // بحث عربي متسامح: ة/ه والهمزات والأرقام العربية
    expect(p.matches('معدنيه'), isTrue);
    expect(p.matches('٠٠١'), isTrue);
    const hamza =
        Product(id: '2', code: 'P-002', name: 'أحمد إبراهيم', unit: 'قطعة');
    expect(hamza.matches('احمد ابراهيم'), isTrue);
    expect(hamza.matches('احمد'), isTrue);
    // نفس التطبيع بيخدم بحث السجل والفريق
    expect(arabicSearchMatches('فاتورة — أحمد إبراهيم', 'احمد'), isTrue);
    expect(arabicSearchMatches('محل النور المعدنية', 'معدنيه'), isTrue);
    expect(arabicSearchMatches('أحمد', 'محمد'), isFalse);
    expect(arabicSearchMatches('أي نص', '  '), isTrue);
    // البحث بالباركود والتصنيف شغال في كل الشاشات
    const coded = Product(
        id: '3',
        code: 'P-003',
        name: 'شاور جل',
        unit: 'قطعة',
        barcode: '6223001234567',
        category: 'شاور');
    expect(coded.matches('6223001234567'), isTrue);
    expect(coded.matches('٦٢٢٣٠٠١٢٣٤٥٦٧'), isTrue);
    expect(coded.matches('شاور'), isTrue);
    expect(coded.matches('بخور'), isFalse);
    // الكميات بالأرقام العربية تتقرأ زي الفلوس
    expect(parseArabicInt('٥٠٠'), 500);
    expect(parseArabicInt(' ١٢ '), 12);
    expect(parseArabicInt('abc'), isNull);
    // جرد العربية: صفر صالح، والسالب والمكتوب غلط مرفوضين
    expect(parseStockCount('٠'), 0);
    expect(parseStockCount('٤٢'), 42);
    expect(parseStockCount('-5'), isNull);
    expect(parseStockCount('٥أ'), isNull);
    expect(parseStockCount(''), isNull);
    // رقم إصدار السوبر أدمن بأرقام عربية/فارسية يتقرأ زي العادي
    expect(AppVersion.parse('٠.٤.٤+٩').full, '0.4.4+9');
    expect(AppVersion.parse('۰.۴.۵').full, '0.4.5');
    expect(parseArabicDouble('٢٫٥'), 2.5);
    expect(parseArabicDouble('2,5'), 2.5);
    expect(parseArabicDouble('.5'), 0.5);
    expect(parseArabicDouble('-2'), -2);
    // صيغ بتوقع حساب إجمالي الفاتورة لو عدّت كـ Infinity/NaN
    expect(parseArabicDouble('Infinity'), isNull);
    expect(parseArabicDouble('NaN'), isNull);
    expect(parseArabicDouble('1e999'), isNull);
    expect(parseArabicDouble('1e3'), isNull);
    expect(parseArabicDouble('9' * 400), isNull);
    expect(parseArabicDouble('2.5.5'), isNull);
    // التليفون بالأرقام العربية يفضل رقمًا للاتصال/واتساب والتكرار
    expect(normalizePhoneDigits('٠١٠١ ٢٣٤-٥٦٧٨'), '01012345678');
    expect(normalizePhoneDigits('+٢٠١٠١٢٣٤٥٦٧٨'), '+201012345678');
    expect(normalizePhoneDigits('01012345678'), '01012345678');
    // نفس الرقم محلي ودولي مفتاح تكرار واحد
    expect(normalizePhoneKey('+201012345678'), '01012345678');
    expect(normalizePhoneKey('00201012345678'), '01012345678');
    expect(normalizePhoneKey('+٢٠١٠١٢٣٤٥٦٧٨'), '01012345678');
    expect(normalizePhoneKey('01012345678'), '01012345678');
    expect(normalizePhoneKey('01112345678'), isNot('01012345678'));
    // من غير صفر البداية نفس العميل، وواتساب يفتح على الرقم المصري
    expect(normalizePhoneKey('1012345678'), '01012345678');
    expect(normalizePhoneKey('١٠١٢٣٤٥٦٧٨'), '01012345678');
    expect(LauncherService.whatsAppNumber('1012345678'), '201012345678');
    expect(LauncherService.whatsAppNumber('01012345678'), '201012345678');
    expect(LauncherService.whatsAppNumber('+201012345678'), '201012345678');
    // الاتصال وSMS بنفس الرقم: من غير صفر يتصل محلي، والدولي يفضل دولي
    expect(LauncherService.dialNumber('1012345678'), '01012345678');
    expect(LauncherService.dialNumber('١٠١٢٣٤٥٦٧٨'), '01012345678');
    expect(LauncherService.dialNumber('+201012345678'), '+201012345678');
    expect(LauncherService.dialNumber('00201012345678'), '01012345678');
    // كود الدولة وبعده صفر البداية (+20 010… / 0020 010…) نفس الرقم:
    // مفتاح تكرار واحد، وواتساب والاتصال على الرقم الصح
    expect(normalizePhoneKey('+20 01012345678'), '01012345678');
    expect(normalizePhoneKey('0020 01012345678'), '01012345678');
    expect(normalizePhoneKey('+٢٠ ٠١٠١٢٣٤٥٦٧٨'), '01012345678');
    expect(LauncherService.whatsAppNumber('+20 01012345678'), '201012345678');
    expect(LauncherService.dialNumber('+20 01012345678'), '01012345678');
    // تنبيه تكرار العميل بيقارن الاسم بالتطبيع: همزات وة/ه ومسافات
    expect(normalizeArabicSearch('احمد  ابراهيم'),
        normalizeArabicSearch('أحمد إبراهيم'));
    expect(normalizeArabicSearch('محل المعدنيه'),
        normalizeArabicSearch('محل المعدنية'));
    expect(normalizeArabicSearch('أحمد'), isNot(normalizeArabicSearch('محمد')));
  });

  test('التحديث الكامل الأحدث له أولوية واضحة', () {
    final c = AppController();
    c.currentAppVersion = const AppVersion(0, 4, 1, build: 6);
    c.latestRelease = AppReleaseInfo(
      version: const AppVersion(0, 4, 2, build: 7),
      downloadUrl: 'https://example.com/ohda.apk',
      sha256: 'a' * 64,
    );
    expect(c.hasNewerFullUpdate, isTrue);
  });

  testWidgets('طريقة الاستخدام قابلة للبحث والأقسام', (tester) async {
    final guideController = AppController();
    await tester.pumpWidget(ProviderScope(
      overrides: [appControllerProvider.overrideWith((ref) => guideController)],
      child: const MaterialApp(
        locale: Locale('ar'),
        home: UsageGuideScreen(),
      ),
    ));
    expect(find.text('طريقة الاستخدام'), findsOneWidget);
    expect(find.text('ابدأ بسرعة'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'صافي الكاش');
    await tester.pump();
    expect(find.text('تقفيل اليوم واعتماده'), findsOneWidget);
    expect(find.textContaining('صافي الكاش'), findsWidgets);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('التحديثات بطاقة واحدة بزر بحث واحد', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = AppController();
    c.currentAppVersion = const AppVersion(0, 4, 2, build: 7);
    c.patchSnapshot = const PatchSnapshot(status: PatchStatus.upToDate);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('ar'),
      home: Scaffold(body: UpdatePanel(c: c)),
    ));
    expect(find.text('ابحث عن تحديث'), findsOneWidget);
    expect(find.textContaining('Shorebird'), findsNothing);
    expect(find.textContaining('باتش'), findsNothing);
  });
}
