import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/inventory/purchase_order_service.dart';

void main() {
  group('PurchaseOrderService.maxSequenceNumberFromDocs', () {
    test('returns 0 when no documents match prefix', () {
      final maxN = PurchaseOrderService.maxSequenceNumberFromDocs(
        docs: const [
          {'requestNumber': 'PR-202611-009'},
          {'poNumber': 'PO-202612-004'},
        ],
        numberField: 'requestNumber',
        prefix: 'PR-202612-',
      );
      expect(maxN, 0);
    });

    test('scans requestNumber and legacy poNumber fallback for PR sequences', () {
      final maxN = PurchaseOrderService.maxSequenceNumberFromDocs(
        docs: const [
          {'requestNumber': 'PR-202612-001'},
          {'requestNumber': 'PR-202612-012'},
          {'poNumber': 'PR-202612-015'},
          {'requestNumber': 'PR-202612-bad'},
        ],
        numberField: 'requestNumber',
        prefix: 'PR-202612-',
      );
      expect(maxN, 15);
    });

    test('scans poNumber strictly for PO sequences', () {
      final maxN = PurchaseOrderService.maxSequenceNumberFromDocs(
        docs: const [
          {'poNumber': 'PO-202612-003'},
          {'requestNumber': 'PO-202612-099'},
          {'poNumber': 'PO-202612-007'},
        ],
        numberField: 'poNumber',
        prefix: 'PO-202612-',
      );
      expect(maxN, 7);
    });
  });
}
