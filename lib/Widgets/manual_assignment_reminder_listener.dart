import 'dart:async';
import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../constants.dart';
import '../main.dart';
import '../services/aggregators/aggregator_service.dart';
import '../services/core/app_notification_service.dart';
import '../services/core/app_feature_service.dart';
import '../services/core/feature_access_matrix.dart';
import '../theme/app_theme_tokens.dart';
import '../utils/order_address_formatter.dart';
import 'AppErrorDialog.dart';
import 'BranchFilterService.dart';
import 'CancellationDialog.dart';
import 'Permissions.dart';
import 'TimeUtils.dart';

enum _ManualAssignmentReminderAction { assignNow, cancelOrder, later }

class ManualAssignmentReminderListener extends StatefulWidget {
  final Widget child;
  final void Function(String orderId) onOpenAssignment;

  const ManualAssignmentReminderListener({
    super.key,
    required this.child,
    required this.onOpenAssignment,
  });

  @override
  State<ManualAssignmentReminderListener> createState() =>
      _ManualAssignmentReminderListenerState();
}

class _ManualAssignmentReminderListenerState
    extends State<ManualAssignmentReminderListener> {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final Queue<AppNotificationItem> _queue = Queue<AppNotificationItem>();
  final Set<String> _queuedKeys = <String>{};
  final Set<String> _seenKeys = <String>{};

  AppNotificationService? _service;
  VoidCallback? _serviceListener;
  bool _dialogOpen = false;
  bool _pumpScheduled = false;
  String? _activeNotificationId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final featureService = Provider.of<AppFeatureService>(context);
    final featureDependency = [
      featureService.featureSignature('orders', 'manual_assignment'),
      featureService.featureSignature('delivery', 'manual_assignment'),
    ].join('|');
    final _ = featureDependency;
    final nextService = context.read<AppNotificationService>();
    if (_service == nextService && _serviceListener != null) return;
    _service?.removeListener(_serviceListener!);
    _service = nextService;
    _serviceListener = _handleNotificationChange;
    nextService.addListener(_serviceListener!);
    _handleNotificationChange();
  }

  @override
  void dispose() {
    if (_serviceListener != null) {
      _service?.removeListener(_serviceListener!);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;

  void _handleNotificationChange() {
    final service = _service;
    if (service == null) return;
    final userScope = context.read<UserScopeService>();
    if (!_canReceiveManualAssignmentAlerts(userScope)) {
      _queue.clear();
      _queuedKeys.clear();
      return;
    }

    final activeId = _activeNotificationId;
    if (_dialogOpen &&
        activeId != null &&
        !service.notifications.any((item) => item.id == activeId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_dialogOpen || _activeNotificationId != activeId) {
          return;
        }
        Navigator.of(context, rootNavigator: true).maybePop();
        _showSnackBar(
            'Manual assignment was already handled on another device.');
      });
    }

    final reminders = service.notifications
        .where((item) => item.type == 'manual_assignment_required')
        .where((item) => item.entityId.trim().isNotEmpty)
        .toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));

    for (final item in reminders) {
      final key = _popupKey(item);
      if (_seenKeys.contains(key) || _queuedKeys.contains(key)) continue;
      _queue.add(item);
      _queuedKeys.add(key);
    }
    _pumpQueue();
  }

  bool _canReceiveManualAssignmentAlerts(UserScopeService scope) {
    if (!scope.isLoaded) return false;
    final features = context.read<AppFeatureService>();
    final enabled = FeatureAccessMatrix.requirementForRouteKey(
      'manual_assignment',
    ).allowsOperational(features);
    if (!enabled) return false;
    if (scope.isSuperAdmin) return true;
    return scope.can(Permissions.canManageManualAssignment) ||
        scope.can(Permissions.canManageOrders) ||
        scope.can(Permissions.canManagePOS);
  }

  String _popupKey(AppNotificationItem item) {
    final cycle = item.metadata['reminderCycle']?.toString() ?? '';
    final count = item.metadata['reminderCount']?.toString() ?? '';
    return '${item.id}:${item.createdAtMs}:$cycle:$count';
  }

  void _pumpQueue() {
    if (_pumpScheduled || _dialogOpen || _queue.isEmpty || !mounted) return;
    _pumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pumpScheduled = false;
      if (!mounted || _dialogOpen || _queue.isEmpty) return;
      _showNextReminder();
    });
  }

  Future<void> _showNextReminder() async {
    if (!mounted || _queue.isEmpty) return;
    final item = _queue.removeFirst();
    final popupKey = _popupKey(item);
    _queuedKeys.remove(popupKey);
    _seenKeys.add(popupKey);

    final orderSnap = await _db
        .collection(AppConstants.collectionOrders)
        .doc(item.entityId)
        .get();
    final orderData = orderSnap.data();
    if (!orderSnap.exists ||
        orderData == null ||
        !_stillNeedsManualAssignment(orderData)) {
      await _markNotificationHandled(
        item,
        handledAction: 'already_resolved',
        handledByName: _handledLabel(orderData),
      );
      _showSnackBar('Manual assignment for ${item.title} was already handled.');
      _pumpQueue();
      return;
    }

    if (!mounted) return;
    _dialogOpen = true;
    _activeNotificationId = item.id;
    try {
      final action = await showDialog<_ManualAssignmentReminderAction>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _ManualAssignmentReminderDialog(
          item: item,
          orderData: orderData,
        ),
      );
      if (!mounted) return;

      switch (action) {
        case _ManualAssignmentReminderAction.assignNow:
          await context.read<AppNotificationService>().markRead(item.id);
          widget.onOpenAssignment(item.entityId);
          break;
        case _ManualAssignmentReminderAction.cancelOrder:
          await _cancelOrderFromReminder(item);
          break;
        case _ManualAssignmentReminderAction.later:
        case null:
          await context.read<AppNotificationService>().markRead(item.id);
          break;
      }
    } finally {
      _dialogOpen = false;
      _activeNotificationId = null;
      _pumpQueue();
    }
  }

  bool _stillNeedsManualAssignment(Map<String, dynamic> data) {
    final status = AppConstants.normalizeStatus(data['status']?.toString());
    final orderType = AppConstants.normalizeOrderType(
      (data['Order_type'] ?? data['orderType'] ?? data['type'])?.toString(),
    );
    final riderId = (data['riderId'] ?? '').toString().trim();
    final branchIds = data['branchIds'];
    return status == AppConstants.statusNeedsAssignment &&
        orderType == AppConstants.orderTypeDelivery &&
        riderId.isEmpty &&
        branchIds is Iterable &&
        branchIds.any((entry) => entry.toString().trim().isNotEmpty);
  }

  Future<void> _cancelOrderFromReminder(AppNotificationItem item) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => const CancellationReasonDialog(
        title: 'Cancel Unassigned Order?',
        confirmText: 'Cancel Order',
        cancelText: 'Back',
        reasons: CancellationReasons.orderReasons,
      ),
    );
    if (!mounted || reason == null || reason.trim().isEmpty) return;

    try {
      final scope = context.read<UserScopeService>();
      final actorId = _actorId(scope);
      final actorName = _actorName(scope);
      await _db.runTransaction((transaction) async {
        final orderRef =
            _db.collection(AppConstants.collectionOrders).doc(item.entityId);
        final orderSnap = await transaction.get(orderRef);
        final data = orderSnap.data();
        if (!orderSnap.exists || data == null) {
          throw StateError('Order no longer exists.');
        }
        if (!_stillNeedsManualAssignment(data)) {
          throw StateError('Order was already assigned or cancelled.');
        }

        transaction.update(orderRef, {
          'status': AppConstants.statusCancelled,
          'orderStatus': AppConstants.statusCancelled,
          'cancellationReason': reason.trim(),
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': actorId,
          'cancelledByName': actorName,
          'manualAssignmentResolvedAt': FieldValue.serverTimestamp(),
          'manualAssignmentResolvedBy': actorId,
          'manualAssignmentResolvedByName': actorName,
          'manualAssignmentResolvedAction': 'cancelled',
          'lastAssignmentUpdate': FieldValue.serverTimestamp(),
        });
      });

      await _markNotificationHandled(
        item,
        handledAction: 'cancelled',
        handledByName: actorName,
      );
      _showSnackBar('Order cancelled from manual assignment.');
    } catch (e) {
      final message = e.toString().toLowerCase();
      if (message.contains('already assigned') ||
          message.contains('already cancelled') ||
          message.contains('no longer exists')) {
        _showSnackBar('Already handled by another user.');
        await _markNotificationHandled(
          item,
          handledAction: 'already_resolved',
          handledByName: 'another user',
        );
        return;
      }
      if (mounted) {
        await AppErrorDialog.show(
          context,
          e,
          title: 'Could Not Cancel Order',
        );
      }
    }
  }

  Future<void> _markNotificationHandled(
    AppNotificationItem item, {
    required String handledAction,
    required String handledByName,
  }) async {
    final scope = context.read<UserScopeService>();
    await _db
        .collection(AppConstants.collectionAppNotifications)
        .doc(item.id)
        .set({
      'status': 'handled',
      'handledAt': FieldValue.serverTimestamp(),
      'handledBy': _actorId(scope),
      'handledByName': handledByName,
      'handledAction': handledAction,
      'readBy': FieldValue.arrayUnion([_actorId(scope)]),
    }, SetOptions(merge: true));
  }

  String _handledLabel(Map<String, dynamic>? data) {
    if (data == null) return 'another user';
    for (final value in [
      data['assignedByName'],
      data['assignedBy'],
      data['cancelledByName'],
      data['cancelledBy'],
      data['riderId'],
      data['status'],
    ]) {
      final clean = value?.toString().trim() ?? '';
      if (clean.isNotEmpty) return clean;
    }
    return 'another user';
  }

  String _actorId(UserScopeService scope) {
    for (final value in [
      scope.staffDocumentId,
      scope.userIdentifier,
      scope.userEmail,
      scope.role,
    ]) {
      if (value.trim().isNotEmpty) return value.trim();
    }
    return 'unknown_user';
  }

  String _actorName(UserScopeService scope) {
    final email = scope.userEmail.trim();
    if (email.isNotEmpty) return email;
    final id = scope.userIdentifier.trim();
    if (id.isNotEmpty) return id;
    return scope.role.trim().isEmpty ? 'Admin' : scope.role.trim();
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
}

