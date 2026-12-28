// lib/services/analytics/profit_loss_service.dart
// Industry-grade P&L engine: Revenue → COGS → Gross Profit → Expenses → Labour → Net Profit

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../constants.dart';
import '../../Models/expense_model.dart';
import '../../Widgets/TimeUtils.dart';
import '../expenses/expense_service.dart';
import '../staff/payroll_service.dart';
import '../staff/payroll_config_service.dart';
import '../aggregators/aggregator_service.dart';
import '../core/app_feature_service.dart';
import '../promotions/discount_engine.dart';

// ─── Snapshot Models ────────────────────────────────────────────────────────

/// Full P&L snapshot for a date range and branch set.
class ProfitLossSnapshot {
  // ── Revenue ────────────────────────────────────────────────────────────────
  final double totalRevenue;
  final double grossSales;
  final double totalDiscounts;
  final double totalTax;
  /// Refunds attributed to billable orders in this period (order-timestamp
  /// basis, matching [computeOrderRevenueBreakdown]).
  final double totalRefunds;
  /// Alias exposing period refunds explicitly for reconciliation and UI.
  final double refundsInPeriod;

  // ── COGS (Cost of Goods Sold from dish costs) ──────────────────────────────
  final double totalCogs;
  final double wasteLoss;
  final double interBranchTransferCredit;
  final double grossProfit; // Revenue − COGS
  final double foodCostPct; // COGS / Revenue * 100
  /// Total billable sold item lines (qty > 0) inspected for COGS.
  final int totalSoldLines;
  /// Number of sold item lines where no positive dish/recipe cost was found.
  final int missingCostItemCount;
  /// Percentage of sold item lines missing a cost (0–100).
  final double missingCostPct;
  /// False when recipe stock control is disabled, >5% of sold lines lack costs,
  /// or any sold lines are missing costs while recipe COGS is 0.
  final bool isCogsReliable;
  /// One of `'recipe_cost'`, `'periodic_inventory'`, or `'incomplete_recipe_cost'`.
  final String cogsBasis;
  /// Whether `supply_chain.recipes` stock control is enabled.
  final bool recipeStockControlEnabled;
  /// Optional periodic inventory COGS estimate (period purchase expenses) when
  /// recipe COGS is unavailable or incomplete.
  final double? periodicCogsAmount;

  // ── Operating Expenses (from expenses.paymentHistory) ──────────────────────
  final double totalOperatingExpenses; // all expense payments in range
  final Map<String, double>
      expensesByCategory; // {rent: 3000, utilities: 500, ...}
  final int aggregatorOrderCount;
  final double aggregatorGrossSales;
  final double aggregatorDeductions;
  final double aggregatorOwnRiderCost;
  final Map<String, double> aggregatorDeductionsBySource;

  // ── Labour Cost (from saved payroll run or prorated projection) ─────────────
  final double totalLabourCost;
  final int staffCount; // number of active staff included
  final int rangeDays; // number of days in the date range
  // Whether labour cost came from a saved (locked) payroll run
  final bool labourCostFromSavedRun;

  // ── Net Profit ─────────────────────────────────────────────────────────────
  final double
      netProfit; // grossProfit − totalOperatingExpenses − totalLabourCost
  final double netMarginPct; // netProfit / revenue * 100

  // ── Profit Breakdown (Real vs Points) ──────────────────────────────────────
  final double realMoneyRevenue;
  final double pointsRevenue;
  final double realMoneyProfit;
  final double pointsProfit;

  // ── Legacy ────────────────────────────────────────────────────────────────
  /// @deprecated Use totalOperatingExpenses + totalLabourCost. Kept for backward compatibility.
  double get totalExpenses => totalOperatingExpenses + totalLabourCost;

  const ProfitLossSnapshot({
    required this.totalRevenue,
    this.grossSales = 0,
    this.totalDiscounts = 0,
    this.totalTax = 0,
    this.totalRefunds = 0,
    double? refundsInPeriod,
    required this.totalCogs,
    this.wasteLoss = 0,
    this.interBranchTransferCredit = 0,
    required this.grossProfit,
    required this.foodCostPct,
    this.totalSoldLines = 0,
    this.missingCostItemCount = 0,
    this.missingCostPct = 0.0,
    this.isCogsReliable = true,
    this.cogsBasis = 'recipe_cost',
    this.recipeStockControlEnabled = true,
    this.periodicCogsAmount,
    required this.totalOperatingExpenses,
    required this.expensesByCategory,
    this.aggregatorOrderCount = 0,
    this.aggregatorGrossSales = 0,
    this.aggregatorDeductions = 0,
    this.aggregatorOwnRiderCost = 0,
    this.aggregatorDeductionsBySource = const {},
    required this.totalLabourCost,
    required this.staffCount,
    required this.rangeDays,
    required this.netProfit,
    required this.netMarginPct,
    this.realMoneyRevenue = 0,
    this.pointsRevenue = 0,
    this.realMoneyProfit = 0,
    this.pointsProfit = 0,
    this.labourCostFromSavedRun = false,
    this.warnings = const [],
    this.errorMessage,
  }) : refundsInPeriod = refundsInPeriod ?? totalRefunds;

  final List<String> warnings;
  final String? errorMessage;
  bool get hasError => errorMessage != null;

  factory ProfitLossSnapshot.empty({String? errorMessage}) => ProfitLossSnapshot(
        totalRevenue: 0,
        grossSales: 0,
        totalDiscounts: 0,
        totalTax: 0,
        totalRefunds: 0,
        refundsInPeriod: 0,
        totalCogs: 0,
        wasteLoss: 0,
        interBranchTransferCredit: 0,
        grossProfit: 0,
        foodCostPct: 0,
        totalSoldLines: 0,
        missingCostItemCount: 0,
        missingCostPct: 0.0,
        isCogsReliable: true,
        cogsBasis: 'recipe_cost',
        recipeStockControlEnabled: true,
        periodicCogsAmount: null,
        totalOperatingExpenses: 0,
        expensesByCategory: {},
        aggregatorOrderCount: 0,
        aggregatorGrossSales: 0,
        aggregatorDeductions: 0,
        aggregatorOwnRiderCost: 0,
        aggregatorDeductionsBySource: {},
        totalLabourCost: 0,
        staffCount: 0,
        rangeDays: 0,
        netProfit: 0,
        netMarginPct: 0,
        realMoneyRevenue: 0,
        pointsRevenue: 0,
        realMoneyProfit: 0,
        pointsProfit: 0,
        warnings: const [],
        errorMessage: errorMessage,
      );

