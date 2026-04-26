

class ReorderPrediction {
  final String ingredientId;
  final String ingredientName;
  final String ingredientUnit;
  final double costPerUnit;
  final String supplierName;
  final String supplierId;
  final double currentStock;
  final double avgDailyConsumption;
  final double suggestedOrderQty;
  final int daysUntilStockout;
  final String urgency; // 'critical' | 'urgent' | 'soon'
  final String? aiRecommendation;
  /// Per-branch stock breakdown: branchId → stock level.
  /// Allows the UI to show which specific branches have issues.
  final Map<String, double> branchStockBreakdown;

  ReorderPrediction({
    required this.ingredientId,
    required this.ingredientName,
    required this.ingredientUnit,
    required this.costPerUnit,
    required this.supplierName,
    required this.supplierId,
    required this.currentStock,
    required this.avgDailyConsumption,
    required this.suggestedOrderQty,
    required this.daysUntilStockout,
    required this.urgency,
    this.aiRecommendation,
    this.branchStockBreakdown = const {},
  });

  Map<String, dynamic> toJson() {
    return {
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'ingredientUnit': ingredientUnit,
      'costPerUnit': costPerUnit,
      'supplierName': supplierName,
      'supplierId': supplierId,
      'currentStock': currentStock,
      'avgDailyConsumption': avgDailyConsumption,
      'suggestedOrderQty': suggestedOrderQty,
      'daysUntilStockout': daysUntilStockout,
      'urgency': urgency,
      'aiRecommendation': aiRecommendation,
      'branchStockBreakdown': branchStockBreakdown,
    };
  }

  factory ReorderPrediction.fromJson(Map<String, dynamic> json) {
    return ReorderPrediction(
      ingredientId: json['ingredientId'] ?? '',
      ingredientName: json['ingredientName'] ?? '',
      ingredientUnit: json['ingredientUnit'] ?? 'pcs',
      costPerUnit: (json['costPerUnit'] as num?)?.toDouble() ?? 0.0,
      supplierName: json['supplierName'] ?? '',
      supplierId: json['supplierId'] ?? '',
      currentStock: (json['currentStock'] as num?)?.toDouble() ?? 0.0,
      avgDailyConsumption:
          (json['avgDailyConsumption'] as num?)?.toDouble() ?? 0.0,
      suggestedOrderQty: (json['suggestedOrderQty'] as num?)?.toDouble() ?? 0.0,
      daysUntilStockout: (json['daysUntilStockout'] as num?)?.toInt() ?? 0,
      urgency: json['urgency'] ?? 'Medium',
      aiRecommendation: json['aiRecommendation'],
      branchStockBreakdown: (json['branchStockBreakdown'] as Map<String, dynamic>?)
          ?.map((k, v) => MapEntry(k, (v as num).toDouble())) ?? {},
    );
  }
}

class AnomalyAlert {
  final String type; // 'revenue' | 'inventory' | 'operational'
  final String severity; // 'info' | 'warning' | 'critical'
  final String title;
  final String description;
  final String suggestedAction;
  final DateTime detectedAt;
  bool isResolved;

  AnomalyAlert({
    required this.type,
    required this.severity,
    required this.title,
    required this.description,
    required this.suggestedAction,
    required this.detectedAt,
    this.isResolved = false,
  });

  Map<String, dynamic> toJson() {
    return {
      'type': type,
      'severity': severity,
      'title': title,
      'description': description,
      'suggestedAction': suggestedAction,
      'detectedAt': detectedAt.toIso8601String(),
      'isResolved': isResolved,
    };
  }

  factory AnomalyAlert.fromJson(Map<String, dynamic> json) {
    return AnomalyAlert(
      type: json['type'] ?? 'info',
      severity: json['severity'] ?? 'info',
      title: json['title'] ?? '',
      description: json['description'] ?? '',
      suggestedAction: json['suggestedAction'] ?? '',
      detectedAt: json['detectedAt'] != null 
          ? DateTime.parse(json['detectedAt']) 
          : DateTime.now(),
      isResolved: json['isResolved'] ?? false,
    );
  }
}

// ---------------------------------------------------------------------------
// Trending — supporting value objects
// ---------------------------------------------------------------------------

class RecipeIngredientItem {
  final String name;
  final String measurement;

  const RecipeIngredientItem({required this.name, required this.measurement});

  Map<String, dynamic> toJson() => {'name': name, 'measurement': measurement};

  factory RecipeIngredientItem.fromJson(Map<String, dynamic> j) =>
      RecipeIngredientItem(
        name: j['name']?.toString() ?? '',
        measurement: j['measurement']?.toString() ?? '',
      );
}

class AvailableIngredientMatch {
  final String recipeName;
  final String matchedInventoryName;
  final String measurement;
  final String matchType; // 'exact' | 'fuzzy'
  final double stock;
  final String unit;
  final String category;
  final List<String> matchedBranches;

  const AvailableIngredientMatch({
    required this.recipeName,
    required this.matchedInventoryName,
    required this.measurement,
    required this.matchType,
    required this.stock,
    required this.unit,
    required this.category,
    required this.matchedBranches,
  });

  Map<String, dynamic> toJson() => {
        'recipeName': recipeName,
        'matchedInventoryName': matchedInventoryName,
        'measurement': measurement,
        'matchType': matchType,
        'stock': stock,
        'unit': unit,
        'category': category,
        'matchedBranches': matchedBranches,
      };

