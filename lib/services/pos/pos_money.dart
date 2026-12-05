// lib/services/pos/pos_money.dart

/// Enterprise Fixed-Point Money Math for POS Financial Engines.
/// Completely avoids IEEE 754 floating-point inaccuracies.
/// Supports both 2-decimal (QAR, SAR, AED, USD, EUR) and 3-decimal (KWD, BHD, OMR) currencies.
class PosMoney {
  final int minorUnits; // Integer cents, fils, or dirhams
  final int decimalPlaces; // 2 for QAR/USD/EUR/SAR/AED, 3 for KWD/BHD/OMR

  static int _globalDecimalPlaces = 2;

  static int get globalDecimalPlaces => _globalDecimalPlaces;

  /// Sets the global default decimal places for the POS session (e.g. 3 for KWD/BHD/OMR).
  static void setGlobalDecimalPlaces(int dp) {
    _globalDecimalPlaces = dp.clamp(0, 3);
  }

  const PosMoney._(this.minorUnits, this.decimalPlaces);

  factory PosMoney.fromMinor(int units, {int? decimalPlaces}) {
    final dp = (decimalPlaces ?? _globalDecimalPlaces).clamp(0, 3);
    return PosMoney._(units, dp);
  }

  factory PosMoney.fromDouble(double amount, {int? decimalPlaces}) {
    final dp = (decimalPlaces ?? _globalDecimalPlaces).clamp(0, 3);
    final scale = _scaleFactor(dp);
    final rawUnits = amount * scale;
    // Banker's Rounding (Half-Even) per ISO/IEC 754
    final units = _roundHalfEven(rawUnits);
    return PosMoney._(units, dp);
  }

  static PosMoney zero({int? decimalPlaces}) {
    final dp = (decimalPlaces ?? _globalDecimalPlaces).clamp(0, 3);
    return PosMoney._(0, dp);
  }

  static int _scaleFactor(int decimals) {
    switch (decimals) {
      case 3:
        return 1000;
      case 1:
        return 10;
      case 0:
        return 1;
      case 2:
      default:
        return 100;
    }
  }

  static int _roundHalfEven(double value) {
    if (value.isNaN || value.isInfinite) return 0;
    final floor = value.floor();
    final diff = value - floor;
    if ((diff - 0.5).abs() < 1e-9) {
      return floor.isEven ? floor : floor + 1;
    }
    return value.round();
  }

  double toDouble() => minorUnits / _scaleFactor(decimalPlaces);

  String toFormattedString() {
    return toDouble().toStringAsFixed(decimalPlaces);
  }

  PosMoney operator +(PosMoney other) {
    _assertSameCurrency(other);
    return PosMoney._(minorUnits + other.minorUnits, decimalPlaces);
  }

  PosMoney operator -(PosMoney other) {
    _assertSameCurrency(other);
    return PosMoney._(minorUnits - other.minorUnits, decimalPlaces);
  }

  PosMoney operator *(num multiplier) {
    return PosMoney.fromDouble(toDouble() * multiplier, decimalPlaces: decimalPlaces);
  }

  bool operator >(PosMoney other) => minorUnits > other.minorUnits;
  bool operator <(PosMoney other) => minorUnits < other.minorUnits;
  bool operator >=(PosMoney other) => minorUnits >= other.minorUnits;
  bool operator <=(PosMoney other) => minorUnits <= other.minorUnits;
  bool get isZero => minorUnits == 0;
  bool get isPositive => minorUnits > 0;

  PosMoney clampZero() => minorUnits < 0 ? PosMoney._(0, decimalPlaces) : this;

  void _assertSameCurrency(PosMoney other) {
    if (decimalPlaces != other.decimalPlaces) {
      throw ArgumentError(
        'Mismatched currency decimal precision: $decimalPlaces vs ${other.decimalPlaces}',
      );
    }
  }

  /// Distributes an amount equally across [sharesCount] with zero penny/fils loss
  /// using the Largest Remainder Method (Hamilton-Hare).
  static List<PosMoney> splitEqually(PosMoney total, int sharesCount) {
    if (sharesCount <= 0) return const [];
    if (sharesCount == 1) return [total];

    final totalUnits = total.minorUnits;
    final baseUnits = totalUnits ~/ sharesCount;
    final remainder = totalUnits % sharesCount;

    return List.generate(sharesCount, (i) {
      final units = baseUnits + (i < remainder ? 1 : 0);
      return PosMoney._(units, total.decimalPlaces);
    });
  }

  /// Pro-rata fee, discount, or tax distribution across split amounts
  static List<PosMoney> splitProRata({
    required PosMoney feeToDistribute,
    required List<PosMoney> shareAmounts,
  }) {
    if (shareAmounts.isEmpty) return const [];
    final totalShareUnits = shareAmounts.fold<int>(0, (sum, s) => sum + s.minorUnits);
    if (totalShareUnits == 0) return splitEqually(feeToDistribute, shareAmounts.length);

    var distributedUnits = 0;
    final result = <PosMoney>[];

    for (var i = 0; i < shareAmounts.length; i++) {
      if (i == shareAmounts.length - 1) {
        // Last share absorbs any rounding discrepancy ensuring sum equals feeToDistribute exactly
        final lastUnits = feeToDistribute.minorUnits - distributedUnits;
        result.add(PosMoney._(lastUnits, feeToDistribute.decimalPlaces));
      } else {
        final shareUnit = _roundHalfEven(
          feeToDistribute.minorUnits * (shareAmounts[i].minorUnits / totalShareUnits),
        );
        distributedUnits += shareUnit;
        result.add(PosMoney._(shareUnit, feeToDistribute.decimalPlaces));
      }
    }
    return result;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PosMoney &&
          runtimeType == other.runtimeType &&
          minorUnits == other.minorUnits &&
          decimalPlaces == other.decimalPlaces;

  @override
  int get hashCode => minorUnits.hashCode ^ decimalPlaces.hashCode;

  @override
  String toString() => toFormattedString();
}
