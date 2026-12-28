// lib/services/pos/pos_register_service.dart
// Manages POS register opening/closing per day per branch (Odoo-style)
// Industry-grade: session metrics, force-close, payment breakdowns

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/pos/cash_denomination_breakdown.dart';
import '../../Widgets/TimeUtils.dart';
import 'pos_order_query_service.dart';
import 'pos_firestore_mutation_service.dart';
import 'pos_money.dart';
import '../promotions/discount_engine.dart';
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
  final String? zReportNumber;
  final String? openingPackNo;
  final String? closingPackNo;
  final CashDenominationBreakdown? openingDenominations;
  final CashDenominationBreakdown? closingDenominations;
  final String? modApprovedBy;
  final String? modApprovedUid;
  final int totalOrders;
  final int totalCancelled;
  final int totalRefundedOrders;
  final double totalCashSales;
  final double totalCardSales;
  final double totalOnlineSales;
  final double totalWalletSales;
  final double totalRefunds;
  final double totalCashRefunds;
  final double totalNonCashRefunds;
  final double grossSales;
  final double totalDiscounts;
  final double totalTax;
  final double totalExclusiveTax;
  final double totalInclusiveTax;
  final double totalServiceCharge;
  final double totalDeliveryFees;
  final double totalTips;
  final Map<String, double> aggregatorSales;
  final Map<String, double> channelBreakdown;
  final double totalCashDrops;
  final double totalPaidOuts;
  final double totalPaidIns;
  final double totalPartialDeposits;
  final int partialOrderCount;
  final bool metricsTruncated;
  final double? initialBlindCount;
  final int recountCount;
  final List<Map<String, dynamic>> recountHistory;
  final String? businessDate;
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
    this.zReportNumber,
    this.openingPackNo,
    this.closingPackNo,
    this.openingDenominations,
    this.closingDenominations,
    this.modApprovedBy,
    this.modApprovedUid,
    this.totalOrders = 0,
    this.totalCancelled = 0,
    this.totalRefundedOrders = 0,
    this.totalCashSales = 0.0,
    this.totalCardSales = 0.0,
    this.totalOnlineSales = 0.0,
    this.totalWalletSales = 0.0,
    this.totalRefunds = 0.0,
    this.totalCashRefunds = 0.0,
    this.totalNonCashRefunds = 0.0,
    this.grossSales = 0.0,
    this.totalDiscounts = 0.0,
    this.totalTax = 0.0,
    this.totalExclusiveTax = 0.0,
    this.totalInclusiveTax = 0.0,
    this.totalServiceCharge = 0.0,
    this.totalDeliveryFees = 0.0,
    this.totalTips = 0.0,
    this.aggregatorSales = const {},
    this.channelBreakdown = const {},
    this.totalCashDrops = 0.0,
    this.totalPaidOuts = 0.0,
    this.totalPaidIns = 0.0,
    this.totalPartialDeposits = 0.0,
    this.partialOrderCount = 0,
    this.metricsTruncated = false,
    this.initialBlindCount,
    this.recountCount = 0,
    this.recountHistory = const [],
    this.businessDate,
    this.sessionDurationMinutes = 0,
    this.isForceClosed = false,
    this.overriddenBy,
    this.activeOrdersAtClose = 0,
  });

  bool get isOpen => closedAt == null;

  double get totalSales =>
      totalCashSales + totalCardSales + totalOnlineSales + totalWalletSales;

  double get totalAggregatorSales =>
      aggregatorSales.values.fold(0.0, (acc, v) => acc + v);

  double get netSales =>
      (PosMoney.fromDouble(grossSales > 0 ? grossSales : totalSales) -
              PosMoney.fromDouble(totalDiscounts))
          .clampZero()
          .toDouble();

  double get effectiveCashRefunds =>
      (totalCashRefunds > 0 || totalNonCashRefunds > 0)
          ? totalCashRefunds
          : totalRefunds;

  double get averageTicket =>
      totalOrders > 0 ? totalSales / totalOrders : 0.0;

  /// Industry-Standard Cash Reconciliation Formula:
  /// Expected Cash = Opening Float + Cash Sales + Paid Ins - Cash Drops - Paid Outs - Cash Refunds
  /// Non-cash refunds (card/online/wallet) NEVER subtract from physical till cash.
  double get calculatedExpectedCash {
    final net = PosMoney.fromDouble(openingBalance) +
        PosMoney.fromDouble(totalCashSales) +
        PosMoney.fromDouble(totalPaidIns) -
        PosMoney.fromDouble(totalCashDrops) -
        PosMoney.fromDouble(totalPaidOuts) -
        PosMoney.fromDouble(effectiveCashRefunds);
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
    return (variance / exp.abs()) * 100;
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
          _parseFlexibleDate(data['openedAt']) ?? TimeUtils.nowQatar(),
      closedAt: _parseFlexibleDate(data['closedAt']),
      closingBalance: (data['closingBalance'] as num?)?.toDouble(),
      expectedBalance: (data['expectedBalance'] as num?)?.toDouble(),
      closedBy: data['closedBy'],
      notes: data['notes'],
      zReportNumber: data['zReportNumber']?.toString(),
      openingPackNo: data['openingPackNo']?.toString(),
      closingPackNo: data['closingPackNo']?.toString(),
      openingDenominations:
          CashDenominationBreakdown.fromMap(data['openingDenominations']),
      closingDenominations:
          CashDenominationBreakdown.fromMap(data['closingDenominations']),
      modApprovedBy: data['modApprovedBy']?.toString(),
      modApprovedUid: data['modApprovedUid']?.toString(),
      totalOrders: (data['totalOrders'] as num?)?.toInt() ?? 0,
      totalCancelled: (data['totalCancelled'] as num?)?.toInt() ?? 0,
      totalRefundedOrders: (data['totalRefundedOrders'] as num?)?.toInt() ?? 0,
      totalCashSales: (data['totalCashSales'] as num?)?.toDouble() ?? 0.0,
      totalCardSales: (data['totalCardSales'] as num?)?.toDouble() ?? 0.0,
      totalOnlineSales: (data['totalOnlineSales'] as num?)?.toDouble() ?? 0.0,
      totalWalletSales: (data['totalWalletSales'] as num?)?.toDouble() ?? 0.0,
      totalRefunds: (data['totalRefunds'] as num?)?.toDouble() ?? 0.0,
      totalCashRefunds: (data['totalCashRefunds'] as num?)?.toDouble() ?? 0.0,
      totalNonCashRefunds:
          (data['totalNonCashRefunds'] as num?)?.toDouble() ?? 0.0,
      grossSales: (data['grossSales'] as num?)?.toDouble() ?? 0.0,
      totalDiscounts: (data['totalDiscounts'] as num?)?.toDouble() ?? 0.0,
      totalTax: (data['totalTax'] as num?)?.toDouble() ?? 0.0,
      totalExclusiveTax: (data['totalExclusiveTax'] as num?)?.toDouble() ?? 0.0,
      totalInclusiveTax: (data['totalInclusiveTax'] as num?)?.toDouble() ?? 0.0,
      totalServiceCharge:
          (data['totalServiceCharge'] as num?)?.toDouble() ?? 0.0,
      totalDeliveryFees: (data['totalDeliveryFees'] as num?)?.toDouble() ?? 0.0,
      totalTips: (data['totalTips'] as num?)?.toDouble() ?? 0.0,
      aggregatorSales: _parseDoubleMap(data['aggregatorSales']),
      channelBreakdown: _parseDoubleMap(data['channelBreakdown']),
      totalCashDrops: (data['totalCashDrops'] as num?)?.toDouble() ?? 0.0,
      totalPaidOuts: (data['totalPaidOuts'] as num?)?.toDouble() ?? 0.0,
      totalPaidIns: (data['totalPaidIns'] as num?)?.toDouble() ?? 0.0,
      totalPartialDeposits:
          (data['totalPartialDeposits'] as num?)?.toDouble() ?? 0.0,
      partialOrderCount: (data['partialOrderCount'] as num?)?.toInt() ?? 0,
      metricsTruncated: data['metricsTruncated'] == true,
      initialBlindCount: (data['initialBlindCount'] as num?)?.toDouble(),
      recountCount: (data['recountCount'] as num?)?.toInt() ?? 0,
      recountHistory: _parseMapList(data['recountHistory']),
      businessDate:
          data['businessDate']?.toString() ?? data['date']?.toString(),
      sessionDurationMinutes:
          (data['sessionDurationMinutes'] as num?)?.toInt() ?? 0,
      isForceClosed: data['isForceClosed'] == true,
      overriddenBy: data['overriddenBy'],
      activeOrdersAtClose: (data['activeOrdersAtClose'] as num?)?.toInt() ?? 0,
    );
  }

  static DateTime? _parseFlexibleDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is num && raw > 0) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return DateTime.tryParse(raw.trim());
    }
    return null;
  }

  static List<Map<String, dynamic>> _parseMapList(dynamic raw) {
    if (raw is! Iterable) return const [];
    return raw
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList(growable: false);
  }

  static Map<String, double> _parseDoubleMap(dynamic raw) {
    if (raw is! Map) return const {};
    final out = <String, double>{};
    raw.forEach((k, v) {
      final key = k?.toString().trim() ?? '';
      if (key.isEmpty) return;
      final numVal =
          v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');
      if (numVal != null && numVal.isFinite) {
        out[key] = numVal;
      }
    });
    return out;
  }

  RegisterSessionMetrics toMetrics() => RegisterSessionMetrics(
        totalOrders: totalOrders,
        totalCancelled: totalCancelled,
        totalRefundedOrders: totalRefundedOrders,
        totalCashSales: totalCashSales,
        totalCardSales: totalCardSales,
        totalOnlineSales: totalOnlineSales,
        totalWalletSales: totalWalletSales,
        totalRefunds: totalRefunds,
        totalCashRefunds: totalCashRefunds,
        totalNonCashRefunds: totalNonCashRefunds,
        grossSales: grossSales,
        totalDiscounts: totalDiscounts,
        totalTax: totalTax,
        totalExclusiveTax: totalExclusiveTax,
        totalInclusiveTax: totalInclusiveTax,
        totalServiceCharge: totalServiceCharge,
        totalDeliveryFees: totalDeliveryFees,
        totalTips: totalTips,
        aggregatorSales: aggregatorSales,
        channelBreakdown: channelBreakdown,
        totalCashDrops: totalCashDrops,
        totalPaidOuts: totalPaidOuts,
        totalPaidIns: totalPaidIns,
        totalPartialDeposits: totalPartialDeposits,
        partialOrderCount: partialOrderCount,
        metricsTruncated: metricsTruncated,
        totalSales: totalSales,
      );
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
  final String? orderId;
  final String? operationId;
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
    this.orderId,
    this.operationId,
    required this.timestamp,
  });

  Map<String, dynamic> toMap({bool useServerTimestamp = true}) => {
        'registerSessionId': registerSessionId,
        'branchId': branchId,
        'type': type,
        'amount': amount,
        'reason': reason,
        'category': category,
        'performedBy': performedBy,
        if (approvedByManager != null && approvedByManager!.trim().isNotEmpty)
          'approvedByManager': approvedByManager!.trim(),
        if (orderId != null && orderId!.trim().isNotEmpty)
          'orderId': orderId!.trim(),
        if (operationId != null && operationId!.trim().isNotEmpty)
          'operationId': operationId!.trim(),
        'clientTimestamp': Timestamp.fromDate(timestamp),
        'timestamp': useServerTimestamp
            ? FieldValue.serverTimestamp()
            : Timestamp.fromDate(timestamp),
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
      orderId: data['orderId']?.toString(),
      operationId: data['operationId']?.toString(),
      timestamp: PosRegisterSession._parseFlexibleDate(data['timestamp']) ??
          PosRegisterSession._parseFlexibleDate(data['clientTimestamp']) ??
          TimeUtils.nowQatar(),
    );
  }
}

