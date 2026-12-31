/// فتح مكالمة / واتساب / خرائط عبر url_launcher.
library;

import 'package:url_launcher/url_launcher.dart';

import '../utils/arabic_search.dart';

abstract final class LauncherService {
  static String _digits(String phone) => normalizePhoneDigits(phone);

  /// رقم مصري محلي (01…) → دولي لواتساب. بيعدّي على مفتاح الرقم
  /// الأول عشان اللي اتكتب من غير صفر البداية (1012345678) ما
  /// يفتحش واتساب على رقم أجنبي.
  static String whatsAppNumber(String phone) {
    var d = normalizePhoneKey(phone);
    if (d.startsWith('00')) d = d.substring(2);
    if (d.startsWith('0')) d = '20${d.substring(1)}';
    return d;
  }

  /// رقم الاتصال/SMS: الدولي بـ+ يفضل زي ما هو، والمصري اللي
  /// اتكتب من غير صفر البداية (1012345678) يرجع محلي (010…)
  /// بدل ما يتصل برقم ناقص.
  static String dialNumber(String phone) {
    final d = _digits(phone);
    if (!d.startsWith('+')) return normalizePhoneKey(phone);
    // ‎+20 010…‎ بصفر بداية زايد بعد كود الدولة ما بيتصلش؛ يرجع
    // محلي ‎010…‎ بدل الرقم الغلط.
    final bare = d.substring(1);
    if (bare.startsWith('200') && bare.length == 13) {
      return normalizePhoneKey(phone);
    }
    return d;
  }

  static Future<bool> call(String phone) =>
      launchUrl(Uri.parse('tel:${dialNumber(phone)}'));

  static Future<bool> whatsApp(String phone, {String? message}) {
    final text = message == null ? '' : '?text=${Uri.encodeComponent(message)}';
    return launchUrl(
      Uri.parse('https://wa.me/${whatsAppNumber(phone)}$text'),
      mode: LaunchMode.externalApplication,
    );
  }

  static Future<bool> maps({String? address, double? lat, double? lng}) {
    final query = (lat != null && lng != null)
        ? '$lat,$lng'
        : Uri.encodeComponent(address ?? '');
    return launchUrl(
      Uri.parse('https://www.google.com/maps/search/?api=1&query=$query'),
      mode: LaunchMode.externalApplication,
    );
  }
}
