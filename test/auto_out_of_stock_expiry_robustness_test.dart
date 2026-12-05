import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/IngredientModel.dart';
import 'package:mdd/Models/RecipeModel.dart';
import 'package:mdd/services/inventory/menu_item_stock_assessment_service.dart';
import 'package:mdd/services/inventory/dish_stock_service.dart';
import 'package:mdd/utils/perishable_batch_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final branchA = 'branch_test_a';

  IngredientModel createTestIngredient({
    required String id,
    required String name,
    required String unit,
    bool isPerishable = false,
    List<String>? branchIds,
    Map<String, double>? branchStocks,
    Map<String, double>? branchReservedStocks,
    Map<String, double>? branchMinThresholds,
    Map<String, List<Map<String, dynamic>>>? branchExpiryBatches,
  }) {
    final now = DateTime.now();
    return IngredientModel(
      id: id,
      name: name,
      category: 'General',
      unit: unit,
      costPerUnit: 10.0,
      branchIds: branchIds ?? [branchA],
      branchStocks: branchStocks ?? {branchA: 10.0},
      branchReservedStocks: branchReservedStocks ?? const {},
      branchMinThresholds: branchMinThresholds ?? {branchA: 1.0},
      branchExpiryBatches: branchExpiryBatches ?? const {},
      supplierIds: const [],
      allergenTags: const [],
      isPerishable: isPerishable,
      isActive: true,
      createdAt: now,
      updatedAt: now,
    );
  }

  group('Perishable Batch Usability & Expiry Edge Cases', () {
    test('Unexpired batch provides usable stock', () {
      final futureExpiry = DateTime.now().add(const Duration(days: 5));
      final ingredient = createTestIngredient(
        id: 'ing_milk',
        name: 'Fresh Milk',
        unit: 'L',
        isPerishable: true,
        branchStocks: {branchA: 10.0},
        branchExpiryBatches: {
          branchA: [
            {
              'quantity': 10.0,
              'expiryDate': futureExpiry.toIso8601String(),
              'status': PerishableBatchUtils.statusActive,
            },
          ],
        },
      );

      expect(ingredient.getUsableStock(branchA), 10.0);
      expect(ingredient.getAvailable(branchA), 10.0);
      expect(ingredient.getExpiredStock(branchA), 0.0);
      expect(ingredient.isOutOfStock(branchA), isFalse);
    });

    test('Expired batch drops usable and available stock to 0', () {
      final pastExpiry = DateTime.now().subtract(const Duration(days: 2));
      final ingredient = createTestIngredient(
        id: 'ing_milk',
        name: 'Fresh Milk',
        unit: 'L',
        isPerishable: true,
        branchStocks: {branchA: 10.0},
        branchExpiryBatches: {
          branchA: [
            {
              'quantity': 10.0,
              'expiryDate': pastExpiry.toIso8601String(),
              'status': PerishableBatchUtils.statusActive,
            },
          ],
        },
      );

      expect(ingredient.getUsableStock(branchA), 0.0);
      expect(ingredient.getAvailable(branchA), 0.0);
      expect(ingredient.getExpiredStock(branchA), 10.0);
      expect(ingredient.isOutOfStock(branchA), isTrue);
    });

    test('Mixed batches only count unexpired stock towards available servings', () {
      final pastExpiry = DateTime.now().subtract(const Duration(days: 1));
      final futureExpiry = DateTime.now().add(const Duration(days: 4));
      final ingredient = createTestIngredient(
        id: 'ing_cream',
        name: 'Heavy Cream',
        unit: 'L',
        isPerishable: true,
        branchStocks: {branchA: 15.0},
        branchExpiryBatches: {
          branchA: [
            {
              'quantity': 10.0,
              'expiryDate': pastExpiry.toIso8601String(),
              'status': PerishableBatchUtils.statusActive,
            },
            {
              'quantity': 5.0,
              'expiryDate': futureExpiry.toIso8601String(),
              'status': PerishableBatchUtils.statusActive,
            },
          ],
        },
      );

      expect(ingredient.getStock(branchA), 15.0); // Raw stock on hand
      expect(ingredient.getUsableStock(branchA), 5.0); // Only unexpired
      expect(ingredient.getExpiredStock(branchA), 10.0);
      expect(ingredient.getAvailable(branchA), 5.0);
    });
  });

  group('MenuItemStockAssessmentService - assessDraftMenuItem with Expired & Edge Cases', () {
    final service = MenuItemStockAssessmentService();

    test('Flags dish as Out of Stock with detailed expired stock note when batches expire', () {
      final pastExpiry = DateTime.now().subtract(const Duration(days: 2));
      final expiredIngredient = createTestIngredient(
        id: 'ing_beef',
        name: 'Ground Beef',
        unit: 'kg',
        isPerishable: true,
        branchStocks: {branchA: 5.0}, // 5kg physical stock in fridge
        branchExpiryBatches: {
          branchA: [
            {
              'quantity': 5.0,
              'expiryDate': pastExpiry.toIso8601String(),
              'status': PerishableBatchUtils.statusActive,
            },
          ],
        },
      );

      final assessment = service.assessDraftMenuItem(
        menuItemId: 'dish_burger',
        menuItemName: 'Beef Burger',
        recipeId: 'rec_burger',
        recipeName: 'Burger Recipe',
        ingredientLines: [
          const RecipeIngredientLine(
            ingredientId: 'ing_beef',
            ingredientName: 'Ground Beef',
            quantity: 0.25, // 250g
            unit: 'kg',
          ),
        ],
        ingredients: [expiredIngredient],
        quantity: 1,
        branchIds: [branchA],
      );

      expect(assessment.hasBlockingIssues, isTrue);
      expect(assessment.ingredientIssues.length, 1);
      final issue = assessment.ingredientIssues.first;
      expect(issue.severity, MenuItemStockSeverity.out);
      expect(issue.possibleServings, 0);
      expect(issue.note, contains('expired and cannot be served'));
      expect(issue.note, contains('5.0 kg'));
    });

    test('Missing ingredient record triggers blocking issue in draft assessment', () {
      final assessment = service.assessDraftMenuItem(
        menuItemId: 'dish_pasta',
        menuItemName: 'Special Pasta',
        recipeId: 'rec_pasta',
        recipeName: 'Pasta Recipe',
        ingredientLines: [
          const RecipeIngredientLine(
            ingredientId: 'ing_unknown_truffle',
            ingredientName: 'Black Truffle',
            quantity: 10,
            unit: 'g',
          ),
        ],
        ingredients: [], // Missing from database / not assigned
        quantity: 1,
        branchIds: [branchA],
      );

      expect(assessment.hasBlockingIssues, isTrue);
      expect(assessment.ingredientIssues.first.severity, MenuItemStockSeverity.out);
      expect(assessment.ingredientIssues.first.note, contains('missing, inactive, or not assigned'));
    });

    test('Incompatible unit conversion triggers blocking issue', () {
      final ingredient = createTestIngredient(
        id: 'ing_salt',
        name: 'Table Salt',
        unit: 'kg',
        branchStocks: {branchA: 5.0},
      );

      final assessment = service.assessDraftMenuItem(
        menuItemId: 'dish_soup',
        menuItemName: 'Soup',
        recipeId: 'rec_soup',
        recipeName: 'Soup Recipe',
        ingredientLines: [
          const RecipeIngredientLine(
            ingredientId: 'ing_salt',
            ingredientName: 'Table Salt',
            quantity: 2,
            unit: 'liters', // Volume to Mass conversion without density
          ),
        ],
        ingredients: [ingredient],
        quantity: 1,
        branchIds: [branchA],
      );

      expect(assessment.hasBlockingIssues, isTrue);
      expect(assessment.ingredientIssues.first.severity, MenuItemStockSeverity.out);
      expect(assessment.ingredientIssues.first.note, contains('Unit conversion failed'));
    });

    test('Additive reservations properly reduce available servings', () {
      final ingredient = createTestIngredient(
        id: 'ing_cheese',
        name: 'Cheddar Cheese',
        unit: 'kg',
        branchStocks: {branchA: 2.0}, // 2 kg on hand
        branchReservedStocks: {branchA: 1.0}, // 1 kg manual reservation
      );

      // Now add 0.8 kg bulk order reservation additively: total reserved = 1.8 kg
      final currentRes = ingredient.branchReservedStocks[branchA] ?? 0.0;
      final mergedIngredient = ingredient.copyWith(
        branchReservedStocks: {
          ...ingredient.branchReservedStocks,
          branchA: currentRes + 0.8,
        },
      );

      expect(mergedIngredient.getReserved(branchA), 1.8);
      // Available = 2.0 - 1.8 = 0.2 kg remaining
      expect(mergedIngredient.getAvailable(branchA), closeTo(0.2, 0.001));

      // Dish requires 0.5 kg: should be OUT of stock because 0.2 < 0.5
      final assessment = service.assessDraftMenuItem(
        menuItemId: 'dish_cheese_platter',
        menuItemName: 'Cheese Platter',
        recipeId: 'rec_cheese',
        recipeName: 'Cheese Platter Recipe',
        ingredientLines: [
          const RecipeIngredientLine(
            ingredientId: 'ing_cheese',
            ingredientName: 'Cheddar Cheese',
            quantity: 0.5,
            unit: 'kg',
          ),
        ],
        ingredients: [mergedIngredient],
        quantity: 1,
        branchIds: [branchA],
      );

      expect(assessment.hasBlockingIssues, isTrue);
      expect(assessment.ingredientIssues.first.severity, MenuItemStockSeverity.out);
      expect(assessment.ingredientIssues.first.note, contains('bulk order reservations'));
    });
  });

  group('DishStockService & Pre-portioned Central Kitchen Priority', () {
    test('Sellable portion stock overrides ingredient depletion', () {
      final menuData = {
        'name': 'Pre-made Lasagna',
        'isAvailable': true,
        'computedIngredientOutOfStockBranches': [branchA],
        'outOfStockBranches': [branchA],
        'branchPortionStocks': {
          branchA: {
            DishStockService.purposePosOrOnline: 8.0,
          },
        },
      };

      final sellableStock = DishStockService.getSellableStockFromData(menuData, branchA);
      expect(sellableStock, 8.0);

      // In MenuItemStockAssessmentService, sellable stock > 0 means the dish is sellable
      expect(
        MenuItemStockAssessmentService.isComputedIngredientOutOfStockForBranch(menuData, branchA),
        isFalse,
      );
      expect(
        MenuItemStockAssessmentService.isComputedUnavailableForBranch(menuData, branchA),
        isFalse,
      );
    });

    test('Expired portion stock is rejected and returns 0.0', () {
      final pastExpiry = DateTime.now().subtract(const Duration(hours: 1));
      final menuData = {
        'name': 'Pre-made Lasagna',
        'isAvailable': true,
        'branchPortionExpiry': {
          branchA: pastExpiry.toIso8601String(),
        },
        'branchPortionStocks': {
          branchA: {
            DishStockService.purposePosOrOnline: 8.0,
          },
        },
      };

      final sellableStock = DishStockService.getSellableStockFromData(menuData, branchA);
      expect(sellableStock, 0.0);
    });
  });
}
