import 'package:cloud_firestore/cloud_firestore.dart';

// Sentinel value to distinguish "not provided" from "explicitly set to null"
const _sentinel = Object();

class RecipeIngredientLine {
  final String ingredientId;
  final String ingredientName;
  final double quantity;
  final String unit;
  /// Optional per-line yield override in (0, 100]. When null, the
  /// ingredient's own `yieldPercent` is used.
  final double? yieldPercent;

  const RecipeIngredientLine({
    required this.ingredientId,
    required this.ingredientName,
    required this.quantity,
    required this.unit,
    this.yieldPercent,
  });

  factory RecipeIngredientLine.fromMap(Map<String, dynamic> m) {
    final qty = _safeDouble(m['quantity']);
    return RecipeIngredientLine(
      ingredientId: m['ingredientId']?.toString().trim() ?? '',
      ingredientName: m['ingredientName']?.toString().trim() ?? '',
      quantity: qty < 0 ? 0.0 : qty,
      unit: m['unit']?.toString().trim() ?? '',
      yieldPercent: _safeNullableYieldPercent(m['yieldPercent']),
    );
  }

  Map<String, dynamic> toMap() => {
        'ingredientId': ingredientId,
        'ingredientName': ingredientName,
        'quantity': quantity.isFinite && quantity >= 0 ? quantity : 0.0,
        'unit': unit,
        if (yieldPercent != null &&
            yieldPercent!.isFinite &&
            yieldPercent! > 0 &&
            yieldPercent! <= 100)
          'yieldPercent': yieldPercent,
      };

  RecipeIngredientLine copyWith({
    String? ingredientId,
    String? ingredientName,
    double? quantity,
    String? unit,
    Object? yieldPercent = _sentinel,
  }) =>
      RecipeIngredientLine(
        ingredientId: ingredientId ?? this.ingredientId,
        ingredientName: ingredientName ?? this.ingredientName,
        quantity: quantity ?? this.quantity,
        unit: unit ?? this.unit,
        yieldPercent: yieldPercent == _sentinel
            ? this.yieldPercent
            : yieldPercent as double?,
      );
}

class RecipeModel {
  final String id;
  final List<String> branchIds;
  final String name;
  final String? nameAr;
  final String description;
  final String? descriptionAr;
  final List<RecipeIngredientLine> ingredients;
  final List<String> ingredientIds;
  final double totalCost; // auto-calculated
  final List<String> instructions;
  final String? instructionsAr;
  final int prepTimeMinutes;
  final String yield_;
  final String servingSize;
  final String difficultyLevel; // easy | medium | hard
  final List<String> categoryTags;
  final List<String> allergenTags;
  final List<String> photoUrls;
  final String? linkedMenuItemId; // optional link to a menu_items doc
  final String? linkedMenuItemName; // denormalized for display
  final bool isActive;
  final bool isGlobal; // ✅ shared across all branches
  final DateTime? costCalculatedAt; // ✅ timestamp of last cost recalculation
  final DateTime createdAt;
  final DateTime updatedAt;