  factory AvailableIngredientMatch.fromJson(Map<String, dynamic> j) =>
      AvailableIngredientMatch(
        recipeName: j['recipeName']?.toString() ?? '',
        matchedInventoryName: j['matchedInventoryName']?.toString() ?? '',
        measurement: j['measurement']?.toString() ?? '',
        matchType: j['matchType']?.toString() ?? 'exact',
        stock: (j['stock'] as num?)?.toDouble() ?? 0.0,
        unit: j['unit']?.toString() ?? '',
        category: j['category']?.toString() ?? '',
        matchedBranches: List<String>.from(j['matchedBranches'] ?? []),
      );
}

class MissingIngredientItem {
  final String name;
  final String measurement;

  const MissingIngredientItem({required this.name, required this.measurement});

  Map<String, dynamic> toJson() => {'name': name, 'measurement': measurement};

  factory MissingIngredientItem.fromJson(Map<String, dynamic> j) =>
      MissingIngredientItem(
        name: j['name']?.toString() ?? '',
        measurement: j['measurement']?.toString() ?? '',
      );
}

class SubstituteIngredientItem {
  final String missingIngredient;
  final String substituteName;
  final String reason;
  final String category;
  final double stock;
  final String unit;

  const SubstituteIngredientItem({
    required this.missingIngredient,
    required this.substituteName,
    required this.reason,
    required this.category,
    required this.stock,
    required this.unit,
  });

  Map<String, dynamic> toJson() => {
        'missingIngredient': missingIngredient,
        'substituteName': substituteName,
        'reason': reason,
        'category': category,
        'stock': stock,
        'unit': unit,
        'matchType': 'substitute',
      };

  factory SubstituteIngredientItem.fromJson(Map<String, dynamic> j) =>
      SubstituteIngredientItem(
        missingIngredient: j['missingIngredient']?.toString() ?? '',
        substituteName: j['substituteName']?.toString() ?? '',
        reason: j['reason']?.toString() ?? '',
        category: j['category']?.toString() ?? '',
        stock: (j['stock'] as num?)?.toDouble() ?? 0.0,
        unit: j['unit']?.toString() ?? '',
      );
}

// ---------------------------------------------------------------------------
// TrendingSuggestion — primary model
// ---------------------------------------------------------------------------

class TrendingSuggestion {
  final String name;
  final String description;
  final String whyTrending;
  final String difficulty; // 'Easy' | 'Medium' | 'Hard'
  final String marketingAngle;
  final bool isHalalConfirmed;
  final List<RecipeIngredientItem> recipeIngredients;
  final List<AvailableIngredientMatch> availableIngredients;
  final List<MissingIngredientItem> missingIngredients;
  final List<SubstituteIngredientItem> substituteIngredients;
  final List<String> recipeSteps;
  bool isFavorited;

  TrendingSuggestion({
    required this.name,
    required this.description,
    required this.whyTrending,
    required this.difficulty,
    required this.marketingAngle,
    required this.isHalalConfirmed,
    required this.recipeIngredients,
    required this.availableIngredients,
    required this.missingIngredients,
    required this.substituteIngredients,
    required this.recipeSteps,
    this.isFavorited = false,
  });

  /// Convenience: X of Y recipe ingredients are inventory-available.
  String get inventoryFitSummary {
    final total = recipeIngredients.length;
    if (total == 0) return 'No recipe ingredients';
    return '${availableIngredients.length} of $total ingredients available';
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'whyTrending': whyTrending,
        'difficulty': difficulty,
        'marketingAngle': marketingAngle,
        'isHalalConfirmed': isHalalConfirmed,
        'recipeIngredients': recipeIngredients.map((e) => e.toJson()).toList(),
        'availableIngredients':
            availableIngredients.map((e) => e.toJson()).toList(),
        'missingIngredients':
            missingIngredients.map((e) => e.toJson()).toList(),
        'substituteIngredients':
            substituteIngredients.map((e) => e.toJson()).toList(),
        'recipeSteps': recipeSteps,
        'isFavorited': isFavorited,
      };

  factory TrendingSuggestion.fromJson(Map<String, dynamic> j) {
    List<T> _parseList<T>(
      String key,
      T Function(Map<String, dynamic>) fromJson,
    ) {
      final raw = j[key];
      if (raw is! List) return [];
      return raw
          .whereType<Map<String, dynamic>>()
          .map(fromJson)
          .toList();
    }

    return TrendingSuggestion(
      name: j['name']?.toString() ?? '',
      description: j['description']?.toString() ?? '',
      whyTrending: j['whyTrending']?.toString() ?? '',
      difficulty: j['difficulty']?.toString() ?? 'Medium',
      marketingAngle: j['marketingAngle']?.toString() ?? '',
      isHalalConfirmed: j['isHalalConfirmed'] as bool? ?? true,
      recipeIngredients:
          _parseList('recipeIngredients', RecipeIngredientItem.fromJson),
      availableIngredients:
          _parseList('availableIngredients', AvailableIngredientMatch.fromJson),
      missingIngredients:
          _parseList('missingIngredients', MissingIngredientItem.fromJson),
      substituteIngredients:
          _parseList('substituteIngredients', SubstituteIngredientItem.fromJson),
      recipeSteps: List<String>.from(j['recipeSteps'] ?? []),
      isFavorited: j['isFavorited'] as bool? ?? false,
    );
  }
}

class ChatMessage {
  final String text;
  final String role; // 'user' | 'ai'
  final DateTime timestamp;
  bool isLoading;

  ChatMessage({
    required this.text,
    required this.role,
    required this.timestamp,
    this.isLoading = false,
  });
}
