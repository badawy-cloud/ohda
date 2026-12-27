/// الرئيسية: ملخص اليوم، تنبيه تحميلات معلقة، وزر إجراء رئيسي
/// واحد — إنشاء طلب توصيل للمدير/السوبر، أو فاتورة بيع للمندوب.
/// شارة المزامنة مكانها الوحيد شريط التطبيق العلوي. المندوب له
/// مدخل مصاريف واضح هنا وفي «المزيد» لأن إدارة النشاط مخفية عنه،
/// وباقي الوظائف في تبويباتها.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart' show LoadStatus;
import '../../shared_widgets/app_widgets.dart';
import '../expenses/expenses_screen.dart';
import '../orders/create_delivery_screen.dart';
import '../customers/customer_form_screen.dart';
import '../orders/new_order_screen.dart';

class HomeScreen extends ConsumerWidget {
  /// تنقّل بين تبويبات الهيكل: 1 عملاء، 2 عهدة، 3 سجل، 4 المزيد
  final ValueChanged<int> onTab;
  const HomeScreen({super.key, required this.onTab});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final summary = ref.watch(todaySummaryProvider);
    final pendingLoads = c.isManager
        ? c.loads.where((l) => l.status == LoadStatus.pending).length
        : c.pendingLoadsFor(c.me?.userId ?? '').length;

