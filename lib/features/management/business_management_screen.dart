/// شاشة واحدة «إدارة النشاط» بـ Segmented Tab Bar:
/// نظرة عامة / الفريق والمناديب / المنتجات، وتبويب «السوبر أدمن»
/// (أنشطة وإصدارات وصلاحيات المنصة) للصلاحية الأعلى فقط.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/providers.dart';
import '../../core/utils/responsive.dart';
import '../../screens.dart' show AdminPage;
import '../../shared_widgets/app_widgets.dart';
import 'overview_tab.dart';
import 'products_tab.dart';
import 'team_tab.dart';

class BusinessManagementScreen extends ConsumerStatefulWidget {
  final int initialTab;
  const BusinessManagementScreen({super.key, this.initialTab = 0});

  @override
  ConsumerState<BusinessManagementScreen> createState() =>
      _BusinessManagementScreenState();
}

class _BusinessManagementScreenState
    extends ConsumerState<BusinessManagementScreen> {
  late int _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(appControllerProvider);
    if (!c.isManager) {
      return const EmptyView(
        icon: Icons.lock_outline,
        title: 'إدارة النشاط للمدير بس',
        subtitle: 'المندوب بيتابع شغله من الرئيسية والعملاء والعهدة والسجل.',
      );
    }
    final noBusiness = c.business == null && c.isSuperAdmin;
    final tabs = <(IconData, String)>[
      if (!noBusiness) ...[
        (Icons.dashboard_outlined, 'نظرة عامة'),
        (Icons.people_outline, 'الفريق والمناديب'),
        (Icons.inventory_2_outlined, 'المنتجات'),
      ],
      if (c.isSuperAdmin) (Icons.admin_panel_settings_outlined, 'السوبر أدمن'),
    ];
    // لو الصلاحية اتغيرت وتبويب السوبر اختفى، ارجع لنظرة عامة.
    final tab = _tab.clamp(0, tabs.length - 1);
    final body = noBusiness
        ? AdminPage(c: c)
        : switch (tab) {
            1 => const TeamTab(),
            2 => const ProductsTab(),
            3 => AdminPage(c: c),
            _ => BusinessOverviewTab(onTab: (i) => setState(() => _tab = i)),
          };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
              context.pagePadding, 12, context.pagePadding, 4),
          child: ContentWidth(
            child: _SegmentedTabBar(
              tabs: tabs,
              selected: tab,
              onSelected: (i) => setState(() => _tab = i),
            ),
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.015), end: Offset.zero)
                    .animate(animation),
                child: child,
              ),
            ),
            child: KeyedSubtree(key: ValueKey(tab), child: body),
          ),
        ),
      ],
    );
  }
}

/// شريط تبويبات مقسّم: كحلي للمختار، وكهرماني لمسة للسوبر،
/// يتمرّر أفقيًا على الشاشات الضيقة بدل ما يكسر التخطيط.
class _SegmentedTabBar extends StatelessWidget {
  final List<(IconData, String)> tabs;
  final int selected;
  final ValueChanged<int> onSelected;
  const _SegmentedTabBar({
    required this.tabs,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : AppColors.card,
        borderRadius: BorderRadius.circular(999),
        border:
            Border.all(color: isDark ? AppColors.darkBorder : AppColors.border),
      ),
      child: LayoutBuilder(builder: (context, constraints) {
        Widget segment(int i, {required bool expand}) {
          final isSelected = i == selected;
          final isSuperTab = tabs[i].$2 == 'السوبر أدمن';
          final child = Builder(
            builder: (segmentContext) => Semantics(
              button: true,
              selected: isSelected,
              label: tabs[i].$2,
              child: Material(
                color: isSelected
                    ? (isSuperTab ? AppColors.amber : AppColors.navy)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    onSelected(i);
                    Scrollable.ensureVisible(segmentContext,
                        duration: const Duration(milliseconds: 260),
                        alignment: 0.5);
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                        minHeight: AppSpacing.minTouch - 4),
                    child: Padding(
                      padding:
                          const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(tabs[i].$1,
                              size: 18,
                              color:
                                  isSelected ? Colors.white : AppColors.muted),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(tabs[i].$2,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: isSelected
                                        ? Colors.white
                                        : AppColors.muted)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          return expand ? Expanded(child: child) : child;
        }

        // أربع تبويبات بتسميات طويلة ما تدخلش 360dp: تمرير أفقي.
        final fits = constraints.maxWidth >= 560 ||
            tabs.length <= 3 && constraints.maxWidth >= 430;
        if (fits) {
          return Row(children: [
            for (var i = 0; i < tabs.length; i++) segment(i, expand: true),
          ]);
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (var i = 0; i < tabs.length; i++) segment(i, expand: false),
          ]),
        );
      }),
    );
  }
}
