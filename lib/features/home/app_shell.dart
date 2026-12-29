/// هيكل التطبيق: خمسة تنقلات فقط — الرئيسية / العملاء / العهدة /
/// السجل / المزيد. شارة مزامنة واحدة في الشريط العلوي فقط، والمزيد
/// ستة عناصر فقط، وباقي الوظائف داخل «إدارة النشاط» وتبويباتها.
library;

import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/notification_service.dart';
import '../../core/services/sale_sound_service.dart';
import '../../core/services/providers.dart';
import '../../models.dart';
import '../../core/utils/responsive.dart';
import '../../screens.dart' show ClosingPage;
import '../../shared_widgets/app_widgets.dart';
import '../../update_ui.dart';
import '../customer_invoice/customer_invoice_screen.dart';
import '../customers/customers_screen.dart';
import '../expenses/expenses_screen.dart';
import '../help/usage_guide_screen.dart';
import '../history/history_screen.dart';
import '../management/business_management_screen.dart';
import '../my_stock/my_stock_screen.dart';
import '../orders/delivery_screen.dart';
import '../shop_invoices/shop_invoices_screen.dart';
import 'home_screen.dart';

Future<void> confirmSignOut(BuildContext context, AppController c) async {
  if (c.signingOut) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('تسجيل خروج؟'),
      content: const Text(
          'هتخرج من الحساب على الجهاز ده. العمليات اللي لسه ما اتزامنتش هتفضل محفوظة لحد ما ترجع تسجل دخول.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تسجيل خروج')),
      ],
    ),
  );
  if (ok == true) await c.signOut();
}

/// شارة المزامنة الوحيدة في التطبيق — في الشريط العلوي فقط،
/// مضغوطة على الشاشات الضيقة بدل إخفائها.
Widget _syncBadge(BuildContext context, WidgetRef ref, AppController c,
    {VoidCallback? onRejected}) {
  final syncState = ref.watch(syncStateProvider);
  return Padding(
    padding: const EdgeInsetsDirectional.only(end: 4),
    child: SyncBadge(
      state: syncState,
      compact: context.screenWidth < 430,
      onTap: () => syncState.rejectedCount > 0 && onRejected != null
          ? onRejected()
          : c.sync.flush(),
    ),
  );
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});
  @override
  ConsumerState<AppShell> createState() => _State();
}

class _State extends ConsumerState<AppShell> {
  int index = 0;

