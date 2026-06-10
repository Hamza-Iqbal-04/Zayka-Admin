import 'dart:async';
import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../Screens/pos/QrBillRequestDialog.dart';
import '../Screens/pos/TableOrdersDialog.dart';
import '../main.dart';
import '../services/core/app_feature_service.dart';
import '../services/core/critical_modal_service.dart';
import '../services/core/feature_access_matrix.dart';
import '../services/pos/pos_service.dart';
import '../services/qr/qr_token_service.dart';
import 'AppErrorDialog.dart';
import 'BranchFilterService.dart';

class QrServiceRequestNotificationService with ChangeNotifier {
  static const int _maxSeenIds = 250;
  static const int _maxBacklogAgeMs = 15 * 60 * 1000;

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final QrTokenService _qrService = QrTokenService();
  final List<StreamSubscription> _subscriptions = [];
  final Queue<String> _queue = Queue<String>();
  final Set<String> _seenRequestIds = LinkedHashSet<String>();

  UserScopeService? _scopeService;
  AppFeatureService? _featureService;
  CriticalModalService? _criticalModalService;
  BranchFilterService? _branchFilterService;
  GlobalKey<NavigatorState>? _navigatorKey;
  VoidCallback? _scopeListener;
  VoidCallback? _featureListener;
  VoidCallback? _branchFilterListener;
  VoidCallback? _criticalUnlockCancel;
  List<String> _lastBranchIds = const [];
  bool? _lastQrEnabled;
  bool _isDialogOpen = false;
  bool _isProcessingQueue = false;

  void init(
    UserScopeService scopeService,
    GlobalKey<NavigatorState> key, {
    AppFeatureService? featureService,
    CriticalModalService? criticalModalService,
    BranchFilterService? branchFilterService,
  }) {
    _navigatorKey = key;
    _criticalUnlockCancel?.call();
    _criticalUnlockCancel = null;
    final previousFeatureService = _featureService;
    _scopeService = scopeService;
    _featureService = featureService;
    _criticalModalService = criticalModalService;

    final previousBranchFilterService = _branchFilterService;
    _branchFilterService = branchFilterService;

    if (_scopeListener != null) {
      scopeService.removeListener(_scopeListener!);
    }
    _scopeListener = () => _onScopeChanged(scopeService);
    scopeService.addListener(_scopeListener!);

    if (_featureListener != null && previousFeatureService != null) {
      previousFeatureService.removeListener(_featureListener!);
    }
    if (featureService != null) {
      _featureListener = () => _onFeatureChanged(scopeService);
      featureService.addListener(_featureListener!);
    }

    if (_branchFilterListener != null && previousBranchFilterService != null) {
      previousBranchFilterService.removeListener(_branchFilterListener!);
    }
    if (branchFilterService != null) {
      _branchFilterListener = () => _onBranchFilterChanged(scopeService);
      branchFilterService.addListener(_branchFilterListener!);
    }

    _startListeners(scopeService);
  }