class _ManualAssignmentReminderDialog extends StatelessWidget {
  final AppNotificationItem item;
  final Map<String, dynamic> orderData;

  const _ManualAssignmentReminderDialog({
    required this.item,
    required this.orderData,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final branchFilter = context.read<BranchFilterService>();
    final orderLabel = OrderNumberHelper.getDisplayNumber(
      orderData,
      orderId: item.entityId,
    );
    final branchIds = _branchIds(orderData);
    final branchLabel = branchIds.isEmpty
        ? 'Unassigned branch'
        : branchIds.map(branchFilter.getBranchName).join(', ');
    final customer = _firstNonEmpty([
      orderData['customerName'],
      orderData['customer_name'],
      item.metadata['customer'],
      'Customer',
    ]);
    final phone = _firstNonEmpty([
      orderData['customerPhone'],
      orderData['phone'],
      orderData['phoneNumber'],
      item.metadata['phone'],
    ]);
    final address = OrderAddressFormatter.fromOrder(orderData);
    final notes = _firstNonEmpty([
      orderData['assignmentNotes'],
      orderData['autoAssignError'],
      item.metadata['notes'],
      'No rider assigned yet',
    ]);
    final timestamp = _date(orderData['timestamp']);
    final age = timestamp == null
        ? (item.metadata['assignmentAgeMinutes']?.toString() ?? '--')
        : '${TimeUtils.nowQatar().difference(timestamp).inMinutes}';
    final source = AggregatorService.sourceFromOrder(orderData);
    final sourceLabel = source == 'app' ? '' : source;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
      contentPadding: const EdgeInsets.fromLTRB(22, 14, 22, 6),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      title: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: colors.warning.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.delivery_dining_rounded, color: colors.warning),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Rider assignment needed',
              style: TextStyle(
                color: colors.textPrimary,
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
              'Order #$orderLabel has been waiting $age min without a rider.',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 14),
            _InfoRow(icon: Icons.storefront_rounded, label: branchLabel),
            _InfoRow(icon: Icons.person_rounded, label: customer),
            if (phone.isNotEmpty)
              _InfoRow(icon: Icons.phone_rounded, label: phone),
            _InfoRow(icon: Icons.location_on_rounded, label: address),
            if (sourceLabel.isNotEmpty)
              _InfoRow(icon: Icons.hub_rounded, label: 'Source: $sourceLabel'),
            _InfoRow(icon: Icons.info_outline_rounded, label: notes),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.pop(context, _ManualAssignmentReminderAction.later),
          child: const Text('Remind Later'),
        ),
        OutlinedButton.icon(
          onPressed: () => Navigator.pop(
            context,
            _ManualAssignmentReminderAction.cancelOrder,
          ),
          icon: const Icon(Icons.cancel_outlined, size: 18),
          label: const Text('Cancel Order'),
          style: OutlinedButton.styleFrom(foregroundColor: colors.danger),
        ),
        ElevatedButton.icon(
          onPressed: () => Navigator.pop(
            context,
            _ManualAssignmentReminderAction.assignNow,
          ),
          icon: const Icon(Icons.person_pin_circle_rounded, size: 18),
          label: const Text('Assign Now'),
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: AppThemeColors.readableOn(colors.primary),
          ),
        ),
      ],
    );
  }

  static List<String> _branchIds(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    if (raw is Iterable) {
      return raw
          .map((entry) => entry.toString().trim())
          .where((entry) => entry.isNotEmpty)
          .toList();
    }
    return const [];
  }

  static DateTime? _date(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  static String _firstNonEmpty(List<dynamic> values) {
    for (final value in values) {
      final clean = value?.toString().trim() ?? '';
      if (clean.isNotEmpty) return clean;
    }
    return '';
  }
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;

  const _InfoRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: colors.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
