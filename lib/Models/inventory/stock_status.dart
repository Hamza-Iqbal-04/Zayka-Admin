/// ═══════════════════════════════════════════════════════════════════════════
/// STOCK STATUS & BREAKDOWN MODELS
/// ═══════════════════════════════════════════════════════════════════════════
/// Industry-grade stock visibility data classes used across the inventory
/// management system to provide real-time stock status breakdowns per branch.
/// ═══════════════════════════════════════════════════════════════════════════
library;

/// Represents a full stock breakdown for a single ingredient at a single branch.
class StockBreakdown {
  final String branchId;
  final String branchName;
  final double onHand;
  final double reserved;
  final double inTransit;
  final double
      available; // usable - reserved for perishables, onHand - reserved otherwise
  final double usable;
  final double expired;
  final double unknownExpiry;
  final double expiringSoon;
  final double parLevel;
  final double reorderPoint; // minThreshold
  final StockStatus status;

  const StockBreakdown({
    required this.branchId,
    this.branchName = '',
    required this.onHand,
    this.reserved = 0.0,
    this.inTransit = 0.0,
    required this.available,
    double? usable,
    this.expired = 0.0,
    this.unknownExpiry = 0.0,
    this.expiringSoon = 0.0,
    this.parLevel = 0.0,
    this.reorderPoint = 0.0,
    required this.status,
  }) : usable = usable ?? available;

  /// Compute the reorder quantity needed to reach PAR level (or reorder point if PAR is not set).
  /// Returns 0 if stock is already at or above target level.
  double get reorderSuggestion {
    final target = parLevel > 0 ? parLevel : reorderPoint;
    if (target <= 0) return 0;
    final deficit = target - (available + inTransit);
    return deficit > 0 ? deficit : 0;
  }

  /// How much of PAR level is currently fulfilled (0.0 – 1.0+).
  double get parFillRatio =>
      parLevel > 0 ? (available / parLevel).clamp(0.0, 2.0) : 1.0;

  /// Urgency score for sorting (higher = more urgent). 0–100 scale.
  int get urgencyScore {
    if (status == StockStatus.outOfStock) return 100;
    if (status == StockStatus.critical) return 85;
    if (status == StockStatus.low) return 60;
    if (status == StockStatus.belowPar) return 40;
    return 0;
  }

  @override
  String toString() =>
      'StockBreakdown($branchName: $available avail, status=$status)';
}

/// Enumerated stock health status.
enum StockStatus {
  outOfStock, // onHand <= 0
  critical, // onHand > 0, available <= 0 (all reserved)
  low, // available <= reorderPoint (minThreshold)
  belowPar, // available > reorderPoint but < parLevel
  normal, // available >= parLevel
  overstocked, // available > parLevel * 1.5
}

/// Extension for display helpers.
extension StockStatusDisplay on StockStatus {
  String get label {
    switch (this) {
      case StockStatus.outOfStock:
        return 'OUT OF STOCK';
      case StockStatus.critical:
        return 'CRITICAL';
      case StockStatus.low:
        return 'LOW STOCK';
      case StockStatus.belowPar:
        return 'BELOW PAR';
      case StockStatus.normal:
        return 'NORMAL';
      case StockStatus.overstocked:
        return 'OVERSTOCKED';
    }
  }

  /// For color-coding in UI (returns index into a color palette).
  int get severityIndex {
    switch (this) {
      case StockStatus.outOfStock:
        return 0;
      case StockStatus.critical:
        return 1;
      case StockStatus.low:
        return 2;
      case StockStatus.belowPar:
        return 3;
      case StockStatus.normal:
        return 4;
      case StockStatus.overstocked:
        return 5;
    }
  }
}

/// Aggregated network stock for an ingredient across all branches.
class NetworkStockSummary {
  final String ingredientId;
  final String ingredientName;
  final String category;
  final String unit;
  final double costPerUnit;
  final double totalOnHand;
  final double totalReserved;
  final double totalInTransit;
  final double totalAvailable;
  final Map<String, StockBreakdown> perBranch;
  final StockStatus worstStatus;

  const NetworkStockSummary({
    required this.ingredientId,
    required this.ingredientName,
    required this.category,
    required this.unit,
    required this.costPerUnit,
    required this.totalOnHand,
    required this.totalReserved,
    required this.totalInTransit,
    required this.totalAvailable,
    required this.perBranch,
    required this.worstStatus,
  });

  double get totalValue => totalOnHand * costPerUnit;

  /// Number of branches with stock issues (below PAR or worse).
  int get branchesWithIssues => perBranch.values
      .where(
          (b) => b.status.severityIndex <= StockStatus.belowPar.severityIndex)
      .length;
}

/// A reorder suggestion for a specific ingredient at a specific branch.
class ReorderSuggestion {
  final String ingredientId;
  final String ingredientName;
  final String branchId;
  final String branchName;
  final String unit;
  final double currentAvailable;
  final double parLevel;
  final double reorderPoint;
  final double suggestedQuantity;
  final double estimatedCost;
  final StockStatus currentStatus;

