import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Server-maintained live operations summary for a single branch or merged branches.
/// Stored in `branch_dashboard_live/{branchId}` — 1 read per branch instead of
/// scanning hundreds of ingredients, attendance records, transfers, and expenses.
class BranchDashboardLiveSummary {
  final String branchId;
  final int clockedInStaffCount;
  final int lowStockAlertCount;
  final int pendingTransferCount;
  final double todayExpenseTotal;
  final double mtdExpenseTotal;
  final DateTime? updatedAt;
  final bool exists;

  const BranchDashboardLiveSummary({
    required this.branchId,
    required this.clockedInStaffCount,
    required this.lowStockAlertCount,
    required this.pendingTransferCount,
    required this.todayExpenseTotal,
    required this.mtdExpenseTotal,
    this.updatedAt,
    this.exists = false,
  });

  factory BranchDashboardLiveSummary.empty({String branchId = ''}) =>
      BranchDashboardLiveSummary(
        branchId: branchId,
        clockedInStaffCount: 0,
        lowStockAlertCount: 0,
        pendingTransferCount: 0,
        todayExpenseTotal: 0.0,
        mtdExpenseTotal: 0.0,
        exists: false,
      );

  factory BranchDashboardLiveSummary.fromMap(
    Map<String, dynamic> map, {
    required String branchId,
  }) {
    DateTime? updated;
    final rawUpdated = map['updatedAt'];
    if (rawUpdated is Timestamp) {
      updated = rawUpdated.toDate();
    } else if (rawUpdated is String) {
      updated = DateTime.tryParse(rawUpdated);
    } else if (rawUpdated is int) {
      updated = DateTime.fromMillisecondsSinceEpoch(rawUpdated);
    }

    return BranchDashboardLiveSummary(
      branchId: branchId,
      clockedInStaffCount: (map['clockedInStaffCount'] as num?)?.toInt() ?? 0,
      lowStockAlertCount: (map['lowStockAlertCount'] as num?)?.toInt() ?? 0,
      pendingTransferCount: (map['pendingTransferCount'] as num?)?.toInt() ?? 0,
      todayExpenseTotal: (map['todayExpenseTotal'] as num?)?.toDouble() ?? 0.0,
      mtdExpenseTotal: (map['mtdExpenseTotal'] as num?)?.toDouble() ?? 0.0,
      updatedAt: updated,
      exists: true,
    );
  }

  Map<String, dynamic> toCacheMap() => {
        'branchId': branchId,
        'clockedInStaffCount': clockedInStaffCount,
        'lowStockAlertCount': lowStockAlertCount,
        'pendingTransferCount': pendingTransferCount,
        'todayExpenseTotal': todayExpenseTotal,
        'mtdExpenseTotal': mtdExpenseTotal,
        'updatedAt': updatedAt?.toIso8601String(),
        'exists': exists,
      };

  static BranchDashboardLiveSummary merge(
    List<BranchDashboardLiveSummary> items,
  ) {
    if (items.isEmpty) return BranchDashboardLiveSummary.empty();
    if (items.length == 1) return items.first;

    var clockedIn = 0;
    var lowStock = 0;
    var transfers = 0;
    var todayExp = 0.0;
    var mtdExp = 0.0;
    var anyExists = false;
    DateTime? oldest;

    for (final item in items) {
      if (item.exists) anyExists = true;
      clockedIn += item.clockedInStaffCount;
      lowStock += item.lowStockAlertCount;
      transfers += item.pendingTransferCount;
      todayExp += item.todayExpenseTotal;
      mtdExp += item.mtdExpenseTotal;
      if (item.updatedAt != null &&
          (oldest == null || item.updatedAt!.isBefore(oldest))) {
        oldest = item.updatedAt;
      }
    }

    return BranchDashboardLiveSummary(
      branchId: 'merged',
      clockedInStaffCount: clockedIn,
      lowStockAlertCount: lowStock,
      pendingTransferCount: transfers,
      todayExpenseTotal: todayExp,
      mtdExpenseTotal: mtdExp,
      updatedAt: oldest,
      exists: anyExists,
    );
  }
}

