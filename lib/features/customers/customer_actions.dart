/// إجراءات العميل المشتركة: تحصيل مستقل، سبب عدم شراء، اتصال/واتساب/خرائط.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/launcher_service.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/money.dart';
import '../../data/models/customer.dart';
import '../../shared_widgets/app_widgets.dart';

Future<void> showCollectSheet(
    BuildContext context, WidgetRef ref, Customer customer) async {
  final amount = TextEditingController(
      text: customer.currentDebtPiasters > 0
          ? piastersToText(customer.currentDebtPiasters)
          : '');
  var payment = PaymentTypes.cash;
  var busy = false;
  final done = await showAppSheet<bool>(
    context,
    StatefulBuilder(builder: (ctx, setState) {
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('تحصيل آجل — ${customer.name}',
                style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text('الدين الحالي ${fmtMoney2(customer.currentDebtPiasters)}',
                style: Theme.of(ctx).textTheme.bodySmall),
            const SizedBox(height: 16),
            TextField(
              controller: amount,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: const InputDecoration(
                  labelText: 'مبلغ التحصيل', suffixText: 'ج'),
            ),
            const SizedBox(height: 14),
            PaymentSelector(
              value: payment == PaymentTypes.partial ||
                      payment == PaymentTypes.credit
                  ? PaymentTypes.cash
                  : payment,
              onChanged: (v) => setState(() => payment =
                  (v == PaymentTypes.partial || v == PaymentTypes.credit)
                      ? PaymentTypes.cash
                      : v),
            ),
            const SizedBox(height: 18),
            BusyFilledButton(
              busy: busy,
              onPressed: () async {
                final value = parsePiasters(amount.text);
                if (value == null) {
                  showAppMsg(ctx, 'اكتب مبلغ صحيح', error: true);
                  return;
                }
                if (busy) return;
                setState(() => busy = true);
                final err = await ref
                    .read(appControllerProvider)
                    .collectCustomerDebt(
                        customer: customer,
                        amountPiasters: value,
                        paymentType: payment);
                if (!ctx.mounted) return;
                setState(() => busy = false);
                if (err != null) {
                  showAppMsg(ctx, err, error: true);
                } else {
                  Navigator.pop(ctx, true);
                }
              },
              icon: const Icon(Icons.payments_outlined),
              label: Text(busy ? 'جارٍ التأكيد…' : 'سجّل التحصيل'),
            ),
          ],
        ),
      );
    }),
  );
  if (done == true && context.mounted) {
    showAppMsg(context, 'اتسجل التحصيل وهيتزامن تلقائيًا');
  }
}

Future<void> showNoPurchaseSheet(
    BuildContext context, WidgetRef ref, Customer customer) async {
  var reason = noPurchaseReasons.first;
  var busy = false;
  final note = TextEditingController();
  final done = await showAppSheet<bool>(
    context,
    StatefulBuilder(builder: (ctx, setState) {
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('ما اشتراش — ${customer.name}',
                style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in noPurchaseReasons)
                  ChoiceChip(
                    label: Text(r),
                    selected: reason == r,
                    onSelected: (_) => setState(() => reason = r),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: note,
              decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
            ),
            const SizedBox(height: 18),
            BusyFilledButton(
              busy: busy,
              onPressed: () async {
                if (busy) return;
                setState(() => busy = true);
                final err = await ref
                    .read(appControllerProvider)
                    .recordNoPurchase(
                        customer: customer,
                        reason: reason,
                        note:
                            note.text.trim().isEmpty ? null : note.text.trim());
                if (!ctx.mounted) return;
                setState(() => busy = false);
                if (err != null) {
                  showAppMsg(ctx, err, error: true);
                } else {
                  Navigator.pop(ctx, true);
                }
              },
              icon: const Icon(Icons.event_busy_outlined),
              label: Text(busy ? 'جارٍ التأكيد…' : 'سجّل الزيارة'),
            ),
          ],
        ),
      );
    }),
  );
  if (done == true && context.mounted) {
    showAppMsg(context, 'اتسجلت الزيارة');
  }
}

/// أزرار تواصل العميل (هدف لمس >= 48dp).
class CustomerContactButtons extends StatelessWidget {
  final Customer customer;
  const CustomerContactButtons({super.key, required this.customer});

  @override
  Widget build(BuildContext context) {
    final hasPhone = customer.phone != null && customer.phone!.isNotEmpty;
    final hasPlace =
        (customer.address?.isNotEmpty ?? false) || customer.latitude != null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'اتصال',
          icon: const Icon(Icons.call_outlined),
          onPressed:
              hasPhone ? () => LauncherService.call(customer.phone!) : null,
        ),
        IconButton(
          tooltip: 'واتساب',
          icon: const Icon(Icons.chat_outlined),
          onPressed: hasPhone
              ? () =>
                  LauncherService.whatsApp(customer.whatsapp ?? customer.phone!)
              : null,
        ),
        IconButton(
          tooltip: 'العنوان على الخريطة',
          icon: const Icon(Icons.place_outlined),
          onPressed: hasPlace
              ? () => LauncherService.maps(
                  address: customer.address,
                  lat: customer.latitude,
                  lng: customer.longitude)
              : null,
        ),
      ],
    );
  }
}
