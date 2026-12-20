// lib/Screens/pos/PosProductTile.dart
// Reusable product card and responsive grid layout specs for the POS grid

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../theme/app_theme_tokens.dart';

/// Responsive layout dimensions for the POS menu workspace and product grid.
class PosGridLayoutSpec {
  final int crossAxisCount;
  final double spacing;
  final double padding;
  final double rightPadding;
  final double childAspectRatio;
  final double estimatedTileWidth;
  final double estimatedTileHeight;

  const PosGridLayoutSpec({
    required this.crossAxisCount,
    required this.spacing,
    required this.padding,
    required this.rightPadding,
    required this.childAspectRatio,
    required this.estimatedTileWidth,
    required this.estimatedTileHeight,
  });

  /// Width allocated to the right-side cart panel for a given POS workspace width.
  static double cartPanelWidthFor(double workspaceWidth) {
    if (!workspaceWidth.isFinite || workspaceWidth <= 0) return 340.0;
    if (workspaceWidth < 680) {
      final minWidth = math.min(220.0, workspaceWidth * 0.45);
      return (workspaceWidth * 0.38).clamp(minWidth, 275.0).toDouble();
    }
    if (workspaceWidth < 960) {
      return (workspaceWidth * 0.35).clamp(305.0, 332.0).toDouble();
    }
    if (workspaceWidth < 1180) {
      return (workspaceWidth * 0.325).clamp(328.0, 358.0).toDouble();
    }
    return (workspaceWidth * 0.29).clamp(358.0, 416.0).toDouble();
  }

  /// Width of the left category rail inside the POS product workspace.
  static double categorySidebarWidthFor(double workspaceWidth) {
    if (!workspaceWidth.isFinite || workspaceWidth <= 0) return 80.0;
    return workspaceWidth < 1120 ? 80.0 : 112.0;
  }

