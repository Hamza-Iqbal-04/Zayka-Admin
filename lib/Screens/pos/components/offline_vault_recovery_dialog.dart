import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../constants.dart';
import '../../../services/pos/offline_pos_storage_queue.dart';
import '../../../services/pos/pos_deduplication_service.dart';
import '../../../services/pos/pos_firestore_mutation_service.dart';
import '../../../services/pos/pos_service.dart';

/// Modal dialog for reviewing, recovering, and deduplicating offline orders saved to disk vault
class OfflineVaultRecoveryDialog extends StatefulWidget {
  final String branchId;
  final String cashierName;
  final String cashierId;
  final String? userEmail;
  final String userRole;
  final VoidCallback? onOrdersChanged;

  const OfflineVaultRecoveryDialog({
    Key? key,
    required this.branchId,
    required this.cashierName,
    required this.cashierId,
    this.userEmail,
    this.userRole = 'staff',
    this.onOrdersChanged,
  }) : super(key: key);

  static Future<void> show(
    BuildContext context, {
    required String branchId,
    required String cashierName,
    required String cashierId,
    String? userEmail,
    String userRole = 'staff',
    VoidCallback? onOrdersChanged,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => OfflineVaultRecoveryDialog(
        branchId: branchId,
        cashierName: cashierName,
        cashierId: cashierId,
        userEmail: userEmail,
        userRole: userRole,
        onOrdersChanged: onOrdersChanged,
      ),
    );
  }

  @override
  State<OfflineVaultRecoveryDialog> createState() =>
      _OfflineVaultRecoveryDialogState();
}

