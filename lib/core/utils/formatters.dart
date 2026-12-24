/// تنسيق أرقام ومبالغ وتواريخ (intl) — أرقام لاتينية tabular ثابتة العرض.
/// كل مبالغ الواجهة قروش صحيحة.
library;

import 'package:intl/intl.dart';

import 'money.dart';

final _intFmt = NumberFormat('#,##0', 'en_US');

/// قروش → "1,250 ج" أو "12.50 ج".
String fmtMoney2(int piasters) {
  final text = piastersToText(piasters);
  final parts = text.split('.');
  final whole = int.tryParse(parts[0].replaceAll('-', '')) ?? 0;
  final sign = piasters < 0 ? '-' : '';
  final frac = parts.length > 1 ? '.${parts[1]}' : '';
  return '$sign${_intFmt.format(whole)}$frac ج';
}

String fmtQty2(num v) => _intFmt.format(v.round());

/// رقم للعدادات المتحركة (قروش → جنيهات بدون عملة).
String fmtCounter(int piasters) => piastersToText(piasters).replaceAllMapped(
    RegExp(r'^(-?\d+)'), (m) => _intFmt.format(int.parse(m.group(1)!)));

String fmtDayLabel(DateTime d) => DateFormat('EEEE d MMMM', 'ar').format(d);
String fmtDateShort(DateTime d) => DateFormat('d/M/yyyy', 'en_US').format(d);

String fmtTime12(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${d.hour < 12 ? 'صباحًا' : 'مساءً'}';
}
