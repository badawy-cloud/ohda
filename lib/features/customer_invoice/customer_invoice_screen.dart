/// فاتورة زبون بنفس ورقة فواتير المحل المسطّرة.
///
/// الزبون: اختار مسجل أو سجّل جديد (الاسم ورقمه) فيتخزن في قاعدة
/// البيانات (طابور أوفلاين لو مفيش نت). الأصناف ما تتكتبش: دوس
/// «اختار» واختار من منتجات العربية، الكمية والسعر متسعر جاهز،
/// دوس «تم» فيظهر السطر في الورقة. الحفظ بيخصم عهدة العربية
/// ويسجل الدفع/الآجل زي أي بيع، وبعدها مشاركة واتساب/نسخ.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/launcher_service.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../data/models/orders.dart';
import '../../models.dart';
import '../../shared_widgets/app_widgets.dart';
import '../../widgets.dart';

/// زبون مكرر بنفس الرقم (بعد تطبيع الأرقام العربية) أو نفس الاسم.
Customer? findDuplicateCustomer(
    List<Customer> customers, String name, String phone) {
  final digits = normalizePhoneKey(phone);
  final normName = normalizeArabicSearch(name);
  for (final cu in customers) {
    if (!cu.active) continue;
    final cuDigits = normalizePhoneKey(cu.phone ?? '');
    if (digits.length >= 7 && cuDigits == digits) return cu;
    if (normName.isNotEmpty &&
        normalizeArabicSearch(cu.name) == normName &&
        digits.isEmpty) {
      return cu;
    }
  }
  return null;
}

/// نص مشاركة الفاتورة (واتساب/نسخ/رسالة).
String buildCustomerInvoiceShareText({
  required String customerName,
  required List<OrderItem> items,
  required int totalPiasters,
  required int paidPiasters,
  required DateTime date,
  int sheets = 1,
  int oldDebtCollectedPiasters = 0,
}) {
  final b = StringBuffer()
    ..writeln('فاتورة — $customerName')
    ..writeln('التاريخ: ${fmtDate(date)}')
    ..writeln('——————————');
  for (final i in items) {
    b.writeln(
        '${i.productName} × ${i.quantity} ${i.unitName} = ${fmtMoney(i.lineTotalPiasters)}');
  }
  b
    ..writeln('——————————')
    ..writeln('الإجمالي: ${fmtMoney(totalPiasters)}')
    ..writeln('المدفوع: ${fmtMoney(paidPiasters)}');
  if (oldDebtCollectedPiasters > 0) {
    b
      ..writeln(
          'تحصيل آجل قديم: ${fmtMoney(oldDebtCollectedPiasters)}')
      ..writeln(
          'إجمالي المتحصل دلوقتي: ${fmtMoney(paidPiasters + oldDebtCollectedPiasters)}');
  }
  final rest = totalPiasters - paidPiasters;
  if (rest > 0) b.writeln('الباقي آجل: ${fmtMoney(rest)}');
  if (sheets > 1) b.writeln('(فاتورة مدمجة من $sheets ورق)');
  b.writeln('شكرًا لتعاملكم معنا');
  return b.toString().trim();
}

class CustomerInvoiceScreen extends ConsumerStatefulWidget {
  final Customer? initialCustomer;
  const CustomerInvoiceScreen({super.key, this.initialCustomer});
  @override
  ConsumerState<CustomerInvoiceScreen> createState() => _State();
}

class _State extends ConsumerState<CustomerInvoiceScreen> {
  String? customerId;
  final sheets = <List<OrderItem>>[<OrderItem>[]];
  final search = TextEditingController();
  final newName = TextEditingController();
  final newPhone = TextEditingController();
  final partialAmount = TextEditingController();
  final oldAmount = TextEditingController();
  bool showNew = false;
  bool whatsappSame = true;
  bool busy = false;
  bool collectOld = false;
  String payment = PaymentTypes.cash;
  String partialChannel = PaymentTypes.cash;

