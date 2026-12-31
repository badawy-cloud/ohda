/// ودجتات مشتركة: شارة مزامنة متحوّلة، عدادات متحركة، شريط سفلي زجاجي،
/// هياكل shimmer، خطوة +/- بنابض واهتزاز، وحركة دخول متدرجة.
library;

import 'dart:ui';

import 'package:animations/animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:shimmer/shimmer.dart';

import '../core/constants/app_constants.dart';
import '../core/services/sync_service.dart';
import '../core/utils/formatters.dart';
import '../core/utils/responsive.dart';

/// دخول متدرج هادئ (fade + انزلاق بسيط) حسب ترتيب العنصر.
extension StaggerIn on Widget {
  Widget staggerIn(int index) => animate(delay: (40 * index.clamp(0, 10)).ms)
      .fadeIn(duration: 280.ms, curve: Curves.easeOut)
      .slideY(begin: 0.04, end: 0, duration: 280.ms, curve: Curves.easeOut);
}

/// شارة مزامنة تتحوّل بين: متصل/بيزامن/معلّق/دون اتصال.
/// مكانها الوحيد شريط التطبيق العلوي؛ [compact] للشاشات الضيقة
/// (أيقونة فقط مع تسمية وصولية) حتى لا تختفي الشارة أبدًا.
class SyncBadge extends StatelessWidget {
  final SyncState state;
  final VoidCallback? onTap;
  final bool compact;
  const SyncBadge(
      {super.key, required this.state, this.onTap, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final (icon, label, color) = state.rejectedCount > 0
        ? (
            Icons.error_outline,
            '${state.rejectedCount} مرفوضة — راجع السجل',
            AppColors.danger
          )
        : !state.online
            ? (Icons.cloud_off_outlined, 'دون اتصال', AppColors.amber)
            : state.syncing
                ? (Icons.sync, 'بيزامن…', AppColors.navy)
                : state.pendingCount > 0
                    ? (
                        Icons.cloud_upload_outlined,
                        '${state.pendingCount} بانتظار المزامنة',
                        AppColors.amber
                      )
                    // الصور في طابور منفصل: الشارة ما تقولش «متزامن»
                    // ولسه في صورة فاتورة/مصروف ما اترفعتش.
                    : state.pendingImages > 0
                        ? (
                            Icons.cloud_upload_outlined,
                            '${state.pendingImages} صورة بانتظار الرفع',
                            AppColors.amber
                          )
                        : (Icons.cloud_done_outlined, 'متزامن', AppColors.navy);
    return Semantics(
      button: onTap != null,
      label: 'حالة المزامنة: $label',
      child: Tooltip(
        message: label,
        child: Material(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(999),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  minHeight: AppSpacing.minTouch,
                  minWidth: compact ? AppSpacing.minTouch : 0),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                    compact ? 8 : 12, 6, compact ? 8 : 12, 6),
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 320),
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: ScaleTransition(
                        scale: Tween(begin: 0.85, end: 1.0).animate(anim),
                        child: child),
                  ),
                  child: Row(
                    key: ValueKey('$label-$compact'),
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      state.syncing
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: color))
                          : Icon(icon, size: 18, color: color),
                      if (!compact) ...[
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: color,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// عدّاد رقمي متحرك بأرقام tabular.
class AnimatedCounter extends StatelessWidget {
  /// [value] قروش صحيحة لو [isMoney]، وإلا عدّاد صحيح (طلبات/قطع).
  final int value;
  final String suffix;
  final TextStyle? style;
  final bool? isMoney;
  const AnimatedCounter(
      {super.key,
      required this.value,
      this.suffix = '',
      this.style,
      this.isMoney});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: value.toDouble()),
      duration: const Duration(milliseconds: 650),
      curve: Curves.easeOutCubic,
      builder: (context, v, _) => Text(
        '${(isMoney ?? suffix.contains('ج')) ? fmtCounter(v.round()) : fmtQty2(v.round())}$suffix',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }
}

/// شريط سفلي ثابت «زجاجي» يحترم safe area ولوحة المفاتيح.
class GlassBottomBar extends StatelessWidget {
  final Widget child;
  const GlassBottomBar({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          decoration: BoxDecoration(
            color: (isDark ? AppColors.darkCard : Colors.white)
                .withValues(alpha: 0.82),
            border: Border(
                top: BorderSide(
                    color: isDark ? AppColors.darkBorder : AppColors.border)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                  context.pagePadding, 10, context.pagePadding, 10),
              child: ContentWidth(
                  maxWidth: AppSpacing.maxFormWidth + 240, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// هيكل تحميل shimmer لبطاقة/قائمة.
class SkeletonCard extends StatelessWidget {
  final double height;
  const SkeletonCard({super.key, this.height = 92});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Shimmer.fromColors(
      baseColor: isDark ? const Color(0xFF1B2740) : const Color(0xFFE8ECF2),
      highlightColor:
          isDark ? const Color(0xFF24314A) : const Color(0xFFF7F8FA),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    );
  }
}

class SkeletonList extends StatelessWidget {
  final int count;
  const SkeletonList({super.key, this.count = 4});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < count; i++) ...[
          const SkeletonCard(),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}

/// زر +/- بنابض واهتزاز خفيف وهدف لمس >= 48dp.
class SpringStepButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final bool filled;
  const SpringStepButton(
      {super.key,
      required this.icon,
      required this.onPressed,
      this.filled = false});

  @override
  State<SpringStepButton> createState() => _SpringStepButtonState();
}

class _SpringStepButtonState extends State<SpringStepButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 220));
  late final Animation<double> _scale = TweenSequence([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.82), weight: 40),
    TweenSequenceItem(
        tween: Tween(begin: 0.82, end: 1.0)
            .chain(CurveTween(curve: Curves.elasticOut)),
        weight: 60),
  ]).animate(_c);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    return ScaleTransition(
      scale: _scale,
      child: Material(
        color: !enabled
            ? Theme.of(context).colorScheme.surfaceContainerHighest
            : widget.filled
                ? AppColors.navy
                : AppColors.navy.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: enabled
              ? () {
                  HapticFeedback.selectionClick();
                  _c.forward(from: 0);
                  widget.onPressed!();
                }
              : null,
          child: SizedBox(
            width: AppSpacing.minTouch,
            height: AppSpacing.minTouch,
            child: Icon(widget.icon,
                size: 24,
                color: !enabled
                    ? AppColors.muted
                    : widget.filled
                        ? Colors.white
                        : AppColors.navy),
          ),
        ),
      ),
    );
  }
}

