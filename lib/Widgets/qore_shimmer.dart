import 'package:flutter/material.dart';

/// Shared zero-dependency shimmer & skeleton loading kit for QORE large screens.
///
/// Defers `AnimationController.repeat()` to `addPostFrameCallback` for
/// Safari/CanvasKit first-frame safety (matching `QoreLoadingScreen`).
class QoreShimmer extends StatefulWidget {
  final Widget child;
  final Duration period;

  const QoreShimmer({
    super.key,
    required this.child,
    this.period = const Duration(milliseconds: 1350),
  });

  @override
  State<QoreShimmer> createState() => _QoreShimmerState();
}

class _QoreShimmerState extends State<QoreShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.period);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _controller.repeat();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final baseColor =
        isDark ? const Color(0xFF2B2D31) : const Color(0xFFE9EDF3);
    final highlightColor =
        isDark ? const Color(0xFF3A3D44) : const Color(0xFFF6F8FB);

    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = _controller.value;
        final slide = -1.0 + (t * 3.0);
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) {
            return LinearGradient(
              begin: Alignment(slide - 1.0, 0),
              end: Alignment(slide + 1.0, 0),
              colors: [baseColor, highlightColor, baseColor],
              stops: const [0.15, 0.5, 0.85],
            ).createShader(bounds);
          },
          child: child,
        );
      },
    );
  }
}

/// Basic rounded skeleton placeholder block.
class QoreSkeletonBox extends StatelessWidget {
  final double? width;
  final double height;
  final double radius;
  final EdgeInsetsGeometry? margin;

