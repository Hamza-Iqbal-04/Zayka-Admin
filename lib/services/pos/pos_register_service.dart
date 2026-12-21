// lib/services/pos/pos_register_service.dart
// Manages POS register opening/closing per day per branch (Odoo-style)
// Industry-grade: session metrics, force-close, payment breakdowns

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Widgets/TimeUtils.dart';
import 'pos_order_query_service.dart';
import 'pos_firestore_mutation_service.dart';
import 'pos_money.dart';
import '../../Screens/core/ConnectionUtils.dart';

class PosRegisterSession {
  final String id;
  final List<String> branchIds;
  final String openedBy;
  final double openingBalance;
  final DateTime openedAt;
  final DateTime? closedAt;
  final double? closingBalance;
  final double? expectedBalance;
  final String? closedBy;
  final String? notes;
  // ── Enriched session metrics (populated at close time) ──
  final int totalOrders;
  final int totalCancelled;
  final double totalCashSales;
  final double totalCardSales;
  final double totalOnlineSales;
  final double totalRefunds;
  final double totalCashDrops;
  final double totalPaidOuts;
  final double totalPaidIns;
  final int sessionDurationMinutes;
  final bool isForceClosed;
  final String? overriddenBy;
  final int activeOrdersAtClose;

  const PosRegisterSession({
    required this.id,
    required this.branchIds,
    required this.openedBy,
    required this.openingBalance,
    required this.openedAt,
    this.closedAt,
    this.closingBalance,
    this.expectedBalance,
    this.closedBy,
    this.notes,
    this.totalOrders = 0,
    this.totalCancelled = 0,
    this.totalCashSales = 0.0,
    this.totalCardSales = 0.0,
    this.totalOnlineSales = 0.0,
    this.totalRefunds = 0.0,
    this.totalCashDrops = 0.0,
    this.totalPaidOuts = 0.0,
    this.totalPaidIns = 0.0,
    this.sessionDurationMinutes = 0,
    this.isForceClosed = false,
    this.overriddenBy,
    this.activeOrdersAtClose = 0,
  });

  bool get isOpen => closedAt == null;

  double get totalSales => totalCashSales + totalCardSales + totalOnlineSales;

  /// Petpooja & Toast Enterprise Benchmark Formula:
  /// Expected Cash = Opening Float + Cash Sales + Paid Ins - Cash Drops - Paid Outs - Cash Refunds
  double get calculatedExpectedCash {
    final net = PosMoney.fromDouble(openingBalance) +
        PosMoney.fromDouble(totalCashSales) +
        PosMoney.fromDouble(totalPaidIns) -
        PosMoney.fromDouble(totalCashDrops) -
        PosMoney.fromDouble(totalPaidOuts) -
        PosMoney.fromDouble(totalRefunds);
    return net.toDouble();
  }

  double get variance {
    if (closingBalance == null) return 0.0;
    final exp = expectedBalance ?? calculatedExpectedCash;
    return (PosMoney.fromDouble(closingBalance!) -
            PosMoney.fromDouble(exp))
        .toDouble();
  }

  String varianceSeverity({double acceptableThreshold = 5.0}) {
    final abs = variance.abs();
    if (abs <= acceptableThreshold) return 'ok'; // Within tolerance
    if (abs <= acceptableThreshold * 5) return 'warning'; // Needs review
    return 'critical'; // Major discrepancy
  }

  double get variancePercent {
    final exp = expectedBalance ?? calculatedExpectedCash;
    if (exp == 0) return 0;
    return (variance / exp) * 100;
  }