/// خطوة كمية كاملة: [−] الرقم [+]
class QtyStepper2 extends StatelessWidget {
  final int value;
  final int? max;
  final ValueChanged<int> onChanged;
  const QtyStepper2({
    super.key,
    required this.value,
    required this.onChanged,
    this.max,
  });

  @override
  Widget build(BuildContext context) {
    final canAdd = max == null || value + 1 <= max!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SpringStepButton(
          icon: Icons.remove,
          onPressed: value > 0 ? () => onChanged(value - 1) : null,
        ),
        SizedBox(
          width: 52,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            transitionBuilder: (child, anim) =>
                ScaleTransition(scale: anim, child: child),
            child: Text(
              fmtQty2(value),
              key: ValueKey(value),
              textAlign: TextAlign.center,
              maxLines: 1,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
        ),
        SpringStepButton(
          icon: Icons.add,
          filled: true,
          onPressed: canAdd ? () => onChanged(value + 1) : null,
        ),
      ],
    );
  }
}

class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? action;
  const SectionHeader({super.key, required this.title, this.action});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(2, 20, 2, 10),
      child: Row(
        children: [
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge),
          ),
          if (action != null) action!,
        ],
      ),
    );
  }
}

class EmptyView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  const EmptyView(
      {super.key,
      required this.icon,
      required this.title,
      required this.subtitle});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
      child: Column(
        children: [
          Icon(icon, size: 52, color: AppColors.muted),
          const SizedBox(height: 12),
          Text(title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(subtitle,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// اختيار طريقة دفع: كاش/تحويل/جزئي/آجل — شبكة متكيفة بلا overflow.
class PaymentSelector extends StatelessWidget {
  final String value;
  final ValueChanged<String> onChanged;
  const PaymentSelector(
      {super.key, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final options = [
      (PaymentTypes.cash, Icons.payments_outlined),
      (PaymentTypes.transfer, Icons.account_balance_outlined),
      (PaymentTypes.partial, Icons.pie_chart_outline),
      (PaymentTypes.credit, Icons.schedule_outlined),
    ];
    return LayoutBuilder(builder: (context, constraints) {
      final cols = constraints.maxWidth < 340 ? 2 : 4;
      return GridView.custom(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          mainAxisExtent: 64,
        ),
        childrenDelegate: SliverChildListDelegate([
          for (final (type, icon) in options)
            _PaymentOption(
              label: PaymentTypes.labels[type]!,
              icon: icon,
              selected: value == type,
              onTap: () {
                HapticFeedback.selectionClick();
                onChanged(type);
              },
            ),
        ]),
      );
    });
  }
}

class _PaymentOption extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  const _PaymentOption(
      {required this.label,
      required this.icon,
      required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppColors.navy.withValues(alpha: 0.08)
          : Theme.of(context).cardTheme.color,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: selected ? AppColors.navy : AppColors.border,
                width: selected ? 1.6 : 1),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 22, color: selected ? AppColors.navy : AppColors.muted),
              const SizedBox(height: 4),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: selected ? AppColors.navy : null)),
            ],
          ),
        ),
      ),
    );
  }
}