  const QoreSkeletonBox({
    super.key,
    this.width,
    required this.height,
    this.radius = 10,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: width,
      height: height,
      margin: margin,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2B2D31) : const Color(0xFFE9EDF3),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// Subtle top progress indicator used during stale-while-revalidate reloads
/// so existing data stays visible while fresh results stream in.
class QoreTopLoadingBar extends StatelessWidget {
  final bool visible;
  final Color? color;

  const QoreTopLoadingBar({
    super.key,
    required this.visible,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox(height: 3);
    final accent = color ?? Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: 3,
      child: LinearProgressIndicator(
        minHeight: 3,
        color: accent,
        backgroundColor: accent.withValues(alpha: 0.14),
      ),
    );
  }
}

/// Skeleton grid for KPI stat cards (responsive 2 or 4 columns).
class QoreKpiGridSkeleton extends StatelessWidget {
  final int count;
  final double cardHeight;

  const QoreKpiGridSkeleton({
    super.key,
    this.count = 4,
    this.cardHeight = 108,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF202124) : Colors.white;
    final border = isDark ? const Color(0xFF3C4043) : const Color(0xFFE5E7EB);

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 900 ? 4 : 2;
        const spacing = 14.0;
        final cardWidth =
            ((constraints.maxWidth - spacing * (columns - 1)) / columns)
                .clamp(120.0, 600.0);
        final cardPad = cardHeight < 100 ? 12.0 : 18.0;
        final iconSize = cardHeight < 100 ? 24.0 : 30.0;
        final valueHeight = cardHeight < 100 ? 20.0 : 24.0;
        return QoreShimmer(
          child: Wrap(
            spacing: spacing,
            runSpacing: spacing,
            children: List.generate(
              count,
              (_) => Container(
                width: cardWidth,
                height: cardHeight,
                padding: EdgeInsets.all(cardPad),
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Flexible(
                          child: QoreSkeletonBox(width: 96, height: 11, radius: 6),
                        ),
                        const SizedBox(width: 8),
                        QoreSkeletonBox(
                          width: iconSize,
                          height: iconSize,
                          radius: 8,
                        ),
                      ],
                    ),
                    QoreSkeletonBox(width: 124, height: valueHeight, radius: 7),
                    if (cardHeight >= 100)
                      const QoreSkeletonBox(width: 80, height: 10, radius: 5),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Skeleton panel for line/bar/pie chart sections.
class QoreChartSkeleton extends StatelessWidget {
  final double height;

  const QoreChartSkeleton({
    super.key,
    this.height = 280,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF202124) : Colors.white;
    final border = isDark ? const Color(0xFF3C4043) : const Color(0xFFE5E7EB);

    return QoreShimmer(
      child: Container(
        height: height,
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const QoreSkeletonBox(width: 180, height: 16, radius: 6),
            const SizedBox(height: 8),
            const QoreSkeletonBox(width: 240, height: 11, radius: 5),
            const SizedBox(height: 22),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: const [
                  Flexible(child: QoreSkeletonBox(width: 28, height: 64, radius: 8)),
                  SizedBox(width: 10),
                  Flexible(child: QoreSkeletonBox(width: 28, height: 112, radius: 8)),
                  SizedBox(width: 10),
                  Flexible(child: QoreSkeletonBox(width: 28, height: 84, radius: 8)),
                  SizedBox(width: 10),
                  Flexible(child: QoreSkeletonBox(width: 28, height: 146, radius: 8)),
                  SizedBox(width: 10),
                  Flexible(child: QoreSkeletonBox(width: 28, height: 96, radius: 8)),
                  SizedBox(width: 10),
                  Flexible(child: QoreSkeletonBox(width: 28, height: 128, radius: 8)),
                  SizedBox(width: 10),
                  Flexible(child: QoreSkeletonBox(width: 28, height: 74, radius: 8)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Skeleton table placeholder for inventory/stocktake/audit/analytics tables.
class QoreTableSkeleton extends StatelessWidget {
  final int rows;
  final int columns;
  final EdgeInsetsGeometry padding;

  const QoreTableSkeleton({
    super.key,
    this.rows = 6,
    this.columns = 5,
    this.padding = const EdgeInsets.all(20),
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF202124) : Colors.white;
    final border = isDark ? const Color(0xFF3C4043) : const Color(0xFFE5E7EB);

    return QoreShimmer(
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: List.generate(
                columns,
                (i) => Expanded(
                  flex: i == 0 ? 2 : 1,
                  child: Padding(
                    padding: EdgeInsets.only(right: i == columns - 1 ? 0 : 12),
                    child: const QoreSkeletonBox(height: 14, radius: 6),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            for (int r = 0; r < rows; r++) ...[
              if (r > 0) Divider(height: 20, color: border),
              Row(
                children: List.generate(
                  columns,
                  (c) => Expanded(
                    flex: c == 0 ? 2 : 1,
                    child: Padding(
                      padding: EdgeInsets.only(right: c == columns - 1 ? 0 : 12),
                      child: QoreSkeletonBox(
                        height: c == 0 ? 15 : 12,
                        radius: 6,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Skeleton list cards for waste history, production batches, approvals, recipes.
class QoreListCardSkeleton extends StatelessWidget {
  final int count;
  final EdgeInsetsGeometry padding;

  const QoreListCardSkeleton({
    super.key,
    this.count = 5,
    this.padding = const EdgeInsets.all(20),
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF202124) : Colors.white;
    final border = isDark ? const Color(0xFF3C4043) : const Color(0xFFE5E7EB);

    return QoreShimmer(
      child: ListView.separated(
        padding: padding,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: count,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (_, __) => Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border),
          ),
          child: const Row(
            children: [
              QoreSkeletonBox(width: 44, height: 44, radius: 12),
              SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    QoreSkeletonBox(width: 180, height: 14, radius: 6),
                    SizedBox(height: 8),
                    QoreSkeletonBox(width: 120, height: 11, radius: 5),
                  ],
                ),
              ),
              SizedBox(width: 12),
              QoreSkeletonBox(width: 72, height: 24, radius: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full dashboard/analytics page skeleton combining KPI cards, chart, and table.
class QoreAnalyticsSkeleton extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  final bool showChart;
  final int tableRows;

  const QoreAnalyticsSkeleton({
    super.key,
    this.padding = const EdgeInsets.all(24),
    this.showChart = true,
    this.tableRows = 5,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const QoreKpiGridSkeleton(count: 4),
          const SizedBox(height: 20),
          if (showChart) ...[
            const QoreChartSkeleton(height: 260),
            const SizedBox(height: 20),
          ],
          QoreTableSkeleton(rows: tableRows),
        ],
      ),
    );
  }
}
