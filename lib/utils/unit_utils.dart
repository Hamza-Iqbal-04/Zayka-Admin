class UnitUtils {
  static const double _zeroEpsilon = 0.000000001;

  static const List<String> approvedUnits = [
    'kg',
    'g',
    'L',
    'mL',
    'pieces',
    'dozen',
    'bunch',
  ];

  static String normalize(String? raw) {
    final value = (raw ?? '')
        .trim()
        .replaceAll('.', '')
        .replaceAll(RegExp(r'\s+'), '')
        .toLowerCase();
    switch (value) {
      case 'kg':
      case 'kgs':
      case 'kilogram':
      case 'kilograms':
        return 'kg';
      case 'g':
      case 'gm':
      case 'gms':
      case 'gram':
      case 'grams':
        return 'g';
      case 'l':
      case 'ltr':
      case 'ltrs':
      case 'liter':
      case 'liters':
      case 'litre':
      case 'litres':
        return 'L';
      case 'ml':
      case 'milliliter':
      case 'milliliters':
      case 'millilitre':
      case 'millilitres':
        return 'mL';
      case 'piece':
      case 'pieces':
      case 'pc':
      case 'pcs':
      case 'unit':
      case 'units':
        return 'pieces';
      case 'dozen':
      case 'dozens':
      case 'dz':
        return 'dozen';
      case 'bunch':
      case 'bunches':
        return 'bunch';
      default:
        return '';
    }
  }

  static bool isApproved(String? unit) => normalize(unit).isNotEmpty;

  static String family(String? unit) {
    switch (normalize(unit)) {
      case 'kg':
      case 'g':
        return 'mass';
      case 'L':
      case 'mL':
        return 'volume';
      case 'pieces':
      case 'dozen':
        return 'count';
      case 'bunch':
        return 'bunch';
      default:
        return '';
    }
  }

  static bool areCompatible(String? fromUnit, String? toUnit) {
    final from = normalize(fromUnit);
    final to = normalize(toUnit);
    if (from.isEmpty || to.isEmpty) return false;
    return from == to || family(from) == family(to);
  }

  /// Returns stock units contained in one purchase unit.
  ///
  /// Example: purchase `kg`, stock `g` returns 1000. A vendor price of QAR 5/kg
  /// is therefore QAR 0.005/g.
  static double? conversionFactorToStockUnit({
    required String? purchaseUnit,
    required String? stockUnit,
  }) {
    final purchase = normalize(purchaseUnit);
    final stock = normalize(stockUnit);
    if (purchase.isEmpty || stock.isEmpty) return null;
    if (purchase == stock) return 1.0;
    if (!areCompatible(purchase, stock)) return null;
    if (purchase == 'kg' && stock == 'g') return 1000.0;
    if (purchase == 'g' && stock == 'kg') return 0.001;
    if (purchase == 'L' && stock == 'mL') return 1000.0;
    if (purchase == 'mL' && stock == 'L') return 0.001;
    if (purchase == 'dozen' && stock == 'pieces') return 12.0;
    if (purchase == 'pieces' && stock == 'dozen') return 1.0 / 12.0;
    return null;
  }

  static String describeCompatibleUnits(String? stockUnit) {
    switch (family(stockUnit)) {
      case 'mass':
        return 'kg or g';
      case 'volume':
        return 'L or mL';
      case 'count':
        return 'pieces or dozen';
      case 'bunch':
        return 'bunch';
      default:
        return approvedUnits.join(', ');
    }
  }

  static String formatQuantity(
    num? rawValue,
    String? rawUnit, {
    bool signed = false,
    bool compactMetric = true,
  }) {
    var value = (rawValue ?? 0).toDouble();
    if (!value.isFinite || value.abs() < _zeroEpsilon) value = 0;

    var unit = normalize(rawUnit);
    if (unit.isEmpty) unit = (rawUnit ?? '').trim();

    var displayValue = value;
    var displayUnit = unit;
    if (compactMetric && value != 0) {
      final absValue = value.abs();
      if (unit == 'kg' && absValue < 1) {
        displayValue = value * 1000;
        displayUnit = 'g';
      } else if (unit == 'L' && absValue < 1) {
        displayValue = value * 1000;
        displayUnit = 'mL';
      }
    }

    final formatted = _formatNumber(displayValue);
    final sign = signed && displayValue > 0 ? '+' : '';
    final suffix = displayUnit.isEmpty ? '' : ' $displayUnit';
    return '$sign$formatted$suffix';
  }

  static String _formatNumber(double value) {
    if (!value.isFinite || value.abs() < _zeroEpsilon) return '0';
    final absValue = value.abs();
    final decimals = absValue >= 100
        ? 1
        : absValue >= 1
            ? 2
            : absValue >= 0.01
                ? 3
                : 6;
    return value
        .toStringAsFixed(decimals)
        .replaceFirst(RegExp(r'\.?0+$'), '');
  }
}
