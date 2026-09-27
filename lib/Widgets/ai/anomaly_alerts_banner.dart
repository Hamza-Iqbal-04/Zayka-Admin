import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/ai/ai_insights_service.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService

class AnomalyAlertsBanner extends StatefulWidget {
  final List<String>? branchIds;
  final EdgeInsets? margin;

  const AnomalyAlertsBanner({
    super.key,
    this.branchIds,
    this.margin,
  });

  @override
  State<AnomalyAlertsBanner> createState() => _AnomalyAlertsBannerState();
}

class _AnomalyAlertsBannerState extends State<AnomalyAlertsBanner> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchAnomalies();
    });
  }

  @override
  void didUpdateWidget(covariant AnomalyAlertsBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((widget.branchIds?.join(',') ?? '') !=
        (oldWidget.branchIds?.join(',') ?? '')) {
      _fetchAnomalies();
    }
  }

  void _fetchAnomalies() {
    if (!mounted) return;
    List<String> targetIds;
    if (widget.branchIds != null && widget.branchIds!.isNotEmpty) {
      targetIds = widget.branchIds!;
    } else {
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      targetIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    }
    if (targetIds.isNotEmpty) {
      Provider.of<AIInsightsService>(context, listen: false)
          .detectAnomalies(targetIds);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AIInsightsService>(
      builder: (context, aiService, child) {
        if (aiService.isAnomalyLoading) {
          return const SizedBox.shrink(); // Don't show anything while loading on dashboard
        }

        final alerts = aiService.anomalyAlerts.where((a) => !a.isResolved).toList();

        if (alerts.isEmpty && !aiService.isThrottled) {
          return const SizedBox.shrink();
        }

        return Container(
          margin: widget.margin ??
              const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (aiService.isThrottled || (aiService.isFromCache && alerts.isNotEmpty))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8.0, left: 4),
                  child: Row(
                    children: [
                      Icon(Icons.warning_amber_rounded, color: Colors.orange.shade700, size: 14),
                      const SizedBox(width: 4),
                      Text(
                        aiService.isThrottled ? 'Budget Exceeded (Showing Cached Alerts)' : 'Cached Alerts',
                        style: TextStyle(color: Colors.orange.shade800, fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ...alerts.map((alert) {
                final isDark = Theme.of(context).brightness == Brightness.dark;
                final isCritical = alert.severity == 'critical';
                final color = isCritical ? Colors.red : Colors.orange;
                
                final surfaceColor = isDark 
                    ? Colors.white.withOpacity(0.05) 
                    : color.shade50;
                final textColor = isDark 
                    ? Colors.white.withOpacity(0.9) 
                    : color.shade900;
                final subTextColor = isDark 
                    ? Colors.white.withOpacity(0.7) 
                    : color.shade800;

                return Card(
                  elevation: isDark ? 0 : 4,
                  margin: const EdgeInsets.symmetric(vertical: 6),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: isDark ? color.withOpacity(0.3) : color.shade200, 
                      width: 1.5
                    ),
                  ),
                  color: surfaceColor,
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        isCritical ? Icons.warning_rounded : Icons.info_outline, 
                        color: isDark ? color.withOpacity(0.8) : color.shade700, 
                        size: 28
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              alert.title,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: textColor,
                                fontSize: 16,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              alert.description,
                              style: TextStyle(color: subTextColor, fontSize: 13),
                            ),
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: isDark ? Colors.black26 : Colors.white,
                                borderRadius: BorderRadius.circular(8),
                                border: isDark ? Border.all(color: Colors.white10) : null,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.assistant, 
                                    color: isDark ? Colors.blue.shade300 : Colors.blue.shade600, 
                                    size: 16
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      "AI Suggestion: ${alert.suggestedAction}",
                                      style: TextStyle(
                                        color: isDark ? Colors.blue.shade100 : Colors.blue.shade900, 
                                        fontSize: 12, 
                                        fontWeight: FontWeight.w500
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: "Mark as resolved",
                        icon: Icon(
                          Icons.check_circle_outline, 
                          color: isDark ? Colors.white38 : color.shade400
                        ),
                        onPressed: () {
                          setState(() {
                            alert.isResolved = true;
                          });
                        },
                      )
                    ],
                  ),
                ),
              );
              }),
            ],
          ),
        );
      },
    );
  }
}