class _OfflineVaultRecoveryDialogState
    extends State<OfflineVaultRecoveryDialog> {
  bool _isLoading = true;
  List<PosCollisionCheckResult> _checkedOrders = [];
  String? _processingVaultId;
  bool _isBatchProcessing = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _loadVaultOrders();
  }

  Future<void> _loadVaultOrders() async {
    setState(() {
      _isLoading = true;
      _statusMessage = null;
    });

    try {
      final results = await PosDeduplicationService.instance.checkAllPending(
        branchId: widget.branchId,
      );

      if (mounted) {
        setState(() {
          _checkedOrders = results;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusMessage = 'Failed to analyze vault orders: $e';
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _discardOrder(QueuedOfflineOrder order) async {
    setState(() => _processingVaultId = order.localVaultId);
    try {
      await PosDeduplicationService.instance.discardDuplicate(order);
      widget.onOrdersChanged?.call();
      await _loadVaultOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: const Text('Could not discard order. Please try again.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _processingVaultId = null);
      }
    }
  }

  Future<void> _forcePushOrder(
    QueuedOfflineOrder order, {
    bool markForce = true,
    bool reloadAfter = true,
  }) async {
    setState(() => _processingVaultId = order.localVaultId);
    try {
      final actor = PosMutationActor(
        id: widget.cashierId,
        name: widget.cashierName,
        uid: widget.cashierId,
        email: widget.userEmail ?? '',
        role: widget.userRole,
        branchIds: [widget.branchId],
      );

      await PosDeduplicationService.instance.forcePushOrder(
        order: order,
        actor: actor,
        markForcePushed: markForce,
      );

      widget.onOrdersChanged?.call();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text('✅ Order successfully submitted to kitchen and cloud!'),
          ),
        );
      }
      if (reloadAfter && mounted) {
        await _loadVaultOrders();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFFEF4444),
            content: Text('Failed to submit order: ${PosService.displayError(e)}'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _processingVaultId = null);
      }
    }
  }

  Future<void> _discardAllDuplicates() async {
    if (_isBatchProcessing || _processingVaultId != null) return;
    final duplicates = _checkedOrders
        .where(
            (c) => c.collisionType == PosCollisionType.duplicateOnAnotherDevice)
        .toList();
    if (duplicates.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Discard All Duplicates?'),
        content: Text(
          'This will permanently remove ${duplicates.length} duplicate offline order(s) that already exist on the server. Continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Discard Duplicates'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isBatchProcessing = true);
    try {
      for (final item in duplicates) {
        if (!mounted) break;
        await PosDeduplicationService.instance.discardDuplicate(item.queuedOrder);
      }
      widget.onOrdersChanged?.call();
      if (mounted) await _loadVaultOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: const Text('Could not discard duplicate orders. Please try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _isBatchProcessing = false);
    }
  }

  Future<void> _syncAllValidOrders() async {
    if (_isBatchProcessing || _processingVaultId != null) return;
    setState(() => _isBatchProcessing = true);
    try {
      final valid = _checkedOrders
          .where(
              (c) => c.collisionType != PosCollisionType.duplicateOnAnotherDevice)
          .toList();

      for (final item in valid) {
        if (!mounted) break;
        await _forcePushOrder(
          item.queuedOrder,
          markForce: false,
          reloadAfter: false,
        );
      }
      if (mounted) await _loadVaultOrders();
    } finally {
      if (mounted) setState(() => _isBatchProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 12,
      backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 720),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(isDark),
            if (_statusMessage != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                color: Colors.amber.withOpacity(0.15),
                child: Row(
                  children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.amber),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _statusMessage!,
                        style: const TextStyle(fontSize: 13, color: Colors.amber),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: _isLoading
                  ? const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 16),
                          Text('Checking vault and verifying server duplicates...'),
                        ],
                      ),
                    )
                  : _checkedOrders.isEmpty
                      ? _buildEmptyState(isDark)
                      : _buildOrderList(isDark),
            ),
            _buildFooter(isDark),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        border: Border(
          bottom: BorderSide(
            color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFFE53935).withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.storage_rounded,
              color: Color(0xFFE53935),
              size: 24,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Offline Order Vault & Recovery',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  'Crash-proof persistent orders saved on this computer\'s local hard drive',
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('offline_vault_refresh_btn'),
            icon: const Icon(Icons.refresh),
            tooltip: 'Re-scan Vault',
            onPressed: (_isLoading ||
                    _isBatchProcessing ||
                    _processingVaultId != null)
                ? null
                : _loadVaultOrders,
          ),
          IconButton(
            key: const Key('offline_vault_close_btn'),
            icon: const Icon(Icons.close),
            onPressed: (_isBatchProcessing || _processingVaultId != null)
                ? null
                : () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(bool isDark) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF10B981).withOpacity(0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.check_circle_rounded,
                color: Color(0xFF10B981),
                size: 48,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Vault Clean & Synchronized',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'There are no unsaved or colliding offline orders in disk storage.\nAll tickets are safely processed on the cloud.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOrderList(bool isDark) {
    return ListView.separated(
      padding: const EdgeInsets.all(20),
      itemCount: _checkedOrders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 14),
      itemBuilder: (context, index) {
        final check = _checkedOrders[index];
        return _buildOrderCard(check, isDark);
      },
    );
  }

  Widget _buildOrderCard(PosCollisionCheckResult check, bool isDark) {
    final queued = check.queuedOrder;
    final isProcessing = _processingVaultId == queued.localVaultId;
    final timeStr = DateFormat('hh:mm a, dd MMM').format(queued.createdAt);
    final items = (queued.orderPayload['items'] as List?) ?? [];

    Color borderColor;
    Color badgeColor;
    IconData badgeIcon;
    String badgeText;

    switch (check.collisionType) {
      case PosCollisionType.duplicateOnAnotherDevice:
        borderColor = const Color(0xFFEF4444);
        badgeColor = const Color(0xFFEF4444);
        badgeIcon = Icons.warning_rounded;
        badgeText = 'DUPLICATE ON ANOTHER DEVICE';
        break;
      case PosCollisionType.tableConflict:
        borderColor = const Color(0xFFF59E0B);
        badgeColor = const Color(0xFFF59E0B);
        badgeIcon = Icons.table_bar_rounded;
        badgeText = 'TABLE OCCUPIED IN CLOUD';
        break;
      case PosCollisionType.staleRebootReview:
        borderColor = const Color(0xFF3B82F6);
        badgeColor = const Color(0xFF3B82F6);
        badgeIcon = Icons.history_rounded;
        badgeText = 'COLD REBOOT REVIEW';
        break;
      case PosCollisionType.alreadyUploaded:
        borderColor = const Color(0xFF10B981);
        badgeColor = const Color(0xFF10B981);
        badgeIcon = Icons.cloud_done_rounded;
        badgeText = 'ALREADY UPLOADED';
        break;
      case PosCollisionType.none:
        borderColor = const Color(0xFF10B981);
        badgeColor = const Color(0xFF10B981);
        badgeIcon = Icons.check_circle_outline_rounded;
        badgeText = 'READY TO SYNC';
        break;
    }

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor.withOpacity(0.5), width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Banner bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: badgeColor.withOpacity(0.12),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
            ),
            child: Row(
              children: [
                Icon(badgeIcon, size: 16, color: badgeColor),
                const SizedBox(width: 8),
                Text(
                  badgeText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: badgeColor,
                    letterSpacing: 0.5,
                  ),
                ),
                const Spacer(),
                Text(
                  'Saved: $timeStr',
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          queued.orderType.toUpperCase(),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (queued.tableName != null || queued.tableId != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF334155)
                                  : const Color(0xFFE2E8F0),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'Table: ${queued.tableName ?? queued.tableId}',
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                      ],
                    ),
                    Text(
                      '${queued.totalAmount.toStringAsFixed(2)} ${AppConstants.currencySymbol.trim()}',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFE53935),
                      ),
                    ),
                  ],
                ),
                if (queued.customerName != null || queued.customerPhone != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Customer: ${queued.customerName ?? 'Guest'} • ${queued.customerPhone ?? ''}',
                    style: TextStyle(
                      fontSize: 12,
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFF64748B),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                // Items preview
                Text(
                  items.map((i) {
                    final name = i['name'] ?? i['title'] ?? 'Item';
                    final qty = i['quantity'] ?? i['qty'] ?? 1;
                    return '$qty× $name';
                  }).join(', '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark
                        ? const Color(0xFFCBD5E1)
                        : const Color(0xFF334155),
                  ),
                ),
                const SizedBox(height: 12),
                // Explanation message
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: borderColor.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline, size: 14, color: borderColor),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          check.message,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: borderColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                // Action Buttons
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (isProcessing) ...[
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      const Text('Processing...'),
                    ] else ...[
                      // Discard Button
                      OutlinedButton.icon(
                        key: Key('discard_vault_btn_${queued.localVaultId}'),
                        icon: const Icon(Icons.delete_outline, size: 16),
                        label: Text(
                          check.isDuplicate
                              ? 'Discard Duplicate'
                              : 'Discard Order',
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFEF4444),
                          side: const BorderSide(color: Color(0xFFEF4444)),
                        ),
                        onPressed: (_isBatchProcessing ||
                                _processingVaultId != null)
                            ? null
                            : () => _discardOrder(queued),
                      ),
                      const SizedBox(width: 10),
                      // Force Push / Submit Button
                      ElevatedButton.icon(
                        key: Key('sync_vault_btn_${queued.localVaultId}'),
                        icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                        label: Text(
                          check.isDuplicate
                              ? 'Push to Kitchen Anyway'
                              : 'Sync to Cloud',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: check.isDuplicate
                              ? Colors.grey[700]
                              : const Color(0xFF10B981),
                          foregroundColor: Colors.white,
                        ),
                        onPressed: (_isBatchProcessing ||
                                _processingVaultId != null)
                            ? null
                            : () => _forcePushOrder(
                                  queued,
                                  markForce: check.isDuplicate,
                                ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(bool isDark) {
    final duplicateCount = _checkedOrders
        .where((c) => c.collisionType == PosCollisionType.duplicateOnAnotherDevice)
        .length;
    final validCount = _checkedOrders
        .where((c) => c.collisionType != PosCollisionType.duplicateOnAnotherDevice)
        .length;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
        border: Border(
          top: BorderSide(
            color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
          ),
        ),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 10,
        children: [
          Text(
            '${_checkedOrders.length} order(s) stored in persistent vault',
            style: TextStyle(
              fontSize: 12,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
          ),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (duplicateCount > 0)
                ElevatedButton.icon(
                  key: const Key('discard_all_duplicates_btn'),
                  icon: const Icon(Icons.cleaning_services_rounded, size: 16),
                  label: Text('Discard All Duplicates ($duplicateCount)'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFEF4444),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (_isBatchProcessing || _processingVaultId != null)
                      ? null
                      : _discardAllDuplicates,
                ),
              if (validCount > 0)
                ElevatedButton.icon(
                  key: const Key('sync_all_valid_btn'),
                  icon: const Icon(Icons.cloud_upload_rounded, size: 16),
                  label: Text('Upload All Valid ($validCount)'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (_isBatchProcessing || _processingVaultId != null)
                      ? null
                      : _syncAllValidOrders,
                ),
              TextButton(
                key: const Key('close_vault_dialog_btn'),
                onPressed: (_isBatchProcessing || _processingVaultId != null)
                    ? null
                    : () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
