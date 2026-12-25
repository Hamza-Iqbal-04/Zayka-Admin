import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/ConnectionUtils.dart';
import '../../../constants.dart';
import '../../../services/pos/offline_pos_storage_queue.dart';
import '../../../services/pos/pos_deduplication_service.dart';
import '../../../services/pos/pos_firestore_mutation_service.dart';
import '../../../services/pos/pos_service.dart';

enum _VaultBannerTone { info, success, warning, error }

/// Modal dialog for reviewing, recovering, and deduplicating offline orders saved to disk vault
class OfflineVaultRecoveryDialog extends StatefulWidget {
  final String branchId;
  final List<String> branchIds;
  final String cashierName;
  final String cashierId;
  final String? userEmail;
  final String userRole;
  final bool isManager;
  final bool isSuperAdmin;
  final VoidCallback? onOrdersChanged;
  @visibleForTesting
  final Future<bool> Function()? connectivityChecker;
  @visibleForTesting
  final PosDeduplicationService? deduplicationService;

  const OfflineVaultRecoveryDialog({
    Key? key,
    required this.branchId,
    this.branchIds = const <String>[],
    required this.cashierName,
    required this.cashierId,
    this.userEmail,
    this.userRole = 'staff',
    this.isManager = false,
    this.isSuperAdmin = false,
    this.onOrdersChanged,
    this.connectivityChecker,
    this.deduplicationService,
  }) : super(key: key);

