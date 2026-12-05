import 'package:flutter/material.dart';

class LargeKpiMetric {
  final String label;
  final String value;
  final String trend;
  final IconData icon;
  final Color color;
  final double progress;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool isSelected;

  const LargeKpiMetric({
    required this.label,
    required this.value,
    required this.trend,
    required this.icon,
    required this.color,
    this.progress = 1.0,
    this.onTap,
    this.tooltip,
    this.isSelected = false,
  });
}

class LargeKpiGrid extends StatelessWidget {
  final List<LargeKpiMetric> metrics;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;
  final Color appTextVariant;
  final Color appText;
  final bool forceSingleLine;
  final int? maxColumns;

  const LargeKpiGrid({
    super.key,
    required this.metrics,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
    required this.appTextVariant,
    required this.appText,
    this.forceSingleLine = false,
    this.maxColumns,
  });

  @override
  Widget build(BuildContext context) {
    if (metrics.isEmpty) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final fallbackWidth = (MediaQuery.sizeOf(context).width - 64)
            .clamp(320.0, double.infinity)
            .toDouble();
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : fallbackWidth;
        final count = metrics.length;
        final columns = _columnCount(maxWidth, count);
        final spacing = 14.0;
        const minCardWidth = 195.0;

        if (forceSingleLine) {
          final totalSpacing = spacing * (count - 1);
          final fittingItemWidth = (maxWidth - totalSpacing) / count;
          final needsScroll = fittingItemWidth < minCardWidth;
          final itemWidth = needsScroll ? minCardWidth : fittingItemWidth;

          if (needsScroll) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              clipBehavior: Clip.none,
              child: Row(
                children: [
                  for (int i = 0; i < count; i++) ...[
                    if (i > 0) SizedBox(width: spacing),
                    SizedBox(
                      width: itemWidth,
                      child: LargeKpiCard(
                        metric: metrics[i],
                        compact: true,
                        cardBg: cardBg,
                        glassBorder: glassBorder,
                        premiumShadow: premiumShadow,
                        appTextVariant: appTextVariant,
                        appText: appText,
                      ),
                    ),
                  ],
                ],
              ),
            );
          } else {
            return Row(
              children: [
                for (int i = 0; i < count; i++) ...[
                  if (i > 0) SizedBox(width: spacing),
                  Expanded(
                    child: LargeKpiCard(
                      metric: metrics[i],
                      compact: itemWidth < 230,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                      appTextVariant: appTextVariant,
                      appText: appText,
                    ),
                  ),
                ],
              ],
            );
          }
        }

        final itemWidth = (maxWidth - spacing * (columns - 1)) / columns;
        final isCompact = itemWidth < 230;

        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: metrics
              .map(
                (metric) => SizedBox(
                  width: itemWidth,
                  child: LargeKpiCard(
                    metric: metric,
                    compact: isCompact,
                    cardBg: cardBg,
                    glassBorder: glassBorder,
                    premiumShadow: premiumShadow,
                    appTextVariant: appTextVariant,
                    appText: appText,
                  ),
                ),
              )
              .toList(),
        );
      },
    );
  }

  int _columnCount(double width, int count) {
    if (count <= 1) return 1;
    int cols;
    if (count <= 4) {
      if (width >= 1100) {
        cols = count;
      } else if (width >= 780) {
        cols = count == 4 ? 2 : (count >= 3 ? 3 : 2);
      } else if (width >= 500) {
        cols = 2;
      } else {
        cols = 1;
      }
    } else if (count == 5) {
      if (width >= 1180) {
        cols = 5;
      } else if (width >= 860) {
        cols = 3;
      } else if (width >= 560) {
        cols = 2;
      } else {
        cols = 1;
      }
    } else {
      // count > 5 (e.g. 6 to 9 metrics like on Attendance screen)
      if (width >= 1500) {
        cols = 5;
      } else if (width >= 1100) {
        cols = 4;
      } else if (width >= 780) {
        cols = 3;
      } else if (width >= 520) {
        cols = 2;
      } else {
        cols = 1;
      }
    }
    if (maxColumns != null && maxColumns! > 0) {
      cols = cols > maxColumns! ? maxColumns! : cols;
    }
    return cols;
  }
}