  void _onBranchFilterChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;
    debugPrint(
        '🔄 QR notification branch filter changed, restarting listener...');
    _startListeners(scopeService);
  }

  @override
  void dispose() {
    reset();
    super.dispose();
  }

  void reset() {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    if (_scopeService != null && _scopeListener != null) {
      _scopeService!.removeListener(_scopeListener!);
    }
    if (_featureService != null && _featureListener != null) {
      _featureService!.removeListener(_featureListener!);
    }
    if (_branchFilterService != null && _branchFilterListener != null) {
      _branchFilterService!.removeListener(_branchFilterListener!);
    }
    _scopeService = null;
    _featureService = null;
    _branchFilterService = null;
    _criticalModalService = null;
    _criticalUnlockCancel?.call();
    _criticalUnlockCancel = null;
    _scopeListener = null;
    _featureListener = null;
    _branchFilterListener = null;
    _queue.clear();
    _seenRequestIds.clear();
    _isDialogOpen = false;
    _isProcessingQueue = false;
    _lastBranchIds = const [];
    _lastQrEnabled = null;
  }

  void _onScopeChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;
    final nextBranchIds = List<String>.from(scopeService.branchIds)..sort();
    if (_sameBranchIds(_lastBranchIds, nextBranchIds)) return;
    _startListeners(scopeService);
  }

  void _onFeatureChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;
    final enabled = _qrOrderingEnabled(scopeService);
    if (_lastQrEnabled == enabled) return;
    _startListeners(scopeService);
  }

  bool _sameBranchIds(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _startListeners(UserScopeService scopeService) {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();

    final branchFilter = _branchFilterService;
    final activeBranchIds = branchFilter != null
        ? branchFilter.getFilterBranchIds(scopeService.branchIds)
        : scopeService.branchIds;

    _lastBranchIds = List<String>.from(activeBranchIds)..sort();
    _lastQrEnabled = _qrOrderingEnabled(scopeService);
    if (_lastQrEnabled != true) {
      _queue.clear();
      _isDialogOpen = false;
      _isProcessingQueue = false;
      return;
    }

    try {
      if (_lastBranchIds.isEmpty) {
        if (!scopeService.isSuperAdmin) return;
        _subscriptions.add(
          _db
              .collection('qr_service_requests')
              .where('status', isEqualTo: 'pending')
              .snapshots()
              .listen(
                (snapshot) => _handleSnapshot(snapshot, scopeService),
                onError: (error) => debugPrint(
                  'QR request listener error: $error',
                ),
              ),
        );
        return;
      }

      for (final branchId in _lastBranchIds) {
        _subscriptions.add(
          _db
              .collection('qr_service_requests')
              .where('branchIds', arrayContains: branchId)
              .where('status', isEqualTo: 'pending')
              .snapshots()
              .listen(
                (snapshot) => _handleSnapshot(snapshot, scopeService),
                onError: (error) => debugPrint(
                  'QR request listener error: $error',
                ),
              ),
        );
      }
    } catch (e) {
      debugPrint('QR request listener failed to start: $e');
    }
  }

  bool _qrOrderingEnabled(UserScopeService scopeService) {
    final features = _featureService;
    if (features == null) return true;
    return FeatureAccessMatrix.isPosSubFeatureAllowed(
      features,
      'qr_ordering',
      isDevAdmin: false,
    );
  }

  void _handleSnapshot(
    QuerySnapshot<Map<String, dynamic>> snapshot,
    UserScopeService scopeService,
  ) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final change in snapshot.docChanges) {
      if (change.type != DocumentChangeType.added) continue;
      final requestId = change.doc.id;
      final data = change.doc.data() ?? <String, dynamic>{};
      if ((data['status'] ?? '').toString() != 'pending') continue;
      if (_seenRequestIds.contains(requestId)) continue;

      final createdAtMs = _createdAtMs(data);
      final isStaleBacklog =
          createdAtMs > 0 && (nowMs - createdAtMs) > _maxBacklogAgeMs;
      if (isStaleBacklog) {
        _markSeen(requestId);
        continue;
      }

      _markSeen(requestId);
      _queue.add(requestId);
      _processQueue(scopeService);
    }
  }

  void _markSeen(String requestId) {
    if (_seenRequestIds.length >= _maxSeenIds) {
      _seenRequestIds.remove(_seenRequestIds.first);
    }
    _seenRequestIds.add(requestId);
  }

  int _createdAtMs(Map<String, dynamic> data) {
    final rawMs = data['createdAtMs'];
    if (rawMs is num) return rawMs.toInt();
    final rawTs = data['createdAt'];
    if (rawTs is Timestamp) return rawTs.millisecondsSinceEpoch;
    return 0;
  }

  Future<void> _processQueue(UserScopeService scopeService) async {
    if (_isDialogOpen || _isProcessingQueue || _queue.isEmpty) return;
    if (!_qrOrderingEnabled(scopeService)) {
      _queue.clear();
      return;
    }
    if (_deferQueueForCriticalModal(scopeService)) return;
    _isProcessingQueue = true;
    final requestId = _queue.removeFirst();

    try {
      final snap =
          await _db.collection('qr_service_requests').doc(requestId).get();
      if (!snap.exists) return;
      final data = snap.data() ?? {};
      if ((data['status'] ?? '').toString() != 'pending') return;

      final context = _navigatorKey?.currentContext;
      if (context == null || !context.mounted) return;
      if (_deferQueueForCriticalModal(scopeService)) {
        if (!_queue.contains(requestId)) {
          _queue.addFirst(requestId);
        }
        return;
      }
      _isDialogOpen = true;

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _QrServiceRequestDialog(
          requestId: requestId,
          data: data,
          staffEmail: scopeService.userEmail,
          onAcknowledge: (actionContext, _) => _acknowledge(
            actionContext,
            requestId,
            scopeService.userEmail,
          ),
          onResolve: (actionContext, _) => _resolve(
            actionContext,
            requestId,
            scopeService.userEmail,
          ),
          onOpenTable: (actionContext, liveData) => _openTable(
            actionContext,
            requestId,
            liveData,
          ),
        ),
      );
    } catch (e) {
      debugPrint('QR request popup failed: $e');
    } finally {
      _isDialogOpen = false;
      _isProcessingQueue = false;
      if (_queue.isNotEmpty && _scopeService != null) {
        _processQueue(_scopeService!);
      }
    }
  }

  bool _deferQueueForCriticalModal(UserScopeService scopeService) {
    final critical = _criticalModalService;
    if (critical == null || !critical.blocksOperationalPopups) return false;
    _criticalUnlockCancel ??= critical.runAfterUnblocked(() {
      _criticalUnlockCancel = null;
      final latestScope = _scopeService ?? scopeService;
      _processQueue(latestScope);
    });
    debugPrint(
      '⏸️ QR service request popup queued until critical POS flow finishes.',
    );
    return true;
  }

  Future<void> _acknowledge(
    BuildContext context,
    String requestId,
    String staffEmail,
  ) async {
    try {
      await _qrService.readActionableRequest(requestId);
      await _qrService.acknowledgeServiceRequest(
        requestId: requestId,
        staffEmail: staffEmail,
      );
      if (context.mounted) Navigator.pop(context);
    } catch (e) {
      if (e is QrRequestAlreadyHandledException) {
        if (context.mounted) {
          Navigator.pop(context);
          _showAlreadyHandled(
              _navigatorKey?.currentContext ?? context, e.handledBy);
        }
        return;
      }
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Could not acknowledge: $e'));
      }
    }
  }

  Future<void> _resolve(
    BuildContext context,
    String requestId,
    String staffEmail,
  ) async {
    try {
      await _qrService.readActionableRequest(requestId,
          allowAcknowledged: true);
      await _qrService.resolveServiceRequest(
        requestId: requestId,
        staffEmail: staffEmail,
        resolution: 'resolved_from_global_popup',
      );
      if (context.mounted) Navigator.pop(context);
    } catch (e) {
      if (e is QrRequestAlreadyHandledException) {
        if (context.mounted) {
          Navigator.pop(context);
          _showAlreadyHandled(
              _navigatorKey?.currentContext ?? context, e.handledBy);
        }
        return;
      }
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Could not resolve: $e'));
      }
    }
  }

  Future<void> _openTable(
    BuildContext context,
    String requestId,
    Map<String, dynamic> data,
  ) async {
    final Map<String, dynamic> latestData;
    try {
      latestData = await _qrService.openServiceRequestTable(
        requestId: requestId,
      );
    } catch (e) {
      if (e is QrRequestAlreadyHandledException) {
        if (context.mounted) {
          Navigator.pop(context);
          _showAlreadyHandled(
            _navigatorKey?.currentContext ?? context,
            e.handledBy,
          );
        }
        return;
      }
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Could not open table: $e'));
      }
      return;
    }

    final openData = latestData.isEmpty ? data : latestData;
    final tableId = (openData['tableId'] ?? '').toString();
    final tableName = (openData['tableName'] ?? tableId).toString();
    final branchIds = _branchIdsFromData(openData);
    final isBill = (openData['type'] ?? '').toString() == 'request_bill';
    if (tableId.isEmpty || branchIds.isEmpty) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception('This QR request is missing table or branch details.'),
        );
      }
      return;
    }

    final navContext = _navigatorKey?.currentContext;
    if (context.mounted) Navigator.pop(context);
    if (navContext == null || !navContext.mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!navContext.mounted) return;
      showDialog<void>(
        context: navContext,
        builder: (tableContext) {
          if (isBill) {
            return QrBillRequestDialog(
              tableId: tableId,
              tableName: tableName,
              branchIds: branchIds,
              sourceRequestId: requestId,
              requestData: openData,
            );
          }
          return TableOrdersDialog(
            tableId: tableId,
            tableName: tableName,
            branchIds: branchIds,
            initialAction: TableOrdersInitialAction.none,
            sourceRequestId: requestId,
            onAddItems: () {
              final pos = navContext.read<PosService>();
              pos.clearCart();
              pos.loadTableContext(tableId, tableName, branchIds: branchIds);
              ScaffoldMessenger.of(navContext).showSnackBar(
                const SnackBar(content: Text('Table loaded in POS.')),
              );
            },
          );
        },
      );
    });
  }

  void _showAlreadyHandled(BuildContext context, String handledBy) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Already handled by $handledBy.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  List<String> _branchIdsFromData(Map<String, dynamic> data) {
    final raw = data['branchIds'];
    if (raw is Iterable) {
      return raw
          .map((branchId) => branchId.toString().trim())
          .where((branchId) => branchId.isNotEmpty)
          .toList();
    }
    final single = raw?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }
}