  const ReorderSuggestion({
    required this.ingredientId,
    required this.ingredientName,
    required this.branchId,
    this.branchName = '',
    required this.unit,
    required this.currentAvailable,
    required this.parLevel,
    required this.reorderPoint,
    required this.suggestedQuantity,
    required this.estimatedCost,
    required this.currentStatus,
  });
}

/// Production batch model for Central Kitchen raw→finished goods conversion.
class ProductionBatch {
  final String id;
  final String branchId;
  final String branchName;
  final String batchNumber;
  final DateTime productionDate;
  final String status; // 'planned', 'in_progress', 'completed', 'cancelled'
  final List<ProductionInput> inputs;
  final List<ProductionOutput> outputs;
  final String createdBy;
  final DateTime createdAt;
  final String? completedBy;
  final DateTime? completedAt;
  final String? notes;
  final double expectedYield;
  final double actualYield;

  const ProductionBatch({
    required this.id,
    required this.branchId,
    this.branchName = '',
    required this.batchNumber,
    required this.productionDate,
    required this.status,
    required this.inputs,
    required this.outputs,
    required this.createdBy,
    required this.createdAt,
    this.completedBy,
    this.completedAt,
    this.notes,
    this.expectedYield = 0.0,
    this.actualYield = 0.0,
  });

  double get yieldVariance => actualYield > 0 && expectedYield > 0
      ? ((actualYield - expectedYield) / expectedYield) * 100
      : 0.0;

  double get totalInputCost => inputs.fold(0.0, (sum, i) => sum + i.totalCost);

  double get totalOutputValue =>
      outputs.fold(0.0, (sum, o) => sum + o.totalValue);
}

class ProductionInput {
  final String ingredientId;
  final String ingredientName;
  final double plannedQuantity;
  final double actualQuantity;
  final String unit;
  final double costPerUnit;

  const ProductionInput({
    required this.ingredientId,
    required this.ingredientName,
    required this.plannedQuantity,
    this.actualQuantity = 0.0,
    required this.unit,
    required this.costPerUnit,
  });

  double get totalCost =>
      (actualQuantity > 0 ? actualQuantity : plannedQuantity) * costPerUnit;
}

class ProductionOutput {
  final String itemType; // 'ingredient' or 'dish'
  final String itemId;
  final String itemName;
  final double expectedQuantity;
  final double actualQuantity;
  final String unit;
  final double valuePerUnit;

  const ProductionOutput({
    required this.itemType,
    required this.itemId,
    required this.itemName,
    required this.expectedQuantity,
    this.actualQuantity = 0.0,
    required this.unit,
    this.valuePerUnit = 0.0,
  });

  double get totalValue =>
      (actualQuantity > 0 ? actualQuantity : expectedQuantity) * valuePerUnit;
}

/// Variance analysis result for Actual vs Theoretical stock.
class StockVariance {
  final String ingredientId;
  final String ingredientName;
  final String unit;
  final String branchId;
  final double openingStock;
  final double purchases; // PO receiving + direct receiving
  final double transfersIn;
  final double posDeductions;
  final double transfersOut;
  final double wasteLogged;
  final double transitShrinkage;
  final double manualAdjustments;
  final double theoreticalClosing;
  final double actualClosing;
  final double variance; // actual - theoretical
  final double variancePercent;
  final bool isClosingEstimated;

  // Root cause leakage breakdown
  final double unitCost;
  final double knownLossQty;
  final double unexplainedVarianceQty;
  final double unexplainedVarianceValue;
  final String primaryLeakageCause;

  const StockVariance({
    required this.ingredientId,
    required this.ingredientName,
    required this.unit,
    required this.branchId,
    required this.openingStock,
    required this.purchases,
    required this.transfersIn,
    required this.posDeductions,
    required this.transfersOut,
    required this.wasteLogged,
    this.transitShrinkage = 0.0,
    required this.manualAdjustments,
    required this.theoreticalClosing,
    required this.actualClosing,
    required this.variance,
    required this.variancePercent,
    this.isClosingEstimated = false,
    this.unitCost = 0.0,
    this.knownLossQty = 0.0,
    this.unexplainedVarianceQty = 0.0,
    this.unexplainedVarianceValue = 0.0,
    this.primaryLeakageCause = 'acceptable',
  });

  bool get hasSignificantVariance => variancePercent.abs() > 5.0;

  double get stockIn => purchases + transfersIn;
  double get stockOut =>
      posDeductions + transfersOut + wasteLogged + transitShrinkage;
  double get theoreticalStock => theoreticalClosing;
  double get actualStock => actualClosing;

  String get primaryLeakageCauseLabel {
    switch (primaryLeakageCause) {
      case 'theft_or_unrecorded':
        return 'Theft / Unrecorded Loss';
      case 'over_portioning':
        return 'Over-Portioning';
      case 'spoilage_waste':
        return 'Spoilage / Prep Loss';
      case 'surplus_or_unrecorded_receipt':
        return 'Unrecorded Stock Inflow';
      default:
        return 'Within Tolerance';
    }
  }

  String get varianceCategory {
    if (variancePercent.abs() <= 2.0) return 'acceptable';
    if (variancePercent.abs() <= 5.0) return 'warning';
    if (variancePercent.abs() <= 10.0) return 'concerning';
    return 'critical';
  }
}
