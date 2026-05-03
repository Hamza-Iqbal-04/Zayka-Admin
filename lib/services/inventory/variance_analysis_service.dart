import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../Models/inventory/stock_status.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// VARIANCE ANALYSIS SERVICE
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

  /// Compute variance report for all ingredients at a branch over a date range.
  Future<List<StockVariance>> getVarianceReport({
    required String branchId,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    // 1. Fetch all active ingredients for this branch
    final ingSnap = await _ingredientsCol
        .where('isActive', isEqualTo: true)
        .where('branchIds', arrayContains: branchId)
        .get();

    if (ingSnap.docs.isEmpty) return [];

    // 2. Fetch all movements for this branch in the date range
    final movSnap = await _movementsCol
        .where('branchIds', arrayContains: branchId)
        .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(startDate))
        .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(endDate))
        .get();

    // Index movements by ingredientId
    final movementsByIngredient = <String, List<Map<String, dynamic>>>{};
    for (final doc in movSnap.docs) {
      final data = doc.data();
      final ingId = (data['ingredientId'] ?? '').toString();
      if (ingId.isEmpty) continue;
      movementsByIngredient.putIfAbsent(ingId, () => []).add(data);
    }

    // 3. Compute variance for each ingredient
    final results = <StockVariance>[];

    for (final ingDoc in ingSnap.docs) {
      final ingData = ingDoc.data();
      final ingId = ingDoc.id;
      final ingName = (ingData['name'] ?? '').toString();
      final ingUnit = (ingData['unit'] ?? '').toString();
      final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
      final currentStock = (branchStocks[branchId] as num?)?.toDouble() ?? 0.0;

      final movements = movementsByIngredient[ingId] ?? [];

      // Categorize movements
      double purchases = 0, transfersIn = 0, posDeductions = 0;
      double transfersOut = 0, wasteLogged = 0, manualAdjustments = 0;

      for (final m in movements) {
        final type = (m['movementType'] ?? '').toString();
        final qty = (m['quantity'] as num?)?.toDouble() ?? 0;

        switch (type) {
          case 'receiving':
            purchases += qty.abs();
            break;
          case 'transfer_in':
          case 'dish_transfer_in':
            transfersIn += qty.abs();
            break;
          case 'order_deduction':
            posDeductions += qty.abs();
            break;
          case 'transfer_out':
          case 'dish_transfer_out':
            transfersOut += qty.abs();
            break;
          case 'waste':
            wasteLogged += qty.abs();
            break;
          case 'manual_adjustment':
          case 'stocktake':
            manualAdjustments += qty; // Signed: positive = add, negative = remove
            break;
          case 'transfer_rollback_in':
            transfersIn += qty.abs();
            break;
          case 'transfer_rollback_out':
            transfersOut += qty.abs();
            break;
          case 'order_restoration':
            posDeductions -= qty.abs(); // Restoration reduces deductions
            break;
        }
      }

      // Opening stock = Current − all net movements in the period
      // Net movement = purchases + transfersIn + manualAdjustments − posDeductions − transfersOut − wasteLogged
      final netMovement = purchases + transfersIn + manualAdjustments
          - posDeductions - transfersOut - wasteLogged;
      final openingStock = currentStock - netMovement;

      // Theoretical closing = opening + all expected flows
      final theoreticalClosing = openingStock + purchases + transfersIn
          - posDeductions - transfersOut - wasteLogged + manualAdjustments;

      // Actual closing = current stock from Firestore
      final actualClosing = currentStock;
      final variance = actualClosing - theoreticalClosing;
      final variancePercent = theoreticalClosing != 0
          ? (variance / theoreticalClosing) * 100
          : (variance == 0 ? 0.0 : 100.0);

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
        manualAdjustments: manualAdjustments,
        theoreticalClosing: theoreticalClosing,
        actualClosing: actualClosing,
        variance: variance,
        variancePercent: variancePercent,
      ));
    }

    // Sort by absolute variance percentage descending (worst first)
    results.sort((a, b) => b.variancePercent.abs().compareTo(a.variancePercent.abs()));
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

    final critical = report.where((v) => v.varianceCategory == 'critical').length;
    final concerning = report.where((v) => v.varianceCategory == 'concerning').length;
    final warning = report.where((v) => v.varianceCategory == 'warning').length;
    final acceptable = report.where((v) => v.varianceCategory == 'acceptable').length;

    final totalVarianceValue = report.fold<double>(0, (sum, v) => sum + v.variance.abs());
    final avgVariancePercent = report.isEmpty
        ? 0.0
        : report.fold<double>(0, (sum, v) => sum + v.variancePercent.abs()) / report.length;

    return {
      'totalItems': report.length,
      'critical': critical,
      'concerning': concerning,
      'warning': warning,
      'acceptable': acceptable,
      'totalVarianceValue': totalVarianceValue,
      'avgVariancePercent': avgVariancePercent,
      'report': report,
    };
  }
}