/// Breakdown of session sales and cash movements
class RegisterSessionMetrics {
  final int totalOrders; // Completed/paid POS orders (excludes cancelled/voided)
  final int totalCancelled;
  final int totalRefundedOrders;
  final double totalCashSales;
  final double totalCardSales;
  final double totalOnlineSales;
  final double totalWalletSales;
  final double totalRefunds;
  final double totalCashRefunds;
  final double totalNonCashRefunds;
  final double grossSales;
  final double totalDiscounts;
  final double totalTax;
  final double totalExclusiveTax;
  final double totalInclusiveTax;
  final double totalServiceCharge;
  final double totalDeliveryFees;
  final double totalTips;
  final Map<String, double> aggregatorSales;
  final Map<String, double> channelBreakdown;
  final double totalCashDrops;
  final double totalPaidOuts;
  final double totalPaidIns;
  final double totalPartialDeposits;
  final int partialOrderCount;
  final bool metricsTruncated;
  final bool metricsIncomplete;
  final double totalSales;
  final List<PosCashMovement> cashMovements;

  const RegisterSessionMetrics({
    required this.totalOrders,
    required this.totalCancelled,
    this.totalRefundedOrders = 0,
    required this.totalCashSales,
    required this.totalCardSales,
    required this.totalOnlineSales,
    this.totalWalletSales = 0.0,
    required this.totalRefunds,
    this.totalCashRefunds = 0.0,
    this.totalNonCashRefunds = 0.0,
    this.grossSales = 0.0,
    this.totalDiscounts = 0.0,
    this.totalTax = 0.0,
    this.totalExclusiveTax = 0.0,
    this.totalInclusiveTax = 0.0,
    this.totalServiceCharge = 0.0,
    this.totalDeliveryFees = 0.0,
    this.totalTips = 0.0,
    this.aggregatorSales = const {},
    this.channelBreakdown = const {},
    this.totalCashDrops = 0.0,
    this.totalPaidOuts = 0.0,
    this.totalPaidIns = 0.0,
    this.totalPartialDeposits = 0.0,
    this.partialOrderCount = 0,
    this.metricsTruncated = false,
    this.metricsIncomplete = false,
    required this.totalSales,
    this.cashMovements = const [],
  });

  /// Physical cash refunds only (falls back to legacy totalRefunds when split isn't populated).
  double get effectiveCashRefunds =>
      (totalCashRefunds > 0 || totalNonCashRefunds > 0)
          ? totalCashRefunds
          : totalRefunds;

  double get netSales {
    // When all orders in this shift were refunded (grossSales == 0, totalRefundedOrders > 0),
    // never fall back to totalSales tender receipts — net sales is 0.00.
    final baseGross = grossSales > 0
        ? grossSales
        : (totalOrders == 0 && totalRefundedOrders > 0 ? 0.0 : totalSales);
    return (PosMoney.fromDouble(baseGross) -
            PosMoney.fromDouble(totalDiscounts))
        .clampZero()
        .toDouble();
  }

  double get totalAggregatorSales =>
      aggregatorSales.values.fold(0.0, (acc, v) => acc + v);

  double get averageTicket {
    if (totalOrders <= 0) return 0.0;
    // Exclude open partial deposits and refunded orders from completed ticket average.
    final completedCollected =
        (totalSales - totalPartialDeposits - totalRefunds)
            .clamp(0.0, double.infinity);
    return completedCollected > 0 ? completedCollected / totalOrders : 0.0;
  }

  factory RegisterSessionMetrics.empty() => const RegisterSessionMetrics(
        totalOrders: 0,
        totalCancelled: 0,
        totalRefundedOrders: 0,
        totalCashSales: 0,
        totalCardSales: 0,
        totalOnlineSales: 0,
        totalWalletSales: 0,
        totalRefunds: 0,
        totalCashRefunds: 0,
        totalNonCashRefunds: 0,
        grossSales: 0,
        totalDiscounts: 0,
        totalTax: 0,
        totalExclusiveTax: 0,
        totalInclusiveTax: 0,
        totalServiceCharge: 0,
        totalDeliveryFees: 0,
        totalTips: 0,
        aggregatorSales: {},
        channelBreakdown: {},
        totalCashDrops: 0,
        totalPaidOuts: 0,
        totalPaidIns: 0,
        totalPartialDeposits: 0,
        partialOrderCount: 0,
        metricsTruncated: false,
        metricsIncomplete: false,
        totalSales: 0,
        cashMovements: [],
      );

