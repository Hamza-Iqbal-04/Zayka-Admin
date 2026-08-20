import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import 'ingredient_service.dart';

class RecipeValidationService {
  const RecipeValidationService._();

  static String? validateForStockControl({
    required List<RecipeIngredientLine> lines,
    required List<IngredientModel> availableIngredients,
  }) {
    final ingredientsById = <String, IngredientModel>{
      for (final ingredient in availableIngredients) ingredient.id: ingredient,
    };

    final seenIngredientIds = <String>{};
    for (final line in lines) {
      final ingredientId = line.ingredientId.trim();
      if (ingredientId.isNotEmpty) {
        if (seenIngredientIds.contains(ingredientId)) {
          final label = line.ingredientName.trim().isNotEmpty
              ? line.ingredientName.trim()
              : (ingredientsById[ingredientId]?.name ?? 'An ingredient');
          return '$label is added more than once to this recipe. Please combine quantities into a single row.';
        }
        seenIngredientIds.add(ingredientId);
      }
    }

    for (final line in lines) {
      final ingredientId = line.ingredientId.trim();
      final ingredientLabel = line.ingredientName.trim().isNotEmpty
          ? line.ingredientName.trim()
          : 'One ingredient';

      if (ingredientId.isEmpty && line.quantity <= 0) continue;
      if (ingredientId.isEmpty) {
        return 'Please select an ingredient for every recipe row, or remove the empty row.';
      }
      if (!line.quantity.isFinite || line.quantity <= 0) {
        return 'Please enter a quantity greater than 0 for $ingredientLabel.';
      }

      final ingredient = ingredientsById[ingredientId];
      if (ingredient == null) {
        return '$ingredientLabel is no longer available in inventory. Please reselect it.';
      }
      if (!ingredient.isActive) {
        return '${ingredient.name} is inactive. Activate it or choose another ingredient before saving this recipe.';
      }

      final recipeUnit =
          line.unit.trim().isNotEmpty ? line.unit.trim() : ingredient.unit;
      if (!IngredientService.canConvertUnit(recipeUnit, ingredient.unit)) {
        return '${ingredient.name} is stocked in ${ingredient.unit}. $recipeUnit cannot be converted to ${ingredient.unit}. Choose a compatible recipe unit.';
      }
    }

    return null;
  }
}
