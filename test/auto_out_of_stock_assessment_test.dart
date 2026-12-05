import 'package:flutter_test/flutter_test.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:mdd/services/inventory/menu_item_stock_assessment_service.dart';
import 'package:mdd/services/inventory/out_of_stock_resolver.dart';
import 'package:mdd/services/inventory/dish_stock_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MenuItemStockAssessmentService - Manual OOS Updates', () {
    test('manualOutOfStockUpdate(isOutOfStock: true) adds manual and outOfStock branches', () {
      final update = MenuItemStockAssessmentService.manualOutOfStockUpdate(
        branchIds: ['branch_1', 'branch_2'],
        isOutOfStock: true,
        updatedBy: 'admin_user',
      );

      expect(update['manualOutOfStockBranches'], isA<FieldValue>());
      expect(update['outOfStockBranches'], isA<FieldValue>());
      expect(update['outOfStockOverrideSource'], 'manual');
      expect(update['outOfStockOverrideUpdatedBy'], 'admin_user');
    });

    test('manualOutOfStockUpdate(isOutOfStock: false) removes ONLY from manualOutOfStockBranches', () {
      final update = MenuItemStockAssessmentService.manualOutOfStockUpdate(
        branchIds: ['branch_1'],
        isOutOfStock: false,
        updatedBy: 'admin_user',
      );

      // Crucial assertion: Must ONLY remove manualOutOfStockBranches
      expect(update.containsKey('manualOutOfStockBranches'), isTrue);
      expect(update['manualOutOfStockBranches'], isA<FieldValue>());

      // Crucial assertion: MUST NOT strip computed or dynamic ingredient OOS fields
      expect(update.containsKey('computedIngredientOutOfStockBranches'), isFalse);
      expect(update.containsKey('dynamicOutOfStockBranches'), isFalse);
      expect(update['outOfStockOverrideSource'], 'manual');
    });
  });

  group('MenuItemStockAssessmentService - buildComputedAvailabilityFields', () {
    test('Correctly persists computed ingredient OOS branches and reasons without delay', () {
      final mockBranchA = 'branch_a';
      final mockBranchB = 'branch_b';

      final assessmentA = MenuItemStockAssessment(
        menuItemId: 'dish_123',
        menuItemName: 'Classic Burger',
        recipeId: 'rec_1',
        recipeName: 'Burger Recipe',
        hasRecipeLink: true,
        warnings: const [],
        ingredientIssues: const [], // Branch A has plenty of stock
      );

      final assessmentB = MenuItemStockAssessment(
        menuItemId: 'dish_123',
        menuItemName: 'Classic Burger',
        recipeId: 'rec_1',
        recipeName: 'Burger Recipe',
        hasRecipeLink: true,
        warnings: const [],
        ingredientIssues: [
          MenuItemIngredientIssue(
            ingredientId: 'ing_beef_patty',
            ingredientName: 'Beef Patty',
            availableStock: 0,
            requiredStock: 1,
            unit: 'pcs',
            possibleServings: 0,
            minStockThreshold: 10,
            severity: MenuItemStockSeverity.out,
            note: 'Out of stock in branch_b',
          ),
        ],
      );

      final computed = MenuItemStockAssessmentService.buildComputedAvailabilityFields(
        targetBranchIds: [mockBranchA, mockBranchB],
        assessmentsByBranch: {
          mockBranchA: assessmentA,
          mockBranchB: assessmentB,
        },
        isManualOutOfStock: false,
        updatedBy: 'manager_1',
      );

      expect(computed['computedIngredientOutOfStockBranches'], contains(mockBranchB));
      expect(computed['computedIngredientOutOfStockBranches'], isNot(contains(mockBranchA)));

      expect(computed['computedAvailableBranchIds'], contains(mockBranchA));
      expect(computed['computedAvailableBranchIds'], isNot(contains(mockBranchB)));

      expect(computed['computedUnavailableBranchIds'], contains(mockBranchB));
      expect(computed['computedUnavailableReasons'][mockBranchB], contains('Beef Patty'));

      expect(computed['outOfStockBranches'], contains(mockBranchB));
      expect(computed['outOfStockBranches'], isNot(contains(mockBranchA)));

      expect(computed['hasComputedAvailability'], isTrue);
      expect(computed['computedAvailabilitySource'], 'admin_client');

      // Verify detailed per-branch status
      final availability = computed['computedAvailability'] as Map<String, dynamic>;
      expect(availability[mockBranchA]['isAvailable'], isTrue);
      expect(availability[mockBranchA]['isIngredientOutOfStock'], isFalse);

      expect(availability[mockBranchB]['isAvailable'], isFalse);
      expect(availability[mockBranchB]['isIngredientOutOfStock'], isTrue);
    });

    test('Combining manual OOS and ingredient OOS creates comprehensive outOfStockBranches union', () {
      final mockBranchA = 'branch_a';
      final mockBranchB = 'branch_b';

      final assessmentA = MenuItemStockAssessment(
        menuItemId: 'dish_123',
        menuItemName: 'Chicken Wrap',
        recipeId: 'rec_2',
        recipeName: 'Chicken Wrap Recipe',
        hasRecipeLink: true,
        warnings: const [],
        ingredientIssues: const [], // No ingredient issues for Branch A
      );

      final assessmentB = MenuItemStockAssessment(
        menuItemId: 'dish_123',
        menuItemName: 'Chicken Wrap',
        recipeId: 'rec_2',
        recipeName: 'Chicken Wrap Recipe',
        hasRecipeLink: true,
        warnings: const [],
        ingredientIssues: [
          MenuItemIngredientIssue(
            ingredientId: 'ing_chicken',
            ingredientName: 'Chicken Breast',
            availableStock: 0,
            requiredStock: 200,
            unit: 'g',
            possibleServings: 0,
            minStockThreshold: 500,
            severity: MenuItemStockSeverity.out,
          ),
        ],
      );

      // Admin toggles manual OOS ON for all target branches
      final computed = MenuItemStockAssessmentService.buildComputedAvailabilityFields(
        targetBranchIds: [mockBranchA, mockBranchB],
        assessmentsByBranch: {
          mockBranchA: assessmentA,
          mockBranchB: assessmentB,
        },
        isManualOutOfStock: true,
        updatedBy: 'super_admin',
      );

      expect(computed['manualOutOfStockBranches'], containsAll([mockBranchA, mockBranchB]));
      expect(computed['computedIngredientOutOfStockBranches'], contains(mockBranchB));
      expect(computed['outOfStockBranches'], containsAll([mockBranchA, mockBranchB]));
    });
  });

  group('OutOfStockResolver - Integration & Resolution Rules', () {
    test('Resolves ingredient OOS when ingredient tracking is enabled', () {
      final itemData = {
        'name': 'Cheeseburger',
        'isAvailable': true,
        'computedIngredientOutOfStockBranches': ['branch_doha'],
        'outOfStockBranches': ['branch_doha'],
      };

      final reason = OutOfStockResolver.resolveReasonForBranch(
        itemData,
        'branch_doha',
        ingredientTrackingEnabled: true,
      );
      expect(reason, OutOfStockReason.ingredient);

      final isOOS = OutOfStockResolver.isOutOfStockForBranch(
        itemData,
        'branch_doha',
        ingredientTrackingEnabled: true,
      );
      expect(isOOS, isTrue);
    });

    test('Suppresses ingredient OOS when ingredient tracking is disabled (Basic/Intermediate tiers)', () {
      final itemData = {
        'name': 'Cheeseburger',
        'isAvailable': true,
        'computedIngredientOutOfStockBranches': ['branch_doha'],
        'outOfStockBranches': ['branch_doha'],
      };

      final reason = OutOfStockResolver.resolveReasonForBranch(
        itemData,
        'branch_doha',
        ingredientTrackingEnabled: false,
      );
      expect(reason, OutOfStockReason.none);

      final isOOS = OutOfStockResolver.isOutOfStockForBranch(
        itemData,
        'branch_doha',
        ingredientTrackingEnabled: false,
      );
      expect(isOOS, isFalse);
    });

    test('Manual OOS takes precedence over ingredient OOS', () {
      final itemData = {
        'name': 'Cheeseburger',
        'isAvailable': true,
        'manualOutOfStockBranches': ['branch_doha'],
        'computedIngredientOutOfStockBranches': ['branch_doha'],
        'outOfStockBranches': ['branch_doha'],
      };

      final reason = OutOfStockResolver.resolveReasonForBranch(
        itemData,
        'branch_doha',
        ingredientTrackingEnabled: true,
      );
      expect(reason, OutOfStockReason.manual);
    });

    test('Central Kitchen pre-portioned stock overrides ingredient OOS', () {
      final itemData = {
        'name': 'Pre-cooked Lasagna',
        'isAvailable': true,
        'computedIngredientOutOfStockBranches': ['branch_doha'],
        'outOfStockBranches': ['branch_doha'],
        'branchPortionStocks': {
          'branch_doha': {
            DishStockService.purposePosOrOnline: 12.0,
          },
        },
      };

      final isOOS = OutOfStockResolver.isOutOfStockForBranch(
        itemData,
        'branch_doha',
        ingredientTrackingEnabled: true,
      );
      expect(isOOS, isFalse);
    });
  });
}
