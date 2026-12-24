/// ثيم «عهدة» الفاتح: خلفية هادئة، بطاقات بيضاء بحدود رفيعة،
/// Navy هو الأساسي، Emerald للفلوس فقط، Amber للتنبيه — بلا نيون أو تدرجات صارخة.
/// خط Cairo مضمّن محليًا (يعمل offline) بأرقام tabular.
library;

import 'package:flutter/material.dart';

import '../constants/app_constants.dart';

abstract final class AppTheme {
  static const fontFamily = 'Cairo';

  /// أرقام ثابتة العرض حتى لا «ترقص» العدادات والمبالغ.
  static const tabular = [FontFeature.tabularFigures()];

  static TextStyle _s(double size, FontWeight w, Color color,
          {double height = 1.35}) =>
      TextStyle(
        fontFamily: fontFamily,
        fontSize: size,
        fontWeight: w,
        color: color,
        height: height,
        fontFeatures: tabular,
      );

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isLight = brightness == Brightness.light;
    final bg = isLight ? AppColors.bg : AppColors.darkBg;
    final card = isLight ? AppColors.card : AppColors.darkCard;
    final border = isLight ? AppColors.border : AppColors.darkBorder;
    final text = isLight ? AppColors.navy : const Color(0xFFE8EDF5);
    final muted = isLight ? AppColors.muted : const Color(0xFF94A3B8);

    final scheme = ColorScheme(
      brightness: brightness,
      primary: isLight ? AppColors.navy : const Color(0xFF7FB2E5),
      onPrimary: Colors.white,
      secondary: AppColors.amber,
      onSecondary: Colors.white,
      error: AppColors.danger,
      onError: Colors.white,
      surface: card,
      onSurface: text,
      surfaceContainerHighest:
          isLight ? const Color(0xFFEFF2F6) : const Color(0xFF1B2740),
      onSurfaceVariant: muted,
      outline: border,
      outlineVariant: border,
    );

    final textTheme = TextTheme(
      displaySmall: _s(32, FontWeight.w800, text),
      headlineMedium: _s(26, FontWeight.w800, text),
      headlineSmall: _s(22, FontWeight.w700, text),
      titleLarge: _s(19, FontWeight.w700, text),
      titleMedium: _s(16, FontWeight.w700, text),
      titleSmall: _s(14, FontWeight.w700, text),
      bodyLarge: _s(16, FontWeight.w400, text),
      bodyMedium: _s(14, FontWeight.w400, text),
      bodySmall: _s(12.5, FontWeight.w400, muted),
      labelLarge: _s(15, FontWeight.w700, text),
      labelMedium: _s(13, FontWeight.w600, text),
      labelSmall: _s(11.5, FontWeight.w600, muted),
    );

    OutlineInputBorder inputBorder(Color c) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: c),
        );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: fontFamily,
      textTheme: textTheme,
      scaffoldBackgroundColor: bg,
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: _s(19, FontWeight.w800, text),
      ),
      cardTheme: CardThemeData(
        color: card,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: card,
        contentPadding: const EdgeInsetsDirectional.fromSTEB(14, 14, 14, 14),
        border: inputBorder(border),
        enabledBorder: inputBorder(border),
        focusedBorder: inputBorder(AppColors.navy),
        errorBorder: inputBorder(AppColors.danger),
        labelStyle: _s(14, FontWeight.w600, muted),
        hintStyle: _s(14, FontWeight.w400, muted),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.navy,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, AppSpacing.minTouch + 6),
          textStyle: _s(16, FontWeight.w700, Colors.white),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: text,
          minimumSize: const Size(0, AppSpacing.minTouch + 6),
          side: BorderSide(color: border),
          textStyle: _s(15, FontWeight.w700, text),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.navy,
          minimumSize: const Size(0, AppSpacing.minTouch),
          textStyle: _s(14.5, FontWeight.w700, AppColors.navy),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: card,
        side: BorderSide(color: border),
        labelStyle: _s(13.5, FontWeight.w600, text),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: card,
        indicatorColor: AppColors.navy.withValues(alpha: 0.10),
        height: 68,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => _s(
            12.5,
            states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w600,
            states.contains(WidgetState.selected) ? AppColors.navy : muted,
          ),
        ),
      ),
      dividerTheme: DividerThemeData(color: border, thickness: 1),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.navy,
        contentTextStyle: _s(14, FontWeight.w600, Colors.white),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: card,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      listTileTheme: ListTileThemeData(
        minTileHeight: AppSpacing.minTouch + 8,
        titleTextStyle: _s(15.5, FontWeight.w700, text),
        subtitleTextStyle: _s(13, FontWeight.w400, muted),
      ),
    );
  }
}
