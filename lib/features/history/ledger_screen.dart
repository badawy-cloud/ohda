/// دفتر حساب العميل (customer_ledger) — للمدير والسوبر فقط، لا يظهر للمندوب.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../shared_widgets/app_widgets.dart';

const _typeLabels = {
  'sale': 'طلب',
  'order': 'طلب',
  'cancellation': 'إلغاء طلب',
  'collection': 'تحصيل',
  'adjustment': 'تعديل دين',
  'delivery': 'توصيل',
  'opening': 'رصيد افتتاحي',
  'opening_balance': 'رصيد افتتاحي',
  'edit_reversal': 'عكس تعديل فاتورة',
  'edit_sale': 'بيع بعد تعديل فاتورة',
  'edit_collection': 'تحصيل بعد تعديل فاتورة',
};

class LedgerScreen extends ConsumerWidget {
  final String? customerId;
  const LedgerScreen({super.key, this.customerId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return Scaffold(
        appBar: AppBar(title: const Text('دفتر الحساب')),
        body: const EmptyView(
            icon: Icons.lock_outline,
            title: 'الدفتر للمدير بس',
            subtitle: 'المندوب بيشوف الآجل الحالي للعميل فقط.'),
      );
    }
    final entries = c.ledger
        .where((e) => customerId == null || e.customerId == customerId)
        .toList();
    final customer = customerId == null ? null : c.customerById(customerId!);

    return Scaffold(
      appBar: AppBar(
          title: Text(customer == null
              ? 'دفتر حسابات العملاء'
              : 'دفتر — ${customer.name}')),
      body: ContentWidth(
        maxWidth: AppSpacing.maxFormWidth + 160,
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 32),
          children: [
            if (customer != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      const Expanded(child: Text('الدين الحالي')),
                      AnimatedCounter(
                        value: customer.currentDebtPiasters,
                        suffix: ' ج',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
            if (entries.isEmpty)
              const EmptyView(
                  icon: Icons.menu_book_outlined,
                  title: 'الدفتر فاضي',
                  subtitle: 'الطلبات والتحصيلات والتعديلات هتتسجل هنا.')
            else
              for (var i = 0; i < entries.length; i++) ...[
                Card(
                  child: ListTile(
                    leading: Icon(
                      entries[i].amountPiasters >= 0
                          ? Icons.arrow_upward
                          : Icons.arrow_downward,
                      color: entries[i].amountPiasters >= 0
                          ? AppColors.amber
                          : AppColors.emerald,
                    ),
                    title: Text(
                        '${_typeLabels[entries[i].type] ?? entries[i].type}'
                        '${customer == null ? ' — ${entries[i].customerName}' : ''}'),
                    subtitle: Text(
                        '${entries[i].note ?? ''} • ${fmtDateShort(entries[i].createdAt)} ${fmtTime12(entries[i].createdAt)}'
                        '${entries[i].balanceAfterPiasters != null ? '\nالرصيد بعدها ${fmtMoney2(entries[i].balanceAfterPiasters!)}' : ''}'),
                    isThreeLine: entries[i].balanceAfterPiasters != null,
                    trailing: Text(
                      '${entries[i].amountPiasters >= 0 ? '+' : ''}${fmtMoney2(entries[i].amountPiasters)}',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: entries[i].amountPiasters >= 0
                              ? AppColors.amber
                              : AppColors.emerald),
                    ),
                  ),
                ).staggerIn(i),
                const SizedBox(height: 10),
              ],
          ],
        ),
      ),
    );
  }
}
