import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_service.dart';

void main() {
  group('PosCartItem Add-on Calculations', () {
    test('calculates subtotal correctly with no addons and no discount', () {
      final item = PosCartItem(
        productId: 'item_1',
        name: 'Burger',
        price: 25.0,
        quantity: 2,
      );

      expect(item.unitAddonsPrice, 0.0);
      expect(item.unitGrossPrice, 25.0);
      expect(item.subtotal, 50.0);
    });

    test('calculates subtotal correctly with multiple addons', () {
      final item = PosCartItem(
        productId: 'item_1',
        name: 'Burger',
        price: 25.0,
        quantity: 3,
        addons: [
          PosAddon(name: 'Extra Cheese', price: 3.0),
          PosAddon(name: 'Beef Bacon', price: 5.0),
        ],
      );

      // Unit addon total = 3 + 5 = 8.0
      expect(item.unitAddonsPrice, 8.0);
      // Unit gross = 25 + 8 = 33.0
      expect(item.unitGrossPrice, 33.0);
      // Total = 33 * 3 = 99.0
      expect(item.subtotal, 99.0);
    });

    test('applies item-level discount percentage across full unit price including addons', () {
      final item = PosCartItem(
        productId: 'item_1',
        name: 'Gourmet Pizza',
        price: 40.0,
        quantity: 2,
        addons: [
          PosAddon(name: 'Truffle Oil', price: 10.0),
        ],
        discountPercent: 20.0, // 20% discount
      );

      // Unit gross = 40 + 10 = 50.0
      expect(item.unitGrossPrice, 50.0);
      // Gross line total = 50 * 2 = 100.0
      // 20% discount = 20.0
      // Expected subtotal = 80.0
      expect(item.subtotal, 80.0);
    });

    test('serializes toOrderItemMap accurately with total including addons', () {
      final item = PosCartItem(
        productId: 'item_1',
        name: 'Pasta',
        price: 30.0,
        quantity: 1,
        addons: [
          PosAddon(name: 'Garlic Bread', price: 6.0),
        ],
        discountPercent: 10.0,
      );

      final map = item.toOrderItemMap();
      expect(map['price'], 30.0);
      expect(map['quantity'], 1);
      // (30 + 6) * 1 * 0.9 = 32.4
      expect(map['total'], 32.4);
      expect(map['addons'], isNotEmpty);
      expect(map['addons'][0]['name'], 'Garlic Bread');
      expect(map['addons'][0]['price'], 6.0);
    });
  });

  group('PosService Order Normalization with Addons', () {
    test('normalizeOrderDataForPos preserves addon costs in subtotal and total', () {
      final rawOrder = {
        'id': 'order_123',
        'items': [
          {
            'productId': 'dish_1',
            'name': 'Customized Burger',
            'price': 20.0,
            'quantity': 2,
            'addons': [
              {'name': 'Cheddar', 'price': 2.5},
              {'name': 'Jalapenos', 'price': 1.5},
            ],
            // total should be (20 + 4) * 2 = 48.0
          },
          {
            'productId': 'dish_2',
            'name': 'Fries',
            'price': 10.0,
            'quantity': 1,
            'total': 10.0,
          },
        ],
        'discountPercent': 10.0,
      };

      final normalized = PosService.normalizeOrderDataForPos(rawOrder);
      // Expected subtotal = 48.0 + 10.0 = 58.0
      expect(normalized['subtotal'], 58.0);
      // Discount = 58.0 * 10% = 5.8
      expect(normalized['discount'], 5.8);
      // Total = 58.0 - 5.8 = 52.2
      expect(normalized['totalAmount'], 52.2);
    });
  });

  group('PosService Cart Item Merging with Addons', () {
    test('merges quantities when same product has same addons in different order', () {
      final posService = PosService();

      final item1 = PosCartItem(
        productId: 'item_pizza',
        name: 'Custom Pizza',
        price: 35.0,
        quantity: 1,
        addons: [
          PosAddon(name: 'Mushrooms', price: 4.0),
          PosAddon(name: 'Olives', price: 3.0),
        ],
      );

      final item2 = PosCartItem(
        productId: 'item_pizza',
        name: 'Custom Pizza',
        price: 35.0,
        quantity: 2,
        addons: [
          PosAddon(name: 'Olives', price: 3.0),
          PosAddon(name: 'Mushrooms', price: 4.0),
        ],
      );

      posService.addItem(item1);
      expect(posService.cartItems.length, 1);
      expect(posService.cartItems[0].quantity, 1);

      // Adding item2 (same addons in different order) should merge into item1
      posService.addItem(item2);
      expect(posService.cartItems.length, 1);
      expect(posService.cartItems[0].quantity, 3);
      // (35 + 7) * 3 = 126.0
      expect(posService.subtotal, 126.0);
    });

    test('does not merge when addons are different', () {
      final posService = PosService();

      final item1 = PosCartItem(
        productId: 'item_pizza',
        name: 'Custom Pizza',
        price: 35.0,
        quantity: 1,
        addons: [
          PosAddon(name: 'Mushrooms', price: 4.0),
        ],
      );

      final item2 = PosCartItem(
        productId: 'item_pizza',
        name: 'Custom Pizza',
        price: 35.0,
        quantity: 1,
        addons: [
          PosAddon(name: 'Extra Cheese', price: 5.0),
        ],
      );

      posService.addItem(item1);
      posService.addItem(item2);

      expect(posService.cartItems.length, 2);
      expect(posService.cartItems[0].quantity, 1);
      expect(posService.cartItems[1].quantity, 1);
    });
  });

  group('PosService Grand Total with Delivery Fee and Discounts', () {
    test('calculates grandTotal including delivery fee, order discount, and item addons', () {
      final posService = PosService();
      posService.setOrderType(PosOrderType.delivery);
      posService.setDeliveryDetails(fee: 15.0);
      posService.setOrderDiscount(10.0); // 10% overall discount

      final item = PosCartItem(
        productId: 'item_burger',
        name: 'Burger',
        price: 30.0,
        quantity: 2,
        addons: [
          PosAddon(name: 'Double Patty', price: 10.0),
        ],
      );

      posService.addItem(item);
      // Unit gross = 30 + 10 = 40.0
      // Subtotal = 40 * 2 = 80.0
      expect(posService.subtotal, 80.0);
      // Discount = 80.0 * 10% = 8.0
      expect(posService.discountAmount, 8.0);
      // Total = 80 - 8 + 15 (delivery) = 87.0
      expect(posService.total, 87.0);
      expect(posService.grandTotal, 87.0);
    });
  });

  group('PosService Order Type Switching Cart Preservation', () {
    test('preserves cart items, notes, and discount when switching order type', () {
      final posService = PosService();
      posService.setOrderType(PosOrderType.dineIn);

      final item1 = PosCartItem(
        productId: 'item_pasta',
        name: 'Pasta Alfredo',
        price: 45.0,
        quantity: 2,
      );
      final item2 = PosCartItem(
        productId: 'item_cake',
        name: 'Chocolate Cake',
        price: 20.0,
        quantity: 1,
      );

      posService.addItem(item1);
      posService.addItem(item2);
      posService.setOrderNotes('Extra creamy');
      posService.setOrderDiscount(10.0);

      expect(posService.cartItems.length, 2);
      expect(posService.orderNotes, 'Extra creamy');
      expect(posService.orderDiscount, 10.0);

      // Switch to takeaway - cart must NOT be cleared
      posService.setOrderType(PosOrderType.takeaway);
      expect(posService.orderType, PosOrderType.takeaway);
      expect(posService.cartItems.length, 2);
      expect(posService.cartItems[0].name, 'Pasta Alfredo');
      expect(posService.cartItems[1].name, 'Chocolate Cake');
      expect(posService.orderNotes, 'Extra creamy');
      expect(posService.orderDiscount, 10.0);

      // Switch to delivery - cart must NOT be cleared
      posService.setOrderType(PosOrderType.delivery);
      expect(posService.orderType, PosOrderType.delivery);
      expect(posService.cartItems.length, 2);

      // Switch back to dine-in - cart must NOT be cleared
      posService.setOrderType(PosOrderType.dineIn);
      expect(posService.orderType, PosOrderType.dineIn);
      expect(posService.cartItems.length, 2);
      expect(posService.orderNotes, 'Extra creamy');
      expect(posService.orderDiscount, 10.0);
    });
  });
}