  @override
  void initState() {
    super.initState();
    customerId = widget.initialCustomer?.id;
  }

  @override
  void dispose() {
    search.dispose();
    newName.dispose();
    newPhone.dispose();
    partialAmount.dispose();
    oldAmount.dispose();
    super.dispose();
  }

  List<OrderItem> get _items => [for (final s in sheets) ...s];
  int get _total => _items.fold(0, (s, i) => s + i.lineTotalPiasters);
  int get _paid => switch (payment) {
        PaymentTypes.cash || PaymentTypes.transfer => _total,
        PaymentTypes.partial => parsePiasters(partialAmount.text) ?? 0,
        _ => 0,
      };

  int _reservedPieces(String productId) => _items
      .where((i) => i.productId == productId)
      .fold(0, (s, i) => s + i.baseQuantity);

  Future<void> _registerCustomer(AppController c) async {
    final name = newName.text.trim();
    final phone = newPhone.text.trim();
    if (name.isEmpty) {
      showMsg(context, 'اكتب اسم الزبون', error: true);
      return;
    }
    final dup = findDuplicateCustomer(c.customers, name, phone);
    if (dup != null) {
      setState(() {
        customerId = dup.id;
        showNew = false;
      });
      showMsg(context, 'الزبون ده مسجل أصلًا: ${dup.name} — اخترته لك');
      return;
    }
    setState(() => busy = true);
    final before = c.customers.map((e) => e.id).toSet();
    final err = await c.saveCustomer(Customer(
      id: '',
      businessId: c.business?.id ?? '',
      name: name,
      phone: phone.isEmpty ? null : phone,
      whatsapp: whatsappSame && phone.isNotEmpty ? phone : null,
      assignedRepId: c.isManager ? null : c.me?.userId,
    ));
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      showMsg(context, err, error: true);
      return;
    }
    final added =
        c.customers.where((e) => !before.contains(e.id)).firstOrNull ??
            c.customers.where((e) => e.name == name).lastOrNull;
    setState(() {
      customerId = added?.id;
      showNew = false;
    });
    showMsg(context,
        'اتسجل الزبون $name في قاعدة البيانات${added?.pendingSync == true ? ' وهيتزامن لما النت يرجع' : ''}');
  }

  Future<void> _chooseProduct(
      AppController c, int sheetIndex, String repId) async {
    final item = await showAppSheet<OrderItem>(
      context,
      _ProductChooser(
        c: c,
        repId: repId,
        reservedPieces: _reservedPieces,
      ),
    );
    if (item == null || !mounted) return;
    setState(() {
      final lines = sheets[sheetIndex];
      final i = lines.indexWhere((l) =>
          l.productId == item.productId &&
          l.productUnitId == item.productUnitId);
      if (i >= 0) {
        lines[i] = lines[i]
            .copyWith(quantity: lines[i].quantity + item.quantity);
      } else {
        lines.add(item);
      }
    });
  }

  Future<void> _save(AppController c, Customer customer) async {
    if (busy) return;
    if (_items.isEmpty) {
      showMsg(context, 'دوس «اختار» واختار صنف من العربية الأول',
          error: true);
      return;
    }
    if (payment == PaymentTypes.partial &&
        (_paid <= 0 || _paid >= _total)) {
      showMsg(context, 'الجزئي لازم يكون جزء من الإجمالي والباقي آجل',
          error: true);
      return;
    }
    final oldParsed =
        parseOldDebtCollection(oldAmount.text, collecting: collectOld);
    if (!oldParsed.valid) {
      showMsg(context,
          'اكتب مبلغ تحصيل الآجل القديم صح أو اقفل تحصيل الآجل',
          error: true);
      return;
    }
    final oldCollection = oldParsed.piasters;
    if (oldCollection > customer.currentDebtPiasters) {
      showMsg(context,
          'تحصيل الآجل القديم أكبر من الدين الحالي ${fmtMoney(customer.currentDebtPiasters)}',
          error: true);
      return;
    }
    setState(() => busy = true);
    final err = await c.submitCustomerOrder(
      customer: customer,
      items: _items,
      paymentChannel:
          payment == PaymentTypes.partial ? partialChannel : payment,
      paidPiasters: _paid,
      oldDebtCollectionPiasters: oldCollection,
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      showMsg(context, err, error: true);
      return;
    }
    final online = c.sync.state.online;
    showMsg(context,
        online ? 'اتحفظت الفاتورة واتخصمت من العربية ✅' : 'اتحفظت الفاتورة ⏳ وهيتزامن لما النت يرجع');
    await _shareSheet(customer, oldCollection);
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  Future<void> _shareSheet(
      Customer customer, int oldDebtCollectedPiasters) async {
    final text = buildCustomerInvoiceShareText(
      customerName: customer.name,
      items: _items,
      totalPiasters: _total,
      paidPiasters: _paid,
      date: cairoNow(),
      sheets: sheets.length,
      oldDebtCollectedPiasters: oldDebtCollectedPiasters,
    );
    final phone = customer.whatsapp ?? customer.phone;
    await showAppSheet<void>(
      context,
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('شارك الفاتورة',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(text),
            ),
            const SizedBox(height: 14),
            if (phone != null && phone.trim().isNotEmpty)
              FilledButton.icon(
                onPressed: () async {
                  await LauncherService.whatsApp(phone, message: text);
                  if (mounted) Navigator.pop(context);
                },
                icon: const Icon(Icons.chat_outlined),
                label: const Text('ابعت واتساب للزبون'),
              ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (!mounted) return;
                showMsg(context, 'اتنسخت الفاتورة — الصقها في أي مكان');
                Navigator.pop(context);
              },
              icon: const Icon(Icons.copy_outlined),
              label: const Text('نسخ الفاتورة'),
            ),
            if (phone != null && phone.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  await launchUrl(Uri.parse(
                      'sms:${LauncherService.dialNumber(phone)}?body=${Uri.encodeComponent(text)}'));
                  if (mounted) Navigator.pop(context);
                },
                icon: const Icon(Icons.mail_outline),
                label: const Text('ابعت رسالة SMS'),
              ),
            ],
            const SizedBox(height: 10),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('من غير مشاركة'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final repId = c.me?.userId;
    final mine = c.customers
        .where((cu) =>
            cu.active &&
            (c.isManager || repId == null || cu.belongsTo(repId)))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final q = search.text.trim();
    final matches = q.isEmpty
        ? mine.take(6).toList()
        : mine
            .where((cu) =>
                arabicSearchMatches(
                    '${cu.name} ${cu.phone ?? ''}', q))
            .take(8)
            .toList();
    final customer =
        mine.where((cu) => cu.id == customerId).firstOrNull ??
            c.customers.where((cu) => cu.id == customerId).firstOrNull;
    final dup = showNew
        ? findDuplicateCustomer(
            c.customers, newName.text, newPhone.text)
        : null;

    return Scaffold(
      appBar: AppBar(title: const Text('فاتورة زبون')),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border: Border(
                top: BorderSide(color: Theme.of(context).dividerColor)),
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
                onPressed: busy || customer == null || repId == null
                    ? null
                    : () => _save(c, customer),
                icon: busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.4))
                    : const Icon(Icons.check),
                label: Text(busy ? 'جارٍ التأكيد…' : 'احفظ الفاتورة'),
              ),
            ],
          ),
        ),
      ),
      body: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          const Text('الزبون',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          if (customer != null)
            Card(
              child: ListTile(
                leading: const Icon(Icons.person_outline),
                title: Text(customer.name,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text([
                  if ((customer.phone ?? '').isNotEmpty) customer.phone!,
                  'آجل ${fmtMoney(customer.currentDebtPiasters)}',
                  if (customer.pendingSync) 'هيتزامن لما النت يرجع',
                ].join(' • ')),
                trailing: TextButton(
                  onPressed:
                      busy ? null : () => setState(() => customerId = null),
                  child: const Text('غيّر'),
                ),
              ),
            )
          else ...[
            TextField(
              controller: search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'دوّر على زبون مسجل بالاسم أو الرقم',
                prefixIcon: Icon(Icons.search),
              ),
            ),
            const SizedBox(height: 8),
            for (final cu in matches)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.storefront_outlined),
                  title: Text(cu.name),
                  subtitle: Text(
                      '${cu.phone ?? 'من غير رقم'} • آجل ${fmtMoney(cu.currentDebtPiasters)}'),
                  onTap: () => setState(() => customerId = cu.id),
                ),
              ),
            OutlinedButton.icon(
              onPressed: () => setState(() => showNew = !showNew),
              icon: const Icon(Icons.person_add_outlined),
              label: const Text('زبون جديد — سجّله'),
            ),
            if (showNew) ...[
              const SizedBox(height: 10),
              TextField(
                controller: newName,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    labelText: 'اسم الزبون *',
                    prefixIcon: Icon(Icons.person_outline)),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: newPhone,
                keyboardType: TextInputType.phone,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    labelText: 'رقم التليفون',
                    prefixIcon: Icon(Icons.call_outlined)),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: whatsappSame,
                onChanged: (v) =>
                    setState(() => whatsappSame = v ?? true),
                title: const Text('الواتساب نفس رقم التليفون'),
              ),
              if (dup != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                      'تنبيه: فيه زبون مسجل بنفس الرقم/الاسم: ${dup.name} — دوس تسجيل وهنختاره بدل ما يتكرر.',
                      style: const TextStyle(color: AppColors.amber)),
                ),
              FilledButton.tonalIcon(
                onPressed: busy ? null : () => _registerCustomer(c),
                icon: const Icon(Icons.save_outlined),
                label: const Text('سجّل الزبون في قاعدة البيانات'),
              ),
            ],
          ],
          const SizedBox(height: 18),
          for (var si = 0; si < sheets.length; si++) ...[
            _CustomerSheet(
              index: si,
              lines: sheets[si],
              customerName: customer?.name,
              busy: busy,
              onChoose: customer == null || repId == null
                  ? null
                  : () => _chooseProduct(c, si, repId),
              onRemoveLine: (i) => setState(() => sheets[si].removeAt(i)),
              onRemoveSheet: sheets.length == 1
                  ? null
                  : () => setState(() => sheets.removeAt(si)),
            ),
            const SizedBox(height: 14),
          ],
          OutlinedButton.icon(
            onPressed: busy || customer == null
                ? null
                : () => setState(() => sheets.add(<OrderItem>[])),
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('ادمج معاها فاتورة جديدة'),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
                'الفاتورة اتملّت؟ دوس «ادمج معاها فاتورة جديدة» هيفتح ورقة تانية لنفس الزبون، والإجمالي هيتجمع وبيتخصم من العربية مرة واحدة.',
                textAlign: TextAlign.center),
          ),
          const SizedBox(height: 20),
          const Text('الدفع',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          PaymentSelector(
            value: payment,
            onChanged: (v) => setState(() => payment = v),
          ),
          if (payment == PaymentTypes.partial) ...[
            const SizedBox(height: 12),
            TextField(
              controller: partialAmount,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'المدفوع دلوقتي',
                suffixText: 'ج',
                helperText:
                    'من إجمالي الفاتورة ${fmtMoney(_total)} والباقي آجل',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              for (final ch in [PaymentTypes.cash, PaymentTypes.transfer])
                ChoiceChip(
                  label: Text('الجزء المدفوع ${PaymentTypes.labels[ch]}'),
                  selected: partialChannel == ch,
                  onSelected: (_) =>
                      setState(() => partialChannel = ch),
                ),
            ]),
          ],
          if (customer != null && customer.currentDebtPiasters > 0) ...[
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () => setState(() {
                collectOld = !collectOld;
                if (collectOld && oldAmount.text.isEmpty) {
                  oldAmount.text =
                      piastersToText(customer.currentDebtPiasters);
                }
              }),
              icon: Icon(collectOld
                  ? Icons.check_circle
                  : Icons.add_circle_outline),
              label: Text(collectOld
                  ? 'هنحصّل آجل قديم مع الفاتورة'
                  : 'تحصيل آجل قديم مع الفاتورة'),
            ),
            if (collectOld) ...[
              const SizedBox(height: 10),
              TextField(
                controller: oldAmount,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'مبلغ التحصيل القديم',
                  suffixText: 'ج',
                  helperText:
                      'أقصى حاجة الدين الحالي ${fmtMoney(customer.currentDebtPiasters)}',
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
  T? get lastOrNull => isEmpty ? null : last;
}

/// ورقة مسطّرة زي فواتير المحل، بس السطر بييجي من «اختار».
class _CustomerSheet extends StatelessWidget {
  final int index;
  final List<OrderItem> lines;
  final String? customerName;
  final bool busy;
  final VoidCallback? onChoose;
  final ValueChanged<int> onRemoveLine;
  final VoidCallback? onRemoveSheet;
  const _CustomerSheet({
    required this.index,
    required this.lines,
    required this.customerName,
    required this.busy,
    required this.onChoose,
    required this.onRemoveLine,
    required this.onRemoveSheet,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final paper = dark ? AppColors.darkCard : const Color(0xFFFFFBF2);
    final line = dark ? AppColors.darkBorder : const Color(0xFFE7DCC4);
    const headerStyle =
        TextStyle(color: Color(0xFFF5C86B), fontWeight: FontWeight.bold);
    final subtotal = lines.fold(0, (s, i) => s + i.lineTotalPiasters);

    Widget cell(Widget child, int flex) => Expanded(
          flex: flex,
          child: Container(
            decoration: BoxDecoration(
                border: BorderDirectional(end: BorderSide(color: line))),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
            child: child,
          ),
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
                    'فاتورة زبون ${index + 1}${customerName != null ? ' — $customerName' : ''}',
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
                Text(fmtDate(cairoNow()),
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
            child: Row(children: [
              cell(const Text('الصنف', style: headerStyle), 5),
              cell(const Text('الكمية', style: headerStyle), 2),
              cell(const Text('السعر', style: headerStyle), 3),
              Expanded(
                flex: 3,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                  child: Text('الإجمالي', style: headerStyle),
                ),
              ),
            ]),
          ),
          for (var i = 0; i < lines.length; i++)
            Container(
              decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: line))),
              child: Row(children: [
                cell(
                    Text('${lines[i].productName} (${lines[i].unitName})',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    5),
                cell(Text('${lines[i].quantity}'), 2),
                cell(Text(fmtMoney(lines[i].unitPricePiasters)), 3),
                Expanded(
                  flex: 3,
                  child: Row(children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(fmtMoney(lines[i].lineTotalPiasters),
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                    IconButton(
                      tooltip: 'شيل السطر',
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      onPressed: busy ? null : () => onRemoveLine(i),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ]),
                ),
              ]),
            ),
          Container(
            decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: line))),
            child: Row(children: [
              cell(
                  FilledButton.tonalIcon(
                    onPressed: busy ? null : onChoose,
                    icon: const Icon(Icons.shopping_bag_outlined,
                        size: 18),
                    label: const Text('اختار'),
                  ),
                  5),
              cell(const Text('—'), 2),
              cell(const Text('متسعر'), 3),
              const Expanded(
                flex: 3,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Text('—'),
                ),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 14, 10),
            child: Text('إجمالي الورقة: ${fmtMoney(subtotal)}',
                textAlign: TextAlign.end,
                style: const TextStyle(
                    fontWeight: FontWeight.w900, fontSize: 16)),
          ),
        ],
      ),
    );
  }
}