  const RecipeModel({
    required this.id,
    required this.branchIds,
    required this.name,
    this.nameAr,
    required this.description,
    this.descriptionAr,
    required this.ingredients,
    this.ingredientIds = const [],
    required this.totalCost,
    required this.instructions,
    this.instructionsAr,
    required this.prepTimeMinutes,
    required this.yield_,
    required this.servingSize,
    required this.difficultyLevel,
    required this.categoryTags,
    required this.allergenTags,
    required this.photoUrls,
    this.linkedMenuItemId,
    this.linkedMenuItemName,
    required this.isActive,
    this.isGlobal = false,
    this.costCalculatedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  factory RecipeModel.fromFirestore(
      DocumentSnapshot<Map<String, dynamic>> doc) {
    return RecipeModel.fromMap(doc.id, doc.data() ?? {});
  }

  factory RecipeModel.fromMap(String id, Map<String, dynamic> d) {
    final ingredients = (d['ingredients'] is List
            ? d['ingredients'] as List
            : const [])
        .whereType<Map>()
        .map((e) => RecipeIngredientLine.fromMap(Map<String, dynamic>.from(e)))
        .toList();
    final storedIngredientIds = _stringList(d['ingredientIds']);
    return RecipeModel(
      id: id,
      branchIds: _stringList(d['branchIds']),
      name: d['name'] as String? ?? '',
      nameAr: (d['name_ar'] ?? d['nameAr']) as String?,
      description: d['description'] as String? ?? '',
      descriptionAr: (d['description_ar'] ?? d['descriptionAr']) as String?,
      ingredients: ingredients,
      ingredientIds: storedIngredientIds.isNotEmpty
          ? storedIngredientIds
          : ingredientIdsFromLines(ingredients),
      totalCost: _safeNonNegativeDouble(d['totalCost']),
      instructions: _stringList(d['instructions']),
      instructionsAr: (d['instructions_ar'] ?? d['instructionsAr']) as String?,
      prepTimeMinutes: _safeInt(d['prepTimeMinutes']) ?? 0,
      yield_: d['yield'] as String? ?? '',
      servingSize: d['servingSize'] as String? ?? '',
      difficultyLevel: d['difficultyLevel'] as String? ?? 'easy',
      categoryTags: _stringList(d['categoryTags']),
      allergenTags: _stringList(d['allergenTags']),
      photoUrls: _stringList(d['photoUrls']),
      linkedMenuItemId: d['linkedMenuItemId'] as String?,
      linkedMenuItemName: d['linkedMenuItemName'] as String?,
      isActive: d['isActive'] as bool? ?? true,
      isGlobal: d['isGlobal'] as bool? ?? false,
      costCalculatedAt: _safeDate(d['costCalculatedAt']),
      createdAt: _safeDate(d['createdAt']) ?? DateTime.now(),
      updatedAt: _safeDate(d['updatedAt']) ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toFirestore() => {
        'branchIds': branchIds,
        'name': name,
        if (nameAr != null && nameAr!.isNotEmpty) 'name_ar': nameAr,
        if (nameAr != null && nameAr!.isNotEmpty) 'nameAr': nameAr,
        'description': description,
        if (descriptionAr != null && descriptionAr!.isNotEmpty)
          'description_ar': descriptionAr,
        if (descriptionAr != null && descriptionAr!.isNotEmpty)
          'descriptionAr': descriptionAr,
        'ingredients': ingredients.map((i) => i.toMap()).toList(),
        'ingredientIds': normalizedIngredientIds,
        'totalCost': totalCost,
        'instructions': instructions,
        if (instructionsAr != null && instructionsAr!.isNotEmpty)
          'instructions_ar': instructionsAr,
        if (instructionsAr != null && instructionsAr!.isNotEmpty)
          'instructionsAr': instructionsAr,
        'prepTimeMinutes': prepTimeMinutes,
        'yield': yield_,
        'servingSize': servingSize,
        'difficultyLevel': difficultyLevel,
        'categoryTags': categoryTags,
        'allergenTags': allergenTags,
        'photoUrls': photoUrls,
        'linkedMenuItemId': linkedMenuItemId,
        'linkedMenuItemName': linkedMenuItemName,
        'isActive': isActive,
        'isGlobal': isGlobal,
        if (costCalculatedAt != null)
          'costCalculatedAt': Timestamp.fromDate(costCalculatedAt!),
        'createdAt': Timestamp.fromDate(createdAt),
        'updatedAt': Timestamp.fromDate(updatedAt),
      };

  RecipeModel copyWith({
    String? id,
    List<String>? branchIds,
    String? name,
    String? nameAr,
    String? description,
    String? descriptionAr,
    List<RecipeIngredientLine>? ingredients,
    List<String>? ingredientIds,
    double? totalCost,
    List<String>? instructions,
    String? instructionsAr,
    int? prepTimeMinutes,
    String? yield_,
    String? servingSize,
    String? difficultyLevel,
    List<String>? categoryTags,
    List<String>? allergenTags,
    List<String>? photoUrls,
    Object? linkedMenuItemId = _sentinel,
    Object? linkedMenuItemName = _sentinel,
    bool? isActive,
    bool? isGlobal,
    Object? costCalculatedAt = _sentinel,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) =>
      RecipeModel(
        id: id ?? this.id,
        branchIds: branchIds ?? this.branchIds,
        name: name ?? this.name,
        nameAr: nameAr ?? this.nameAr,
        description: description ?? this.description,
        descriptionAr: descriptionAr ?? this.descriptionAr,
        ingredients: ingredients ?? this.ingredients,
        ingredientIds: ingredientIds ??
            ingredientIdsFromLines(ingredients ?? this.ingredients),
        totalCost: totalCost ?? this.totalCost,
        instructions: instructions ?? this.instructions,
        instructionsAr: instructionsAr ?? this.instructionsAr,
        prepTimeMinutes: prepTimeMinutes ?? this.prepTimeMinutes,
        yield_: yield_ ?? this.yield_,
        servingSize: servingSize ?? this.servingSize,
        difficultyLevel: difficultyLevel ?? this.difficultyLevel,
        categoryTags: categoryTags ?? this.categoryTags,
        allergenTags: allergenTags ?? this.allergenTags,
        photoUrls: photoUrls ?? this.photoUrls,
        linkedMenuItemId: linkedMenuItemId == _sentinel
            ? this.linkedMenuItemId
            : linkedMenuItemId as String?,
        linkedMenuItemName: linkedMenuItemName == _sentinel
            ? this.linkedMenuItemName
            : linkedMenuItemName as String?,
        isActive: isActive ?? this.isActive,
        isGlobal: isGlobal ?? this.isGlobal,
        costCalculatedAt: costCalculatedAt == _sentinel
            ? this.costCalculatedAt
            : costCalculatedAt as DateTime?,
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  List<String> get normalizedIngredientIds =>
      ingredientIdsFromLines(ingredients);

  double get safeTotalCost =>
      totalCost.isFinite && totalCost > 0 ? totalCost : 0.0;

  bool get isLinkedToMenuItem =>
      linkedMenuItemId != null && linkedMenuItemId!.trim().isNotEmpty;

  /// Parses the leading positive numeric portion count from [yield_], e.g.
  /// `"4 portions"` -> `4.0`, `"12 pcs"` -> `12.0`, `""` -> `null`.
  double? get parsedYieldCount {
    final trimmed = yield_.trim();
    if (trimmed.isEmpty) return null;
    final match = RegExp(r'^(\d+(?:\.\d+)?)').firstMatch(trimmed);
    if (match == null) return null;
    final value = double.tryParse(match.group(1)!);
    if (value == null || !value.isFinite || value <= 0) return null;
    return value;
  }

  /// Cost per single yielded portion when [yield_] starts with a positive count.
  double get costPerPortion {
    final count = parsedYieldCount;
    if (count == null || count <= 0) return safeTotalCost;
    return safeTotalCost / count;
  }

  // ─── Static helpers ────────────────────────────────────────────────────────

  static List<String> ingredientIdsFromLines(
    List<RecipeIngredientLine> lines,
  ) {
    final seen = <String>{};
    final ids = <String>[];
    for (final line in lines) {
      final id = line.ingredientId.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      ids.add(id);
    }
    ids.sort();
    return ids;
  }

  static const List<String> difficultyLevels = ['easy', 'medium', 'hard'];

  static String difficultyLabel(String d) {
    const m = {'easy': 'Easy', 'medium': 'Medium', 'hard': 'Hard'};
    return m[d] ?? d;
  }

  static const List<String> categoryTagOptions = [
    'breakfast',
    'lunch',
    'dinner',
    'snack',
    'dessert',
    'beverage',
    'side',
    'main',
    'starter',
    'sub_recipe',
  ];

  static const List<String> allergenTagOptions = [
    'dairy',
    'gluten',
    'nuts',
    'peanuts',
    'eggs',
    'soy',
    'fish',
    'shellfish',
    'sesame',
    'mustard',
    'celery',
    'lupin',
    'molluscs',
    'sulphites',
  ];
}

double _safeDouble(dynamic value) {
  if (value is num) {
    final parsed = value.toDouble();
    return parsed.isFinite ? parsed : 0.0;
  }
  if (value is String) {
    final parsed = double.tryParse(value.replaceAll(',', '').trim());
    if (parsed != null && parsed.isFinite) return parsed;
  }
  return 0.0;
}

double _safeNonNegativeDouble(dynamic value) {
  final parsed = _safeDouble(value);
  return parsed > 0 ? parsed : 0.0;
}

double? _safeNullableYieldPercent(dynamic value) {
  if (value == null) return null;
  final parsed = _safeDouble(value);
  if (!parsed.isFinite || parsed <= 0 || parsed > 100) return null;
  return parsed;
}

int? _safeInt(dynamic value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

DateTime? _safeDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

List<String> _stringList(dynamic value) {
  if (value is Iterable) {
    return value
        .map((item) => item.toString().trim())
        .where((item) => item.isNotEmpty)
        .toList();
  }
  final single = value?.toString().trim() ?? '';
  return single.isEmpty ? <String>[] : <String>[single];
}
