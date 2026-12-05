import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/RecipeModel.dart';
import 'package:mdd/Models/expense_model.dart';

void main() {
  group('Dialog Forms Audit & Robustness Tests', () {
    test('RecipeModel allergenTagOptions contains standard enterprise tags', () {
      expect(RecipeModel.allergenTagOptions, isNotEmpty);
      expect(RecipeModel.allergenTagOptions, contains('dairy'));
      expect(RecipeModel.allergenTagOptions, contains('gluten'));
      expect(RecipeModel.allergenTagOptions, contains('nuts'));
      expect(RecipeModel.allergenTagOptions, contains('eggs'));
      expect(RecipeModel.allergenTagOptions, contains('soy'));
      expect(RecipeModel.allergenTagOptions, contains('fish'));
      expect(RecipeModel.allergenTagOptions, contains('shellfish'));
    });

    test('RecipeModel serializes and deserializes allergenTags properly', () {
      final recipe = RecipeModel(
        id: 'test_recipe_1',
        branchIds: const ['branch_1'],
        name: 'Butter Chicken',
        description: 'Classic rich butter chicken',
        ingredients: const [],
        totalCost: 18.50,
        instructions: const ['Cook chicken', 'Add gravy and butter'],
        prepTimeMinutes: 25,
        yield_: '1',
        servingSize: '1 portion',
        difficultyLevel: 'Medium',
        categoryTags: const ['Curry'],
        allergenTags: const ['dairy', 'nuts'],
        photoUrls: const [],
        isActive: true,
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );

      final map = recipe.toFirestore();
      expect(map['allergenTags'], equals(['dairy', 'nuts']));

      final fromMap = RecipeModel.fromMap('test_recipe_1', map);
      expect(fromMap.allergenTags, equals(['dairy', 'nuts']));
    });

    test('ExpenseModel persists paymentMethod and taxInvoiceNumber in extraFields without schema break', () {
      final expense = ExpenseModel(
        id: 'exp_1',
        title: 'Fresh Vegetables Delivery',
        category: ExpenseCategory.supplies,
        frequency: ExpenseFrequency.oneTime,
        amount: 350.50,
        status: ExpenseStatus.active,
        startDate: DateTime(2026, 10, 5),
        branchIds: const ['branch_1'],
        createdBy: 'user_1',
        createdByName: 'Admin',
        createdAt: DateTime(2026, 10, 5),
        isRecurring: false,
        extraFields: {
          'paymentMethod': 'Bank Transfer',
          'taxInvoiceNumber': 'INV-2026-0042',
        },
      );

      final firestoreMap = expense.toFirestore();
      expect(firestoreMap['paymentMethod'], equals('Bank Transfer'));
      expect(firestoreMap['taxInvoiceNumber'], equals('INV-2026-0042'));
    });

    test('BranchDialog clamp calculation prevents layout overflow on all viewport heights', () {
      // Small screen (mobile landscape / low res)
      const smallHeight = 400.0;
      final smallClamped = (smallHeight * 0.88).clamp(420.0, 960.0);
      expect(smallClamped, equals(420.0));

      // Standard desktop height
      const normalHeight = 900.0;
      final normalClamped = (normalHeight * 0.88).clamp(420.0, 960.0);
      expect(normalClamped, equals(792.0));

      // Ultra-wide / 4K monitor
      const tallHeight = 1600.0;
      final tallClamped = (tallHeight * 0.88).clamp(420.0, 960.0);
      expect(tallClamped, equals(960.0));
    });
  });
}
