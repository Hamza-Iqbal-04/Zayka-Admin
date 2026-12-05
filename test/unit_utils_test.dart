import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/unit_utils.dart';

void main() {
  group('UnitUtils.formatQuantity', () {
    test('formats tiny kg movements as grams', () {
      expect(UnitUtils.formatQuantity(-0.004, 'kg', signed: true), '-4 g');
      expect(UnitUtils.formatQuantity(0.004, 'kg', signed: true), '+4 g');
      expect(UnitUtils.formatQuantity(0.0004, 'kg'), '0.4 g');
    });

    test('removes negative zero', () {
      expect(UnitUtils.formatQuantity(-0.0, 'kg', signed: true), '0 kg');
      expect(UnitUtils.formatQuantity(-0.0000000001, 'kg'), '0 kg');
    });

    test('keeps normal stock units readable', () {
      expect(UnitUtils.formatQuantity(4, 'g', signed: true), '+4 g');
      expect(UnitUtils.formatQuantity(1.25, 'L'), '1.25 L');
      expect(UnitUtils.formatQuantity(0.25, 'L'), '250 mL');
      expect(UnitUtils.formatQuantity(3, 'pieces'), '3 pieces');
    });
  });
}
