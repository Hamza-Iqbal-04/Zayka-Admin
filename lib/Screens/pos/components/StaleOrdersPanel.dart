// lib/Screens/pos/components/StaleOrdersPanel.dart
// Premium bottom-sheet panel for reviewing and resolving stale orders

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../../constants.dart';
import '../../../main.dart';
import '../../../services/pos/pos_order_lifecycle.dart';
import '../../../services/pos/pos_service.dart';
import '../../../services/pos/stale_order_resolution_service.dart';
import '../../core/ConnectionUtils.dart';
import '../force_clear_pin_dialog.dart';

void showStaleOrdersPanel(
  BuildContext context, {
  required Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> activeOrdersStream,
  required List<QueryDocumentSnapshot<Map<String, dynamic>>> initialOrders,
  required List<String> branchIds,
}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.5),
    builder: (ctx) => StaleOrdersPanel(
      activeOrdersStream: activeOrdersStream,
      initialOrders: initialOrders,
      branchIds: branchIds,
    ),
  );
}

class StaleOrdersPanel extends StatefulWidget {
  final Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> activeOrdersStream;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> initialOrders;
  final List<String> branchIds;

  const StaleOrdersPanel({
    super.key,
    required this.activeOrdersStream,
    required this.initialOrders,
    required this.branchIds,
  });

  @override
  State<StaleOrdersPanel> createState() => _StaleOrdersPanelState();
}

