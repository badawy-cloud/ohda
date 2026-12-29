/// قائمة العملاء بخط السير + بحث + إدارة المدير (إضافة/تعديل).
/// للمندوب يظهر current_debt فقط من حسابات العميل.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/arabic_search.dart';
import '../../core/utils/responsive.dart';
import '../../data/models/customer.dart';
import '../../core/utils/formatters.dart';
import '../../shared_widgets/app_widgets.dart';
import '../../shared_widgets/horizontal_filter_row.dart';
import '../customer_invoice/customer_invoice_screen.dart';
import 'customer_actions.dart';
import 'customer_detail_screen.dart';
import 'customer_form_screen.dart';

class CustomersScreen extends ConsumerStatefulWidget {
  const CustomersScreen({super.key});
  @override
  ConsumerState<CustomersScreen> createState() => _State();
}

class _State extends ConsumerState<CustomersScreen> {
  String query = '';
  String filter = 'all';
  final searchController = TextEditingController();

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    final customers = ref.watch(routeCustomersProvider).where((cu) {
      if (filter == 'debt' && cu.currentDebtPiasters <= 0) return false;
      if (filter == 'unvisited' && c.visitedToday(cu.id)) return false;
      if (filter == 'visited' && !c.visitedToday(cu.id)) return false;
      if (query.trim().isEmpty) return true;
      return arabicSearchMatches(cu.name, query) ||
          arabicSearchMatches(cu.phone ?? '', query) ||
          arabicSearchMatches(cu.address ?? '', query);
    }).toList();

    return Stack(
      children: [
        ContentWidth(
          child: ListView(
            padding: EdgeInsetsDirectional.fromSTEB(
                context.pagePadding, 12, context.pagePadding, 96),
            children: [
              if (c.fetching) ...[
                const FetchingSkeleton(label: 'بنجيب العملاء…'),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: searchController,
                onChanged: (v) => setState(() => query = v),
                decoration: InputDecoration(
                  hintText: 'دوّر على عميل بالاسم أو التليفون أو العنوان',
                  prefixIcon: Icon(Icons.search),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'مسح البحث',
                          onPressed: () => setState(() {
                            query = '';
                            searchController.clear();
                          }),
                          icon: const Icon(Icons.close),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              HorizontalFilterRow(
                options: const {
                  'all': 'كل العملاء',
                  'debt': 'عليهم آجل',
                  'unvisited': 'لسه ما اتزاروش النهارده',
                  'visited': 'اتزاروا النهارده',
                },
                selected: filter,
                onSelected: (v) => setState(() => filter = v),
              ),
              SectionHeader(title: 'خط السير (${customers.length})'),
              if (c.isManagerOnly && customers.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                    icon: const Icon(Icons.delete_sweep_outlined),
                    label: const Text('مسح كل العملاء'),
                    onPressed: () async {
                      final ok = await _strongConfirm(
                          context,
                          'مسح كل العملاء؟',
                          'هتمسح كل عملاء النشاط وسجلاتهم وديونهم نهائي ومفيش رجوع.',
                          'امسح الكل');
                      if (!ok || !context.mounted) return;
                      final err = await ref
                          .read(appControllerProvider)
                          .managerDeleteAllCustomers();
                      if (context.mounted) {
                        showAppMsg(context, err ?? 'اتمسح كل العملاء',
                            error: err != null);
                      }
                    },
                  ),
                ),
              if (customers.isNotEmpty) ...[
                Wrap(spacing: 8, runSpacing: 8, children: [
                  Chip(
                    avatar: const Icon(Icons.schedule_outlined, size: 18),
                    label: Text(
                        'إجمالي الآجل ${fmtMoney2(customers.fold(0, (sum, cu) => sum + cu.currentDebtPiasters))}'),
                  ),
                  Chip(
                    avatar: const Icon(Icons.check_circle_outline, size: 18),
                    label: Text(
                        'اتزاروا النهارده ${customers.where((cu) => c.visitedToday(cu.id)).length} من ${customers.length}'),
                  ),
                ]),
                const SizedBox(height: 12),
              ],
              if (customers.isEmpty)
                EmptyView(
                  icon: Icons.storefront_outlined,
                  title: query.isEmpty ? 'لسه مفيش عملاء' : 'مفيش نتيجة للبحث',
                  subtitle:
                      'ضيف أول عميل من زرار «عميل جديد» تحت — العميل بيبقى ليك إنت.',
                )
              else
                for (var i = 0; i < customers.length; i++) ...[
                  CustomerTile(customer: customers[i]).staggerIn(i),
                  const SizedBox(height: 10),
                ],
            ],
          ),
        ),
        PositionedDirectional(
          end: context.pagePadding,
          bottom: 16,
          child: FloatingActionButton.extended(
            heroTag: 'add-customer',
            onPressed: () => Navigator.push(
                context, sharedAxisRoute(const CustomerFormScreen())),
            icon: const Icon(Icons.person_add_outlined),
            label: const Text('عميل جديد'),
          ),
        ),
      ],
    );
  }
}

