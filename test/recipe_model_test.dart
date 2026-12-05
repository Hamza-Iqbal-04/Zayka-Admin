import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/RecipeModel.dart';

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
}
