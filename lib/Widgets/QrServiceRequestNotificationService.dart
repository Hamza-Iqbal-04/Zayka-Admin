import 'dart:async';
import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../Screens/pos/TableOrdersDialog.dart';
import '../main.dart';
import '../services/pos/pos_service.dart';
import '../services/qr/qr_token_service.dart';
import 'AppErrorDialog.dart';

class QrServiceRequestNotificationService with ChangeNotifier {
  static const int _maxSeenIds = 250;
  static const int _popupGraceMs = 30000;

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final QrTokenService _qrService = QrTokenService();
  final List<StreamSubscription> _subscriptions = [];
  final Queue<String> _queue = Queue<String>();
  final Set<String> _seenRequestIds = {};

  UserScopeService? _scopeService;
  GlobalKey<NavigatorState>? _navigatorKey;
  VoidCallback? _scopeListener;
  List<String> _lastBranchIds = const [];
  bool _isDialogOpen = false;
  bool _isProcessingQueue = false;
  int _startedAtMs = DateTime.now().millisecondsSinceEpoch;

  void init(UserScopeService scopeService, GlobalKey<NavigatorState> key) {
    _navigatorKey = key;
    _scopeService = scopeService;

    if (_scopeListener != null) {
      scopeService.removeListener(_scopeListener!);
    }
    _scopeListener = () => _onScopeChanged(scopeService);
    scopeService.addListener(_scopeListener!);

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
    _scopeService = null;
    _scopeListener = null;
    _queue.clear();
    _seenRequestIds.clear();
    _isDialogOpen = false;
    _isProcessingQueue = false;
    _lastBranchIds = const [];
  }

  void _onScopeChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;
    final nextBranchIds = List<String>.from(scopeService.branchIds)..sort();
    if (_sameBranchIds(_lastBranchIds, nextBranchIds)) return;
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

    _startedAtMs = DateTime.now().millisecondsSinceEpoch;
    _lastBranchIds = List<String>.from(scopeService.branchIds)..sort();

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
      final isOldInitialDoc = createdAtMs > 0 &&
          createdAtMs < (_startedAtMs - _popupGraceMs) &&
          (nowMs - createdAtMs) > _popupGraceMs;
      if (isOldInitialDoc) {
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
      _isDialogOpen = true;

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _QrServiceRequestDialog(
          requestId: requestId,
          data: data,
          staffEmail: scopeService.userEmail,
          onAcknowledge: () => _acknowledge(
            dialogContext,
            requestId,
            scopeService.userEmail,
          ),
          onResolve: () => _resolve(
            dialogContext,
            requestId,
            scopeService.userEmail,
          ),
          onOpenTable: () => _openTable(dialogContext, data),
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

  Future<void> _acknowledge(
    BuildContext context,
    String requestId,
    String staffEmail,
  ) async {
    try {
      await _qrService.acknowledgeServiceRequest(
        requestId: requestId,
        staffEmail: staffEmail,
      );
      if (context.mounted) Navigator.pop(context);
    } catch (e) {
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
      await _qrService.resolveServiceRequest(
        requestId: requestId,
        staffEmail: staffEmail,
        resolution: 'resolved_from_global_popup',
      );
      if (context.mounted) Navigator.pop(context);
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Could not resolve: $e'));
      }
    }
  }

  void _openTable(BuildContext context, Map<String, dynamic> data) {
    final tableId = (data['tableId'] ?? '').toString();
    final tableName = (data['tableName'] ?? tableId).toString();
    final branchIds = _branchIdsFromData(data);
    if (tableId.isEmpty || branchIds.isEmpty) return;

    final navContext = _navigatorKey?.currentContext;
    Navigator.pop(context);
    if (navContext == null || !navContext.mounted) return;
    Future.microtask(() {
      if (!navContext.mounted) return;
      showDialog<void>(
        context: navContext,
        builder: (tableContext) => TableOrdersDialog(
          tableId: tableId,
          tableName: tableName,
          branchIds: branchIds,
          onAddItems: () {
            final pos = tableContext.read<PosService>();
            pos.loadTableContext(tableId, tableName, branchIds: branchIds);
            Navigator.pop(tableContext);
            ScaffoldMessenger.of(tableContext).showSnackBar(
              const SnackBar(content: Text('Table loaded in POS.')),
            );
          },
        ),
      );
    });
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

class _QrServiceRequestDialog extends StatelessWidget {
  final String requestId;
  final Map<String, dynamic> data;
  final String staffEmail;
  final VoidCallback onAcknowledge;
  final VoidCallback onResolve;
  final VoidCallback onOpenTable;

  const _QrServiceRequestDialog({
    required this.requestId,
    required this.data,
    required this.staffEmail,
    required this.onAcknowledge,
    required this.onResolve,
    required this.onOpenTable,
  });

  @override
  Widget build(BuildContext context) {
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
          onPressed: onAcknowledge,
          child: const Text('Acknowledge'),
        ),
        OutlinedButton.icon(
          onPressed: onOpenTable,
          icon: const Icon(Icons.table_bar_rounded, size: 18),
          label: Text(type == 'request_bill' ? 'Open Bill' : 'Open Table'),
        ),
        ElevatedButton.icon(
          onPressed: onResolve,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('Resolve'),
          style: ElevatedButton.styleFrom(
            backgroundColor: color,
            foregroundColor: Colors.white,
          ),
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