class CustomerTile extends ConsumerWidget {
  final Customer customer;
  const CustomerTile({super.key, required this.customer});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final visited = c.visitedToday(customer.id);
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(context,
            sharedAxisRoute(CustomerDetailScreen(customerId: customer.id))),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 10, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                children: [
                  CircleAvatar(
                    radius: 24,
                    backgroundColor: AppColors.navy.withValues(alpha: 0.08),
                    child: Text(
                      customer.name.isEmpty
                          ? '؟'
                          : customer.name.characters.first,
                      style: const TextStyle(
                          color: AppColors.navy,
                          fontWeight: FontWeight.w800,
                          fontSize: 19),
                    ),
                  ),
                  if (customer.routeOrder > 0) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsetsDirectional.fromSTEB(7, 2, 7, 2),
                      decoration: BoxDecoration(
                        color: AppColors.amber.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text('#${customer.routeOrder}',
                          style: const TextStyle(
                              color: AppColors.amber,
                              fontWeight: FontWeight.w800,
                              fontSize: 11.5)),
                    ),
                  ],
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Hero(
                            tag: 'customer-name-${customer.id}',
                            child: Material(
                              color: Colors.transparent,
                              child: Text(customer.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                            ),
                          ),
                        ),
                        if (visited) ...[
                          const SizedBox(width: 6),
                          const Icon(Icons.check_circle,
                              size: 18, color: AppColors.navy),
                        ],
                      ],
                    ),
                    if (customer.syncError != null)
                      Text('اترفضت المزامنة: ${customer.syncError}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))
                    else if (customer.pendingSync)
                      Text('بانتظار المزامنة',
                          style: Theme.of(context).textTheme.bodySmall),
                    if ((customer.address ?? '').isNotEmpty)
                      Text(
                        customer.address!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        DebtChip(debt: customer.currentDebtPiasters),
                        if (customer.ownerRepId != null &&
                            (c.isManager ||
                                customer.ownerRepId != c.me?.userId))
                          Text(
                              'المندوب المسؤول: ${c.memberName(customer.ownerRepId!)}',
                              style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ),
                  ],
                ),
              ),
              Column(
                children: [
                  CustomerContactButtons(customer: customer),
                  IconButton(
                    tooltip: 'مسح العميل',
                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                    onPressed: () async {
                      final ok = await _strongConfirm(
                          context,
                          'مسح ${customer.name}؟',
                          'هيتمسح العميل وسجلاته وديونه نهائي ومفيش رجوع.',
                          'امسح');
                      if (!ok || !context.mounted) return;
                      final err = await ref
                          .read(appControllerProvider)
                          .deleteCustomer(customer.id);
                      if (context.mounted) {
                        showAppMsg(context, err ?? 'اتمسح العميل',
                            error: err != null);
                      }
                    },
                  ),
                  if (c.isRepRole)
                    FilledButton.tonalIcon(
                      onPressed: () => Navigator.push(context,
                          sharedAxisRoute(CustomerInvoiceScreen(initialCustomer: customer))),
                      icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                      label: const Text('طلب سريع'),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size(0, AppSpacing.minTouch)),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<bool> _strongConfirm(BuildContext context, String title, String body,
    String word) async {
  final ctrl = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(body),
          const SizedBox(height: 12),
          TextField(
            controller: ctrl,
            onChanged: (_) => setLocal(() {}),
            decoration: InputDecoration(labelText: 'اكتب «$word» للتأكيد'),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: ctrl.text.trim() == word
                ? () => Navigator.pop(ctx, true)
                : null,
            child: const Text('امسح نهائي'),
          ),
        ],
      ),
    ),
  );
  return ok == true;
}
