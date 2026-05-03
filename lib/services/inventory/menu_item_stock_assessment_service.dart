import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../constants.dart';
import '../ingredients/ingredient_service.dart';

enum MenuItemStockSeverity { ok, low, out }

class MenuItemIngredientIssue {
  final String ingredientId;
  final String ingredientName;
  final double availableStock;
  final double requiredStock;
  final String unit;
  final int possibleServings;
  final double minStockThreshold;
  final MenuItemStockSeverity severity;
  final String? note;

  const MenuItemIngredientIssue({
    required this.ingredientId,
    required this.ingredientName,
    required this.availableStock,
    required this.requiredStock,
    required this.unit,
    required this.possibleServings,
    required this.minStockThreshold,
    required this.severity,
    this.note,
  });

  bool get isBlocking => severity == MenuItemStockSeverity.out;

  String get statusLabel {
    switch (severity) {
      case MenuItemStockSeverity.out:
        return 'Out of stock';
      case MenuItemStockSeverity.low:
        return 'Low stock';
      case MenuItemStockSeverity.ok:
        return 'OK';
    }
  }
}

class MenuItemStockAssessment {
  final String menuItemId;
  final String menuItemName;
  final String? recipeId;
  final String? recipeName;
  final bool hasRecipeLink;
  final List<String> warnings;
  final List<MenuItemIngredientIssue> ingredientIssues;

  const MenuItemStockAssessment({
    required this.menuItemId,
    required this.menuItemName,
    required this.recipeId,
    required this.recipeName,
    required this.hasRecipeLink,
    required this.warnings,
    required this.ingredientIssues,
  });

  bool get hasBlockingIssues =>
      ingredientIssues.any((issue) => issue.isBlocking);

  bool get hasLowStockIssues => ingredientIssues.any(
        (issue) => issue.severity == MenuItemStockSeverity.low,
      );

  bool get hasConfigurationWarnings => warnings.isNotEmpty;

  bool get needsAttention =>
      hasBlockingIssues || hasLowStockIssues || hasConfigurationWarnings;

  int? get minimumPossibleServings {
    if (ingredientIssues.isEmpty) return null;
    return ingredientIssues.map((issue) => issue.possibleServings).reduce(min);
  }
}

class MenuItemStockStatus {
  final MenuItemStockSeverity severity;
  final String? reason;
  final String? affectedIngredientId;
  final String? affectedIngredientName;

  MenuItemStockStatus({
    required this.severity,
    this.reason,
    this.affectedIngredientId,
    this.affectedIngredientName,
  });
}

class RecipeMapResult {
  final Map<String, RecipeModel> byId;
  final Map<String, RecipeModel> byMenu;
  RecipeMapResult(this.byId, this.byMenu);
}

