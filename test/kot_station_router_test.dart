import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/print/kot_station_router.dart';

void main() {
  group('KotStationRouter', () {
    final burger = <String, dynamic>{
      'productId': 'p1',
      'name': 'Burger',
      'categoryId': 'cat_main',
      'categoryName': 'Main Course',
    };
    final juice = <String, dynamic>{
      'productId': 'p2',
      'name': 'Orange Juice',
      'categoryId': 'cat_beverages',
      'categoryName': 'Beverages',
    };
    final iceCream = <String, dynamic>{
      'productId': 'p3',
      'name': 'Ice Cream Cup',
      'categoryId': 'cat_desserts',
      'categoryName': 'Desserts',
    };
    final comboSet = <String, dynamic>{
      'productId': 'p4',
      'name': 'SET 1 - 6 fried chicken, 3 lemon tea, 3 rice',
    };

    test('both toggles OFF keeps all items in one Kitchen batch', () {
      final batches = KotStationRouter.partitionItems(
        items: [burger, juice, iceCream],
        separateDrinks: false,
        separateDesserts: false,
      );
      expect(batches.length, 1);
      expect(batches.first.station, KotStation.kitchen);
      expect(batches.first.items.length, 3);
    });

    test('Burger + Juice with Drinks ON splits Kitchen then Drinks', () {
      final batches = KotStationRouter.partitionItems(
        items: [burger, juice],
        separateDrinks: true,
        separateDesserts: false,
      );
      expect(batches.map((b) => b.station).toList(), [
        KotStation.kitchen,
        KotStation.drinks,
      ]);
      expect(batches[0].items, [burger]);
      expect(batches[1].items, [juice]);
    });

    test('Juice-only order produces only combined Drinks & Desserts batch (no blank Kitchen KOT)', () {
      final batches = KotStationRouter.partitionItems(
        items: [juice],
        separateDrinks: true,
        separateDesserts: true,
      );
      expect(batches.length, 1);
      expect(batches.first.station, KotStation.drinksAndDesserts);
      expect(batches.first.items, [juice]);
    });

    test('Burger + Juice + Dessert with both ON defaults to 2 tickets (Kitchen + Drinks & Desserts)', () {
      final batches = KotStationRouter.partitionItems(
        items: [juice, iceCream, burger],
        separateDrinks: true,
        separateDesserts: true,
      );
      expect(batches.map((b) => b.station).toList(), [
        KotStation.kitchen,
        KotStation.drinksAndDesserts,
      ]);
      expect(batches[0].items, [burger]);
      expect(batches[1].items, [juice, iceCream]);
      expect(KotStation.drinksAndDesserts.ticketTitle, 'DRINKS & DESSERTS KOT');
      expect(KotStation.drinksAndDesserts.jobSuffix, '_DRINKS_DESSERTS');
    });

    test('Burger + Juice + Dessert with combine OFF splits into 3 ordered batches', () {
      final batches = KotStationRouter.partitionItems(
        items: [juice, iceCream, burger],
        separateDrinks: true,
        separateDesserts: true,
        combineDrinksAndDesserts: false,
      );
      expect(batches.map((b) => b.station).toList(), [
        KotStation.kitchen,
        KotStation.drinks,
        KotStation.desserts,
      ]);
      expect(batches[0].items, [burger]);
      expect(batches[1].items, [juice]);
      expect(batches[2].items, [iceCream]);
    });

    test('Drinks ON + Desserts OFF keeps desserts on Kitchen ticket', () {
      final batches = KotStationRouter.partitionItems(
        items: [burger, juice, iceCream],
        separateDrinks: true,
        separateDesserts: false,
      );
      expect(batches.map((b) => b.station).toList(), [
        KotStation.kitchen,
        KotStation.drinks,
      ]);
      expect(batches[0].items, [burger, iceCream]);
      expect(batches[1].items, [juice]);
    });

    test('items always follow their saved category (no hardcoded dish bias)', () {
      final haloAsDessert = <String, dynamic>{
        'name': 'Halo-Halo',
        'categoryId': 'cat_desserts',
        'categoryName': 'Desserts',
      };
      final haloAsDrink = <String, dynamic>{
        'name': 'Halo-Halo',
        'categoryId': 'cat_beverages',
        'categoryName': 'Beverages',
      };
      expect(
        KotStationRouter.classifyItem(
          item: haloAsDessert,
          separateDrinks: true,
          separateDesserts: true,
        ),
        KotStation.desserts,
      );
      expect(
        KotStationRouter.classifyItem(
          item: haloAsDrink,
          separateDrinks: true,
          separateDesserts: true,
        ),
        KotStation.drinks,
      );
    });

    test('combo meals mentioning drink names stay on Kitchen', () {
      expect(
        KotStationRouter.classifyItem(
          item: comboSet,
          separateDrinks: true,
          separateDesserts: true,
        ),
        KotStation.kitchen,
      );
    });

    test('Arabic categories and explicit category ID overrides work', () {
      const lookup = KotMenuCategoryLookup(
        itemIdToCategoryId: {'legacy_1': 'cat_custom_cool'},
        categoryIdToName: {'cat_custom_cool': 'Coolers'},
      );
      expect(
        KotStationRouter.classifyItem(
          item: {'name': 'عصير برتقال', 'categoryName': 'عصائر'},
          separateDrinks: true,
          separateDesserts: true,
        ),
        KotStation.drinks,
      );
      expect(
        KotStationRouter.classifyItem(
          item: {'name': 'كيك', 'categoryName': 'حلويات'},
          separateDrinks: true,
          separateDesserts: true,
        ),
        KotStation.desserts,
      );
      expect(
        KotStationRouter.classifyItem(
          item: {'productId': 'legacy_1', 'name': 'House Special'},
          separateDrinks: true,
          separateDesserts: true,
          lookup: lookup,
          drinksCategoryIds: {'cat_custom_cool'},
        ),
        KotStation.drinks,
      );
    });

    test('PosCartItem.toOrderItemMap persists categoryId and categoryName', () {
      final item = PosCartItem(
        productId: 'p2',
        name: 'Orange Juice',
        price: 10.0,
        categoryId: 'cat_beverages',
        categoryName: 'Beverages',
      );
      final map = item.toOrderItemMap();
      expect(map['categoryId'], 'cat_beverages');
      expect(map['categoryName'], 'Beverages');
    });
  });
}