  @override
  void initState() {
    super.initState();
    NotificationService.instance.onTap = _openTarget;
    final pending = NotificationService.instance.pendingTarget;
    if (pending != null) {
      NotificationService.instance.pendingTarget = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openTarget(pending));
    }
  }

  @override
  void dispose() {
    if (NotificationService.instance.onTap == _openTarget) {
      NotificationService.instance.onTap = null;
    }
    super.dispose();
  }

  void _openTarget(NotificationTarget target) {
    if (!mounted) return;
    final c = ref.read(appControllerProvider);
    switch (target.type) {
      case 'delivery_new':
      case 'delivery_cancelled':
      case 'delivery':
        if (target.entityId != null &&
            c.deliveryOrders.any((d) => d.id == target.entityId)) {
          Navigator.push(
              context,
              sharedAxisRoute(
                  DeliveryDetailScreen(deliveryId: target.entityId!)));
        } else {
          setState(() => index = 0);
        }
      case 'stock_alert':
      case 'stock':
        if (c.isManager) {
          Navigator.push(
              context,
              sharedAxisRoute(Scaffold(
                appBar: AppBar(title: const Text('إدارة النشاط')),
                body: const BusinessManagementScreen(),
              )));
        } else {
          setState(() => index = 2);
        }
      case 'custody_issued':
      case 'custody':
        setState(() => index = 2);
      case 'closing_approved':
      case 'closing_returned':
      case 'closing':
        Navigator.push(
            context,
            sharedAxisRoute(Scaffold(
              appBar: AppBar(title: const Text('إقفال اليوم')),
              body: ClosingPage(c: c),
            )));
      case 'sync_rejected':
      case 'sync':
        setState(() => index = 3);
      default:
        setState(() => index = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    if (c.business == null && c.isSuperAdmin) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('إدارة النشاط'),
          actions: [
            _syncBadge(context, ref, c),
            BusyIconButton(
                busy: c.signingOut,
                tooltip: 'تسجيل خروج',
                icon: const Icon(Icons.logout),
                onPressed: () => confirmSignOut(context, c)),
          ],
        ),
        body: const BusinessManagementScreen(initialTab: 3),
      );
    }

    if (c.isSuspended) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('عهدة'),
          actions: [_syncBadge(context, ref, c)],
        ),
        body: ContentWidth(
          maxWidth: AppSpacing.maxFormWidth,
          child: Padding(
            padding: EdgeInsets.all(context.pagePadding),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.block_outlined,
                    size: 56, color: AppColors.danger),
                const SizedBox(height: 16),
                Text('الحساب موقوف',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 8),
                const Text(
                  'العمليات مرفوضة طول ما الحساب أو النشاط موقوف. كلم مدير النشاط يفعّلك، وبعدين اسحب للتحديث أو سجّل دخول تاني.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: c.refresh,
                  icon: const Icon(Icons.refresh),
                  label: const Text('تحديث الحالة'),
                ),
                const SizedBox(height: 10),
                BusyOutlinedButton(
                  busy: c.signingOut,
                  onPressed: () => confirmSignOut(context, c),
                  icon: const Icon(Icons.logout),
                  label: Text(c.signingOut ? 'جارٍ التأكيد…' : 'تسجيل خروج'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final pages = [
      HomeScreen(onTab: (i) => setState(() => index = i)),
      const CustomersScreen(),
      const MyStockScreen(),
      const HistoryScreen(),
      const _MoreScreen(),
    ];
    final titles = ['الرئيسية', 'العملاء', 'العهدة', 'السجل', 'المزيد'];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(c.business?.name ?? 'عهدة',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800)),
            Text(
                '${titles[index]} • ${c.me?.displayName ?? ''} • ${c.me?.role.label ?? ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        actions: [
          _syncBadge(context, ref, c,
              onRejected: () => setState(() => index = 3)),
          IconButton(
            tooltip: 'الوضع الليلي/النهاري',
            icon: Icon(c.themeMode == ThemeMode.dark
                ? Icons.light_mode_outlined
                : Icons.dark_mode_outlined),
            onPressed: c.toggleTheme,
          ),
        ],
      ),
      body: Row(
        children: [
          if (context.screenWidth >= Breakpoints.tablet)
            NavigationRail(
              selectedIndex: index,
              onDestinationSelected: (i) => setState(() => index = i),
              labelType: NavigationRailLabelType.all,
              destinations: const [
                NavigationRailDestination(
                    icon: Icon(Icons.home_outlined),
                    selectedIcon: Icon(Icons.home),
                    label: Text('الرئيسية')),
                NavigationRailDestination(
                    icon: Icon(Icons.storefront_outlined),
                    selectedIcon: Icon(Icons.storefront),
                    label: Text('العملاء')),
                NavigationRailDestination(
                    icon: Icon(Icons.local_shipping_outlined),
                    selectedIcon: Icon(Icons.local_shipping),
                    label: Text('العهدة')),
                NavigationRailDestination(
                    icon: Icon(Icons.history_outlined),
                    selectedIcon: Icon(Icons.history),
                    label: Text('السجل')),
                NavigationRailDestination(
                    icon: Icon(Icons.more_horiz), label: Text('المزيد')),
              ],
            ),
          Expanded(
            child: PageTransitionSwitcher(
              duration: const Duration(milliseconds: 320),
              transitionBuilder: (child, primary, secondary) =>
                  SharedAxisTransition(
                animation: primary,
                secondaryAnimation: secondary,
                transitionType: SharedAxisTransitionType.horizontal,
                child: child,
              ),
              child: KeyedSubtree(key: ValueKey(index), child: pages[index]),
            ),
          ),
        ],
      ),
      bottomNavigationBar: context.screenWidth >= Breakpoints.tablet
          ? null
          : NavigationBar(
              selectedIndex: index,
              onDestinationSelected: (i) => setState(() => index = i),
              destinations: const [
                NavigationDestination(
                    icon: Icon(Icons.home_outlined),
                    selectedIcon: Icon(Icons.home),
                    label: 'الرئيسية'),
                NavigationDestination(
                    icon: Icon(Icons.storefront_outlined),
                    selectedIcon: Icon(Icons.storefront),
                    label: 'العملاء'),
                NavigationDestination(
                    icon: Icon(Icons.local_shipping_outlined),
                    selectedIcon: Icon(Icons.local_shipping),
                    label: 'العهدة'),
                NavigationDestination(
                    icon: Icon(Icons.history_outlined),
                    selectedIcon: Icon(Icons.history),
                    label: 'السجل'),
                NavigationDestination(
                    icon: Icon(Icons.more_horiz), label: 'المزيد'),
              ],
            ),
    );
  }
}