/// Server-maintained monthly P&L summary stored in `branch_pnl_monthly/{branchId}_{YYYY-MM}`.
/// Eliminates the 11-collection client-side P&L scan and client cache write on dashboard boot.
class BranchMonthlyPnlSummary {
  final String monthKey;
  final double totalRevenue;
  final int totalOrders;
  final double totalCogs;
  final double totalOperatingExpenses;
  final double totalLabourCost;
  final double netProfit;
  final double foodCostPct;
  final DateTime? updatedAt;
  final bool exists;

  const BranchMonthlyPnlSummary({
    required this.monthKey,
    required this.totalRevenue,
    required this.totalOrders,
    required this.totalCogs,
    required this.totalOperatingExpenses,
    required this.totalLabourCost,
    required this.netProfit,
    required this.foodCostPct,
    this.updatedAt,
    this.exists = false,
  });

  factory BranchMonthlyPnlSummary.empty({required String monthKey}) =>
      BranchMonthlyPnlSummary(
        monthKey: monthKey,
        totalRevenue: 0.0,
        totalOrders: 0,
        totalCogs: 0.0,
        totalOperatingExpenses: 0.0,
        totalLabourCost: 0.0,
        netProfit: 0.0,
        foodCostPct: 0.0,
        exists: false,
      );

  factory BranchMonthlyPnlSummary.fromMap(
    Map<String, dynamic> map, {
    required String monthKey,
  }) {
    DateTime? updated;
    final rawUpdated = map['updatedAt'];
    if (rawUpdated is Timestamp) {
      updated = rawUpdated.toDate();
    } else if (rawUpdated is String) {
      updated = DateTime.tryParse(rawUpdated);
    }
    return BranchMonthlyPnlSummary(
      monthKey: map['monthKey']?.toString() ?? monthKey,
      totalRevenue: (map['totalRevenue'] as num?)?.toDouble() ?? 0.0,
      totalOrders: (map['totalOrders'] as num?)?.toInt() ?? 0,
      totalCogs: (map['totalCogs'] as num?)?.toDouble() ?? 0.0,
      totalOperatingExpenses:
          (map['totalOperatingExpenses'] as num?)?.toDouble() ?? 0.0,
      totalLabourCost: (map['totalLabourCost'] as num?)?.toDouble() ?? 0.0,
      netProfit: (map['netProfit'] as num?)?.toDouble() ?? 0.0,
      foodCostPct: (map['foodCostPct'] as num?)?.toDouble() ?? 0.0,
      updatedAt: updated,
      exists: true,
    );
  }

  Map<String, dynamic> toCacheMap() => {
        'monthKey': monthKey,
        'totalRevenue': totalRevenue,
        'totalOrders': totalOrders,
        'totalCogs': totalCogs,
        'totalOperatingExpenses': totalOperatingExpenses,
        'totalLabourCost': totalLabourCost,
        'netProfit': netProfit,
        'foodCostPct': foodCostPct,
        'updatedAt': updatedAt?.toIso8601String(),
        'exists': exists,
      };

  static BranchMonthlyPnlSummary merge(
    List<BranchMonthlyPnlSummary> items, {
    required String monthKey,
  }) {
    if (items.isEmpty) return BranchMonthlyPnlSummary.empty(monthKey: monthKey);
    if (items.length == 1) return items.first;

    var revenue = 0.0;
    var orders = 0;
    var cogs = 0.0;
    var opEx = 0.0;
    var labour = 0.0;
    var anyExists = false;
    DateTime? oldest;

    for (final item in items) {
      if (item.exists) anyExists = true;
      revenue += item.totalRevenue;
      orders += item.totalOrders;
      cogs += item.totalCogs;
      opEx += item.totalOperatingExpenses;
      labour += item.totalLabourCost;
      if (item.updatedAt != null &&
          (oldest == null || item.updatedAt!.isBefore(oldest))) {
        oldest = item.updatedAt;
      }
    }

    final netProfit = revenue - cogs - opEx - labour;
    final foodCostPct = revenue > 0 ? (cogs / revenue) * 100.0 : 0.0;

    return BranchMonthlyPnlSummary(
      monthKey: monthKey,
      totalRevenue: revenue,
      totalOrders: orders,
      totalCogs: cogs,
      totalOperatingExpenses: opEx,
      totalLabourCost: labour,
      netProfit: netProfit,
      foodCostPct: (foodCostPct * 10).roundToDouble() / 10,
      updatedAt: oldest,
      exists: anyExists,
    );
  }
}

