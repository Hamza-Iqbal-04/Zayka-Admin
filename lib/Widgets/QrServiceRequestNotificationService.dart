import 'dart:async';
import 'dart:collection';

import 'package:audioplayers/audioplayers.dart';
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
import '../theme/app_theme_tokens.dart';
import 'BranchFilterService.dart';
import 'notification.dart';

class QrServiceRequestNotificationService with ChangeNotifier {
  static const int _maxSeenIds = 250;
  static const int _maxBacklogAgeMs = 15 * 60 * 1000;
  static const int _pendingQueryLimit = 50;
  static const Duration _requestActionTimeout = Duration(seconds: 14);

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final QrTokenService _qrService = QrTokenService();
  final List<StreamSubscription> _subscriptions = [];
  final Queue<String> _queue = Queue<String>();
  final Map<String, int> _seenRequestTimestamps = <String, int>{};
  final Map<String, Map<String, dynamic>> _pendingRequestData = {};
  AudioPlayer? _audioPlayer;
  bool _isDisposed = false;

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
    _isDisposed = true;
    reset();
    _audioPlayer?.dispose();
    _audioPlayer = null;
    super.dispose();
  }

  void reset() {
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    unawaited(_stopAlertSound());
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
    _pendingRequestData.clear();
    _seenRequestTimestamps.clear();
    _isDialogOpen = false;
    _isProcessingQueue = false;
    _lastBranchIds = const [];
    _lastQrEnabled = null;
  }

  void _onScopeChanged(UserScopeService scopeService) {
    if (!scopeService.isLoaded) return;
    final filtered = _branchFilterService?.getFilterBranchIds(
          scopeService.branchIds,
        ) ??
        scopeService.branchIds;
    final nextBranchIds = List<String>.from(filtered)..sort();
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
      _pendingRequestData.clear();
      unawaited(_stopAlertSound());
      if (!_isDialogOpen) {
        _isProcessingQueue = false;
      }
      return;
    }

    try {
      if (_lastBranchIds.isEmpty) {
        if (!scopeService.isSuperAdmin) return;
        _subscriptions.add(
          _db
              .collection('qr_service_requests')
              .where('status', isEqualTo: 'pending')
              .limit(_pendingQueryLimit)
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

      for (int i = 0; i < _lastBranchIds.length; i += 10) {
        final chunk = _lastBranchIds.sublist(
          i,
          (i + 10 > _lastBranchIds.length) ? _lastBranchIds.length : i + 10,
        );
        final query = chunk.length == 1
            ? _db
                .collection('qr_service_requests')
                .where('branchIds', arrayContains: chunk.first)
                .where('status', isEqualTo: 'pending')
                .limit(_pendingQueryLimit)
            : _db
                .collection('qr_service_requests')
                .where('branchIds', arrayContainsAny: chunk)
                .where('status', isEqualTo: 'pending')
                .limit(_pendingQueryLimit);

        _subscriptions.add(
          query.snapshots().listen(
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
    if (_isDisposed) return;
    if (OrderNotificationService.isCustomerKioskActive) {
      for (final change in snapshot.docChanges) {
        final data = change.doc.data() ?? <String, dynamic>{};
        _markSeen(change.doc.id, _createdAtMs(data));
      }
      _pendingRequestData.clear();
      _queue.clear();
      return;
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (final change in snapshot.docChanges) {
      if (change.type != DocumentChangeType.added && change.type != DocumentChangeType.modified) continue;
      final requestId = change.doc.id;
      final data = change.doc.data() ?? <String, dynamic>{};
      if ((data['status'] ?? '').toString() != 'pending') continue;

      final createdAtMs = _createdAtMs(data);
      if (_seenRequestTimestamps.containsKey(requestId) && _seenRequestTimestamps[requestId] == createdAtMs) continue;

      final isStaleBacklog =
          createdAtMs > 0 && (nowMs - createdAtMs) > _maxBacklogAgeMs;
      if (isStaleBacklog) {
        _markSeen(requestId, createdAtMs);
        continue;
      }

      _markSeen(requestId, createdAtMs);
      _pendingRequestData[requestId] = data;
      _queue.add(requestId);
      _processQueue(scopeService);
    }
  }

  void _markSeen(String requestId, int createdAtMs) {
    if (_seenRequestTimestamps.length >= _maxSeenIds) {
      _seenRequestTimestamps.remove(_seenRequestTimestamps.keys.first);
    }
    _seenRequestTimestamps[requestId] = createdAtMs;
  }

  int _createdAtMs(Map<String, dynamic> data) {
    final rawMs = data['createdAtMs'];
    if (rawMs is num) return rawMs.toInt();
    final rawTs = data['createdAt'];
    if (rawTs is Timestamp) return rawTs.millisecondsSinceEpoch;
    return 0;
  }

  Future<void> _processQueue(UserScopeService scopeService) async {
    if (_isDisposed) return;
    if (OrderNotificationService.isCustomerKioskActive) {
      _pendingRequestData.clear();
      _queue.clear();
      return;
    }
    if (_isDialogOpen || _isProcessingQueue || _queue.isEmpty) return;
    if (!_qrOrderingEnabled(scopeService)) {
      _pendingRequestData.clear();
      _queue.clear();
      return;
    }
    if (_deferQueueForCriticalModal(scopeService)) return;
    _isProcessingQueue = true;
    _isDialogOpen = true; // Set early so re-entrant calls are blocked
    final requestId = _queue.removeFirst();
    final cachedData = _pendingRequestData.remove(requestId);

    try {
      Map<String, dynamic> data;
      try {
        final snap = await _db
            .collection('qr_service_requests')
            .doc(requestId)
            .get()
            .timeout(_requestActionTimeout);
        if (!snap.exists) return;
        data = snap.data() ?? <String, dynamic>{};
      } catch (e) {
        debugPrint('QR request fresh status check failed: $e');
        if (cachedData == null || cachedData.isEmpty) return;
        data = cachedData;
      }
      final status = (data['status'] ?? '').toString();
      if (status != 'pending') return;

      if (_isDisposed || OrderNotificationService.isCustomerKioskActive) {
        _pendingRequestData.clear();
        _queue.clear();
        return;
      }

      final context = _navigatorKey?.currentContext;
      if (context == null || !context.mounted) return;
      if (_deferQueueForCriticalModal(scopeService)) {
        if (!_queue.contains(requestId)) {
          _pendingRequestData[requestId] = data;
          _queue.addFirst(requestId);
        }
        return;
      }

      unawaited(_playAlertSound(context));

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        useRootNavigator: true,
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
      unawaited(_stopAlertSound());
      _isDialogOpen = false;
      _isProcessingQueue = false;
      if (!_isDisposed && _queue.isNotEmpty && _scopeService != null) {
        _processQueue(_scopeService!);
      }
    }
  }

  Future<void> _playAlertSound(BuildContext context) async {
    if (_isDisposed || OrderNotificationService.isCustomerKioskActive) return;
    bool soundEnabled = true;
    try {
      soundEnabled = context.read<OrderNotificationService>().playSound;
    } catch (_) {
      // Provider may be unavailable in isolated test trees; default to enabled.
    }
    if (!soundEnabled) return;
    try {
      final player = _audioPlayer ??= AudioPlayer();
      await player.stop();
      await player.setReleaseMode(ReleaseMode.stop);
      await player.play(AssetSource('notification.mp3'));
    } catch (e) {
      debugPrint('QR request alert audio error: $e');
    }
  }

  Future<void> _stopAlertSound() async {
    final player = _audioPlayer;
    if (player == null) return;
    try {
      await player.stop();
    } catch (_) {}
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
      await _qrService.acknowledgeServiceRequest(
        requestId: requestId,
        staffEmail: staffEmail,
      ).timeout(_requestActionTimeout);
      if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    } on TimeoutException {
      throw StateError('Connection is taking too long. Please try again.');
    } on QrRequestAlreadyHandledException catch (e) {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        _showAlreadyHandled(
            _navigatorKey?.currentContext ?? context, e.handledBy);
      }
    } catch (e) {
      throw StateError('Could not acknowledge this request. ${_friendlyActionError(e)}');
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
      ).timeout(_requestActionTimeout);
      if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    } on TimeoutException {
      throw StateError('Connection is taking too long. Please try again.');
    } on QrRequestAlreadyHandledException catch (e) {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        _showAlreadyHandled(
            _navigatorKey?.currentContext ?? context, e.handledBy);
      }
    } catch (e) {
      throw StateError('Could not resolve this request. ${_friendlyActionError(e)}');
    }
  }

  Future<void> _openTable(
    BuildContext context,
    String requestId,
    Map<String, dynamic> data,
  ) async {
    Map<String, dynamic> latestData = data;
    try {
      final res = await _qrService.openServiceRequestTable(
        requestId: requestId,
      ).timeout(_requestActionTimeout);
      if (res.isNotEmpty) latestData = res;
    } catch (e) {
      debugPrint('Non-fatal: openServiceRequestTable in _openTable: $e');
    }

    final openData = latestData.isEmpty ? data : latestData;
    final tableId = (openData['tableId'] ?? '').toString();
    final tableName = (openData['tableName'] ?? tableId).toString();
    final branchIds = _branchIdsFromData(openData);
    final isBill = (openData['type'] ?? '').toString() == 'request_bill';
    if (tableId.isEmpty || branchIds.isEmpty) {
      throw StateError('This QR request is missing table or branch details.');
    }

    // Resolve the POS and UserScope services from the current dialog context
    if (!context.mounted) return;
    final PosService posService;
    final UserScopeService userScopeService;
    try {
      posService = context.read<PosService>();
      userScopeService = context.read<UserScopeService>();
    } catch (e) {
      throw StateError('POS services are not ready. Please try again.');
    }

    // Dismiss the notification dialog immediately so it doesn't linger underneath
    // or transform into "Request Already Handled by me".
    Navigator.of(context, rootNavigator: true).pop();

    final targetContext = _navigatorKey?.currentContext ?? context;
    if (!targetContext.mounted) return;

    CriticalModalLease? lease;
    try {
      lease = _criticalModalService?.acquire('qr_service_open_table');
    } catch (e) {
      debugPrint('⚠️ QR open table critical lock unavailable: $e');
    }

    try {
      await showDialog<void>(
        context: targetContext,
        barrierDismissible: !isBill,
        useRootNavigator: true,
        builder: (tableContext) {
          if (isBill) {
            return MultiProvider(
              providers: [
                ChangeNotifierProvider<PosService>.value(value: posService),
                ChangeNotifierProvider<UserScopeService>.value(value: userScopeService),
              ],
              child: QrBillRequestDialog(
                tableId: tableId,
                tableName: tableName,
                branchIds: branchIds,
                sourceRequestId: requestId,
                requestData: openData,
              ),
            );
          }
          return MultiProvider(
            providers: [
              ChangeNotifierProvider<PosService>.value(value: posService),
              ChangeNotifierProvider<UserScopeService>.value(value: userScopeService),
            ],
            child: TableOrdersDialog(
              tableId: tableId,
              tableName: tableName,
              branchIds: branchIds,
              initialAction: TableOrdersInitialAction.none,
              sourceRequestId: requestId,
              onAddItems: () {
                posService.clearCart();
                posService.loadTableContext(tableId, tableName, branchIds: branchIds);
                final messenger = ScaffoldMessenger.maybeOf(targetContext);
                messenger?.showSnackBar(
                  const SnackBar(content: Text('Table loaded in POS.')),
                );
              },
            ),
          );
        },
      );
    } finally {
      lease?.release();
    }
  }

  String _friendlyActionError(Object error) {
    final message = error.toString().replaceFirst('Exception: ', '');
    if (message.contains('deadline-exceeded') ||
        message.toLowerCase().contains('timeout')) {
      return 'The network is taking longer than expected.';
    }
    if (message.contains('permission-denied')) {
      return 'You do not have access to this table.';
    }
    if (message.contains('not-found')) {
      return 'The request may have been cleared already.';
    }
    return message;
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
  String? _errorText;
  late Stream<DocumentSnapshot<Map<String, dynamic>>> _requestStream;

  String get requestId => widget.requestId;
  Map<String, dynamic> get data => widget.data;

  @override
  void initState() {
    super.initState();
    _requestStream = FirebaseFirestore.instance
        .collection('qr_service_requests')
        .doc(requestId)
        .snapshots();
  }

  @override
  void didUpdateWidget(covariant _QrServiceRequestDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.requestId != widget.requestId) {
      _requestStream = FirebaseFirestore.instance
          .collection('qr_service_requests')
          .doc(requestId)
          .snapshots();
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _requestStream,
      builder: (context, snapshot) {
        final liveData = snapshot.data?.data() ?? data;
        final status = (liveData['status'] ?? 'pending').toString();

        // Morph into "Already Handled" if the request is resolved or cancelled.
        // Acknowledged requests remain open so staff can still tap Open Bill or Resolve.
        if ((status == 'resolved' || status == 'cancelled') &&
            _busyAction == null) {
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
    final colors = context.appColors;
    final status = (data['status'] ?? 'pending').toString();
    final type = (data['type'] ?? 'call_waiter').toString();
    final tableName = (data['tableName'] ?? 'Table').toString();
    final tableId = (data['tableId'] ?? '').toString();
    final sessionId = (data['sessionId'] ?? '').toString();
    final message = (data['message'] ?? '').toString().trim();
    final createdAt = data['createdAt'] is Timestamp
        ? (data['createdAt'] as Timestamp).toDate()
        : DateTime.fromMillisecondsSinceEpoch(
            data['createdAtMs'] is num
                ? (data['createdAtMs'] as num).toInt()
                : 0,
          );
    final color = _colorForType(type, colors);
    final actionDisabled = _busyAction != null;

    return Dialog(
      backgroundColor: colors.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(22, 20, 18, 18),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
                border: Border(bottom: BorderSide(color: colors.border)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(_iconForType(type), color: color),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _labelForType(type),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Requested ${_ageLabel(createdAt)}',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _StatusPill(
                    label: status == 'acknowledged' ? 'Acknowledged' : 'Pending',
                    color: status == 'acknowledged' ? Colors.orange : color,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 22, 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tableName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _MetaChip(
                        icon: Icons.table_bar_rounded,
                        label: tableId.isEmpty ? 'No table ID' : tableId,
                      ),
                      if (sessionId.isNotEmpty)
                        _MetaChip(
                          icon: Icons.qr_code_2_rounded,
                          label: 'Session ${_shortId(sessionId)}',
                        ),
                    ],
                  ),
                  if (message.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: colors.surfaceSubtle,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: colors.border),
                      ),
                      child: Text(
                        message,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  if (_errorText != null) ...[
                    const SizedBox(height: 14),
                    _InlineError(message: _errorText!),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
              child: Wrap(
                alignment: WrapAlignment.end,
                runAlignment: WrapAlignment.end,
                spacing: 10,
                runSpacing: 10,
                children: [
                  OutlinedButton.icon(
                    onPressed: actionDisabled
                        ? null
                        : () => _runAction(
                              'acknowledge',
                              () => widget.onAcknowledge(context, data),
                            ),
                    icon: _busyAction == 'acknowledge'
                        ? const _SmallActionSpinner()
                        : const Icon(Icons.visibility_rounded, size: 18),
                    label: const Text('Acknowledge'),
                  ),
                  OutlinedButton.icon(
                    onPressed: actionDisabled
                        ? null
                        : () => _runAction(
                              'open',
                              () => widget.onOpenTable(context, data),
                            ),
                    icon: _busyAction == 'open'
                        ? const _SmallActionSpinner()
                        : Icon(
                            type == 'request_bill'
                                ? Icons.receipt_long_rounded
                                : Icons.table_bar_rounded,
                            size: 18,
                          ),
                    label:
                        Text(type == 'request_bill' ? 'Open Bill' : 'Open Table'),
                  ),
                  FilledButton.icon(
                    onPressed: actionDisabled
                        ? null
                        : () => _runAction(
                              'resolve',
                              () => widget.onResolve(context, data),
                            ),
                    icon: _busyAction == 'resolve'
                        ? const _SmallActionSpinner(color: Colors.white)
                        : const Icon(Icons.check_rounded, size: 18),
                    label: const Text('Resolve'),
                    style: FilledButton.styleFrom(
                      backgroundColor: color,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _runAction(String action, Future<void> Function() task) async {
    if (_busyAction != null) return;
    setState(() {
      _busyAction = action;
      _errorText = null;
    });
    try {
      await task();
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = _dialogActionError(e));
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  Widget _buildHandledDialog(
    BuildContext context,
    Map<String, dynamic> data,
    String status,
  ) {
    final colors = context.appColors;
    final isCancelled = status == 'cancelled';
    final statusColor = isCancelled
        ? colors.danger
        : status == 'resolved'
            ? colors.success
            : colors.info;
    final handledBy = [
      data['handledByName'],
      data['handledBy'],
      data['resolvedBy'],
      data['acknowledgedBy'],
    ]
        .map((value) => value?.toString().trim() ?? '')
        .firstWhere((value) => value.isNotEmpty, orElse: () => 'another user');
    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(Icons.done_all_rounded, color: statusColor),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Request Already Handled',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'This QR request is now ${status.replaceAll('_', ' ')} by $handledBy.',
                style: TextStyle(color: colors.textSecondary, height: 1.45),
              ),
              const SizedBox(height: 22),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () =>
                      Navigator.of(context, rootNavigator: true).pop(),
                  child: const Text('Close'),
                ),
              ),
            ],
          ),
        ),
      ),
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

  Color _colorForType(String type, AppThemeColors colors) {
    switch (type) {
      case 'request_bill':
        return colors.success;
      case 'report_issue':
        return colors.danger;
      case 'call_waiter':
      default:
        return colors.warning;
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

  String _shortId(String value) {
    if (value.length <= 8) return value;
    return value.substring(0, 8);
  }

  String _dialogActionError(Object error) {
    return error
        .toString()
        .replaceFirst('Bad state: ', '')
        .replaceFirst('Exception: ', '');
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.24)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _MetaChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: colors.textSecondary),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _InlineError extends StatelessWidget {
  final String message;

  const _InlineError({required this.message});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.danger.withValues(alpha: 0.24)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: colors.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: colors.danger,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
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