class _StaleOrdersPanelState extends State<StaleOrdersPanel>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  Timer? _refreshTimer;
  bool _isProcessing = false;
  final Set<String> _localProcessingOrderIds = {};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _refreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _handleSingleResolve(
    BuildContext context, {
    required String orderId,
    required Map<String, dynamic> data,
    required String resolution,
    required String confirmTitle,
    required String confirmMessage,
  }) async {
    if (_localProcessingOrderIds.contains(orderId)) return;
    
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          confirmTitle,
          style: GoogleFonts.outfit(fontWeight: FontWeight.bold),
        ),
        content: Text(
          confirmMessage,
          style: GoogleFonts.inter(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.outfit(color: Colors.grey[600]),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: resolution == 'cancel' ? Colors.red : Colors.green,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Text(
              resolution == 'cancel' ? 'Force Cancel' : 'Mark Complete',
              style: GoogleFonts.outfit(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (!context.mounted) return;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final scaffoldMessenger = ScaffoldMessenger.of(context);

    setState(() => _localProcessingOrderIds.add(orderId));

    try {
      await posService.resolveStaleOrder(
        orderId: orderId,
        data: data,
        resolution: resolution,
        userScope: userScope,
        reason: 'Stale order resolved manually via manager dashboard',
      );

      scaffoldMessenger.showSnackBar(
        const SnackBar(
          content: Text('Order resolved successfully.'),
          backgroundColor: Colors.green,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } on OfflineOperationException catch (e) {
      if (context.mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Internet Required'),
            content: Text(e.message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              )
            ],
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Resolution Failed'),
            content: Text(e.toString()),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              )
            ],
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _localProcessingOrderIds.remove(orderId));
      }
    }
  }

  Future<void> _handleBulkResolve(
    BuildContext context, {
    required int unpaidCount,
    required int paidCount,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Bulk Resolve Dead Orders?',
          style: GoogleFonts.outfit(fontWeight: FontWeight.bold),
        ),
        content: Text(
          'This will resolve all dead orders (>24 hours inactive):\n\n'
          '• $unpaidCount unpaid orders will be Force Cancelled.\n'
          '• $paidCount paid orders will be Marked Complete.\n\n'
          'A full audit trail will be written to POS operations.',
          style: GoogleFonts.inter(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.outfit(color: Colors.grey[600]),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepPurple,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Text(
              'Bulk Resolve',
              style: GoogleFonts.outfit(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (!context.mounted) return;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();

    setState(() => _isProcessing = true);

    try {
      final result = await posService.bulkResolveStaleOrders(
        branchIds: widget.branchIds,
        userScope: userScope,
        minStaleHours: 24.0,
      );

      if (context.mounted) {
        final summaryText = 'Bulk resolution finished:\n\n'
            '• Cancelled: ${result.cancelledCount}\n'
            '• Completed: ${result.completedCount}';
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              'Bulk Resolve Success',
              style: GoogleFonts.outfit(fontWeight: FontWeight.bold),
            ),
            content: Text(
              summaryText +
                  (result.errors.isNotEmpty
                      ? '\n\nErrors encountered:\n${result.errors.join('\n')}'
                      : ''),
              style: GoogleFonts.inter(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              )
            ],
          ),
        );
      }
    } on OfflineOperationException catch (e) {
      if (context.mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Internet Required'),
            content: Text(e.message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              )
            ],
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Bulk Resolution Failed'),
            content: Text(e.toString()),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              )
            ],
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF1E1F22) : Colors.white;
    final userScope = context.watch<UserScopeService>();
    final isManager = PosService.canApproveCancellation(userScope);

    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      initialData: widget.initialOrders,
      // Defensive: ensure the stream is always a broadcast stream so the
      // StaleOrdersPanel can subscribe alongside the KDS StreamBuilder without
      // throwing "Bad state: Stream has already been listened to".
      stream: widget.activeOrdersStream.isBroadcast
          ? widget.activeOrdersStream
          : widget.activeOrdersStream.asBroadcastStream(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Text(
              'Error loading stale orders: ${snapshot.error}',
              style: const TextStyle(color: Colors.red),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        try {
          final activeDocs = snapshot.data!
              .where((d) => PosOrderLifecycle.isStaleOrder(
                  d.data(), threshold: const Duration(minutes: 30)))
              .toList();
            
        if (activeDocs.isEmpty) {
          // Bug 2 fix: render the full bottom-sheet frame even when there are
          // no stale orders so the sheet has proper chrome and size.
          return Container(
            height: MediaQuery.of(context).size.height * 0.4,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.3),
                  blurRadius: 16,
                  offset: const Offset(0, -4),
                ),
              ],
            ),
            child: Column(
              children: [
                Container(
                  margin: const EdgeInsets.only(top: 12, bottom: 8),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.check_circle_rounded,
                          color: Colors.green,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          'Stale Orders Dashboard',
                          style: GoogleFonts.outfit(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.grey[900],
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(
                          Icons.close,
                          color: isDark ? Colors.white54 : Colors.grey[600],
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                const Spacer(),
                Icon(Icons.check_circle_outline_rounded,
                    size: 56, color: Colors.green[300]),
                const SizedBox(height: 16),
                Text(
                  'No stale orders detected.',
                  style: GoogleFonts.outfit(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey[500],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'All active orders are within normal time limits.',
                  style: GoogleFonts.inter(color: Colors.grey[400], fontSize: 13),
                ),
                const Spacer(),
              ],
            ),
          );
        }

        final rawOrders = activeDocs.map((d) => d.data()).toList();
        final orderIds = activeDocs.map((d) => d.id).toList();

        // Group the orders
        final summary = StaleOrderResolutionService.getStaleOrderSummary(
          rawOrders,
          orderIds: orderIds,
        );

        // Find Dead orders details for bulk resolve
        final deadGroup = summary.groups.firstWhere(
          (g) => g.tier == StaleOrderResolutionService.tierDead,
        );
        final deadOrders = deadGroup.orders;
        final paidDeadCount = deadOrders.where((o) => PosOrderLifecycle.isPaymentCaptured(o)).length;
        final unpaidDeadCount = deadOrders.length - paidDeadCount;

    return Container(
      height: MediaQuery.of(context).size.height * 0.85,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 16,
            offset: const Offset(0, -4),
          )
        ],
      ),
      child: Column(
        children: [
          // Drag handle
          Container(
            margin: const EdgeInsets.only(top: 12, bottom: 8),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(2),
            ),
          ),

          // Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.warning_amber_rounded,
                    color: Colors.amber,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Stale Orders Dashboard',
                        style: GoogleFonts.outfit(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.grey[900],
                        ),
                      ),
                      Text(
                        '${summary.totalCount} active stale order(s) requiring resolution',
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: Colors.grey[500],
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(
                    Icons.close,
                    color: isDark ? Colors.white54 : Colors.grey[600],
                  ),
                )
              ],
            ),
          ),

          const Divider(),

          // Bulk action and info banner
          if (deadOrders.isNotEmpty)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.purple.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: Colors.purple.withValues(alpha: 0.2),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Dead Orders Detected',
                          style: GoogleFonts.outfit(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: Colors.purple[300] ?? Colors.purple,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${deadOrders.length} order(s) are inactive for >24 hours and can be auto-resolved.',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            color: Colors.grey[500],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  _isProcessing
                      ? const CircularProgressIndicator()
                      : ElevatedButton.icon(
                          onPressed: isManager
                              ? () => _handleBulkResolve(
                                    context,
                                    unpaidCount: unpaidDeadCount,
                                    paidCount: paidDeadCount,
                                  )
                              : null,
                          icon: const Icon(Icons.bolt, size: 16),
                          label: Text(
                            'Resolve All Dead',
                            style: GoogleFonts.outfit(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.deepPurple,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                ],
              ),
            ),

          // Tab Bar
          TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: isDark ? Colors.white : Colors.grey[900],
            unselectedLabelColor: Colors.grey[500],
            indicatorColor: const Color(0xFF8AB4F8),
            labelStyle: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 13),
            unselectedLabelStyle: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 13),
            tabs: [
              Tab(
                text: 'Dead (${deadOrders.length})',
              ),
              Tab(
                text: 'Critical (${summary.groups[1].orders.length})',
              ),
              Tab(
                text: 'Stale (${summary.groups[2].orders.length})',
              ),
              Tab(
                text: 'Warning (${summary.groups[3].orders.length})',
              ),
            ],
          ),

          // Tab View
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: summary.groups.map((group) {
                if (group.orders.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.check_circle_outline,
                          size: 48,
                          color: Colors.green.withValues(alpha: 0.4),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'No orders in this tier',
                          style: GoogleFonts.outfit(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: Colors.grey[500],
                          ),
                        ),
                      ],
                    ),
                  );
                }

                return ListView.builder(
                  padding: const EdgeInsets.all(20),
                  itemCount: group.orders.length,
                  itemBuilder: (context, idx) {
                    final order = group.orders[idx];
                    final orderId = group.orderIds[idx];
                    return _buildOrderCard(
                      context,
                      orderId: orderId,
                      data: order,
                      isManager: isManager,
                      tier: group.tier,
                    );
                  },
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
      } catch (e) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Colors.red, size: 48),
                const SizedBox(height: 16),
                Text(
                  'Failed to render stale orders.',
                  style: GoogleFonts.outfit(fontWeight: FontWeight.bold, color: Colors.red),
                ),
                const SizedBox(height: 8),
                Text(
                  e.toString(),
                  textAlign: TextAlign.center,
                  style: GoogleFonts.inter(color: Colors.grey[600]),
                ),
              ],
            ),
          ),
        );
      }
      },
    );
  }

  Future<void> _handleForceClearTable(
    BuildContext context, {
    required String tableId,
    required String tableName,
  }) async {
    // Bug 4 fix: show a user-visible error instead of silently returning
    // when branchIds is empty — the manager needs feedback to understand why
    // the action failed so they can resolve it from the floor plan.
    if (widget.branchIds.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Branch information is missing. Open the table from the Floor Plan to force clear it.',
            ),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 5),
          ),
        );
      }
      return;
    }
    final primaryBranchId = widget.branchIds.first;

    final pin = await showForceClearPinDialog(
      context,
      tableName: tableName.isNotEmpty ? tableName : 'Table $tableId',
      message:
          'This will close all stuck orders, QR sessions, and service requests on table $tableName. Use only when the table cannot be cleared normally.',
    );

    if (pin == null || pin.isEmpty) return;

    if (!context.mounted) return;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final scaffoldMessenger = ScaffoldMessenger.of(context);

    setState(() => _isProcessing = true);

    try {
      final result = await posService.forceClearTable(
        branchId: primaryBranchId,
        tableId: tableId,
        tableName: tableName,
        userScope: userScope,
        managerPin: pin,
        reason: 'Force cleared via Stale Orders Panel',
      );

      if (context.mounted) {
        scaffoldMessenger.showSnackBar(
          SnackBar(
            content: Text(
              'Table cleared successfully (${result.ordersClosed} order(s), ${result.qrSessionsClosed} QR session(s) closed).',
            ),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Force Clear Failed'),
            content: Text(e.toString()),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              )
            ],
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  Widget _buildOrderCard(
    BuildContext context, {
    required String orderId,
    required Map<String, dynamic> data,
    required bool isManager,
    required String tier,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? Colors.white.withValues(alpha: 0.04) : Colors.grey[50]!;
    final isPaid = PosOrderLifecycle.isPaymentCaptured(data);

    final elapsedMinutes = PosOrderLifecycle.staleElapsedMinutes(data);
    // Bug 7 fix: detect the sentinel value (9999) that means no timestamp
    // was found on the order — display "Unknown age" to avoid showing "0m ago"
    // which would be deeply misleading for an order that may be days old.
    final bool hasMissingTimestamp =
        elapsedMinutes >= PosOrderLifecycle.staleMissingTimestampMinutes;
    final String timeStr;
    if (hasMissingTimestamp) {
      timeStr = 'Unknown age';
    } else {
      final hours = (elapsedMinutes / 60).floor();
      final mins = elapsedMinutes % 60;
      timeStr = hours > 0 ? '${hours}h ${mins}m ago' : '${mins}m ago';
    }

    final orderType = PosOrderLifecycle.orderTypeFromData(data);
    final value = PosOrderLifecycle.totalAmountFromData(data);
    final itemsList = data['items'] as List?;
    final itemCount = itemsList?.length ?? 0;
    final stage = PosOrderLifecycle.stageFromData(data);

    final actionInfo = PosOrderLifecycle.kdsPrimaryAction(data);
    final nextStatus = actionInfo?['nextStatus'];
    final canAdvance = nextStatus != null && nextStatus.isNotEmpty;

    final tableId = data['tableId']?.toString().trim() ?? '';
    final tableName = data['tableName']?.toString().trim() ?? tableId;
    final isDineIn = orderType == AppConstants.orderTypeDineIn;

    // Get order title / short ID
    final docId = orderId.length > 5 ? orderId.substring(orderId.length - 5) : orderId;
    final orderNo = data['orderNo']?.toString() ?? data['Order_No']?.toString() ?? docId;

    // Tier badge color
    Color tierColor = Colors.grey;
    if (tier == StaleOrderResolutionService.tierDead) {
      tierColor = Colors.purple;
    } else if (tier == StaleOrderResolutionService.tierCritical) {
      tierColor = Colors.red;
    } else if (tier == StaleOrderResolutionService.tierStale) {
      tierColor = Colors.orange;
    } else if (tier == StaleOrderResolutionService.tierWarning) {
      tierColor = Colors.amber;
    }

    final isProcessing = _localProcessingOrderIds.contains(orderId);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? Colors.white.withValues(alpha: 0.06) : Colors.grey[200]!,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Order Type & Number
              Icon(
                isDineIn
                    ? Icons.restaurant_rounded
                    : Icons.takeout_dining_rounded,
                size: 18,
                color: isDark ? Colors.white70 : Colors.grey[700],
              ),
              const SizedBox(width: 8),
              Text(
                'Order #$orderNo',
                style: GoogleFonts.outfit(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                  color: isDark ? Colors.white : Colors.grey[900],
                ),
              ),
              if (isDineIn && tableName.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    tableName,
                    style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Colors.blue[400],
                    ),
                  ),
                ),
              ],
              const Spacer(),
              // Elapsed Inactivity time
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: tierColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  timeStr,
                  style: GoogleFonts.inter(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: tierColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Details row
          Row(
            children: [
              Text(
                '$itemCount items • ${AppConstants.currencySymbol}${value.toStringAsFixed(2)}',
                style: GoogleFonts.inter(
                  fontSize: 13,
                  color: Colors.grey[500],
                ),
              ),
              const SizedBox(width: 8),
              // Paid/Unpaid badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: isPaid ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  isPaid ? 'PAID' : 'UNPAID',
                  style: GoogleFonts.inter(
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    color: isPaid ? Colors.green[400] : Colors.red[400],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // Kitchen Stage badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  stage.toUpperCase(),
                  style: GoogleFonts.inter(
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white70 : Colors.grey[700],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Action row
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (!isManager) ...[
                Icon(Icons.lock_outline, size: 14, color: Colors.grey[500]),
                const SizedBox(width: 4),
                Text(
                  'Manager required',
                  style: GoogleFonts.inter(fontSize: 11, color: Colors.grey[500]),
                ),
                const Spacer(),
              ],
              if (isProcessing)
                const CircularProgressIndicator()
              else ...[
                // Advance status action if eligible
                if (canAdvance) ...[
                  Tooltip(
                    message: isManager ? 'Advance order stage' : 'Manager access required',
                    child: OutlinedButton.icon(
                      onPressed: isManager
                          ? () => _handleSingleResolve(
                                context,
                                orderId: orderId,
                                data: data,
                                resolution: 'advance',
                                confirmTitle: 'Advance Order Status?',
                                confirmMessage:
                                    'This will advance order #$orderNo to its next stage: "${actionInfo!['label']}".',
                              )
                          : null,
                      icon: const Icon(Icons.fast_forward_rounded, size: 14),
                      label: Text(
                        actionInfo!['label'] ?? 'Advance',
                        style: GoogleFonts.outfit(
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],

                // Force Clear Table button (for dine-in tables)
                if (isDineIn && tableId.isNotEmpty) ...[
                  Tooltip(
                    message: isManager ? 'Force clear table & close all stuck items' : 'Manager access required',
                    child: OutlinedButton.icon(
                      onPressed: isManager
                          ? () => _handleForceClearTable(
                                context,
                                tableId: tableId,
                                tableName: tableName,
                              )
                          : null,
                      icon: const Icon(Icons.cleaning_services_rounded, size: 14),
                      label: Text(
                        'Force Clear Table',
                        style: GoogleFonts.outfit(
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.orange,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        side: const BorderSide(color: Colors.orange),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],

                // Main resolution action button
                if (isPaid) ...[
                  // Paid stale order resolution
                  Tooltip(
                    message: isManager ? 'Mark paid order complete' : 'Manager access required',
                    child: ElevatedButton.icon(
                      onPressed: isManager
                          ? () => _handleSingleResolve(
                                context,
                                orderId: orderId,
                                data: data,
                                resolution: 'complete',
                                confirmTitle: 'Mark Order Complete?',
                                confirmMessage:
                                    'This paid order is stale. Marking it complete will set it to terminal status and clear the table.',
                              )
                          : null,
                      icon: const Icon(Icons.check_circle_outline, size: 14),
                      label: Text(
                        'Mark Complete',
                        style: GoogleFonts.outfit(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ] else ...[
                  // Unpaid stale order resolution
                  Tooltip(
                    message: isManager ? 'Force cancel unpaid stale order' : 'Manager access required',
                    child: ElevatedButton.icon(
                      onPressed: isManager
                          ? () => _handleSingleResolve(
                                context,
                                orderId: orderId,
                                data: data,
                                resolution: 'cancel',
                                confirmTitle: 'Force Cancel Order?',
                                confirmMessage:
                                    'This unpaid order is stale. Force cancelling will terminate the order and record an audit trail.',
                              )
                          : null,
                      icon: const Icon(Icons.cancel_outlined, size: 14),
                      label: Text(
                        'Force Cancel',
                        style: GoogleFonts.outfit(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ],
      ),
    );
  }
}
