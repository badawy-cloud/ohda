/// إضافة عميل: أي حد، ورصيد افتتاحي أي حد مع ledger وقت الإنشاء.
/// تعديل الدين بعد الإنشاء مدير/سوبر فقط. العميل للمندوب صاحبه.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/money.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../shared_widgets/app_widgets.dart';

class CustomerFormScreen extends ConsumerStatefulWidget {
  final Customer? customer;
  const CustomerFormScreen({super.key, this.customer});
  @override
  ConsumerState<CustomerFormScreen> createState() => _State();
}

class _State extends ConsumerState<CustomerFormScreen> {
  late final name = TextEditingController(text: widget.customer?.name ?? '');
  late final phone = TextEditingController(text: widget.customer?.phone ?? '');
  late final address =
      TextEditingController(text: widget.customer?.address ?? '');
  late final whatsapp =
      TextEditingController(text: widget.customer?.whatsapp ?? '');
  late final routeOrder =
      TextEditingController(text: '${widget.customer?.routeOrder ?? 0}');
  late final openingDebt = TextEditingController();
  String? repId;
  bool active = true;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    repId = widget.customer?.assignedRepId;
    active = widget.customer?.active ?? true;
  }

  @override
  void dispose() {
    for (final t in [name, phone, whatsapp, address, routeOrder, openingDebt]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (busy) return;
    final c = ref.read(appControllerProvider);
    if (name.text.trim().isEmpty) {
      showAppMsg(context, 'اكتب اسم العميل', error: true);
      return;
    }
    // تنبيه تكرار: نفس الاسم أو نفس الرقم عند عميل موجود.
    // الاسم بيتقارن بالتطبيع العربي زي فاتورة الزبون بالظبط:
    // «احمد» تنبّه على «أحمد» و«معدنيه» على «معدنية».
    if (widget.customer == null) {
      final n = normalizeArabicSearch(name.text);
      final ph = normalizePhoneKey(phone.text);
      final dup = c.customers.where((x) =>
          normalizeArabicSearch(x.name) == n ||
          (ph.length >= 8 && normalizePhoneKey(x.phone ?? '') == ph));
      if (dup.isNotEmpty && mounted) {
        final go = await showDialog<bool>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('عميل شبه موجود'),
            content: Text(
                'فيه عميل اسمه «${dup.first.name}» بنفس الاسم أو الرقم. تكمل إضافة عميل جديد؟'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('لا، ارجع')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('أيوه، كمّل')),
            ],
          ),
        );
        if (go != true) return;
      }
    }
    if (c.business == null) {
      showAppMsg(context, 'لسه مش مربوط بنشاط — ارجع وحاول تاني', error: true);
      return;
    }
    final openingValue = widget.customer == null
        ? (openingDebt.text.trim().isEmpty
            ? 0
            : parsePiasters(openingDebt.text))
        : 0;
    if (openingValue == null) {
      showAppMsg(context, 'اكتب رصيد افتتاحي صحيح', error: true);
      return;
    }
    final routeOrderValue = parseRouteOrder(routeOrder.text);
    if (routeOrderValue == null) {
      showAppMsg(context, 'اكتب ترتيب خط السير رقم صحيح أو سيبه فاضي',
          error: true);
      return;
    }
    if (busy) return;
    setState(() => busy = true);
    final existing = widget.customer;
    final customer = Customer(
      id: existing?.id ?? '',
      businessId: c.business!.id,
      name: name.text.trim(),
      phone: phone.text.trim().isEmpty ? null : phone.text.trim(),
      whatsapp: whatsapp.text.trim().isEmpty ? null : whatsapp.text.trim(),
      address: address.text.trim().isEmpty ? null : address.text.trim(),
      currentDebtPiasters: existing?.currentDebtPiasters ?? 0,
      routeOrder: routeOrderValue,
      assignedRepId: repId,
      active: active,
      createdBy: existing?.createdBy,
      latitude: existing?.latitude,
      longitude: existing?.longitude,
    );
    final err =
        await c.saveCustomer(customer, openingDebtPiasters: openingValue);
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) {
      showAppMsg(context, err, error: true);
    } else {
      showAppMsg(context, 'اتحفظ العميل');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final isNew = widget.customer == null;
    return Scaffold(
      appBar: AppBar(title: Text(isNew ? 'عميل جديد' : 'تعديل عميل')),
      body: ContentWidth(
        maxWidth: AppSpacing.maxFormWidth,
        child: ListView(
          padding: EdgeInsets.all(context.pagePadding),
          children: [
            TextField(
                controller: name,
                decoration:
                    const InputDecoration(labelText: 'اسم العميل / المحل', helperText: 'الاسم بس يكفي — الباقي اختياري وتقدر تكمله بعدين')),
            const SizedBox(height: 12),
            TextField(
                controller: phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                    labelText: 'رقم التليفون (اتصال/واتساب)')),
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () =>
                    setState(() => whatsapp.text = phone.text.trim()),
                icon: const Icon(Icons.copy_outlined, size: 18),
                label: const Text('الواتساب نفس رقم التليفون'),
              ),
            ),
            TextField(
                controller: whatsapp,
                keyboardType: TextInputType.phone,
                decoration:
                    const InputDecoration(labelText: 'رقم واتساب (اختياري)')),
            const SizedBox(height: 12),
            TextField(
                controller: address,
                decoration:
                    const InputDecoration(labelText: 'العنوان (لفتح الخريطة)')),
            const SizedBox(height: 12),
            LayoutBuilder(builder: (context, constraints) {
              final twoCols = constraints.maxWidth >= 420;
              final fields = [
                TextField(
                    controller: routeOrder,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: 'ترتيب خط السير')),
                if (c.isManager)
                  DropdownButtonFormField<String?>(
                    key: ValueKey(repId),
                    initialValue: c.reps.any((r) => r.userId == repId) ? repId : null,
                    isExpanded: true,
                    decoration:
                        const InputDecoration(labelText: 'المندوب المسؤول'),
                    items: [
                      const DropdownMenuItem(
                          value: null, child: Text('غير مسند')),
                      for (final r in c.reps)
                        DropdownMenuItem(
                            value: r.userId, child: Text(r.displayName)),
                    ],
                    onChanged: (v) => setState(() => repId = v),
                  )
                else
                  const ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.person_outline),
                    title: Text('العميل هيبقى على خط سيرك إنت'),
                  ),
              ];
              if (!twoCols) {
                return Column(children: [
                  fields[0],
                  const SizedBox(height: 12),
                  fields[1],
                ]);
              }
              return Row(children: [
                Expanded(child: fields[0]),
                const SizedBox(width: 12),
                Expanded(child: fields[1]),
              ]);
            }),
            if (isNew) ...[
              const SizedBox(height: 12),
              TextField(
                controller: openingDebt,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'دين افتتاحي (اختياري)',
                  suffixText: 'ج',
                  helperText:
                      'بيتسجل قيد رصيد افتتاحي في دفتر العميل باسمك وقت الإنشاء.',
                ),
              ),
            ],
            if (c.isManager)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('عميل نشط على خط السير'),
                value: active,
                onChanged: (v) => setState(() => active = v),
              ),
            const SizedBox(height: 16),
            BusyFilledButton(
              busy: busy ||
                  (widget.customer != null &&
                      c.isBusy('customer-edit-${widget.customer!.id}')),
              onPressed: _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(busy ? 'جارٍ التأكيد…' : 'حفظ العميل'),
            ),
          ],
        ),
      ),
    );
  }
}
