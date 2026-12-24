/// Responsive: breakpoints موبايل صغير/كبير/تابلت، أعمدة شبكة حسب العرض،
/// محتوى بعرض أقصى، ومسافات متكيفة — مع مراعاة حجم الشاشات والمسافات.
library;

import 'package:flutter/material.dart';

import '../constants/app_constants.dart';

enum ScreenSize { smallPhone, largePhone, tablet }

extension ResponsiveContext on BuildContext {
  double get screenWidth => MediaQuery.sizeOf(this).width;
  double get screenHeight => MediaQuery.sizeOf(this).height;

  ScreenSize get screenSize => screenWidth < Breakpoints.largePhone
      ? (screenWidth < Breakpoints.smallPhone
          ? ScreenSize.smallPhone
          : ScreenSize.largePhone)
      : ScreenSize.tablet;

  bool get isSmallPhone => screenWidth < Breakpoints.smallPhone;
  bool get isTablet => screenWidth >= Breakpoints.largePhone;
  bool get isLargeTablet => screenWidth >= Breakpoints.tablet;

  /// حشوة الصفحة الأفقية حسب العرض.
  double get pagePadding => AppSpacing.pagePadding(screenWidth);

  /// عدد أعمدة شبكة حسب العرض المتاح فعليًا (لا عرض الشاشة فقط).
  int gridColumns(double availableWidth,
      {double minTileWidth = 160, int max = 4}) {
    if (availableWidth <= 0) return 1;
    final n = (availableWidth / minTileWidth).floor();
    return n.clamp(1, max);
  }

  /// تكبير خط النظام لا يكسر التخطيط: نحدّ التكبير داخل البطاقات الكثيفة.
  double get textScale => MediaQuery.textScalerOf(this).scale(1);
}

/// يوسّط المحتوى ويحدّ عرضه الأقصى على التابلت والشاشات الكبيرة.
class ContentWidth extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  const ContentWidth(
      {super.key,
      required this.child,
      this.maxWidth = AppSpacing.maxContentWidth});

  @override
  Widget build(BuildContext context) {
    // Align من غير heightFactor كان بيتمدد لآخر ارتفاع متاح. داخل
    // الشريط السفلي ده كان بياكل الشاشة كلها ويخلي جسم صفحة البيع
    // ارتفاعه صفر (شاشة بيضاء). القوائم القابلة للتمرّر بس هي اللي
    // تملأ الارتفاع؛ أي محتوى عادي ياخد ارتفاعه الطبيعي.
    final fillsHeight = child is ScrollView;
    return Align(
      alignment: AlignmentDirectional.topCenter,
      heightFactor: fillsHeight ? null : 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

/// شبكة متكيفة: الأعمدة تُحسب من العرض المتاح، وارتفاع الخلية ثابت النسبة
/// حتى لا يحدث overflow مع تكبير الخط.
class AdaptiveGrid extends StatelessWidget {
  final List<Widget> children;
  final double minTileWidth;
  final double spacing;
  final double mainAxisExtent;
  final int maxColumns;
  const AdaptiveGrid({
    super.key,
    required this.children,
    this.minTileWidth = 160,
    this.spacing = 12,
    this.mainAxisExtent = 104,
    this.maxColumns = 4,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final cols = context.gridColumns(constraints.maxWidth,
          minTileWidth: minTileWidth, max: maxColumns);
      return GridView.custom(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          mainAxisSpacing: spacing,
          crossAxisSpacing: spacing,
          mainAxisExtent: mainAxisExtent,
        ),
        childrenDelegate: SliverChildListDelegate(children),
      );
    });
  }
}
