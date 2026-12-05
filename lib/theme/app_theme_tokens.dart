import 'package:flutter/material.dart';

@immutable
class AppThemeColors extends ThemeExtension<AppThemeColors> {
  const AppThemeColors({
    required this.primary,
    required this.onPrimary,
    required this.pageBackground,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSubtle,
    required this.border,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.shadow,
    required this.success,
    required this.warning,
    required this.danger,
    required this.info,
  });

  final Color primary;
  final Color onPrimary;
  final Color pageBackground;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceSubtle;
  final Color border;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color shadow;
  final Color success;
  final Color warning;
  final Color danger;
  final Color info;

  Color get buttonText => onPrimary;

  static const Color defaultPrimary = Color(0xFF8AB4F8);

  static Color normalizePrimary(Color color) {
    return color.withValues(alpha: 1);
  }

  static Color readableOn(Color color) {
    return ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? Colors.white
        : const Color(0xFF111827);
  }

  static AppThemeColors light(Color primary) {
    final safePrimary = normalizePrimary(primary);
    return AppThemeColors(
      primary: safePrimary,
      onPrimary: Colors.white,
      pageBackground: const Color(0xFFF6F7FB),
      surface: Colors.white,
      surfaceRaised: Colors.white,
      surfaceSubtle: const Color(0xFFF3F4F6),
      border: const Color(0xFFE5E7EB),
      borderStrong: const Color(0xFFD1D5DB),
      textPrimary: const Color(0xFF111827),
      textSecondary: const Color(0xFF4B5563),
      textMuted: const Color(0xFF6B7280),
      shadow: Colors.black.withValues(alpha: 0.07),
      success: const Color(0xFF16A34A),
      warning: const Color(0xFFF59E0B),
      danger: const Color(0xFFDC2626),
      info: const Color(0xFF2563EB),
    );
  }

  static AppThemeColors dark(Color primary) {
    final safePrimary = normalizePrimary(primary);
    return AppThemeColors(
      primary: safePrimary,
      onPrimary: Colors.white,
      pageBackground: const Color(0xFF202124),
      surface: const Color(0xFF303134),
      surfaceRaised: const Color(0xFF34363A),
      surfaceSubtle: const Color(0xFF26272A),
      border: const Color(0xFF3C4043),
      borderStrong: const Color(0xFF5F6368),
      textPrimary: const Color(0xFFE8EAED),
      textSecondary: const Color(0xFFC5C7CC),
      textMuted: const Color(0xFF9AA0A6),
      shadow: Colors.black.withValues(alpha: 0.35),
      success: const Color(0xFF4ADE80),
      warning: const Color(0xFFFBBF24),
      danger: const Color(0xFFF87171),
      info: const Color(0xFF60A5FA),
    );
  }

  List<BoxShadow> panelShadow({double blur = 24, double y = 10}) {
    return [
      BoxShadow(
        color: shadow,
        blurRadius: blur,
        spreadRadius: -4,
        offset: Offset(0, y),
      ),
    ];
  }

  @override
  AppThemeColors copyWith({
    Color? primary,
    Color? onPrimary,
    Color? pageBackground,
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceSubtle,
    Color? border,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? shadow,
    Color? success,
    Color? warning,
    Color? danger,
    Color? info,
  }) {
    return AppThemeColors(
      primary: primary ?? this.primary,
      onPrimary: onPrimary ?? this.onPrimary,
      pageBackground: pageBackground ?? this.pageBackground,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      surfaceSubtle: surfaceSubtle ?? this.surfaceSubtle,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      shadow: shadow ?? this.shadow,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      info: info ?? this.info,
    );
  }

  @override
  AppThemeColors lerp(ThemeExtension<AppThemeColors>? other, double t) {
    if (other is! AppThemeColors) return this;
    return AppThemeColors(
      primary: Color.lerp(primary, other.primary, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      pageBackground: Color.lerp(pageBackground, other.pageBackground, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      surfaceSubtle: Color.lerp(surfaceSubtle, other.surfaceSubtle, t)!,
      border: Color.lerp(border, other.border, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      info: Color.lerp(info, other.info, t)!,
    );
  }
}

extension AppThemeContext on BuildContext {
  AppThemeColors get appColors {
    final theme = Theme.of(this);
    return theme.extension<AppThemeColors>() ??
        (theme.brightness == Brightness.dark
            ? AppThemeColors.dark(theme.colorScheme.primary)
            : AppThemeColors.light(theme.colorScheme.primary));
  }
}