class _QrServiceRequestDialog extends StatefulWidget {
  final String requestId;
  final Map<String, dynamic> data;
  final String staffEmail;
  final Future<void> Function(BuildContext context, Map<String, dynamic> data)
      onAcknowledge;
  final Future<void> Function(BuildContext context, Map<String, dynamic> data)
      onResolve;
  final Future<void> Function(BuildContext context, Map<String, dynamic> data)
      onOpenTable;

  const _QrServiceRequestDialog({
    required this.requestId,
    required this.data,
    required this.staffEmail,
    required this.onAcknowledge,
    required this.onResolve,
    required this.onOpenTable,
  });

  @override
  State<_QrServiceRequestDialog> createState() =>
      _QrServiceRequestDialogState();
}

class _QrServiceRequestDialogState extends State<_QrServiceRequestDialog> {
  String? _busyAction;

  String get requestId => widget.requestId;
  Map<String, dynamic> get data => widget.data;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('qr_service_requests')
          .doc(requestId)
          .snapshots(),
      builder: (context, snapshot) {
        final liveData = snapshot.data?.data() ?? data;
        final status = (liveData['status'] ?? 'pending').toString();
        if (status != 'pending') {
          return _buildHandledDialog(context, liveData, status);
        }
        return _buildPendingDialog(context, liveData);
      },
    );
  }

  Widget _buildPendingDialog(
    BuildContext context,
    Map<String, dynamic> data,
  ) {
    final type = (data['type'] ?? 'call_waiter').toString();
    final tableName = (data['tableName'] ?? 'Table').toString();
    final message = (data['message'] ?? '').toString().trim();
    final createdAt = data['createdAt'] is Timestamp
        ? (data['createdAt'] as Timestamp).toDate()
        : DateTime.fromMillisecondsSinceEpoch(
            data['createdAtMs'] is num
                ? (data['createdAtMs'] as num).toInt()
                : 0,
          );
    final color = _colorForType(type);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(_iconForType(type), color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _labelForType(type),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tableName,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            Text(
              'Requested ${_ageLabel(createdAt)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (message.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(message),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busyAction == null
              ? () => _runAction(
                    'acknowledge',
                    () => widget.onAcknowledge(context, data),
                  )
              : null,
          child: _busyAction == 'acknowledge'
              ? const _SmallActionSpinner()
              : const Text('Acknowledge'),
        ),
        OutlinedButton.icon(
          onPressed: _busyAction == null
              ? () => _runAction(
                    'open',
                    () => widget.onOpenTable(context, data),
                  )
              : null,
          icon: _busyAction == 'open'
              ? const _SmallActionSpinner()
              : const Icon(Icons.table_bar_rounded, size: 18),
          label: Text(type == 'request_bill' ? 'Open Bill' : 'Open Table'),
        ),
        ElevatedButton.icon(
          onPressed: _busyAction == null
              ? () => _runAction(
                    'resolve',
                    () => widget.onResolve(context, data),
                  )
              : null,
          icon: _busyAction == 'resolve'
              ? const _SmallActionSpinner(color: Colors.white)
              : const Icon(Icons.check_rounded, size: 18),
          label: const Text('Resolve'),
          style: ElevatedButton.styleFrom(
            backgroundColor: color,
            foregroundColor: Colors.white,
          ),
        ),
      ],
    );
  }

  Future<void> _runAction(String action, Future<void> Function() task) async {
    if (_busyAction != null) return;
    setState(() => _busyAction = action);
    try {
      await task();
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  Widget _buildHandledDialog(
    BuildContext context,
    Map<String, dynamic> data,
    String status,
  ) {
    final handledBy = [
      data['handledByName'],
      data['handledBy'],
      data['resolvedBy'],
      data['acknowledgedBy'],
    ]
        .map((value) => value?.toString().trim() ?? '')
        .firstWhere((value) => value.isNotEmpty, orElse: () => 'another user');
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('Request Already Handled'),
      content: SizedBox(
        width: 380,
        child: Text(
          'This QR request is now ${status.replaceAll('_', ' ')} by $handledBy.',
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }

  IconData _iconForType(String type) {
    switch (type) {
      case 'request_bill':
        return Icons.receipt_long_rounded;
      case 'report_issue':
        return Icons.report_problem_rounded;
      case 'call_waiter':
      default:
        return Icons.person_search_rounded;
    }
  }

  String _labelForType(String type) {
    switch (type) {
      case 'request_bill':
        return 'Bill Requested';
      case 'report_issue':
        return 'Issue Reported';
      case 'call_waiter':
      default:
        return 'Waiter Requested';
    }
  }

  Color _colorForType(String type) {
    switch (type) {
      case 'request_bill':
        return Colors.green;
      case 'report_issue':
        return Colors.red;
      case 'call_waiter':
      default:
        return Colors.orange;
    }
  }

  String _ageLabel(DateTime createdAt) {
    if (createdAt.millisecondsSinceEpoch <= 0) return 'just now';
    final diff = DateTime.now().difference(createdAt);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

class _SmallActionSpinner extends StatelessWidget {
  final Color? color;

  const _SmallActionSpinner({this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(
        strokeWidth: 2.2,
        valueColor: AlwaysStoppedAnimation<Color>(
          color ?? Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
