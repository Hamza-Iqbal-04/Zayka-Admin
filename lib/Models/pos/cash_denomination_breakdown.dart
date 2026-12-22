// lib/Models/pos/cash_denomination_breakdown.dart
// Fixed-point QAR note & coin denomination breakdown matching Chowking's
// physical "CASHIER'S BREAKDOWN" slip (500, 200, 100, 50, 10, 5, 1, 0.50, 0.25).

import '../../services/pos/pos_money.dart';

class CashDenominationBreakdown {
  /// Standard Qatar Riyal denominations ordered high-to-low.
  static const List<double> defaultQarDenominations = [
    500.0,
    200.0,
    100.0,
    50.0,
    10.0,
    5.0,
    1.0,
    0.50,
    0.25,
  ];

  /// Denomination key ('500', '200', ..., '0.50', '0.25') -> piece count.
  final Map<String, int> counts;

  const CashDenominationBreakdown._(this.counts);

  factory CashDenominationBreakdown.empty({
    List<double> denominations = defaultQarDenominations,
  }) {
    return CashDenominationBreakdown._({
      for (final d in denominations) keyFor(d): 0,
    });
  }

  factory CashDenominationBreakdown.fromCounts(
    Map<String, int> rawCounts, {
    List<double> denominations = defaultQarDenominations,
  }) {
    final normalized = <String, int>{
      for (final d in denominations) keyFor(d): 0,
    };
    rawCounts.forEach((key, value) {
      final parsed = double.tryParse(key.trim());
      if (parsed != null) {
        normalized[keyFor(parsed)] = value < 0 ? 0 : value;
      }
    });
    return CashDenominationBreakdown._(normalized);
  }

  static String keyFor(double denomination) {
    if ((denomination - denomination.roundToDouble()).abs() < 0.0001) {
      return denomination.round().toString();
    }
    return denomination.toStringAsFixed(2);
  }

  static String labelFor(double denomination) {
    if ((denomination - denomination.roundToDouble()).abs() < 0.0001) {
      return denomination.round().toString();
    }
    return denomination.toStringAsFixed(2);
  }

  static double valueForKey(String key) => double.tryParse(key.trim()) ?? 0.0;

  int countFor(double denomination) => counts[keyFor(denomination)] ?? 0;

  PosMoney lineTotalMoney(double denomination) {
    final qty = countFor(denomination);
    final unit = PosMoney.fromDouble(denomination, decimalPlaces: 2);
    return PosMoney.fromMinor(unit.minorUnits * qty, decimalPlaces: 2);
  }

  double lineTotal(double denomination) => lineTotalMoney(denomination).toDouble();

  PosMoney get totalMoney {
    var total = PosMoney.zero(decimalPlaces: 2);
    counts.forEach((key, qty) {
      if (qty <= 0) return;
      final denom = valueForKey(key);
      if (denom <= 0) return;
      final unit = PosMoney.fromDouble(denom, decimalPlaces: 2);
      total = PosMoney.fromMinor(
        total.minorUnits + (unit.minorUnits * qty),
        decimalPlaces: 2,
      );
    });
    return total;
  }

  double get grandTotal => totalMoney.toDouble();

  int get totalPieces {
    var sum = 0;
    for (final qty in counts.values) {
      if (qty > 0) sum += qty;
    }
    return sum;
  }

  bool get isEmpty => totalPieces == 0;

  CashDenominationBreakdown copyWithCount(double denomination, int count) {
    final next = Map<String, int>.from(counts);
    next[keyFor(denomination)] = count < 0 ? 0 : count;
    return CashDenominationBreakdown._(next);
  }

  /// Ordered entries (high-to-low denomination) for UI and printed receipts.
  List<MapEntry<double, int>> get orderedEntries {
    final keys = counts.keys.toList();
    keys.sort((a, b) => valueForKey(b).compareTo(valueForKey(a)));
    return [
      for (final k in keys) MapEntry(valueForKey(k), counts[k] ?? 0),
    ];
  }

  Map<String, dynamic> toMap() => {
        for (final entry in counts.entries)
          if (entry.value > 0) entry.key: entry.value,
      };

  static CashDenominationBreakdown? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final parsed = <String, int>{};
    raw.forEach((k, v) {
      final key = k?.toString().trim() ?? '';
      if (key.isEmpty) return;
      final qty = v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0;
      if (qty >= 0) parsed[key] = qty;
    });
    if (parsed.isEmpty) return null;
    return CashDenominationBreakdown.fromCounts(parsed);
  }
}
