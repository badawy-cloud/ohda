/// قسم «فواتير المحل» — بيت فواتير المحل اليدوية لوحده.
/// المدير بس يعمل الفاتورة ويختار المندوب المسندة له؛ المندوب
/// بيشوف اللي اتسند له ويحصّل ويسجّل كاش/تحويل/آجل.
///
/// الفاتورة ورقة مسطّرة: الصنف / الكمية / السعر تتكتب بالكيبورد بس،
/// من غير أي وحدات، وإجمالي كل سطر والفاتورة بيتحسب لوحده.
/// «ادمج معاها فاتورة جديدة» بيفتح ورقة تانية لنفس الشخص، وكل
/// الورق بيتسجل فاتورة واحدة بإجمالي مجمّع (كل بند معلّم برقم
/// ورقته) — عشان التسوية والإقفال يفضلوا مرة واحدة من غير ازدواج،
/// ومفيش خصم من عهدة العربية أبدًا.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../models.dart';
import '../../screens.dart' show InvoiceTile;
import '../../shared_widgets/app_widgets.dart';
import '../../store.dart';
import '../../widgets.dart';

/// عدد ورق الفاتورة المدمجة من بنودها (1 لو فاتورة عادية).
int shopInvoiceSheetCount(Invoice inv) {
  var maxSheet = 1;
  for (final it in inv.manualItems) {
    final s = (it['sheet'] as num?)?.toInt() ?? 1;
    if (s > maxSheet) maxSheet = s;
  }
  return maxSheet;
}

class ShopInvoicesScreen extends StatefulWidget {
  final AppController c;

  /// يوم الفتح (من كارت تحصيل على الرئيسية مثلًا) — من غيره
  /// بيفتح على النهارده، ففاتورة إمبارح اللي لسه ما اتحصّلتش
  /// كانت تختفي عن المندوب.
  final DateTime? initialDay;
  const ShopInvoicesScreen({super.key, required this.c, this.initialDay});
  @override
  State<ShopInvoicesScreen> createState() => _ShopInvoicesScreenState();
}

class _ShopInvoicesScreenState extends State<ShopInvoicesScreen> {
  late DateTime day;
  String? repId;

  @override
  void initState() {
    super.initState();
    final now = widget.initialDay ?? cairoNow();
    day = DateTime(now.year, now.month, now.day);
  }