/// Read-only CQRS dashboard summary service with stale-while-revalidate (SWR)
/// local persistence so `DashboardScreenLarge` loads instantaneously in ~2 reads.
class DashboardSummaryService {
  static final DashboardSummaryService _instance = DashboardSummaryService._();
  factory DashboardSummaryService() => _instance;
  DashboardSummaryService._();

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  static const String liveCollection = 'branch_dashboard_live';
  static const String monthlyPnlCollection = 'branch_pnl_monthly';
  static const String _liveCachePrefix = 'swr_dashboard_live_v1_';
  static const String _pnlCachePrefix = 'swr_dashboard_pnl_v1_';

  static List<String> _cleanBranchIds(List<String> branchIds) {
    return branchIds
        .map((b) => b.trim())
        .where((b) {
          if (b.isEmpty) return false;
          final lower = b.toLowerCase();
          return lower != 'all' &&
              lower != '*' &&
              lower != '__all_branches__';
        })
        .toSet()
        .toList();
  }

  static String scopeKey(List<String> branchIds) {
    final sorted = _cleanBranchIds(branchIds)..sort();
    return sorted.isEmpty ? 'all' : sorted.join('_');
  }

  static String _scopeKey(List<String> branchIds) => scopeKey(branchIds);

  /// Streams `branch_dashboard_live/{branchId}` (1 read per branch) as a
  /// replay-backed broadcast stream so multiple dashboard KPI cards can safely
  /// subscribe without throwing `Stream has already been listened to`.
  Stream<BranchDashboardLiveSummary> streamLiveSummary(List<String> branchIds) {
    final cleanIds = _cleanBranchIds(branchIds);
    if (cleanIds.isEmpty) {
      return Stream.value(BranchDashboardLiveSummary.empty())
          .shareReplay(maxSize: 1);
    }

    final remoteStreams = cleanIds.map((bId) {
      final stream = _db
          .collection(liveCollection)
          .doc(bId)
          .snapshots()
          .map((snap) {
            if (!snap.exists || snap.data() == null) {
              return BranchDashboardLiveSummary.empty(branchId: bId);
            }
            return BranchDashboardLiveSummary.fromMap(
              snap.data()!,
              branchId: bId,
            );
          });
      if (cleanIds.length == 1) return stream;
      return stream.doOnError((e, _) {
        debugPrint(
          '⚠️ [DashboardSummaryService] live summary error for $bId: $e',
        );
      }).onErrorReturn(BranchDashboardLiveSummary.empty(branchId: bId));
    }).toList(growable: false);

    final mergedRemote = remoteStreams.length == 1
        ? remoteStreams.first
        : Rx.combineLatest<BranchDashboardLiveSummary,
            BranchDashboardLiveSummary>(
            remoteStreams,
            BranchDashboardLiveSummary.merge,
          );

    return mergedRemote.doOnData((summary) {
      if (summary.exists) {
        saveCachedLiveSummary(cleanIds, summary);
      }
    }).shareReplay(maxSize: 1);
  }

