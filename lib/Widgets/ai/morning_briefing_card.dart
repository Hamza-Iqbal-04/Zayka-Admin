import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/ai/ai_insights_service.dart';

class MorningBriefingCard extends StatefulWidget {
  final List<String> branchIds;
  
  const MorningBriefingCard({Key? key, required this.branchIds}) : super(key: key);

  @override
  _MorningBriefingCardState createState() => _MorningBriefingCardState();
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
    // Re-fetch if branch filter changed
    if (widget.branchIds.join(',') != oldWidget.branchIds.join(',')) {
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
        final lastUpdatedStr = _formatLastUpdated(aiService.briefingLastUpdated);

        final isDark = Theme.of(context).brightness == Brightness.dark;

        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isDark 
                  ? [const Color(0xFF1E1E1E), const Color(0xFF121212)]
                  : [Colors.deepPurple.shade900, Colors.deepPurple.shade600],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(16),
            border: isDark ? Border.all(color: Colors.white.withOpacity(0.08)) : null,
            boxShadow: [
              BoxShadow(
                color: isDark ? Colors.black.withOpacity(0.5) : Colors.deepPurple.withOpacity(0.3),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.wb_sunny, color: Colors.orangeAccent, size: 24),
                      const SizedBox(width: 8),
                      Text(
                        'Daily Briefing',
                        style: GoogleFonts.poppins(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      if (lastUpdatedStr.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          margin: const EdgeInsets.only(right: 8),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.access_time_rounded, size: 11, color: Colors.white70),
                              const SizedBox(width: 4),
                              Text(
                                lastUpdatedStr,
                                style: GoogleFonts.poppins(
                                  color: Colors.white70,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Text(
                        'Powered by Gemini',
                        style: GoogleFonts.poppins(
                          color: Colors.white70,
                          fontSize: 10,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: lastUpdatedStr.isNotEmpty
                            ? 'Last updated $lastUpdatedStr'
                            : 'Refresh insights',
                        child: InkWell(
                          onTap: () {
                            aiService.forceRefreshBriefing(widget.branchIds);
                          },
                          child: Icon(
                            Icons.refresh,
                            color: Colors.white.withOpacity(0.8),
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              if (aiService.isThrottled || (aiService.isFromCache && aiService.briefingText != null))
                Padding(
                  padding: const EdgeInsets.only(top: 8.0),
                  child: Row(
                    children: [
                      Icon(Icons.warning_amber_rounded, color: Colors.orange.shade300, size: 14),
                      const SizedBox(width: 4),
                      Text(
                        aiService.isThrottled ? 'Budget Exceeded (Showing Cached)' : 'Cached Insight',
                        style: TextStyle(color: Colors.orange.shade300, fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              if (aiService.isBriefingLoading)
                _buildShimmer()
              else if (aiService.briefingText != null)
                Text(
                  aiService.briefingText!,
                  style: GoogleFonts.inter(
                    color: Colors.white.withOpacity(0.95),
                    fontSize: 14,
                    height: 1.5,
                  ),
                )
              else if (aiService.briefingError != null)
                 Text(
                   aiService.briefingError!,
                   style: const TextStyle(color: Colors.redAccent),
                 )
              else
                const Text(
                  "Preparing your briefing...",
                  style: TextStyle(color: Colors.white70),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildShimmer() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _shimmerLine(width: double.infinity),
        const SizedBox(height: 8),
        _shimmerLine(width: 200),
        const SizedBox(height: 16),
        _shimmerLine(width: double.infinity),
        const SizedBox(height: 8),
        _shimmerLine(width: 150),
      ],
    );
  }

  Widget _shimmerLine({required double width}) {
    return Container(
      width: width,
      height: 12,
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.2),
        borderRadius: BorderRadius.circular(6),
      ),
    );
  }
}