/// شريحة دين العميل (current_debt فقط).
class DebtChip extends StatelessWidget {
  final int debt; // قروش
  const DebtChip({super.key, required this.debt});

  @override
  Widget build(BuildContext context) {
    final has = debt > 0;
    final color = has ? AppColors.amber : AppColors.emerald;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 5, 10, 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        has ? 'آجل ${fmtMoney2(debt)}' : 'لا آجل',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
            color: color, fontWeight: FontWeight.w700, fontSize: 12.5),
      ),
    );
  }
}

void showAppMsg(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? AppColors.danger : AppColors.navy,
  ));
}

/// Bottom sheet متجاوب: عرض أقصى على التابلت، يراعي الكيبورد وsafe area.
/// المحتوى الطويل يتمرّر بدل ما يخرج برّه الشاشة ويبان أبيض/فاضي.
Future<T?> showAppSheet<T>(BuildContext context, Widget child) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: AppSpacing.maxFormWidth),
    builder: (ctx) {
      final media = MediaQuery.of(ctx);
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: media.size.height * 0.92),
        child: Padding(
          padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
          child: SingleChildScrollView(child: child),
        ),
      );
    },
  );
}

/// قائمة اختيار داخل sheet بارتفاع محدود وتمرّر داخليًا.
/// لا تستخدم Flexible + ListView(shrinkWrap) هنا: ارتفاع الـsheet غير
/// محدود قبل القياس، فكانت العناصر تقع تحت الشاشة وتبان الشاشة بيضاء.
class SheetPickerList extends StatelessWidget {
  final List<Widget> children;
  const SheetPickerList({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.55;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: ListView(shrinkWrap: true, children: children),
    );
  }
}

/// انتقال SharedAxis أفقي (animations package) بين الشاشات.
Route<T> sharedAxisRoute<T>(Widget page) {
  return PageRouteBuilder<T>(
    transitionDuration: const Duration(milliseconds: 340),
    reverseTransitionDuration: const Duration(milliseconds: 300),
    pageBuilder: (context, animation, secondary) => page,
    transitionsBuilder: (context, animation, secondary, child) {
      return SharedAxisTransition(
        animation: animation,
        secondaryAnimation: secondary,
        transitionType: SharedAxisTransitionType.horizontal,
        child: child,
      );
    },
  );
}

/// Skeleton أثناء أول جلب/إعادة حساب من الداتابيز.
/// التصفح يفضل متاح؛ أزرار الإرسال بس اللي بتتقفل.
class FetchingSkeleton extends StatelessWidget {
  final String label;
  final int count;
  const FetchingSkeleton(
      {super.key, this.label = 'بنجيب أحدث البيانات…', this.count = 3});
  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.4)),
            const SizedBox(width: 10),
            Text(label, style: Theme.of(context).textTheme.bodyMedium),
          ]),
          const SizedBox(height: 12),
          SkeletonList(count: count),
        ],
      ),
    );
  }
}

/// زر إرسال: loading + تعطيل أثناء العملية أو قفل المزامنة،
/// عشان ما يتبعتش مرتين ولا كله مرة واحدة.
class BusyFilledButton extends StatelessWidget {
  final bool busy;
  final bool locked;
  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;
  const BusyFilledButton({
    super.key,
    required this.busy,
    this.locked = false,
    required this.onPressed,
    required this.icon,
    required this.label,
  });
  @override
  Widget build(BuildContext context) {
    final disabled = busy || locked || onPressed == null;
    return FilledButton.icon(
      onPressed: disabled ? null : onPressed,
      icon: busy || locked
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.4))
          : icon,
      label: label,
    );
  }
}

Widget _busySpinner() => const SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(strokeWidth: 2.4),
    );