  static Future<void> show(
    BuildContext context, {
    required String branchId,
    List<String> branchIds = const <String>[],
    required String cashierName,
    required String cashierId,
    String? userEmail,
    String userRole = 'staff',
    bool isManager = false,
    bool isSuperAdmin = false,
    VoidCallback? onOrdersChanged,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => OfflineVaultRecoveryDialog(
        branchId: branchId,
        branchIds: branchIds,
        cashierName: cashierName,
        cashierId: cashierId,
        userEmail: userEmail,
        userRole: userRole,
        isManager: isManager,
        isSuperAdmin: isSuperAdmin,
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
  bool _isOnline = true;
  List<PosCollisionCheckResult> _checkedOrders = [];
  String? _processingVaultId;
  bool _isBatchProcessing = false;
  String? _bannerMessage;
  _VaultBannerTone _bannerTone = _VaultBannerTone.warning;

  PosDeduplicationService get _dedup =>
      widget.deduplicationService ?? PosDeduplicationService.instance;

  bool get _isBusy => _isBatchProcessing || _processingVaultId != null;

  @override
  void initState() {
    super.initState();
    _loadVaultOrders();
  }

  Future<bool> _checkOnline() async {
    try {
      final checker = widget.connectivityChecker;
      if (checker != null) return await checker();
      return await ConnectionUtils.hasInternetConnection();
    } catch (_) {
      return false;
    }
  }

  void _setBanner(String message, _VaultBannerTone tone) {
    if (!mounted) return;
    setState(() {
      _bannerMessage = message;
      _bannerTone = tone;
    });
  }

  PosMutationActor _buildActorForOrder(QueuedOfflineOrder order) {
    final mergedBranches = <String>{
      ...widget.branchIds.map((b) => b.trim()).where((b) => b.isNotEmpty),
      if (widget.branchId.trim().isNotEmpty) widget.branchId.trim(),
      if (order.branchId.trim().isNotEmpty) order.branchId.trim(),
    }.toList(growable: false);

    final roleLower = widget.userRole.trim().toLowerCase();
    final inferredSuper =
        widget.isSuperAdmin || roleLower.contains('superadmin') || roleLower == 'super_admin';
    final inferredManager = widget.isManager ||
        inferredSuper ||
        roleLower.contains('manager') ||
        roleLower.contains('admin');

    return PosMutationActor(
      id: widget.cashierId,
      name: widget.cashierName,
      uid: widget.cashierId,
      email: widget.userEmail ?? '',
      role: widget.userRole,
      branchIds: mergedBranches,
      isManager: inferredManager,
      isSuperAdmin: inferredSuper,
    );
  }

  Future<void> _loadVaultOrders({bool preserveBanner = false}) async {
    setState(() {
      _isLoading = true;
      if (!preserveBanner) _bannerMessage = null;
    });

    try {
      final online = await _checkOnline();
      final results = await _dedup.checkAllPending(
        branchId: widget.branchId.trim().isEmpty ? null : widget.branchId.trim(),
        assumeOnline: online,
      );

      if (mounted) {
        setState(() {
          _isOnline = online;
          _checkedOrders = results;
          _isLoading = false;
          if (!preserveBanner && !online && results.isNotEmpty) {
            _bannerMessage =
                'You are currently offline. You can review or discard duplicates now; reconnect to upload orders to the cloud.';
            _bannerTone = _VaultBannerTone.warning;
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _bannerMessage = 'Failed to analyze vault orders: ${PosService.displayError(e)}';
          _bannerTone = _VaultBannerTone.error;
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _discardOrder(QueuedOfflineOrder order) async {
    if (_isBusy) return;
    setState(() {
      _processingVaultId = order.localVaultId;
      _bannerMessage = null;
    });
    try {
      await _dedup.discardDuplicate(order);
      if (mounted) {
        setState(() {
          _checkedOrders = _checkedOrders
              .where((c) => c.queuedOrder.localVaultId != order.localVaultId)
              .toList(growable: false);
          _bannerMessage = 'Order removed from local vault.';
          _bannerTone = _VaultBannerTone.success;
        });
      }
      widget.onOrdersChanged?.call();
    } catch (e) {
      _setBanner(
        'Could not discard order: ${PosService.displayError(e)}',
        _VaultBannerTone.error,
      );
    } finally {
      if (mounted) {
        setState(() => _processingVaultId = null);
      }
    }
  }

  Future<bool> _forcePushOrder(
    QueuedOfflineOrder order, {
    bool markForce = true,
    bool showBanner = true,
  }) async {
    final online = await _checkOnline();
    if (!online) {
      if (mounted) {
        setState(() {
          _isOnline = false;
          _bannerMessage =
              'No internet connection. Reconnect before uploading orders to the cloud.';
          _bannerTone = _VaultBannerTone.warning;
        });
      }
      return false;
    }

    if (showBanner) {
      setState(() {
        _processingVaultId = order.localVaultId;
        _bannerMessage = null;
      });
    } else if (mounted) {
      setState(() => _processingVaultId = order.localVaultId);
    }

    try {
      final actor = _buildActorForOrder(order);
      await _dedup.forcePushOrder(
        order: order,
        actor: actor,
        markForcePushed: markForce,
      );

      if (mounted) {
        setState(() {
          _isOnline = true;
          _checkedOrders = _checkedOrders
              .where((c) => c.queuedOrder.localVaultId != order.localVaultId)
              .toList(growable: false);
          if (showBanner) {
            _bannerMessage = 'Order successfully submitted to kitchen and cloud!';
            _bannerTone = _VaultBannerTone.success;
          }
        });
      }
      widget.onOrdersChanged?.call();
      return true;
    } catch (e) {
      if (showBanner) {
        _setBanner(
          'Failed to submit order: ${PosService.displayError(e)}',
          _VaultBannerTone.error,
        );
      }
      return false;
    } finally {
      if (mounted) {
        setState(() => _processingVaultId = null);
      }
    }
  }

  Future<void> _discardAllDuplicates() async {
    if (_isBusy) return;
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

    setState(() {
      _isBatchProcessing = true;
      _bannerMessage = null;
    });
    final removedIds = <String>{};
    var failedCount = 0;
    try {
      for (final item in duplicates) {
        if (!mounted) break;
        try {
          await _dedup.discardDuplicate(item.queuedOrder);
          removedIds.add(item.queuedOrder.localVaultId);
        } catch (_) {
          failedCount++;
        }
      }
      if (mounted) {
        setState(() {
          _checkedOrders = _checkedOrders
              .where((c) => !removedIds.contains(c.queuedOrder.localVaultId))
              .toList(growable: false);
          _bannerMessage = failedCount == 0
              ? 'Discarded ${removedIds.length} duplicate order(s).'
              : 'Discarded ${removedIds.length} duplicate(s); $failedCount failed. Please retry.';
          _bannerTone = failedCount == 0
              ? _VaultBannerTone.success
              : _VaultBannerTone.warning;
        });
      }
      if (removedIds.isNotEmpty) {
        widget.onOrdersChanged?.call();
      }
    } finally {
      if (mounted) setState(() => _isBatchProcessing = false);
    }
  }

  Future<void> _syncAllValidOrders() async {
    if (_isBusy) return;
    final online = await _checkOnline();
    if (!online) {
      if (mounted) {
        setState(() {
          _isOnline = false;
          _bannerMessage =
              'No internet connection. Reconnect before uploading orders to the cloud.';
          _bannerTone = _VaultBannerTone.warning;
        });
      }
      return;
    }

    final valid = _checkedOrders
        .where(
            (c) => c.collisionType != PosCollisionType.duplicateOnAnotherDevice)
        .toList();
    if (valid.isEmpty) return;

    setState(() {
      _isBatchProcessing = true;
      _isOnline = true;
      _bannerMessage = null;
    });
    var syncedCount = 0;
    var failedCount = 0;
    try {
      for (final item in valid) {
        if (!mounted) break;
        final ok = await _forcePushOrder(
          item.queuedOrder,
          markForce: false,
          showBanner: false,
        );
        if (ok) {
          syncedCount++;
        } else {
          failedCount++;
        }
      }
      if (mounted) {
        setState(() {
          if (failedCount == 0) {
            _bannerMessage =
                'Successfully uploaded $syncedCount order(s) to kitchen and cloud.';
            _bannerTone = _VaultBannerTone.success;
          } else {
            _bannerMessage =
                'Uploaded $syncedCount order(s); $failedCount failed and stayed safely in the vault.';
            _bannerTone = syncedCount > 0
                ? _VaultBannerTone.warning
                : _VaultBannerTone.error;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _isBatchProcessing = false);
    }
  }

  Color _bannerColor() {
    switch (_bannerTone) {
      case _VaultBannerTone.success:
        return const Color(0xFF10B981);
      case _VaultBannerTone.error:
        return const Color(0xFFEF4444);
      case _VaultBannerTone.info:
        return const Color(0xFF3B82F6);
      case _VaultBannerTone.warning:
        return const Color(0xFFF59E0B);
    }
  }

  IconData _bannerIcon() {
    switch (_bannerTone) {
      case _VaultBannerTone.success:
        return Icons.check_circle_rounded;
      case _VaultBannerTone.error:
        return Icons.error_outline_rounded;
      case _VaultBannerTone.info:
        return Icons.info_outline_rounded;
      case _VaultBannerTone.warning:
        return Icons.warning_amber_rounded;
    }
  }

  String _formatItemPreview(List<dynamic> items) {
    if (items.isEmpty) return 'No items recorded';
    return items.map((i) {
      if (i is Map) {
        final name = i['name'] ?? i['title'] ?? 'Item';
        final qty = i['quantity'] ?? i['qty'] ?? 1;
        return '$qty× $name';
      }
      return i?.toString() ?? 'Item';
    }).join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bannerColor = _bannerColor();

    return PopScope(
      canPop: !_isBusy,
      child: Dialog(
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
              if (_bannerMessage != null)
                Container(
                  key: const Key('offline_vault_status_banner'),
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  color: bannerColor.withValues(alpha: 0.14),
                  child: Row(
                    children: [
                      Icon(_bannerIcon(), color: bannerColor, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _bannerMessage!,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: isDark ? Colors.white : bannerColor,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close, size: 16, color: bannerColor),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() => _bannerMessage = null),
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
              color: badgeColor.withValues(alpha: 0.12),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
            ),
            child: Row(
              children: [
                Icon(badgeIcon, size: 16, color: badgeColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    badgeText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: badgeColor,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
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
                    [
                      if (queued.customerName?.trim().isNotEmpty == true)
                        queued.customerName!.trim()
                      else
                        'Guest',
                      if (queued.customerPhone?.trim().isNotEmpty == true)
                        queued.customerPhone!.trim(),
                    ].join(' • '),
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
                  _formatItemPreview(items),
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
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (isProcessing) ...[
                        const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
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
                          onPressed: _isBusy
                              ? null
                              : () => _discardOrder(queued),
                        ),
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
                          onPressed: (_isBusy || !_isOnline)
                              ? null
                              : () => _forcePushOrder(
                                    queued,
                                    markForce: check.isDuplicate,
                                  ),
                        ),
                      ],
                    ],
                  ),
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
                  onPressed: (_isBusy || !_isOnline)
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