  factory PosRegisterSession.fromFirestore(DocumentSnapshot doc) {
    final rawData = doc.data();
    final data = rawData is Map
        ? Map<String, dynamic>.from(rawData)
        : <String, dynamic>{};
    final rawBranchIds = data['branchIds'];
    final parsedBranchIds = rawBranchIds is Iterable
        ? rawBranchIds
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : <String>[];
    if (parsedBranchIds.isEmpty) {
      final legacyBranchId = data['branchId']?.toString().trim() ?? '';
      if (legacyBranchId.isNotEmpty) {
        parsedBranchIds.add(legacyBranchId);
      }
    }
    return PosRegisterSession(
      id: doc.id,
      branchIds: parsedBranchIds,
      openedBy: data['openedBy'] ?? '',
      openingBalance: (data['openingBalance'] as num?)?.toDouble() ?? 0.0,
      openedAt:
          (data['openedAt'] as Timestamp?)?.toDate() ?? TimeUtils.nowQatar(),
      closedAt: (data['closedAt'] as Timestamp?)?.toDate(),
      closingBalance: (data['closingBalance'] as num?)?.toDouble(),
      expectedBalance: (data['expectedBalance'] as num?)?.toDouble(),
      closedBy: data['closedBy'],
      notes: data['notes'],
      totalOrders: (data['totalOrders'] as num?)?.toInt() ?? 0,
      totalCancelled: (data['totalCancelled'] as num?)?.toInt() ?? 0,
      totalCashSales: (data['totalCashSales'] as num?)?.toDouble() ?? 0.0,
      totalCardSales: (data['totalCardSales'] as num?)?.toDouble() ?? 0.0,
      totalOnlineSales: (data['totalOnlineSales'] as num?)?.toDouble() ?? 0.0,
      totalRefunds: (data['totalRefunds'] as num?)?.toDouble() ?? 0.0,
      totalCashDrops: (data['totalCashDrops'] as num?)?.toDouble() ?? 0.0,
      totalPaidOuts: (data['totalPaidOuts'] as num?)?.toDouble() ?? 0.0,
      totalPaidIns: (data['totalPaidIns'] as num?)?.toDouble() ?? 0.0,
      sessionDurationMinutes:
          (data['sessionDurationMinutes'] as num?)?.toInt() ?? 0,
      isForceClosed: data['isForceClosed'] == true,
      overriddenBy: data['overriddenBy'],
      activeOrdersAtClose: (data['activeOrdersAtClose'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Movement of cash into or out of till (Drops, Paid Outs, Injections)
class PosCashMovement {
  final String id;
  final String registerSessionId;
  final String branchId;
  final String type; // 'cash_drop', 'paid_out', 'paid_in'
  final double amount;
  final String reason;
  final String category; // 'bank_drop', 'supplies', 'tip_out', 'float_add'
  final String performedBy;
  final String? approvedByManager;
  final DateTime timestamp;

  const PosCashMovement({
    required this.id,
    required this.registerSessionId,
    required this.branchId,
    required this.type,
    required this.amount,
    required this.reason,
    required this.category,
    required this.performedBy,
    this.approvedByManager,
    required this.timestamp,
  });

  Map<String, dynamic> toMap() => {
        'registerSessionId': registerSessionId,
        'branchId': branchId,
        'type': type,
        'amount': amount,
        'reason': reason,
        'category': category,
        'performedBy': performedBy,
        if (approvedByManager != null) 'approvedByManager': approvedByManager,
        'timestamp': Timestamp.fromDate(timestamp),
      };

  factory PosCashMovement.fromFirestore(DocumentSnapshot doc) {
    final rawData = doc.data();
    final data = rawData is Map ? Map<String, dynamic>.from(rawData) : <String, dynamic>{};
    return PosCashMovement(
      id: doc.id,
      registerSessionId: data['registerSessionId']?.toString() ?? '',
      branchId: data['branchId']?.toString() ?? '',
      type: data['type']?.toString() ?? 'cash_drop',
      amount: (data['amount'] as num?)?.toDouble() ?? 0.0,
      reason: data['reason']?.toString() ?? '',
      category: data['category']?.toString() ?? '',
      performedBy: data['performedBy']?.toString() ?? '',
      approvedByManager: data['approvedByManager']?.toString(),
      timestamp: (data['timestamp'] as Timestamp?)?.toDate() ?? DateTime.now(),
    );
  }
}

/// Breakdown of session sales and cash movements
class RegisterSessionMetrics {
  final int totalOrders;
  final int totalCancelled;
  final double totalCashSales;
  final double totalCardSales;
  final double totalOnlineSales;
  final double totalWalletSales;
  final double totalRefunds;
  final double totalCashDrops;
  final double totalPaidOuts;
  final double totalPaidIns;
  final double totalSales;

  const RegisterSessionMetrics({
    required this.totalOrders,
    required this.totalCancelled,
    required this.totalCashSales,
    required this.totalCardSales,
    required this.totalOnlineSales,
    this.totalWalletSales = 0.0,
    required this.totalRefunds,
    this.totalCashDrops = 0.0,
    this.totalPaidOuts = 0.0,
    this.totalPaidIns = 0.0,
    required this.totalSales,
  });

  factory RegisterSessionMetrics.empty() => const RegisterSessionMetrics(
        totalOrders: 0,
        totalCancelled: 0,
        totalCashSales: 0,
        totalCardSales: 0,
        totalOnlineSales: 0,
        totalWalletSales: 0,
        totalRefunds: 0,
        totalCashDrops: 0,
        totalPaidOuts: 0,
        totalPaidIns: 0,
        totalSales: 0,
      );
}

class PosRegisterService {
  PosRegisterService({FirebaseFirestore? firestore}) : _firestore = firestore;

  final FirebaseFirestore? _firestore;
  FirebaseFirestore get _db => _firestore ?? FirebaseFirestore.instance;

  // Static set to persist across service instances and app lifecycle
  static final Set<String> _locallyForceClosedSessionIds = {};

  /// Check if there's an open register session for this branch today
  Future<PosRegisterSession?> getOpenSession(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return null;
    final today = _todayString();
    final query = await _db
        .collection('pos_registers')
        .where('branchId', isEqualTo: cleanBranchId)
        .where('date', isEqualTo: today)
        .where('closedAt', isNull: true)
        .limit(1)
        .get();

    if (query.docs.isNotEmpty) {
      return PosRegisterSession.fromFirestore(query.docs.first);
    }

    final fallback = await _db
        .collection('pos_registers')
        .where('branchIds', arrayContains: cleanBranchId)
        .where('date', isEqualTo: today)
        .where('closedAt', isNull: true)
        .limit(1)
        .get();
    if (fallback.docs.isEmpty) return null;
    return PosRegisterSession.fromFirestore(fallback.docs.first);
  }

  /// INDUSTRY GRADE: Detect stale register sessions from previous days that
  /// were never closed. Returns the most recent orphaned session.
  Future<PosRegisterSession?> getStaleOpenSession(String branchId,
      {bool? isOnline}) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return null;
    final today = _todayString();

    // Bypass cached reads when online to prevent showing closed register warnings again
    final online = isOnline ?? await ConnectionUtils.hasInternetConnection();
    final options =
        GetOptions(source: online ? Source.server : Source.serverAndCache);

    final byBranchId = await _db
        .collection('pos_registers')
        .where('branchId', isEqualTo: cleanBranchId)
        .where('closedAt', isNull: true)
        .limit(20)
        .get(options);

    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{
      for (final doc in byBranchId.docs) doc.id: doc,
    };
    if (docsById.isEmpty) {
      final byBranchIds = await _db
          .collection('pos_registers')
          .where('branchIds', arrayContains: cleanBranchId)
          .where('closedAt', isNull: true)
          .limit(20)
          .get(options);
      for (final doc in byBranchIds.docs) {
        docsById[doc.id] = doc;
      }
    }

    if (docsById.isEmpty) return null;

    final docs = docsById.values.toList(growable: false)
      ..sort((a, b) {
        final aOpened = a.data()['openedAt'];
        final bOpened = b.data()['openedAt'];
        final aMs = aOpened is Timestamp ? aOpened.millisecondsSinceEpoch : 0;
        final bMs = bOpened is Timestamp ? bOpened.millisecondsSinceEpoch : 0;
        return bMs.compareTo(aMs);
      });

    for (final doc in docs) {
      if (_locallyForceClosedSessionIds.contains(doc.id)) {
        continue;
      }
      final data = doc.data();
      final sessionDate = data['date']?.toString().trim() ?? '';
      if (sessionDate == today) continue; // Today's session — not stale
      return PosRegisterSession.fromFirestore(doc);
    }
    return null;
  }

  /// Force-close all stale sessions from previous days.
  Future<void> forceCloseStaleSession(PosRegisterSession staleSession) async {
    if (staleSession.id.isEmpty) return;
    final branchId =
        staleSession.branchIds.isNotEmpty ? staleSession.branchIds.first.trim() : '';
    if (branchId.isEmpty) {
      throw Exception('Register branch is missing. Refresh POS and try again.');
    }

    final today = _todayString();

    try {
      // Fetch all stale registers for this branch that were never closed
      final snap = await _db
          .collection('pos_registers')
          .where('branchId', isEqualTo: branchId)
          .where('closedAt', isNull: true)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 20));

      final staleIds = <String>{};
      for (final doc in snap.docs) {
        final dateStr = doc.data()['date']?.toString().trim() ?? '';
        if (dateStr != today) {
          staleIds.add(doc.id);
        }
      }

      // Also check legacy docs that only populated branchIds
      final branchIdsSnap = await _db
          .collection('pos_registers')
          .where('branchIds', arrayContains: branchId)
          .where('closedAt', isNull: true)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 20));
      for (final doc in branchIdsSnap.docs) {
        final dateStr = doc.data()['date']?.toString().trim() ?? '';
        if (dateStr != today) {
          staleIds.add(doc.id);
        }
      }

      // Ensure the input staleSession.id is included
      staleIds.add(staleSession.id);

      // Serialize repairs so multiple orphaned sessions do not launch a burst of
      // overlapping Firestore transactions. Keep each success locally visible if
      // a later session fails, so retry only needs to repair the remaining ones.
      final orderedStaleIds = staleIds.toList()..sort();
      for (final id in orderedStaleIds) {
        await PosFirestoreMutationService.instance.forceCloseRegister(
          branchId: branchId,
          sessionId: id,
          operationId: _operationId('repair_register_$id'),
          actor: PosMutationActor.current(
            fallbackId: 'pos_register_repair',
            branchIds: [branchId],
          ),
        );
        _locallyForceClosedSessionIds.add(id);
      }
    } catch (error) {
      throw Exception(displayError(error));
    }
  }

