import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Inventory Large Screen Audit: Math & Layout Logic Tests', () {
    test('Variance percentage handles normal positive stock', () {
      const double systemStock = 100.0;
      const double actual = 90.0;
      const double variance = actual - systemStock; // -10.0

      final variancePct = systemStock.abs() > 0.0001
          ? ((variance / systemStock.abs()) * 100)
          : (variance.abs() > 0.0001 ? 100.0 : 0.0);

      expect(variancePct, closeTo(-10.0, 0.001));
    });

    test('Variance percentage handles zero system stock with physical count found', () {
      const double systemStock = 0.0;
      const double actual = 15.0;
      const double variance = actual - systemStock; // 15.0

      final variancePct = systemStock.abs() > 0.0001
          ? ((variance / systemStock.abs()) * 100)
          : (variance.abs() > 0.0001 ? 100.0 : 0.0);

      // Should indicate 100% discrepancy rather than 0%
      expect(variancePct, equals(100.0));
    });

    test('Variance percentage handles zero system stock with zero actual count', () {
      const double systemStock = 0.0;
      const double actual = 0.0;
      const double variance = actual - systemStock; // 0.0

      final variancePct = systemStock.abs() > 0.0001
          ? ((variance / systemStock.abs()) * 100)
          : (variance.abs() > 0.0001 ? 100.0 : 0.0);

      expect(variancePct, equals(0.0));
    });

    test('Variance percentage handles negative system stock (busy shift deficit)', () {
      const double systemStock = -5.0;
      const double actual = 10.0;
      const double variance = actual - systemStock; // 15.0

      final variancePct = systemStock.abs() > 0.0001
          ? ((variance / systemStock.abs()) * 100)
          : (variance.abs() > 0.0001 ? 100.0 : 0.0);

      // (15.0 / 5.0) * 100 = 300%
      expect(variancePct, closeTo(300.0, 0.001));
    });

    test('Dialog height clamping stays within 768p and 1080p viewports', () {
      // On 768p display (typical tablet or POS terminal)
      const double viewportHeight768 = 768.0;
      final clamped768 = (viewportHeight768 * 0.85).clamp(400.0, 780.0);
      expect(clamped768, lessThan(viewportHeight768));
      expect(clamped768, closeTo(652.8, 0.1));

      // On 1080p display
      const double viewportHeight1080 = 1080.0;
      final clamped1080 = (viewportHeight1080 * 0.85).clamp(400.0, 780.0);
      expect(clamped1080, equals(780.0));

      // On small 480p height display
      const double viewportHeight480 = 480.0;
      final clamped480 = (viewportHeight480 * 0.85).clamp(400.0, 780.0);
      expect(clamped480, equals(408.0));
    });

    test('Table width expansion eliminates trailing gap on 1080p displays', () {
      const double maxWidth = 1920.0;
      const effectiveWidth = maxWidth > 1250 ? maxWidth : 1250.0;
      final name = (effectiveWidth * 0.22).clamp(240.0, 480.0);
      final category = (effectiveWidth * 0.09).clamp(100.0, 160.0);
      final onHand = (effectiveWidth * 0.09).clamp(100.0, 160.0);
      final reserved = (effectiveWidth * 0.08).clamp(90.0, 140.0);
      final available = (effectiveWidth * 0.10).clamp(110.0, 180.0);
      final minThreshold = (effectiveWidth * 0.08).clamp(90.0, 140.0);
      final unitCost = (effectiveWidth * 0.08).clamp(90.0, 140.0);
      final allergens = (effectiveWidth * 0.08).clamp(90.0, 150.0);
      final status = (effectiveWidth * 0.09).clamp(110.0, 170.0);
      final actions = (effectiveWidth * 0.10).clamp(160.0, 220.0);
      final sum = name +
          category +
          onHand +
          reserved +
          available +
          minThreshold +
          unitCost +
          allergens +
          status +
          actions;
      final total = sum > effectiveWidth ? sum : effectiveWidth;
      final remainingGap = total - sum;
      final adjustedName = remainingGap > 0 ? name + remainingGap : name;

      final finalSum = adjustedName +
          category +
          onHand +
          reserved +
          available +
          minThreshold +
          unitCost +
          allergens +
          status +
          actions;

      expect(finalSum, equals(total));
    });
  });
}
