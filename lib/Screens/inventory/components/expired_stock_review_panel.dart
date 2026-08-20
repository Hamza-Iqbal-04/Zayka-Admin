import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../Widgets/Permissions.dart';
import '../../../main.dart';
import '../../../services/core/app_feature_service.dart';
import '../../../services/core/feature_access_matrix.dart';
import '../../../services/inventory/waste_service.dart';
import '../../../utils/currency_formatter.dart';
import '../../../utils/unit_utils.dart';

class ExpiredStockReviewPanel extends StatefulWidget {
  final List<String> branchIds;
  final UserScopeService userScope;
  final bool showEmptyState;
  final int maxRows;
  final EdgeInsetsGeometry margin;

  const ExpiredStockReviewPanel({
    super.key,
    required this.branchIds,
    required this.userScope,
    this.showEmptyState = false,
    this.maxRows = 6,
    this.margin = EdgeInsets.zero,
  });

  @override
  State<ExpiredStockReviewPanel> createState() =>
      _ExpiredStockReviewPanelState();
}

class _ExpiredStockReviewPanelState extends State<ExpiredStockReviewPanel> {
  final Set<String> _busyKeys = <String>{};
  final Set<String> _completedKeys = <String>{};

  WasteService get _service => context.read<WasteService>();

  @override
  Widget build(BuildContext context) {
    final canWriteOff = context.select<AppFeatureService, bool>(
      (features) => FeatureAccessMatrix.requirementForRouteKey(
        'expired_stock_writeoff',
      ).allowsOperational(features),
    );
    if (!canWriteOff) return const SizedBox.shrink();

    final branchIds = widget.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (branchIds.isEmpty && !widget.userScope.isSuperAdmin) {
      return const SizedBox.shrink();
    }
    if (branchIds.length != 1) {
      return _panel(
        trailing: Icon(
          Icons.store_outlined,
          color: _textMuted(context),
          size: 18,
        ),
        child: Text(
          'Select one branch to review expired stock. All Branches is hidden here so Basic-tier users cannot write off another branch by mistake.',
          style: TextStyle(color: _textMuted(context)),
        ),
      );
    }
    final branchId = branchIds.first;

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _service.streamExpiredStockCandidates(
        [branchId],
        isSuperAdmin: widget.userScope.isSuperAdmin,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return widget.showEmptyState
              ? _panel(child: const LinearProgressIndicator(minHeight: 2))
              : const SizedBox.shrink();
        }

        if (snapshot.hasError) {
          return _panel(
            child: Text(
              'Expired stock could not be loaded right now. Refresh the inventory screen and try again.',
              style: TextStyle(color: _textMuted(context)),
            ),
          );
        }

        final rows = snapshot.data ?? const <Map<String, dynamic>>[];

        // Sync completed keys with the latest Firestore snapshot to automatically clean up memory.
        final currentKeys = rows.map((r) => _busyKey(r)).toSet();
        _completedKeys.retainAll(currentKeys);

        final filteredRows =
            rows.where((r) => !_completedKeys.contains(_busyKey(r))).toList();

        if (filteredRows.isEmpty) {
          if (!widget.showEmptyState) return const SizedBox.shrink();
          return _panel(
            trailing: Icon(
              Icons.verified_outlined,
              color: Colors.green.shade600,
              size: 18,
            ),
            child: Text(
              'No expired or missing-expiry stock needs review.',
              style: TextStyle(color: _textMuted(context)),
            ),
          );
        }

        final visibleRows = filteredRows.take(widget.maxRows).toList();
        final totalCost = filteredRows.fold<double>(
          0,
          (total, row) =>
              total + ((row['totalCost'] as num?)?.toDouble() ?? 0.0),
        );
        return _panel(
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: _danger(context).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '${filteredRows.length} row${filteredRows.length == 1 ? '' : 's'}',
              style: TextStyle(
                color: _danger(context),
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Review expired stock and stock that is missing expiry details without opening procurement or full waste tools.',
                style: TextStyle(color: _textMuted(context)),
              ),
              const SizedBox(height: 12),
              ...visibleRows.map(_reviewRow),
              if (filteredRows.length > visibleRows.length)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '+${filteredRows.length - visibleRows.length} more review rows',
                    style: TextStyle(color: _textMuted(context)),
                  ),
                ),
              const SizedBox(height: 10),
              Text(
                'Estimated write-off value: ${CurrencyFormatter.format(totalCost)}',
                style: TextStyle(
                  color: _textMain(context),
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _panel({
    required Widget child,
    Widget? trailing,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: widget.margin,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.03) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          if (!isDark)
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.event_busy_outlined,
                color: _danger(context),
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Stock Review',
                  style: TextStyle(
                    color: _textMain(context),
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _reviewRow(Map<String, dynamic> row) {
    final qty = (row['quantity'] as num?)?.toDouble() ?? 0.0;
    final unit = row['unit']?.toString() ?? '';
    final cost = (row['totalCost'] as num?)?.toDouble() ?? 0.0;
    final expiry = row['expiryDate'] as DateTime?;
    final isMissingExpiry =
        (row['reviewType'] ?? '').toString() == 'missing_expiry';
    final branchId = row['branchId']?.toString().trim() ?? '';
    final branchName = _branchName(branchId);
    final busyKey = _busyKey(row);
    final isBusy = _busyKeys.contains(busyKey);
    final expiryText = expiry == null
        ? ''
        : ' on ${expiry.toLocal().toString().split(' ').first}';
    final branchText = branchName.isEmpty ? '' : ' • $branchName';
    final detailText = isMissingExpiry
        ? '${UnitUtils.formatQuantity(qty, unit)} missing expiry info$branchText • ${CurrencyFormatter.format(cost)}'
        : '${UnitUtils.formatQuantity(qty, unit)} expired$expiryText$branchText • ${CurrencyFormatter.format(cost)}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 560;
        final details = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              row['ingredientName']?.toString() ?? 'Ingredient',
              style: TextStyle(
                color: _textMain(context),
                fontWeight: FontWeight.w800,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 3),
            Text(
              detailText,
              style: TextStyle(
                color: _textMuted(context),
                fontSize: 12,
              ),
            ),
          ],
        );
        final writeOffAction = TextButton.icon(
          onPressed: isBusy ? null : () => _confirmWriteOff(row),
          icon: isBusy
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: _danger(context),
                  ),
                )
              : const Icon(Icons.playlist_add_check_rounded, size: 16),
          label: Text(isBusy ? 'Saving...' : 'Write Off'),
          style: TextButton.styleFrom(
            foregroundColor: _danger(context),
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
        );
        final assignAction = TextButton.icon(
          onPressed: isBusy ? null : () => _confirmAssignExpiry(row),
          icon: const Icon(Icons.event_available_outlined, size: 16),
          label: const Text('Assign Expiry'),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.primary,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
        );
        final actions = isMissingExpiry
            ? Wrap(
                spacing: 4,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                children: [assignAction, writeOffAction],
              )
            : writeOffAction;

        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Theme.of(context)
                .colorScheme
                .surfaceContainerHighest
                .withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Theme.of(context).dividerColor),
          ),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    details,
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: actions),
                  ],
                )
              : Row(
                  children: [
                    Icon(
                      isMissingExpiry
                          ? Icons.event_note_outlined
                          : Icons.warning_amber_rounded,
                      color: isMissingExpiry
                          ? Colors.amber.shade800
                          : _danger(context),
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: details),
                    const SizedBox(width: 8),
                    actions,
                  ],
                ),
        );
      },
    );
  }

  Future<void> _confirmWriteOff(Map<String, dynamic> row) async {
    final busyKey = _busyKey(row);
    if (_busyKeys.contains(busyKey)) return;
    final isMissingExpiry =
        (row['reviewType'] ?? '').toString() == 'missing_expiry';

    // Cache service and feature flags BEFORE any async gap to avoid
    // 'Looking up a deactivated widget' when the parent stream fires
    // while the confirmation dialog is open.
    final service = _service;
    final canWriteOff = FeatureAccessMatrix.requirementForRouteKey(
      'expired_stock_writeoff',
    ).allowsOperational(context.read<AppFeatureService>());
    if (!canWriteOff) {
      await showAppErrorDialog(
        context,
        Exception('Expired stock write-off is not enabled for this tier.'),
        title: 'Notice',
      );
      return;
    }
    if (!widget.userScope.can(Permissions.canManageWaste)) {
      await showAppErrorDialog(
        context,
        Exception('You do not have permission to manage waste tracking.'),
        title: 'Notice',
      );
      return;
    }

    final qty = (row['quantity'] as num?)?.toDouble() ?? 0.0;
    final unit = row['unit']?.toString() ?? '';
    final unitCost = (row['unitCost'] as num?)?.toDouble() ?? 0.0;
    final totalCost =
        (row['totalCost'] as num?)?.toDouble() ?? (qty * unitCost);
    final ingredientName =
        row['ingredientName']?.toString() ?? 'this ingredient';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        var dialogBusy = false;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: Text(
              isMissingExpiry
                  ? 'Write Off Missing-Expiry Stock?'
                  : 'Write Off Expired Stock?',
            ),
            content: Text(
              isMissingExpiry
                  ? 'This will log ${UnitUtils.formatQuantity(qty, unit)} of $ingredientName as a missing-expiry write-off (Loss: ${CurrencyFormatter.format(totalCost)}) and reduce inventory once.'
                  : 'This will log ${UnitUtils.formatQuantity(qty, unit)} of $ingredientName as expired waste (Loss: ${CurrencyFormatter.format(totalCost)}) and reduce inventory once.',
            ),
            actions: [
              TextButton(
                onPressed: dialogBusy ? null : () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: dialogBusy
                    ? null
                    : () {
                        setDialogState(() => dialogBusy = true);
                        Navigator.pop(ctx, true);
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: _danger(context),
                  foregroundColor: Colors.white,
                ),
                child: dialogBusy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('Write Off'),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;

    _showLoadingDialog(context, 'Writing off stock...');

    setState(() {
      _busyKeys.add(busyKey);
    });
    try {
      final recorder = widget.userScope.userIdentifier.isNotEmpty
          ? widget.userScope.userIdentifier
          : (widget.userScope.userEmail.isNotEmpty
              ? widget.userScope.userEmail
              : 'system');
      final alreadyHandled = isMissingExpiry
          ? await service.resolveExpiryReviewStock(
              ingredientId: row['ingredientId']?.toString() ?? '',
              branchId: row['branchId']?.toString() ?? '',
              batchId: row['batchId']?.toString() ?? '',
              action: 'write_off',
              quantity: qty,
              unitCost: unitCost,
              estimatedLoss: totalCost,
              recordedBy: recorder,
              recordedByName: widget.userScope.displayName,
              recordedByEmail: widget.userScope.userEmail,
              recordedByUid: widget.userScope.userIdentifier,
            )
          : await service.writeOffExpiredBatch(
              ingredientId: row['ingredientId']?.toString() ?? '',
              branchId: row['branchId']?.toString() ?? '',
              batchId: row['batchId']?.toString() ?? '',
              quantity: qty,
              unitCost: unitCost,
              estimatedLoss: totalCost,
              recordedBy: recorder,
              recordedByName: widget.userScope.displayName,
              recordedByEmail: widget.userScope.userEmail,
              recordedByUid: widget.userScope.userIdentifier,
            );
      if (!mounted) return;
      setState(() {
        _completedKeys.add(busyKey);
      });
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            alreadyHandled
                ? 'Stock review was already handled.'
                : isMissingExpiry
                    ? 'Missing-expiry stock written off (Loss: ${CurrencyFormatter.format(totalCost)}).'
                    : 'Expired stock written off (Loss: ${CurrencyFormatter.format(totalCost)}).',
          ),
          backgroundColor: alreadyHandled ? Colors.blue : Colors.green,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      Navigator.of(context).pop();
      setState(() {
        _completedKeys.remove(busyKey);
      });
      await showAppErrorDialog(
        context,
        Exception(WasteService.displayError(error)),
        title: 'Notice',
      );
    } finally {
      if (mounted) {
        setState(() => _busyKeys.remove(busyKey));
      }
    }
  }

  Future<void> _confirmAssignExpiry(Map<String, dynamic> row) async {
    final busyKey = _busyKey(row);
    if (_busyKeys.contains(busyKey)) return;
    if (!widget.userScope.can(Permissions.canManageWaste)) {
      await showAppErrorDialog(
        context,
        Exception('You do not have permission to manage waste tracking.'),
        title: 'Notice',
      );
      return;
    }
    // Cache service BEFORE the async date-picker gap so that even if the
    // parent stream triggers a rebuild while the picker is open, the service
    // reference stays valid.
    final service = _service;
    final selected = await showDatePicker(
      context: context,
      firstDate: DateTime.now().subtract(const Duration(days: 730)),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
      initialDate: DateTime.now(),
    );
    if (selected == null || !mounted) return;

    _showLoadingDialog(context, 'Assigning expiry date...');

    setState(() {
      _busyKeys.add(busyKey);
    });
    try {
      final recorder = widget.userScope.userIdentifier.isNotEmpty
          ? widget.userScope.userIdentifier
          : (widget.userScope.userEmail.isNotEmpty
              ? widget.userScope.userEmail
              : 'system');
      final alreadyHandled = await service.resolveExpiryReviewStock(
        ingredientId: row['ingredientId']?.toString() ?? '',
        branchId: row['branchId']?.toString() ?? '',
        batchId: row['batchId']?.toString() ?? '',
        action: 'assign_expiry',
        expiryDate:
            DateTime(selected.year, selected.month, selected.day, 23, 59, 59),
        recordedBy: recorder,
        recordedByName: widget.userScope.displayName,
        recordedByEmail: widget.userScope.userEmail,
        recordedByUid: widget.userScope.userIdentifier,
      );
      if (!mounted) return;
      setState(() {
        _completedKeys.add(busyKey);
      });
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            alreadyHandled
                ? 'Stock review was already handled.'
                : 'Expiry date assigned.',
          ),
          backgroundColor: alreadyHandled ? Colors.blue : Colors.green,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      Navigator.of(context).pop();
      setState(() {
        _completedKeys.remove(busyKey);
      });
      await showAppErrorDialog(
        context,
        Exception(WasteService.displayError(error)),
        title: 'Notice',
      );
    } finally {
      if (mounted) {
        setState(() => _busyKeys.remove(busyKey));
      }
    }
  }

  void _showLoadingDialog(BuildContext context, String message) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 16),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    );
  }

  String _busyKey(Map<String, dynamic> row) {
    final ingredientId = row['ingredientId']?.toString().trim() ?? '';
    final branchId = row['branchId']?.toString().trim() ?? '';
    final batchId = row['batchId']?.toString().trim() ?? '';
    return '$ingredientId|$branchId|$batchId';
  }

  String _branchName(String branchId) {
    if (branchId.isEmpty) return '';
    try {
      final branchFilter = context.read<BranchFilterService>();
      final name = branchFilter.getBranchName(branchId).trim();
      return name.isEmpty ? branchId : name;
    } catch (_) {
      return branchId;
    }
  }

  Color _danger(BuildContext context) => Theme.of(context).colorScheme.error;

  Color _textMain(BuildContext context) =>
      Theme.of(context).textTheme.bodyLarge?.color ?? const Color(0xFF1E293B);

  Color _textMuted(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.64) ??
      const Color(0xFF64748B);
}