  /// Streams `branch_pnl_monthly/{branchId}_{monthKey}` (1 read per branch) as
  /// a replay-backed broadcast stream safe for multiple KPI card subscribers.
  Stream<BranchMonthlyPnlSummary> streamMonthlyPnlSummary({
    required List<String> branchIds,
    required String monthKey,
  }) {
    final cleanIds = _cleanBranchIds(branchIds);
    if (cleanIds.isEmpty) {
      return Stream.value(BranchMonthlyPnlSummary.empty(monthKey: monthKey))
          .shareReplay(maxSize: 1);
    }

    final remoteStreams = cleanIds.map((bId) {
      final stream = _db
          .collection(monthlyPnlCollection)
          .doc('${bId}_$monthKey')
          .snapshots()
          .map((snap) {
            if (!snap.exists || snap.data() == null) {
              return BranchMonthlyPnlSummary.empty(monthKey: monthKey);
            }
            return BranchMonthlyPnlSummary.fromMap(
              snap.data()!,
              monthKey: monthKey,
            );
          });
      if (cleanIds.length == 1) return stream;
      return stream.doOnError((e, _) {
        debugPrint(
          '⚠️ [DashboardSummaryService] monthly P&L error for $bId ($monthKey): $e',
        );
      }).onErrorReturn(BranchMonthlyPnlSummary.empty(monthKey: monthKey));
    }).toList(growable: false);

    final mergedRemote = remoteStreams.length == 1
        ? remoteStreams.first
        : Rx.combineLatest<BranchMonthlyPnlSummary, BranchMonthlyPnlSummary>(
            remoteStreams,
            (list) => BranchMonthlyPnlSummary.merge(list, monthKey: monthKey),
          );

    return mergedRemote.doOnData((summary) {
      if (summary.exists) {
        saveCachedPnlSummary(cleanIds, monthKey, summary);
      }
    }).shareReplay(maxSize: 1);
  }

  /// Lightweight server-side count() fallback (1 read per 1,000 matched docs)
  /// used only before a branch's `branch_dashboard_live` doc has been populated.
  Future<int> fetchPendingTransfersCountFallback(List<String> branchIds) async {
    final clean = branchIds.where((b) => b.trim().isNotEmpty).toList();
    if (clean.isEmpty) return 0;
    try {
      var total = 0;
      for (final bId in clean) {
        final agg = await _db
            .collection('stock_transfers')
            .where('branchIds', arrayContains: bId)
            .where('status', isEqualTo: 'pending')
            .count()
            .get();
        total += agg.count ?? 0;
      }
      return total;
    } catch (e) {
      debugPrint('⚠️ [DashboardSummaryService] transfer count fallback failed: $e');
      return 0;
    }
  }

  Future<void> requestBranchRefresh(
    String branchId, {
    bool force = false,
  }) async {
    final clean = branchId.trim();
    if (clean.isEmpty) return;
    await _functions.httpsCallable('refreshBranchDashboardSummary').call({
      'branchId': clean,
      if (force) 'force': true,
    });
  }

  static Future<BranchDashboardLiveSummary?> loadCachedLiveSummary(
    List<String> branchIds,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_liveCachePrefix${_scopeKey(branchIds)}');
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return null;
      return BranchDashboardLiveSummary.fromMap(
        map,
        branchId: map['branchId']?.toString() ?? 'cached',
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveCachedLiveSummary(
    List<String> branchIds,
    BranchDashboardLiveSummary summary,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_liveCachePrefix${_scopeKey(branchIds)}',
        jsonEncode(summary.toCacheMap()),
      );
    } catch (_) {}
  }

  static Future<BranchMonthlyPnlSummary?> loadCachedPnlSummary(
    List<String> branchIds,
    String monthKey,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(
        '$_pnlCachePrefix${_scopeKey(branchIds)}_$monthKey',
      );
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return null;
      return BranchMonthlyPnlSummary.fromMap(map, monthKey: monthKey);
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveCachedPnlSummary(
    List<String> branchIds,
    String monthKey,
    BranchMonthlyPnlSummary summary,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_pnlCachePrefix${_scopeKey(branchIds)}_$monthKey',
        jsonEncode(summary.toCacheMap()),
      );
    } catch (_) {}
  }

  static String formatFreshness(DateTime? updatedAt) {
    if (updatedAt == null) return 'Syncing...';
    final diff = DateTime.now().difference(updatedAt);
    if (diff.inSeconds < 60) return 'Updated just now';
    if (diff.inMinutes < 60) return 'Updated ${diff.inMinutes}m ago';
    if (diff.inHours < 24) return 'Updated ${diff.inHours}h ago';
    return 'Updated ${diff.inDays}d ago';
  }
}
