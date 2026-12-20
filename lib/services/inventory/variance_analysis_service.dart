import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/inventory/stock_status.dart';
import '../../utils/safe_firestore_value.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// VARIANCE ANALYSIS SERVICE (Resilient & Production-Hardened)
/// ═══════════════════════════════════════════════════════════════════════════
/// Computes Actual vs Theoretical stock variance for loss prevention.
///
/// Theoretical = Opening + Purchases + Transfers In
///             − POS Deductions − Transfers Out − Waste − Manual Adjustments
///
/// Actual = Latest stocktake count (or current on-hand stock)
/// Variance = Actual − Theoretical (negative = unexplained loss)
/// ═══════════════════════════════════════════════════════════════════════════
class VarianceAnalysisService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _movementsCol =>
      _db.collection(AppConstants.collectionStockMovements);

  CollectionReference<Map<String, dynamic>> get _ingredientsCol =>
      _db.collection(AppConstants.collectionIngredients);

  CollectionReference<Map<String, dynamic>> get _stocktakesCol =>
      _db.collection(AppConstants.collectionStocktakes);

  /// Compute variance report for all ingredients at a branch over a date range.
  Future<List<StockVariance>> getVarianceReport({
    required String branchId,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    if (branchId.trim().isEmpty) return [];

    // 1. Fetch active ingredients for this branch with robust fallbacks
    List<QueryDocumentSnapshot<Map<String, dynamic>>> ingDocs = [];
    try {
      final ingSnap = await _ingredientsCol
          .where('branchIds', arrayContains: branchId)
          .get();
      ingDocs = ingSnap.docs
          .where((d) => d.data()['isActive'] != false)
          .toList();
    } catch (e) {
      debugPrint('⚠️ [VarianceAnalysisService] Primary ingredients query error: $e');
      try {
        final snap = await _ingredientsCol.get();
        ingDocs = snap.docs.where((d) {
          final data = d.data();
          if (data['isActive'] == false) return false;
          final bIds = (data['branchIds'] as List?)?.map((e) => e.toString()) ?? [];
          final singleBid = (data['branchId'] ?? '').toString();
          return bIds.contains(branchId) || singleBid == branchId;
        }).toList();
      } catch (e2) {
        debugPrint('❌ [VarianceAnalysisService] Ingredients fallback failed: $e2');
      }
    }

    if (ingDocs.isEmpty) return [];

    // 2. Fetch stock movements with index-free resilient fallbacks
    List<Map<String, dynamic>> movementsList = [];
    try {
      final movSnap = await _movementsCol
          .where('branchIds', arrayContains: branchId)
          .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(startDate))
          .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(endDate))
          .get();
      movementsList = movSnap.docs.map((d) => d.data()).toList();
    } catch (e) {
      debugPrint('ℹ️ [VarianceAnalysisService] Composite index missing on stock_movements, falling back: $e');
      // Strategy A: Query by branchIds only, filter dates in-memory
      try {
        final movSnap = await _movementsCol
            .where('branchIds', arrayContains: branchId)
            .get();
        movementsList = movSnap.docs
            .map((d) => d.data())
            .where((data) {
              final dt = SafeFirestoreValue.timestamp(data['createdAt']);
              if (dt == null) return false;
              return !dt.isBefore(startDate) && !dt.isAfter(endDate);
            })
            .toList();
      } catch (e2) {
        // Strategy B: Query by createdAt range only, filter branch in-memory
        try {
          final movSnap = await _movementsCol
              .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(startDate))
              .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(endDate))
              .get();
          movementsList = movSnap.docs
              .map((d) => d.data())
              .where((data) {
                final bIds = (data['branchIds'] as List?)?.map((e) => e.toString()) ?? [];
                final singleBid = (data['branchId'] ?? '').toString();
                return bIds.contains(branchId) || singleBid == branchId;
              })
              .toList();
        } catch (e3) {
          debugPrint('❌ [VarianceAnalysisService] All movement query strategies failed: $e3');
        }
      }
    }

    // 3. Fetch completed stocktakes with index-free resilient fallbacks
    List<Map<String, dynamic>> stocktakes = [];
    try {
      final stocktakeSnap = await _stocktakesCol
          .where('branchIds', arrayContains: branchId)
          .where('status', isEqualTo: 'completed')
          .get();
      stocktakes = stocktakeSnap.docs
          .map((doc) => doc.data())
          .where((data) => data['createdAt'] is Timestamp)
          .toList()
        ..sort((a, b) {
          final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
          final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
          return da.compareTo(db);
        });
    } catch (e) {
      debugPrint('ℹ️ [VarianceAnalysisService] Stocktakes index fallback: $e');
      try {
        final stocktakeSnap = await _stocktakesCol.get();
        stocktakes = stocktakeSnap.docs
            .map((doc) => doc.data())
            .where((data) {
              final status = (data['status'] ?? '').toString().toLowerCase();
              if (status != 'completed') return false;
              final bIds = (data['branchIds'] as List?)?.map((e) => e.toString()) ?? [];
              final singleBid = (data['branchId'] ?? '').toString();
              return (bIds.contains(branchId) || singleBid == branchId) &&
                  data['createdAt'] is Timestamp;
            })
            .toList()
          ..sort((a, b) {
            final da = SafeFirestoreValue.timestamp(a['createdAt']) ?? DateTime(0);
            final db = SafeFirestoreValue.timestamp(b['createdAt']) ?? DateTime(0);
            return da.compareTo(db);
          });
      } catch (e2) {
        debugPrint('❌ [VarianceAnalysisService] Stocktakes fallback failed: $e2');
      }
    }

    final openingCounts =
        _latestStocktakeCounts(stocktakes, beforeOrAt: startDate);
    final closingCounts = _latestStocktakeCounts(
      stocktakes,
      afterOrAt: startDate,
      beforeOrAt: endDate,
    );

    // Index movements by ingredientId
    final movementsByIngredient = <String, List<Map<String, dynamic>>>{};
    for (final data in movementsList) {
      final ingId = (data['ingredientId'] ?? '').toString();
      if (ingId.isEmpty) continue;
      movementsByIngredient.putIfAbsent(ingId, () => []).add(data);
    }

    // 4. Compute variance for each ingredient
    final results = <StockVariance>[];

    for (final ingDoc in ingDocs) {
      final ingData = ingDoc.data();
      final ingId = ingDoc.id;
      final ingName = (ingData['name'] ?? '').toString();
      final ingUnit = (ingData['unit'] ?? '').toString();
      final branchStocks =
          ingData['branchStocks'] as Map<String, dynamic>? ?? {};
      final currentStock = SafeFirestoreValue.number(
        branchStocks.containsKey(branchId) ? branchStocks[branchId] : 0.0,
        fallback: 0.0,
      );

      final movements = movementsByIngredient[ingId] ?? [];

      // Categorize movements
      double purchases = 0, transfersIn = 0, posDeductions = 0;
      double transfersOut = 0, wasteLogged = 0, transitShrinkage = 0, manualAdjustments = 0;
      double stocktakeAdjustments = 0;

      for (final m in movements) {
        final type = (m['movementType'] ?? m['type'] ?? '').toString();
        final qty = SafeFirestoreValue.number(m['quantity'], fallback: 0.0);

        switch (type) {
          case 'receiving':
            purchases += qty.abs();
            break;
          case 'transfer_in':
          case 'dish_transfer_in':
            transfersIn += qty.abs();
            break;
          case 'order_deduction':
          case 'production_consumption':
          case 'bulk_order_raw_consumption':
          case 'bulk_order_dish_consumption':
          case 'bulk_order_fulfillment':
            posDeductions += qty.abs();
            break;
          case 'order_restoration':
            posDeductions -= qty.abs();
            break;
          case 'production_output':
            purchases += qty.abs();
            break;
          case 'transfer_out':
          case 'dish_transfer_out':
            transfersOut += qty.abs();
            break;
          case 'transfer_cancelled_return':
          case 'dish_transfer_cancelled_return':
            if (qty > 0) {
              transfersIn += qty.abs();
            } else {
              transfersOut += qty.abs();
            }
            break;
          case 'waste':
          case 'waste_writeoff':
          case 'waste_dish_ingredient':
            wasteLogged += qty.abs();
            break;
          case 'waste_rollback':
            wasteLogged = (wasteLogged - qty.abs()).clamp(0.0, double.infinity);
            break;
          case 'transfer_in_shrinkage':
            transitShrinkage += qty.abs();
            break;
          case 'manual_adjustment':
            manualAdjustments += qty;
            break;
          case 'stocktake':
            stocktakeAdjustments += qty;
            break;
          case 'transfer_rollback':
          case 'dish_transfer_rollback':
          case 'transfer_rollback_in':
          case 'transfer_rollback_out':
            if (qty > 0) {
              transfersIn += qty.abs();
            } else {
              transfersOut += qty.abs();
            }
            break;
        }
      }

      final unitCost = SafeFirestoreValue.number(
        ingData['costPerUnit'] ?? ingData['unitCost'],
        fallback: 0.0,
      );

      final netMovement = purchases +
          transfersIn +
          manualAdjustments +
          stocktakeAdjustments -
          posDeductions -
          transfersOut -
          wasteLogged -
          transitShrinkage;
      final rawOpening = openingCounts[ingId] ?? (currentStock - netMovement);
      final openingStock = rawOpening.isFinite ? rawOpening : 0.0;

      final rawTheoretical = openingStock +
          purchases +
          transfersIn -
          posDeductions -
          transfersOut -
          wasteLogged -
          transitShrinkage +
          manualAdjustments;
      final theoreticalClosing = rawTheoretical.isFinite ? rawTheoretical : 0.0;

      final rawActual = closingCounts[ingId] ?? currentStock;
      final actualClosing = rawActual.isFinite ? rawActual : 0.0;
      final rawVariance = actualClosing - theoreticalClosing;
      final variance = rawVariance.isFinite ? rawVariance : 0.0;

      double variancePercent = 0.0;
      if (theoreticalClosing.abs() > 0.0001) {
        final calc = (variance / theoreticalClosing.abs()) * 100;
        variancePercent = calc.isFinite ? calc : 0.0;
      } else if (variance > 0) {
        variancePercent = 100.0;
      } else if (variance < 0) {
        variancePercent = -100.0;
      }

      // Root Cause Attribution (Theft vs. Over-portioning vs. Spoilage/Waste)
      String primaryCause = 'acceptable';
      double unexplainedQty = 0.0;
      final knownLoss = wasteLogged + transitShrinkage;

      if (variance < -0.001) {
        unexplainedQty = variance.abs();
        final isHighValue = unitCost >= 25.0; // Meats, saffron, bulk oils, dairy
        final hasActiveSales = posDeductions > 0;

        // If high sales volume with moderate 5-20% drift -> Over-portioning
        // If variance is substantial on high-value items without proportional sales -> Theft / Unrecorded
        if (hasActiveSales && unexplainedQty <= (posDeductions * 0.20)) {
          primaryCause = 'over_portioning';
        } else if (wasteLogged > 0 && unexplainedQty <= wasteLogged) {
          primaryCause = 'spoilage_waste';
        } else if (isHighValue || unexplainedQty > (posDeductions * 0.20)) {
          primaryCause = 'theft_or_unrecorded';
        } else {
          primaryCause = 'unexplained_loss';
        }
      } else if (variance > 0.001) {
        primaryCause = 'surplus_or_unrecorded_receipt';
      } else if (wasteLogged > (posDeductions * 0.10) && wasteLogged > 0) {
        primaryCause = 'spoilage_waste';
      }

      final hasPhysicalClosing = closingCounts.containsKey(ingId);

      results.add(StockVariance(
        ingredientId: ingId,
        ingredientName: ingName,
        unit: ingUnit,
        branchId: branchId,
        openingStock: openingStock,
        purchases: purchases,
        transfersIn: transfersIn,
        posDeductions: posDeductions,
        transfersOut: transfersOut,
        wasteLogged: wasteLogged,
        transitShrinkage: transitShrinkage,
        manualAdjustments: manualAdjustments,
        theoreticalClosing: theoreticalClosing,
        actualClosing: actualClosing,
        variance: variance,
        variancePercent: variancePercent,
        isClosingEstimated: !hasPhysicalClosing,
        unitCost: unitCost,
        knownLossQty: knownLoss,
        unexplainedVarianceQty: unexplainedQty,
        unexplainedVarianceValue: unexplainedQty * unitCost,
        primaryLeakageCause: primaryCause,
      ));
    }

    // Sort by absolute variance percentage descending (worst first)
    results.sort(
        (a, b) => b.variancePercent.abs().compareTo(a.variancePercent.abs()));
    return results;
  }

  /// Get variance summary statistics for a branch.
  Future<Map<String, dynamic>> getVarianceSummary({
    required String branchId,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final report = await getVarianceReport(
      branchId: branchId,
      startDate: startDate,
      endDate: endDate,
    );

    final critical =
        report.where((v) => v.varianceCategory == 'critical').length;
    final concerning =
        report.where((v) => v.varianceCategory == 'concerning').length;
    final warning = report.where((v) => v.varianceCategory == 'warning').length;
    final acceptable =
        report.where((v) => v.varianceCategory == 'acceptable').length;

    final theftCount =
        report.where((v) => v.primaryLeakageCause == 'theft_or_unrecorded').length;
    final overPortioningCount =
        report.where((v) => v.primaryLeakageCause == 'over_portioning').length;
    final spoilageCount =
        report.where((v) => v.primaryLeakageCause == 'spoilage_waste').length;

    final totalVarianceValue = report.fold<double>(
      0.0,
      (runningSum, v) =>
          runningSum +
          (v.variance.isFinite ? v.variance.abs() * v.unitCost : 0.0),
    );
    final totalUnexplainedLossValue = report.fold<double>(
        0.0, (runningSum, v) => runningSum + v.unexplainedVarianceValue);
    final totalKnownLossQty = report.fold<double>(
        0.0, (runningSum, v) => runningSum + v.knownLossQty);

    final avgVariancePercent = report.isEmpty
        ? 0.0
        : (report.fold<double>(
                0.0, (runningSum, v) => runningSum + (v.variancePercent.isFinite ? v.variancePercent.abs() : 0.0)) /
            report.length);
    final safeAvgVariancePercent = avgVariancePercent.isFinite ? avgVariancePercent : 0.0;

    return {
      'totalItems': report.length,
      'critical': critical,
      'concerning': concerning,
      'warning': warning,
      'acceptable': acceptable,
      'theftCount': theftCount,
      'overPortioningCount': overPortioningCount,
      'spoilageCount': spoilageCount,
      'totalVarianceValue': totalVarianceValue,
      'totalUnexplainedLossValue': totalUnexplainedLossValue,
      'totalKnownLossQty': totalKnownLossQty,
      'avgVariancePercent': safeAvgVariancePercent,
      'report': report,
    };
  }

  Map<String, double> _latestStocktakeCounts(
    List<Map<String, dynamic>> stocktakes, {
    DateTime? afterOrAt,
    required DateTime beforeOrAt,
  }) {
    Map<String, dynamic>? latest;
    for (final stocktake in stocktakes) {
      final createdAt = SafeFirestoreValue.timestamp(stocktake['createdAt']);
      if (createdAt == null) continue;
      if (createdAt.isAfter(beforeOrAt)) continue;
      if (afterOrAt != null && createdAt.isBefore(afterOrAt)) continue;
      latest = stocktake;
    }
    if (latest == null) return const {};
    final counts = <String, double>{};
    for (final raw in latest['items'] as List? ?? const []) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      final ingredientId = (item['ingredientId'] ?? '').toString();
      if (ingredientId.isEmpty) continue;
      counts[ingredientId] = SafeFirestoreValue.number(
        item['actualCount'] ?? item['count'],
        fallback: 0.0,
      );
    }
    return counts;
  }
}