  String get _effectiveRepId {
    final c = widget.c;
    if (!c.isManager) return c.me!.userId;
    if (repId != null && c.reps.any((r) => r.userId == repId)) return repId!;
    return c.reps.isNotEmpty ? c.reps.first.userId : c.me!.userId;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final rid = _effectiveRepId;
    final isToday = sameDay(day, cairoNow());
    final invoices = c.invoicesForDay(rid, day);
    // الإجماليات من المحسوبة بس: المرفوضة ظاهرة تحت بسببها، بس
    // داخلة في الإجمالي كانت بتزوّد «لسه ما اتسوتش» بفلوس ما تتسواش.
    final counted = invoices.where((i) => i.countsInTotals).toList();
    final total = counted.fold(0, (s, i) => s + i.totalPiasters);
    final settledPaid =
        counted.where((i) => i.isSettled).fold(0, (s, i) => s + i.paidPiasters);
    final unsettled = counted
        .where((i) => i.isUnsettled)
        .fold(0, (s, i) => s + i.totalPiasters);

    return Scaffold(
      appBar: AppBar(title: const Text('فواتير المحل')),
      floatingActionButton: !c.isManager
          ? null
          : FloatingActionButton.extended(
              onPressed: () => Navigator.push(
                  context,
                  sharedAxisRoute(
                      ShopInvoiceEditorPage(c: c, repId: rid, date: day))),
              icon: const Icon(Icons.receipt_outlined),
              label: const Text('فاتورة محل جديدة'),
            ),
      body: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 96),
        children: [
          Row(
            children: [
              IconButton.filledTonal(
                icon: const Icon(Icons.chevron_right),
                tooltip: 'اليوم اللي قبله',
                onPressed: () =>
                    setState(() => day = day.subtract(const Duration(days: 1))),
              ),
              Expanded(
                child: TextButton.icon(
                  icon: const Icon(Icons.calendar_month_outlined),
                  label: Text('${fmtDate(day)}${isToday ? ' (النهارده)' : ''}',
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold)),
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: day,
                      firstDate: DateTime(2024),
                      lastDate: cairoNow().add(const Duration(days: 1)),
                    );
                    if (picked != null) {
                      setState(() => day =
                          DateTime(picked.year, picked.month, picked.day));
                    }
                  },
                ),
              ),
              IconButton.filledTonal(
                icon: const Icon(Icons.chevron_left),
                tooltip: 'اليوم اللي بعده',
                onPressed: isToday
                    ? null
                    : () =>
                        setState(() => day = day.add(const Duration(days: 1))),
              ),
            ],
          ),
          if (c.isManager && c.reps.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              children: [
                for (final r in c.reps)
                  ChoiceChip(
                    label: Text(r.displayName),
                    selected: rid == r.userId,
                    onSelected: (_) => setState(() => repId = r.userId),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Card(
            color: AppColors.navy,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('فواتير محل ${fmtDate(day)}',
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16)),
                  const SizedBox(height: 6),
                  Text(
                    '${counted.length} فاتورة • الإجمالي ${fmtMoney(total)} • '
                    'اتسوى مدفوع ${fmtMoney(settledPaid)} • '
                    'لسه ما اتسوتش ${fmtMoney(unsettled)}',
                    style: const TextStyle(color: Color(0xFFF5C86B)),
                  ),
                  const SizedBox(height: 4),
                  Text(
                      c.isManager
                          ? 'انت بتعمل الفاتورة وتختار المندوب اللي هيحصّلها — فواتير من حاجات المحل، مش من عهدة العربية.'
                          : 'دي فواتير محل المدير عملها وأسندها ليك — حصّلها وسجّل كاش/تحويل/آجل. مش من عهدة العربية.',
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (invoices.isEmpty)
            EmptyState(
                icon: Icons.receipt_outlined,
                title: 'مفيش فواتير محل في اليوم ده',
                subtitle: c.isManager
                    ? 'دوس «فاتورة محل جديدة»، اختار المندوب اللي هيحصّل، واكتب الصنف والكمية والسعر بالكيبورد.'
                    : 'المدير لسه ما أسندش ليك فاتورة محل في اليوم ده — لما يعمل واحدة ويختارك هتظهر هنا للتحصيل.')
          else
            for (final inv in invoices) ...[
              if (!c.isManager &&
                  inv.isUnsettled &&
                  inv.status != InvoiceStatus.cancelled &&
                  inv.status != InvoiceStatus.rejected)
                const Padding(
                  padding: EdgeInsetsDirectional.only(start: 4, bottom: 4),
                  child: Text('فاتورة محل للتحصيل',
                      style: TextStyle(
                          fontWeight: FontWeight.bold, color: AppColors.amber)),
                ),
              if (shopInvoiceSheetCount(inv) > 1)
                Padding(
                  padding:
                      const EdgeInsetsDirectional.only(start: 4, bottom: 4),
                  child: Text(
                      'فاتورة مدمجة: ${shopInvoiceSheetCount(inv)} ورق لنفس الشخص — إجماليها ${fmtMoney(inv.totalPiasters)}',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, color: AppColors.amber)),
                ),
              InvoiceTile(c: c, inv: inv),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }
}

class _SheetRow {
  final item = TextEditingController();
  final qty = TextEditingController();
  final price = TextEditingController();
  void dispose() {
    item.dispose();
    qty.dispose();
    price.dispose();
  }

  int get lineTotal {
    final q = parseArabicDouble(qty.text) ?? 0;
    final p = parsePiasters(price.text) ?? 0;
    return (q * p).round();
  }

  bool get filled => item.text.trim().isNotEmpty && lineTotal > 0;
  bool get touched =>
      item.text.trim().isNotEmpty ||
      qty.text.trim().isNotEmpty ||
      price.text.trim().isNotEmpty;
}

class _Sheet {
  final rows = <_SheetRow>[_SheetRow(), _SheetRow(), _SheetRow()];
  int get subtotal => rows.fold(0, (s, r) => s + r.lineTotal);
  bool get hasFilled => rows.any((r) => r.filled);
  void dispose() {
    for (final r in rows) {
      r.dispose();
    }
  }
}

class ShopInvoiceEditorPage extends StatefulWidget {
  final AppController c;
  final String repId;
  final DateTime date;
  const ShopInvoiceEditorPage(
      {super.key, required this.c, required this.repId, required this.date});
  @override
  State<ShopInvoiceEditorPage> createState() => _ShopInvoiceEditorPageState();
}

class _ShopInvoiceEditorPageState extends State<ShopInvoiceEditorPage> {
  final sheets = <_Sheet>[_Sheet()];
  final number = TextEditingController();
  final note = TextEditingController();
  final photoTotal = TextEditingController();
  String? customerId;
  String? assignedRepId;
  Uint8List? imageBytes;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    // المندوب الممرّر (المختار في القسم/اليوم) متعلم جاهز، والمدير
    // يقدر يغيّره — بس لازم مندوب نشط مختار قبل الحفظ.
    if (widget.c.reps
        .any((r) => r.userId == widget.repId && r.active)) {
      assignedRepId = widget.repId;
    }
  }

  @override
  void dispose() {
    for (final s in sheets) {
      s.dispose();
    }
    number.dispose();
    note.dispose();
    photoTotal.dispose();
    super.dispose();
  }

  int get _combined => sheets.fold(0, (s, sh) => s + sh.subtotal);
  bool get _hasItems => sheets.any((s) => s.hasFilled);
  int get _total =>
      _hasItems ? _combined : (parsePiasters(photoTotal.text) ?? 0);

  Future<void> _pick(ImageSource source) async {
    final file = await ImagePicker().pickImage(
        source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 72);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (mounted) setState(() => imageBytes = bytes);
  }

  Future<void> _save(List<Customer> customers) async {
    if (busy) return;
    if (assignedRepId == null) {
      showMsg(context, 'اختار المندوب اللي هيحصّل الفاتورة الأول',
          error: true);
      return;
    }
    final customer = customers.where((cu) => cu.id == customerId).firstOrNull;
    if (customer == null) {
      showMsg(context, 'اختار العميل/المحل الأول', error: true);
      return;
    }
    // سطر مكتوب نصه ومش كامل ما يضيعش بصمت.
    final incomplete =
        sheets.any((s) => s.rows.any((r) => r.touched && !r.filled));
    if (incomplete) {
      showMsg(context, 'فيه سطر ناقص — كمّل الصنف والكمية والسعر أو امسحه',
          error: true);
      return;
    }
    if (_total <= 0) {
      showMsg(context, 'اكتب بنود الفاتورة أو صوّرها وحط قيمتها', error: true);
      return;
    }
    final items = <Map<String, dynamic>>[
      for (var si = 0; si < sheets.length; si++)
        for (final r in sheets[si].rows)
          if (r.filled)
            {
              'description': r.item.text.trim(),
              'quantity': parseArabicDouble(r.qty.text) ?? 1,
              'unit_price_piasters': parsePiasters(r.price.text) ?? 0,
              'line_total_piasters': r.lineTotal,
              'sheet': si + 1,
            },
    ];
    setState(() => busy = true);
    final err = await widget.c.submitInvoice(
      repId: assignedRepId!,
      date: widget.date,
      shopName: customer.name,
      customerId: customer.id,
      manualItems: items,
      invoiceNumber: number.text.trim().isEmpty ? null : number.text.trim(),
      totalPiasters: _total,
      note: note.text.trim().isEmpty ? null : note.text.trim(),
      imageBytes: imageBytes,
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      showMsg(context, err, error: true);
    } else {
      showMsg(context,
          'اتسجلت فاتورة المحل ليوم ${fmtDate(widget.date)}${sheets.length > 1 ? ' مدمجة من ${sheets.length} ورق' : ''} وأُسندت لـ${widget.c.memberName(assignedRepId!)} — هو اللي هيحصّلها ويسجّل كاش/تحويل/آجل');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    if (!c.isManager) {
      return Scaffold(
        appBar: AppBar(title: Text('فاتورة محل — ${fmtDate(widget.date)}')),
        body: const EmptyState(
          icon: Icons.lock_outline,
          title: 'فاتورة المحل المدير بس هو اللي يعملها ويختار المندوب',
          subtitle:
              'انت دورك تحصّل الفاتورة اللي المدير يسندها ليك وتسجّلها كاش/تحويل/آجل من قسم فواتير المحل.',
        ),
      );
    }
    final activeReps = c.reps.where((r) => r.active).toList();
    final customers = c.customers.where((cu) => cu.active).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final customerName =
        customers.where((cu) => cu.id == customerId).firstOrNull?.name;

    return Scaffold(
      appBar: AppBar(title: Text('فاتورة محل — ${fmtDate(widget.date)}')),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border:
                Border(top: BorderSide(color: Theme.of(context).dividerColor)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        sheets.length > 1
                            ? 'الإجمالي المجمّع (${sheets.length} ورق)'
                            : 'إجمالي الفاتورة',
                        style: const TextStyle(fontSize: 12)),
                    Text(fmtMoney(_total),
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, fontSize: 22)),
                  ],
                ),
              ),
              FilledButton.icon(
                onPressed: busy ? null : () => _save(customers),
                icon: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.4))
                    : const Icon(Icons.check),
                label: Text(busy ? 'جارٍ التأكيد…' : 'سجّل الفاتورة'),
              ),
            ],
          ),
        ),
      ),
      body: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          DropdownButtonFormField<String>(
            // مندوب اتوقف والصفحة مفتوحة: القيمة بره القائمة بتوقع
            // الـ Dropdown، فتتصفّر ويختار المدير من جديد.
            value: activeReps.any((r) => r.userId == assignedRepId)
                ? assignedRepId
                : null,
            isExpanded: true,
            decoration: const InputDecoration(
                labelText: 'المندوب اللي هيحصّل *',
                helperText: 'المدير يعمل الفاتورة ويختار المندوب — هو اللي هيحصّل ويسجّل.',
                prefixIcon: Icon(Icons.person_outline)),
            items: [
              for (final r in activeReps)
                DropdownMenuItem(value: r.userId, child: Text(r.displayName)),
            ],
            onChanged:
                busy ? null : (v) => setState(() => assignedRepId = v),
          ),
          if (activeReps.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                  'مفيش مندوب نشط — فعّل أو ضيف مندوب الأول عشان تسند له الفاتورة.'),
            ),
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            value: customerId,
            isExpanded: true,
            decoration: const InputDecoration(
                labelText: 'العميل / المحل *',
                prefixIcon: Icon(Icons.storefront_outlined)),
            items: [
              for (final cu in customers)
                DropdownMenuItem(value: cu.id, child: Text(cu.name)),
            ],
            onChanged: busy ? null : (v) => setState(() => customerId = v),
          ),
          if (customers.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                  'مفيش عملاء في خط السير — ضيف العميل الأول من تبويب العملاء.'),
            ),
          const SizedBox(height: 14),
          for (var si = 0; si < sheets.length; si++) ...[
            _InvoiceSheet(
              index: si,
              sheet: sheets[si],
              customerName: customerName,
              date: widget.date,
              busy: busy,
              onChanged: () => setState(() {}),
              onRemoveSheet: sheets.length == 1
                  ? null
                  : () => setState(() => sheets.removeAt(si).dispose()),
            ),
            const SizedBox(height: 14),
          ],
          OutlinedButton.icon(
            onPressed: busy
                ? null
                : () {
                    if (customerId == null) {
                      showMsg(context,
                          'اختار العميل/المحل الأول عشان الفاتورة التانية تبقى لنفس الشخص',
                          error: true);
                      return;
                    }
                    setState(() => sheets.add(_Sheet()));
                  },
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('ادمج معاها فاتورة جديدة'),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
                'الفاتورة اتملّت؟ دوس «ادمج معاها فاتورة جديدة» هيفتح ورقة تانية لنفس الشخص، والإجمالي هيتجمع.',
                textAlign: TextAlign.center),
          ),
          const SizedBox(height: 20),
          const Text('أو صوّر الفاتورة وحط قيمتها',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          if (imageBytes != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Image.memory(imageBytes!,
                  height: 200,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) =>
                      const Icon(Icons.broken_image_outlined)),
            ),
            const SizedBox(height: 8),
          ],
          Row(children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: busy ? null : () => _pick(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('كاميرا'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: busy ? null : () => _pick(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('المعرض'),
              ),
            ),
          ]),
          if (!_hasItems) ...[
            const SizedBox(height: 12),
            TextField(
              controller: photoTotal,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                  labelText: 'قيمة الفاتورة *',
                  helperText: 'من الصورة أو من الفاتورة المكتوبة'),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
              controller: number,
              decoration:
                  const InputDecoration(labelText: 'رقم الفاتورة (لو موجود)')),
          const SizedBox(height: 12),
          TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
              maxLines: 2),
        ],
      ),
    );
  }
}

