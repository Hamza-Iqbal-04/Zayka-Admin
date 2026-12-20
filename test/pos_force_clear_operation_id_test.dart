import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/force_clear_pin_dialog.dart';
import 'package:mdd/services/pos/pos_service.dart';

void main() {
  group('POS force-clear operation IDs', () {
    test('generates a reusable web-safe ID per branch and table', () {
      final service = PosService();
      addTearDown(service.dispose);

      final first = service.forceClearOperationIdForTesting('branch-a', 'T1');
      final retry = service.forceClearOperationIdForTesting('branch-a', 'T1');
      final otherTable =
          service.forceClearOperationIdForTesting('branch-a', 'T2');

      expect(first, startsWith('force_clear_'));
      expect(first, matches(RegExp(r'^[a-zA-Z0-9_]+$')));
      expect(first, matches(RegExp(r'^force_clear_\d+_[0-9a-f]{16}_')));
      expect(retry, first);
      expect(otherTable, isNot(first));
    });

    test('formats force-clear summary with kitchen-released prepaid orders', () {
      const result = TableForceClearResult(
        ordersClosed: 2,
        paidOrdersCompleted: 1,
        paidOrdersReleasedToKitchen: 1,
        unpaidOrdersCancelled: 1,
        qrSessionsClosed: 1,
        serviceRequestsResolved: 0,
      );

      expect(
        formatForceClearSummary(result, tableName: 'T4'),
        'Table T4 cleared: 1 unpaid cancelled, 1 paid completed, 1 kept in kitchen, 1 QR session(s) closed.',
      );
    });
  });
}