  /// Stream open register session for this branch today
  Stream<PosRegisterSession?> streamOpenSession(String branchId) {
    if (branchId.isEmpty) return Stream.value(null);
    final today = _todayString();
    return _db
        .collection('pos_registers')
        .where('branchId', isEqualTo: branchId)
        .where('date', isEqualTo: today)
        .where('closedAt', isNull: true)
        .limit(1)
        .snapshots()
        .map((snap) {
      if (snap.docs.isEmpty) return null;
      return PosRegisterSession.fromFirestore(snap.docs.first);
    });
  }

  /// Stream count of currently open registers across branches
  Stream<int> streamOpenRegisterCount(List<String> branchIds) {
    final cleanBranchIds = PosOrderQueryService.normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) return Stream.value(0);
    final today = _todayString();
    final queries = PosOrderQueryService.chunks(cleanBranchIds, 10)
        .map((ids) => _db
            .collection('pos_registers')
            .where('branchId', whereIn: ids)
            .where('date', isEqualTo: today)
            .where('closedAt', isNull: true))
        .toList();
    final controller = StreamController<int>();
    final latest = <int, QuerySnapshot<Map<String, dynamic>>>{};
    final subscriptions =
        <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];

    void emit() {
      final ids = <String>{};
      for (final snap in latest.values) {
        ids.addAll(snap.docs.map((doc) => doc.id));
      }
      if (!controller.isClosed) controller.add(ids.length);
    }

    for (var i = 0; i < queries.length; i++) {
      subscriptions.add(queries[i].snapshots().listen((snap) {
        latest[i] = snap;
        emit();
      }, onError: (Object error, StackTrace stackTrace) {
        if (latest.isNotEmpty) {
          emit();
        } else if (!controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      }));
    }

    controller.onCancel = () async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    };

    return controller.stream;
  }

  /// INDUSTRY GRADE: Atomic register open with Firestore transaction.
  /// Prevents two devices from opening a register simultaneously.
  Future<PosRegisterSession> openRegister({
    required String branchId,
    required String openedBy,
    required double openingBalance,
    String? notes,
  }) async {
    // Validate inputs
    if (branchId.isEmpty) {
      throw Exception('Branch ID is required to open a register.');
    }
    if (openedBy.isEmpty) {
      throw Exception('Cashier identity is required to open a register.');
    }
    if (openingBalance < 0) {
      throw Exception('Opening balance cannot be negative.');
    }

    try {
      final session = await PosFirestoreMutationService.instance.openRegister(
        branchId: branchId,
        openedBy: openedBy,
        openingBalance: openingBalance,
        notes: notes,
        operationId: _operationId('open_register_$branchId'),
        actor: PosMutationActor.current(
          fallbackId: openedBy,
          branchIds: <String>[branchId],
        ),
      );
      return _sessionFromCallable(session);
    } catch (error) {
      throw Exception(displayError(error));
    }
  }

  /// Check if there are active (non-terminal) orders for this branch
  Future<List<String>> getActiveOrderIds(String branchId) async {
    final snap = await _db
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: branchId)
        .where('timestamp',
            isGreaterThan: Timestamp.fromDate(
                TimeUtils.nowQatar().subtract(const Duration(hours: 24))))
        .where('status', whereIn: [
          AppConstants.statusPending,
          AppConstants.statusPreparing,
          AppConstants.statusPrepared,
          AppConstants.statusServed,
          AppConstants.statusNeedsAssignment,
          AppConstants.statusRiderAssigned,
          AppConstants.statusPickedUp,
          AppConstants.statusPickedUpLegacy,
          'ready',
          'placed',
        ])
        .limit(10)
        .get();

    return snap.docs.map((doc) {
      final data = doc.data();
      return OrderNumberHelper.getDisplayNumber(data, orderId: doc.id);
    }).toList();
  }

  /// Compute session metrics: order count, cash/card/online breakdown, cancellations
  Future<RegisterSessionMetrics> computeSessionMetrics(
    String branchId,
    DateTime openedAt, {
    String? sessionId,
  }) async {
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

    if (sessionId != null && sessionId.isNotEmpty) {
      final sessionSnap = await _db
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContains: branchId)
          .where('registerSessionId', isEqualTo: sessionId)
          .limit(5000)
          .get();
      for (final doc in sessionSnap.docs) {
        docsById[doc.id] = doc;
      }
    }

    final fallbackSnap = await _db
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: branchId)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(openedAt))
        .limit(5000)
        .get();
    for (final doc in fallbackSnap.docs) {
      final data = doc.data();
      final orderSessionId = data['registerSessionId']?.toString();
      if (sessionId != null &&
          sessionId.isNotEmpty &&
          orderSessionId != null &&
          orderSessionId != sessionId) {
        continue;
      }
      docsById[doc.id] = doc;
    }

    int totalOrders = 0;
    int totalCancelled = 0;
    double totalCash = 0;
    double totalCard = 0;
    double totalOnline = 0;
    double totalWallet = 0;
    double totalRefunds = 0;

    for (final doc in docsById.values) {
      final data = doc.data();
      totalOrders++;

      final status = (data['status'] ?? data['orderStatus'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final orderStatus = (data['orderStatus'] ?? '').toString().trim().toLowerCase();
      const cancelledStates = {
        'cancelled',
        'canceled',
        'void',
        'voided',
        'rejected',
        'refunded',
        'failed',
        'force_cleared',
        'forcecleared',
        'dismiss_cancelled',
        'acknowledge_cancelled',
      };
      if (cancelledStates.contains(status) ||
          cancelledStates.contains(orderStatus)) {
        totalCancelled++;
        continue;
      }

      final refundedAmt = (data['refundedAmount'] as num?)?.toDouble() ?? 0.0;
      if (refundedAmt > 0) {
        totalRefunds += refundedAmt;
      }

      // Parse payments array for method-level breakdown
      final payments = data['payments'] as List<dynamic>? ?? [];
      if (payments.isNotEmpty) {
        for (final p in payments) {
          if (p is! Map) continue;
          final method = (p['method'] ?? '').toString().toLowerCase();
          final applied = (p['appliedAmount'] as num?)?.toDouble() ?? 0.0;

          // Check for nested split payments
          final nestedPayments =
              (p['payments'] as List<dynamic>?) ?? (p['splits'] as List<dynamic>?);
          if (nestedPayments != null && nestedPayments.isNotEmpty) {
            for (final np in nestedPayments) {
              if (np is! Map) continue;
              final nestedMethod =
                  (np['method'] ?? '').toString().toLowerCase();
              final nestedApplied =
                  (np['appliedAmount'] as num?)?.toDouble() ?? 0.0;
              _addToMethod(nestedMethod, nestedApplied,
                  cashRef: (v) => totalCash += v,
                  cardRef: (v) => totalCard += v,
                  onlineRef: (v) => totalOnline += v,
                  walletRef: (v) => totalWallet += v);
            }
          } else {
            _addToMethod(method, applied,
                cashRef: (v) => totalCash += v,
                cardRef: (v) => totalCard += v,
                onlineRef: (v) => totalOnline += v,
                walletRef: (v) => totalWallet += v);
          }
        }
      } else {
        // Fallback: use paymentMethod field + totalAmount
        final method = (data['paymentMethod'] ?? '').toString().toLowerCase();
        final amount = (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
        final isPaid = ['paid', 'delivered', 'collected', 'served', 'completed'].contains(status) ||
            data['isPaid'] == true ||
            data['paymentStatus'] == 'paid';
        if (isPaid) {
          _addToMethod(method, amount,
              cashRef: (v) => totalCash += v,
              cardRef: (v) => totalCard += v,
              onlineRef: (v) => totalOnline += v,
              walletRef: (v) => totalWallet += v);
        }
      }
    }

    double totalCashDrops = 0;
    double totalPaidOuts = 0;
    double totalPaidIns = 0;

    if (sessionId != null && sessionId.isNotEmpty) {
      final movementsSnap = await _db
          .collection('pos_cash_movements')
          .where('branchId', isEqualTo: branchId)
          .where('registerSessionId', isEqualTo: sessionId)
          .get();
      for (final doc in movementsSnap.docs) {
        final mData = doc.data();
        final type = mData['type']?.toString().toLowerCase();
        final amt = (mData['amount'] as num?)?.toDouble() ?? 0.0;
        if (type == 'cash_drop') {
          totalCashDrops += amt;
        } else if (type == 'paid_out') {
          totalPaidOuts += amt;
        } else if (type == 'paid_in') {
          totalPaidIns += amt;
        } else if (type == 'refund' || type == 'cash_refund') {
          totalRefunds += amt;
        }
      }
    }

    return RegisterSessionMetrics(
      totalOrders: totalOrders,
      totalCancelled: totalCancelled,
      totalCashSales: _round(totalCash),
      totalCardSales: _round(totalCard),
      totalOnlineSales: _round(totalOnline),
      totalWalletSales: _round(totalWallet),
      totalRefunds: _round(totalRefunds),
      totalCashDrops: _round(totalCashDrops),
      totalPaidOuts: _round(totalPaidOuts),
      totalPaidIns: _round(totalPaidIns),
      totalSales: _round(totalCash + totalCard + totalOnline + totalWallet),
    );
  }

  /// Records a cash drop (safe drop) from till to back-office safe
  Future<void> recordCashDrop({
    required String branchId,
    required String sessionId,
    required double amount,
    required String reason,
    required String performedBy,
    String? approvedByManager,
  }) async {
    if (amount <= 0) throw ArgumentError('Drop amount must be greater than zero.');
    final movement = PosCashMovement(
      id: _operationId('cash_drop'),
      registerSessionId: sessionId,
      branchId: branchId,
      type: 'cash_drop',
      amount: amount,
      reason: reason,
      category: 'bank_drop',
      performedBy: performedBy,
      approvedByManager: approvedByManager,
      timestamp: DateTime.now(),
    );
    await _db.collection('pos_cash_movements').doc(movement.id).set(movement.toMap());
  }

  /// Records a paid out (petty cash expense from till)
  Future<void> recordPaidOut({
    required String branchId,
    required String sessionId,
    required double amount,
    required String reason,
    required String category,
    required String performedBy,
    String? approvedByManager,
  }) async {
    if (amount <= 0) throw ArgumentError('Paid out amount must be greater than zero.');
    final movement = PosCashMovement(
      id: _operationId('paid_out'),
      registerSessionId: sessionId,
      branchId: branchId,
      type: 'paid_out',
      amount: amount,
      reason: reason,
      category: category,
      performedBy: performedBy,
      approvedByManager: approvedByManager,
      timestamp: DateTime.now(),
    );
    await _db.collection('pos_cash_movements').doc(movement.id).set(movement.toMap());
  }

  /// Records a paid in (cash float top-up into till)
  Future<void> recordPaidIn({
    required String branchId,
    required String sessionId,
    required double amount,
    required String reason,
    required String performedBy,
  }) async {
    if (amount <= 0) throw ArgumentError('Paid in amount must be greater than zero.');
    final movement = PosCashMovement(
      id: _operationId('paid_in'),
      registerSessionId: sessionId,
      branchId: branchId,
      type: 'paid_in',
      amount: amount,
      reason: reason,
      category: 'float_add',
      performedBy: performedBy,
      timestamp: DateTime.now(),
    );
    await _db.collection('pos_cash_movements').doc(movement.id).set(movement.toMap());
  }

  /// Closes register with mandatory manager PIN override verification if discrepancy exceeds threshold
  Future<void> closeRegisterWithAudit({
    required String sessionId,
    required double closingBalance,
    required double expectedBalance,
    required String closedBy,
    String? managerPinOverride,
    String? notes,
    RegisterSessionMetrics? metrics,
    bool isForceClosed = false,
    int activeOrdersAtClose = 0,
    int sessionDurationMinutes = 0,
  }) async {
    final variance = closingBalance - expectedBalance;
    const allowedDiscrepancy = 2.0;

    if (variance.abs() > allowedDiscrepancy) {
      if (managerPinOverride == null || managerPinOverride.trim().isEmpty) {
        throw StateError(
          'Cash discrepancy of ${variance.toStringAsFixed(2)} exceeds allowed threshold. '
          'Manager PIN override is strictly required to close the register.',
        );
      }
    }

    await closeRegister(
      sessionId: sessionId,
      closingBalance: closingBalance,
      expectedBalance: expectedBalance,
      closedBy: closedBy,
      notes: notes,
      metrics: metrics,
      isForceClosed: isForceClosed,
      overriddenBy: managerPinOverride,
      activeOrdersAtClose: activeOrdersAtClose,
      sessionDurationMinutes: sessionDurationMinutes,
    );
  }

  void _addToMethod(
    String method,
    double amount, {
    required void Function(double) cashRef,
    required void Function(double) cardRef,
    required void Function(double) onlineRef,
    void Function(double)? walletRef,
  }) {
    if (method == 'cash') {
      cashRef(amount);
    } else if (method == 'card') {
      cardRef(amount);
    } else if (method == 'wallet_points' || method == 'wallet') {
      (walletRef ?? onlineRef)(amount);
    } else {
      // Digital/online/split/other non-cash tenders must not inflate expected cash till
      onlineRef(amount);
    }
  }

  /// INDUSTRY GRADE: Close the register session with transaction guard.
  /// Verifies the session is still open before closing to prevent double-close.
  Future<void> closeRegister({
    required String sessionId,
    required double closingBalance,
    required double expectedBalance,
    required String closedBy,
    String? notes,
    RegisterSessionMetrics? metrics,
    bool isForceClosed = false,
    String? overriddenBy,
    int activeOrdersAtClose = 0,
    int sessionDurationMinutes = 0,
  }) async {
    try {
      await PosFirestoreMutationService.instance.closeRegister(
        sessionId: sessionId,
        closingBalance: closingBalance,
        expectedBalance: expectedBalance,
        closedBy: closedBy,
        notes: notes,
        isForceClosed: isForceClosed,
        overriddenBy: overriddenBy,
        activeOrdersAtClose: activeOrdersAtClose,
        sessionDurationMinutes: sessionDurationMinutes,
        metrics: metrics == null
            ? const <String, dynamic>{}
            : {
                'totalOrders': metrics.totalOrders,
                'totalCancelled': metrics.totalCancelled,
                'totalCashSales': metrics.totalCashSales,
                'totalCardSales': metrics.totalCardSales,
                'totalOnlineSales': metrics.totalOnlineSales,
                'totalRefunds': metrics.totalRefunds,
                'totalCashDrops': metrics.totalCashDrops,
                'totalPaidOuts': metrics.totalPaidOuts,
                'totalPaidIns': metrics.totalPaidIns,
              },
        operationId: _operationId('close_register_$sessionId'),
        actor: PosMutationActor.current(fallbackId: closedBy),
      );
    } catch (error) {
      throw Exception(displayError(error));
    }
  }

  /// Calculate total sales for a session (Paid orders only) — legacy method
  Future<double> getSessionSales(
    String branchId,
    DateTime openedAt, {
    String? sessionId,
  }) async {
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

    if (sessionId != null && sessionId.isNotEmpty) {
      final sessionSnap = await _db
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContains: branchId)
          .where('registerSessionId', isEqualTo: sessionId)
          .limit(5000)
          .get();
      for (final doc in sessionSnap.docs) {
        docsById[doc.id] = doc;
      }
    }

    final fallbackSnap = await _db
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: branchId)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(openedAt))
        .where('status', whereIn: ['paid', 'delivered', 'collected', 'served', 'completed']).get();
    for (final doc in fallbackSnap.docs) {
      final data = doc.data();
      final orderSessionId = data['registerSessionId']?.toString();
      if (sessionId != null &&
          sessionId.isNotEmpty &&
          orderSessionId != null &&
          orderSessionId != sessionId) {
        continue;
      }
      docsById[doc.id] = doc;
    }

    double total = 0;
    for (final doc in docsById.values) {
      final data = doc.data();
      final status = (data['status'] ?? '').toString().toLowerCase();
      final isPaid = ['paid', 'delivered', 'collected', 'served', 'completed'].contains(status) ||
          data['isPaid'] == true ||
          data['paymentStatus'] == 'paid';
      if (!isPaid) continue;
      total += (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
    }
    return PosMoney.fromDouble(total).toDouble();
  }

  /// Get session history for analytics (paginated)
  Future<List<PosRegisterSession>> getSessionHistory({
    required List<String> branchIds,
    required DateTime startDate,
    required DateTime endDate,
    int limit = 50,
  }) async {
    if (branchIds.isEmpty) return [];

    final cleanBranchIds = PosOrderQueryService.normalizeBranchIds(branchIds);
    final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    for (final ids in PosOrderQueryService.chunks(cleanBranchIds, 10)) {
      final query = await _db
          .collection('pos_registers')
          .where('branchId', whereIn: ids)
          .where('openedAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(startDate))
          .where('openedAt',
              isLessThanOrEqualTo: Timestamp.fromDate(DateTime(
                  endDate.year, endDate.month, endDate.day, 23, 59, 59)))
          .limit(limit)
          .get();
      for (final doc in query.docs) {
        byId[doc.id] = doc;
      }
    }

    final docs = byId.values.toList(growable: false)
      ..sort((a, b) {
        final aOpened = a.data()['openedAt'];
        final bOpened = b.data()['openedAt'];
        final aMs = aOpened is Timestamp ? aOpened.millisecondsSinceEpoch : 0;
        final bMs = bOpened is Timestamp ? bOpened.millisecondsSinceEpoch : 0;
        return bMs.compareTo(aMs);
      });

    return docs
        .take(limit)
        .map((doc) => PosRegisterSession.fromFirestore(doc))
        .toList();
  }

  String _todayString() {
    final now = TimeUtils.nowQatar();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  static double _round(double v) => PosMoney.fromDouble(v).toDouble();

  static String _operationId(String prefix) {
    final clean = prefix.replaceAll(RegExp(r'[^a-zA-Z0-9_]+'), '_');
    return '${clean}_${DateTime.now().microsecondsSinceEpoch}';
  }

  static DateTime? _millisToDate(dynamic value) {
    if (value is num && value > 0) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    final parsed = int.tryParse(value?.toString() ?? '');
    if (parsed != null && parsed > 0) {
      return DateTime.fromMillisecondsSinceEpoch(parsed);
    }
    return null;
  }

  static DateTime? _timestampToDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }

  static PosRegisterSession _sessionFromCallable(Map<String, dynamic> data) {
    return PosRegisterSession(
      id: data['id']?.toString() ?? '',
      branchIds: data['branchIds'] is List
          ? List<String>.from((data['branchIds'] as List)
              .map((value) => value.toString())
              .where((value) => value.trim().isNotEmpty))
          : const <String>[],
      openedBy: data['openedBy']?.toString() ?? '',
      openingBalance: (data['openingBalance'] as num?)?.toDouble() ?? 0.0,
      openedAt: _millisToDate(data['openedAtMillis']) ??
          _timestampToDate(data['openedAt']) ??
          TimeUtils.nowQatar(),
      closedAt: _millisToDate(data['closedAtMillis']) ??
          _timestampToDate(data['closedAt']),
      closingBalance: (data['closingBalance'] as num?)?.toDouble(),
      expectedBalance: (data['expectedBalance'] as num?)?.toDouble(),
      closedBy: data['closedBy']?.toString(),
      notes: data['notes']?.toString(),
      totalOrders: (data['totalOrders'] as num?)?.toInt() ?? 0,
      totalCancelled: (data['totalCancelled'] as num?)?.toInt() ?? 0,
      totalCashSales: (data['totalCashSales'] as num?)?.toDouble() ?? 0.0,
      totalCardSales: (data['totalCardSales'] as num?)?.toDouble() ?? 0.0,
      totalOnlineSales: (data['totalOnlineSales'] as num?)?.toDouble() ?? 0.0,
      totalRefunds: (data['totalRefunds'] as num?)?.toDouble() ?? 0.0,
      sessionDurationMinutes:
          (data['sessionDurationMinutes'] as num?)?.toInt() ?? 0,
      isForceClosed: data['isForceClosed'] == true,
      overriddenBy: data['overriddenBy']?.toString(),
      activeOrdersAtClose: (data['activeOrdersAtClose'] as num?)?.toInt() ?? 0,
    );
  }

  static dynamic _extractBoxedError(dynamic error) {
    dynamic current = error;
    for (int i = 0; i < 3; i++) {
      try {
        final nested = (current as dynamic).error;
        if (nested == null || identical(nested, current)) break;
        current = nested;
      } catch (_) {
        break;
      }
    }
    return current;
  }

  /// User-friendly error messages for register operations.
  static String displayError(dynamic error) {
    if (error == null) return 'Unknown error';
    final unboxed = _extractBoxedError(error);
    try {
      final details = (unboxed as dynamic).details;
      final reason = details is Map ? details['reason']?.toString() ?? '' : '';
      switch (reason) {
        case 'cash_register_disabled':
          return 'Cash register management is not enabled for this tier.';
        case 'register_already_open':
          return (unboxed as dynamic).message?.toString() ??
              'A register is already open for this branch.';
        case 'register_already_closed':
          return (unboxed as dynamic).message?.toString() ??
              'This register was already closed. Refresh POS.';
        case 'missing_branch':
          return 'Select one branch before using the register.';
        case 'branch_denied':
          return 'You do not have access to this branch register.';
        case 'register_missing':
          return 'Register session not found. Refresh POS and try again.';
        case 'pos_permission_denied':
          return 'POS register permission is required.';
      }
    } catch (_) {}

    String rawMessage;
    if (unboxed is FirebaseException) {
      final code = unboxed.code.trim().toLowerCase();
      final msg = (unboxed.message ?? '').trim();
      if (code == 'permission-denied') {
        return 'Permission denied. Verify your branch assignment and POS access, then try again.';
      }
      if (code == 'failed-precondition') {
        return 'Register lookup is not ready yet. Please wait a moment and try again. If it continues, deploy the Firestore indexes.';
      }
      if (code == 'unavailable' || code == 'deadline-exceeded') {
        return 'Firestore is temporarily unavailable. Please check the connection and try again.';
      }
      if (code == 'aborted') {
        return 'Another terminal updated the register at the same time. Please refresh POS and try again.';
      }
      rawMessage = msg.isNotEmpty ? msg : code;
    } else {
      String? dynamicMessage;
      try {
        dynamicMessage = (unboxed as dynamic).message?.toString().trim();
      } catch (_) {}
      rawMessage = (dynamicMessage != null && dynamicMessage.isNotEmpty)
          ? dynamicMessage
          : unboxed.toString().trim();
    }

    const excPrefix = 'Exception: ';
    const badStatePrefix = 'Bad state: ';
    var message = rawMessage;
    if (message.startsWith(excPrefix)) {
      message = message.substring(excPrefix.length).trim();
    }
    if (message.startsWith(badStatePrefix)) {
      message = message.substring(badStatePrefix.length).trim();
    }
    final normalized = message.toLowerCase();

    if (normalized.contains('dart exception thrown from converted future') ||
        normalized.contains('dart exception') ||
        normalized.contains('javascript error')) {
      return 'Could not complete the register update due to a connection or permission sync issue. Refresh POS and try again.';
    }
    if (normalized.contains('already open') ||
        normalized.contains('already closed')) {
      return message;
    }
    if (normalized.contains('permission-denied') ||
        normalized.contains('missing or insufficient permissions')) {
      return 'Permission denied. Please contact your administrator.';
    }
    if (normalized.contains('failed-precondition') ||
        normalized.contains('requires an index') ||
        normalized.contains('index')) {
      return 'Register lookup is not ready yet. Please wait a moment and try again. If it continues, deploy the Firestore indexes.';
    }
    if (normalized.contains('unavailable') ||
        normalized.contains('deadline-exceeded')) {
      return 'Firestore is temporarily unavailable. Please check the connection and try again.';
    }
    if (normalized.contains('not found') ||
        normalized.contains('no document to update')) {
      return 'Register session not found. Please refresh and try again.';
    }
    if (normalized.contains('network') || normalized.contains('timeout')) {
      return 'Network error. Please check your connection and try again.';
    }
    return message.isEmpty ? 'Something went wrong. Please try again.' : message;
  }

  /// Records physical cash drawer kicks to Firestore for loss-prevention audits.
  Future<void> logCashDrawerEvent({
    required String branchId,
    String? registerSessionId,
    required String openedBy,
    required String trigger, // 'cash_payment' | 'register_open' | 'register_close' | 'manual_no_sale' | 'test'
    String? reason,
    String? orderId,
    double? amount,
  }) async {
    if (branchId.isEmpty) return;
    try {
      await _db.collection('cash_drawer_events').add({
        'branchId': branchId,
        if (registerSessionId != null && registerSessionId.isNotEmpty)
          'registerSessionId': registerSessionId,
        'openedBy': openedBy,
        'trigger': trigger,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        if (orderId != null && orderId.trim().isNotEmpty)
          'orderId': orderId.trim(),
        if (amount != null) 'amount': amount,
        'timestamp': FieldValue.serverTimestamp(),
        'createdAt': TimeUtils.nowQatar(),
      });
    } catch (e) {
      // Non-blocking telemetry
      debugPrint('⚠️ [PosRegisterService] Failed to log cash drawer event: $e');
    }
  }
}
