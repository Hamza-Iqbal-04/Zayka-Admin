import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/inventory/inventory_service.dart';
import '../../services/pos/offline_pos_sync_service.dart';

class InventoryDiagnosticsScreen extends StatefulWidget {
  const InventoryDiagnosticsScreen({super.key});

  @override
  State<InventoryDiagnosticsScreen> createState() =>
      _InventoryDiagnosticsScreenState();
}

class _InventoryDiagnosticsScreenState
    extends State<InventoryDiagnosticsScreen> {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final InventoryService _inventoryService = InventoryService();
  final OfflinePosSyncService _offlinePosSyncService = OfflinePosSyncService();
  bool _initialized = false;
  Future<_InventoryDiagnosticsData>? _future;
  Future<_PosOperationalDiagnosticsData>? _posFuture;
  final Set<String> _repairing = <String>{};
  final Set<String> _repairingPos = <String>{};
  String? _lastBranchKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final effectiveBranch =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    final key = effectiveBranch ?? 'all::${userScope.branchIds.join('|')}';
    if (!_initialized || _lastBranchKey != key) {
      _initialized = true;
      _lastBranchKey = key;
      _future = _load();
      _posFuture = _loadPos();
    }
  }

  @override
  void dispose() {
    _offlinePosSyncService.dispose();
    super.dispose();
  }

  Future<_InventoryDiagnosticsData> _load() async {
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final branchId =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    final allowedBranches =
        branchId == null ? userScope.branchIds.toSet() : <String>{branchId};
    final snap = await _db
        .collectionGroup('inventoryOperations')
        .orderBy('updatedAt', descending: true)
        .limit(200)
        .get()
        .catchError(
            (_) => _db.collectionGroup('inventoryOperations').limit(200).get());
    final rows = <_InventoryOperationRow>[];
    final seenOrderIds = <String>{};
    final summary = <String, int>{
      'queued': 0,
      'reserved': 0,
      'failed': 0,
      'applied_with_warnings': 0,
      'staleReservations': 0,
      'repairable': 0,
    };

    // Inspect V2 pos_inventory_outbox jobs scoped by branch when selected.
    Query<Map<String, dynamic>> outboxQuery =
        _db.collection('pos_inventory_outbox');
    if (branchId != null && branchId.isNotEmpty) {
      outboxQuery = outboxQuery.where('branchIds', arrayContains: branchId);
    }
    final outboxSnap = await outboxQuery
        .limit(150)
        .get()
        .catchError((_) => _db.collection('pos_inventory_outbox').limit(150).get());

    for (final doc in outboxSnap.docs) {
      final data = doc.data();
      final branches = _stringList(data['branchIds']);
      if (branches.isNotEmpty &&
          allowedBranches.isNotEmpty &&
          !branches.any(allowedBranches.contains)) {
        continue;
      }
      final status = data['status']?.toString() ?? 'pending';
      if (status == 'completed' || status == 'skipped_feature_disabled') {
        continue;
      }
      final orderId = data['orderId']?.toString() ?? doc.id;
      seenOrderIds.add(orderId);
      final normalizedStatus =
          (status == 'pending' || status == 'retry_scheduled')
              ? 'queued'
              : status;
      final warnings = _stringList(data['warnings']);
      final repairable = status == 'failed' ||
          status == 'pending_review' ||
          status == 'retry_scheduled';
      if (summary.containsKey(normalizedStatus)) {
        summary[normalizedStatus] = summary[normalizedStatus]! + 1;
      }
      if (warnings.isNotEmpty) {
        summary['applied_with_warnings'] =
            summary['applied_with_warnings']! + 1;
      }
      if (repairable) summary['repairable'] = summary['repairable']! + 1;
      rows.add(_InventoryOperationRow.fromMap({
        'path': doc.reference.path,
        'orderId': orderId,
        'branchIds': branches,
        'batchKey': 'outbox:${data['action'] ?? 'deduct'}',
        'status': normalizedStatus,
        'reservationStatus': status,
        'retryable': repairable,
        'stale': status == 'processing' &&
            _ageMs(data['updatedAt']) >
                const Duration(minutes: 15).inMilliseconds,
        'repairable': repairable,
        'movementCount': (data['attempts'] is num) ? data['attempts'] : 0,
        'warnings': warnings,
        'errorMessage':
            data['lastError']?.toString() ?? data['errorMessage']?.toString() ?? '',
        'lineIds': _stringList(data['lineIds']),
      }));
      if (rows.length >= 75) break;
    }

    for (final doc in snap.docs) {
      final data = doc.data();
      final docOrderId = data['orderId']?.toString() ??
          doc.reference.parent.parent?.id ??
          '';
      if (docOrderId.isNotEmpty && seenOrderIds.contains(docOrderId)) {
        continue;
      }
      final branches = _stringList(data['branchIds']);
      if (branches.isNotEmpty &&
          allowedBranches.isNotEmpty &&
          !branches.any(allowedBranches.contains)) {
        continue;
      }
      final status = data['status']?.toString() ??
          (data['applied'] == true ? 'applied' : 'queued');
      final reservationStatus = data['reservationStatus']?.toString() ?? '';
      final warnings = _stringList(data['warnings']);
      final stale = reservationStatus == 'reserved' &&
          _ageMs(data['reservationAppliedAt'] ?? data['updatedAt']) >
              const Duration(hours: 1).inMilliseconds;
      final repairable =
          status == 'failed' || stale || data['retryable'] == true;
      if (summary.containsKey(status)) {
        summary[status] = summary[status]! + 1;
      }
      if (reservationStatus == 'reserved') {
        summary['reserved'] = summary['reserved']! + 1;
      }
      if (warnings.isNotEmpty) {
        summary['applied_with_warnings'] =
            summary['applied_with_warnings']! + 1;
      }
      if (stale) {
        summary['staleReservations'] = summary['staleReservations']! + 1;
      }
      if (repairable) summary['repairable'] = summary['repairable']! + 1;
      if (status == 'applied' && warnings.isEmpty && !stale) continue;

      rows.add(_InventoryOperationRow.fromMap({
        'path': doc.reference.path,
        'orderId': data['orderId']?.toString() ??
            doc.reference.parent.parent?.id ??
            '',
        'branchIds': branches,
        'batchKey': data['batchKey']?.toString() ?? doc.id,
        'status': status,
        'reservationStatus': reservationStatus,
        'retryable': data['retryable'] != false,
        'stale': stale,
        'repairable': repairable,
        'movementCount': (data['movementIds'] is List)
            ? (data['movementIds'] as List).length
            : data['movementCount'] ?? 0,
        'warnings': warnings,
        'errorMessage': data['errorMessage']?.toString() ?? '',
        'lineIds': _stringList(data['lineIds']),
      }));
      if (rows.length >= 75) break;
    }
    return _InventoryDiagnosticsData(summary: summary, items: rows);
  }

  Future<_PosOperationalDiagnosticsData> _loadPos() async {
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final branchId =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    final allowedBranches =
        branchId == null ? userScope.branchIds.toSet() : <String>{branchId};
    final rows = <_PosOperationalRow>[];
    final summary = <String, int>{
      'queued': 0,
      'reserved': 0,
      'failed': 0,
      'applied_with_warnings': 0,
      'staleReservations': 0,
      'repairable': 0,
    };

    Query<Map<String, dynamic>> opsQuery = _db
        .collection('pos_client_operations')
        .where('syncStatus', whereIn: ['pending', 'failed', 'conflict']);
    if (branchId != null && branchId.isNotEmpty) {
      opsQuery = opsQuery.where('branchIds', arrayContains: branchId);
    }
    final operations = await opsQuery.limit(75).get().catchError((_) => _db
        .collection('pos_client_operations')
        .where('syncStatus', whereIn: ['pending', 'failed', 'conflict'])
        .limit(75)
        .get());
    for (final doc in operations.docs) {
      final data = doc.data();
      final branches = _stringList(data['branchIds']);
      if (branches.isNotEmpty &&
          allowedBranches.isNotEmpty &&
          !branches.any(allowedBranches.contains)) {
        continue;
      }
      final status = data['syncStatus']?.toString() ?? 'pending';
      summary[status == 'pending' ? 'queued' : 'failed'] =
          (summary[status == 'pending' ? 'queued' : 'failed'] ?? 0) + 1;
      summary['repairable'] = summary['repairable']! + 1;
      final orderIds = _stringList(data['orderIds']);
      rows.add(_PosOperationalRow.fromMap({
        'type': status == 'conflict' ? 'pos_sync_conflict' : 'pos_sync_pending',
        'severity': status == 'pending' ? 'info' : 'warning',
        'message':
            '${data['type'] ?? 'POS operation'} is ${status}. ${data['conflictReason'] ?? data['lastError'] ?? ''}',
        'branchId': branches.isEmpty ? '' : branches.first,
        'orderId': orderIds.isEmpty ? '' : orderIds.first,
        'repairAction': 'sync_pos_operation',
        'repairable': true,
      }));
    }

    Query<Map<String, dynamic>> ordersQuery = _db
        .collection(AppConstants.collectionOrders)
        .where('offlineSyncStatus',
            whereIn: ['pending_upload', 'failed', 'conflict']);
    if (branchId != null && branchId.isNotEmpty) {
      ordersQuery = ordersQuery.where('branchIds', arrayContains: branchId);
    }
    final orderSnap = await ordersQuery.limit(75).get().catchError((_) => _db
        .collection(AppConstants.collectionOrders)
        .where('offlineSyncStatus',
            whereIn: ['pending_upload', 'failed', 'conflict'])
        .limit(75)
        .get());
    for (final doc in orderSnap.docs) {
      final data = doc.data();
      final branches = _stringList(data['branchIds']);
      if (branches.isNotEmpty &&
          allowedBranches.isNotEmpty &&
          !branches.any(allowedBranches.contains)) {
        continue;
      }
      summary['queued'] = summary['queued']! + 1;
      summary['repairable'] = summary['repairable']! + 1;
      rows.add(_PosOperationalRow.fromMap({
        'type': 'offline_order_pending',
        'severity':
            data['offlineSyncStatus'] == 'conflict' ? 'warning' : 'info',
        'message': 'Order ${doc.id} is waiting for offline POS reconciliation.',
        'branchId': branches.isEmpty ? '' : branches.first,
        'tableId': data['tableId']?.toString() ?? '',
        'tableName': data['tableName']?.toString() ?? '',
        'orderId': doc.id,
        'repairAction': 'sync_pos_operation',
        'repairable': true,
      }));
    }

    return _PosOperationalDiagnosticsData(summary: summary, items: rows);
  }

  void _refresh() {
    setState(() {
      _future = _load();
      _posFuture = _loadPos();
    });
  }

  Future<void> _repairPos(_PosOperationalRow row) async {
    final key =
        '${row.type}:${row.branchId}:${row.tableId}:${row.sessionId}:${row.orderId}';
    if (_repairingPos.contains(key)) return;

    final userScope = context.read<UserScopeService>();
    if (!userScope.isSuperAdmin && !userScope.isDevAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Diagnostic repairs are restricted to super administrators.')),
      );
      return;
    }

    setState(() => _repairingPos.add(key));
    try {
      final branchIds = row.branchId.isNotEmpty
          ? <String>[row.branchId]
          : userScope.branchIds;
      await _offlinePosSyncService.reconcilePendingOrders(
        branchIds: branchIds,
        performedBy: userScope.userEmail.isNotEmpty
            ? userScope.userEmail
            : userScope.displayName,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('POS state rechecked.')),
      );
      _refresh();
    } catch (error) {
      if (!mounted) return;
      await showAppErrorDialog(context, Exception(_friendlyError(error)));
    } finally {
      if (mounted) setState(() => _repairingPos.remove(key));
    }
  }

  Future<void> _repair(_InventoryOperationRow row) async {
    if (_repairing.contains(row.path)) return;
    final userScope = context.read<UserScopeService>();
    if (!userScope.isSuperAdmin && !userScope.isDevAdmin) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Diagnostic repairs are restricted to super administrators.')),
      );
      return;
    }

    final branchId = row.branchIds.isNotEmpty ? row.branchIds.first : '';
    if (row.orderId.isEmpty || branchId.isEmpty) {
      await showAppErrorDialog(
        context,
        Exception(
            'This inventory operation is missing order or branch details.'),
      );
      return;
    }

    final bool? shouldRepair = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Confirm Repair'),
          content: const Text(
            'WARNING: Forcing a repair will attempt to deduct stock for this order again. '
            'Please verify that no partial deductions have already occurred, otherwise this may lead to double-deductions. '
            'Are you sure you want to proceed?'
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Force Repair', style: TextStyle(color: Colors.red)),
            ),
          ],
        );
      },
    );

    if (shouldRepair != true) return;

    setState(() => _repairing.add(row.path));
    try {
      // Retry via server outbox queue first when an outbox job exists (supports
      // failed/retry_scheduled/pending jobs cleanly without client race conditions).
      final outboxRef = _db.collection('pos_inventory_outbox').doc(row.orderId);
      final outboxSnap = await outboxRef.get();
      if (outboxSnap.exists) {
        await outboxRef.set({
          'status': 'pending',
          'attempts': 0,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } else {
        await _inventoryService.deductForOrder(
          orderId: row.orderId,
          branchIds: <String>[branchId],
          recordedBy: userScope.userEmail.isNotEmpty
              ? userScope.userEmail
              : userScope.displayName,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Inventory operation requeued / rechecked.')),
      );
      _refresh();
    } catch (error) {
      if (!mounted) return;
      await showAppErrorDialog(
        context,
        Exception(_friendlyError(error)),
      );
    } finally {
      if (mounted) setState(() => _repairing.remove(row.path));
    }
  }

  String _friendlyError(Object error) {
    final message = error.toString().trim();
    return message.isEmpty
        ? 'Inventory diagnostics could not complete. Please retry.'
        : message;
  }

  List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((entry) => entry.toString().trim())
          .where((entry) => entry.isNotEmpty)
          .toSet()
          .toList(growable: false);
    }
    final clean = value?.toString().trim() ?? '';
    return clean.isEmpty ? const <String>[] : <String>[clean];
  }

  int _ageMs(dynamic value) {
    DateTime? date;
    if (value is Timestamp) date = value.toDate();
    if (value is DateTime) date = value;
    if (value is num && value > 0) {
      date = DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    if (date == null) return 0;
    return DateTime.now().difference(date).inMilliseconds;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final canRepair = userScope.isSuperAdmin || userScope.isDevAdmin;
    final effectiveBranch =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    final branchKey =
        effectiveBranch ?? 'all::${userScope.branchIds.join('|')}';
    if (_lastBranchKey != branchKey) {
      _lastBranchKey = branchKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _refresh();
      });
    }

    return FutureBuilder<_InventoryDiagnosticsData>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const QoreAnalyticsSkeleton(showChart: false, tableRows: 6);
        }
        if (snapshot.hasError) {
          return _DiagnosticsMessage(
            icon: Icons.warning_amber_rounded,
            title: 'Diagnostics unavailable',
            message:
                'Inventory operation health could not be loaded. Please retry.',
            actionLabel: 'Retry',
            onAction: _refresh,
          );
        }

        final data = snapshot.data ?? _InventoryDiagnosticsData.empty();
        return RefreshIndicator(
          onRefresh: () async => _refresh(),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
            children: [
              _Header(
                branchLabel: effectiveBranch == null
                    ? 'All assigned branches'
                    : branchFilter.getBranchName(effectiveBranch),
                onRefresh: _refresh,
              ),
              const SizedBox(height: 16),
              _SummaryGrid(summary: data.summary),
              const SizedBox(height: 16),
              _PosOperationalDiagnosticsSection(
                future: _posFuture ?? Future.value(_PosOperationalDiagnosticsData.empty()),
                repairingKeys: _repairingPos,
                canRepair: canRepair,
                onRetry: _refresh,
                onRepair: _repairPos,
              ),
              const SizedBox(height: 16),
              Text(
                'Inventory operations',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              if (data.items.isEmpty)
                const _DiagnosticsMessage(
                  icon: Icons.verified_outlined,
                  title: 'No inventory operations need attention',
                  message:
                      'Queued deductions, reservations, and warning rows are healthy for the selected branch scope.',
                )
              else
                ...data.items.map(
                  (row) => _OperationCard(
                    row: row,
                    isRepairing: _repairing.contains(row.path),
                    onRepair:
                        (canRepair && row.repairable) ? () => _repair(row) : null,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  final String branchLabel;
  final VoidCallback onRefresh;

  const _Header({
    required this.branchLabel,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.dividerColor.withOpacity(0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.health_and_safety_outlined,
              color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'POS inventory diagnostics',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  branchLabel,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.textTheme.bodySmall?.color?.withOpacity(0.68),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Refresh diagnostics',
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
    );
  }
}

class _SummaryGrid extends StatelessWidget {
  final Map<String, int> summary;

  const _SummaryGrid({required this.summary});

  @override
  Widget build(BuildContext context) {
    final entries = <MapEntry<String, String>>[
      const MapEntry('queued', 'Queued'),
      const MapEntry('reserved', 'Reserved'),
      const MapEntry('failed', 'Failed'),
      const MapEntry('applied_with_warnings', 'Warnings'),
      const MapEntry('staleReservations', 'Stale reservations'),
      const MapEntry('repairable', 'Repairable'),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 900 ? 3 : 2;
        return GridView.count(
          crossAxisCount: columns,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: columns == 3 ? 3.2 : 2.8,
          children: entries
              .map((entry) => _SummaryTile(
                    label: entry.value,
                    value: summary[entry.key] ?? 0,
                    keyName: entry.key,
                  ))
              .toList(),
        );
      },
    );
  }
}

class _SummaryTile extends StatelessWidget {
  final String label;
  final int value;
  final String keyName;

  const _SummaryTile({
    required this.label,
    required this.value,
    required this.keyName,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isRisk = keyName == 'failed' ||
        keyName == 'staleReservations' ||
        keyName == 'repairable';
    final color = isRisk ? Colors.orange.shade700 : theme.colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Text(
            '$value',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w900,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _OperationCard extends StatelessWidget {
  final _InventoryOperationRow row;
  final bool isRepairing;
  final VoidCallback? onRepair;

  const _OperationCard({
    required this.row,
    required this.isRepairing,
    required this.onRepair,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = _statusColor(row.status, theme);
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _StatusPill(label: row.status, color: statusColor),
              if (row.reservationStatus.isNotEmpty) ...[
                const SizedBox(width: 8),
                _StatusPill(
                  label: row.reservationStatus,
                  color: Colors.blueGrey,
                ),
              ],
              if (row.stale) ...[
                const SizedBox(width: 8),
                const _StatusPill(label: 'stale', color: Colors.orange),
              ],
              const Spacer(),
              if (onRepair != null)
                FilledButton.icon(
                  onPressed: isRepairing ? null : onRepair,
                  icon: isRepairing
                      ? const SizedBox(
                          height: 16,
                          width: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.build_outlined, size: 18),
                  label: Text(isRepairing ? 'Repairing' : 'Repair'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            row.orderId.isEmpty ? 'Order unavailable' : 'Order ${row.orderId}',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            [
              if (row.branchIds.isNotEmpty)
                'Branches ${row.branchIds.join(', ')}',
              if (row.batchKey.isNotEmpty) 'Batch ${row.batchKey}',
              '${row.lineIds.length} line(s)',
              '${row.movementCount.toStringAsFixed(0)} movement(s)',
            ].join(' • '),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.textTheme.bodySmall?.color?.withOpacity(0.68),
            ),
          ),
          if (row.errorMessage.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              row.errorMessage,
              style: theme.textTheme.bodySmall?.copyWith(
                color: Colors.red.shade700,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (row.warnings.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: row.warnings
                  .map((warning) => Chip(
                        label: Text(warning),
                        visualDensity: VisualDensity.compact,
                      ))
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }

  Color _statusColor(String status, ThemeData theme) {
    return switch (status) {
      'failed' => Colors.red,
      'queued' => Colors.orange,
      'running' => Colors.blue,
      'applied' => Colors.green,
      'skipped' => Colors.blueGrey,
      _ => theme.colorScheme.primary,
    };
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusPill({
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w800,
          fontSize: 12,
        ),
      ),
    );
  }
}

class _DiagnosticsMessage extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _DiagnosticsMessage({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: theme.dividerColor.withOpacity(0.35)),
      ),
      child: Column(
        children: [
          Icon(icon, size: 44, color: theme.colorScheme.primary),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.textTheme.bodyMedium?.color?.withOpacity(0.68),
            ),
          ),
          if (onAction != null && actionLabel != null) ...[
            const SizedBox(height: 14),
            OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}

class _PosOperationalDiagnosticsSection extends StatelessWidget {
  final Future<_PosOperationalDiagnosticsData> future;
  final Set<String> repairingKeys;
  final bool canRepair;
  final VoidCallback onRetry;
  final Future<void> Function(_PosOperationalRow row) onRepair;

  const _PosOperationalDiagnosticsSection({
    required this.future,
    required this.repairingKeys,
    required this.canRepair,
    required this.onRetry,
    required this.onRepair,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FutureBuilder<_PosOperationalDiagnosticsData>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const _DiagnosticsMessage(
            icon: Icons.point_of_sale_outlined,
            title: 'Checking POS operations',
            message:
                'Register, table, payment, KDS, and inventory recovery checks are loading.',
          );
        }
        if (snapshot.hasError) {
          return _DiagnosticsMessage(
            icon: Icons.warning_amber_rounded,
            title: 'POS diagnostics unavailable',
            message: 'POS operation health could not be loaded. Please retry.',
            actionLabel: 'Retry',
            onAction: onRetry,
          );
        }
        final data = snapshot.data ?? _PosOperationalDiagnosticsData.empty();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'POS operational health',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            _SummaryGrid(summary: data.summary),
            const SizedBox(height: 8),
            if (data.items.isEmpty)
              const _DiagnosticsMessage(
                icon: Icons.verified_outlined,
                title: 'No POS recovery issues found',
                message:
                    'Tables, registers, payments, KDS, and POS inventory operations look healthy for this branch scope.',
              )
            else
              ...data.items.map((row) {
                final key =
                    '${row.type}:${row.branchId}:${row.tableId}:${row.sessionId}:${row.orderId}';
                return _PosOperationalCard(
                  row: row,
                  isRepairing: repairingKeys.contains(key),
                  onRepair: (canRepair && row.repairable) ? () => onRepair(row) : null,
                );
              }),
          ],
        );
      },
    );
  }
}

class _PosOperationalCard extends StatelessWidget {
  final _PosOperationalRow row;
  final bool isRepairing;
  final VoidCallback? onRepair;

  const _PosOperationalCard({
    required this.row,
    required this.isRepairing,
    required this.onRepair,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWarning = row.severity == 'warning';
    final color = isWarning ? Colors.orange : theme.colorScheme.primary;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isWarning ? Icons.warning_amber_rounded : Icons.info_outline,
            color: color,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(row.message, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
          if (onRepair != null)
            TextButton.icon(
              onPressed: isRepairing ? null : onRepair,
              icon: isRepairing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.build_circle_outlined),
              label: Text(isRepairing ? 'Repairing' : 'Repair'),
            ),
        ],
      ),
    );
  }
}

class _InventoryDiagnosticsData {
  final Map<String, int> summary;
  final List<_InventoryOperationRow> items;

  const _InventoryDiagnosticsData({
    required this.summary,
    required this.items,
  });

  factory _InventoryDiagnosticsData.empty() {
    return const _InventoryDiagnosticsData(summary: {}, items: []);
  }
}

class _PosOperationalDiagnosticsData {
  final Map<String, int> summary;
  final List<_PosOperationalRow> items;

  const _PosOperationalDiagnosticsData({
    required this.summary,
    required this.items,
  });

  factory _PosOperationalDiagnosticsData.empty() {
    return const _PosOperationalDiagnosticsData(summary: {}, items: []);
  }
}

class _PosOperationalRow {
  final String type;
  final String severity;
  final String message;
  final String branchId;
  final String tableId;
  final String tableName;
  final String orderId;
  final String sessionId;
  final String repairAction;
  final bool repairable;

  const _PosOperationalRow({
    required this.type,
    required this.severity,
    required this.message,
    required this.branchId,
    required this.tableId,
    required this.tableName,
    required this.orderId,
    required this.sessionId,
    required this.repairAction,
    required this.repairable,
  });

  String get title {
    switch (type) {
      case 'expired_seating_hold':
        return 'Expired seating hold';
      case 'stale_occupied_table':
        return 'Table needs reconciliation';
      case 'paid_not_served_order':
        return 'Paid order still in kitchen';
      case 'served_unpaid_order':
        return 'Served order needs payment';
      case 'stale_register_session':
        return 'Stale register session';
      case 'failed_inventory_operation':
        return 'Inventory deduction needs repair';
      default:
        return 'POS health notice';
    }
  }

  factory _PosOperationalRow.fromMap(Map<String, dynamic> map) {
    return _PosOperationalRow(
      type: map['type']?.toString() ?? '',
      severity: map['severity']?.toString() ?? 'info',
      message: map['message']?.toString() ?? 'POS state needs attention.',
      branchId: map['branchId']?.toString() ?? '',
      tableId: map['tableId']?.toString() ?? '',
      tableName: map['tableName']?.toString() ?? '',
      orderId: map['orderId']?.toString() ?? '',
      sessionId: map['sessionId']?.toString() ?? '',
      repairAction: map['repairAction']?.toString() ?? '',
      repairable: map['repairable'] == true,
    );
  }
}

class _InventoryOperationRow {
  final String path;
  final String orderId;
  final List<String> branchIds;
  final String batchKey;
  final String status;
  final String reservationStatus;
  final bool retryable;
  final bool stale;
  final bool repairable;
  final double movementCount;
  final List<String> warnings;
  final String errorMessage;
  final List<String> lineIds;

  const _InventoryOperationRow({
    required this.path,
    required this.orderId,
    required this.branchIds,
    required this.batchKey,
    required this.status,
    required this.reservationStatus,
    required this.retryable,
    required this.stale,
    required this.repairable,
    required this.movementCount,
    required this.warnings,
    required this.errorMessage,
    required this.lineIds,
  });

  factory _InventoryOperationRow.fromMap(Map<String, dynamic> map) {
    List<String> stringList(dynamic value) {
      if (value is Iterable) {
        return value
            .map((entry) => entry.toString().trim())
            .where((entry) => entry.isNotEmpty)
            .toList();
      }
      final clean = value?.toString().trim() ?? '';
      return clean.isEmpty ? const [] : [clean];
    }

    return _InventoryOperationRow(
      path: map['path']?.toString() ?? '',
      orderId: map['orderId']?.toString() ?? '',
      branchIds: stringList(map['branchIds']),
      batchKey: map['batchKey']?.toString() ?? '',
      status: map['status']?.toString() ?? 'unknown',
      reservationStatus: map['reservationStatus']?.toString() ?? '',
      retryable: map['retryable'] != false,
      stale: map['stale'] == true,
      repairable: map['repairable'] == true,
      movementCount: map['movementCount'] is num
          ? (map['movementCount'] as num).toDouble()
          : 0,
      warnings: stringList(map['warnings']),
      errorMessage: map['errorMessage']?.toString() ?? '',
      lineIds: stringList(map['lineIds']),
    );
  }
}