  Map<String, dynamic> toPersistMap() => {
        'totalOrders': totalOrders,
        'totalCancelled': totalCancelled,
        'totalRefundedOrders': totalRefundedOrders,
        'totalCashSales': totalCashSales,
        'totalCardSales': totalCardSales,
        'totalOnlineSales': totalOnlineSales,
        'totalWalletSales': totalWalletSales,
        'totalRefunds': totalRefunds,
        'totalCashRefunds': totalCashRefunds,
        'totalNonCashRefunds': totalNonCashRefunds,
        'grossSales': grossSales,
        'totalDiscounts': totalDiscounts,
        'totalTax': totalTax,
        'totalExclusiveTax': totalExclusiveTax,
        'totalInclusiveTax': totalInclusiveTax,
        'totalServiceCharge': totalServiceCharge,
        'totalDeliveryFees': totalDeliveryFees,
        'totalTips': totalTips,
        'aggregatorSales': aggregatorSales,
        'channelBreakdown': channelBreakdown,
        'totalCashDrops': totalCashDrops,
        'totalPaidOuts': totalPaidOuts,
        'totalPaidIns': totalPaidIns,
        'totalPartialDeposits': totalPartialDeposits,
        'partialOrderCount': partialOrderCount,
        'metricsTruncated': metricsTruncated,
        'metricsIncomplete': metricsIncomplete,
      };
}

class PosRegisterService {
  PosRegisterService({FirebaseFirestore? firestore}) : _firestore = firestore;

  final FirebaseFirestore? _firestore;
  FirebaseFirestore get _db => _firestore ?? FirebaseFirestore.instance;

  // Static set to persist across service instances and app lifecycle
  static final Set<String> _locallyForceClosedSessionIds = {};

  /// Default business-day rollover hour in Qatar local time (04:00 AM).
  /// Shifts opened before midnight stay active past 00:00 until 04:00 AM
  /// instead of vanishing mid-service and being flagged as stale.
  static const int businessDayCutoffHour = 4;

  static String businessDateString({
    DateTime? now,
    int cutoffHour = businessDayCutoffHour,
  }) {
    final qatarNow = now ?? TimeUtils.nowQatar();
    final shifted = qatarNow.subtract(Duration(hours: cutoffHour));
    return '${shifted.year}-${shifted.month.toString().padLeft(2, '0')}-${shifted.day.toString().padLeft(2, '0')}';
  }

  /// Check if there's an open register session for this branch (today's business
  /// day preferred, falling back to any open overnight session).
  Future<PosRegisterSession?> getOpenSession(String branchId) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return null;
    final bizDate = businessDateString();

    final query = await _db
        .collection('pos_registers')
        .where('branchId', isEqualTo: cleanBranchId)
        .where('date', isEqualTo: bizDate)
        .where('closedAt', isNull: true)
        .limit(1)
        .get();

    if (query.docs.isNotEmpty) {
      return PosRegisterSession.fromFirestore(query.docs.first);
    }

    final fallback = await _db
        .collection('pos_registers')
        .where('branchIds', arrayContains: cleanBranchId)
        .where('date', isEqualTo: bizDate)
        .where('closedAt', isNull: true)
        .limit(1)
        .get();
    if (fallback.docs.isNotEmpty) {
      return PosRegisterSession.fromFirestore(fallback.docs.first);
    }

