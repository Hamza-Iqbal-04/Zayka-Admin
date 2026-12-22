import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/ai/ai_insights_service.dart';
import '../../theme/app_theme_tokens.dart';

class MorningBriefingCard extends StatefulWidget {
  final List<String> branchIds;
  final EdgeInsets? margin;

  const MorningBriefingCard({
    super.key,
    required this.branchIds,
    this.margin,
  });

  @override
  State<MorningBriefingCard> createState() => _MorningBriefingCardState();
}

class _MorningBriefingCardState extends State<MorningBriefingCard> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.branchIds.isNotEmpty) {
        Provider.of<AIInsightsService>(context, listen: false)
            .fetchUnifiedDailyInsights(widget.branchIds);
      }
    });
  }

  @override
  void didUpdateWidget(covariant MorningBriefingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final newKey = (widget.branchIds.toSet().toList()..sort()).join(',');
    final oldKey = (oldWidget.branchIds.toSet().toList()..sort()).join(',');
    // Re-fetch if branch filter changed
    if (newKey != oldKey) {
      if (widget.branchIds.isNotEmpty) {
        Provider.of<AIInsightsService>(context, listen: false)
            .fetchUnifiedDailyInsights(widget.branchIds);
      }
    }
  }

  String _formatLastUpdated(DateTime? lastUpdated) {
    if (lastUpdated == null) return '';
    final diff = DateTime.now().difference(lastUpdated);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.branchIds.isEmpty) return const SizedBox.shrink();

    return Consumer<AIInsightsService>(
      builder: (context, aiService, child) {
        final lastUpdatedStr =
            _formatLastUpdated(aiService.briefingLastUpdated);
        final theme = Theme.of(context);
        final colors = context.appColors;
        final primary = theme.colorScheme.primary;
        final isLightPrimary =
            ThemeData.estimateBrightnessForColor(primary) == Brightness.light;
        final foreground =
            isLightPrimary ? const Color(0xFF0F172A) : Colors.white;
        final foregroundMuted = foreground.withValues(alpha: 0.72);
        final foregroundSubtle = foreground.withValues(alpha: isLightPrimary ? 0.10 : 0.16);

        return Container(
          margin: widget.margin ??
              const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: primary,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: foreground.withValues(alpha: 0.20),
            ),
            boxShadow: colors.panelShadow(blur: 18, y: 8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    Icons.wb_sunny_rounded,
                    color: foreground,
                    size: 24,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Daily Briefing',
                    style: GoogleFonts.poppins(
                      color: foreground,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (lastUpdatedStr.isNotEmpty)
                    Text(
                      lastUpdatedStr,
                      style: GoogleFonts.poppins(
                        color: foregroundMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  if (lastUpdatedStr.isNotEmpty) const SizedBox(width: 6),
                  Tooltip(
                    message: lastUpdatedStr.isNotEmpty
                        ? 'Last updated $lastUpdatedStr'
                        : 'Refresh insights',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () {
                        aiService.forceRefreshBriefing(widget.branchIds);
                      },
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: foregroundSubtle,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.refresh,
                          color: foreground,
                          size: 14,
                        ),
                      ),
                    ),
                  ),
                  const Spacer(),
                  _buildGeminiBadge(foreground),
                ],
              ),
              if (aiService.isThrottled ||
                  (aiService.isFromCache &&
                      aiService.briefingText != null))
                Padding(
                  padding: const EdgeInsets.only(top: 8.0),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: foreground,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        aiService.isThrottled
                            ? 'Budget Exceeded (Showing Cached)'
                            : 'Cached Insight',
                        style: TextStyle(
                          color: foreground,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              if (aiService.isBriefingLoading)
                _buildShimmer(foreground)
              else if (aiService.briefingText != null)
                Text(
                  aiService.briefingText!,
                  style: GoogleFonts.inter(
                    color: foreground,
                    fontSize: 14.5,
                    height: 1.55,
                    letterSpacing: 0.1,
                  ),
                )
              else if (aiService.briefingError != null)
                Text(
                  aiService.briefingError!,
                  style: TextStyle(color: foreground),
                )
              else
                Text(
                  "Preparing your briefing...",
                  style: TextStyle(color: foregroundMuted),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildGeminiBadge(Color foreground) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: foreground.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: foreground.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.auto_awesome_rounded,
            size: 13,
            color: foreground,
          ),
          const SizedBox(width: 5),
          Text(
            'Powered by Gemini',
            style: GoogleFonts.poppins(
              color: foreground,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShimmer(Color foreground) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _shimmerLine(context, foreground: foreground, width: double.infinity),
        const SizedBox(height: 8),
        _shimmerLine(context, foreground: foreground, width: 200),
        const SizedBox(height: 16),
        _shimmerLine(context, foreground: foreground, width: double.infinity),
        const SizedBox(height: 8),
        _shimmerLine(context, foreground: foreground, width: 150),
      ],
    );
  }

  Widget _shimmerLine(
    BuildContext context, {
    required Color foreground,
    required double width,
  }) {
    return Container(
      width: width,
      height: 12,
      decoration: BoxDecoration(
        color: foreground.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(6),
      ),
    );
  }
}