  factory ProfitLossSnapshot.fromMap(Map<String, dynamic> map) => ProfitLossSnapshot(
        totalRevenue: (map['totalRevenue'] as num?)?.toDouble() ?? 0,
        grossSales: (map['grossSales'] as num?)?.toDouble() ?? 0,
        totalDiscounts: (map['totalDiscounts'] as num?)?.toDouble() ?? 0,
        totalTax: (map['totalTax'] as num?)?.toDouble() ?? 0,
        totalRefunds: (map['totalRefunds'] as num?)?.toDouble() ?? 0,
        refundsInPeriod: (map['refundsInPeriod'] as num?)?.toDouble() ??
            (map['totalRefunds'] as num?)?.toDouble() ??
            0,
        totalCogs: (map['totalCogs'] as num?)?.toDouble() ?? 0,
        wasteLoss: (map['wasteLoss'] as num?)?.toDouble() ?? 0,
        interBranchTransferCredit: (map['interBranchTransferCredit'] as num?)?.toDouble() ?? 0,
        grossProfit: (map['grossProfit'] as num?)?.toDouble() ?? 0,
        foodCostPct: (map['foodCostPct'] as num?)?.toDouble() ?? 0,
        totalSoldLines: (map['totalSoldLines'] as num?)?.toInt() ?? 0,
        missingCostItemCount: (map['missingCostItemCount'] as num?)?.toInt() ?? 0,
        missingCostPct: (map['missingCostPct'] as num?)?.toDouble() ?? 0.0,
        isCogsReliable: map['isCogsReliable'] is bool
            ? map['isCogsReliable'] as bool
            : true,
        cogsBasis: (map['cogsBasis'] as String?)?.trim().isNotEmpty == true
            ? (map['cogsBasis'] as String).trim()
            : 'recipe_cost',
        recipeStockControlEnabled: map['recipeStockControlEnabled'] is bool
            ? map['recipeStockControlEnabled'] as bool
            : true,
        periodicCogsAmount: (map['periodicCogsAmount'] as num?)?.toDouble(),
        totalOperatingExpenses: (map['totalOperatingExpenses'] as num?)?.toDouble() ?? 0,
        expensesByCategory: (map['expensesByCategory'] as Map?)?.map((k, v) => MapEntry(k.toString(), (v as num).toDouble())) ?? {},
        aggregatorOrderCount: (map['aggregatorOrderCount'] as num?)?.toInt() ?? 0,
        aggregatorGrossSales: (map['aggregatorGrossSales'] as num?)?.toDouble() ?? 0,
        aggregatorDeductions: (map['aggregatorDeductions'] as num?)?.toDouble() ?? 0,
        aggregatorOwnRiderCost: (map['aggregatorOwnRiderCost'] as num?)?.toDouble() ?? 0,
        aggregatorDeductionsBySource: (map['aggregatorDeductionsBySource'] as Map?)?.map((k, v) => MapEntry(k.toString(), (v as num).toDouble())) ?? {},
        totalLabourCost: (map['totalLabourCost'] as num?)?.toDouble() ?? 0,
        staffCount: (map['staffCount'] as num?)?.toInt() ?? 0,
        rangeDays: (map['rangeDays'] as num?)?.toInt() ?? 0,
        netProfit: (map['netProfit'] as num?)?.toDouble() ?? 0,
        netMarginPct: (map['netMarginPct'] as num?)?.toDouble() ?? 0,
        realMoneyRevenue: (map['realMoneyRevenue'] as num?)?.toDouble() ?? 0,
        pointsRevenue: (map['pointsRevenue'] as num?)?.toDouble() ?? 0,
        realMoneyProfit: (map['realMoneyProfit'] as num?)?.toDouble() ?? 0,
        pointsProfit: (map['pointsProfit'] as num?)?.toDouble() ?? 0,
        labourCostFromSavedRun: map['labourCostFromSavedRun'] == true,
        warnings: (map['warnings'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      );

  Map<String, dynamic> toMap() => {
        'totalRevenue': totalRevenue,
        'grossSales': grossSales,
        'totalDiscounts': totalDiscounts,
        'totalTax': totalTax,
        'totalRefunds': totalRefunds,
        'refundsInPeriod': refundsInPeriod,
        'totalCogs': totalCogs,
        'wasteLoss': wasteLoss,
        'interBranchTransferCredit': interBranchTransferCredit,
        'grossProfit': grossProfit,
        'foodCostPct': foodCostPct,
        'totalSoldLines': totalSoldLines,
        'missingCostItemCount': missingCostItemCount,
        'missingCostPct': missingCostPct,
        'isCogsReliable': isCogsReliable,
        'cogsBasis': cogsBasis,
        'recipeStockControlEnabled': recipeStockControlEnabled,
        'periodicCogsAmount': periodicCogsAmount,
        'totalOperatingExpenses': totalOperatingExpenses,
        'expensesByCategory': expensesByCategory,
        'aggregatorOrderCount': aggregatorOrderCount,
        'aggregatorGrossSales': aggregatorGrossSales,
        'aggregatorDeductions': aggregatorDeductions,
        'aggregatorOwnRiderCost': aggregatorOwnRiderCost,
        'aggregatorDeductionsBySource': aggregatorDeductionsBySource,
        'totalLabourCost': totalLabourCost,
        'staffCount': staffCount,
        'rangeDays': rangeDays,
        'netProfit': netProfit,
        'netMarginPct': netMarginPct,
        'realMoneyRevenue': realMoneyRevenue,
        'pointsRevenue': pointsRevenue,
        'realMoneyProfit': realMoneyProfit,
        'pointsProfit': pointsProfit,
        'labourCostFromSavedRun': labourCostFromSavedRun,
        'warnings': warnings,
      };
}

// ─── Service ────────────────────────────────────────────────────────────────

class ProfitLossService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  static const int _cacheSchemaVersion = 2;
  static const Duration _dishCostCacheTtl = Duration(minutes: 10);
  static const Duration _featureConfigCacheTtl = Duration(minutes: 5);
  static final Map<String, ({double cost, DateTime fetchedAt})> _dishCostMemo =
      {};
  static ({bool enabled, DateTime fetchedAt})? _recipeControlMemo;

  static void clearDishCostCache() {
    _dishCostMemo.clear();
    _recipeControlMemo = null;
  }

  static void clearRecipeControlCache() => _recipeControlMemo = null;

  /// Compute a full P&L snapshot for [branchIds] over [start]...[end].
  ///
  /// Labour Cost Strategy (in priority order):
  ///  1. If a saved payroll_run exists for the period → use its stored totalNetPay
  ///     (locked, immune to config changes, immune to new staff additions)
  ///  2. Otherwise → project using live config from Firestore directly
  ///     (only includes staff who have attendance records in the range)
  Future<ProfitLossSnapshot> getPnLSnapshot(
    List<String> branchIds,
    DateTime start,
    DateTime end, {
    bool useCache = false,
    List<QueryDocumentSnapshot<Map<String, dynamic>>>? preloadedOrders,
    bool? recipeStockControlEnabled,
  }) async {
    try {
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      if (end.isBefore(start)) return ProfitLossSnapshot.empty();

      final startOfDay = TimeUtils.startOfRestaurantDay(start);
      final endOfDay = TimeUtils.endOfRestaurantDay(end);
      final sortedBranchIds = List<String>.from(normalizedBranchIds)..sort();
      final cacheScope =
          sortedBranchIds.isEmpty ? 'all' : sortedBranchIds.join('_');
      final cacheId =
          'mtd_cache_v4_${cacheScope}_${_dateStr(start)}_${_dateStr(end)}';

      final now = TimeUtils.nowQatar();
      final isFullCurrentMtd = useCache &&
          start.day == 1 &&
          start.month == end.month &&
          start.year == end.year &&
          end.year == now.year &&
          end.month == now.month;
      if (isFullCurrentMtd) {
        final cacheRef = _db.collection('financial_statement_cache').doc(cacheId);

        try {
          final cacheSnap = await cacheRef.get();
          if (cacheSnap.exists) {
            final data = cacheSnap.data()!;
            final schemaVersion = (data['schemaVersion'] as num?)?.toInt() ?? 0;
            final cachedAtRaw = data['cachedAt'];
            DateTime? cachedAt;
            if (cachedAtRaw is Timestamp) {
              cachedAt = TimeUtils.getRestaurantTime(cachedAtRaw.toDate());
            } else if (cachedAtRaw is String) {
              final parsed = DateTime.tryParse(cachedAtRaw);
              cachedAt = parsed == null ? null : TimeUtils.getRestaurantTime(parsed);
            }

            final inc = data['incomeStatement'];
            if (schemaVersion == _cacheSchemaVersion &&
                inc is Map &&
                cachedAt != null &&
                now.difference(cachedAt).inHours < 2) {
              return ProfitLossSnapshot.fromMap(
                Map<String, dynamic>.from(inc),
              );
            }
          }
        } catch (e) {
          debugPrint('Error reading MTD cache: $e');
        }
      }

      // Use UTC calendar-day difference so DST transitions and restaurant-day
      // rollovers across midnight do not shift rangeDays by ±1.
      final rangeDays = calculateRangeDays(start, end);

      // ── 1. Revenue + COGS from completed orders ───────────────────────────
      // Reuse already-fetched orders from AnalyticsCacheService /
      // FinancialStatementService when supplied to eliminate duplicate scans.
      final orders = preloadedOrders ??
          await _fetchOrders(normalizedBranchIds, startOfDay, endOfDay);

      double totalRevenue = 0.0;
      double totalDiscounts = 0.0;
      double totalTax = 0.0;
      double totalRefunds = 0.0;
      double totalRefundsExTax = 0.0;
      double pointsRevenue = 0.0;
      final billableOrderData = <Map<String, dynamic>>[];
      for (final orderDoc in orders) {
        final orderData = orderDoc.data();
        final isBillable = _isCountableRevenueOrder(orderData);
        if (isBillable) {
          final breakdown = computeOrderRevenueBreakdown(orderData);
          final amt = breakdown.netRevenue;

          totalRefunds += breakdown.refund;
          totalRefundsExTax += breakdown.refundExTax;
          totalDiscounts += breakdown.discount;
          totalTax += breakdown.netTax;
          totalRevenue += amt;

          // Calculate Loyalty/Points vs Real Money Revenue
          // Exclude prepaid cash/company wallets from pointsRevenue.
          double orderPoints = 0.0;
          final payments = orderData['payments'];
          if (payments is List && payments.isNotEmpty) {
            for (var rawP in payments) {
              if (rawP is Map) {
                final p = Map<String, dynamic>.from(rawP);
                final nested = p['payments'];
                final parts =
                    (nested is List && nested.isNotEmpty) ? nested : [p];
                for (var part in parts) {
                  if (part is Map) {
                    final method =
                        (part['method'] ?? part['paymentMethod'] ?? '')
                            .toString();
                    if (isPointsOrLoyaltyMethod(method)) {
                      final appliedRaw = part['appliedAmount'];
                      final applied = appliedRaw == null
                          ? null
                          : _doubleFromValue(appliedRaw);
                      final amtVal = _doubleFromValue(part['amount']);
                      final chg = _doubleFromValue(part['change']);
                      final sliceAmt = (applied != null && applied > 0)
                          ? applied
                          : (amtVal - chg > 0 ? amtVal - chg : amtVal);
                      if (sliceAmt > 0) orderPoints += sliceAmt;
                    }
                  }
                }
              }
            }
          } else {
            final method = (orderData['paymentMethod'] ?? '').toString();
            if (isPointsOrLoyaltyMethod(method)) {
              orderPoints = amt;
            }
          }
          orderPoints = orderPoints.clamp(0.0, amt).toDouble();
          pointsRevenue += orderPoints;

          billableOrderData.add(orderData);
        }
      }

      // Pre-fetch unique menu item costs in parallel to eliminate N+1 database roundtrips
      final effectiveRecipeControl =
          recipeStockControlEnabled ?? await _isRecipeStockControlEnabled();
      final branchScopeKey = sortedBranchIds.isEmpty
          ? 'all'
          : sortedBranchIds.join(',');
      const itemCostKeys = [
        'dishCost',
        'recipeCost',
        'costOfDish',
        'foodCost',
        'costPrice',
        'unitCost',
        'costPerUnit',
        'cost',
      ];
      const subItemCostKeys = [
        'dishCost',
        'recipeCost',
        'foodCost',
        'costPrice',
        'unitCost',
        'costPerUnit',
        'cost',
      ];

      final Set<String> uniqueMenuItemIds = {};
      for (final orderDoc in orders) {
        final orderData = orderDoc.data();
        if (!_isCountableRevenueOrder(orderData)) {
          continue;
        }
        final rawItems = orderData['items'] ?? orderData['orderItems'] ?? [];
        final items = rawItems is List ? rawItems : [];
        for (final rawItem in items) {
          if (rawItem is! Map) continue;
          final item = Map<String, dynamic>.from(rawItem);
          final qty = _doubleFromValue(item['quantity']);
          if (qty <= 0) continue;

          final menuItemId = (item['menuItemId'] ??
                  item['itemId'] ??
                  item['productId'] ??
                  item['id'] ??
                  '')
              .toString()
              .trim();

          final explicitCost = _explicitNonNegativeCost(item, itemCostKeys);
          // Treat explicit 0.0 (or <= 0) as unresolved so we still try menu/recipe lookups.
          if ((explicitCost == null || explicitCost <= 0) &&
              menuItemId.isNotEmpty) {
            uniqueMenuItemIds.add(menuItemId);
          }
          final rawSubItems = item['comboSubItems'];
          if (rawSubItems is Iterable) {
            for (final sub in rawSubItems) {
              if (sub is! Map) continue;
              final subCost = _explicitNonNegativeCost(
                Map<String, dynamic>.from(sub),
                subItemCostKeys,
              );
              final subId = (sub['menuItemId'] ??
                      sub['itemId'] ??
                      sub['productId'] ??
                      sub['id'] ??
                      '')
                  .toString()
                  .trim();
              if ((subCost == null || subCost <= 0) && subId.isNotEmpty) {
                uniqueMenuItemIds.add(subId);
              }
            }
          }
        }
      }

      final Map<String, double> dishCostCache = {};
      if (uniqueMenuItemIds.isNotEmpty) {
        final costResults = await Future.wait(
          uniqueMenuItemIds.map((id) async {
            final cost = await _resolveDishCost(id, branchScopeKey: branchScopeKey);
            return MapEntry(id, cost);
          }),
        );
        dishCostCache.addEntries(costResults);
      }

      final warnings = <String>[];
      double totalCogs = 0.0;
      int totalSoldLines = 0;
      int missingCostItemCount = 0;
      for (final orderDoc in orders) {
        final orderData = orderDoc.data();
        if (!_isCountableRevenueOrder(orderData)) {
          continue;
        }

        final rawItems = orderData['items'] ?? orderData['orderItems'] ?? [];
        final items = rawItems is List ? rawItems : [];

        for (final rawItem in items) {
          if (rawItem is! Map) continue;
          final item = Map<String, dynamic>.from(rawItem);
          final itemStatus = (item['status'] ?? '').toString().trim().toLowerCase();
          if (item['isCancelled'] == true ||
              itemStatus == 'cancelled' ||
              itemStatus == 'canceled' ||
              itemStatus == 'void' ||
              itemStatus == 'voided') {
            continue;
          }
          final qty = _doubleFromValue(item['quantity']);
          if (qty <= 0) continue;
          totalSoldLines++;

          final menuItemId = (item['menuItemId'] ??
                  item['itemId'] ??
                  item['productId'] ??
                  item['id'] ??
                  '')
              .toString()
              .trim();

          final explicitCost = _explicitNonNegativeCost(item, itemCostKeys);

          if (explicitCost != null && explicitCost > 0) {
            totalCogs += explicitCost * qty;
            continue;
          }

          // Expand comboSubItems for COGS when combo item has no positive explicit cost
          final rawSubItems = item['comboSubItems'];
          if (rawSubItems is Iterable && rawSubItems.isNotEmpty) {
            double comboUnitCost = 0.0;
            bool missingSubCost = false;
            for (final sub in rawSubItems) {
              if (sub is! Map) continue;
              final subMap = Map<String, dynamic>.from(sub);
              final subQtyRaw = _doubleFromValue(subMap['quantity']);
              final subQty = subQtyRaw > 0 ? subQtyRaw : 1.0;
              final subExplicit = _explicitNonNegativeCost(subMap, subItemCostKeys);
              if (subExplicit != null && subExplicit > 0) {
                comboUnitCost += subExplicit * subQty;
                continue;
              }
              final subId = (subMap['menuItemId'] ??
                      subMap['itemId'] ??
                      subMap['productId'] ??
                      subMap['id'] ??
                      '')
                  .toString()
                  .trim();
              final subResolved =
                  subId.isNotEmpty ? (dishCostCache[subId] ?? 0.0) : 0.0;
              if (subResolved > 0) {
                comboUnitCost += subResolved * subQty;
              } else {
                missingSubCost = true;
              }
            }
            if (comboUnitCost > 0) {
              totalCogs += comboUnitCost * qty;
              if (missingSubCost) missingCostItemCount++;
              continue;
            }
          }

          // Never silently bypass explicit 0.0 — resolve from menu item / recipe cache
          // and mark missing if still <= 0.
          if (menuItemId.isEmpty) {
            missingCostItemCount++;
            continue;
          }
          final resolvedCost = dishCostCache[menuItemId] ?? 0.0;
          if (resolvedCost <= 0) {
            missingCostItemCount++;
            continue;
          }
          totalCogs += resolvedCost * qty;
        }
      }

      final recipeCogs = totalCogs;
      final missingCostPct = totalSoldLines > 0
          ? _roundMoney((missingCostItemCount / totalSoldLines) * 100)
          : 0.0;

      // Fetch independent P&L inputs in parallel instead of sequentially.
      final parallelResults = await Future.wait<dynamic>([
        _fetchWasteLoss(normalizedBranchIds, startOfDay, endOfDay),
        _fetchTransferOutCredit(normalizedBranchIds, startOfDay, endOfDay),
        _getExpenseAccrualRowsAndPurchasesForScope(
          normalizedBranchIds,
          startOfDay,
          endOfDay,
          warnings,
        ),
        AggregatorService().getConfigsOnce(),
      ]);
      final wasteLoss = parallelResults[0] as double;
      final transferOutCredit = parallelResults[1] as double;
      final expenseData = parallelResults[2]
          as ({List<Map<String, dynamic>> rows, double purchaseExpenses});
      final expenseRows = expenseData.rows;
      final purchaseExpensesInPeriod = expenseData.purchaseExpenses;
      final aggregatorConfigs = parallelResults[3] as List<AggregatorConfig>;

      final allLinesMissingRecipeCost = totalSoldLines > 0 &&
          recipeCogs <= 0 &&
          missingCostItemCount == totalSoldLines;
      final bool isCogsReliable;
      final String cogsBasis;
      double? periodicCogsAmount;

      if (!effectiveRecipeControl) {
        cogsBasis = 'periodic_inventory';
        isCogsReliable = false;
        periodicCogsAmount =
            purchaseExpensesInPeriod > 0 ? _roundMoney(purchaseExpensesInPeriod) : null;
        final periodicNote = periodicCogsAmount != null
            ? ' Periodic purchase estimate for this period: ${periodicCogsAmount.toStringAsFixed(2)}.'
            : '';
        warnings.add(
          'Recipe stock control is disabled: sales-level recipe COGS is unavailable, so gross profit and food cost % are not reliable.$periodicNote',
        );
      } else if (allLinesMissingRecipeCost) {
        cogsBasis = 'incomplete_recipe_cost';
        isCogsReliable = false;
        periodicCogsAmount =
            purchaseExpensesInPeriod > 0 ? _roundMoney(purchaseExpensesInPeriod) : null;
        final periodicNote = periodicCogsAmount != null
            ? ' Periodic purchase estimate for this period: ${periodicCogsAmount.toStringAsFixed(2)}.'
            : '';
        warnings.add(
          'All $totalSoldLines sold item line(s) lacked a dish or recipe cost (100% missing): do NOT interpret gross profit as 100% or food cost as 0%.$periodicNote',
        );
      } else if (missingCostPct > 5.0 ||
          (missingCostItemCount > 0 && recipeCogs <= 0)) {
        cogsBasis = 'incomplete_recipe_cost';
        isCogsReliable = false;
        warnings.add(
          '$missingCostItemCount of $totalSoldLines sold item line(s) (${missingCostPct.toStringAsFixed(1)}%) lacked a dish or recipe cost; COGS is unreliable and gross profit may be overstated.',
        );
      } else {
        cogsBasis = 'recipe_cost';
        isCogsReliable = true;
        if (missingCostItemCount > 0) {
          warnings.add(
            '$missingCostItemCount of $totalSoldLines sold item line(s) (${missingCostPct.toStringAsFixed(1)}%) lacked a dish or recipe cost; COGS may be understated.',
          );
        }
      }

      final bool usePeriodicCogsFallback =
          (!effectiveRecipeControl || allLinesMissingRecipeCost) &&
              periodicCogsAmount != null &&
              periodicCogsAmount > 0;
      if (usePeriodicCogsFallback) {
        warnings.add(
          'Using periodic supplier purchase spend (${periodicCogsAmount.toStringAsFixed(2)}) as COGS proxy for this period because recipe costs are disabled/unavailable.',
        );
      }

      // COGS is calculated from:
      // - Recipe cost + waste - transfer-out credits when recipe tracking is active & populated
      // - Periodic purchase spend - transfer-out credits when recipes are disabled or 100% missing
      final rawEffectiveCogs = usePeriodicCogsFallback
          ? (periodicCogsAmount - transferOutCredit)
          : (totalCogs + wasteLoss - transferOutCredit);
      if (rawEffectiveCogs < 0) {
        warnings.add(
          'Inter-branch transfer-out credits (${transferOutCredit.toStringAsFixed(2)}) exceed sales COGS (${(usePeriodicCogsFallback ? periodicCogsAmount : (totalCogs + wasteLoss)).toStringAsFixed(2)}); COGS floored at 0.00.',
        );
      }
      final effectiveCogs = rawEffectiveCogs
          .clamp(0.0, double.infinity)
          .toDouble();

      // ── 2. Operating Expenses (accrual basis) ────────────────────────────
      final Map<String, double> expensesByCategory = {};

      for (final row in expenseRows) {
        final categoryStr = row['category']?.toString() ?? 'other';
        final amount = (row['amount'] as num?)?.toDouble() ?? 0.0;
        expensesByCategory[categoryStr] =
            (expensesByCategory[categoryStr] ?? 0) + amount;
      }

      final aggregatorSummary = AggregatorService.summarizeOrders(
        billableOrderData.map((o) {
          final gross = _doubleFromValue(
            o['totalAmount'] ?? o['grandTotal'] ?? o['amount'],
          );
          final ref = _doubleFromValue(o['refundAmount'] ?? o['refundedAmount']);
          if (ref > 0 && gross > 0) {
            final scale = ((gross - ref).clamp(0.0, gross)) / gross;
            return <String, dynamic>{
              ...o,
              'totalAmount': gross * scale,
              if (o['aggregatorCommission'] is num)
                'aggregatorCommission':
                    (o['aggregatorCommission'] as num).toDouble() * scale,
              if (o['commissionAmount'] is num)
                'commissionAmount':
                    (o['commissionAmount'] as num).toDouble() * scale,
            };
          }
          return o;
        }).toList(growable: false),
        configs: aggregatorConfigs,
        billableOnly: false,
      );
      if (aggregatorSummary.aggregatorDeductions > 0) {
        expensesByCategory['aggregator_commission'] =
            _roundMoney((expensesByCategory['aggregator_commission'] ?? 0) +
                aggregatorSummary.aggregatorDeductions);
      }
      if (aggregatorSummary.ownRiderCost > 0) {
        expensesByCategory['aggregator_own_rider'] =
            _roundMoney((expensesByCategory['aggregator_own_rider'] ?? 0) +
                aggregatorSummary.ownRiderCost);
      }

      // ── 3. Labour Cost — Priority: Saved Run > Live Projection ─────────────
      // BUG FIX: Never use a new PayrollConfigService() — its cache is empty.
      // Instead: use saved payroll run data when available, or fetch config
      // directly from Firestore.

      double accruedLabourCost = 0.0;
      int staffCount = 0;
      bool labourFromSavedRun = false;

      // Determine if the range spans a single month or multiple months.
      // We handle multi-month ranges by summing per-month labour costs.
      final monthsInRange = _getMonthsInRange(startOfDay, endOfDay);

      for (final monthYear in monthsInRange) {
        final month = monthYear.$1;
        final year = monthYear.$2;

        // Try to find saved payroll runs for this month.
        final savedRuns =
            await _findSavedPayrollRuns(normalizedBranchIds, month, year);

        if (savedRuns.isNotEmpty) {
          // Use the saved run snapshot so config changes, staff edits, and
          // allowance removals do not mutate historical labour.
          final monthStart = DateTime(year, month, 1);
          final monthEnd = DateTime(year, month + 1, 0);
          final overlapStart =
              startOfDay.isAfter(monthStart) ? startOfDay : monthStart;
          final overlapEnd = endOfDay.isBefore(monthEnd) ? endOfDay : monthEnd;

          final coversWholeMonth = _sameDate(overlapStart, monthStart) &&
              _sameDate(overlapEnd, monthEnd);
          if (coversWholeMonth) {
            final monthLabour = savedRuns.fold<double>(
                0, (runningTotal, run) => runningTotal + _payrollRunTotal(run));
            accruedLabourCost += monthLabour;
          } else {
            accruedLabourCost += await _savedPayrollRunsTotalForRange(
              runs: savedRuns,
              start: overlapStart,
              end: overlapEnd,
              branchIds: normalizedBranchIds,
              month: month,
              year: year,
            );
          }
          final runStaffCount = _payrollRunsStaffCount(savedRuns);
          staffCount = staffCount < runStaffCount ? runStaffCount : staffCount;
          labourFromSavedRun = true;
        } else {
          // No saved run — project using live data.
          // ✅ BUG FIX (Bug 4): Only include staff with attendance records in range.
          // Fetch attendance records for this month's overlap with the requested range.
          final monthStart = DateTime(year, month, 1);
          final monthEnd = DateTime(year, month + 1, 0);
          final overlapStart =
              startOfDay.isAfter(monthStart) ? startOfDay : monthStart;
          final overlapEnd = endOfDay.isBefore(monthEnd) ? endOfDay : monthEnd;

          final startStr = _dateStr(overlapStart);
          final endStr = _dateStr(overlapEnd);

          List<QueryDocumentSnapshot> allAttDocs = [];
          final baseAttendanceQuery = _db
              .collection('attendance')
              .where('date', isGreaterThanOrEqualTo: startStr)
              .where('date', isLessThanOrEqualTo: endStr);
          if (normalizedBranchIds.isEmpty) {
            final snap = await _db
                .collection('attendance')
                .where('date', isGreaterThanOrEqualTo: startStr)
                .where('date', isLessThanOrEqualTo: endStr)
                .get();
            allAttDocs = snap.docs;
          } else {
            for (var i = 0; i < normalizedBranchIds.length; i += 10) {
              final chunk = normalizedBranchIds.sublist(
                  i, (i + 10).clamp(0, normalizedBranchIds.length));
              final snap = await baseAttendanceQuery
                  .where('branchIds', arrayContainsAny: chunk)
                  .get();
              final existing = allAttDocs.map((d) => d.id).toSet();
              allAttDocs
                  .addAll(snap.docs.where((d) => !existing.contains(d.id)));
            }
          }

          // Group attendance by staffId — only staff with records count
          final Map<String, List<Map<String, dynamic>>> attendanceByStaff = {};
          final Set<String> staffIdsWithAttendance = {};
          for (final doc in allAttDocs) {
            final data = doc.data() as Map<String, dynamic>;
            final sId = data['staffId'] as String? ?? '';
            if (sId.isNotEmpty) {
              attendanceByStaff.putIfAbsent(sId, () => []).add(data);
              staffIdsWithAttendance.add(sId);
            }
          }

          // Fetch active staff for the branch(es) to include salaried staff without attendance records
          final Set<String> targetStaffIds = {...staffIdsWithAttendance};
          try {
            Query<Map<String, dynamic>> staffQuery = _db.collection('staff');
            if (normalizedBranchIds.isNotEmpty && normalizedBranchIds.length <= 10) {
              staffQuery = staffQuery.where('branchIds', arrayContainsAny: normalizedBranchIds);
            }
            final staffSnap = await staffQuery.get();
            for (final doc in staffSnap.docs) {
              final data = doc.data();
              final status = (data['status'] ?? '').toString().toLowerCase().trim();
              final isActive = data['isActive'] != false;
              if (isActive && (status.isEmpty || status == 'active')) {
                targetStaffIds.add(doc.id);
              }
            }
          } catch (_) {
            // Fallback to staff with attendance if broader query fails
          }

          if (targetStaffIds.isEmpty) continue;

          // Fetch shifts chunk-by-chunk for the branch(es) to be efficient
          List<QueryDocumentSnapshot> allShiftDocs = [];
          if (normalizedBranchIds.isEmpty) {
            final snap = await _db.collection('shifts').get();
            allShiftDocs = snap.docs;
          } else {
            for (var i = 0; i < normalizedBranchIds.length; i += 10) {
              final chunk = normalizedBranchIds.sublist(
                  i, (i + 10).clamp(0, normalizedBranchIds.length));
              final snap = await _db
                  .collection('shifts')
                  .where('branchIds', arrayContainsAny: chunk)
                  .get();
              final existing = allShiftDocs.map((d) => d.id).toSet();
              allShiftDocs.addAll(
                  snap.docs.where((d) => !existing.contains(d.id)));
            }
          }

          final Map<String, List<Map<String, dynamic>>> shiftsByStaff = {};
          for (final doc in allShiftDocs) {
            final data = doc.data() as Map<String, dynamic>;
            final sid = data['staffId'] as String? ?? '';
            if (sid.isEmpty) continue;
            (shiftsByStaff[sid] ??= []).add(data);
          }

          final payrollService = PayrollService();
          final configService = PayrollConfigService();
          final periodEnd = DateTime(year, month + 1, 0, 23, 59, 59, 999);
          int monthStaffCount = 0;

          final staffDocs = await Future.wait(
            targetStaffIds.map((id) => _db.collection('staff').doc(id).get())
          );
          final staffMap = {
            for (final doc in staffDocs)
              if (doc.exists) doc.id: doc.data() as Map<String, dynamic>
          };

          final staffConfigs = <String, PayrollConfigData>{};
          final staffSalaries = <String, double>{};
          final resolveFutures = <Future<void>>[];

          for (final staffId in staffMap.keys) {
            final sd = staffMap[staffId]!;
            final staffBranchIds = ExpenseService.normalizeBranchIds(
                (sd['branchIds'] as List? ?? []).map((id) => id.toString()));
            final staffRecords = attendanceByStaff[staffId] ?? [];
            final recordBranchIds = ExpenseService.normalizeBranchIds(
              staffRecords.expand((record) =>
                  (record['branchIds'] as List? ?? const [])
                      .map((id) => id.toString())),
            );
            final payrollBranchIds = ExpenseService.normalizeBranchIds(
                [...staffBranchIds, ...recordBranchIds]);
            if (normalizedBranchIds.isNotEmpty &&
                (payrollBranchIds.isEmpty ||
                    !payrollBranchIds.any(normalizedBranchIds.contains))) {
              continue;
            }
            monthStaffCount++;

            final branchId = payrollBranchIds.isNotEmpty ? payrollBranchIds.first : null;
            resolveFutures.add(() async {
              final configFuture = payrollService.resolveConfigForPeriod(
                config: configService,
                branchId: branchId,
                periodEnd: periodEnd,
              );
              final salaryFuture = payrollService.resolveSalaryForPeriod(
                staffId: staffId,
                currentSalary: _doubleFromValue(sd['salary']),
                periodEnd: periodEnd,
              );
              final resolvedValues = await Future.wait([configFuture, salaryFuture]);
              staffConfigs[staffId] = resolvedValues[0] as PayrollConfigData;
              staffSalaries[staffId] = resolvedValues[1] as double;
            }());
          }

          await Future.wait(resolveFutures);

          for (final staffId in staffMap.keys) {
            final sd = staffMap[staffId]!;
            final staffRecords = attendanceByStaff[staffId] ?? [];
            final staffBranchIds = ExpenseService.normalizeBranchIds(
                (sd['branchIds'] as List? ?? []).map((id) => id.toString()));
            final recordBranchIds = ExpenseService.normalizeBranchIds(
              staffRecords.expand((record) =>
                  (record['branchIds'] as List? ?? const [])
                      .map((id) => id.toString())),
            );
            final payrollBranchIds = ExpenseService.normalizeBranchIds(
                [...staffBranchIds, ...recordBranchIds]);
            if (normalizedBranchIds.isNotEmpty &&
                (payrollBranchIds.isEmpty ||
                    !payrollBranchIds.any(normalizedBranchIds.contains))) {
              continue;
            }

            final staffConfig = staffConfigs[staffId];
            if (staffConfig == null) continue;
            final salary = staffSalaries[staffId] ?? 0.0;

            final projection = payrollService.computePnlPayrollProjection(
              staffId: staffId,
              staffName: sd['name'] ?? 'Unknown',
              staffEmail: sd['email'] ?? '',
              staffRole: sd['role'] ?? '',
              salary: salary,
              records: staffRecords,
              startDate: overlapStart,
              endDate: overlapEnd,
              config: staffConfig,
              branchIds: payrollBranchIds.isNotEmpty
                  ? payrollBranchIds
                  : normalizedBranchIds,
              shifts: shiftsByStaff[staffId] ?? const [],
              joiningDate: _dateFromValue(sd['joiningDate']),
              createdAt: _dateFromValue(sd['createdAt']),
              terminationDate: _dateFromValue(sd['terminationDate']),
            );

            double staffProration = 1.0;
            if (normalizedBranchIds.isNotEmpty && staffBranchIds.length > 1) {
              final overlapCount = staffBranchIds
                  .where(normalizedBranchIds.contains)
                  .length;
              staffProration =
                  (overlapCount / staffBranchIds.length).clamp(0.0, 1.0).toDouble();
            } else if (normalizedBranchIds.isNotEmpty &&
                payrollBranchIds.length > 1) {
              final overlapCount = payrollBranchIds
                  .where(normalizedBranchIds.contains)
                  .length;
              staffProration = (overlapCount / payrollBranchIds.length)
                  .clamp(0.0, 1.0)
                  .toDouble();
            }

            accruedLabourCost += projection.netPay * staffProration;
          }
          staffCount =
              staffCount < monthStaffCount ? monthStaffCount : staffCount;
        }
      }

      final roundedTotalRevenue = _roundMoney(totalRevenue);
      final roundedTotalDiscounts = _roundMoney(totalDiscounts);
      final roundedTotalTax = _roundMoney(totalTax);
      final roundedTotalRefunds = _roundMoney(totalRefunds);
      final roundedPointsRevenue = _roundMoney(pointsRevenue);
      final roundedRealMoneyRevenue =
          _roundMoney((roundedTotalRevenue - roundedPointsRevenue).clamp(0.0, double.infinity));
      final roundedEffectiveCogs = _roundMoney(effectiveCogs);
      final roundedWasteLoss = _roundMoney(wasteLoss);
      final roundedTransferCredit = _roundMoney(transferOutCredit);
      final roundedGrossProfit =
          _roundMoney(roundedTotalRevenue - roundedEffectiveCogs);
      final roundedFoodCostPct = roundedTotalRevenue > 0
          ? _roundMoney((roundedEffectiveCogs / roundedTotalRevenue) * 100)
          : 0.0;
      final roundedExpensesByCategory = <String, double>{
        for (final entry in expensesByCategory.entries)
          entry.key: _roundMoney(entry.value),
      };
      final roundedTotalOperatingExpenses = _roundMoney(
        roundedExpensesByCategory.values.fold<double>(0.0, (a, b) => a + b),
      );
      final roundedTotalLabourCost = _roundMoney(accruedLabourCost);

      // ── 4. Net Profit ──────────────────────────────────────────────────────
      final roundedNetProfit = _roundMoney(
        roundedGrossProfit - roundedTotalOperatingExpenses - roundedTotalLabourCost,
      );
      final roundedNetMarginPct = roundedTotalRevenue > 0
          ? _roundMoney((roundedNetProfit / roundedTotalRevenue) * 100)
          : 0.0;

      final totalCosts = roundedEffectiveCogs +
          roundedTotalOperatingExpenses +
          roundedTotalLabourCost;
      final pointsFraction = roundedTotalRevenue > 0
          ? (roundedPointsRevenue / roundedTotalRevenue)
          : 0.0;

      final pointsProfit =
          _roundMoney(roundedPointsRevenue - (totalCosts * pointsFraction));
      final realMoneyProfit = _roundMoney(roundedNetProfit - pointsProfit);

      final roundedTotalRefundsExTax = _roundMoney(totalRefundsExTax);
      final grossSales = _roundMoney(
          roundedTotalRevenue + roundedTotalDiscounts + roundedTotalRefundsExTax);
      final snapshot = ProfitLossSnapshot(
        totalRevenue: roundedTotalRevenue,
        grossSales: grossSales,
        totalDiscounts: roundedTotalDiscounts,
        totalTax: roundedTotalTax,
        totalRefunds: roundedTotalRefunds,
        refundsInPeriod: roundedTotalRefunds,
        realMoneyRevenue: roundedRealMoneyRevenue,
        pointsRevenue: roundedPointsRevenue,
        realMoneyProfit: realMoneyProfit,
        pointsProfit: pointsProfit,
        warnings: warnings,
        totalCogs: roundedEffectiveCogs,
        wasteLoss: roundedWasteLoss,
        interBranchTransferCredit: roundedTransferCredit,
        grossProfit: roundedGrossProfit,
        foodCostPct: roundedFoodCostPct,
        totalSoldLines: totalSoldLines,
        missingCostItemCount: missingCostItemCount,
        missingCostPct: missingCostPct,
        isCogsReliable: isCogsReliable,
        cogsBasis: cogsBasis,
        recipeStockControlEnabled: effectiveRecipeControl,
        periodicCogsAmount: periodicCogsAmount,
        totalOperatingExpenses: roundedTotalOperatingExpenses,
        expensesByCategory: roundedExpensesByCategory,
        aggregatorOrderCount: aggregatorSummary.orderCount,
        aggregatorGrossSales: _roundMoney(aggregatorSummary.grossSales),
        aggregatorDeductions: _roundMoney(aggregatorSummary.aggregatorDeductions),
        aggregatorOwnRiderCost: _roundMoney(aggregatorSummary.ownRiderCost),
        aggregatorDeductionsBySource: {
          for (final e in aggregatorSummary.deductionsBySource.entries)
            e.key: _roundMoney(e.value),
        },
        totalLabourCost: roundedTotalLabourCost,
        staffCount: staffCount,
        rangeDays: rangeDays,
        netProfit: roundedNetProfit,
        netMarginPct: roundedNetMarginPct,
        labourCostFromSavedRun: labourFromSavedRun,
      );

      if (isFullCurrentMtd) {
        final cacheRef = _db.collection('financial_statement_cache').doc(cacheId);
        try {
          await cacheRef.set({
            'schemaVersion': _cacheSchemaVersion,
            'incomeStatement': snapshot.toMap(),
            'cachedAt': FieldValue.serverTimestamp(),
            'isCompleted': false,
          }, SetOptions(merge: true));
        } catch (_) {
          // Non-superadmin users may lack write access to financial_statement_cache.
        }
      }

      return snapshot;
    } catch (e, st) {
      debugPrint('⚠️ [ProfitLossService] getPnLSnapshot error: $e\n$st');
      return ProfitLossSnapshot.empty(
        errorMessage: 'Failed to compute Profit & Loss snapshot. Please try again.',
      );
    }
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  static double _roundMoney(double value) {
    if (!value.isFinite) return 0.0;
    final rounded = (value * 100).roundToDouble() / 100;
    return rounded == 0 ? 0.0 : rounded;
  }

  /// Decomposes a single order into ex-tax, ex-tip net revenue, stripped tax,
  /// stripped tip, and ex-tax refund so P&L `totalRevenue`, `totalTax`, and
  /// `grossSales` stay strictly consistent even when orders include delivery
  /// fees, exclusive/inclusive taxes, tips, or partial/full refunds.
  @visibleForTesting
  static ({
    double rawAmt,
    double netRevenue,
    double netTax,
    double netTip,
    double taxStripped,
    double tipStripped,
    double refund,
    double refundExTax,
    double discount,
  }) computeOrderRevenueBreakdown(Map<String, dynamic> orderData) {
    double tryParse(dynamic value) {
      if (value is num) {
        final d = value.toDouble();
        return d.isFinite ? d : 0.0;
      }
      if (value is String) {
        final parsed = double.tryParse(value.replaceAll(',', '').trim());
        return (parsed != null && parsed.isFinite) ? parsed : 0.0;
      }
      return 0.0;
    }

    double firstPos(Iterable<dynamic> values) {
      for (final value in values) {
        final parsed = tryParse(value);
        if (parsed > 0) return parsed;
      }
      return 0.0;
    }

    final rawAmt = firstPos([
      orderData['totalAmount'],
      orderData['grandTotal'],
      orderData['finalTotal'],
      orderData['netTotal'],
      orderData['amount'],
      orderData['total'],
    ]);
    final orderRefund = tryParse(
      orderData['refundAmount'] ?? orderData['refundedAmount'],
    ).clamp(0.0, rawAmt).toDouble();
    final orderDiscount = DiscountEngine.resolveOrderDiscount(orderData);
    final subtotal = firstPos([
      orderData['subtotal'],
      orderData['subTotal'],
      orderData['itemsTotal'],
    ]);
    final deliveryFee = firstPos([
      orderData['deliveryFee'],
      orderData['deliveryCharge'],
      orderData['delivery_fee'],
    ]);
    final orderTaxRecorded = firstPos([
      orderData['taxAmount'],
      orderData['vatAmount'],
      orderData['tax'],
    ]);
    final exclusiveTax = firstPos([orderData['exclusiveTaxAmount']]);
    final inclusiveTax = firstPos([orderData['inclusiveTaxAmount']]);
    final tipAmount = firstPos([
      orderData['tipAmount'],
      orderData['tip'],
      orderData['tips'],
    ]);
    final taxInclusive = orderData['taxInclusive'] == true ||
        orderData['isTaxInclusive'] == true ||
        orderData['pricesIncludeTax'] == true;
    final taxExplicitlyIncluded = orderData['taxIncludedInTotal'] == true;
    final taxExplicitlyExcluded = orderData['taxIncludedInTotal'] == false;

    final exTaxNet = subtotal > 0
        ? (subtotal - orderDiscount + deliveryFee)
            .clamp(0.0, double.infinity)
            .toDouble()
        : deliveryFee;

    double taxToStrip = 0.0;
    double exclusiveTaxStripped = 0.0;
    if (inclusiveTax > 0 || exclusiveTax > 0) {
      final inclusiveStrip = inclusiveTax.clamp(0.0, rawAmt).toDouble();
      if (exclusiveTax > 0 && !taxExplicitlyExcluded) {
        final maxExclusive =
            (rawAmt - inclusiveStrip).clamp(0.0, double.infinity).toDouble();
        if (taxExplicitlyIncluded ||
            rawAmt + 0.01 >= exTaxNet + exclusiveTax) {
          exclusiveTaxStripped =
              exclusiveTax.clamp(0.0, maxExclusive).toDouble();
        }
      }
      taxToStrip =
          (inclusiveStrip + exclusiveTaxStripped).clamp(0.0, rawAmt).toDouble();
    } else if (orderTaxRecorded > 0) {
      if (taxInclusive) {
        taxToStrip = orderTaxRecorded.clamp(0.0, rawAmt).toDouble();
      } else if (!taxExplicitlyExcluded &&
          (taxExplicitlyIncluded ||
              rawAmt + 0.01 >= exTaxNet + orderTaxRecorded)) {
        exclusiveTaxStripped = orderTaxRecorded.clamp(0.0, rawAmt).toDouble();
        taxToStrip = exclusiveTaxStripped;
      }
    }

    double tipToStrip = 0.0;
    if (tipAmount > 0) {
      final maxTip =
          (rawAmt - taxToStrip).clamp(0.0, double.infinity).toDouble();
      if (orderData['tipIncludedInTotal'] == true) {
        tipToStrip = tipAmount.clamp(0.0, maxTip).toDouble();
      } else if (subtotal > 0) {
        final remainingExcess = (rawAmt - exTaxNet - exclusiveTaxStripped)
            .clamp(0.0, double.infinity)
            .toDouble();
        if (remainingExcess >= tipAmount - 0.01) {
          tipToStrip = tipAmount.clamp(0.0, maxTip).toDouble();
        }
      }
    }

    final refundFactor = rawAmt > 0
        ? ((rawAmt - orderRefund) / rawAmt).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final netOrderTax = taxToStrip * refundFactor;
    final netOrderTip = tipToStrip * refundFactor;
    final amt = (rawAmt - orderRefund - netOrderTax - netOrderTip)
        .clamp(0.0, double.infinity)
        .toDouble();
    final exTaxBasis =
        (rawAmt - taxToStrip - tipToStrip).clamp(0.0, double.infinity).toDouble();
    final orderRefundExTax =
        rawAmt > 0 ? orderRefund * (exTaxBasis / rawAmt) : 0.0;

    return (
      rawAmt: rawAmt,
      netRevenue: amt,
      netTax: netOrderTax,
      netTip: netOrderTip,
      taxStripped: taxToStrip,
      tipStripped: tipToStrip,
      refund: orderRefund,
      refundExTax: orderRefundExTax,
      discount: orderDiscount,
    );
  }

  /// DST-safe calendar-day difference (inclusive).
  @visibleForTesting
  static int calculateRangeDays(DateTime start, DateTime end) {
    return DateTime.utc(end.year, end.month, end.day)
            .difference(DateTime.utc(start.year, start.month, start.day))
            .inDays +
        1;
  }

  /// Returns true only for loyalty/points redemption payment methods,
  /// excluding prepaid cash/company wallets.
  static bool isPointsOrLoyaltyMethod(String rawMethod) {
    final method = rawMethod.toLowerCase().trim();
    if (method.isEmpty) return false;
    return method == 'wallet_points' ||
        method == 'points' ||
        method == 'loyalty' ||
        method == 'loyalty_points' ||
        method == 'reward_points' ||
        method == 'rewards' ||
        method.contains('point') ||
        method.contains('loyalty') ||
        method.contains('redeem');
  }

  /// Advance [current] by [frequency], clamping day-of-month to the target
  /// month's last day (e.g. Jan 31 + 1m → Feb 28 / Feb 29 on leap years).
  @visibleForTesting
  static DateTime nextExpenseOccurrence(
    DateTime current,
    ExpenseFrequency frequency, {
    int? anchorDay,
  }) {
    DateTime build(int year, int month, int day) => current.isUtc
        ? DateTime.utc(year, month, day, current.hour, current.minute)
        : DateTime(year, month, day, current.hour, current.minute);

    DateTime addMonthsClamped(int monthsToAdd) {
      final totalMonths = current.year * 12 + (current.month - 1) + monthsToAdd;
      final targetYear = totalMonths ~/ 12;
      final targetMonth = (totalMonths % 12) + 1;
      final lastDay = DateTime.utc(targetYear, targetMonth + 1, 0).day;
      final clampedDay = (anchorDay ?? current.day).clamp(1, lastDay);
      return build(targetYear, targetMonth, clampedDay);
    }

    switch (frequency) {
      case ExpenseFrequency.daily:
        return build(current.year, current.month, current.day + 1);
      case ExpenseFrequency.weekly:
        return build(current.year, current.month, current.day + 7);
      case ExpenseFrequency.monthly:
        return addMonthsClamped(1);
      case ExpenseFrequency.quarterly:
        return addMonthsClamped(3);
      case ExpenseFrequency.yearly:
        return addMonthsClamped(12);
      case ExpenseFrequency.oneTime:
        return DateTime(9999);
    }
  }

  bool _isCountableRevenueOrder(Map<String, dynamic> orderData) {
    final status = (orderData['status'] ?? orderData['orderStatus'] ?? '')
        .toString()
        .toLowerCase()
        .trim();
    final paymentStatus =
        (orderData['paymentStatus'] ?? '').toString().toLowerCase().trim();
    if (status == 'void' ||
        status == 'voided' ||
        status == 'failed' ||
        status == 'cancelled' ||
        status == 'canceled' ||
        status == 'refunded' ||
        paymentStatus == 'void' ||
        paymentStatus == 'voided' ||
        paymentStatus == 'failed') {
      return false;
    }
    return AppConstants.isRevenueOrder(orderData);
  }

  Future<bool> _isRecipeStockControlEnabled() async {
    final memo = _recipeControlMemo;
    final now = TimeUtils.nowQatar();
    if (memo != null && now.difference(memo.fetchedAt) < _featureConfigCacheTtl) {
      return memo.enabled;
    }
    try {
      final doc = await _db
          .collection(AppFeatureService.configCollection)
          .doc(AppFeatureService.configDocument)
          .get();
      if (!doc.exists || doc.data() == null) {
        _recipeControlMemo = (enabled: true, fetchedAt: now);
        return true;
      }
      final data = doc.data()!;
      final root = data['features'] is Map
          ? Map<String, dynamic>.from(data['features'] as Map)
          : data;
      final supplyChain = root['supply_chain'];
      bool enabled = true;
      if (supplyChain is Map) {
        if (supplyChain['enabled'] == false || supplyChain['recipes'] == false) {
          enabled = false;
        }
      }
      _recipeControlMemo = (enabled: enabled, fetchedAt: now);
      return enabled;
    } catch (_) {
      // Safe default when AppFeatureService config is unavailable (e.g. unit tests
      // or restricted rules): do not falsely flag recipe control as disabled.
      return true;
    }
  }

  Future<({List<Map<String, dynamic>> rows, double purchaseExpenses})>
      _getExpenseAccrualRowsAndPurchasesForScope(
    List<String> branchIds,
    DateTime start,
    DateTime end, [
    List<String>? warnings,
  ]) async {
    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    final expenseDocs = await _fetchExpenseDocsForScope(normalizedBranchIds, end: end);
    final rows = <Map<String, dynamic>>[];
    double purchaseExpenses = 0.0;
    for (final doc in expenseDocs) {
      final rawData = doc.data();
      final rawStatus =
          (rawData['status'] ?? '').toString().toLowerCase().trim();
      final expense = ExpenseModel.fromFirestore(doc);
      final sourceType =
          expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
      // Post-payment payroll_correction expenses are NOT rolled into payroll_runs,
      // so let them flow into P&L instead of vanishing completely.
      if (_isPayrollExpense(expense) && sourceType != 'payroll_correction') {
        continue;
      }
      // Balance-sheet clearing remittances (VAT / tip payouts) settle liabilities,
      // NOT operating expenses — exclude to avoid double-hitting Equity.
      if (_isBalanceSheetRemittanceExpense(expense)) continue;
      if (ExpenseService.isCancelledOrVoided(expense)) continue;
      if (expense.status == ExpenseStatus.paused) continue;
      final payableStatus = (expense.extraFields['payableStatus'] ?? '')
          .toString()
          .toLowerCase()
          .trim();
      if (rawStatus == 'draft' ||
          rawStatus == 'rejected' ||
          rawStatus == 'paused' ||
          rawStatus == 'void' ||
          rawStatus == 'voided' ||
          rawStatus == 'failed' ||
          payableStatus == 'draft' ||
          payableStatus == 'rejected' ||
          payableStatus == 'paused' ||
          payableStatus == 'void' ||
          payableStatus == 'voided' ||
          payableStatus == 'failed') {
        continue;
      }
      final proration = normalizedBranchIds.isEmpty
          ? 1.0
          : ExpenseService.prorationFactorForBranches(
              expense.branchIds,
              normalizedBranchIds,
            );
      if (proration <= 0) continue;
      final accruedAmount = _expenseAccrualForRange(expense, start, end, warnings);
      if (accruedAmount <= 0) continue;
      if (_isInventoryPurchaseExpense(expense)) {
        purchaseExpenses += accruedAmount * proration;
        continue;
      }
      rows.add({
        'expenseId': expense.id,
        'title': expense.title,
        'category': expense.category.name,
        'amount': accruedAmount * proration,
        'rawAmount': accruedAmount,
        'date': expense.startDate,
        'branchIds': expense.branchIds,
        'basis': 'accrual',
      });
    }
    return (rows: rows, purchaseExpenses: purchaseExpenses);
  }

  double _expenseAccrualForRange(
    ExpenseModel expense,
    DateTime start,
    DateTime end, [
    List<String>? warnings,
  ]) {
    if (expense.amount <= 0) return 0.0;
    if (expense.startDate.isAfter(end)) return 0.0;
    if (expense.endDate != null && expense.endDate!.isBefore(start)) {
      return 0.0;
    }

    if (!expense.isRecurring || expense.frequency == ExpenseFrequency.oneTime) {
      return _isDateInRange(expense.startDate, start, end)
          ? expense.amount
          : 0.0;
    }

    final stop = expense.endDate != null && expense.endDate!.isBefore(end)
        ? expense.endDate!
        : end;
    final anchorDay = expense.startDate.day;
    var cursor = DateTime(
      expense.startDate.year,
      expense.startDate.month,
      expense.startDate.day,
      expense.startDate.hour,
      expense.startDate.minute,
    );
    var occurrences = 0;
    while (!cursor.isAfter(stop) && occurrences < 2400) {
      if (!cursor.isBefore(start)) occurrences++;
      cursor = nextExpenseOccurrence(
        cursor,
        expense.frequency,
        anchorDay: anchorDay,
      );
    }
    // EXP-1 FIX: Log a warning when the iteration cap is reached so admins
    // can detect potential accrual truncation for very long recurring expenses.
    if (occurrences >= 2400) {
      final msg = 'Expense "${expense.title}" reached 2,400 iteration safety limit; accrual may be truncated.';
      debugPrint('⚠️ [ProfitLossService] $msg');
      warnings?.add(msg);
    }
    return occurrences * expense.amount;
  }

  bool _isDateInRange(DateTime value, DateTime start, DateTime end) =>
      !value.isBefore(start) && !value.isAfter(end);

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchExpenseDocsForScope(
    List<String> branchIds, {
    DateTime? end,
  }) async {
    final collection = _db.collection(AppConstants.collectionExpenses);
    if (branchIds.isEmpty) {
      Query<Map<String, dynamic>> query = collection;
      if (end != null) {
        query = query.where(
          'startDate',
          isLessThanOrEqualTo: Timestamp.fromDate(end),
        );
      }
      final snapshot = await query.get();
      return snapshot.docs;
    }

    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    for (var i = 0; i < branchIds.length; i += 10) {
      final chunk = branchIds.sublist(
        i,
        (i + 10).clamp(0, branchIds.length),
      );
      QuerySnapshot<Map<String, dynamic>> snapshot;
      if (end != null) {
        try {
          snapshot = await collection
              .where('branchIds', arrayContainsAny: chunk)
              .where('startDate', isLessThanOrEqualTo: Timestamp.fromDate(end))
              .get();
        } catch (_) {
          snapshot = await collection
              .where('branchIds', arrayContainsAny: chunk)
              .get();
        }
      } else {
        snapshot = await collection
            .where('branchIds', arrayContainsAny: chunk)
            .get();
      }
      for (final doc in snapshot.docs) {
        docsById[doc.id] = doc;
      }
    }
    return docsById.values.toList();
  }

  bool _isBalanceSheetRemittanceExpense(ExpenseModel expense) {
    final sourceType =
        expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
    if (sourceType == 'tax_remittance' ||
        sourceType == 'vat_remittance' ||
        sourceType == 'tip_remittance' ||
        sourceType == 'tips_remittance') {
      return true;
    }
    return expense.tags.any((t) {
      final tag = t.toLowerCase().trim();
      return tag == 'tax_remittance' ||
          tag == 'vat_remittance' ||
          tag == 'tip_remittance' ||
          tag == 'tips_remittance';
    });
  }

  bool _isPayrollExpense(ExpenseModel expense) {
    final sourceType =
        expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
    return sourceType == 'payroll' ||
        expense.category == ExpenseCategory.salaries ||
        expense.tags.any((tag) => tag.toLowerCase() == 'payroll') ||
        (expense.extraFields['linkedPayrollRunId']?.toString().isNotEmpty ??
            false) ||
        expense.id.startsWith('payroll_');
  }

  bool _isVoidPayrollRun(Map<String, dynamic> data) {
    final status = (data['status'] ?? '').toString().toLowerCase().trim();
    return status == 'cancelled' ||
        status == 'canceled' ||
        status == 'void' ||
        status == 'voided' ||
        status == 'failed' ||
        status == 'deleted' ||
        status == 'draft' ||
        status == 'rejected';
  }

  bool _isInventoryPurchaseExpense(ExpenseModel expense) {
    final tags = expense.tags.map((tag) => tag.toLowerCase()).toSet();
    final sourceType =
        expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
    final payableSource =
        expense.extraFields['payableSource']?.toString().toLowerCase() ?? '';
    return sourceType == 'purchase_order' ||
        sourceType == 'direct_receive' ||
        sourceType == 'supplier_direct_receive' ||
        payableSource == 'procurement' ||
        tags.contains('purchase_order') ||
        expense.id.startsWith('po_') ||
        expense.title.toLowerCase().contains('supplier purchase');
  }

  Future<List<Map<String, dynamic>>> _findSavedPayrollRuns(
    List<String> branchIds,
    int month,
    int year,
  ) async {
    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isNotEmpty) {
      final run = await _findSavedPayrollRun(normalizedBranchIds, month, year);
      return run == null ? [] : [run];
    }

    try {
      Query<Map<String, dynamic>> base = _db
          .collection('payroll_runs')
          .where('month', isEqualTo: month)
          .where('year', isEqualTo: year);

      QuerySnapshot<Map<String, dynamic>> snap;
      try {
        snap = await base.orderBy('runAt', descending: true).limit(250).get();
      } catch (_) {
        snap = await base.limit(250).get();
      }

      Map<String, dynamic>? latestAllScope;
      final latestByScope = <String, Map<String, dynamic>>{};
      final latestAtByScope = <String, DateTime>{};
      for (final doc in snap.docs) {
        final data = doc.data();
        if (_isVoidPayrollRun(data)) continue;
        final runBranches = ExpenseService.normalizeBranchIds(
            (data['branchIds'] as List? ?? []).map((id) => id.toString()));
        final scopeKey = data['scopeKey']?.toString() ??
            PayrollService.buildScopeKey(runBranches);
        final runAt = _dateFromValue(data['runAt']) ?? DateTime(0);

        if (runBranches.isEmpty ||
            scopeKey == PayrollService.buildScopeKey(const <String>[])) {
          final currentAt = latestAllScope == null
              ? null
              : _dateFromValue(latestAllScope['runAt']);
          if (currentAt == null || runAt.isAfter(currentAt)) {
            latestAllScope = data;
          }
          continue;
        }

        final previousAt = latestAtByScope[scopeKey];
        if (previousAt == null || runAt.isAfter(previousAt)) {
          latestByScope[scopeKey] = data;
          latestAtByScope[scopeKey] = runAt;
        }
      }

      if (latestAllScope != null) return [latestAllScope];
      return latestByScope.values.toList();
    } catch (_) {
      return [];
    }
  }

  int _payrollRunsStaffCount(List<Map<String, dynamic>> runs) {
    final staffIds = <String>{};
    int fallbackCount = 0;
    for (final run in runs) {
      fallbackCount += (run['staffCount'] as num?)?.toInt() ?? 0;
      final summaries = run['summaries'];
      if (summaries is! List) continue;
      for (final rawSummary in summaries) {
        if (rawSummary is! Map) continue;
        final staffId = rawSummary['staffId']?.toString() ?? '';
        if (staffId.isNotEmpty) staffIds.add(staffId);
      }
    }
    return staffIds.isNotEmpty ? staffIds.length : fallbackCount;
  }

  DateTime? _dateFromValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  /// Try to find a saved payroll run for the given month/year and branch scope.
  /// Returns the run data map if found, or null.
  Future<Map<String, dynamic>?> _findSavedPayrollRun(
    List<String> branchIds,
    int month,
    int year,
  ) async {
    try {
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      final targetScopeKey = PayrollService.buildScopeKey(normalizedBranchIds);
      final deterministicId = PayrollService.buildPayrollRunId(
        startDate: DateTime(year, month, 1),
        endDate: DateTime(year, month + 1, 0),
        branchIds: normalizedBranchIds,
      );
      final deterministicDoc =
          await _db.collection('payroll_runs').doc(deterministicId).get();
      if (deterministicDoc.exists) {
        final detData = deterministicDoc.data() as Map<String, dynamic>;
        if (!_isVoidPayrollRun(detData)) return detData;
      }

      try {
        final exactSnap = await _db
            .collection('payroll_runs')
            .where('month', isEqualTo: month)
            .where('year', isEqualTo: year)
            .where('scopeKey', isEqualTo: targetScopeKey)
            .orderBy('runAt', descending: true)
            .limit(5)
            .get();
        for (final doc in exactSnap.docs) {
          final data = doc.data();
          if (!_isVoidPayrollRun(data)) return data;
        }
      } catch (_) {}

      final fallback = await _db
          .collection('payroll_runs')
          .where('month', isEqualTo: month)
          .where('year', isEqualTo: year)
          .orderBy('runAt', descending: true)
          .limit(100)
          .get();
      for (final doc in fallback.docs) {
        final data = doc.data();
        if (_isVoidPayrollRun(data)) continue;
        final sk = data['scopeKey'] as String? ??
            PayrollService.buildScopeKey(ExpenseService.normalizeBranchIds(
                (data['branchIds'] as List? ?? []).map((id) => id.toString())));
        if (sk == targetScopeKey) return data;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _fetchOrders(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);

    Query<Map<String, dynamic>> baseQuery = _db
        .collection(AppConstants.collectionOrders)
        .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
        .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(end));

    if (normalizedBranchIds.isEmpty) {
      final snap = await baseQuery.get();
      return snap.docs;
    }

    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    for (var i = 0; i < normalizedBranchIds.length; i += 10) {
      final chunk = normalizedBranchIds.sublist(
        i,
        (i + 10).clamp(0, normalizedBranchIds.length),
      );
      final snap =
          await baseQuery.where('branchIds', arrayContainsAny: chunk).get();
      for (final doc in snap.docs) {
        docsById[doc.id] = doc;
      }
    }
    return docsById.values.toList();
  }

  Future<double> _resolveDishCost(
    String menuItemId, {
    String branchScopeKey = 'all',
  }) async {
    final cleanId = menuItemId.trim();
    if (cleanId.isEmpty) return 0.0;
    final memoKey = '$branchScopeKey::$cleanId';
    final cached = _dishCostMemo[memoKey];
    if (cached != null &&
        cached.cost > 0 &&
        DateTime.now().difference(cached.fetchedAt) < _dishCostCacheTtl) {
      return cached.cost;
    }
    try {
      final menuSnap = await _db
          .collection(AppConstants.collectionMenuItems)
          .doc(cleanId)
          .get();
      final menuData = menuSnap.data();
      final menuCost = _firstPositive([
        menuData?['dishCost'],
        menuData?['recipeCost'],
        menuData?['costOfDish'],
        menuData?['foodCost'],
        menuData?['costPrice'],
        menuData?['unitCost'],
        menuData?['costPerUnit'],
        menuData?['cost'],
      ]);
      if (menuCost > 0) {
        _dishCostMemo[memoKey] = (cost: menuCost, fetchedAt: DateTime.now());
        return menuCost;
      }

      // Fallback 1: Query recipe by linkedMenuItemId
      final recipeSnap = await _db
          .collection(AppConstants.collectionRecipes)
          .where('linkedMenuItemId', isEqualTo: cleanId)
          .limit(1)
          .get();
      if (recipeSnap.docs.isNotEmpty) {
        final rCost = _firstPositive([
          recipeSnap.docs.first.data()['totalCost'],
          recipeSnap.docs.first.data()['dishCost'],
          recipeSnap.docs.first.data()['costPrice'],
          recipeSnap.docs.first.data()['unitCost'],
          recipeSnap.docs.first.data()['costPerUnit'],
          recipeSnap.docs.first.data()['cost'],
        ]);
        if (rCost > 0) {
          _dishCostMemo[memoKey] = (cost: rCost, fetchedAt: DateTime.now());
          return rCost;
        }
      }

      // Fallback 2: Direct lookup by recipeId stored on menu item
      final recipeId = (menuData?['recipeId'] ?? '').toString().trim();
      if (recipeId.isNotEmpty) {
        final directRecipeDoc = await _db
            .collection(AppConstants.collectionRecipes)
            .doc(recipeId)
            .get();
        if (directRecipeDoc.exists) {
          final rData = directRecipeDoc.data();
          if (rData != null) {
            final directCost = _firstPositive([
              rData['totalCost'],
              rData['dishCost'],
              rData['costPrice'],
              rData['unitCost'],
              rData['costPerUnit'],
              rData['cost'],
            ]);
            if (directCost > 0) {
              _dishCostMemo[memoKey] =
                  (cost: directCost, fetchedAt: DateTime.now());
              return directCost;
            }
          }
        }
      }

      // Do NOT cache 0.0 across requests so updated costs are picked up immediately.
      _dishCostMemo.remove(memoKey);
      return 0.0;
    } catch (e) {
      debugPrint('⚠️ [ProfitLossService] dish cost lookup failed: $e');
      return 0.0;
    }
  }

  Future<double> _fetchWasteLoss(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      Query<Map<String, dynamic>> base = _db
          .collection(AppConstants.collectionWasteEntries)
          .where('wasteDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
          .where('wasteDate', isLessThanOrEqualTo: Timestamp.fromDate(end));

      if (branchIds.isEmpty) {
        final snap = await base.get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk = branchIds.sublist(
            i,
            (i + 10).clamp(0, branchIds.length),
          );
          final snap =
              await base.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      double total = 0;
      for (final doc in docsById.values) {
        final data = doc.data();
        final wasteStatus =
            (data['status'] ?? '').toString().toLowerCase().trim();
        if (wasteStatus == 'cancelled' ||
            wasteStatus == 'canceled' ||
            wasteStatus == 'void' ||
            wasteStatus == 'voided' ||
            wasteStatus == 'deleted' ||
            wasteStatus == 'reversed') {
          continue;
        }
        if (branchIds.isNotEmpty) {
          final wasteBranches = ExpenseService.normalizeBranchIds([
            ...(data['branchIds'] as List? ?? const [])
                .map((id) => id.toString()),
            if (data['branchId'] != null) data['branchId'].toString(),
          ]);
          if (wasteBranches.isEmpty || !wasteBranches.any(branchIds.contains)) {
            continue;
          }
        }
        final recordedLoss = _firstPositive([
          data['estimatedLoss'],
          data['totalCost'],
          data['lossAmount'],
        ]);
        if (recordedLoss > 0) {
          total += recordedLoss;
        } else {
          final qty = _doubleFromValue(data['quantity'])
              .clamp(0.0, double.infinity)
              .toDouble();
          final unitCost =
              _firstPositive([data['unitCost'], data['costPerUnit']]);
          final wasteAmt =
              (qty * unitCost).clamp(0.0, double.infinity).toDouble();
          total += wasteAmt;
        }
      }
      return total;
    } catch (e) {
      debugPrint('⚠️ [ProfitLossService] waste loss lookup failed: $e');
      return 0;
    }
  }

  Future<double> _fetchTransferOutCredit(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    final normalized = ExpenseService.normalizeBranchIds(branchIds);
    if (normalized.isEmpty) return 0.0;
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      for (var i = 0; i < normalized.length; i += 10) {
        final chunk = normalized.sublist(
          i,
          (i + 10).clamp(0, normalized.length),
        );
        QuerySnapshot<Map<String, dynamic>> snap;
        try {
          snap = await _db
              .collection(AppConstants.collectionStockTransfers)
              .where('branchIds', arrayContainsAny: chunk)
              .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(end))
              .orderBy('createdAt', descending: false)
              .get();
        } catch (_) {
          snap = await _db
              .collection(AppConstants.collectionStockTransfers)
              .where('branchIds', arrayContainsAny: chunk)
              .get();
        }
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      }

      const creditableStatuses = {'in_transit', 'received', 'completed'};
      double credit = 0.0;
      for (final doc in docsById.values) {
        final data = doc.data();
        final status = (data['status'] ?? '').toString().toLowerCase().trim();
        if (!creditableStatuses.contains(status)) {
          continue;
        }
        final effectiveDate = _dateFromValue(data['receivedAt']) ??
            _dateFromValue(data['dispatchedAt']) ??
            _dateFromValue(data['createdAt']);
        if (effectiveDate == null ||
            effectiveDate.isBefore(start) ||
            effectiveDate.isAfter(end)) {
          continue;
        }
        final source = (data['sourceBranchId'] ?? data['fromBranchId'] ?? '').toString().trim();
        final dest = (data['destinationBranchId'] ?? data['toBranchId'] ?? '').toString().trim();

        if (normalized.contains(source) && !normalized.contains(dest)) {
          final rawItems = data['items'];
          final items = rawItems is List ? rawItems : [];

          // Only credit ingredient transfers, NOT dish transfers.
          // Dish transfers move finished cooked portions, which should not offset raw ingredient COGS.
          for (final rawItem in items) {
            if (rawItem is! Map) continue;
            final item = Map<String, dynamic>.from(rawItem);
            final itemType = (item['itemType'] ?? AppConstants.transferItemTypeIngredient).toString();
            if (itemType == AppConstants.transferItemTypeDish) {
              continue; // Skip dish items from COGS credit
            }
            final qty = _doubleFromValue(item['quantity']);
            final cost = _firstPositive([
              item['costPerUnit'],
              item['unitCost'],
              item['cost'],
              item['pricePerUnit'],
            ]);
            credit += qty * cost;
          }
        }
      }
      return credit;
    } catch (e) {
      debugPrint('⚠️ [ProfitLossService] fetchTransferOutCredit failed: $e');
      return 0.0;
    }
  }

  Future<double> _savedPayrollRunsTotalForRange({
    required List<Map<String, dynamic>> runs,
    required DateTime start,
    required DateTime end,
    required List<String> branchIds,
    required int month,
    required int year,
  }) async {
    final payrollService = PayrollService();
    double total = 0.0;

    for (final run in runs) {
      final rawSummaries = run['summaries'];
      if (rawSummaries is! List) continue;

      for (final rawSummary in rawSummaries) {
        if (rawSummary is! Map) continue;
        final summary =
            PayrollSummary.fromMap(Map<String, dynamic>.from(rawSummary));
        if (summary.staffId.isEmpty) continue;
        if (!_summaryBelongsToScope(summary, branchIds)) continue;

        final records = summary.attendanceSnapshot.isNotEmpty
            ? _filterSavedAttendanceSnapshot(
                summary.attendanceSnapshot,
                start,
                end,
                branchIds,
              )
            : await _fetchAttendanceForStaffRange(
                staffId: summary.staffId,
                start: start,
                end: end,
                branchIds: branchIds,
              );
        // Skip zero-attendance only for non-salaried workers; monthly salaried
        // staff remain accrued even if attendance rows are absent in a partial slice.
        if (records.isEmpty && summary.monthlySalary <= 0) {
          continue;
        }

        final config = _configFromSavedPayrollSummary(run, summary);
        final shiftSnap = await _db
            .collection('shifts')
            .where('staffId', isEqualTo: summary.staffId)
            .get();
        final staffShifts = shiftSnap.docs
            .map((d) => d.data())
            .toList();

        final staffDoc = await _db.collection('staff').doc(summary.staffId).get();
        final staffData = staffDoc.exists ? staffDoc.data() : null;

        final projection = payrollService.computePnlPayrollProjection(
          staffId: summary.staffId,
          staffName: summary.staffName,
          staffEmail: summary.staffEmail,
          staffRole: summary.staffRole,
          salary: summary.monthlySalary,
          records: records,
          startDate: start,
          endDate: end,
          config: config,
          branchIds:
              summary.branchIds.isNotEmpty ? summary.branchIds : branchIds,
          shifts: staffShifts,
          joiningDate: _dateFromValue(staffData?['joiningDate']),
          createdAt: _dateFromValue(staffData?['createdAt']),
          terminationDate: _dateFromValue(staffData?['terminationDate']),
        );

        final trackedMonthDays =
            (summary.presentDays + summary.absentDays).clamp(0, 31);
        final trackedRangeDays =
            (projection.presentDays + projection.absentDays).clamp(0, 31);
        final adjustmentFactor = trackedMonthDays > 0
            ? (trackedRangeDays / trackedMonthDays).clamp(0.0, 1.0)
            : 0.0;
        final staffAdjustments =
            _staffAdjustmentTotal(run['adjustments'], summary.staffId);
        final staffTotal =
            projection.netPay + (staffAdjustments * adjustmentFactor);
        double staffProration = 1.0;
        final normalizedScope = ExpenseService.normalizeBranchIds(branchIds);
        final summaryBranches =
            ExpenseService.normalizeBranchIds(summary.branchIds);
        if (normalizedScope.isNotEmpty && summaryBranches.length > 1) {
          final overlap =
              summaryBranches.where(normalizedScope.contains).length;
          staffProration =
              (overlap / summaryBranches.length).clamp(0.0, 1.0).toDouble();
        }
        total += (staffTotal < 0 ? 0.0 : staffTotal) * staffProration;
      }
    }

    return total;
  }

  Future<List<Map<String, dynamic>>> _fetchAttendanceForStaffRange({
    required String staffId,
    required DateTime start,
    required DateTime end,
    required List<String> branchIds,
  }) async {
    final startStr = _dateStr(start);
    final endStr = _dateStr(end);
    final snap = await _db
        .collection('attendance')
        .where('staffId', isEqualTo: staffId)
        .where('date', isGreaterThanOrEqualTo: startStr)
        .where('date', isLessThanOrEqualTo: endStr)
        .get();

    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    final records = <Map<String, dynamic>>[];
    for (final doc in snap.docs) {
      final data = doc.data();
      if (normalizedBranchIds.isNotEmpty) {
        final recordBranches = ExpenseService.normalizeBranchIds(
            (data['branchIds'] as List? ?? []).map((id) => id.toString()));
        if (recordBranches.isNotEmpty &&
            !recordBranches.any(normalizedBranchIds.contains)) {
          continue;
        }
      }
      records.add(data);
    }
    return records;
  }

  List<Map<String, dynamic>> _filterSavedAttendanceSnapshot(
    List<Map<String, dynamic>> records,
    DateTime start,
    DateTime end,
    List<String> branchIds,
  ) {
    final startStr = _dateStr(start);
    final endStr = _dateStr(end);
    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    return records.where((record) {
      final date = record['date']?.toString() ?? '';
      if (date.compareTo(startStr) < 0 || date.compareTo(endStr) > 0) {
        return false;
      }
      if (normalizedBranchIds.isEmpty) return true;
      final recordBranches = ExpenseService.normalizeBranchIds(
          (record['branchIds'] as List? ?? []).map((id) => id.toString()));
      return recordBranches.isEmpty ||
          recordBranches.any(normalizedBranchIds.contains);
    }).map((record) {
      return Map<String, dynamic>.from(record);
    }).toList();
  }

  PayrollConfigData _configFromSavedPayrollSummary(
    Map<String, dynamic> run,
    PayrollSummary summary,
  ) {
    Map<String, dynamic> snapshot = {};
    final byBranch = run['configSnapshotsByBranch'];
    if (byBranch is Map) {
      for (final branchId in summary.branchIds) {
        final raw = byBranch[branchId];
        if (raw is Map) {
          snapshot = Map<String, dynamic>.from(raw);
          break;
        }
      }
    }
    if (snapshot.isEmpty && run['configSnapshot'] is Map) {
      snapshot = Map<String, dynamic>.from(run['configSnapshot'] as Map);
    }

    final base = PayrollConfigData.fromMap(snapshot);
    final inferredWorkingDays =
        summary.dailyRate > 0 && summary.monthlySalary > 0
            ? (summary.monthlySalary / summary.dailyRate)
                .round()
                .clamp(1, 31)
                .toInt()
            : base.workingDaysPerMonth;

    return PayrollConfigData(
      workingDaysPerMonth: inferredWorkingDays,
      overtimeMultiplier: base.overtimeMultiplier,
      absentDeductionEnabled: base.absentDeductionEnabled,
      partialShiftDeductionType: base.partialShiftDeductionType,
      lateDeductionEnabled: base.lateDeductionEnabled,
      lateDeductionPerMinute: base.lateDeductionPerMinute,
      lateDeductionFractionBased: base.lateDeductionFractionBased,
      lateDeductionMaxFraction: base.lateDeductionMaxFraction,
      maxHoursPerDay: base.maxHoursPerDay,
      earlyLeaveDeductionEnabled: base.earlyLeaveDeductionEnabled,
      enableOvertime: base.enableOvertime,
      housingAllowance: summary.monthlyHousingAllowance > 0
          ? summary.monthlyHousingAllowance
          : base.housingAllowance,
      transportAllowance: summary.monthlyTransportAllowance > 0
          ? summary.monthlyTransportAllowance
          : base.transportAllowance,
      currency: summary.currency.isNotEmpty ? summary.currency : base.currency,
      minimumWageFloor: base.minimumWageFloor,
      enableMinimumWage: base.enableMinimumWage,
      payrollGracePeriodMinutes: base.payrollGracePeriodMinutes,
      payrollApprovalMode: base.payrollApprovalMode,
      weekendDays: base.weekendDays,
      annualLeaveQuota: base.annualLeaveQuota,
      sickLeaveQuota: base.sickLeaveQuota,
      updatedAt: base.updatedAt,
    );
  }

  bool _summaryBelongsToScope(PayrollSummary summary, List<String> branchIds) {
    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return true;
    final summaryBranches =
        ExpenseService.normalizeBranchIds(summary.branchIds);
    return summaryBranches.isEmpty ||
        summaryBranches.any(normalizedBranchIds.contains);
  }

  double _staffAdjustmentTotal(dynamic rawAdjustments, String staffId) {
    if (rawAdjustments is! Map) return 0.0;
    final rawList = rawAdjustments[staffId];
    if (rawList is! List) return 0.0;
    double total = 0.0;
    for (final raw in rawList) {
      if (raw is! Map) continue;
      final amount = _doubleFromValue(raw['amount']);
      total += raw['type'] == 'bonus' ? amount : -amount;
    }
    return total;
  }

  double _payrollRunTotal(Map<String, dynamic> data) {
    final adjustedRaw = data['adjustedTotalNetPay'];
    final adjusted = adjustedRaw == null ? null : _doubleFromValue(adjustedRaw);
    if (adjusted != null) return adjusted;

    double total = _doubleFromValue(data['totalNetPay']);
    final rawAdjustments = data['adjustments'];
    if (rawAdjustments is Map) {
      for (final value in rawAdjustments.values) {
        if (value is! List) continue;
        for (final raw in value) {
          if (raw is! Map) continue;
          final amount = _doubleFromValue(raw['amount']);
          total += raw['type'] == 'bonus' ? amount : -amount;
        }
      }
    }
    return total < 0 ? 0.0 : total;
  }

  bool _sameDate(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Returns a list of (month, year) tuples covering [start]...[end].
  List<(int, int)> _getMonthsInRange(DateTime start, DateTime end) {
    final result = <(int, int)>[];
    var cursor = DateTime(start.year, start.month);
    final endMonth = DateTime(end.year, end.month);
    while (!cursor.isAfter(endMonth)) {
      result.add((cursor.month, cursor.year));
      cursor = DateTime(cursor.year, cursor.month + 1);
    }
    return result;
  }

  String _dateStr(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  double _firstPositive(Iterable<dynamic> values) {
    for (final value in values) {
      final parsed = _doubleFromValue(value);
      if (parsed > 0) return parsed;
    }
    return 0.0;
  }

  /// Returns the first non-null, finite, non-negative numeric value among [keys],
  /// preserving explicit 0.0 so a zero-cost snapshot is not overwritten.
  double? _explicitNonNegativeCost(
    Map<String, dynamic> data,
    List<String> keys,
  ) {
    for (final key in keys) {
      if (!data.containsKey(key) || data[key] == null) continue;
      final parsed = _tryDoubleFromValue(data[key]);
      if (parsed != null && parsed.isFinite && parsed >= 0) {
        return parsed;
      }
    }
    return null;
  }

  double? _tryDoubleFromValue(dynamic value) {
    if (value is num) {
      final d = value.toDouble();
      return d.isFinite ? d : null;
    }
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      return (parsed != null && parsed.isFinite) ? parsed : null;
    }
    return null;
  }

  double _doubleFromValue(dynamic value) => _tryDoubleFromValue(value) ?? 0.0;

  /// Human-readable label for an expense category key.
  static String categoryLabel(String key) {
    const labels = {
      'rent': 'Rent',
      'utilities': 'Utilities (LPG / Electric / Water)',
      'salaries': 'Salary Payments',
      'maintenance': 'Maintenance & Repairs',
      'marketing': 'Marketing & Ads',
      'supplies': 'Supplies',
      'insurance': 'Insurance',
      'licenses': 'Licenses & Permits',
      'delivery': 'Delivery Costs',
      'equipment': 'Equipment',
      'cleaning': 'Cleaning',
      'security': 'Security',
      'internet': 'Internet',
      'phone': 'Phone',
      'packaging': 'Packaging',
      'aggregator_commission': 'Aggregator Deductions',
      'aggregator_own_rider': 'Own Rider Delivery Cost',
      'other': 'Other',
    };
    return labels[key] ?? key.replaceAll('_', ' ').toUpperCase();
  }

  /// Icon for each expense category (for UI use).
  static IconData categoryIcon(String key) {
    const icons = {
      'rent': Icons.home_rounded,
      'utilities': Icons.bolt_rounded,
      'salaries': Icons.work_rounded,
      'maintenance': Icons.build_rounded,
      'marketing': Icons.campaign_rounded,
      'supplies': Icons.inventory_2_rounded,
      'insurance': Icons.shield_rounded,
      'licenses': Icons.assignment_rounded,
      'delivery': Icons.local_shipping_rounded,
      'equipment': Icons.computer_rounded,
      'cleaning': Icons.cleaning_services_rounded,
      'security': Icons.lock_rounded,
      'internet': Icons.wifi_rounded,
      'phone': Icons.phone_rounded,
      'packaging': Icons.inventory_rounded,
      'aggregator_commission': Icons.local_offer_rounded,
      'aggregator_own_rider': Icons.two_wheeler_rounded,
      'other': Icons.monetization_on_rounded,
    };
    return icons[key] ?? Icons.monetization_on_rounded;
  }
}