    // Check for any open session whose shift started before midnight/cutoff.
    final anyOpen = await _db
        .collection('pos_registers')
        .where('branchId', isEqualTo: cleanBranchId)
        .where('closedAt', isNull: true)
        .limit(5)
        .get();
    for (final doc in anyOpen.docs) {
      final d = doc.data();
      final docBizDate =
          d['businessDate']?.toString().trim() ?? d['date']?.toString().trim() ?? '';
      if (docBizDate == bizDate) {
        return PosRegisterSession.fromFirestore(doc);
      }
      final openedAt = PosRegisterSession._parseFlexibleDate(d['openedAt']);
      if (openedAt != null &&
          TimeUtils.nowQatar().difference(openedAt).inHours < 20) {
        return PosRegisterSession.fromFirestore(doc);
      }
    }
    return null;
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
      final sessionDate = data['businessDate']?.toString().trim() ??
          data['date']?.toString().trim() ??
          '';
      if (sessionDate == today) continue; // Current business day — not stale
      final openedAt = PosRegisterSession._parseFlexibleDate(data['openedAt']);
      if (openedAt != null &&
          TimeUtils.nowQatar().difference(openedAt).inHours < 20) {
        continue; // Active overnight shift within 20h window
      }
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
      final nowQatar = TimeUtils.nowQatar();
      for (final doc in snap.docs) {
        final d = doc.data();
        final dateStr = (d['businessDate'] ?? d['date'] ?? '').toString().trim();
        final openedAt = PosRegisterSession._parseFlexibleDate(d['openedAt']);
        final hoursOpen = openedAt != null ? nowQatar.difference(openedAt).inHours : 999;
        if (dateStr != today && hoursOpen >= 20) {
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
        final d = doc.data();
        final dateStr = (d['businessDate'] ?? d['date'] ?? '').toString().trim();
        final openedAt = PosRegisterSession._parseFlexibleDate(d['openedAt']);
        final hoursOpen = openedAt != null ? nowQatar.difference(openedAt).inHours : 999;
        if (dateStr != today && hoursOpen >= 20) {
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
        // Best-effort metrics snapshot so force-closed stale shifts still leave
        // a complete Z-report financial history instead of empty fields.
        RegisterSessionMetrics? staleMetrics;
        double? staleExpected;
        try {
          final docSnap = await _db.collection('pos_registers').doc(id).get();
          if (docSnap.exists) {
            final staleDoc = PosRegisterSession.fromFirestore(docSnap);
            staleMetrics = await computeSessionMetrics(
              branchId,
              staleDoc.openedAt,
              sessionId: id,
            );
            staleExpected = PosMoney.fromDouble(staleDoc.openingBalance +
                    staleMetrics.totalCashSales +
                    staleMetrics.totalPaidIns -
                    staleMetrics.totalCashDrops -
                    staleMetrics.totalPaidOuts -
                    staleMetrics.effectiveCashRefunds)
                .toDouble();
          }
        } catch (e) {
          debugPrint('⚠️ Stale register metrics snapshot skipped for $id: $e');
        }
        await PosFirestoreMutationService.instance.forceCloseRegister(
          branchId: branchId,
          sessionId: id,
          expectedBalance: staleExpected,
          metrics: staleMetrics?.toPersistMap(),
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

  /// Stream open register session for this branch (handles overnight shifts past 00:00).
  Stream<PosRegisterSession?> streamOpenSession(String branchId) {
    if (branchId.isEmpty) return Stream.value(null);
    return _db
        .collection('pos_registers')
        .where('branchId', isEqualTo: branchId)
        .where('closedAt', isNull: true)
        .limit(5)
        .snapshots()
        .map((snap) {
      if (snap.docs.isEmpty) return null;
      final bizDate = businessDateString();
      final sessions = snap.docs
          .where((d) => !_locallyForceClosedSessionIds.contains(d.id))
          .map(PosRegisterSession.fromFirestore)
          .toList();
      if (sessions.isEmpty) return null;
      sessions.sort((a, b) => b.openedAt.compareTo(a.openedAt));
      for (final s in sessions) {
        if ((s.businessDate ?? '') == bizDate) return s;
      }
      return sessions.first;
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
    String? openingPackNo,
    CashDenominationBreakdown? openingDenominations,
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
        openingPackNo: openingPackNo,
        openingDenominations: openingDenominations?.toMap(),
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
    const queryLimit = 5000;
    bool truncated = false;
    bool incomplete = false;
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

    if (sessionId != null && sessionId.isNotEmpty) {
      // 1. Orders created inside this register session
      final sessionSnap = await _db
          .collection(AppConstants.collectionOrders)
          .where('branchIds', arrayContains: branchId)
          .where('registerSessionId', isEqualTo: sessionId)
          .limit(queryLimit)
          .get();
      if (sessionSnap.docs.length >= queryLimit) truncated = true;
      for (final doc in sessionSnap.docs) {
        docsById[doc.id] = doc;
      }

      // 2. Orders created in an earlier shift / kiosk / QR and PAID in this session.
      // Uses `branchId ==` + `paymentRegisterSessionIds arrayContains` to stay
      // within Firestore's single array-contains clause limit.
      try {
        final paymentSnap = await _db
            .collection(AppConstants.collectionOrders)
            .where('branchId', isEqualTo: branchId)
            .where('paymentRegisterSessionIds', arrayContains: sessionId)
            .limit(queryLimit)
            .get();
        if (paymentSnap.docs.length >= queryLimit) truncated = true;
        for (final doc in paymentSnap.docs) {
          docsById[doc.id] = doc;
        }
      } catch (e) {
        incomplete = true;
        debugPrint(
            '⚠️ paymentRegisterSessionIds lookup failed — metrics marked incomplete: $e');
      }
    }

    // 3. Fallback for legacy POS orders created after openedAt without sessionId
    final fallbackSnap = await _db
        .collection(AppConstants.collectionOrders)
        .where('branchIds', arrayContains: branchId)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(openedAt))
        .limit(queryLimit)
        .get();
    if (fallbackSnap.docs.length >= queryLimit) truncated = true;
    for (final doc in fallbackSnap.docs) {
      final data = doc.data();
      final orderSessionId = data['registerSessionId']?.toString();
      final rawPaymentSessions = data['paymentRegisterSessionIds'];
      final paymentSessions = rawPaymentSessions is Iterable
          ? rawPaymentSessions.map((e) => e.toString()).toSet()
          : const <String>{};
      if (sessionId != null && sessionId.isNotEmpty) {
        final matchesOrderSession = orderSessionId == sessionId;
        final matchesPaymentSession = paymentSessions.contains(sessionId);
        final source = (data['source'] ?? data['orderSource'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        // Restrict unattributed fallback strictly to POS-originated orders so
        // external online/web/QR orders paid online never leak into till cash.
        final isUnattributed =
            (orderSessionId == null || orderSessionId.isEmpty) &&
                paymentSessions.isEmpty &&
                (source == 'pos' || source.isEmpty);
        if (!matchesOrderSession && !matchesPaymentSession && !isUnattributed) {
          continue;
        }
      }
      docsById[doc.id] = doc;
    }

    return computeMetricsFromOrders(
      orders: docsById.values.map((doc) => doc.data()).toList(),
      movements: await _fetchCashMovements(branchId, sessionId),
      sessionId: sessionId,
      sessionOpenedAt: openedAt,
      metricsTruncated: truncated,
      metricsIncomplete: incomplete,
    );
  }

  Future<List<PosCashMovement>> _fetchCashMovements(
    String branchId,
    String? sessionId,
  ) async {
    if (sessionId == null || sessionId.isEmpty) return const [];
    final movementsSnap = await _db
        .collection('pos_cash_movements')
        .where('branchId', isEqualTo: branchId)
        .where('registerSessionId', isEqualTo: sessionId)
        .get();
    final movements = movementsSnap.docs
        .map((doc) => PosCashMovement.fromFirestore(doc))
        .toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return movements;
  }

  /// Fetches cash movements for a session (used by X-Report / Z-Report reprint).
  Future<List<PosCashMovement>> getSessionMovements(
    String branchId,
    String sessionId,
  ) =>
      _fetchCashMovements(branchId, sessionId);

  /// Generates a sequential Z-Report number per branch per day (e.g. `Z-20261222-01`).
  Future<String> generateNextZReportNumber(String branchId) async {
    final now = TimeUtils.nowQatar();
    final dateCompact =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final today = _todayString();
    try {
      final snap = await _db
          .collection('pos_registers')
          .where('branchId', isEqualTo: branchId)
          .where('date', isEqualTo: today)
          .get();
      int closedCount = 0;
      for (final doc in snap.docs) {
        if (doc.data()['closedAt'] != null) closedCount++;
      }
      final seq = (closedCount + 1).toString().padLeft(2, '0');
      return 'Z-$dateCompact-$seq';
    } catch (_) {
      final fallback =
          (now.millisecondsSinceEpoch % 10000).toString().padLeft(4, '0');
      return 'Z-$dateCompact-$fallback';
    }
  }

  /// Pure, unit-testable industry-standard Z-Report & shift reconciliation engine.
  ///
  /// Key invariants:
  /// - Cancelled/voided orders never inflate completed order counts or sales.
  /// - Same-shift fully refunded cash orders include their original tender in
  ///   `totalCashSales` AND subtract `refundedAmount` in `totalCashRefunds` so net
  ///   drawer impact is `0.00` (no false shortage!).
  /// - Partially paid orders put actual cash/card received in tender totals and
  ///   `totalPartialDeposits`, WITHOUT inflating `totalOrders` or `grossSales`.
  /// - Per-payment `registerSessionId` (when present) isolates split/multi-shift
  ///   payments to the exact drawer that physically collected the money.
  /// - Non-cash refunds (card/online/wallet) NEVER subtract from Expected Cash in Drawer.
  /// - Aggregator orders (Talabat, Snoonu, Keeta, Rafeeq) are isolated in `aggregatorSales`
  ///   and NEVER affect POS till cash.
  /// - `grossSales` = pre-discount item subtotal; `netSales` = `grossSales - totalDiscounts`.
  static RegisterSessionMetrics computeMetricsFromOrders({
    required List<Map<String, dynamic>> orders,
    List<PosCashMovement> movements = const [],
    String? sessionId,
    DateTime? sessionOpenedAt,
    bool metricsTruncated = false,
    bool metricsIncomplete = false,
  }) {
    final cleanSessionId = sessionId?.trim() ?? '';
    int totalCompletedOrders = 0;
    int totalCancelled = 0;
    int totalRefundedOrders = 0;
    int partialOrderCount = 0;
    double totalCash = 0;
    double totalCard = 0;
    double totalOnline = 0;
    double totalWallet = 0;
    double totalCashRefunds = 0;
    double totalNonCashRefunds = 0;
    double totalPartialDeposits = 0;
    double grossSales = 0;
    double totalDiscounts = 0;
    double totalTax = 0;
    double totalExclusiveTax = 0;
    double totalInclusiveTax = 0;
    double totalServiceCharge = 0;
    double totalDeliveryFees = 0;
    double totalTips = 0;
    final aggregatorSales = <String, double>{};
    final channelBreakdown = <String, double>{};

    const cancelledStates = {
      'cancelled',
      'canceled',
      'void',
      'voided',
      'rejected',
      'failed',
      'force_cleared',
      'forcecleared',
      'dismiss_cancelled',
      'acknowledge_cancelled',
    };
    // Exclude 'served' from paidStates — unpaid dine-in orders that were served
    // must NEVER inflate paid sales or get bucketed into totalOnlineSales.
    const paidStates = {
      'paid',
      'delivered',
      'collected',
      'completed',
    };
    const inactivePaymentStates = {
      'failed',
      'cancelled',
      'canceled',
      'voided',
      'refunded',
    };
    const nonVoidedStatesForRefundRebuild = {
      'failed',
      'cancelled',
      'canceled',
      'voided',
    };

    bool belongsToThisSession(Map<String, dynamic> paymentMap, Map<String, dynamic> orderData) {
      if (cleanSessionId.isEmpty) return true;
      final paySid = paymentMap['registerSessionId']?.toString().trim() ?? '';
      if (paySid.isNotEmpty) return paySid == cleanSessionId;
      final orderSid = orderData['registerSessionId']?.toString().trim() ?? '';
      if (orderSid.isNotEmpty) return orderSid == cleanSessionId;
      return true;
    }

    bool orderCreatedInThisSession(Map<String, dynamic> orderData) {
      if (cleanSessionId.isEmpty) return true;
      final orderSid = orderData['registerSessionId']?.toString().trim() ?? '';
      if (orderSid.isNotEmpty) return orderSid == cleanSessionId;
      if (sessionOpenedAt != null) {
        final createdAt = PosRegisterSession._parseFlexibleDate(
          orderData['paidAt'] ?? orderData['timestamp'] ?? orderData['createdAt'],
        );
        if (createdAt != null) return !createdAt.isBefore(sessionOpenedAt);
      }
      return true;
    }

    void accumulatePaymentsForOrder(
      Map<String, dynamic> data,
      double orderTotal, {
      bool includeRefundedRows = false,
      required void Function(double amt, String method) onLeaf,
    }) {
      final skipStates = includeRefundedRows
          ? nonVoidedStatesForRefundRebuild
          : inactivePaymentStates;
      final statusLower = (data['status'] ?? data['orderStatus'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final payments = data['payments'] as List<dynamic>? ?? [];
      if (payments.isNotEmpty) {
        for (final p in payments) {
          if (p is! Map) continue;
          final pMap = Map<String, dynamic>.from(p);
          final pStatus = (pMap['status'] ?? '').toString().trim().toLowerCase();
          if (skipStates.contains(pStatus)) continue;
          if (!belongsToThisSession(pMap, data)) continue;
          final method = (pMap['method'] ?? '').toString().toLowerCase();
          final pRawAmt = (pMap['amount'] as num?)?.toDouble() ?? 0.0;
          final pChg = (pMap['change'] as num?)?.toDouble() ?? 0.0;
          final applied = (pMap['appliedAmount'] as num?)?.toDouble() ??
              ((pRawAmt - pChg) > 0 ? (pRawAmt - pChg) : 0.0);

          final nestedPayments = (pMap['payments'] as List<dynamic>?) ??
              (pMap['splits'] as List<dynamic>?);
          if (nestedPayments != null && nestedPayments.isNotEmpty) {
            for (final np in nestedPayments) {
              if (np is! Map) continue;
              final npMap = Map<String, dynamic>.from(np);
              final npStatus =
                  (npMap['status'] ?? '').toString().trim().toLowerCase();
              if (skipStates.contains(npStatus)) continue;
              if (!belongsToThisSession(npMap, data)) continue;
              final nestedMethod =
                  (npMap['method'] ?? '').toString().toLowerCase();
              final npRawAmt = (npMap['amount'] as num?)?.toDouble() ?? 0.0;
              final npChg = (npMap['change'] as num?)?.toDouble() ?? 0.0;
              final nestedApplied =
                  (npMap['appliedAmount'] as num?)?.toDouble() ??
                      ((npRawAmt - npChg) > 0 ? (npRawAmt - npChg) : 0.0);
              onLeaf(nestedApplied, nestedMethod);
            }
          } else {
            onLeaf(applied, method);
          }
        }
      } else if (orderCreatedInThisSession(data) &&
          (paidStates.contains(statusLower) ||
              data['isPaid'] == true ||
              (data['paymentStatus'] ?? '').toString().toLowerCase().trim() ==
                  'paid')) {
        final method = (data['paymentMethod'] ?? '').toString().toLowerCase();
        onLeaf(orderTotal, method);
      }
    }

    final refundedOrderIds = <String>{};
    for (final data in orders) {
      final orderIdForDedup = (data['id'] ?? data['docId'] ?? data['orderId'] ?? '')
          .toString()
          .trim();
      final status = (data['status'] ?? data['orderStatus'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final orderStatus =
          (data['orderStatus'] ?? '').toString().trim().toLowerCase();
      final paymentStatus =
          (data['paymentStatus'] ?? '').toString().trim().toLowerCase();

      final isRefundedStatus = status == 'refunded' ||
          orderStatus == 'refunded' ||
          paymentStatus == 'refunded';
      final isCancelled = cancelledStates.contains(status) ||
          cancelledStates.contains(orderStatus);

      if (isCancelled && !isRefundedStatus) {
        totalCancelled++;
        continue;
      }

      final aggregatorName = _detectAggregatorName(data);
      final isAggregatorOrder = aggregatorName != null;

      // Always extract refunds — even when status == 'refunded' or cancelled+refunded.
      // Never assume unpaid orderTotal was refunded when paidAmount < orderTotal.
      final explicitRefundAmt =
          (data['refundedAmount'] as num?)?.toDouble() ??
              (data['refundAmount'] as num?)?.toDouble() ??
              0.0;
      final orderTotal = (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
      final recordedPaidAmt = (data['paidAmount'] as num?)?.toDouble() ?? 0.0;
      final refundableCap = recordedPaidAmt > 0.005
          ? (orderTotal > 0 ? recordedPaidAmt.clamp(0.0, orderTotal) : recordedPaidAmt)
          : orderTotal;
      final refundedAmt = explicitRefundAmt > 0
          ? explicitRefundAmt
          : (isRefundedStatus && !isCancelled ? refundableCap : 0.0);

      if (refundedAmt > 0) {
        totalRefundedOrders++;
        if (orderIdForDedup.isNotEmpty) {
          refundedOrderIds.add(orderIdForDedup);
        }
        if (isAggregatorOrder) {
          totalNonCashRefunds += refundedAmt;
        } else {
          final cashShare = _estimateCashRefundAmount(data, refundedAmt);
          totalCashRefunds += cashShare;
          totalNonCashRefunds +=
              (refundedAmt - cashShare).clamp(0.0, refundedAmt);
        }
      }

      if (isRefundedStatus) {
        // Include tenders originally captured in THIS session (by per-payment
        // belongsToThisSession, NOT orderCreatedInThisSession) so cross-shift
        // kiosk/QR orders paid & refunded in this shift net to 0.00.
        if (!isAggregatorOrder) {
          final hasPayments =
              (data['payments'] as List<dynamic>?)?.isNotEmpty == true;
          final hadOriginalTender =
              hasPayments || data['isPaid'] == true || paymentStatus == 'paid' || paymentStatus == 'refunded';
          if (hadOriginalTender) {
            accumulatePaymentsForOrder(
              data,
              refundableCap,
              includeRefundedRows: true,
              onLeaf: (amt, method) {
                _addToMethod(method, amt,
                    cashRef: (v) => totalCash += v,
                    cardRef: (v) => totalCard += v,
                    onlineRef: (v) => totalOnline += v,
                    walletRef: (v) => totalWallet += v);
              },
            );
          }
        }
        // Fully refunded orders never count as completed sales revenue.
        continue;
      }

      // Check payment presence & detect partial vs fully paid orders.
      final payments = data['payments'] as List<dynamic>? ?? [];
      double orderPaidInAllSessions =
          (data['paidAmount'] as num?)?.toDouble() ?? 0.0;
      if (orderPaidInAllSessions <= 0 && payments.isNotEmpty) {
        for (final p in payments) {
          if (p is! Map) continue;
          final pStatus = (p['status'] ?? '').toString().trim().toLowerCase();
          if (inactivePaymentStates.contains(pStatus)) continue;
          final nested = (p['payments'] as List<dynamic>?) ??
              (p['splits'] as List<dynamic>?);
          if (nested != null && nested.isNotEmpty) {
            for (final np in nested) {
              if (np is! Map) continue;
              final npStatus =
                  (np['status'] ?? '').toString().trim().toLowerCase();
              if (inactivePaymentStates.contains(npStatus)) continue;
              final npRawAmt = (np['amount'] as num?)?.toDouble() ?? 0.0;
              final npChg = (np['change'] as num?)?.toDouble() ?? 0.0;
              orderPaidInAllSessions +=
                  (np['appliedAmount'] as num?)?.toDouble() ??
                      ((npRawAmt - npChg) > 0 ? (npRawAmt - npChg) : 0.0);
            }
          } else {
            final pRawAmt = (p['amount'] as num?)?.toDouble() ?? 0.0;
            final pChg = (p['change'] as num?)?.toDouble() ?? 0.0;
            orderPaidInAllSessions +=
                (p['appliedAmount'] as num?)?.toDouble() ??
                    ((pRawAmt - pChg) > 0 ? (pRawAmt - pChg) : 0.0);
          }
        }
      }
      final isExplicitlyPartial = paymentStatus == 'partial' ||
          (orderPaidInAllSessions > 0.01 &&
              orderTotal > 0.01 &&
              orderPaidInAllSessions < orderTotal - 0.01 &&
              data['isPaid'] != true &&
              paymentStatus != 'paid');

      final isPaid = payments.isNotEmpty ||
          paidStates.contains(status) ||
          data['isPaid'] == true ||
          paymentStatus == 'paid';
      if (!isPaid) {
        continue;
      }

      // Aggregator orders are tracked separately and excluded from POS till cash
      if (isAggregatorOrder) {
        aggregatorSales[aggregatorName] =
            _round((aggregatorSales[aggregatorName] ?? 0.0) + orderTotal);
        channelBreakdown[aggregatorName] =
            _round((channelBreakdown[aggregatorName] ?? 0.0) + orderTotal);
        continue;
      }

      // Record tenders actually received in THIS register session
      double receivedThisSession = 0.0;
      accumulatePaymentsForOrder(
        data,
        orderTotal,
        onLeaf: (amt, method) {
          receivedThisSession += amt;
          _addToMethod(method, amt,
              cashRef: (v) => totalCash += v,
              cardRef: (v) => totalCard += v,
              onlineRef: (v) => totalOnline += v,
              walletRef: (v) => totalWallet += v);
        },
      );

      // Partial payments put cash/card in the till today WITHOUT inflating
      // completed order counts or full-bill gross/net sales waterfall.
      if (isExplicitlyPartial) {
        partialOrderCount++;
        totalPartialDeposits += receivedThisSession;
        continue;
      }

      // Only count order revenue/waterfall on the session where it settled
      // (prevents double-counting order count across shifts when split-paid).
      if (cleanSessionId.isNotEmpty &&
          receivedThisSession <= 0.001 &&
          !orderCreatedInThisSession(data)) {
        continue;
      }

      totalCompletedOrders++;

      // Waterfall components
      final orderDiscount = DiscountEngine.resolveOrderDiscount(data);
      final rawItems = data['items'] ?? data['orderItems'];
      final itemDiscounts = rawItems is Iterable
          ? DiscountEngine.resolveItemDiscountTotal(rawItems)
          : 0.0;
      final discount = orderDiscount + itemDiscounts;
      final tax = (data['taxAmount'] as num?)?.toDouble() ??
          (data['tax'] as num?)?.toDouble() ??
          0.0;
      final hasTaxSplit = (data.containsKey('exclusiveTaxAmount') &&
              data['exclusiveTaxAmount'] != null) ||
          (data.containsKey('inclusiveTaxAmount') &&
              data['inclusiveTaxAmount'] != null);
      final isInclusiveOrder = data['taxInclusive'] == true ||
          data['isTaxInclusive'] == true ||
          data['pricesIncludeTax'] == true ||
          data['taxIncludedInTotal'] == true;
      final exclusiveTax = hasTaxSplit
          ? ((data['exclusiveTaxAmount'] as num?)?.toDouble() ?? 0.0)
          : (isInclusiveOrder ? 0.0 : tax);
      final inclusiveTax = hasTaxSplit
          ? ((data['inclusiveTaxAmount'] as num?)?.toDouble() ?? 0.0)
          : (isInclusiveOrder ? tax : 0.0);
      final serviceCharge =
          (data['serviceCharge'] as num?)?.toDouble() ?? 0.0;
      final deliveryFee = (data['deliveryFee'] as num?)?.toDouble() ?? 0.0;
      final tip = (data['tipAmount'] as num?)?.toDouble() ??
          (data['tip'] as num?)?.toDouble() ??
          0.0;
      final rawSubtotal = (data['subtotal'] as num?)?.toDouble() ?? 0.0;
      // Strip inclusiveTax from itemSubtotal so grossSales/netSales stay ex-tax
      // matching ProfitLossService and dashboardLedger.js.
      final itemSubtotal = rawSubtotal > 0
          ? ((rawSubtotal + itemDiscounts) - inclusiveTax)
              .clamp(0.0, double.infinity)
          : (orderTotal - exclusiveTax - inclusiveTax - serviceCharge - deliveryFee + discount)
              .clamp(0.0, double.infinity);

      // Scale waterfall and channel amounts pro-rata for partial refunds.
      final partialRefundFactor = (refundedAmt > 0 && orderTotal > 0)
          ? ((orderTotal - refundedAmt).clamp(0.0, orderTotal) / orderTotal)
          : 1.0;

      grossSales += itemSubtotal * partialRefundFactor;
      totalDiscounts += discount * partialRefundFactor;
      totalTax += tax * partialRefundFactor;
      totalExclusiveTax += exclusiveTax * partialRefundFactor;
      totalInclusiveTax += inclusiveTax * partialRefundFactor;
      totalServiceCharge += serviceCharge * partialRefundFactor;
      totalDeliveryFees += deliveryFee * partialRefundFactor;
      totalTips += tip * partialRefundFactor;

      // Channel breakdown
      final channel = _detectChannelName(data);
      channelBreakdown[channel] =
          _round((channelBreakdown[channel] ?? 0.0) + (orderTotal * partialRefundFactor));
    }

    double totalCashDrops = 0;
    double totalPaidOuts = 0;
    double totalPaidIns = 0;

    for (final m in movements) {
      final type = m.type.toLowerCase();
      if (type == 'cash_drop') {
        totalCashDrops += m.amount;
      } else if (type == 'paid_out') {
        totalPaidOuts += m.amount;
      } else if (type == 'paid_in') {
        totalPaidIns += m.amount;
      } else if (type == 'refund' || type == 'cash_refund') {
        final mvOrderId = (m.orderId ?? '').trim();
        // Avoid double-counting when the order's refundedAmount was already subtracted above.
        if (mvOrderId.isEmpty || !refundedOrderIds.contains(mvOrderId)) {
          totalCashRefunds += m.amount;
        }
      }
    }

    final totalRefunds = _round(totalCashRefunds + totalNonCashRefunds);
    return RegisterSessionMetrics(
      totalOrders: totalCompletedOrders,
      totalCancelled: totalCancelled,
      totalRefundedOrders: totalRefundedOrders,
      totalCashSales: _round(totalCash),
      totalCardSales: _round(totalCard),
      totalOnlineSales: _round(totalOnline),
      totalWalletSales: _round(totalWallet),
      totalRefunds: totalRefunds,
      totalCashRefunds: _round(totalCashRefunds),
      totalNonCashRefunds: _round(totalNonCashRefunds),
      grossSales: _round(grossSales),
      totalDiscounts: _round(totalDiscounts),
      totalTax: _round(totalTax),
      totalExclusiveTax: _round(totalExclusiveTax),
      totalInclusiveTax: _round(totalInclusiveTax),
      totalServiceCharge: _round(totalServiceCharge),
      totalDeliveryFees: _round(totalDeliveryFees),
      totalTips: _round(totalTips),
      aggregatorSales: aggregatorSales,
      channelBreakdown: channelBreakdown,
      totalCashDrops: _round(totalCashDrops),
      totalPaidOuts: _round(totalPaidOuts),
      totalPaidIns: _round(totalPaidIns),
      totalPartialDeposits: _round(totalPartialDeposits),
      partialOrderCount: partialOrderCount,
      metricsTruncated: metricsTruncated,
      metricsIncomplete: metricsIncomplete,
      totalSales: _round(totalCash + totalCard + totalOnline + totalWallet),
      cashMovements: movements,
    );
  }

  static String? _detectAggregatorName(Map<String, dynamic> data) {
    final candidates = [
      data['aggregator'],
      data['aggregatorName'],
      data['aggregatorSource'],
      data['platform'],
      data['source'],
      data['channel'],
    ];
    for (final raw in candidates) {
      final val = (raw ?? '').toString().trim().toLowerCase();
      if (val.isEmpty) continue;
      if (val.contains('talabat')) return 'talabat';
      if (val.contains('snoonu')) return 'snoonu';
      if (val.contains('keeta')) return 'keeta';
      if (val.contains('rafeeq') || val.contains('rafeq')) return 'rafeeq';
    }
    if (data['isAggregatorOrder'] == true || data['isAggregator'] == true) {
      final fallback = (data['aggregatorSource'] ??
              data['aggregatorId'] ??
              data['aggregatorName'] ??
              data['source'] ??
              '')
          .toString()
          .trim()
          .toLowerCase();
      if (fallback.isNotEmpty) return fallback;
    }
    return null;
  }

  static String _detectChannelName(Map<String, dynamic> data) {
    final source = (data['source'] ?? '').toString().trim().toLowerCase();
    if (source.contains('kiosk')) return 'kiosk';
    if (source.contains('whatsapp')) return 'whatsapp';
    if (source.contains('web') || source.contains('qr')) return 'web';

    final orderType = (data['orderType'] ?? data['Order_type'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (orderType.contains('dine') || orderType.contains('table')) {
      return 'dine_in';
    }
    if (orderType.contains('take') || orderType.contains('pickup')) {
      return 'takeaway';
    }
    if (orderType.contains('deliver')) return 'delivery';
    return 'pos';
  }

  static double _estimateCashRefundAmount(
    Map<String, dynamic> data,
    double refundedAmt,
  ) {
    final explicitMethod =
        (data['refundMethod'] ?? '').toString().trim().toLowerCase();
    if (explicitMethod.isNotEmpty) {
      return explicitMethod == 'cash' ? refundedAmt : 0.0;
    }

    final payments = data['payments'] as List<dynamic>? ?? [];
    if (payments.isNotEmpty) {
      // Exclude only truly failed/cancelled/voided rows — NOT 'refunded' —
      // so refunded split orders still reconstruct the original cash share.
      const inactiveStates = {
        'failed',
        'cancelled',
        'canceled',
        'voided',
      };
      double cashPaid = 0.0;
      double totalPaid = 0.0;

      void visitPayment(Map p) {
        final pStatus = (p['status'] ?? '').toString().trim().toLowerCase();
        if (inactiveStates.contains(pStatus)) return;
        final nested = (p['payments'] as List<dynamic>?) ??
            (p['splits'] as List<dynamic>?);
        if (nested != null && nested.isNotEmpty) {
          for (final np in nested) {
            if (np is Map) visitPayment(np);
          }
          return;
        }
        final rawAmt = (p['amount'] as num?)?.toDouble() ?? 0.0;
        final chg = (p['change'] as num?)?.toDouble() ?? 0.0;
        final amt = (p['appliedAmount'] as num?)?.toDouble() ??
            ((rawAmt - chg) > 0 ? (rawAmt - chg) : 0.0);
        if (amt <= 0) return;
        final m = (p['method'] ?? '').toString().trim().toLowerCase();
        totalPaid += amt;
        if (m == 'cash') cashPaid += amt;
      }

      for (final p in payments) {
        if (p is Map) visitPayment(p);
      }
      if (totalPaid > 0) {
        return _round(refundedAmt * (cashPaid / totalPaid));
      }
    }

    final fallbackMethod =
        (data['paymentMethod'] ?? '').toString().trim().toLowerCase();
    return fallbackMethod == 'cash' ? refundedAmt : 0.0;
  }

  Future<void> _writeCashMovementTransactional({
    required String branchId,
    required String sessionId,
    required String type,
    required double amount,
    required String reason,
    required String category,
    required String performedBy,
    String? approvedByManager,
    String? orderId,
    String? operationId,
  }) async {
    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError('Movement amount must be a finite number greater than zero.');
    }
    final cleanBranchId = branchId.trim();
    final cleanSessionId = sessionId.trim();
    if (cleanBranchId.isEmpty || cleanSessionId.isEmpty) {
      throw ArgumentError('Branch and register session are required.');
    }
    final id = operationId?.trim().isNotEmpty == true
        ? operationId!.trim()
        : _operationId(type);
    final movement = PosCashMovement(
      id: id,
      registerSessionId: cleanSessionId,
      branchId: cleanBranchId,
      type: type,
      amount: _round(amount),
      reason: reason,
      category: category,
      performedBy: performedBy,
      approvedByManager: approvedByManager,
      orderId: orderId,
      operationId: id,
      timestamp: TimeUtils.nowQatar(),
    );
    final sessionRef = _db.collection('pos_registers').doc(cleanSessionId);
    final moveRef = _db.collection('pos_cash_movements').doc(movement.id);
    await _db.runTransaction((tx) async {
      final existing = await tx.get(moveRef);
      if (existing.exists) return; // Idempotent retry
      final sessionSnap = await tx.get(sessionRef);
      if (!sessionSnap.exists) {
        throw StateError('Register session not found.');
      }
      if (sessionSnap.data()?['closedAt'] != null) {
        throw StateError('Cannot record a cash movement on a closed register.');
      }
      tx.set(moveRef, movement.toMap());
    });
  }

  /// Records a cash drop (safe drop) from till to back-office safe
  Future<void> recordCashDrop({
    required String branchId,
    required String sessionId,
    required double amount,
    required String reason,
    required String performedBy,
    String? approvedByManager,
    String? operationId,
  }) async {
    await _writeCashMovementTransactional(
      branchId: branchId,
      sessionId: sessionId,
      type: 'cash_drop',
      amount: amount,
      reason: reason,
      category: 'bank_drop',
      performedBy: performedBy,
      approvedByManager: approvedByManager,
      operationId: operationId,
    );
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
    String? operationId,
  }) async {
    await _writeCashMovementTransactional(
      branchId: branchId,
      sessionId: sessionId,
      type: 'paid_out',
      amount: amount,
      reason: reason,
      category: category,
      performedBy: performedBy,
      approvedByManager: approvedByManager,
      operationId: operationId,
    );
  }

  /// Records a paid in (cash float top-up into till)
  Future<void> recordPaidIn({
    required String branchId,
    required String sessionId,
    required double amount,
    required String reason,
    required String performedBy,
    String? approvedByManager,
    String? operationId,
  }) async {
    await _writeCashMovementTransactional(
      branchId: branchId,
      sessionId: sessionId,
      type: 'paid_in',
      amount: amount,
      reason: reason,
      category: 'float_add',
      performedBy: performedBy,
      approvedByManager: approvedByManager,
      operationId: operationId,
    );
  }

  /// Records a cash refund paid out from the till (supports cross-shift refunds).
  Future<void> recordCashRefund({
    required String branchId,
    required String sessionId,
    required double amount,
    required String reason,
    required String performedBy,
    String? approvedByManager,
    String? orderId,
    String? operationId,
  }) async {
    await _writeCashMovementTransactional(
      branchId: branchId,
      sessionId: sessionId,
      type: 'cash_refund',
      amount: amount,
      reason: reason,
      category: 'refund',
      performedBy: performedBy,
      approvedByManager: approvedByManager,
      orderId: orderId,
      operationId: operationId,
    );
  }

  /// Closes register with mandatory manager PIN override verification (MOD sign-off)
  Future<String?> closeRegisterWithAudit({
    required String sessionId,
    required double closingBalance,
    required double expectedBalance,
    required String closedBy,
    String? managerPinOverride,
    String? modApprovedBy,
    String? modApprovedUid,
    String? closingPackNo,
    CashDenominationBreakdown? closingDenominations,
    String? zReportNumber,
    String? notes,
    RegisterSessionMetrics? metrics,
    double? initialBlindCount,
    int recountCount = 0,
    List<Map<String, dynamic>> recountHistory = const [],
    bool isForceClosed = false,
    int activeOrdersAtClose = 0,
    int sessionDurationMinutes = 0,
  }) async {
    final variance = closingBalance - expectedBalance;
    const allowedDiscrepancy = 2.0;

    if (variance.abs() > allowedDiscrepancy) {
      if ((managerPinOverride == null || managerPinOverride.trim().isEmpty) &&
          (modApprovedBy == null || modApprovedBy.trim().isEmpty)) {
        throw StateError(
          'Cash discrepancy of ${variance.toStringAsFixed(2)} exceeds allowed threshold. '
          'Manager PIN override is strictly required to close the register.',
        );
      }
    }

    return closeRegister(
      sessionId: sessionId,
      closingBalance: closingBalance,
      expectedBalance: expectedBalance,
      closedBy: closedBy,
      notes: notes,
      closingPackNo: closingPackNo,
      closingDenominations: closingDenominations,
      zReportNumber: zReportNumber,
      modApprovedBy: modApprovedBy ?? managerPinOverride,
      modApprovedUid: modApprovedUid,
      metrics: metrics,
      initialBlindCount: initialBlindCount,
      recountCount: recountCount,
      recountHistory: recountHistory,
      isForceClosed: isForceClosed,
      overriddenBy: managerPinOverride ?? modApprovedBy,
      activeOrdersAtClose: activeOrdersAtClose,
      sessionDurationMinutes: sessionDurationMinutes,
    );
  }

  static void _addToMethod(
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

  /// INDUSTRY GRADE: Close the register session with transaction guard &
  /// atomic sequential Z-Report numbering.
  /// Returns the assigned Z-Report number.
  Future<String?> closeRegister({
    required String sessionId,
    required double closingBalance,
    required double expectedBalance,
    required String closedBy,
    String? notes,
    String? closingPackNo,
    CashDenominationBreakdown? closingDenominations,
    String? zReportNumber,
    String? modApprovedBy,
    String? modApprovedUid,
    RegisterSessionMetrics? metrics,
    double? initialBlindCount,
    int recountCount = 0,
    List<Map<String, dynamic>> recountHistory = const [],
    bool isForceClosed = false,
    String? overriddenBy,
    int activeOrdersAtClose = 0,
    int sessionDurationMinutes = 0,
  }) async {
    try {
      return await PosFirestoreMutationService.instance.closeRegister(
        sessionId: sessionId,
        closingBalance: closingBalance,
        expectedBalance: expectedBalance,
        closedBy: closedBy,
        notes: notes,
        closingPackNo: closingPackNo,
        closingDenominations: closingDenominations?.toMap(),
        zReportNumber: zReportNumber,
        modApprovedBy: modApprovedBy,
        modApprovedUid: modApprovedUid,
        initialBlindCount: initialBlindCount,
        recountCount: recountCount,
        recountHistory: recountHistory,
        isForceClosed: isForceClosed,
        overriddenBy: overriddenBy,
        activeOrdersAtClose: activeOrdersAtClose,
        sessionDurationMinutes: sessionDurationMinutes,
        metrics: metrics == null
            ? const <String, dynamic>{}
            : metrics.toPersistMap(),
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
    final startBoundary = TimeUtils.restaurantDateTime(
      startDate.year,
      startDate.month,
      startDate.day,
      0,
      0,
      0,
    );
    final endBoundary = TimeUtils.restaurantDateTime(
      endDate.year,
      endDate.month,
      endDate.day,
      23,
      59,
      59,
    ).add(const Duration(milliseconds: 999));
    for (final ids in PosOrderQueryService.chunks(cleanBranchIds, 10)) {
      final query = await _db
          .collection('pos_registers')
          .where('branchId', whereIn: ids)
          .where('openedAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(startBoundary))
          .where('openedAt',
              isLessThanOrEqualTo: Timestamp.fromDate(endBoundary))
          .orderBy('openedAt', descending: true)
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

  String _todayString() => businessDateString();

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
      openingPackNo: data['openingPackNo']?.toString(),
      closingPackNo: data['closingPackNo']?.toString(),
      openingDenominations:
          CashDenominationBreakdown.fromMap(data['openingDenominations']),
      closingDenominations:
          CashDenominationBreakdown.fromMap(data['closingDenominations']),
      zReportNumber: data['zReportNumber']?.toString(),
      modApprovedBy: data['modApprovedBy']?.toString(),
      modApprovedUid: data['modApprovedUid']?.toString(),
      totalOrders: (data['totalOrders'] as num?)?.toInt() ?? 0,
      totalCancelled: (data['totalCancelled'] as num?)?.toInt() ?? 0,
      totalRefundedOrders: (data['totalRefundedOrders'] as num?)?.toInt() ?? 0,
      totalCashSales: (data['totalCashSales'] as num?)?.toDouble() ?? 0.0,
      totalCardSales: (data['totalCardSales'] as num?)?.toDouble() ?? 0.0,
      totalOnlineSales: (data['totalOnlineSales'] as num?)?.toDouble() ?? 0.0,
      totalWalletSales: (data['totalWalletSales'] as num?)?.toDouble() ?? 0.0,
      totalRefunds: (data['totalRefunds'] as num?)?.toDouble() ?? 0.0,
      totalCashRefunds: (data['totalCashRefunds'] as num?)?.toDouble() ?? 0.0,
      totalNonCashRefunds:
          (data['totalNonCashRefunds'] as num?)?.toDouble() ?? 0.0,
      grossSales: (data['grossSales'] as num?)?.toDouble() ?? 0.0,
      totalDiscounts: (data['totalDiscounts'] as num?)?.toDouble() ?? 0.0,
      totalTax: (data['totalTax'] as num?)?.toDouble() ?? 0.0,
      totalExclusiveTax: (data['totalExclusiveTax'] as num?)?.toDouble() ?? 0.0,
      totalInclusiveTax: (data['totalInclusiveTax'] as num?)?.toDouble() ?? 0.0,
      totalServiceCharge:
          (data['totalServiceCharge'] as num?)?.toDouble() ?? 0.0,
      totalDeliveryFees: (data['totalDeliveryFees'] as num?)?.toDouble() ?? 0.0,
      totalTips: (data['totalTips'] as num?)?.toDouble() ?? 0.0,
      aggregatorSales: PosRegisterSession._parseDoubleMap(data['aggregatorSales']),
      channelBreakdown: PosRegisterSession._parseDoubleMap(data['channelBreakdown']),
      totalCashDrops: (data['totalCashDrops'] as num?)?.toDouble() ?? 0.0,
      totalPaidOuts: (data['totalPaidOuts'] as num?)?.toDouble() ?? 0.0,
      totalPaidIns: (data['totalPaidIns'] as num?)?.toDouble() ?? 0.0,
      totalPartialDeposits:
          (data['totalPartialDeposits'] as num?)?.toDouble() ?? 0.0,
      partialOrderCount: (data['partialOrderCount'] as num?)?.toInt() ?? 0,
      metricsTruncated: data['metricsTruncated'] == true,
      initialBlindCount: (data['initialBlindCount'] as num?)?.toDouble(),
      recountCount: (data['recountCount'] as num?)?.toInt() ?? 0,
      recountHistory: PosRegisterSession._parseMapList(data['recountHistory']),
      businessDate:
          data['businessDate']?.toString() ?? data['date']?.toString(),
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
    debugPrint('❌ [PosRegisterService] Raw error: $error');
    final unboxed = _extractBoxedError(error);
    if (!identical(unboxed, error)) {
      debugPrint('❌ [PosRegisterService] Unboxed error: $unboxed');
    }
    if (unboxed is PosTableActionException) {
      final msg = unboxed.message.trim();
      switch (unboxed.reason) {
        case 'force_clear_pin_incorrect':
          return msg.isNotEmpty
              ? msg
              : 'Incorrect Manager PIN. Please try again.';
        case 'force_clear_pin_not_configured':
          return msg.isNotEmpty
              ? msg
              : 'Manager PIN is not configured for this branch.';
        case 'branch_denied':
          return msg.isNotEmpty
              ? msg
              : 'You do not have access to this branch register.';
        case 'staff_inactive':
          return msg.isNotEmpty
              ? msg
              : 'Active staff profile required to verify Manager PIN.';
      }
      if (msg.isNotEmpty) return msg;
    }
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
