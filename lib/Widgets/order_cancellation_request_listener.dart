import 'dart:async';
import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../constants.dart';
import '../main.dart';
import '../services/core/critical_modal_service.dart';
import '../services/pos/pos_order_lifecycle.dart';
import '../services/pos/pos_service.dart';
import 'AppErrorDialog.dart';
import 'CancellationDialog.dart';

enum _CancellationAlertAction { approve, reject, later }

class _CancellationRequestAlert {
  final String orderId;
  final String requestKey;
  final String orderLabel;
  final String orderType;
  final String? tableId;
  final String? tableName;
  final String reason;
  final String requestedBy;
  final String requestedByRole;
  final Timestamp? requestedAt;
  final List<String> branchIds;
  final double totalAmount;
  final String source;

  const _CancellationRequestAlert({
    required this.orderId,
    required this.requestKey,
    required this.orderLabel,
    required this.orderType,
    required this.tableId,
    required this.tableName,
    required this.reason,
    required this.requestedBy,
    required this.requestedByRole,
    required this.requestedAt,
    required this.branchIds,
    required this.totalAmount,
    required this.source,
  });
}

/// Listens globally for staff cancellation requests and surfaces them to
/// manager/admin users immediately, no matter which screen is open.
class OrderCancellationRequestListener extends StatefulWidget {
  final Widget child;

  const OrderCancellationRequestListener({
    super.key,
    required this.child,
  });

  @override
  State<OrderCancellationRequestListener> createState() =>
      _OrderCancellationRequestListenerState();
}

