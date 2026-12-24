/// الرئيسية: شارة مزامنة، ملخص اليوم بعدادات متحركة، طلبات توصيل
/// (Realtime) أعلى الشاشة منفصلة، خط سير مرتب، واختصارات.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/responsive.dart';
import '../../models.dart' show ClosingStatus, LoadStatus;
import '../../screens.dart' show ClosingPage, CreateLoadPage, MorePage;
import '../../shared_widgets/app_widgets.dart';
import '../customers/customer_actions.dart';
import '../customers/customer_detail_screen.dart';
import '../customers/customers_screen.dart';
import '../expenses/expenses_screen.dart';
import '../history/history_screen.dart';
import '../my_stock/my_stock_screen.dart';
import '../orders/create_delivery_screen.dart';
import '../orders/delivery_screen.dart';
import '../orders/new_order_screen.dart';
import 'manager_screen.dart';

class HomeScreen extends ConsumerWidget {
  /// تنقّل بين تبويبات الهيكل: 1 عملاء، 2 عهدتي، 3 سجل
  final ValueChanged<int> onTab;
  const HomeScreen({super.key, required this.onTab});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final summary = ref.watch(todaySummaryProvider);
    final deliveries = ref.watch(openDeliveriesProvider);
    final route = ref.watch(routeCustomersProvider);
    final syncState = ref.watch(syncStateProvider);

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
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('أهلًا، ${c.me?.displayName ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge),
                      Text(fmtDayLabel(DateTime.now()),
                          style: Theme.of(context).textTheme.bodySmall),
                    ],
                  ),
                ),
                SyncBadge(
                  state: syncState,
                  onTap: () => c.sync.flush(),
                ),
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
            if (syncState.pendingCount > 0) ...[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(children: [
                    const Icon(Icons.schedule_outlined, color: AppColors.amber),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(
                            '${syncState.pendingCount} عملية بانتظار المزامنة — لو اتزامنت بكره هتقع بتاريخ يوم المزامنة بتوقيت القاهرة.')),
                  ]),
                ),
              ),
            ],
            _AttentionChecklist(c: c, onTab: onTab),
            // طلبات التوصيل أعلى الشاشة منفصلة (تصل Realtime)
            if (deliveries.isNotEmpty) ...[
              SectionHeader(
                title: 'طلبات توصيل بانتظارك (${deliveries.length})',
                action: c.isManager
                    ? TextButton.icon(
                        onPressed: () => Navigator.push(context,
                            sharedAxisRoute(const CreateDeliveryScreen())),
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('جديد'),
                      )
                    : null,
              ),
              for (var i = 0; i < deliveries.length; i++) ...[
                Card(
                  color: AppColors.amber.withValues(alpha: 0.06),
                  child: ListTile(
                    leading: const Icon(Icons.local_shipping_outlined,
                        color: AppColors.amber),
                    title: Text(deliveries[i].customerName,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                        '${deliveries[i].items.length} صنف • ${fmtTime12(deliveries[i].createdAt)}'
                        '${c.isManager ? ' • ${c.memberName(deliveries[i].repId)}' : ''}'),
                    trailing: Text(fmtMoney2(deliveries[i].totalPiasters),
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    onTap: () => Navigator.push(
                        context,
                        sharedAxisRoute(DeliveryDetailScreen(
                            deliveryId: deliveries[i].id))),
                  ),
                ).staggerIn(i),
                const SizedBox(height: 10),
              ],
            ] else if (c.isManager) ...[
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                    context, sharedAxisRoute(const CreateDeliveryScreen())),
                icon: const Icon(Icons.local_shipping_outlined),
                label: const Text('إنشاء طلب توصيل وتعيين مندوب'),
              ),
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
            const SectionHeader(title: 'اعملها على طول'),
            if (c.isRepRole && (c.lastCustomer != null || c.lastProduct != null)) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (c.lastCustomer != null)
                    ActionChip(
                      avatar: const Icon(Icons.history, size: 18),
                      label: Text('آخر عميل: ${c.lastCustomer!.name}'),
                      onPressed: () => Navigator.push(
                          context,
                          sharedAxisRoute(
                              NewOrderScreen(customer: c.lastCustomer!))),
                    ),
                  if (c.lastProduct != null)
                    Chip(
                      avatar: const Icon(Icons.inventory_2_outlined, size: 18),
                      label: Text(
                          'آخر صنف: ${c.lastProduct!.displayCode} ${c.lastProduct!.name}'),
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            AdaptiveGrid(
              minTileWidth: 150,
              mainAxisExtent: 56,
              children: [
                if (c.isRepRole)
                  FilledButton.icon(
                  onPressed: route.isEmpty
                      ? () => onTab(1)
                      : () => _quickOrder(context, ref),
                  icon: const Icon(Icons.point_of_sale_outlined),
                  label: const Text('بيع'),
                ),
                if (c.isRepRole)
                  FilledButton.tonalIcon(
                  onPressed: () => _quickCollect(context, ref),
                  icon: const Icon(Icons.payments_outlined),
                  label: const Text('تحصيل'),
                ),
                if (c.isRepRole)
                  OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                      context,
                      sharedAxisRoute(Scaffold(
                        appBar: AppBar(title: const Text('المصاريف')),
                        body: const SafeArea(child: ExpensesScreen()),
                      ))),
                  icon: const Icon(Icons.receipt_outlined),
                  label: const Text('مصروف'),
                ),
                OutlinedButton.icon(
                  onPressed: () => onTab(2),
                  icon: const Icon(Icons.local_shipping_outlined),
                  label: const Text('عهدتي'),
                ),
                if (c.isManagerOnly)
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                        context, sharedAxisRoute(const CreateDeliveryScreen())),
                    icon: const Icon(Icons.delivery_dining_outlined),
                    label: const Text('طلب توصيل'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => onTab(1),
                  icon: const Icon(Icons.storefront_outlined),
                  label: const Text('العملاء'),
                ),
                if (c.isManagerOnly)
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => CreateLoadPage(c: c))),
                    icon: const Icon(Icons.add_box_outlined),
                    label: const Text('تحميل عربية'),
                  ),
                if (c.isManager)
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                        context,
                        sharedAxisRoute(Scaffold(
                          appBar: AppBar(title: const Text('إدارة النشاط')),
                          body: MorePage(c: c),
                        ))),
                    icon: const Icon(Icons.people_outline),
                    label: const Text('المناديب والدعوات'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                      context,
                      sharedAxisRoute(Scaffold(
                        appBar: AppBar(title: const Text('إقفال اليوم')),
                        body: ClosingPage(c: c),
                      ))),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text(c.isManager ? 'مراجعة التقفيل' : 'تقفل اليوم'),
                ),
              ],
            ).staggerIn(2),
            SectionHeader(
              title: 'خط السير',
              action: TextButton(
                  onPressed: () => onTab(1), child: const Text('كل العملاء')),
            ),
            if (route.isEmpty)
              EmptyView(
                icon: Icons.route_outlined,
                title: 'خط السير فاضي',
                subtitle: 'ضيف عملاء من تبويب العملاء ورتّبهم على خط السير.',
              )
            else
              for (var i = 0; i < route.length && i < 8; i++) ...[
                Card(
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: AppColors.navy.withValues(alpha: 0.08),
                      child: Text('${route[i].routeOrder}',
                          style: const TextStyle(
                              color: AppColors.navy,
                              fontWeight: FontWeight.w800)),
                    ),
                    title: Text(route[i].name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(route[i].address ?? '',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DebtChip(debt: route[i].currentDebtPiasters),
                        if (c.visitedToday(route[i].id)) ...[
                          const SizedBox(width: 6),
                          const Icon(Icons.check_circle,
                              color: AppColors.navy, size: 20),
                        ],
                      ],
                    ),
                    onTap: () => Navigator.push(
                        context,
                        sharedAxisRoute(
                            CustomerDetailScreen(customerId: route[i].id))),
                  ),
                ).staggerIn(i),
                const SizedBox(height: 10),
              ],
          ],
        ),
      ),
    );
  }

  Future<void> _quickCollect(BuildContext context, WidgetRef ref) async {
    final c = ref.read(appControllerProvider);
    final debtors = c.routeCustomers
        .where((cu) => cu.currentDebtPiasters > 0)
        .toList()
      ..sort((a, b) => b.currentDebtPiasters.compareTo(a.currentDebtPiasters));
    if (debtors.isEmpty) {
      showAppMsg(context, 'مفيش عملاء عليهم آجل دلوقتي');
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
            Text('تحصيل — اختار العميل',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text('مرتبين من أكبر آجل لأصغر آجل.'),
            const SizedBox(height: 12),
            SheetPickerList(
                children: [
                  for (final cu in debtors)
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
    if (picked != null && context.mounted) {
      await showCollectSheet(context, ref, picked);
    }
  }

  Future<void> _quickOrder(BuildContext context, WidgetRef ref) async {
    final route = ref.read(routeCustomersProvider);
    final picked = await showAppSheet<dynamic>(
      context,
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('بيع — اختار العميل',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            SheetPickerList(
                children: [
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
    if (picked != null && context.mounted) {
      Navigator.push(
          context, sharedAxisRoute(NewOrderScreen(customer: picked)));
    }
  }
}


class _AttentionChecklist extends StatelessWidget {
  final AppController c;
  final ValueChanged<int> onTab;
  const _AttentionChecklist({required this.c, required this.onTab});

  @override
  Widget build(BuildContext context) {
    final items = <(IconData, String, String, VoidCallback)>[];
    void pushPage(Widget page) =>
        Navigator.push(context, sharedAxisRoute(page));
    if (c.sync.rejected.isNotEmpty) {
      items.add((Icons.error_outline, '${c.sync.rejected.length} عملية مرفوضة',
          'راجع السبب واعمل إعادة محاولة أو إخفاء بعد المراجعة',
          () => onTab(3)));
    }
    if (c.isManager) {
      final submittedClosings = c.closings
          .where((x) => x.status == ClosingStatus.submitted || x.needsReapproval)
          .length;
      if (submittedClosings > 0) {
        items.add((Icons.fact_check_outlined,
            '$submittedClosings تقفيل بانتظار مراجعتك',
            'اعتمد أو ارجع بملاحظة واضحة',
            () => pushPage(Scaffold(
                appBar: AppBar(title: const Text('إقفال اليوم')),
                body: ClosingPage(c: c)))));
      }
      final submittedExpenses =
          c.expenses.where((e) => e.status == 'submitted').length;
      if (submittedExpenses > 0) {
        items.add((Icons.receipt_outlined,
            '$submittedExpenses مصروف بانتظار مراجعة',
            'راجع الصورة والمبلغ قبل الاعتماد',
            () => pushPage(Scaffold(
                appBar: AppBar(title: const Text('إدارة المدير')),
                body: const ManagerScreen()))));
      }
      final alerts = c.stockAlerts.where((a) => a.status == 'open').length;
      if (alerts > 0) {
        items.add((Icons.notification_important_outlined,
            '$alerts تنبيه نقص مفتوح', 'شوف الصنف والمندوب واتصرف',
            () => pushPage(Scaffold(
                appBar: AppBar(title: const Text('إدارة المدير')),
                body: const ManagerScreen()))));
      }
      final waitingLoads =
          c.loads.where((l) => l.status == LoadStatus.pending).length;
      if (waitingLoads > 0) {
        items.add((Icons.add_box_outlined,
            '$waitingLoads تحميل لسه المندوب ما أكدوش',
            'تابع الاستلام قبل ما يبدأ بيع', () => onTab(2)));
      }
      if (c.products.isEmpty) {
        items.add((Icons.inventory_2_outlined, 'لسه مفيش منتجات',
            c.isSuperAdmin
                ? 'ضيف أول منتج وسعره من عهدتي'
                : 'السوبر أدمن يضيف المنتجات، وإنت تعدّل أسعارها',
            () => onTab(2)));
      }
      if (c.reps.isEmpty) {
        items.add((Icons.people_outline, 'لسه مفيش مناديب',
            'ضيف مندوب بإيميله أو اعمل كود دعوة',
            () => pushPage(Scaffold(
                appBar: AppBar(title: const Text('إدارة النشاط')),
                body: MorePage(c: c)))));
      }
      if (c.customers.isEmpty) {
        items.add((Icons.storefront_outlined, 'لسه مفيش عملاء',
            'ضيف أول عميل وآجله الافتتاحي لو عليه', () => onTab(1)));
      }
    } else {
      final pendingLoads = c.pendingLoadsFor(c.me?.userId ?? '').length;
      if (pendingLoads > 0) {
        items.add((Icons.add_box_outlined,
            '$pendingLoads تحميل بانتظار تأكيدك',
            'راجع الكميات وأكّد الاستلام', () => onTab(2)));
      }
      final hasCustody = c.activeProducts
          .any((p) => c.availablePieces(c.me?.userId ?? '', p.id) > 0);
      if (pendingLoads == 0 && !hasCustody) {
        items.add((Icons.local_shipping_outlined, 'عربيتك فاضية',
            'استنى تحميل المدير، أو سجّل تحصيل ومصاريف وزيارات',
            () => onTab(2)));
      }
      if (c.routeCustomers.isEmpty) {
        items.add((Icons.storefront_outlined, 'لسه مفيش عملاء على خط سيرك',
            'ضيف عميلك وآجله الافتتاحي لو عليه', () => onTab(1)));
      }
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader(title: 'محتاج تعمل إيه دلوقتي؟'),
        for (final item in items) ...[
          Card(
            child: ListTile(
              leading: Icon(item.$1, color: AppColors.amber),
              title: Text(item.$2,
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text(item.$3),
              trailing: const Icon(Icons.chevron_left),
              onTap: item.$4,
            ),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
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

// إعادة تصدير للهيكل حتى لا تتشتت الاستيرادات
typedef HomeCustomersScreen = CustomersScreen;
typedef HomeStockScreen = MyStockScreen;
typedef HomeHistoryScreen = HistoryScreen;