class LargeKpiCard extends StatelessWidget {
  final LargeKpiMetric metric;
  final bool compact;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;
  final Color appTextVariant;
  final Color appText;

  const LargeKpiCard({
    super.key,
    required this.metric,
    required this.compact,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
    required this.appTextVariant,
    required this.appText,
  });

  @override
  Widget build(BuildContext context) {
    final clickable = metric.onTap != null;
    final trendIcon = metric.trend.startsWith('+')
        ? Icons.trending_up
        : metric.trend.startsWith('-')
            ? Icons.trending_down
            : Icons.info_outline_rounded;
    final cardPadding = compact
        ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
        : const EdgeInsets.symmetric(horizontal: 18, vertical: 16);
    final cardRadius = compact ? 16.0 : 20.0;
    final iconBox = compact ? 32.0 : 38.0;
    final iconSize = compact ? 16.0 : 18.0;
    final badgeVertical = compact ? 3.0 : 4.0;
    final badgeHorizontal = compact ? 6.0 : 8.0;
    final labelSize = compact ? 9.5 : 10.5;
    final valueSize = compact ? 22.0 : 26.0;
    final trendSize = compact ? 9.5 : 10.5;
    final cardHeight = compact ? 150.0 : 164.0;
    final progress = metric.progress.clamp(0.0, 1.0).toDouble();

    final isSelected = metric.isSelected;
    final card = SizedBox(
      height: cardHeight,
      child: MouseRegion(
        cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(cardRadius),
          child: InkWell(
            onTap: metric.onTap,
            borderRadius: BorderRadius.circular(cardRadius),
            splashColor: metric.color.withValues(alpha: 0.08),
            highlightColor: metric.color.withValues(alpha: 0.04),
            hoverColor: metric.color.withValues(alpha: 0.04),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: cardPadding,
              decoration: BoxDecoration(
                color: isSelected
                    ? metric.color.withValues(alpha: 0.1)
                    : cardBg,
                borderRadius: BorderRadius.circular(cardRadius),
                border: Border.all(
                  color: isSelected
                      ? metric.color
                      : glassBorder,
                  width: isSelected ? 1.8 : 1.0,
                ),
                boxShadow: isSelected
                    ? [
                        ...premiumShadow,
                        BoxShadow(
                          color: metric.color.withValues(alpha: 0.25),
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ]
                    : premiumShadow,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        width: iconBox,
                        height: iconBox,
                        decoration: BoxDecoration(
                          color: metric.color.withValues(alpha: 0.12),
                          borderRadius:
                              BorderRadius.circular(compact ? 10 : 12),
                        ),
                        child: Icon(
                          metric.icon,
                          color: metric.color,
                          size: iconSize,
                        ),
                      ),
                      if (metric.trend.trim().isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Flexible(
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: badgeHorizontal,
                              vertical: badgeVertical,
                            ),
                            decoration: BoxDecoration(
                              color: metric.color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  trendIcon,
                                  color: metric.color,
                                  size: compact ? 11 : 12,
                                ),
                                SizedBox(width: compact ? 4 : 5),
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      metric.trend,
                                      maxLines: 1,
                                      style: TextStyle(
                                        color: metric.color,
                                        fontSize: trendSize,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 0.2,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  SizedBox(height: compact ? 6 : 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          metric.label.toUpperCase(),
                          maxLines: 1,
                          style: TextStyle(
                            color: appTextVariant.withValues(alpha: 0.7),
                            fontSize: labelSize,
                            fontWeight: FontWeight.w800,
                            letterSpacing: compact ? 0.4 : 0.8,
                          ),
                        ),
                      ),
                      SizedBox(height: compact ? 3 : 5),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          metric.value,
                          maxLines: 1,
                          style: TextStyle(
                            color: appText,
                            fontSize: valueSize,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: compact ? 6 : 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: progress,
                      backgroundColor: glassBorder.withValues(alpha: 0.5),
                      valueColor: AlwaysStoppedAnimation<Color>(metric.color),
                      minHeight: compact ? 3 : 4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final tooltip = metric.tooltip?.trim();
    if (tooltip == null || tooltip.isEmpty) return card;
    return Tooltip(message: tooltip, child: card);
  }
}