class _OrderCancellationRequestListenerState
    extends State<OrderCancellationRequestListener> {
  static const List<String> _watchStatuses = [
    AppConstants.statusPending,
    AppConstants.statusPreparing,
    AppConstants.statusPrepared,
    AppConstants.statusServed,
    AppConstants.statusNeedsAssignment,
    AppConstants.statusRiderAssigned,
    AppConstants.statusPickedUp,
    AppConstants.statusPickedUpLegacy,
  ];

  final List<StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>
      _subscriptions = [];
  final Queue<_CancellationRequestAlert> _queue = Queue();
  final Set<String> _seenRequestKeys = <String>{};
  final Set<String> _queuedRequestKeys = <String>{};

  String _scopeKey = '';
  bool _isDialogOpen = false;
  bool _pumpScheduled = false;
  VoidCallback? _criticalUnlockCancel;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final userScope = Provider.of<UserScopeService>(context);
    _configureForScope(userScope);
  }

  @override
  void dispose() {
    _criticalUnlockCancel?.call();
    _cancelSubscriptions();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;

  void _configureForScope(UserScopeService userScope) {
    final canReview =
        userScope.isLoaded && PosService.canApproveCancellation(userScope);
    final branchIds = _normalizedBranchIds(userScope.branchIds);
    final nextScopeKey = canReview
        ? '${userScope.userIdentifier}|${userScope.role}|${branchIds.join(',')}|${userScope.isSuperAdmin}'
        : 'disabled';

    if (_scopeKey == nextScopeKey) return;
    _scopeKey = nextScopeKey;
    _cancelSubscriptions();
    _queue.clear();
    _seenRequestKeys.clear();
    _queuedRequestKeys.clear();

    if (!canReview) return;
    if (!userScope.isSuperAdmin && branchIds.isEmpty) return;

    final queries = _buildQueries(branchIds, userScope.isSuperAdmin);
    for (final query in queries) {
      _subscriptions.add(
        query.snapshots().listen(
          (snapshot) => _handleSnapshot(snapshot, userScope),
          onError: (error, stackTrace) {
            debugPrint('⚠️ Cancellation request listener failed: $error');
          },
        ),
      );
    }
  }

  List<Query<Map<String, dynamic>>> _buildQueries(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final base = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('status', whereIn: _watchStatuses);

    if (isSuperAdmin && branchIds.isEmpty) return [base.limit(150)];
    if (branchIds.isEmpty) return const [];
    if (branchIds.length == 1) {
      return [
        base.where('branchIds', arrayContains: branchIds.first).limit(150),
      ];
    }

    final queries = <Query<Map<String, dynamic>>>[];
    for (var i = 0; i < branchIds.length; i += 10) {
      final end = i + 10 > branchIds.length ? branchIds.length : i + 10;
      final chunk = branchIds.sublist(i, end);
      queries.add(
        chunk.length == 1
            ? base.where('branchIds', arrayContains: chunk.first).limit(150)
            : base.where('branchIds', arrayContainsAny: chunk).limit(150),
      );
    }
    return queries;
  }

  void _handleSnapshot(
    QuerySnapshot<Map<String, dynamic>> snapshot,
    UserScopeService userScope,
  ) {
    final alerts = <_CancellationRequestAlert>[];
    for (final doc in snapshot.docs) {
      final alert = _alertFromDoc(doc, userScope);
      if (alert != null) alerts.add(alert);
    }

    alerts.sort((a, b) {
      final at = a.requestedAt?.millisecondsSinceEpoch ?? 0;
      final bt = b.requestedAt?.millisecondsSinceEpoch ?? 0;
      return bt.compareTo(at);
    });

    for (final alert in alerts) {
      if (_seenRequestKeys.contains(alert.requestKey) ||
          _queuedRequestKeys.contains(alert.requestKey)) {
        continue;
      }
      _queue.add(alert);
      _queuedRequestKeys.add(alert.requestKey);
    }
    _pumpQueue();
  }

  _CancellationRequestAlert? _alertFromDoc(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
    UserScopeService userScope,
  ) {
    final data = doc.data();
    if (!PosService.hasPendingCancellationRequest(data)) return null;
    if (PosOrderLifecycle.isCancelled(data) ||
        PosOrderLifecycle.isCompleted(data)) {
      return null;
    }
    if (!_canAccessOrder(data, userScope)) return null;

    final nestedRaw = data['cancellationRequest'];
    final nested = nestedRaw is Map ? Map<String, dynamic>.from(nestedRaw) : {};
    final requestedAt = _timestampFrom(
        nested['requestedAt'] ?? data['cancellationRequestedAt']);
    final reason = PosService.cancellationRequestReason(data).trim();
    final requestedBy = PosService.cancellationRequestBy(data).trim();
    final requestedByRole =
        (nested['requestedByRole'] ?? data['cancellationRequestedByRole'] ?? '')
            .toString()
            .trim();
    final requestKey =
        '${doc.id}:${requestedAt?.millisecondsSinceEpoch ?? ''}:$reason:$requestedBy';

    return _CancellationRequestAlert(
      orderId: doc.id,
      requestKey: requestKey,
      orderLabel: _orderLabel(doc.id, data),
      orderType:
          (data['Order_type'] ?? data['orderType'] ?? 'order').toString(),
      tableId: data['tableId']?.toString(),
      tableName: data['tableName']?.toString(),
      reason: reason.isEmpty ? 'No reason provided' : reason,
      requestedBy: requestedBy.isEmpty ? 'Staff' : requestedBy,
      requestedByRole: requestedByRole,
      requestedAt: requestedAt,
      branchIds: _branchIdsFromData(data),
      totalAmount: (data['totalAmount'] as num?)?.toDouble() ??
          (data['total'] as num?)?.toDouble() ??
          0,
      source: (nested['source'] ?? data['cancellationSource'] ?? 'pos')
          .toString()
          .trim(),
    );
  }

  bool _canAccessOrder(
    Map<String, dynamic> data,
    UserScopeService userScope,
  ) {
    if (userScope.isSuperAdmin) return true;
    final assigned = userScope.branchIds
        .map((id) => id.trim().toLowerCase())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (assigned.isEmpty) return false;
    final orderBranches = _branchIdsFromData(data)
        .map((id) => id.trim().toLowerCase())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (orderBranches.isEmpty) return false;
    return orderBranches.any(assigned.contains);
  }

  void _pumpQueue() {
    if (_pumpScheduled || _isDialogOpen || _queue.isEmpty || !mounted) return;
    if (_deferForCriticalModal()) return;
    _pumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pumpScheduled = false;
      if (!mounted || _isDialogOpen || _queue.isEmpty) return;
      if (_deferForCriticalModal()) return;
      _showNextAlert();
    });
  }

  Future<void> _showNextAlert() async {
    if (!mounted || _queue.isEmpty) return;
    if (_deferForCriticalModal()) return;
    final alert = _queue.removeFirst();
    _queuedRequestKeys.remove(alert.requestKey);
    _seenRequestKeys.add(alert.requestKey);

    final DocumentSnapshot<Map<String, dynamic>> freshSnap;
    try {
      freshSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(alert.orderId)
          .get();
    } catch (e) {
      debugPrint('⚠️ Cancellation request refresh failed: $e');
      _pumpQueue();
      return;
    }
    final freshData = freshSnap.data();
    if (!freshSnap.exists ||
        freshData == null ||
        !PosService.hasPendingCancellationRequest(freshData)) {
      _showSnackBar(_alreadyHandledMessage(alert, freshData));
      _pumpQueue();
      return;
    }
    if (!mounted) return;

    _isDialogOpen = true;

    try {
      final action = await showDialog<_CancellationAlertAction>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _CancellationRequestDialog(alert: alert),
      );
      if (!mounted) return;

      if (action == _CancellationAlertAction.approve) {
        await _approve(alert);
      } else if (action == _CancellationAlertAction.reject) {
        await _reject(alert);
      }
    } finally {
      _isDialogOpen = false;
      _pumpQueue();
    }
  }

  bool _deferForCriticalModal() {
    final critical = context.read<CriticalModalService>();
    if (!critical.blocksOperationalPopups) return false;
    _criticalUnlockCancel ??= critical.runAfterUnblocked(() {
      _criticalUnlockCancel = null;
      if (mounted) _pumpQueue();
    });
    debugPrint(
      '⏸️ Cancellation approval popup queued until critical POS flow finishes.',
    );
    return true;
  }

  Future<void> _approve(_CancellationRequestAlert alert) async {
    try {
      final pos = context.read<PosService>();
      final userScope = context.read<UserScopeService>();
      await pos.approveCancellationRequest(
        orderId: alert.orderId,
        userScope: userScope,
        tableId: alert.tableId,
        branchIds: alert.branchIds,
        approvalNote: alert.reason,
      );
      _showSnackBar('Cancellation approved. Order ${alert.orderLabel} closed.');
    } catch (e) {
      if (_isAlreadyHandledError(e)) {
        _showSnackBar(await _latestAlreadyHandledMessage(alert));
        return;
      }
      if (mounted) {
        await AppErrorDialog.show(
          context,
          e,
          title: 'Could Not Approve Cancellation',
        );
      }
    }
  }

  Future<void> _reject(_CancellationRequestAlert alert) async {
    final rejectionReason = await showDialog<String>(
      context: context,
      builder: (_) => const CancellationReasonDialog(
        title: 'Reject Cancellation?',
        confirmText: 'Reject Request',
        cancelText: 'Back',
        reasons: [
          'Order already in progress',
          'Customer changed mind',
          'Manager review required',
          'Reason is not valid',
          'Other',
        ],
        themeColor: Colors.orange,
      ),
    );
    if (!mounted || rejectionReason == null || rejectionReason.trim().isEmpty) {
      return;
    }

    try {
      final pos = context.read<PosService>();
      final userScope = context.read<UserScopeService>();
      await pos.rejectCancellationRequest(
        orderId: alert.orderId,
        userScope: userScope,
        reason: rejectionReason,
      );
      _showSnackBar('Cancellation request rejected for ${alert.orderLabel}.');
    } catch (e) {
      if (_isAlreadyHandledError(e)) {
        _showSnackBar(await _latestAlreadyHandledMessage(alert));
        return;
      }
      if (mounted) {
        await AppErrorDialog.show(
          context,
          e,
          title: 'Could Not Reject Cancellation',
        );
      }
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  bool _isAlreadyHandledError(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('no pending cancellation request') ||
        message.contains('already cancelled') ||
        message.contains('already completed') ||
        message.contains('already closed');
  }

  String _alreadyHandledMessage(
    _CancellationRequestAlert alert,
    Map<String, dynamic>? data,
  ) {
    final nestedRaw = data?['cancellationRequest'];
    final nested = nestedRaw is Map ? Map<String, dynamic>.from(nestedRaw) : {};
    final handledBy = [
      nested['handledByName'],
      nested['handledBy'],
      nested['approvedBy'],
      nested['rejectedBy'],
      data?['cancellationApprovedBy'],
      data?['cancellationRejectedBy'],
      data?['cancelledBy'],
    ]
        .map((value) => value?.toString().trim() ?? '')
        .firstWhere((value) => value.isNotEmpty, orElse: () => 'another user');
    return 'Cancellation request for ${alert.orderLabel} was already handled by $handledBy.';
  }

  Future<String> _latestAlreadyHandledMessage(
    _CancellationRequestAlert alert,
  ) async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(alert.orderId)
          .get();
      return _alreadyHandledMessage(alert, snap.data());
    } catch (_) {
      return 'Cancellation request for ${alert.orderLabel} was already handled by another user.';
    }
  }

  void _cancelSubscriptions() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
  }

  static List<String> _normalizedBranchIds(Iterable<String> raw) => raw
      .map((id) => id.trim())
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList(growable: false);

  static List<String> _branchIdsFromData(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    final ids = raw is Iterable
        ? raw.map((id) => id.toString().trim()).where((id) => id.isNotEmpty)
        : const Iterable<String>.empty();
    final normalized = ids.toSet().toList(growable: false);
    if (normalized.isNotEmpty) return normalized;
    final legacyBranchId = data['branchId']?.toString().trim();
    return legacyBranchId == null || legacyBranchId.isEmpty
        ? const []
        : [legacyBranchId];
  }

  static Timestamp? _timestampFrom(dynamic value) {
    if (value is Timestamp) return value;
    if (value is DateTime) return Timestamp.fromDate(value);
    return null;
  }

  static String _orderLabel(String id, Map<String, dynamic> data) {
    final orderNumber = data['orderNumber'] ?? data['Order_Number'];
    if (orderNumber != null && orderNumber.toString().trim().isNotEmpty) {
      return '#$orderNumber';
    }
    return '#${id.length > 6 ? id.substring(0, 6).toUpperCase() : id}';
  }
}

