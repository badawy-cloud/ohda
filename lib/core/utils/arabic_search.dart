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
  return buffer.toString();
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
