// lib/Screens/pos/components/KDSGridTile.dart
// Compact grid tile for KDS Grid View (Odoo Kitchen Display style)

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../../../../constants.dart';
import '../../../../../services/aggregators/aggregator_service.dart';
import 'kds_constants.dart';
import 'kds_utils.dart';

class KDSGridTile extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> orderDoc;
  final bool isDark;
  final bool isProcessing;
  final ValueChanged<String> onStatusUpdate;
  final VoidCallback onTap;

  const KDSGridTile({
    super.key,
    required this.orderDoc,
    required this.isDark,
    required this.isProcessing,
    required this.onStatusUpdate,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final data = orderDoc.data();
    final normalizedStatus = AppConstants.normalizeStatus(
      data['orderStatus']?.toString() ?? data['status']?.toString(),
    );
    final status = normalizedStatus.isEmpty
        ? AppConstants.statusPending
        : normalizedStatus;
    final items = KdsData.mapList(data['items'] ?? data['orderItems']);
    final activeItemsCount =
        items.where((it) => !KdsData.isItemCancelled(it)).length;
    final elapsed = KdsData.elapsedMinutes(data['timestamp']);

    final orderNum = OrderNumberHelper.getDisplayNumber(
      data,
      orderId: orderDoc.id,
    );
    final orderNumLabel =
        orderNum == OrderNumberHelper.loadingText || orderNum.startsWith('#')
            ? orderNum
            : '#$orderNum';
    final rawTableName = data['tableName']?.toString().trim() ?? '';
    final customerName = data['customerName']?.toString().trim().isNotEmpty == true
        ? data['customerName'].toString().trim()
        : 'Guest';
    final displayTitle = rawTableName.isNotEmpty ? rawTableName : customerName;
    final orderType =
        (data['Order_type'] ?? data['orderType'] ?? 'delivery').toString();
    final aggregatorCharge = AggregatorService.calculateOrderCharge(data);
    final addOnRound = KdsData.intValue(data['addOnRound']);
    final hasActiveAddOns = data['hasActiveAddOns'] == true;
    final orderNotes = data['notes']?.toString() ?? data['specialInstructions']?.toString() ?? '';
    final returnReason = data['returnReason']?.toString().trim() ?? '';

    final tileColor = KDSConfig.getGridTileColor(elapsed);
    final statusLabel = _statusLabel(status);
    final statusColor = _statusAccentColor(status);

    final statusLower = status.toLowerCase();
    final bool isCancelled = statusLower == 'cancelled' ||
        statusLower == 'canceled' ||
        statusLower == 'rejected' ||
        statusLower == 'voided' ||
        data['orderStatus']?.toString().toLowerCase() == 'cancelled';

    final hasPricingReview = !isCancelled &&
        (data['pricingIntegrityFailed'] == true ||
            data['requiresReview'] == true ||
            data['fraudFlag'] == true);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E2E) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: elapsed >= KDSConfig.lateMinutes
                ? Colors.red.withValues(alpha: 0.7)
                : (isDark ? const Color(0xFF333355) : Colors.grey.shade300),
            width: elapsed >= KDSConfig.lateMinutes ? 2 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.08),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ─── COLOR BAR (top) ────────────────────
            Container(
              height: 6,
              decoration: BoxDecoration(
                color: tileColor,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(9),
                  topRight: Radius.circular(9),
                ),
              ),
            ),

            // ─── TILE CONTENT ───────────────────────
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Order number + table
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            orderNumLabel,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: tileColor,
                            ),
                          ),
                        ),
                        // Add-on badge
                        if (hasActiveAddOns)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.orange.withValues(alpha: 0.15),
                              border: Border.all(
                                  color: Colors.orange.withValues(alpha: 0.5)),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'R$addOnRound',
                              style: const TextStyle(
                                color: Colors.orange,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        if (hasPricingReview)
                          Container(
                            margin: const EdgeInsets.only(left: 4),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.deepOrange.withValues(alpha: 0.15),
                              border: Border.all(
                                  color: Colors.deepOrange.withValues(alpha: 0.5)),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.warning_amber_rounded,
                                    size: 10, color: Colors.deepOrange),
                                SizedBox(width: 2),
                                Text(
                                  'REVIEW REQ',
                                  style: TextStyle(
                                    color: Colors.deepOrange,
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),

                    // Table / Customer
                    Text(
                      displayTitle,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white70 : Colors.black87,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),

                    const SizedBox(height: 2),

                    // Order type / Aggregator Badge
                    if (aggregatorCharge.isAggregator)
                      Container(
                        margin: const EdgeInsets.only(top: 2),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.purple.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: Colors.purple.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.hub_rounded, size: 10, color: Colors.purple),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                aggregatorCharge.displayName.toUpperCase(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.purple,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Text(
                        orderType.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: isDark ? Colors.white30 : Colors.grey,
                          fontWeight: FontWeight.w500,
                        ),
                      ),

                    if (orderNotes.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.notes, size: 12, color: Colors.amber[800]),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              orderNotes,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.amber[900],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (returnReason.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.replay_rounded, size: 12, color: Colors.red[600]),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              'Returned: $returnReason',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.red[700],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],

                    const Spacer(),

                    // Items count + timer row
                    Row(
                      children: [
                        Icon(
                          Icons.restaurant_menu,
                          size: 14,
                          color: isDark ? Colors.white30 : Colors.grey,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$activeItemsCount items',
                          style: TextStyle(
                            fontSize: 12,
                            color:
                                isDark ? Colors.white54 : Colors.grey.shade600,
                          ),
                        ),
                        const Spacer(),
                        // Timer badge
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: tileColor,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.timer_outlined,
                                  size: 11,
                                  color: Colors.white),
                              const SizedBox(width: 2),
                              Text(
                                '${elapsed}m',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // ─── STATUS / ACTION BAR ────────────────
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.03)
                    : Colors.grey.shade50,
                border: Border(
                  top: BorderSide(
                    color: isDark ? Colors.white10 : Colors.grey.shade200,
                  ),
                ),
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(9),
                  bottomRight: Radius.circular(9),
                ),
              ),
              child: Row(
                children: [
                  // Status label
                  Flexible(
                    child: Container(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        statusLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  // Quick action button
                  _buildQuickAction(context, status),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickAction(BuildContext context, String status) {
    String? nextStatus;
    IconData icon;
    Color color;

    if (status == AppConstants.statusPending ||
        status == AppConstants.statusNeedsAssignment) {
      nextStatus = AppConstants.statusPreparing;
      icon = Icons.play_arrow_rounded;
      color = const Color(0xFF2196F3);
    } else if (status == AppConstants.statusPreparing) {
      nextStatus = AppConstants.statusPrepared;
      icon = Icons.check_rounded;
      color = const Color(0xFF4CAF50);
    } else if (status == AppConstants.statusPrepared) {
      nextStatus = AppConstants.statusServed;
      icon = Icons.room_service_rounded;
      color = const Color(0xFF7C4DFF);
    } else {
      return const SizedBox.shrink();
    }

    return SizedBox(
      width: 28,
      height: 28,
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: isProcessing ? null : () => onStatusUpdate(nextStatus!),
          child: isProcessing
              ? const Padding(
                  padding: EdgeInsets.all(6),
                  child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2),
                )
              : Icon(icon,
                  color: Colors.white,
                  size: 18),
        ),
      ),
    );
  }

  String _statusLabel(String status) {
    if (status == AppConstants.statusPending ||
        status == AppConstants.statusNeedsAssignment) {
      return 'WAITING';
    }
    if (status == AppConstants.statusPreparing) return 'COOKING';
    if (status == AppConstants.statusPrepared) return 'READY';
    if (status == AppConstants.statusServed) return 'SERVED';
    return status.toUpperCase();
  }

  Color _statusAccentColor(String status) {
    if (status == AppConstants.statusPending ||
        status == AppConstants.statusNeedsAssignment) {
      return const Color(0xFF2196F3);
    }
    if (status == AppConstants.statusPreparing) return const Color(0xFFF57C00);
    if (status == AppConstants.statusPrepared) return const Color(0xFF4CAF50);
    if (status == AppConstants.statusServed) return const Color(0xFF7C4DFF);
    return Colors.grey;
  }
}