/// زر عملي صغير: spinner وقفل تكرار أثناء تأكيد السيرفر.
class BusyTextButton extends StatelessWidget {
  final bool busy;
  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;
  const BusyTextButton({
    super.key,
    required this.busy,
    required this.onPressed,
    required this.icon,
    required this.label,
  });
  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: busy ? null : onPressed,
        icon: busy ? _busySpinner() : icon,
        label: label,
      );
}

class BusyOutlinedButton extends StatelessWidget {
  final bool busy;
  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;
  const BusyOutlinedButton({
    super.key,
    required this.busy,
    required this.onPressed,
    required this.icon,
    required this.label,
  });
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        onPressed: busy ? null : onPressed,
        icon: busy ? _busySpinner() : icon,
        label: label,
      );
}

class BusyIconButton extends StatelessWidget {
  final bool busy;
  final VoidCallback? onPressed;
  final Widget icon;
  final String? tooltip;
  const BusyIconButton({
    super.key,
    required this.busy,
    required this.onPressed,
    required this.icon,
    this.tooltip,
  });
  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: busy ? 'جارٍ التأكيد…' : tooltip,
        onPressed: busy ? null : onPressed,
        icon: busy ? _busySpinner() : icon,
      );
}

/// شارة صغيرة على العنصر نفسه أثناء تأكيد السيرفر.
class PendingConfirmationChip extends StatelessWidget {
  final String label;
  const PendingConfirmationChip({super.key, this.label = 'جارٍ التأكيد'});
  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        label: label,
        child: Chip(
          visualDensity: VisualDensity.compact,
          avatar: _busySpinner(),
          label: Text(label),
        ),
      );
}

/// شريط عام: عملية اتنفذت محليًا ومستنية تأكيد، أو اترفضت واترجعت.
class OptimisticStatusBar extends StatelessWidget {
  final Map<String, String> pending;
  final String? rejection;
  final VoidCallback onDismissRejection;
  const OptimisticStatusBar({
    super.key,
    required this.pending,
    required this.rejection,
    required this.onDismissRejection,
  });
  @override
  Widget build(BuildContext context) {
    if (pending.isEmpty && rejection == null) return const SizedBox.shrink();
    final rejected = rejection != null;
    return Semantics(
      liveRegion: true,
      child: SafeArea(
        child: Align(
          alignment: AlignmentDirectional.topCenter,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 0),
            child: Material(
              elevation: 6,
              color: rejected ? AppColors.danger : AppColors.navy,
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 8, 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!rejected) ...[
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Flexible(
                      child: Text(
                        rejected
                            ? rejection!
                            : pending.length == 1
                                ? 'جارٍ التأكيد: ${pending.values.first}'
                                : 'جارٍ تأكيد ${pending.length} عمليات…',
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (rejected)
                      IconButton(
                        tooltip: 'إغلاق',
                        onPressed: onDismissRejection,
                        icon: const Icon(Icons.close, color: Colors.white),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// شريط حدّ متحرك (إلهام BoardUI limits card، معاد بناؤه Flutter):
/// يوضح النسبة واللون بيتحول كحلي -> دهبي -> أحمر قرب النفاد.
class LimitMeter extends StatelessWidget {
  final double fraction; // 0..1
  final String label;
  const LimitMeter({super.key, required this.fraction, required this.label});
  @override
  Widget build(BuildContext context) {
    final f = fraction.clamp(0.0, 1.0);
    final color = f <= 0.15
        ? AppColors.danger
        : f <= 0.4
            ? AppColors.amber
            : AppColors.navy;
    return Semantics(
      label: label,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: f),
            duration: const Duration(milliseconds: 650),
            curve: Curves.easeOutCubic,
            builder: (context, v, child) => LinearProgressIndicator(
              value: v,
              minHeight: 8,
              backgroundColor: color.withValues(alpha: 0.12),
              valueColor: AlwaysStoppedAnimation(color),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(label,
            style: TextStyle(
                color: color, fontWeight: FontWeight.w700, fontSize: 12)),
      ]),
    );
  }
}

/// ضغطة بنابض واهتزاز (إلهام Bencho micro-interactions).
class PressableScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const PressableScale({super.key, required this.child, this.onTap});
  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _down = false;
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTapDown: widget.onTap == null
            ? null
            : (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: widget.onTap == null
            ? null
            : (_) {
                setState(() => _down = false);
                HapticFeedback.selectionClick();
                widget.onTap!();
              },
        child: AnimatedScale(
          scale: _down ? 0.97 : 1,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutBack,
          child: widget.child,
        ),
      );
}
