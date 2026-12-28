import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/IngredientModel.dart';
import 'package:mdd/Models/RecipeModel.dart';
import 'package:mdd/services/ingredients/ingredient_service.dart';
import 'package:mdd/services/ingredients/recipe_service.dart';

void main() {
  group('RecipeModel ingredientIds', () {
    test('deduplicates and sorts ingredient ids from recipe lines', () {
      final ids = RecipeModel.ingredientIdsFromLines(const [
        RecipeIngredientLine(
          ingredientId: 'tomato',
          ingredientName: 'Tomato',
          quantity: 2,
          unit: 'kg',
        ),
        RecipeIngredientLine(
          ingredientId: ' flour ',
          ingredientName: 'Flour',
          quantity: 1,
          unit: 'kg',
        ),
        RecipeIngredientLine(
          ingredientId: 'tomato',
          ingredientName: 'Tomato',
          quantity: 1,
          unit: 'kg',
        ),
      ]);

      expect(ids, ['flour', 'tomato']);
    });

    test('toFirestore always writes additive ingredientIds index', () {
      final recipe = RecipeModel(
        id: 'r1',
        branchIds: const ['b1'],
        name: 'Pasta',
        description: '',
        ingredients: const [
          RecipeIngredientLine(
            ingredientId: 'sauce',
            ingredientName: 'Sauce',
            quantity: 0.2,
            unit: 'L',
          ),
        ],
        totalCost: 3,
        instructions: const [],
        prepTimeMinutes: 10,
        yield_: '',
        servingSize: '',
        difficultyLevel: 'easy',
        categoryTags: const [],
        allergenTags: const [],
        photoUrls: const [],
        isActive: true,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );

      expect(recipe.toFirestore()['ingredientIds'], ['sauce']);
    });
  });

  group('RecipeModel & IngredientModel cost safety', () {
    test('RecipeIngredientLine preserves valid yieldPercent override', () {
      final line = RecipeIngredientLine.fromMap({
        'ingredientId': 'ing1',
        'ingredientName': 'Onion',
        'quantity': '1,250',
        'unit': 'g',
        'yieldPercent': 80,
      });

      expect(line.quantity, 1250);
      expect(line.yieldPercent, 80);
      expect(line.toMap()['yieldPercent'], 80);
      expect(line.copyWith(yieldPercent: null).yieldPercent, isNull);
    });

    test('RecipeModel guards NaN/Infinity/negative and computes costPerPortion', () {
      final recipe = RecipeModel.fromMap('r2', {
        'name': 'Soup',
        'totalCost': double.nan,
        'yield': '4 portions',
        'ingredients': [
          {
            'ingredientId': 'a',
            'ingredientName': 'Broth',
            'quantity': -5,
            'unit': 'L',
            'yieldPercent': 150,
          },
        ],
      });

      expect(recipe.totalCost, 0.0);
      expect(recipe.ingredients.first.quantity, 0.0);
      expect(recipe.ingredients.first.yieldPercent, isNull);
      expect(recipe.parsedYieldCount, 4.0);

      final costed = recipe.copyWith(totalCost: 24.0);
      expect(costed.costPerPortion, 6.0);
    });

    test('IngredientModel handles non-finite numbers and nullable purchaseUnitSize', () {
      final ing = IngredientModel.fromMap('ing_nan', {
        'name': 'Flour',
        'unit': 'g',
        'costPerUnit': double.infinity,
        'yieldPercent': 0,
        'purchaseUnitSize': null,
        'branchStocks': {'b1': '1,000.5'},
      });

      expect(ing.safeCostPerUnit, 0.0);
      expect(ing.effectiveYieldPercent, 100.0);
      expect(ing.purchaseUnitSize, isNull);
      expect(ing.getStock('b1'), 1000.5);
    });

    test('RecipeService.computeCostBreakdown respects unit conversion and line yield override', () {
      final flour = IngredientModel.fromMap('flour', {
        'name': 'Flour',
        'unit': 'kg',
        'costPerUnit': 10.0,
        'yieldPercent': 100.0,
      });
      final onion = IngredientModel.fromMap('onion', {
        'name': 'Onion',
        'unit': 'kg',
        'costPerUnit': 8.0,
        'yieldPercent': 80.0,
      });

      final breakdown = RecipeService.computeCostBreakdown(
        lines: const [
          // 500g flour @ 10/kg = 5.0
          RecipeIngredientLine(
            ingredientId: 'flour',
            ingredientName: 'Flour',
            quantity: 500,
            unit: 'g',
          ),
          // 400g onion @ 8/kg with 80% ingredient yield = (0.4 * 8) / 0.8 = 4.0
          RecipeIngredientLine(
            ingredientId: 'onion',
            ingredientName: 'Onion',
            quantity: 400,
            unit: 'g',
          ),
          // 400g onion with 50% line override = (0.4 * 8) / 0.5 = 6.4
          RecipeIngredientLine(
            ingredientId: 'onion',
            ingredientName: 'Onion',
            quantity: 400,
            unit: 'g',
            yieldPercent: 50.0,
          ),
          // incompatible unit
          RecipeIngredientLine(
            ingredientId: 'flour',
            ingredientName: 'Flour',
            quantity: 1,
            unit: 'L',
          ),
        ],
        ingredientsById: {'flour': flour, 'onion': onion},
      );

      expect(breakdown.totalCost, closeTo(15.4, 0.0001));
      expect(breakdown.unconvertibleCount, 1);
    });

    test('IngredientService.convertUnit matches backend cup/gallon/dozen factors', () {
      expect(IngredientService.convertUnit(1, 'cup', 'mL'), closeTo(236.588, 0.001));
      expect(IngredientService.convertUnit(2, 'dozen', 'pieces'), 24);
      expect(IngredientService.convertUnit(1, 'gal', 'cup'), 16);
      expect(IngredientService.convertUnit(1000, 'mL', 'cup'), closeTo(4.22675, 0.001));
    });
  });
}
