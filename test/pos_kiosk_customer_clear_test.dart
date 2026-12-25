import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_service.dart';

void main() {
  group('PosService customer reset and clearCustomer', () {
    test('clearCustomer resets name, phone, and email to Walk-in Customer', () {
      final pos = PosService();
      pos.setCustomer(
        'Kiosk Customer',
        phone: '+97455512345',
        email: 'kiosk@example.com',
      );
      pos.setDeliveryDetails(
        address: 'West Bay Tower',
        buildingSuite: 'Apt 12',
        fee: 10.0,
      );

      pos.clearCustomer();
      expect(pos.customerName, 'Walk-in Customer');
      expect(pos.customerPhone, isNull);
      expect(pos.customerEmail, isNull);
      // Delivery details preserved unless requested
      expect(pos.deliveryAddress, 'West Bay Tower');

      pos.setCustomer('Delivery Guest', phone: '+97455598765');
      pos.clearCustomer(includeDeliveryDetails: true);
      expect(pos.customerName, 'Walk-in Customer');
      expect(pos.customerPhone, isNull);
      expect(pos.customerEmail, isNull);
      expect(pos.deliveryAddress, isNull);
      expect(pos.deliveryBuildingSuite, isNull);
      expect(pos.deliveryFee, 0.0);
    });

    test('switching order type after loading an order clears stuck customer details', () {
      final pos = PosService();
      pos.restoreCartState(
        items: const [],
        orderType: PosOrderType.takeaway,
        customerName: 'Kiosk Customer',
        customerPhone: '+97455512345',
        customerEmail: 'kiosk@example.com',
        orderDiscount: 0,
        orderNotes: '',
        existingOrderId: 'kiosk_order_1',
      );

      expect(pos.customerName, 'Kiosk Customer');
      expect(pos.customerPhone, '+97455512345');

      pos.setOrderType(PosOrderType.delivery);
      expect(pos.existingOrderId, isNull);
      expect(pos.customerName, 'Walk-in Customer');
      expect(pos.customerPhone, isNull);
      expect(pos.customerEmail, isNull);

      pos.setOrderType(PosOrderType.dineIn);
      expect(pos.customerName, 'Walk-in Customer');
      expect(pos.customerPhone, isNull);
    });
  });
}