class MenuItemStockAssessmentService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  Future<MenuItemStockAssessment> assessMenuItem({
    required String menuItemId,
    String? menuItemName,
    String? explicitRecipeId,
    int quantity = 1,
    String? branchId,
  }) async {
    String resolvedName = menuItemName?.trim().isNotEmpty == true
        ? menuItemName!.trim()
        : 'This dish';
    var resolvedRecipeId = explicitRecipeId?.trim() ?? '';

    if (resolvedRecipeId.isEmpty) {
      final menuSnap = await _db
          .collection(AppConstants.collectionMenuItems)
          .doc(menuItemId)
          .get();
      final menuData = menuSnap.data();
      if (menuData != null) {
        resolvedName = (menuData['name'] ?? resolvedName).toString();
        resolvedRecipeId = (menuData['recipeId'] ?? '').toString().trim();
      }
    }

    final recipeSnap = await _resolveRecipeSnapshot(
      menuItemId: menuItemId,
      recipeId: resolvedRecipeId,
    );

    if (recipeSnap == null || !recipeSnap.exists) {
      return MenuItemStockAssessment(
        menuItemId: menuItemId,
        menuItemName: resolvedName,
        recipeId: resolvedRecipeId.isEmpty ? null : resolvedRecipeId,
        recipeName: null,
        hasRecipeLink: false,
        warnings: const [
          'No active recipe is linked to this dish. Ingredient stock cannot be validated.',
        ],
        ingredientIssues: const [],
      );
    }

    final recipe = RecipeModel.fromFirestore(recipeSnap);
    final ingredientIds = recipe.ingredients
        .map((line) => line.ingredientId)
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    final ingredientSnaps = await Future.wait(
      ingredientIds.map(
        (ingredientId) => _db
            .collection(AppConstants.collectionIngredients)
            .doc(ingredientId)
            .get(),
      ),
    );

    final ingredients = ingredientSnaps
        .where((snap) => snap.exists)
        .map(IngredientModel.fromFirestore)
        .toList();

    // Industry Grade: Merge branch-level reservations for accurate "Available" stock calculation
    List<IngredientModel> updatedIngredients = ingredients;
    if (branchId != null) {
      try {
        final branchSnap = await _db.collection(AppConstants.collectionBranch).doc(branchId).get();
        final branchData = branchSnap.data() ?? {};
        final reservations = branchData['bulkIngredientReservations'];
        if (reservations is Map) {
          final resMap = reservations.cast<String, dynamic>().map(
            (k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0.0),
          );
          
          updatedIngredients = ingredients.map((ing) {
            final res = resMap[ing.id];
            if (res == null || res == 0) return ing;
            return ing.copyWith(
              branchReservedStocks: {
                ...ing.branchReservedStocks,
                branchId: res,
              },
            );
          }).toList();
        }
      } catch (e) {
        debugPrint('MenuItemStockAssessmentService: Error merging reservations: $e');
      }
    }

    return assessDraftMenuItem(
      menuItemId: menuItemId,
      menuItemName: resolvedName,
      recipeId: recipe.id,
      recipeName: recipe.name,
      ingredientLines: recipe.ingredients,
      ingredients: updatedIngredients,
      quantity: quantity,
      branchIds: branchId != null ? [branchId] : null,
    );
  }

  /// Stream real-time out-of-stock status for all menu items based on ingredient stock.
  Stream<Set<String>> streamMenuItemStockStatuses({
    required String branchId,
  }) {
    final ingredientStream = _db
        .collection(AppConstants.collectionIngredients)
        .where('branchIds', arrayContains: branchId)
        .snapshots();

    final reservationStream = _db
        .collection(AppConstants.collectionBranch)
        .doc(branchId)
        .snapshots()
        .map((snap) {
          final data = snap.data() ?? {};
          final raw = data['bulkIngredientReservations'];
          if (raw is! Map) return <String, double>{};
          return raw.cast<String, dynamic>().map(
                (k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0.0),
              );
        });

    final recipeStream = _db
        .collection(AppConstants.collectionRecipes)
        .where('isActive', isEqualTo: true)
        .snapshots();

    final menuStream = _db
        .collection(AppConstants.collectionMenuItems)
        .where('branchIds', arrayContains: branchId)
        .snapshots();

    return Rx.combineLatest4<
      QuerySnapshot<Map<String, dynamic>>,
      Map<String, double>,
      QuerySnapshot<Map<String, dynamic>>,
      QuerySnapshot<Map<String, dynamic>>,
      Set<String>
    >(
      ingredientStream,
      reservationStream,
      recipeStream,
      menuStream,
      (ingredientSnap, reservations, recipeSnap, menuSnap) {
        return _calculateOutOfStockIds(branchId, ingredientSnap, reservations, recipeSnap, menuSnap);
      },
    ).debounceTime(const Duration(milliseconds: 300))
     .distinct((a, b) => a.length == b.length && a.containsAll(b))
     .shareReplay(maxSize: 1);
  }

  /// Returns a stream of detailed stock status for all menu items.
  Stream<Map<String, List<MenuItemStockStatus>>> streamMenuItemStockDetails({
    required String branchId,
  }) {
    final ingredientStream = _db
        .collection(AppConstants.collectionIngredients)
        .where('branchIds', arrayContains: branchId)
        .snapshots();

    final reservationStream = _db
        .collection(AppConstants.collectionBranch)
        .doc(branchId)
        .snapshots()
        .map((snap) {
          final data = snap.data() ?? {};
          final raw = data['bulkIngredientReservations'];
          if (raw is! Map) return <String, double>{};
          return raw.cast<String, dynamic>().map(
                (k, v) => MapEntry(k, (v as num?)?.toDouble() ?? 0.0),
              );
        });

    final recipeStream = _db
        .collection(AppConstants.collectionRecipes)
        .where('isActive', isEqualTo: true)
        .snapshots();

    final menuStream = _db
        .collection(AppConstants.collectionMenuItems)
        .where('branchIds', arrayContains: branchId)
        .snapshots();

    return Rx.combineLatest4<
      QuerySnapshot<Map<String, dynamic>>,
      Map<String, double>,
      QuerySnapshot<Map<String, dynamic>>,
      QuerySnapshot<Map<String, dynamic>>,
      Map<String, List<MenuItemStockStatus>>
    >(
      ingredientStream,
      reservationStream,
      recipeStream,
      menuStream,
      (ingredientSnap, reservations, recipeSnap, menuSnap) {
        final ingredientMap = _buildIngredientMap(branchId, ingredientSnap, reservations);
        final recipeMaps = _buildRecipeMaps(recipeSnap);

        final results = <String, List<MenuItemStockStatus>>{};
        for (final doc in menuSnap.docs) {
          final data = doc.data();
          final menuItemId = doc.id;
          final recipeId = data['recipeId']?.toString() ?? '';
          
          final recipe = recipeMaps.byId[recipeId] ?? recipeMaps.byMenu[menuItemId];
          if (recipe == null) continue;

          final issues = <MenuItemStockStatus>[];
          for (final line in recipe.ingredients) {
            final ing = ingredientMap[line.ingredientId];
            if (ing == null) {
              issues.add(MenuItemStockStatus(
                severity: MenuItemStockSeverity.out,
                reason: 'Ingredient "${line.ingredientId}" is not assigned to this branch.',
              ));
              continue;
            }

            final status = assessMenuItemStatus(
              branchId: branchId,
              ingredient: ing,
              requiredQty: line.quantity,
              lineUnit: line.unit,
            );
            if (status.severity != MenuItemStockSeverity.ok) {
              issues.add(status);
            }
          }
          if (issues.isNotEmpty) {
            results[menuItemId] = issues;
          }
        }
        return results;
      },
    );
  }

  Map<String, IngredientModel> _buildIngredientMap(
      String branchId, QuerySnapshot<Map<String, dynamic>> snap, Map<String, double> reservations) {
    final map = <String, IngredientModel>{};
    for (final doc in snap.docs) {
      try {
        final ingredient = IngredientModel.fromFirestore(doc);
        // Bulk-order reservation from Branch doc — clamp to 0 to guard against
        // negative values that can occur if increment/decrement ops race.
        final bulkReserved = (reservations[ingredient.id] ?? 0.0).clamp(0.0, double.infinity);
        // Existing ingredient-level reservations (e.g. manual holds)
        final existingReserved = ingredient.branchReservedStocks[branchId] ?? 0.0;
        // ADDITIVE: total reserved = ingredient-level + bulk-order-level
        final totalReserved = existingReserved + bulkReserved;
        map[ingredient.id] = ingredient.copyWith(
          branchReservedStocks: {
            ...ingredient.branchReservedStocks,
            branchId: totalReserved,
          },
        );
      } catch (_) {}
    }
    return map;
  }

  RecipeMapResult _buildRecipeMaps(QuerySnapshot<Map<String, dynamic>> snap) {
    final byId = <String, RecipeModel>{};
    final byMenu = <String, RecipeModel>{};
    for (final doc in snap.docs) {
      try {
        final recipe = RecipeModel.fromFirestore(doc);
        byId[recipe.id] = recipe;
        if (recipe.linkedMenuItemId?.isNotEmpty == true) {
          byMenu[recipe.linkedMenuItemId!] = recipe;
        }
      } catch (_) {}
    }
    return RecipeMapResult(byId, byMenu);
  }

  Set<String> _calculateOutOfStockIds(
    String branchId,
    QuerySnapshot<Map<String, dynamic>> ingredientSnap,
    Map<String, double> reservations,
    QuerySnapshot<Map<String, dynamic>> recipeSnap,
    QuerySnapshot<Map<String, dynamic>> menuSnap,
  ) {
    final ingredientMap = _buildIngredientMap(branchId, ingredientSnap, reservations);
    final recipeMaps = _buildRecipeMaps(recipeSnap);
    
    final outOfStockIds = <String>{};
    for (final doc in menuSnap.docs) {
      final data = doc.data();
      final menuItemId = doc.id;
      final recipeId = data['recipeId']?.toString() ?? '';
      
      final recipe = recipeMaps.byId[recipeId] ?? recipeMaps.byMenu[menuItemId];
      if (recipe == null) continue;

      for (final line in recipe.ingredients) {
        if (line.ingredientId.isEmpty || line.quantity <= 0) continue;
        
        final ing = ingredientMap[line.ingredientId];
        if (ing == null) {
          // Ingredient not assigned to this branch — skip but don't flag OOS
          // (it may be a central kitchen ingredient handled separately)
          debugPrint('⚠️ StockAssessment[$menuItemId]: ingredient ${line.ingredientId} not in branch $branchId — skipping');
          continue;
        }

        final converted = IngredientService.convertUnit(line.quantity, line.unit, ing.unit);
        if (converted == null) {
          // Unit conversion impossible — treat as OOS only if conversion is required
          if (line.unit.isNotEmpty && ing.unit.isNotEmpty && line.unit != ing.unit) {
            debugPrint('⚠️ StockAssessment[$menuItemId]: unit conversion ${line.unit}→${ing.unit} failed for ${ing.name}');
            outOfStockIds.add(menuItemId);
            break;
          }
          continue;
        }
        
        final available = ing.getAvailable(branchId);
        if (available < converted) {
          debugPrint('⚠️ StockAssessment[$menuItemId]: ${ing.name} needs $converted${ing.unit} but only $available${ing.unit} available (onHand=${ing.getStock(branchId)}, reserved=${ing.getReserved(branchId)})');
          outOfStockIds.add(menuItemId);
          break;
        }
      }
    }
    return outOfStockIds;
  }

  MenuItemStockAssessment assessDraftMenuItem({
    required String menuItemId,
    required String menuItemName,
    String? recipeId,
    String? recipeName,
    required List<RecipeIngredientLine> ingredientLines,
    required List<IngredientModel> ingredients,
    int quantity = 1,
    List<String>? branchIds,
  }) {
    final effectiveQuantity = quantity < 1 ? 1 : quantity;
    final warnings = <String>[];
    final issues = <MenuItemIngredientIssue>[];
    
    final hasSpecificBranches = branchIds != null && branchIds.isNotEmpty;

    final ingredientMap = <String, IngredientModel>{
      for (final ingredient in ingredients)
        if (!hasSpecificBranches || ingredient.branchIds.any((id) => branchIds.contains(id)))
          ingredient.id: ingredient,
    };

    final cleanedLines =
        ingredientLines.where((line) => line.ingredientId.isNotEmpty).toList();

    if (cleanedLines.isEmpty) {
      warnings.add(
        'No ingredient lines are linked to this dish. Stock alerts cannot be generated for it.',
      );
      return MenuItemStockAssessment(
        menuItemId: menuItemId,
        menuItemName: menuItemName,
        recipeId: recipeId,
        recipeName: recipeName,
        hasRecipeLink: recipeId?.isNotEmpty == true || cleanedLines.isNotEmpty,
        warnings: warnings,
        ingredientIssues: const [],
      );
    }

    for (final line in cleanedLines) {
      if (line.quantity <= 0) continue;

      final ingredient = ingredientMap[line.ingredientId];
      if (ingredient == null) {
        issues.add(
          MenuItemIngredientIssue(
            ingredientId: line.ingredientId,
            ingredientName: line.ingredientName.isNotEmpty
                ? line.ingredientName
                : 'Missing ingredient',
            availableStock: 0,
            requiredStock: line.quantity * effectiveQuantity,
            unit: line.unit,
            possibleServings: 0,
            minStockThreshold: 0,
            severity: MenuItemStockSeverity.out,
            note: 'Ingredient record is missing, inactive, or not assigned to the selected branches.',
          ),
        );
        continue;
      }

      var requiredStock = line.quantity * effectiveQuantity;
      var displayUnit = ingredient.unit.isNotEmpty ? ingredient.unit : line.unit;
      String? note;

      if (line.unit.isNotEmpty &&
          ingredient.unit.isNotEmpty &&
          line.unit != ingredient.unit) {
        final converted = IngredientService.convertUnit(
          requiredStock,
          line.unit,
          ingredient.unit,
        );
        if (converted == null) {
          issues.add(
            MenuItemIngredientIssue(
              ingredientId: ingredient.id,
              ingredientName: ingredient.name,
              availableStock: hasSpecificBranches 
                  ? ingredient.getStockForBranches(branchIds) 
                  : ingredient.getStock(ingredient.branchIds.isNotEmpty ? ingredient.branchIds.first : 'default'),
              requiredStock: requiredStock,
              unit: ingredient.unit,
              possibleServings: 0,
              minStockThreshold: hasSpecificBranches 
                  ? ingredient.getMinThresholdForBranches(branchIds) 
                  : ingredient.getMinThreshold(ingredient.branchIds.isNotEmpty ? ingredient.branchIds.first : 'default'),
              severity: MenuItemStockSeverity.out,
              note: 'Unit conversion failed: ${line.unit} cannot be converted to ${ingredient.unit}.',
            ),
          );
          continue;
        }
        requiredStock = converted;
        displayUnit = ingredient.unit;
      }

      if (requiredStock <= 0) continue;

      final availableStock = hasSpecificBranches 
          ? ingredient.getAvailableForBranches(branchIds) 
          : ingredient.getAvailable(ingredient.branchIds.isNotEmpty ? ingredient.branchIds.first : 'default');
      
      final minThreshold = hasSpecificBranches 
          ? ingredient.getMinThresholdForBranches(branchIds) 
          : ingredient.getMinThreshold(ingredient.branchIds.isNotEmpty ? ingredient.branchIds.first : 'default');

      final possibleServings = (availableStock / requiredStock).floor();
      MenuItemStockSeverity severity = MenuItemStockSeverity.ok;
      
      final isOut = hasSpecificBranches 
          ? ingredient.isOutOfStockForBranches(branchIds) 
          : ingredient.isOutOfStock(ingredient.branchIds.isNotEmpty ? ingredient.branchIds.first : 'default');

      final isLow = hasSpecificBranches 
          ? ingredient.isLowStockForBranches(branchIds) 
          : ingredient.isLowStock(ingredient.branchIds.isNotEmpty ? ingredient.branchIds.first : 'default');

      if (isOut || possibleServings <= 0) {
        severity = MenuItemStockSeverity.out;
        final reserved = hasSpecificBranches 
            ? ingredient.getReservedForBranches(branchIds) 
            : ingredient.getReserved(ingredient.branchIds.isNotEmpty ? ingredient.branchIds.first : 'default');
        note = reserved > 0 
            ? 'Insufficient available stock ($availableStock ${ingredient.unit} remaining after bulk order reservations).'
            : 'Required stock is not available.';
      } else if (isLow || possibleServings <= 5) {
        severity = MenuItemStockSeverity.low;
        note = isLow
            ? 'Ingredient is already below its minimum stock threshold.'
            : 'Only a few servings are left at the current stock level.';
      }

      if (severity == MenuItemStockSeverity.ok) continue;

      issues.add(
        MenuItemIngredientIssue(
          ingredientId: ingredient.id,
          ingredientName: ingredient.name,
          availableStock: availableStock,
          requiredStock: requiredStock,
          unit: displayUnit,
          possibleServings: possibleServings,
          minStockThreshold: minThreshold,
          severity: severity,
          note: note,
        ),
      );
    }

    issues.sort((a, b) {
      final severityCompare = _severityRank(a.severity).compareTo(_severityRank(b.severity));
      if (severityCompare != 0) return severityCompare;
      return a.ingredientName.toLowerCase().compareTo(b.ingredientName.toLowerCase());
    });

    return MenuItemStockAssessment(
      menuItemId: menuItemId,
      menuItemName: menuItemName,
      recipeId: recipeId,
      recipeName: recipeName,
      hasRecipeLink: recipeId?.isNotEmpty == true || cleanedLines.isNotEmpty,
      warnings: warnings,
      ingredientIssues: issues,
    );
  }

  Future<DocumentSnapshot<Map<String, dynamic>>?> _resolveRecipeSnapshot({
    required String menuItemId,
    required String recipeId,
  }) async {
    if (recipeId.isNotEmpty) {
      final recipeSnap = await _db.collection(AppConstants.collectionRecipes).doc(recipeId).get();
      final recipeData = recipeSnap.data();
      if (recipeSnap.exists && (recipeData?['isActive'] ?? true) == true) {
        return recipeSnap;
      }
    }

    final fallbackQuery = await _db
        .collection(AppConstants.collectionRecipes)
        .where('linkedMenuItemId', isEqualTo: menuItemId)
        .where('isActive', isEqualTo: true)
        .limit(1)
        .get();

    return fallbackQuery.docs.isEmpty ? null : fallbackQuery.docs.first;
  }

  MenuItemStockStatus assessMenuItemStatus({
    required String branchId,
    required IngredientModel ingredient,
    required double requiredQty,
    required String lineUnit,
  }) {
    final available = ingredient.getAvailable(branchId);
    final convertedRequired = IngredientService.convertUnit(requiredQty, lineUnit, ingredient.unit);

    if (convertedRequired == null) {
      return MenuItemStockStatus(
        severity: MenuItemStockSeverity.out,
        reason: 'Invalid unit conversion from $lineUnit to ${ingredient.unit}',
      );
    }

    if (available < convertedRequired) {
      final deficit = convertedRequired - available;
      return MenuItemStockStatus(
        severity: MenuItemStockSeverity.out,
        reason: 'Insufficient stock: ${available.toStringAsFixed(2)}${ingredient.unit} available, needs ${convertedRequired.toStringAsFixed(2)}${ingredient.unit} (Short by ${deficit.toStringAsFixed(2)})',
        affectedIngredientId: ingredient.id,
        affectedIngredientName: ingredient.name,
      );
    }

    if (available < ingredient.getMinThreshold(branchId)) {
      return MenuItemStockStatus(
        severity: MenuItemStockSeverity.low,
        reason: 'Low stock: ${available.toStringAsFixed(2)}${ingredient.unit} remaining',
      );
    }

    return MenuItemStockStatus(severity: MenuItemStockSeverity.ok);
  }

  int _severityRank(MenuItemStockSeverity severity) {
    switch (severity) {
      case MenuItemStockSeverity.out: return 0;
      case MenuItemStockSeverity.low: return 1;
      case MenuItemStockSeverity.ok: return 2;
    }
  }
}