  /// Resolves column count, spacing, padding, and aspect ratio for [gridWidth]
  /// so POS terminals display 3 legible dishes per row without compromising names.
  static PosGridLayoutSpec resolveForGridWidth(double gridWidth) {
    final safeWidth = gridWidth.isFinite && gridWidth > 0 ? gridWidth : 600.0;
    final int crossAxisCount;
    if (safeWidth < 340) {
      crossAxisCount = 2;
    } else if (safeWidth < 680) {
      crossAxisCount = 3;
    } else if (safeWidth < 860) {
      crossAxisCount = 4;
    } else if (safeWidth < 1060) {
      crossAxisCount = 5;
    } else {
      crossAxisCount = (safeWidth / 170).floor().clamp(6, 8);
    }

    final double padding = safeWidth < 640 ? 8.0 : 12.0;
    // Extra right clearance prevents the always-visible 10px scrollbar from overlapping tiles.
    final double rightPadding = padding + 6.0;
    final double spacing = safeWidth < 640 ? 8.0 : 10.0;
    final double rawTileWidth = (safeWidth -
            padding -
            rightPadding -
            (spacing * (crossAxisCount - 1))) /
        crossAxisCount;
    final double tileWidth = math.max(80.0, rawTileWidth);
    final double targetTileHeight =
        (tileWidth / 1.48).clamp(86.0, 114.0).toDouble();
    final double aspectRatio =
        (tileWidth / targetTileHeight).clamp(1.30, 1.62).toDouble();

    return PosGridLayoutSpec(
      crossAxisCount: crossAxisCount,
      spacing: spacing,
      padding: padding,
      rightPadding: rightPadding,
      childAspectRatio: aspectRatio,
      estimatedTileWidth: tileWidth,
      estimatedTileHeight: tileWidth / aspectRatio,
    );
  }
}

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
        final dense = maxCardWidth < 160 || maxCardHeight < 105;
        final radius = dense ? 10.0 : 12.0;
        final labelMaxWidth = math.max(56.0, maxCardWidth - 12.0);

        final bottomChinExtra = (chinColor != null) ? 4.0 : 0.0;
        final bool showBottomUnavailablePill =
            !isAvailable && maxCardHeight >= 72.0;
        final double unavailableFooterSpace =
            showBottomUnavailablePill ? (dense ? 22.0 : 25.0) : 0.0;
        final textHorizontalPadding = dense ? 6.0 : 9.0;
        final double textTopPadding =
            sortOrder != null ? (dense ? 22.0 : 25.0) : (dense ? 6.0 : 8.0);
        final double textBottomPadding =
            (dense ? 5.0 : 7.0) + bottomChinExtra + unavailableFooterSpace;

        final availableTextWidth =
            math.max(40.0, maxCardWidth - textHorizontalPadding * 2);
        final availableTextHeight =
            math.max(22.0, maxCardHeight - textTopPadding - textBottomPadding);

        const double lineHeight = 1.15;
        const double minFontSize = 10.5;
        final int minLinesClamp = availableTextHeight >= 26.0 ? 2 : 1;
        final maxLines = (availableTextHeight / (minFontSize * lineHeight))
            .floor()
            .clamp(minLinesClamp, 4);
        final textStyleBase = TextStyle(
          fontWeight: FontWeight.w800,
          color: isAvailable ? colors.textPrimary : colors.textMuted,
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

        Widget buildUnavailablePill() => Container(
              constraints: BoxConstraints(maxWidth: labelMaxWidth),
              padding: EdgeInsets.symmetric(
                horizontal: dense ? 8 : 10,
                vertical: dense ? 2.5 : 3.5,
              ),
              decoration: BoxDecoration(
                color: colors.danger.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                unavailableLabel,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppThemeColors.readableOn(colors.danger),
                  fontSize: dense ? 9.5 : 10.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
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
                    : innerBg.withValues(alpha: isDark ? 0.48 : 0.62),
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color: isAvailable
                      ? glassBorder
                      : colors.danger.withValues(alpha: isDark ? 0.35 : 0.28),
                ),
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
                  if (showBottomUnavailablePill)
                    Positioned(
                      bottom: bottomChinExtra + (dense ? 4.0 : 5.0),
                      left: 6,
                      right: 6,
                      child: Center(child: buildUnavailablePill()),
                    )
                  else if (!isAvailable)
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                          color: colors.surface.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(radius),
                        ),
                        child: Center(child: buildUnavailablePill()),
                      ),
                    ),
                  if (sortOrder != null)
                    Positioned(
                      top: dense ? 4 : 5,
                      left: dense ? 5 : 6,
                      child: Container(
                        constraints:
                            BoxConstraints(maxWidth: dense ? 40 : 48),
                        padding: EdgeInsets.symmetric(
                          horizontal: dense ? 5 : 6,
                          vertical: dense ? 1.5 : 2,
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
      fontSize = dense ? 17.5 : 20.5;
    } else if (len <= 20) {
      fontSize = dense ? 15.0 : 18.0;
    } else if (len <= 32) {
      fontSize = dense ? 13.5 : 15.5;
    } else {
      fontSize = dense ? 12.0 : 14.0;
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
    final wordPainter = TextPainter(
      textDirection: direction,
      textScaler: scaler,
      maxLines: 1,
    );
    final words = safeText
        .split(RegExp(r'[\s/\-]+'))
        .where((w) => w.isNotEmpty)
        .toList();

    bool longestWordFits(double candidateSize) {
      for (final word in words) {
        wordPainter.text = TextSpan(
          text: word,
          style: baseStyle.copyWith(fontSize: candidateSize),
        );
        wordPainter.layout(maxWidth: maxWidth);
        if (wordPainter.didExceedMaxLines) {
          return false;
        }
      }
      return true;
    }

    const double minFontSize = 10.5;
    final bool canKeepWordsIntact = longestWordFits(minFontSize);
    var resolvedFontSize = minFontSize;
    while (fontSize > minFontSize) {
      painter.text = TextSpan(
        text: safeText,
        style: baseStyle.copyWith(fontSize: fontSize),
      );
      painter.layout(maxWidth: maxWidth);
      final wordsIntact = !canKeepWordsIntact || longestWordFits(fontSize);
      if (wordsIntact &&
          !painter.didExceedMaxLines &&
          painter.height <= maxHeight + 0.5) {
        resolvedFontSize = fontSize;
        break;
      }
      fontSize = math.max(minFontSize, fontSize - 0.75);
      if (fontSize == minFontSize) break;
    }
    painter.dispose();
    wordPainter.dispose();
    return resolvedFontSize;
  }
}
