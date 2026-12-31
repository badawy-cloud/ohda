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
import '../../models.dart'
    show ClosingStatus, LoadStatus, cairoNow, fmtDate, sameDay;
import '../../screens.dart' show RecordMovementPage;
import '../../shared_widgets/app_widgets.dart';
import '../expenses/expenses_screen.dart';
import '../orders/create_delivery_screen.dart';
import '../orders/delivery_screen.dart';
import '../customer_invoice/customer_invoice_screen.dart';
import '../shop_invoices/shop_invoices_screen.dart';

class HomeScreen extends ConsumerWidget {
  /// تنقّل بين تبويبات الهيكل: 1 عملاء، 2 عهدة، 3 سجل، 4 المزيد
  final ValueChanged<int> onTab;
  const HomeScreen({super.key, required this.onTab});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    final summary = ref.watch(todaySummaryProvider);
    final openDeliveries = ref.watch(openDeliveriesProvider);
    final pendingLoads = c.isManager
        ? c.loads.where((l) => l.status == LoadStatus.pending).length
        : c.pendingLoadsFor(c.me?.userId ?? '').length;
    // تقفيل النهارده (غير المرجّع) عشان بانر القفل يقول الحالة الصح:
    // المعتمد مش «لحد ما المدير يرجّعه»، هو مقفول خلاص.
    // فواتير محل المدير أسندها للمندوب ولسه ما اتحصّلتش (أي يوم):
    // كانت في «المزيد» بس، ولو من إمبارح القسم بيفتح على النهارده
    // فتختفي — زي طلبات التوصيل المفتوحة بالظبط. المدير كمان
    // يشوفها على رئيسيته عشان يتابع مين لسه ما حصّلش، مش المندوب بس.
    final unsettledShopInvoices = c.me == null
        ? const []
        : (c.invoices
            .where((i) =>
                (c.isManager || i.repId == c.me!.userId) &&
                i.isUnsettled &&
                i.countsInTotals)
            .toList()
          ..sort((a, b) => a.date.compareTo(b.date)));
    final todayClosing = c.me == null
        ? null
        : c.closings
            .where((x) =>
                x.repId == c.me!.userId &&
                sameDay(x.date, cairoNow()) &&
                x.status != ClosingStatus.returned)
            .firstOrNull;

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
                Text(fmtDayLabel(cairoNow()),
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
            if (todayClosing != null) ...[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(children: [
                    const Icon(Icons.lock_clock_outlined,
                        color: AppColors.amber),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(todayClosing.status ==
                                ClosingStatus.approved
                            ? 'تقفل النهارده اتعتمد — اليوم مقفول خلاص.'
                            : 'تقفل النهارده اتبعت — اليوم مقفول لحد مراجعة المدير.')),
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
            // طلبات التوصيل المفتوحة بارزة على رئيسية المندوب (مواصفة):
            // كانت في السجل بس ومفلترة باليوم، فطلب من إمبارح يختفي.
            if (c.isRepRole && openDeliveries.isNotEmpty) ...[
              const SectionHeader(title: 'طلبات توصيل مفتوحة'),
              for (final d in openDeliveries) ...[
                Card(
                  color: AppColors.amber.withValues(alpha: 0.07),
                  child: ListTile(
                    leading: const Icon(Icons.local_shipping_outlined,
                        color: AppColors.amber),
                    title: Text(d.customerName,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle:
                        Text('${d.items.length} صنف • ${fmtTime12(d.createdAt)}'
                            '${d.pendingSync ? ' • ⏳' : ''}'),
                    trailing: Text(fmtMoney2(d.totalPiasters),
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    onTap: () => Navigator.push(
                        context,
                        sharedAxisRoute(
                            DeliveryDetailScreen(deliveryId: d.id))),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ],
            if (unsettledShopInvoices.isNotEmpty) ...[
              const SectionHeader(title: 'فواتير محل للتحصيل'),
              for (final inv in unsettledShopInvoices) ...[
                Card(
                  color: AppColors.amber.withValues(alpha: 0.07),
                  child: ListTile(
                    leading: const Icon(Icons.receipt_outlined,
                        color: AppColors.amber),
                    title: Text(inv.shopName,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(c.isManager
                        ? 'فاتورة محل من ${fmtDate(inv.date)} — مع ${c.memberName(inv.repId)}، لسه ما اتحصّلتش'
                        : 'فاتورة محل من ${fmtDate(inv.date)} — حصّل وسجّل كاش/تحويل/آجل'),
                    trailing: Text(fmtMoney2(inv.totalPiasters),
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    onTap: () => Navigator.push(
                        context,
                        sharedAxisRoute(
                            ShopInvoicesScreen(c: c, initialDay: inv.date))),
                  ),
                ),
                const SizedBox(height: 10),
              ],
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
                      onPressed: () => Navigator.push(context,
                          sharedAxisRoute(const CustomerInvoiceScreen())),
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
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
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
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 54,
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.push(
                          context,
                          sharedAxisRoute(RecordMovementPage(c: c)),
                        ),
                        icon: const Icon(Icons.swap_horiz_outlined),
                        label: const Text('مرتجع / تالف'),
                      ),
                    ),
                  ),
                ],
              ).staggerIn(3),
            ],
          ],
        ),
      ),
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
