import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/pos/cash_denomination_breakdown.dart';

void main() {
  group('CashDenominationBreakdown (QAR)', () {
    test('Matches Chowking paper slip example exactly (1,000.00 QAR)', () {
      // From uploaded Chowking Cashier's Breakdown slip (15-11-26):
      // 100x2 = 200, 50x14 = 700, 10x7 = 70, 5x3 = 15, 1x15 = 15 => 1000 QAR
      final breakdown = CashDenominationBreakdown.fromCounts({
        '100': 2,
        '50': 14,
        '10': 7,
        '5': 3,
        '1': 15,
      });

      expect(breakdown.lineTotal(100), 200.0);
      expect(breakdown.lineTotal(50), 700.0);
      expect(breakdown.lineTotal(10), 70.0);
      expect(breakdown.lineTotal(5), 15.0);
      expect(breakdown.lineTotal(1), 15.0);
      expect(breakdown.totalPieces, 41);
      expect(breakdown.grandTotal, 1000.0);
    });

    test('Handles 0.50 and 0.25 dirham coins with zero floating-point drift', () {
      var b = CashDenominationBreakdown.empty();
      b = b.copyWithCount(0.50, 3); // 1.50
      b = b.copyWithCount(0.25, 3); // 0.75
      b = b.copyWithCount(200, 1); // 200.00
      b = b.copyWithCount(500, 1); // 500.00

      expect(b.grandTotal, 702.25);
      expect(b.totalPieces, 8);
    });

    test('Serialization round-trip preserves non-zero counts and clamps negatives', () {
      final original = CashDenominationBreakdown.fromCounts({
        '500': 2,
        '50': -4, // clamped to 0
        '0.50': 5,
      });
      final map = original.toMap();
      expect(map.containsKey('50'), isFalse);
      expect(map['500'], 2);
      expect(map['0.50'], 5);

      final restored = CashDenominationBreakdown.fromMap(map)!;
      expect(restored.grandTotal, 1002.50);
      expect(restored.totalPieces, 7);
    });
  });
}
