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

  const LargeKpiMetric({
    required this.label,
    required this.value,
    required this.trend,
    required this.icon,
    required this.color,
    required this.progress,
    this.onTap,
    this.tooltip,
  });
}

class LargeKpiGrid extends StatelessWidget {
  final List<LargeKpiMetric> metrics;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;
  final Color appTextVariant;
  final Color appText;

  const LargeKpiGrid({
    super.key,
    required this.metrics,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
    required this.appTextVariant,
    required this.appText,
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
        final compact = maxWidth < 1120;
        final spacing = compact ? 10.0 : 16.0;
        final columns = _columnCount(maxWidth, metrics.length);
        final itemWidth = (maxWidth - spacing * (columns - 1)) / columns;

        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: metrics
              .map(
                (metric) => SizedBox(
                  width: itemWidth,
                  child: LargeKpiCard(
                    metric: metric,
                    compact: compact,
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
    if (count <= 4) {
      if (width >= 1200) return count;
      if (width >= 800) return (count >= 3 ? 3 : 2);
      if (width >= 500) return 2;
      return 1;
    }
    if (width >= 1700) return 5;
    if (width >= 1300) return 4;
    if (width >= 960) return 3;
    if (width >= 600) return 2;
    return 1;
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
        ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
        : const EdgeInsets.symmetric(horizontal: 24, vertical: 20);
    final cardRadius = compact ? 18.0 : 24.0;
    final iconBox = compact ? 30.0 : 40.0;
    final iconSize = compact ? 16.0 : 20.0;
    final badgeVertical = compact ? 3.0 : 5.0;
    final badgeHorizontal = compact ? 7.0 : 10.0;
    final labelSize = compact ? 9.0 : 10.0;
    final valueSize = compact ? 20.0 : 28.0;
    final trendSize = compact ? 10.0 : 11.0;
    final cardHeight = compact ? 154.0 : 180.0;
    final progress = metric.progress.clamp(0.0, 1.0).toDouble();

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
            child: Container(
              padding: cardPadding,
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(cardRadius),
                border: Border.all(color: glassBorder),
                boxShadow: premiumShadow,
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
                              SizedBox(width: compact ? 4 : 6),
                              Flexible(
                                child: Text(
                                  metric.trend,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: metric.color,
                                    fontSize: trendSize,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: compact ? 8 : 16),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        metric.label.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: appTextVariant.withValues(alpha: 0.7),
                          fontSize: labelSize,
                          fontWeight: FontWeight.w800,
                          letterSpacing: compact ? 0.6 : 1.2,
                        ),
                      ),
                      SizedBox(height: compact ? 4 : 6),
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
                  SizedBox(height: compact ? 8 : 20),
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
