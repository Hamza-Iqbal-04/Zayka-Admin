import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

import '../../Models/IngredientModel.dart';
import '../../Models/RecipeModel.dart';
import '../../constants.dart';
import '../ingredients/ingredient_service.dart';
import 'dish_stock_service.dart';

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
  final FirebaseFirestore? _customDb;
  MenuItemStockAssessmentService({FirebaseFirestore? db}) : _customDb = db;
  FirebaseFirestore get _db => _customDb ?? FirebaseFirestore.instance;

  static List<String> normalizeBranchList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((branchId) => branchId.toString().trim())
          .where((branchId) => branchId.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static bool hasExplicitManualOutOfStockField(Map<String, dynamic> data) {
    return data.containsKey('manualOutOfStockBranches');
  }

  static List<String> manualOutOfStockBranches(Map<String, dynamic> data) {
    return normalizeBranchList(data['manualOutOfStockBranches']);
  }

  static List<String> legacyOutOfStockBranches(Map<String, dynamic> data) {
    return normalizeBranchList(data['outOfStockBranches']);
  }

  static List<String> computedIngredientOutOfStockBranches(
      Map<String, dynamic> data) {
    final computed = normalizeBranchList(
      data['computedIngredientOutOfStockBranches'],
    );
    if (computed.isNotEmpty) return computed;
    return normalizeBranchList(data['dynamicOutOfStockBranches']);
  }

  static List<String> computedLowStockBranches(Map<String, dynamic> data) {
    return normalizeBranchList(data['computedLowStockBranches']);
  }

  static bool isComputedLowStockForBranch(
    Map<String, dynamic> data,
    String branchId,
  ) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return false;
    if (computedLowStockBranches(data).contains(cleanBranchId)) return true;

    final availability = data['computedAvailability'];
    if (availability is Map && availability[cleanBranchId] is Map) {
      final branchStatus =
          Map<String, dynamic>.from(availability[cleanBranchId] as Map);
      final severity =
          branchStatus['severity']?.toString().trim().toLowerCase();
      final reason = branchStatus['reason']?.toString().trim().toLowerCase();
      return severity == 'low' || reason == 'low_stock';
    }
    return false;
  }

  static bool isComputedIngredientOutOfStockForBranch(
    Map<String, dynamic> data,
    String branchId,
  ) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return false;
    if (DishStockService.getSellableStockFromData(data, cleanBranchId) > 0) {
      return false; // Pre-made dish portions are available from Central Kitchen transfer
    }
    return computedIngredientOutOfStockBranches(data).contains(cleanBranchId);
  }

  static bool isComputedUnavailableForBranch(
    Map<String, dynamic> data,
    String branchId,
  ) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return false;
    if (DishStockService.getSellableStockFromData(data, cleanBranchId) > 0) {
      return false; // Pre-made dish portions are available from Central Kitchen transfer
    }
    if (isComputedIngredientOutOfStockForBranch(data, cleanBranchId)) {
      return true;
    }

    final unavailableBranches = normalizeBranchList(
      data['computedUnavailableBranchIds'],
    );
    if (unavailableBranches.contains(cleanBranchId)) return true;

    final availability = data['computedAvailability'];
    if (availability is Map && availability[cleanBranchId] is Map) {
      final branchStatus =
          Map<String, dynamic>.from(availability[cleanBranchId] as Map);
      final isAvailable = branchStatus['isAvailable'];
      if (isAvailable == false) return true;
      final severity =
          branchStatus['severity']?.toString().trim().toLowerCase();
      final reason = branchStatus['reason']?.toString().trim().toLowerCase();
      return severity == 'out' ||
          severity == 'unavailable' ||
          reason == 'out_of_stock' ||
          reason == 'ingredient_out_of_stock' ||
          reason == 'missing_recipe' ||
          reason == 'missing_ingredient' ||
          reason == 'invalid_unit_conversion';
    }

    return false;
  }

  static String? computedUnavailableReasonForBranch(
    Map<String, dynamic> data,
    String branchId,
  ) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return null;

    final reasons = data['computedUnavailableReasons'];
    if (reasons is Map && reasons[cleanBranchId] != null) {
      final reason = reasons[cleanBranchId].toString().trim();
      if (reason.isNotEmpty) return reason;
    }

    final availability = data['computedAvailability'];
    if (availability is Map && availability[cleanBranchId] is Map) {
      final branchStatus =
          Map<String, dynamic>.from(availability[cleanBranchId] as Map);
      final reason = branchStatus['reason']?.toString().trim() ?? '';
      if (reason.isNotEmpty) return reason;
    }

    return null;
  }

  /// Canonical manual override check.
  ///
  /// `manualOutOfStockBranches` is the source of truth going forward. The old
  /// `outOfStockBranches` field was previously used for both manual and
  /// ingredient-derived stock states, so recipe-linked legacy values are not
  /// treated as manual overrides. Live recipe/ingredient streams handle those.
  static bool isManuallyOutOfStockForBranch(
    Map<String, dynamic> data,
    String branchId,
  ) {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return false;

    // Overriding factor: if Central Kitchen transferred portions, it's explicitly available for POS
    if (DishStockService.getSellableStockFromData(data, cleanBranchId) > 0) {
      return false;
    }

    if (hasExplicitManualOutOfStockField(data)) {
      return manualOutOfStockBranches(data).contains(cleanBranchId);
    }

    final overrideSource =
        (data['outOfStockOverrideSource'] ?? '').toString().trim();
    if (overrideSource != 'manual') return false;
    return legacyOutOfStockBranches(data).contains(cleanBranchId);
  }

  static Map<String, dynamic> manualOutOfStockUpdate({
    required Iterable<String> branchIds,
    required bool isOutOfStock,
    String? updatedBy,
  }) {
    final cleanBranchIds = normalizeBranchList(branchIds);

    if (isOutOfStock) {
      // Turning Manual OOS ON: mark branch as manually out of stock and ensure it's in outOfStockBranches.
      if (cleanBranchIds.isEmpty) return {};
      return {
        'manualOutOfStockBranches': FieldValue.arrayUnion(cleanBranchIds),
        'outOfStockBranches': FieldValue.arrayUnion(cleanBranchIds),
        'outOfStockOverrideSource': 'manual',
        'outOfStockOverrideUpdatedAt': FieldValue.serverTimestamp(),
        if (updatedBy?.trim().isNotEmpty == true)
          'outOfStockOverrideUpdatedBy': updatedBy!.trim(),
      };
    } else {
      // Turning Manual OOS OFF: remove branch from manualOutOfStockBranches.
      // [FIX] NEVER remove from computedIngredientOutOfStockBranches or dynamicOutOfStockBranches.
      // The auto-out-of-stock engine controls ingredient-derived stock states independently.
      if (cleanBranchIds.isEmpty) return {};
      return {
        'manualOutOfStockBranches': FieldValue.arrayRemove(cleanBranchIds),
        'outOfStockOverrideSource': 'manual',
        'outOfStockOverrideUpdatedAt': FieldValue.serverTimestamp(),
        if (updatedBy?.trim().isNotEmpty == true)
          'outOfStockOverrideUpdatedBy': updatedBy!.trim(),
      };
    }
  }

  /// Builds a complete, atomic dictionary of availability and out-of-stock fields
  /// for a menu item across [targetBranchIds].
  ///
  /// This bridges real-time client assessment with Firestore document persistence,
  /// ensuring that when a menu item is saved, its out-of-stock and low-stock states
  /// are immediately and synchronously recorded without waiting for asynchronous background triggers.
  static Map<String, dynamic> buildComputedAvailabilityFields({
    required List<String> targetBranchIds,
    required Map<String, MenuItemStockAssessment> assessmentsByBranch,
    required bool isManualOutOfStock,
    Map<String, dynamic>? existingData,
    String? updatedBy,
  }) {
    final cleanTargetBranches = normalizeBranchList(targetBranchIds);
    final existingDataMap = existingData ?? const <String, dynamic>{};

    // Existing manual branches: if isManualOutOfStock is true, add cleanTargetBranches.
    // If false, remove cleanTargetBranches from existing manual branches.
    final existingManual = Set<String>.from(manualOutOfStockBranches(existingDataMap));
    if (isManualOutOfStock) {
      existingManual.addAll(cleanTargetBranches);
    } else {
      existingManual.removeAll(cleanTargetBranches);
    }
    final manualBranchesList = existingManual.toList()..sort();

    final computedIngredientOut = <String>[];
    final computedLowStock = <String>[];
    final computedUnavailableReasons = <String, String>{};
    final computedAvailableBranchIds = <String>[];
    final computedUnavailableBranchIds = <String>[];
    final computedAvailabilityMap = <String, dynamic>{};

    for (final branchId in cleanTargetBranches) {
      final assessment = assessmentsByBranch[branchId];
      final hasBlocking = assessment?.hasBlockingIssues ?? false;
      final hasLowStock = assessment?.hasLowStockIssues ?? false;

      // Extract first blocking issue reason or custom warning
      String? reason;
      if (hasBlocking && assessment != null) {
        final blockingIssue = assessment.ingredientIssues
            .where((issue) => issue.isBlocking)
            .firstOrNull;
        if (blockingIssue != null) {
          reason = blockingIssue.note?.isNotEmpty == true
              ? '${blockingIssue.ingredientName}: ${blockingIssue.note}'
              : '${blockingIssue.ingredientName} is out of stock (${blockingIssue.availableStock} ${blockingIssue.unit} available, ${blockingIssue.requiredStock} ${blockingIssue.unit} required).';
        } else if (assessment.warnings.isNotEmpty) {
          reason = assessment.warnings.first;
        }
      }

      final isManual = existingManual.contains(branchId);
      final isOut = hasBlocking;
      final isSellable = !hasBlocking && !isManual;

      if (hasBlocking) {
        computedIngredientOut.add(branchId);
        if (reason != null && reason.isNotEmpty) {
          computedUnavailableReasons[branchId] = reason;
        }
      }

      if (hasLowStock) {
        computedLowStock.add(branchId);
      }

      if (isSellable) {
        computedAvailableBranchIds.add(branchId);
      } else {
        computedUnavailableBranchIds.add(branchId);
      }

      computedAvailabilityMap[branchId] = {
        'isAvailable': isSellable,
        'isIngredientOutOfStock': isOut,
        'isManualOutOfStock': isManual,
        'reason': reason ?? (isManual ? 'Manually marked out of stock' : (isSellable ? 'Available' : 'Unavailable')),
        'severity': isOut ? 'out' : (hasLowStock ? 'low' : (isSellable ? 'ok' : 'unavailable')),
      };
    }

    final effectiveOutOfStock = <String>{
      ...existingManual,
      ...computedIngredientOut,
    }.toList()
      ..sort();

    return {
      'computedIngredientOutOfStockBranches': computedIngredientOut..sort(),
      'dynamicOutOfStockBranches': computedIngredientOut..sort(),
      'computedLowStockBranches': computedLowStock..sort(),
      'computedUnavailableReasons': computedUnavailableReasons,
      'computedAvailableBranchIds': computedAvailableBranchIds..sort(),
      'computedUnavailableBranchIds': computedUnavailableBranchIds..sort(),
      'manualOutOfStockBranches': manualBranchesList,
      'outOfStockBranches': effectiveOutOfStock,
      'computedAvailability': computedAvailabilityMap,
      'hasComputedAvailability': true,
      'computedAvailabilitySource': 'admin_client',
      'computedAvailabilityUpdatedAt': FieldValue.serverTimestamp(),
      if (updatedBy != null && updatedBy.trim().isNotEmpty)
        'outOfStockOverrideUpdatedBy': updatedBy.trim(),
    };
  }

  static Map<String, dynamic> manualOutOfStockCreateFields({
    required Iterable<String> branchIds,
    required bool isOutOfStock,
    String? updatedBy,
  }) {
    final cleanBranchIds = isOutOfStock ? normalizeBranchList(branchIds) : [];
    return {
      'manualOutOfStockBranches': cleanBranchIds,
      'outOfStockBranches': cleanBranchIds,
      'outOfStockOverrideSource': 'manual',
      'outOfStockOverrideUpdatedAt': FieldValue.serverTimestamp(),
      if (updatedBy?.trim().isNotEmpty == true)
        'outOfStockOverrideUpdatedBy': updatedBy!.trim(),
    };
  }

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

    Map<String, dynamic>? menuData;
    if (resolvedRecipeId.isEmpty || branchId != null) {
      final menuSnap = await _db
          .collection(AppConstants.collectionMenuItems)
          .doc(menuItemId)
          .get();
      menuData = menuSnap.data();
      if (menuData != null) {
        resolvedName = (menuData['name'] ?? resolvedName).toString();
        if (resolvedRecipeId.isEmpty) {
          resolvedRecipeId = (menuData['recipeId'] ?? '').toString().trim();
        }
      }
    }

    // Ready-to-serve Central Kitchen pre-portioned stock check:
    if (branchId != null && menuData != null) {
      final sellablePortions =
          DishStockService.getSellableStockFromData(menuData, branchId);
      if (sellablePortions >= quantity) {
        return MenuItemStockAssessment(
          menuItemId: menuItemId,
          menuItemName: resolvedName,
          recipeId: resolvedRecipeId.isEmpty ? null : resolvedRecipeId,
          recipeName: null,
          hasRecipeLink: true,
          warnings: const [],
          ingredientIssues: const [],
        );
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
        final branchSnap = await _db
            .collection(AppConstants.collectionBranch)
            .doc(branchId)
            .get();
        final branchData = branchSnap.data() ?? {};
        final reservations = branchData['bulkIngredientReservations'];
        if (reservations is Map) {
          final resMap = reservations.cast<String, dynamic>().map(
                (k, v) => MapEntry(k, _safeDouble(v)),
              );

          updatedIngredients = ingredients.map((ing) {
            final res = resMap[ing.id];
            if (res == null || res == 0) return ing;
            final currentRes = ing.branchReservedStocks[branchId] ?? 0.0;
            return ing.copyWith(
              branchReservedStocks: {
                ...ing.branchReservedStocks,
                branchId: currentRes + res,
              },
            );
          }).toList();
        }
      } catch (e) {
        debugPrint(
            'MenuItemStockAssessmentService: Error merging reservations: $e');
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
            (k, v) => MapEntry(k, _safeDouble(v)),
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
            Set<String>>(
      ingredientStream,
      reservationStream,
      recipeStream,
      menuStream,
      (ingredientSnap, reservations, recipeSnap, menuSnap) {
        return _calculateOutOfStockIds(
            branchId, ingredientSnap, reservations, recipeSnap, menuSnap);
      },
    )
        .debounceTime(const Duration(milliseconds: 300))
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
            (k, v) => MapEntry(k, _safeDouble(v)),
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
            Map<String, List<MenuItemStockStatus>>>(
      ingredientStream,
      reservationStream,
      recipeStream,
      menuStream,
      (ingredientSnap, reservations, recipeSnap, menuSnap) {
        final ingredientMap =
            _buildIngredientMap(branchId, ingredientSnap, reservations);
        final recipeMaps = _buildRecipeMaps(recipeSnap);

        final results = <String, List<MenuItemStockStatus>>{};
        for (final doc in menuSnap.docs) {
          final data = doc.data();
          final menuItemId = doc.id;
          final recipeId = data['recipeId']?.toString() ?? '';

          final recipe =
              recipeMaps.byId[recipeId] ?? recipeMaps.byMenu[menuItemId];
          if (recipe == null) continue;

          final issues = <MenuItemStockStatus>[];
          for (final line in recipe.ingredients) {
            final ing = ingredientMap[line.ingredientId];
            if (ing == null) {
              issues.add(MenuItemStockStatus(
                severity: MenuItemStockSeverity.out,
                reason:
                    'Ingredient "${line.ingredientId}" is not assigned to this branch.',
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
    )
        .debounceTime(const Duration(milliseconds: 300))
        .distinct(_stockDetailsEqual)
        .shareReplay(maxSize: 1);
  }

  bool _stockDetailsEqual(
    Map<String, List<MenuItemStockStatus>> previous,
    Map<String, List<MenuItemStockStatus>> next,
  ) {
    if (previous.length != next.length) return false;
    for (final entry in previous.entries) {
      final nextIssues = next[entry.key];
      if (nextIssues == null || nextIssues.length != entry.value.length) {
        return false;
      }
      for (var i = 0; i < entry.value.length; i++) {
        final a = entry.value[i];
        final b = nextIssues[i];
        if (a.severity != b.severity ||
            a.reason != b.reason ||
            a.affectedIngredientId != b.affectedIngredientId ||
            a.affectedIngredientName != b.affectedIngredientName) {
          return false;
        }
      }
    }
    return true;
  }

  Map<String, IngredientModel> _buildIngredientMap(
      String branchId,
      QuerySnapshot<Map<String, dynamic>> snap,
      Map<String, double> reservations) {
    final map = <String, IngredientModel>{};
    for (final doc in snap.docs) {
      try {
        final ingredient = IngredientModel.fromFirestore(doc);
        // Bulk-order reservation from Branch doc — clamp to 0 to guard against
        // negative values that can occur if increment/decrement ops race.
        final bulkReserved = (reservations[ingredient.id] ?? 0.0)
            .clamp(0.0, double.infinity)
            .toDouble();
        // Existing ingredient-level reservations (e.g. manual holds)
        final existingReserved =
            ingredient.branchReservedStocks[branchId] ?? 0.0;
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
    final ingredientMap =
        _buildIngredientMap(branchId, ingredientSnap, reservations);
    final recipeMaps = _buildRecipeMaps(recipeSnap);

    final outOfStockIds = <String>{};
    for (final doc in menuSnap.docs) {
      final data = doc.data();
      final menuItemId = doc.id;

      // Ready-to-serve portion stock overrides raw ingredient depletion:
      if (DishStockService.getSellableStockFromData(data, branchId) > 0) {
        continue;
      }

      final recipeId = data['recipeId']?.toString() ?? '';

      final recipe = recipeMaps.byId[recipeId] ?? recipeMaps.byMenu[menuItemId];
      if (recipe == null) continue;

      for (final line in recipe.ingredients) {
        if (line.ingredientId.isEmpty || line.quantity <= 0) continue;

        final ing = ingredientMap[line.ingredientId];
        if (ing == null ||
            (ing.branchIds.isNotEmpty && !ing.branchIds.contains(branchId))) {
          // Ingredient missing, inactive, or not assigned to this branch
          outOfStockIds.add(menuItemId);
          break;
        }

        final lineUnit =
            line.unit.trim().isNotEmpty ? line.unit.trim() : ing.unit;
        final converted =
            IngredientService.convertUnit(line.quantity, lineUnit, ing.unit);
        if (converted == null) {
          // Unit conversion impossible — dish cannot be prepared
          outOfStockIds.add(menuItemId);
          break;
        }

        final effYield = (ing.yieldPercent > 0 && ing.yieldPercent <= 100)
            ? ing.yieldPercent / 100.0
            : 1.0;
        final rawRequired = converted / effYield;

        final available = ing.getAvailable(branchId);
        if (available < rawRequired) {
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
        if (!hasSpecificBranches ||
            ingredient.branchIds.any((id) => branchIds.contains(id)))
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
            note:
                'Ingredient record is missing, inactive, or not assigned to the selected branches.',
          ),
        );
        continue;
      }

      var requiredStock = line.quantity * effectiveQuantity;
      var displayUnit =
          ingredient.unit.isNotEmpty ? ingredient.unit : line.unit;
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
                  ? ingredient.getAvailableForBranches(branchIds)
                  : ingredient.getAvailable(_fallbackBranchId(ingredient)),
              requiredStock: requiredStock,
              unit: ingredient.unit,
              possibleServings: 0,
              minStockThreshold: hasSpecificBranches
                  ? ingredient.getMinThresholdForBranches(branchIds)
                  : ingredient.getMinThreshold(_fallbackBranchId(ingredient)),
              severity: MenuItemStockSeverity.out,
              note:
                  'Unit conversion failed: ${line.unit} cannot be converted to ${ingredient.unit}.',
            ),
          );
          continue;
        }
        requiredStock = converted;
        displayUnit = ingredient.unit;
      }

      final effYield = (ingredient.yieldPercent > 0 && ingredient.yieldPercent <= 100)
          ? ingredient.yieldPercent / 100.0
          : 1.0;
      requiredStock = requiredStock / effYield;

      if (requiredStock <= 0) continue;

      final availableStock = hasSpecificBranches
          ? ingredient.getAvailableForBranches(branchIds)
          : ingredient.getAvailable(_fallbackBranchId(ingredient));

      final minThreshold = hasSpecificBranches
          ? ingredient.getMinThresholdForBranches(branchIds)
          : ingredient.getMinThreshold(_fallbackBranchId(ingredient));

      final possibleServings = (availableStock / requiredStock).floor();
      MenuItemStockSeverity severity = MenuItemStockSeverity.ok;

      final isOut = hasSpecificBranches
          ? ingredient.isOutOfStockForBranches(branchIds)
          : ingredient.isOutOfStock(_fallbackBranchId(ingredient));

      final isLow = hasSpecificBranches
          ? ingredient.isLowStockForBranches(branchIds)
          : ingredient.isLowStock(_fallbackBranchId(ingredient));

      if (isOut || possibleServings <= 0) {
        severity = MenuItemStockSeverity.out;
        final reserved = hasSpecificBranches
            ? ingredient.getReservedForBranches(branchIds)
            : ingredient.getReserved(_fallbackBranchId(ingredient));
        final expiredStock = hasSpecificBranches
            ? ingredient.getExpiredStockForBranches(branchIds)
            : ingredient.getExpiredStock(_fallbackBranchId(ingredient));

        if (expiredStock > 0 && availableStock < requiredStock) {
          note =
              'All or part of remaining stock ($expiredStock ${ingredient.unit}) has expired and cannot be served.';
        } else if (reserved > 0) {
          note =
              'Insufficient available stock ($availableStock ${ingredient.unit} remaining after bulk order reservations).';
        } else {
          note = 'Required stock is not available.';
        }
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
      final severityCompare =
          _severityRank(a.severity).compareTo(_severityRank(b.severity));
      if (severityCompare != 0) return severityCompare;
      return a.ingredientName
          .toLowerCase()
          .compareTo(b.ingredientName.toLowerCase());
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
      final recipeSnap = await _db
          .collection(AppConstants.collectionRecipes)
          .doc(recipeId)
          .get();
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
    final effectiveLineUnit =
        lineUnit.trim().isNotEmpty ? lineUnit.trim() : ingredient.unit;
    final convertedRequired = IngredientService.convertUnit(
      requiredQty,
      effectiveLineUnit,
      ingredient.unit,
    );

    if (convertedRequired == null) {
      return MenuItemStockStatus(
        severity: MenuItemStockSeverity.out,
        reason:
            'Invalid unit conversion from $effectiveLineUnit to ${ingredient.unit}',
      );
    }

    final effYield = (ingredient.yieldPercent > 0 && ingredient.yieldPercent <= 100)
        ? ingredient.yieldPercent / 100.0
        : 1.0;
    final effectiveRawRequired = convertedRequired / effYield;

    if (available < effectiveRawRequired) {
      final deficit = effectiveRawRequired - available;
      return MenuItemStockStatus(
        severity: MenuItemStockSeverity.out,
        reason:
            'Insufficient stock: ${available.toStringAsFixed(2)}${ingredient.unit} available, needs ${effectiveRawRequired.toStringAsFixed(2)}${ingredient.unit} (Short by ${deficit.toStringAsFixed(2)})',
        affectedIngredientId: ingredient.id,
        affectedIngredientName: ingredient.name,
      );
    }

    if (available < ingredient.getMinThreshold(branchId)) {
      return MenuItemStockStatus(
        severity: MenuItemStockSeverity.low,
        reason:
            'Low stock: ${available.toStringAsFixed(2)}${ingredient.unit} remaining',
      );
    }

    return MenuItemStockStatus(severity: MenuItemStockSeverity.ok);
  }

  int _severityRank(MenuItemStockSeverity severity) {
    switch (severity) {
      case MenuItemStockSeverity.out:
        return 0;
      case MenuItemStockSeverity.low:
        return 1;
      case MenuItemStockSeverity.ok:
        return 2;
    }
  }

  String _fallbackBranchId(IngredientModel ingredient) {
    if (ingredient.branchIds.isNotEmpty) return ingredient.branchIds.first;
    if (ingredient.branchStocks.isNotEmpty) {
      return ingredient.branchStocks.keys.first;
    }
    if (ingredient.branchMinThresholds.isNotEmpty) {
      return ingredient.branchMinThresholds.keys.first;
    }
    return '';
  }
}

double _safeDouble(dynamic value) {
  if (value is num) {
    return value.toDouble().clamp(0.0, double.infinity).toDouble();
  }
  if (value is String) {
    final parsed = double.tryParse(value.replaceAll(',', '').trim());
    if (parsed != null && parsed.isFinite) {
      return parsed.clamp(0.0, double.infinity).toDouble();
    }
  }
  return 0.0;
}
