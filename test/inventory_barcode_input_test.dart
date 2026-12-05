import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/inventory_barcode_scanner.dart';

void main() {
  group('InventoryBarcodeInput', () {
    test('normalizes scanner whitespace and control characters', () {
      expect(
        InventoryBarcodeInput.normalizeAndValidate(' \t ABC-123 \n'),
        'ABC-123',
      );
      expect(
        InventoryBarcodeInput.normalizeAndValidate('ABC   123'),
        'ABC 123',
      );
    });

    test('rejects empty, too short, too long, and unsafe values', () {
      expect(InventoryBarcodeInput.normalizeAndValidate(''), isNull);
      expect(InventoryBarcodeInput.normalizeAndValidate('12'), isNull);
      expect(
        InventoryBarcodeInput.normalizeAndValidate('A' * 129),
        isNull,
      );
      expect(InventoryBarcodeInput.normalizeAndValidate('<script>'), isNull);
    });

    test('accepts common retail and supplier barcode characters', () {
      expect(
        InventoryBarcodeInput.normalizeAndValidate('8901234567890'),
        '8901234567890',
      );
      expect(
        InventoryBarcodeInput.normalizeAndValidate('PO-ITEM_01/24+A:QAR'),
        'PO-ITEM_01/24+A:QAR',
      );
    });

    test('detects duplicate scans within the configured window', () {
      final firstScan = DateTime(2026, 6, 11, 10, 0, 0);
      expect(
        InventoryBarcodeInput.isDuplicateScan(
          barcode: 'ABC123',
          lastBarcode: 'ABC123',
          lastScannedAt: firstScan,
          now: firstScan.add(const Duration(milliseconds: 500)),
        ),
        isTrue,
      );
      expect(
        InventoryBarcodeInput.isDuplicateScan(
          barcode: 'ABC123',
          lastBarcode: 'ABC123',
          lastScannedAt: firstScan,
          now: firstScan.add(const Duration(seconds: 3)),
        ),
        isFalse,
      );
      expect(
        InventoryBarcodeInput.isDuplicateScan(
          barcode: 'XYZ999',
          lastBarcode: 'ABC123',
          lastScannedAt: firstScan,
          now: firstScan.add(const Duration(milliseconds: 500)),
        ),
        isFalse,
      );
    });
  });
}
