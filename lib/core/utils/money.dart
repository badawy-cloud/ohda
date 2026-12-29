/// الفلوس في التطبيق كله **قروش صحيحة (int piasters)** — لا double أبدًا.
/// السيرفر (Supabase numeric) بيخزن جنيهات عشرية، والتحويل بيحصل
/// عند حد الـ RPC/القراءة فقط: piasters = round(pounds * 100).
library;

/// جنيهات (من السيرفر) → قروش.
int piastersFromPounds(Object? v) {
  if (v == null) return 0;
  if (v is int) return v * 100;
  final n = v is num ? v.toDouble() : double.tryParse(v.toString()) ?? 0;
  return (n * 100).round();
}

/// قروش → جنيهات عشرية لباراميترات RPC (قيمتين عشريتين بالظبط).
double poundsFromPiasters(int piasters) => piasters / 100;

/// قراءة مبلغ كتبه المستخدم بالجنيه (يقبل 12 / 12.5 / 12,50 / أرقام عربية)
/// وترجعه قروشًا صحيحة، أو null لو مش رقم صالح أو سالب أو أكتر من قرشين.
int? parsePiasters(String input) {
  var s = input.trim();
  if (s.isEmpty) return null;
  const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
  const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
  for (var i = 0; i < arabicDigits.length; i++) {
    s = s.replaceAll(arabicDigits[i], '$i');
    s = s.replaceAll(persianDigits[i], '$i');
  }
  s = s.replaceAll('٫', '.').replaceAll('٬', '').replaceAll(' ', '');
  // فاصلة عشرية عربية/مصرية: 12,50 → 12.50 (لو مفيش نقطة أصلًا)
  if (!s.contains('.') && s.contains(',')) {
    final parts = s.split(',');
    if (parts.length == 2 && parts[1].length <= 2) {
      s = '${parts[0]}.${parts[1]}';
    } else {
      s = s.replaceAll(',', '');
    }
  } else {
    s = s.replaceAll(',', '');
  }
  final match = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$').firstMatch(s);
  if (match == null) return null;
  // مبلغ ضخم ملصوق ما يرميش FormatException أثناء build الشاشة.
  if (match.group(1)!.length > 12) return null;
  final pounds = int.tryParse(match.group(1)!);
  if (pounds == null || pounds > 999999999999) return null;
  final frac = (match.group(2) ?? '').padRight(2, '0');
  return pounds * 100 + int.parse(frac);
}

/// مبلغ اختياري كتبه المستخدم: فاضي = صالح وقيمته null (يتحدد
/// بعدين)، ومكتوب غلط (12.345) = مش صالح — عشان ما يتحولش لصفر
/// بصمت ويتنشئ المنتج بسعر صفر من غير ما حد ياخد باله.
({bool valid, int? piasters}) parseOptionalPiasters(String input) {
  if (input.trim().isEmpty) return (valid: true, piasters: null);
  final value = parsePiasters(input);
  return (valid: value != null, piasters: value);
}

/// تحصيل آجل قديم مع فاتورة: لو التحصيل مش مفعّل قيمته صفر،
/// ولو مفعّل لازم المبلغ يكون مكتوبًا صح — فاضي أو مكتوب غلط
/// (12.345) مش صالح، عشان ما يتحولش لصفر بصمت والفاتورة تتحفظ
/// من غير التحصيل اللي المندوب قصده.
({bool valid, int piasters}) parseOldDebtCollection(String input,
    {required bool collecting}) {
  if (!collecting) return (valid: true, piasters: 0);
  final parsed = parseOptionalPiasters(input);
  if (!parsed.valid || parsed.piasters == null) {
    return (valid: false, piasters: 0);
  }
  return (valid: true, piasters: parsed.piasters!);
}

/// دفع جزئي عند تسليم طلب توصيل: لازم المبلغ يكون مكتوبًا صح
/// وأكبر من صفر وأقل من الإجمالي — فاضي أو مكتوب غلط (12.345)
/// مش صالح، عشان ما يتحولش لصفر بصمت وكل الطلب يبقى آجل على
/// العميل والمندوب قاصد يحصّل جزء منه.
({bool valid, int piasters}) parsePartialPayment(String input,
    {required int totalPiasters}) {
  final parsed = parsePiasters(input);
  if (parsed == null || parsed <= 0 || parsed >= totalPiasters) {
    return (valid: false, piasters: 0);
  }
  return (valid: true, piasters: parsed);
}

/// عرض قروش كنص جنيهات: 1250 → "12.50"، و1200 → "12".
String piastersToText(int piasters) {
  final sign = piasters < 0 ? '-' : '';
  final abs = piasters.abs();
  final pounds = abs ~/ 100;
  final rest = abs % 100;
  if (rest == 0) return '$sign$pounds';
  final frac = rest.toString().padLeft(2, '0').replaceAll(RegExp(r'0$'), '');
  return '$sign$pounds.$frac';
}