/// ورقة فاتورة مسطّرة: رأس كحلي، أعمدة الصنف/الكمية/السعر/الإجمالي،
/// سطور كتابة على خطوط، وإجمالي الورقة تحت.
class _InvoiceSheet extends StatelessWidget {
  final int index;
  final _Sheet sheet;
  final String? customerName;
  final DateTime date;
  final bool busy;
  final VoidCallback onChanged;
  final VoidCallback? onRemoveSheet;
  const _InvoiceSheet({
    required this.index,
    required this.sheet,
    required this.customerName,
    required this.date,
    required this.busy,
    required this.onChanged,
    required this.onRemoveSheet,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final paper = dark ? AppColors.darkCard : const Color(0xFFFFFBF2);
    final line = dark ? AppColors.darkBorder : const Color(0xFFE7DCC4);
    const headerStyle =
        TextStyle(color: Color(0xFFF5C86B), fontWeight: FontWeight.bold);

    Widget cell(Widget child, int flex) => Expanded(
          flex: flex,
          child: Container(
            decoration: BoxDecoration(
                border: BorderDirectional(end: BorderSide(color: line))),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: child,
          ),
        );

    InputDecoration fieldDeco(String hint) => InputDecoration(
          hintText: hint,
          isDense: true,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        );

    return Container(
      decoration: BoxDecoration(
        color: paper,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: line),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 10,
              offset: const Offset(0, 3)),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: AppColors.navy,
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Row(
              children: [
                const Icon(Icons.receipt_outlined,
                    color: Color(0xFFF5C86B), size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'فاتورة محل ${index + 1}${customerName != null ? ' — $customerName' : ''}',
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
                Text(fmtDate(date),
                    style:
                        const TextStyle(color: Colors.white70, fontSize: 12)),
                if (onRemoveSheet != null)
                  IconButton(
                    tooltip: 'شيل الورقة دي',
                    visualDensity: VisualDensity.compact,
                    onPressed: busy ? null : onRemoveSheet,
                    icon: const Icon(Icons.close, color: Colors.white70),
                  ),
              ],
            ),
          ),
          Container(
            decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: line, width: 1.4))),
            child: Row(
              children: [
                cell(
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('الصنف', style: headerStyle)),
                    5),
                cell(
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('الكمية', style: headerStyle)),
                    2),
                cell(
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('السعر', style: headerStyle)),
                    3),
                Expanded(
                  flex: 3,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    child: Text('الإجمالي', style: headerStyle),
                  ),
                ),
              ],
            ),
          ),
          for (var i = 0; i < sheet.rows.length; i++)
            Container(
              decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: line))),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  cell(
                      TextField(
                        controller: sheet.rows[i].item,
                        enabled: !busy,
                        onChanged: (_) => onChanged(),
                        decoration: fieldDeco('اكتب الصنف'),
                      ),
                      5),
                  cell(
                      TextField(
                        controller: sheet.rows[i].qty,
                        enabled: !busy,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        onChanged: (_) => onChanged(),
                        decoration: fieldDeco('0'),
                      ),
                      2),
                  cell(
                      TextField(
                        controller: sheet.rows[i].price,
                        enabled: !busy,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        onChanged: (_) => onChanged(),
                        decoration: fieldDeco('0'),
                      ),
                      3),
                  Expanded(
                    flex: 3,
                    child: Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              sheet.rows[i].lineTotal > 0
                                  ? fmtMoney(sheet.rows[i].lineTotal)
                                  : '—',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'شيل السطر',
                          visualDensity: VisualDensity.compact,
                          iconSize: 18,
                          onPressed: busy || sheet.rows.length == 1
                              ? null
                              : () {
                                  sheet.rows.removeAt(i).dispose();
                                  onChanged();
                                },
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          Row(
            children: [
              TextButton.icon(
                onPressed: busy
                    ? null
                    : () {
                        sheet.rows.add(_SheetRow());
                        onChanged();
                      },
                icon: const Icon(Icons.add, size: 18),
                label: const Text('سطر جديد'),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 14),
                  child: Text('إجمالي الورقة: ${fmtMoney(sheet.subtotal)}',
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w900, fontSize: 16)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
