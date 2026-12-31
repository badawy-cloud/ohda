/// تطبيع البحث العربي: المندوب بيكتب «احمد» ويلاقي «أحمد»،
/// و«معدنيه» تلاقي «معدنية»، والأرقام العربية (٠١٢) تطابق الإنجليزية.
library;

String normalizeArabicSearch(String value) {
  final buffer = StringBuffer();
  for (final rune in value.trim().toLowerCase().runes) {
    // أرقام عربية مشرقية وفارسية -> أرقام عادية
    if (rune >= 0x0660 && rune <= 0x0669) {
      buffer.writeCharCode(0x30 + rune - 0x0660);
      continue;
    }
    if (rune >= 0x06F0 && rune <= 0x06F9) {
      buffer.writeCharCode(0x30 + rune - 0x06F0);
      continue;
    }
    // تشكيل وتطويل يتشالوا
    if ((rune >= 0x064B && rune <= 0x0652) || rune == 0x0670 || rune == 0x0640) {
      continue;
    }
    buffer.writeCharCode(switch (rune) {
      0x0622 || 0x0623 || 0x0625 || 0x0671 => 0x0627, // آ أ إ ٱ -> ا
      0x0629 => 0x0647, // ة -> ه
      0x0649 || 0x0626 => 0x064A, // ى ئ -> ي
      0x0624 => 0x0648, // ؤ -> و
      _ => rune,
    });
  }
  // مسافات مكررة/تابات تبقى مسافة واحدة: «محمد  علي» = «محمد علي»
  // في مقارنة التكرار والبحث.
  return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// هل [text] يطابق كلمة البحث [query] بعد التطبيع؟
/// المسافات والشرطات بتتشال في المقارنة التانية عشان التليفون والكود
/// يتكتبوا بأي شكل (0100 123 أو P-001 أو p001).
bool arabicSearchMatches(String text, String query) {
  final q = normalizeArabicSearch(query);
  if (q.isEmpty) return true;
  final t = normalizeArabicSearch(text);
  if (t.contains(q)) return true;
  String compact(String s) => s.replaceAll(RegExp(r'[\s\-()]'), '');
  return compact(t).contains(compact(q));
}

/// تحويل الأرقام العربية (٠١٢) والفارسية (۰۱۲) لأرقام عادية،
/// والفاصلة العشرية العربية (٫) لنقطة — عشان خانات الكمية تقبل
/// اللي المندوب بيكتبه بلوحة مفاتيح عربية زي خانات الفلوس بالظبط.
String normalizeArabicDigits(String value) {
  final buffer = StringBuffer();
  for (final rune in value.trim().runes) {
    if (rune >= 0x0660 && rune <= 0x0669) {
      buffer.writeCharCode(0x30 + rune - 0x0660);
    } else if (rune >= 0x06F0 && rune <= 0x06F9) {
      buffer.writeCharCode(0x30 + rune - 0x06F0);
    } else if (rune == 0x066B) {
      buffer.write('.');
    } else if (rune == 0x066C || rune == 0x20) {
      continue; // فاصلة آلاف أو مسافة
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

/// عدد صحيح كتبه المستخدم بأي أرقام (٥٠٠ = 500)، أو null لو مش رقم.
int? parseArabicInt(String value) =>
    int.tryParse(normalizeArabicDigits(value));

/// عدد فعلي في جرد العربية: صفر أو أكتر بس — السالب أو المكتوب
/// غلط (٥أ) = null، عشان ما يتبعتش تنبيه نقص بعدد سالب للمدير
/// ولا يقفل الجرد بصمت والمندوب فاكر إنه اتقارن.
int? parseStockCount(String value) {
  final parsed = parseArabicInt(value);
  return parsed != null && parsed >= 0 ? parsed : null;
}

/// ترتيب العميل في خط السير: فاضي = صفر، ومكتوب غلط (٣أ أو 1.5)
/// أو سالب = null — عشان ما يتحولش لصفر بصمت والعميل يطلع أول
/// الخط وهو كان في آخره.
int? parseRouteOrder(String value) {
  if (value.trim().isEmpty) return 0;
  final parsed = parseArabicInt(value);
  if (parsed == null || parsed < 0) return null;
  return parsed;
}

/// عدد عشري كتبه المستخدم بأي أرقام وفاصلة (٢٫٥ أو 2,5 = 2.5).
/// الصيغ العلمية وInfinity/NaN والكمية الملصوقة الطويلة جدًا
/// مرفوضة: double.tryParse بيقبلها ويرجع Infinity، وحساب إجمالي
/// سطر فاتورة المحل (q * p).round() بيرمي وبيوقع الشاشة.
double? parseArabicDouble(String value) {
  final s = normalizeArabicDigits(value).replaceAll(',', '.');
  final match = RegExp(r'^-?(\d+)(?:\.\d+)?$|^-?\.\d+$').firstMatch(s);
  if (match == null) return null;
  if ((match.group(1)?.length ?? 0) > 12) return null;
  final parsed = double.tryParse(s);
  return parsed != null && parsed.isFinite ? parsed : null;
}

/// قطع/دستات الكرتونة في تعديل المنتج: الخانة الفاضية اختيارية
/// (التانية تكفي)، لكن المكتوبة غلط (٣٦أ) أو صفر/سالبة مش صالحة —
/// عشان ما تتجاهلش بصمت والكرتونة تتحفظ بعدد غير اللي المدير قصده.
({bool valid, int? pieces, double? dozens}) parseCartonCounts(
    String piecesText, String dozensText) {
  final pieces =
      piecesText.trim().isEmpty ? null : parseArabicInt(piecesText);
  final dozens =
      dozensText.trim().isEmpty ? null : parseArabicDouble(dozensText);
  final valid = (piecesText.trim().isEmpty || (pieces != null && pieces > 0)) &&
      (dozensText.trim().isEmpty || (dozens != null && dozens > 0));
  return (valid: valid, pieces: pieces, dozens: dozens);
}

/// كود دعوة كتبه المندوب بأي لوحة مفاتيح: أرقام عربية/فارسية
/// (NOUR-٢٠٢٦) وحروف صغيرة ومسافات تبقى كودًا واحدًا نظيفًا —
/// من غيرها السيرفر بيمسح الأرقام العربية فيترفض الكود الصح.
String normalizeInviteCode(String code) =>
    normalizeArabicDigits(code).replaceAll(' ', '').toUpperCase();

/// إيميل مكتوب بأي لوحة مفاتيح: أرقام عربية/فارسية
/// (ahmed٢٠٢٦@gmail.com) وحروف كبيرة ومسافات من النسخ تبقى
/// الصورة اللي الحساب متسجل بيها — من غيرها الدخول يترفض
/// ودعوة المدير/المندوب تتخزن لإيميل عمره ما هيطابق الحساب.
String normalizeEmail(String email) =>
    normalizeArabicDigits(email).replaceAll(RegExp(r'\s+'), '').toLowerCase();

/// نفس قاعدة السيرفر (ohda_normalize_email): إيميل ناقص @ أو نقطة
/// الدومين يترفض محليًا برسالة عربية واضحة، بدل ما تظهر دعوة
/// «جارٍ التأكيد» متفائلة وبعدين تتراجع، أو يرجع خطأ إنجليزي
/// من تسجيل الدخول.
bool isValidEmail(String email) =>
    RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(normalizeEmail(email));

/// أرقام تليفون صافية بأي لوحة مفاتيح (٠١٠… = 010…)، مع إبقاء +
/// الدولية. للاتصال وواتساب ومقارنة التكرار — من غيرها الرقم العربي
/// كان بيتمسح كله لأنه مش [0-9].
String normalizePhoneDigits(String phone) =>
    normalizeArabicDigits(phone).replaceAll(RegExp(r'[^0-9+]'), '');

/// مفتاح مقارنة رقم التليفون لمنع تكرار العميل: نفس الرقم المصري
/// مكتوب محلي (010…) أو دولي (+2010… أو 002010…) أو من غير صفر
/// البداية (1012345678) يبقى مفتاحًا واحدًا — من غيرها العميل نفسه
/// يتسجل مرتين برقمين شكلهما مختلف.
String normalizePhoneKey(String phone) {
  var digits = normalizePhoneDigits(phone).replaceAll('+', '');
  if (digits.startsWith('0020')) {
    var rest = digits.substring(4);
    // صفر البداية ما بيتحطش بعد كود الدولة: ‎0020 010…‎ = ‎010…‎
    if (rest.startsWith('0')) rest = rest.substring(1);
    digits = '0$rest';
  } else if (digits.startsWith('20') &&
      (digits.length == 12 || digits.length == 13)) {
    var rest = digits.substring(2);
    // ‎+20 010…‎ بصفر بداية زايد نفس الرقم المحلي ‎010…‎، من غير
    // شيله كان واتساب يفتح على رقم غلط والتكرار ما يتكشفش.
    if (rest.startsWith('0')) rest = rest.substring(1);
    digits = '0$rest';
  } else if (digits.length == 10 && digits.startsWith('1')) {
    // موبايل مصري اتكتب من غير صفر البداية: 1012345678 = 01012345678
    digits = '0$digits';
  }
  return digits;
}

/// كود/باركود منتج مكتوب بأي لوحة مفاتيح: أرقام عربية/فارسية
/// (W-١٠٠) وحروف صغيرة ومسافات تبقى صورة واحدة نظيفة (W-100) —
/// من غيرها كان الكود العربي يعدّي من منع التكرار ويتخزن بصورة
/// تانية غير اللي البحث بيطابقها.
String normalizeProductCode(String code) =>
    normalizeArabicDigits(code).replaceAll(RegExp(r'\s+'), '').toUpperCase();
