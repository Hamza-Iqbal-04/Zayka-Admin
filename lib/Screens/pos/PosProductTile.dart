// lib/Screens/pos/PosProductTile.dart
// Reusable product card for the POS grid

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_theme_tokens.dart';

class PosProductTile extends StatelessWidget {
  final String name;
  final double price;
  final int? sortOrder;
  final String? imageUrl;
  final bool isAvailable;
  final bool disableTapWhenUnavailable;
  final String unavailableLabel;
  final String? unavailableReason;
  final Color? chinColor;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool touchOptimized;

  const PosProductTile({
    super.key,
    required this.name,
    required this.price,
    this.sortOrder,
    this.imageUrl,
    this.isAvailable = true,
    this.disableTapWhenUnavailable = true,
    this.unavailableLabel = 'Unavailable',
    this.unavailableReason,
    this.chinColor,
    required this.onTap,
    this.onLongPress,
    this.touchOptimized = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    final isDark = theme.brightness == Brightness.dark;
    final innerBg = colors.surfaceSubtle;
    final glassBorder = colors.border;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxCardWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 200.0;
        final maxCardHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 120.0;
        final dense = maxCardWidth < 160 || maxCardHeight < 100;
        final radius = dense ? 12.0 : 14.0;
        final labelMaxWidth = math.max(56.0, maxCardWidth - 16.0);

        final bottomChinExtra = (chinColor != null) ? 4.0 : 0.0;
        final textHorizontalPadding = dense ? 8.0 : 10.0;
        final double textTopPadding =
            sortOrder != null ? (dense ? 25.0 : 28.0) : (dense ? 8.0 : 10.0);
        final double textBottomPadding = (dense ? 6.0 : 8.0) + bottomChinExtra;

        final availableTextWidth =
            math.max(40.0, maxCardWidth - textHorizontalPadding * 2);
        final availableTextHeight =
            math.max(24.0, maxCardHeight - textTopPadding - textBottomPadding);

        const double lineHeight = 1.16;
        const double minFontSize = 10.5;
        final maxLines =
            (availableTextHeight / (minFontSize * lineHeight)).floor().clamp(2, 4);
        final textStyleBase = TextStyle(
          fontWeight: FontWeight.w800,
          color: isAvailable ? colors.textPrimary : theme.disabledColor,
          height: lineHeight,
        );
        final targetFontSize = _fitDishNameFontSize(
          context: context,
          text: name.trim(),
          baseStyle: textStyleBase,
          maxWidth: availableTextWidth,
          maxHeight: availableTextHeight,
          maxLines: maxLines,
          dense: dense,
        );

        final tile = Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: (isAvailable || !disableTapWhenUnavailable) ? onTap : null,
            onLongPress: isAvailable ? onLongPress : null,
            hoverColor: touchOptimized ? Colors.transparent : null,
            focusColor: touchOptimized ? Colors.transparent : null,
            borderRadius: BorderRadius.circular(radius),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              decoration: BoxDecoration(
                color: isAvailable
                    ? innerBg
                    : innerBg.withValues(alpha: isDark ? 0.55 : 0.68),
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(color: glassBorder),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        textHorizontalPadding,
                        textTopPadding,
                        textHorizontalPadding,
                        textBottomPadding,
                      ),
                        child: Center(
                          child: Text(
                            name,
                            textAlign: TextAlign.center,
                            style: textStyleBase.copyWith(
                              fontSize: targetFontSize,
                            ),
                            maxLines: maxLines,
                            softWrap: true,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                    if (chinColor != null)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: Container(
                          height: 4,
                          color: isAvailable
                              ? chinColor
                              : chinColor!.withValues(alpha: 0.3),
                        ),
                      ),
                    if (!isAvailable)
                      Positioned.fill(
                        child: Container(
                          decoration: BoxDecoration(
                            color: colors.surface.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(radius),
                          ),
                          child: Center(
                            child: Container(
                              constraints:
                                  BoxConstraints(maxWidth: labelMaxWidth),
                              padding: EdgeInsets.symmetric(
                                horizontal: dense ? 9 : 12,
                                vertical: dense ? 5 : 6,
                              ),
                              decoration: BoxDecoration(
                                color: colors.danger.withValues(alpha: 0.92),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                unavailableLabel,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color:
                                      AppThemeColors.readableOn(colors.danger),
                                  fontSize: dense ? 10 : 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (sortOrder != null)
                      Positioned(
                        top: dense ? 5 : 6,
                        left: dense ? 5 : 6,
                        child: Container(
                          constraints:
                              BoxConstraints(maxWidth: dense ? 44 : 52),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: AppThemeColors.readableOn(colors.primary)
                                  .withValues(alpha: 0.22),
                            ),
                          ),
                          child: Text(
                            '$sortOrder',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppThemeColors.readableOn(colors.primary),
                              fontSize: dense ? 8.5 : 9.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );

        final tooltipMsg = !isAvailable && unavailableReason != null
            ? unavailableReason!
            : (!touchOptimized && isAvailable && onLongPress != null
                ? 'Hold for bulk order'
                : '');
        if (tooltipMsg.isEmpty) {
          return tile;
        }
        return Tooltip(
          message: tooltipMsg,
          waitDuration: const Duration(seconds: 1),
          child: tile,
        );
      },
    );
  }

  double _fitDishNameFontSize({
    required BuildContext context,
    required String text,
    required TextStyle baseStyle,
    required double maxWidth,
    required double maxHeight,
    required int maxLines,
    required bool dense,
  }) {
    final safeText = text.isEmpty ? 'Item' : text;
    final len = safeText.length;
    double fontSize;
    if (len <= 10) {
      fontSize = dense ? 18.0 : 21.5;
    } else if (len <= 20) {
      fontSize = dense ? 15.5 : 19.0;
    } else if (len <= 32) {
      fontSize = dense ? 14.0 : 16.5;
    } else {
      fontSize = dense ? 12.5 : 14.5;
    }

    final double heightCap = math.max(11.0, maxHeight * (dense ? 0.36 : 0.42));
    if (fontSize > heightCap) fontSize = heightCap;

    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final painter = TextPainter(
      textDirection: direction,
      textScaler: scaler,
      textAlign: TextAlign.center,
      maxLines: maxLines,
    );

    const double minFontSize = 10.5;
    while (fontSize > minFontSize) {
      painter.text = TextSpan(
        text: safeText,
        style: baseStyle.copyWith(fontSize: fontSize),
      );
      painter.layout(maxWidth: maxWidth);
      if (!painter.didExceedMaxLines && painter.height <= maxHeight + 0.5) {
        return fontSize;
      }
      fontSize = math.max(minFontSize, fontSize - 0.75);
      if (fontSize == minFontSize) break;
    }
    return minFontSize;
  }
}