/// المزيد: عناصر لكل دور — إدارة النشاط للمدير/السوبر،
/// والمصاريف للمندوب بدلها، وباقي العناصر مشتركة.
class _MoreScreen extends ConsumerWidget {
  const _MoreScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(appControllerProvider);
    Widget tile(IconData icon, String title, String subtitle, Widget page) {
      return Card(
        child: ListTile(
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.chevron_left),
          onTap: () => Navigator.push(context, sharedAxisRoute(page)),
        ),
      );
    }

    return ContentWidth(
      child: ListView(
        padding: EdgeInsetsDirectional.fromSTEB(
            context.pagePadding, 12, context.pagePadding, 32),
        children: [
          if (c.isManager) ...[
            tile(
              Icons.admin_panel_settings_outlined,
              'إدارة النشاط',
              c.isSuperAdmin
                  ? 'نظرة عامة، الفريق والمناديب، المنتجات، السوبر أدمن'
                  : 'نظرة عامة، الفريق والمناديب، المنتجات',
              Scaffold(
                appBar: AppBar(title: const Text('إدارة النشاط')),
                body: const BusinessManagementScreen(),
              ),
            ),
            const SizedBox(height: 10),
          ] else ...[
            tile(
              Icons.receipt_long_outlined,
              'المصاريف',
              'سجّل بنزين أو كارتة أو صيانة وصوّر الإيصال',
              Scaffold(
                appBar: AppBar(title: const Text('المصاريف')),
                body: const ExpensesScreen(),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (!c.isManager) ...[
            tile(
              Icons.point_of_sale_outlined,
              'فاتورة زبون',
              'اختار الزبون والأصناف من العربية وشارك الفاتورة',
              const CustomerInvoiceScreen(),
            ),
            const SizedBox(height: 10),
          ],
          tile(
            Icons.receipt_outlined,
            'فواتير المحل',
            'فواتير اليوم من حاجات المحل — اكتبها وادمج وسوّيها',
            ShopInvoicesScreen(c: c),
          ),
          const SizedBox(height: 10),
          tile(
            Icons.lock_clock_outlined,
            'إقفال اليوم',
            'ملخص اليوم ومراجعة المدير',
            Scaffold(
              appBar: AppBar(title: const Text('إقفال اليوم')),
              body: ClosingPage(c: c),
            ),
          ),
          const SizedBox(height: 10),
          tile(
            Icons.menu_book_outlined,
            'طريقة الاستخدام',
            'خطوات بسيطة حسب دورك، مع بحث',
            const UsageGuideScreen(),
          ),
          const SizedBox(height: 10),
          tile(
            Icons.system_update_outlined,
            'التحديثات',
            'الإصدار ${c.currentAppVersion.full} • ابحث عن تحديث',
            UpdateSettingsPage(c: c),
          ),
          const SizedBox(height: 10),
          Card(
            child: ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: const Text('الإشعارات'),
              subtitle: const Text('فعّلها وجرّب وصول تنبيه بصوت دلوقتي'),
              trailing: const Icon(Icons.chevron_left),
              onTap: () async {
                final ok = await NotificationService.instance
                    .ensurePermissionAndRegister();
                await NotificationService.instance.showLocal(
                  type: 'delivery',
                  title: 'تجربة إشعارات عهدة',
                  body: ok
                      ? 'الإشعارات شغالة على الجهاز ده ✅'
                      : 'لسه مش مفعّلة — اسمح بالإشعارات من إعدادات التطبيق',
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          const _SaleSoundTile(),
          const SizedBox(height: 10),
          Card(
            child: ListTile(
              leading: const Icon(Icons.logout),
              title: Text(c.signingOut ? 'جارٍ التأكيد…' : 'تسجيل خروج'),
              subtitle: Text(c.currentEmail ?? ''),
              trailing: c.signingOut
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.4))
                  : null,
              onTap: c.signingOut ? null : () => confirmSignOut(context, c),
            ),
          ),
        ],
      ),
    );
  }
}

/// كتم صوت البيع داخل التطبيق (يحترم وضع الصامت أصلًا).
class _SaleSoundTile extends StatefulWidget {
  const _SaleSoundTile();
  @override
  State<_SaleSoundTile> createState() => _SaleSoundTileState();
}

class _SaleSoundTileState extends State<_SaleSoundTile> {
  bool? muted;
  @override
  void initState() {
    super.initState();
    SaleSoundService.instance.load().then((_) {
      if (mounted) setState(() => muted = SaleSoundService.instance.muted);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: SwitchListTile(
        secondary: Icon((muted ?? false)
            ? Icons.volume_off_outlined
            : Icons.volume_up_outlined),
        title: const Text('صوت بيع الفاتورة'),
        subtitle: const Text('صوت مميز عند حفظ فاتورة — بيحترم وضع الصامت'),
        value: !(muted ?? false),
        onChanged: muted == null
            ? null
            : (on) async {
                final previous = muted;
                // Optimistic: المفتاح يتحرك فورًا والحفظ يكمل بعده.
                setState(() => muted = !on);
                try {
                  await SaleSoundService.instance.setMuted(!on);
                } catch (_) {
                  if (mounted) setState(() => muted = previous);
                }
              },
      ),
    );
  }
}