    return ContentWidth(
      child: RefreshIndicator(
        onRefresh: c.refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 32),
          children: [
            if (c.fetching) ...[
              const FetchingSkeleton(label: 'بنجيب ملخص النهارده…'),
              const SizedBox(height: 12),
            ],
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('أهلًا، ${c.me?.displayName ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge),
                Text(fmtDayLabel(DateTime.now()),
                    style: Theme.of(context).textTheme.bodySmall),
              ],
            ).staggerIn(0),
            if (!c.newBackendReady && !c.demoMode) ...[
              const SizedBox(height: 12),
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(14),
                  child: Row(children: [
                    Icon(Icons.info_outline, color: AppColors.amber),
                    SizedBox(width: 10),
                    Expanded(
                        child: Text(
                            'جداول العملاء والطلبات لسه ما اتفعّلتش على السيرفر — شغلك بيتحفظ محليًا وهيتزامن بعد التفعيل.')),
                  ]),
                ),
              ),
            ],
            if (c.me != null && c.closingSubmittedToday(c.me!.userId)) ...[
              const SizedBox(height: 12),
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(14),
                  child: Row(children: [
                    Icon(Icons.lock_clock_outlined, color: AppColors.amber),
                    SizedBox(width: 10),
                    Expanded(
                        child: Text(
                            'تقفل النهارده اتبعت — اليوم مقفول لحد ما المدير يرجّعه.')),
                  ]),
                ),
              ),
            ],
            if (pendingLoads > 0) ...[
              const SizedBox(height: 12),
              Card(
                color: AppColors.amber.withValues(alpha: 0.07),
                child: ListTile(
                  leading: const Icon(Icons.add_box_outlined,
                      color: AppColors.amber),
                  title: Text(
                      c.isManager
                          ? '$pendingLoads تحميل لسه المندوب ما أكدوش'
                          : '$pendingLoads تحميل بانتظار تأكيدك',
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: Text(c.isManager
                      ? 'تابع الاستلام من العهدة قبل ما يبدأ بيع'
                      : 'راجع الكميات وأكّد الاستلام من العهدة'),
                  trailing: const Icon(Icons.chevron_left),
                  onTap: () => onTab(2),
                ),
              ).staggerIn(1),
            ],
            const SectionHeader(title: 'ملخص النهارده'),
            AdaptiveGrid(
              minTileWidth: 150,
              mainAxisExtent: 104,
              children: [
                _SummaryTile(
                    icon: Icons.shopping_bag_outlined,
                    label: 'مبيعات',
                    value: summary['sales'] ?? 0,
                    suffix: ' ج'),
                _SummaryTile(
                    icon: Icons.payments_outlined,
                    label: 'محصّل',
                    value: summary['collected'] ?? 0,
                    suffix: ' ج',
                    color: AppColors.emerald),
                _SummaryTile(
                    icon: Icons.receipt_long_outlined,
                    label: 'طلبات',
                    value: summary['orders'] ?? 0),
                _SummaryTile(
                    icon: Icons.route_outlined,
                    label: 'زيارات',
                    value: summary['visits'] ?? 0),
                _SummaryTile(
                    icon: Icons.local_gas_station_outlined,
                    label: 'مصاريف',
                    value: summary['expenses'] ?? 0,
                    suffix: ' ج',
                    color: AppColors.amber),
                _SummaryTile(
                    icon: Icons.schedule_outlined,
                    label: 'آجل جديد',
                    value: summary['debt_added'] ?? 0,
                    suffix: ' ج',
                    color: AppColors.amber),
              ],
            ).staggerIn(1),
            const SizedBox(height: 20),
            // زر الإجراء الرئيسي الوحيد في الرئيسية.
            SizedBox(
              height: 58,
              child: c.isRepRole
                  ? FilledButton.icon(
                      onPressed: () => _saleInvoice(context, ref),
                      icon: const Icon(Icons.point_of_sale_outlined),
                      label: const Text('فاتورة بيع'),
                    )
                  : FilledButton.icon(
                      onPressed: () => Navigator.push(context,
                          sharedAxisRoute(const CreateDeliveryScreen())),
                      icon: const Icon(Icons.local_shipping_outlined),
                      label: const Text('إنشاء طلب توصيل'),
                    ),
            ).staggerIn(2),
            if (c.isRepRole) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 54,
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    sharedAxisRoute(Scaffold(
                      appBar: AppBar(title: const Text('المصاريف')),
                      body: const ExpensesScreen(),
                    )),
                  ),
                  icon: const Icon(Icons.receipt_long_outlined),
                  label: const Text('تسجيل مصروف'),
                ),
              ).staggerIn(3),
            ],
          ],
        ),
      ),
    );
  }

  /// فاتورة بيع للمندوب: اختار العميل من خط السير ثم افتح البيع.
  Future<void> _saleInvoice(BuildContext context, WidgetRef ref) async {
    final c0 = ref.read(appControllerProvider);
    final freqC = <String, int>{};
    for (final o in c0.orders) {
      if (o.status != 'cancelled') {
        freqC[o.customerId] = (freqC[o.customerId] ?? 0) + 1;
      }
    }
    final route = [...ref.read(routeCustomersProvider)]
      ..sort((a, b) => (freqC[b.id] ?? 0).compareTo(freqC[a.id] ?? 0));
    if (route.isEmpty) {
      onTab(1);
      return;
    }
    final picked = await showAppSheet<dynamic>(
      context,
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('فاتورة بيع — اختار العميل',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            SheetPickerList(
              children: [
                ListTile(
                  leading: const Icon(Icons.person_add_alt_outlined),
                  title: const Text('عميل جديد سريع'),
                  subtitle: const Text('الاسم بس يكفي، وكمل البيع على طول'),
                  onTap: () => Navigator.pop(context, 'new-customer'),
                ),
                for (final cu in route)
                  ListTile(
                    leading: const Icon(Icons.storefront_outlined),
                    title: Text(cu.name),
                    trailing: DebtChip(debt: cu.currentDebtPiasters),
                    onTap: () => Navigator.pop(context, cu),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || picked == null) return;
    if (picked == 'new-customer') {
      final before = ref.read(appControllerProvider).customers.length;
      await Navigator.push(
          context, sharedAxisRoute(const CustomerFormScreen()));
      if (!context.mounted) return;
      final all = ref.read(appControllerProvider).customers;
      if (all.length > before) {
        Navigator.push(
            context, sharedAxisRoute(NewOrderScreen(customer: all.last)));
      }
      return;
    }
    Navigator.push(
        context, sharedAxisRoute(NewOrderScreen(customer: picked)));
  }
}

class _SummaryTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final int value;
  final String suffix;
  final Color? color;
  const _SummaryTile({
    required this.icon,
    required this.label,
    required this.value,
    this.suffix = '',
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final c = color ?? AppColors.navy;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: c, size: 24),
            const SizedBox(height: 6),
            AnimatedCounter(
              value: value,
              suffix: suffix,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(color: c),
            ),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
