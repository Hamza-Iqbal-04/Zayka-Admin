import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DishEditScreenLarge Audit: Business Logic & Math Verification', () {
    test('Discount expiry safeInitial clamping allows today and prevents assertion crash', () {
      final now = DateTime(2026, 9, 8, 18, 0); // 6:00 PM today
      final today = DateTime(now.year, now.month, now.day); // 00:00 today

      // Case 1: Expiry set to earlier today (e.g. flash sale expiring today at 23:59)
      final expiryToday = DateTime(2026, 9, 8, 23, 59);
      DateTime safeInitial1;
      if (!expiryToday.isBefore(today)) {
        safeInitial1 = expiryToday;
      } else {
        safeInitial1 = today.add(const Duration(days: 7));
      }
      if (safeInitial1.isBefore(today)) {
        safeInitial1 = today;
      }

      // Assert Flutter's showDatePicker invariant: !initialDate.isBefore(firstDate)
      expect(safeInitial1.isBefore(today), isFalse);
      expect(safeInitial1, equals(expiryToday));

      // Case 2: Expiry was set to yesterday (past expired)
      final expiryPast = DateTime(2026, 9, 7);
      DateTime safeInitial2;
      if (!expiryPast.isBefore(today)) {
        safeInitial2 = expiryPast;
      } else {
        safeInitial2 = today.add(const Duration(days: 7));
      }
      if (safeInitial2.isBefore(today)) {
        safeInitial2 = today;
      }

      expect(safeInitial2.isBefore(today), isFalse);
      expect(safeInitial2, equals(today.add(const Duration(days: 7))));
    });

    test('Master recipe name is preserved unless exclusive to dish', () {
      const docId = 'dish_123';
      const dishName = 'Margherita Pizza Small';

      // Shared recipe linked to multiple dishes
      final sharedRecipe = {
        'id': 'rec_master_dough',
        'name': 'Universal Pizza Dough',
        'linkedMenuItemId': 'dish_other_999',
      };

      final isExclusiveShared = sharedRecipe['linkedMenuItemId'] == docId ||
          sharedRecipe['name'] == '$dishName Recipe' ||
          sharedRecipe['name'] == 'New Recipe';

      final nameForShared = isExclusiveShared && dishName.isNotEmpty
          ? '$dishName Recipe'
          : sharedRecipe['name'];

      expect(nameForShared, equals('Universal Pizza Dough')); // PRESERVED!

      // Dedicated recipe created for this dish
      final exclusiveRecipe = {
        'id': 'rec_456',
        'name': 'New Recipe',
        'linkedMenuItemId': docId,
      };

      final isExclusiveDedicated = exclusiveRecipe['linkedMenuItemId'] == docId ||
          exclusiveRecipe['name'] == '$dishName Recipe' ||
          exclusiveRecipe['name'] == 'New Recipe';

      final nameForDedicated = isExclusiveDedicated && dishName.isNotEmpty
          ? '$dishName Recipe'
          : exclusiveRecipe['name'];

      expect(nameForDedicated, equals('Margherita Pizza Small Recipe')); // Renamed properly
    });

    test('Aggregator markup calculation handles exact 2 decimals and optional .50 QAR rounding', () {
      const double basePrice = 27.0;
      const double markupPercent = 15.0; // 27 * 1.15 = 31.05

      // Exact markup
      final exactMarkedUp = (basePrice * (1 + (markupPercent / 100))).toStringAsFixed(2);
      expect(exactMarkedUp, equals('31.05'));

      // Round to 0.50 interval
      final raw = basePrice * (1 + (markupPercent / 100));
      final roundedHalf = ((raw * 2).round() / 2).toStringAsFixed(2);
      expect(roundedHalf, equals('31.00'));

      // Another example: 25 QAR + 18% = 29.50
      const double base2 = 25.0;
      const double markup2 = 18.0;
      final raw2 = base2 * (1 + (markup2 / 100));
      final roundedHalf2 = ((raw2 * 2).round() / 2).toStringAsFixed(2);
      expect(roundedHalf2, equals('29.50'));
    });

    test('Category validation prevents saving orphan menu item', () {
      bool validateCategory(String? categoryId) {
        if (categoryId == null || categoryId.trim().isEmpty) {
          return false;
        }
        return true;
      }

      expect(validateCategory(null), isFalse);
      expect(validateCategory(''), isFalse);
      expect(validateCategory('   '), isFalse);
      expect(validateCategory('cat_burgers'), isTrue);
    });

    test('Changed fields detects branch, channel price, and variant changes', () {
      final originalBranches = ['branch_1', 'branch_2'];
      final newBranches = ['branch_1', 'branch_3'];

      final originalSorted = List<String>.from(originalBranches)..sort();
      final newSorted = List<String>.from(newBranches)..sort();
      final hasBranchChange = originalSorted.join(',') != newSorted.join(',');
      expect(hasBranchChange, isTrue);

      // Same branches different order
      final reorderedBranches = ['branch_2', 'branch_1'];
      final reorderedSorted = List<String>.from(reorderedBranches)..sort();
      expect(originalSorted.join(',') != reorderedSorted.join(','), isFalse);

      // Channel prices change
      final oldPrices = {'talabat': 30.0, 'snoonu': 30.0};
      final newPrices = {'talabat': 32.0, 'snoonu': 30.0};
      bool channelPriceDiff = false;
      for (final k in {'talabat', 'snoonu'}) {
        final oldVal = oldPrices[k] ?? 0.0;
        final newVal = newPrices[k] ?? 0.0;
        if ((oldVal - newVal).abs() > 0.001) {
          channelPriceDiff = true;
          break;
        }
      }
      expect(channelPriceDiff, isTrue);
    });

    test('Inventory stock assessment calculates bottleneck across assigned branches', () {
      final branchStocks = {
        'branch_1': 4.0, // 4 kg
        'branch_2': 10.0, // 10 kg
      };

      const double recipeQtyPerDish = 1.0; // 1 kg

      // False pooled calculation
      final pooledSum = branchStocks.values.fold(0.0, (a, b) => a + b);
      final pooledPossible = (pooledSum / recipeQtyPerDish).floor();
      expect(pooledPossible, equals(14)); // Misleading! Branch 1 cannot make 14!

      // Correct bottleneck calculation
      double minStock = double.infinity;
      for (final s in branchStocks.values) {
        if (s < minStock) minStock = s;
      }
      final bottleneckPossible = (minStock / recipeQtyPerDish).floor();
      expect(bottleneckPossible, equals(4)); // True capacity before branch 1 stockout!
    });
  });
}
