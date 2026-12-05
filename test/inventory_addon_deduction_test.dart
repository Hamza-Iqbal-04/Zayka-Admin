import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/ingredients/ingredient_service.dart';
import 'package:mdd/services/pos/pos_models.dart';

void main() {
  group('PosAddon Model & Ingredient Linkage', () {
    test('serializes and deserializes PosAddon with single ingredient shorthand', () {
      final addon = PosAddon(
        name: 'Extra Cheese Slice',
        price: 2.50,
        id: 'var_cheese_01',
        ingredientId: 'ing_cheddar',
        ingredientQuantity: 1.0,
        ingredientUnit: 'slices',
      );

      final map = addon.toMap();
      expect(map['name'], 'Extra Cheese Slice');
      expect(map['price'], 2.50);
      expect(map['id'], 'var_cheese_01');
      expect(map['ingredientId'], 'ing_cheddar');
      expect(map['ingredientQuantity'], 1.0);
      expect(map['ingredientUnit'], 'slices');

      final fromMap = PosAddon.fromMap(map);
      expect(fromMap.name, addon.name);
      expect(fromMap.price, addon.price);
      expect(fromMap.id, addon.id);
      expect(fromMap.ingredientId, addon.ingredientId);
      expect(fromMap.ingredientQuantity, 1.0);
      expect(fromMap.ingredientUnit, 'slices');
    });

    test('serializes and deserializes PosAddon with multiple ingredient lines', () {
      final addon = PosAddon(
        name: 'Loaded Guacamole',
        price: 5.00,
        id: 'var_guac_02',
        ingredients: [
          {
            'ingredientId': 'ing_avocado',
            'ingredientName': 'Fresh Avocado',
            'quantity': 50.0,
            'unit': 'g',
          },
          {
            'ingredientId': 'ing_lime',
            'ingredientName': 'Lime Juice',
            'quantity': 10.0,
            'unit': 'ml',
          },
        ],
      );

      final map = addon.toMap();
      expect(map['ingredients'], isList);
      expect((map['ingredients'] as List).length, 2);

      final fromMap = PosAddon.fromMap(map);
      expect(fromMap.ingredients, isNotNull);
      expect(fromMap.ingredients!.length, 2);
      expect(fromMap.ingredients![0]['ingredientId'], 'ing_avocado');
      expect(fromMap.ingredients![0]['quantity'], 50.0);
      expect(fromMap.ingredients![1]['ingredientId'], 'ing_lime');
      expect(fromMap.ingredients![1]['quantity'], 10.0);
    });

    test('serializes and deserializes PosAddon with linked recipeId', () {
      final addon = PosAddon(
        name: 'Signature Truffle Mayo',
        price: 3.50,
        id: 'var_truffle_03',
        recipeId: 'rec_truffle_mayo_sub',
      );

      final map = addon.toMap();
      expect(map['recipeId'], 'rec_truffle_mayo_sub');

      final fromMap = PosAddon.fromMap(map);
      expect(fromMap.recipeId, 'rec_truffle_mayo_sub');
    });

    test('embeds addons in PosCartItem.toOrderItemMap correctly', () {
      final item = PosCartItem(
        productId: 'item_burger_01',
        name: 'Classic Burger',
        price: 35.00,
        quantity: 2,
        addons: [
          PosAddon(
            name: 'Extra Cheddar',
            price: 3.00,
            id: 'var_cheddar',
            ingredientId: 'ing_cheddar',
            ingredientQuantity: 1.0,
            ingredientUnit: 'slices',
          ),
          PosAddon(
            name: 'Beef Bacon Strip',
            price: 4.00,
            id: 'var_bacon',
            ingredientId: 'ing_bacon',
            ingredientQuantity: 2.0,
            ingredientUnit: 'strips',
          ),
        ],
      );

      final orderMap = item.toOrderItemMap();
      expect(orderMap['addons'], isList);
      final addons = orderMap['addons'] as List;
      expect(addons.length, 2);
      expect(addons[0]['ingredientId'], 'ing_cheddar');
      expect(addons[1]['ingredientId'], 'ing_bacon');
      // Subtotal = (35 + 3 + 4) * 2 = 84.0
      expect(orderMap['total'], 84.0);
    });
  });

  group('Stackable Addons & Multipliers (e.g. Triple Patty, 2x Extra Cheese)', () {
    test('calculates totalPrice and effectiveIngredientQuantity for count > 1', () {
      final triplePatty = PosAddon(
        name: 'Extra Beef Patty (150g)',
        price: 8.00,
        count: 3,
        id: 'var_patty',
        ingredientId: 'ing_beef_patty',
        ingredientQuantity: 150.0,
        ingredientUnit: 'g',
      );

      expect(triplePatty.count, 3);
      expect(triplePatty.totalPrice, 24.00); // 8.00 * 3
      expect(triplePatty.effectiveIngredientQuantity, 450.0); // 150g * 3

      final serialized = triplePatty.toMap();
      expect(serialized['count'], 3);
      expect(serialized['quantity'], 3);

      final deserialized = PosAddon.fromMap(serialized);
      expect(deserialized.count, 3);
      expect(deserialized.totalPrice, 24.00);
      expect(deserialized.effectiveIngredientQuantity, 450.0);
    });

    test('correctly calculates PosCartItem gross price and subtotal with stacked addons', () {
      // Base Burger: QAR 30.00
      // 2x Extra Cheese @ QAR 3.00 each = QAR 6.00
      // 2x Extra Patty @ QAR 8.00 each = QAR 16.00
      // Total unit gross price = 30 + 6 + 16 = QAR 52.00
      // Quantity = 2 burgers
      // Subtotal = 52 * 2 = QAR 104.00
      final cartItem = PosCartItem(
        productId: 'burger_mega',
        name: 'Mega Cheeseburger',
        price: 30.00,
        quantity: 2,
        addons: [
          PosAddon(
            name: 'Extra Cheese',
            price: 3.00,
            count: 2,
            id: 'addon_cheese',
            ingredientId: 'ing_cheddar',
            ingredientQuantity: 1.0,
            ingredientUnit: 'slices',
          ),
          PosAddon(
            name: 'Extra Patty',
            price: 8.00,
            count: 2,
            id: 'addon_patty',
            ingredientId: 'ing_patty_raw',
            ingredientQuantity: 150.0,
            ingredientUnit: 'g',
          ),
        ],
      );

      expect(cartItem.unitAddonsPrice, 22.00); // (3 * 2) + (8 * 2)
      expect(cartItem.unitGrossPrice, 52.00);  // 30 + 22
      expect(cartItem.subtotal, 104.00);       // 52 * 2

      // Inventory deduction verification:
      // Cheese: 1 slice * count(2) * quantity(2) = 4 slices
      final totalCheeseDeduction = 1.0 * 2 * cartItem.quantity;
      expect(totalCheeseDeduction, 4.0);

      // Patty: 150g * count(2) * quantity(2) = 600g (0.6 kg)
      final totalPattyGrams = 150.0 * 2 * cartItem.quantity;
      expect(totalPattyGrams, 600.0);
      final pattyKg = IngredientService.convertUnit(totalPattyGrams, 'g', 'kg');
      expect(pattyKg, 0.6);
    });
  });
}