class _CancellationRequestDialog extends StatelessWidget {
  final _CancellationRequestAlert alert;

  const _CancellationRequestDialog({required this.alert});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(alert.orderId)
          .snapshots(),
      builder: (context, snapshot) {
        final data = snapshot.data?.data();
        if (data != null && !PosService.hasPendingCancellationRequest(data)) {
          return _buildHandledDialog(context, data);
        }
        return _buildPendingDialog(context);
      },
    );
  }

  Widget _buildPendingDialog(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final tableText = alert.tableName?.trim().isNotEmpty == true
        ? alert.tableName!.trim()
        : alert.tableId?.trim().isNotEmpty == true
            ? alert.tableId!.trim()
            : '';

    return AlertDialog(
      backgroundColor: isDark ? const Color(0xFF202124) : colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      title: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.red.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.cancel_schedule_send_rounded,
              color: Colors.red,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Cancellation Request',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${alert.orderLabel} needs manager approval before it can be cancelled.',
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.35),
            ),
            const SizedBox(height: 16),
            _InfoRow(label: 'Requested by', value: _requestedByText(alert)),
            _InfoRow(label: 'Reason', value: alert.reason),
            _InfoRow(label: 'Order type', value: _humanize(alert.orderType)),
            if (tableText.isNotEmpty)
              _InfoRow(label: 'Table', value: tableText),
            _InfoRow(
              label: 'Total',
              value: 'QAR ${alert.totalAmount.toStringAsFixed(2)}',
            ),
            if (alert.requestedAt != null)
              _InfoRow(
                  label: 'Requested',
                  value: _formatTimestamp(alert.requestedAt!)),
            if (alert.source.trim().isNotEmpty)
              _InfoRow(label: 'Source', value: _humanize(alert.source)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop(_CancellationAlertAction.later),
          child: const Text('Later'),
        ),
        OutlinedButton(
          onPressed: () =>
              Navigator.of(context).pop(_CancellationAlertAction.reject),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.orange.shade700,
            side: BorderSide(color: Colors.orange.shade700),
          ),
          child: const Text('Reject'),
        ),
        FilledButton.icon(
          onPressed: () =>
              Navigator.of(context).pop(_CancellationAlertAction.approve),
          style: FilledButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
          ),
          icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
          label: const Text('Approve & Cancel'),
        ),
      ],
    );
  }

  Widget _buildHandledDialog(
    BuildContext context,
    Map<String, dynamic> data,
  ) {
    final theme = Theme.of(context);
    final nestedRaw = data['cancellationRequest'];
    final nested = nestedRaw is Map ? Map<String, dynamic>.from(nestedRaw) : {};
    final handledBy = [
      nested['handledByName'],
      nested['handledBy'],
      nested['approvedBy'],
      nested['rejectedBy'],
      data['cancellationApprovedBy'],
      data['cancellationRejectedBy'],
      data['cancelledBy'],
    ]
        .map((value) => value?.toString().trim() ?? '')
        .firstWhere((value) => value.isNotEmpty, orElse: () => 'another user');
    final status =
        PosService.cancellationRequestStatus(data).replaceAll('_', ' ').trim();

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Row(
        children: [
          Icon(Icons.task_alt_rounded, color: Colors.green.shade600),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Request Already Handled',
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: Text(
          'Cancellation for ${alert.orderLabel} is already ${status.isEmpty ? 'handled' : status} by $handledBy.',
          style: theme.textTheme.bodyMedium?.copyWith(height: 1.35),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(_CancellationAlertAction.later),
          child: const Text('Close'),
        ),
      ],
    );
  }

  static String _requestedByText(_CancellationRequestAlert alert) {
    final role = alert.requestedByRole.trim();
    if (role.isEmpty) return alert.requestedBy;
    return '${alert.requestedBy} (${_humanize(role)})';
  }

  static String _humanize(String value) {
    final clean = value
        .trim()
        .replaceAll(RegExp(r'[_\-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return '-';
    return clean
        .split(' ')
        .map((part) => part.isEmpty
            ? part
            : '${part[0].toUpperCase()}${part.substring(1).toLowerCase()}')
        .join(' ');
  }

  static String _formatTimestamp(Timestamp timestamp) {
    final date = timestamp.toDate();
    final hour = date.hour > 12
        ? date.hour - 12
        : date.hour == 0
            ? 12
            : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} $hour:$minute $period';
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;

  const _InfoRow({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