/// اختيار منتج من العربية: بحث + متاح + وحدة متسعرة + كمية + «تم».
class _ProductChooser extends StatefulWidget {
  final AppController c;
  final String repId;
  final int Function(String productId) reservedPieces;
  const _ProductChooser(
      {required this.c, required this.repId, required this.reservedPieces});
  @override
  State<_ProductChooser> createState() => _ProductChooserState();
}

class _ProductChooserState extends State<_ProductChooser> {
  final search = TextEditingController();
  final qty = TextEditingController(text: '1');
  Product? picked;
  String? unitId;

  @override
  void dispose() {
    search.dispose();
    qty.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final avail = c.availablePiecesMap(widget.repId);
    final inCar = c.activeProducts
        .where((p) =>
            (avail[p.id] ?? 0) - widget.reservedPieces(p.id) > 0 &&
            p.matches(search.text))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final p = picked;
    final units = p == null ? const [] : c.unitsFor(p);
    final unit =
        units.where((u) => u.id == unitId).firstOrNull ??
            (units.isEmpty ? null : units.first);
    final freePieces =
        p == null ? 0 : (avail[p.id] ?? 0) - widget.reservedPieces(p.id);
    final maxQty = unit == null || unit.piecesPerUnit <= 0
        ? 0
        : freePieces ~/ unit.piecesPerUnit;
    final qtyVal = int.tryParse(
            normalizeArabicDigits(qty.text).trim()) ??
        0;

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('اختار من منتجات العربية',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          TextField(
            controller: search,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'دوّر بالاسم أو الكود',
              prefixIcon: Icon(Icons.search),
            ),
          ),
          const SizedBox(height: 10),
          Flexible(
            child: inCar.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                        'مفيش منتجات متاحة في العربية بالبحث ده — العربية فاضية أو الكمية خلصت في الفاتورة.',
                        textAlign: TextAlign.center),
                  )
                : ListView(
                    shrinkWrap: true,
                    children: [
                      for (final prod in inCar)
                        ListTile(
                          selected: p?.id == prod.id,
                          leading: Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(prod.displayCode)),
                          title: Text(prod.name,
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(
                              'في العربية ${(avail[prod.id] ?? 0) - widget.reservedPieces(prod.id)} قطعة متاح'),
                          trailing: Text(fmtMoney(
                              c.unitsFor(prod).first.pricePiasters)),
                          onTap: () => setState(() {
                            picked = prod;
                            unitId = c.unitsFor(prod).first.id;
                            qty.text = '1';
                          }),
                        ),
                    ],
                  ),
          ),
          if (p != null && unit != null) ...[
            const Divider(height: 24),
            Text(p.name,
                style: const TextStyle(
                    fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final u in units)
                ChoiceChip(
                  label: Text('${u.unitName} • ${fmtMoney(u.pricePiasters)}'),
                  selected: u.id == unit.id,
                  onSelected: (_) => setState(() => unitId = u.id),
                ),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: qty,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'الكمية (${unit.unitName})',
                    helperText: 'المتاح $maxQty ${unit.unitName} من العربية',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Text('السعر متسعر', style: TextStyle(fontSize: 12)),
                  Text(fmtMoney(unit.pricePiasters),
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(
                      'الإجمالي ${fmtMoney(((qtyVal < 0 ? 0 : qtyVal > maxQty ? maxQty : qtyVal) * unit.pricePiasters).toInt())}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w900, fontSize: 16)),
                ],
              ),
            ]),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: qtyVal <= 0 || qtyVal > maxQty
                  ? null
                  : () => Navigator.pop(
                        context,
                        OrderItem(
                          productId: p.id,
                          productUnitId: unit.id,
                          productName: p.name,
                          unitName: unit.unitName,
                          quantity: qtyVal,
                          piecesPerUnit: unit.piecesPerUnit,
                          unitPricePiasters: unit.pricePiasters,
                          baseUnitPricePiasters: unit.pricePiasters,
                        ),
                      ),
              icon: const Icon(Icons.check),
              label: const Text('تم — حطها في الفاتورة'),
            ),
          ],
        ],
      ),
    );
  }
}
