/// Classifies order items into KOT stations (Kitchen, Drinks/Beverages, Desserts)
/// and partitions a KOT item list into sequential printable station batches.
enum KotStation {
  kitchen,
  drinks,
  desserts,
  drinksAndDesserts,
}

extension KotStationLabels on KotStation {
  String get ticketTitle {
    switch (this) {
      case KotStation.kitchen:
        return 'KITCHEN ORDER TICKET';
      case KotStation.drinks:
        return 'DRINKS / BEVERAGES KOT';
      case KotStation.desserts:
        return 'DESSERTS KOT';
      case KotStation.drinksAndDesserts:
        return 'DRINKS & DESSERTS KOT';
    }
  }

  String get jobSuffix {
    switch (this) {
      case KotStation.kitchen:
        return '';
      case KotStation.drinks:
        return '_DRINKS';
      case KotStation.desserts:
        return '_DESSERTS';
      case KotStation.drinksAndDesserts:
        return '_DRINKS_DESSERTS';
    }
  }
}

class KotStationBatch {
  final KotStation station;
  final List<Map<String, dynamic>> items;

  const KotStationBatch({
    required this.station,
    required this.items,
  });
}

/// Optional cached lookup from Firestore `menu_items` and `menu_categories`
/// so older, Waiter, QR, and aggregator orders split accurately even when
/// `categoryId`/`categoryName` was not embedded on the order item map.
class KotMenuCategoryLookup {
  final Map<String, String> itemIdToCategoryId;
  final Map<String, String> categoryIdToName;

  const KotMenuCategoryLookup({
    this.itemIdToCategoryId = const {},
    this.categoryIdToName = const {},
  });

  static const KotMenuCategoryLookup empty = KotMenuCategoryLookup();

  String? resolveCategoryId(Map<String, dynamic> item) {
    final direct = _firstNonEmpty([
      item['categoryId'],
      item['category_id'],
    ]);
    if (direct != null) return direct;
    final itemId = _firstNonEmpty([
      item['menuItemId'],
      item['productId'],
      item['itemId'],
      item['id'],
    ]);
    if (itemId == null) return null;
    return itemIdToCategoryId[itemId];
  }

  String? resolveCategoryName(Map<String, dynamic> item) {
    final direct = _firstNonEmpty([
      item['categoryName'],
      item['category_name'],
      item['category'],
    ]);
    if (direct != null) return direct;
    final catId = resolveCategoryId(item);
    if (catId == null) return null;
    return categoryIdToName[catId];
  }

  static String? _firstNonEmpty(List<dynamic> values) {
    for (final v in values) {
      final s = v?.toString().trim() ?? '';
      if (s.isNotEmpty && s.toLowerCase() != 'null') return s;
    }
    return null;
  }
}

class KotStationRouter {
  const KotStationRouter._();

  static const List<String> _drinkCategoryKeywords = [
    'drink',
    'beverage',
    'juice',
    'soda',
    'soft drink',
    'softdrink',
    'water',
    'coffee',
    'tea',
    'milk tea',
    'smoothie',
    'shake',
    'mocktail',
    'cooler',
    'refresh',
    'مشروب',
    'مشروبات',
    'عصير',
    'عصائر',
    'قهوة',
    'شاي',
    'ماء',
    'مياه',
  ];

  static const List<String> _dessertCategoryKeywords = [
    'dessert',
    'sweet',
    'cake',
    'pastry',
    'ice cream',
    'sundae',
    'pie',
    'brownie',
    'cookie',
    'gelato',
    'pudding',
    'حلويات',
    'حلوى',
    'حلو',
    'آيس كريم',
    'ايس كريم',
    'كيك',
  ];

  static const List<String> _drinkItemFallbackKeywords = [
    'juice',
    'soft drink',
    'softdrink',
    'pepsi',
    'cola',
    'coke',
    'sprite',
    '7up',
    'mirinda',
    'fanta',
    'mountain dew',
    'water',
    'coffee',
    'latte',
    'cappuccino',
    'espresso',
    'americano',
    'lemon tea',
    'iced tea',
    'milk tea',
    'black tea',
    'green tea',
    'smoothie',
    'milkshake',
    'shake',
    'mojito',
    'mocktail',
    'lemonade',
    'gulaman',
    'drink',
    'beverage',
    'عصير',
    'مشروب',
    'قهوة',
    'شاي',
    'ماء',
    'مياه',
  ];

  static const List<String> _dessertItemFallbackKeywords = [
    'ice cream',
    'sundae',
    'cake',
    'cheesecake',
    'brownie',
    'pudding',
    'dessert',
    'pie',
    'waffle',
    'crepe',
    'donut',
    'gelato',
    'حلوى',
    'حلويات',
    'آيس كريم',
    'ايس كريم',
    'كيك',
  ];

  // Combo/main-meal markers prevent keyword fallback from misrouting items like
  // "SET 1 - 6 fried chicken, 3 lemon tea, 3 rice" or "Burger Meal w/ Drink".
  static const List<String> _comboOrMealGuards = [
    'meal',
    'combo',
    'set ',
    'bundle',
    'bucket',
    'box',
    'platter',
    'family',
    'group ',
    'chicken',
    'beef',
    'pork',
    'fish',
    'shrimp',
    'burger',
    'sandwich',
    'rice',
    'noodle',
    'pancit',
    'canton',
    'soup',
    'siomai',
    'lumpia',
    'w/',
    'with ',
  ];

  static bool _matchesAny(String text, List<String> keywords) {
    for (final kw in keywords) {
      if (text.contains(kw)) return true;
    }
    return false;
  }

  static KotStation _rawStationForItem({
    required Map<String, dynamic> item,
    required KotMenuCategoryLookup lookup,
    required Set<String> drinksCategoryIds,
    required Set<String> dessertsCategoryIds,
  }) {
    final categoryId = lookup.resolveCategoryId(item)?.trim() ?? '';
    final categoryName =
        (lookup.resolveCategoryName(item) ?? '').trim().toLowerCase();

    // 1. Explicit branch-configured category overrides (highest priority).
    if (categoryId.isNotEmpty) {
      if (drinksCategoryIds.contains(categoryId)) return KotStation.drinks;
      if (dessertsCategoryIds.contains(categoryId)) return KotStation.desserts;
    }

    // 2. Explicit station tag on the item itself.
    final explicitStation = (item['kotStation'] ??
            item['kitchenStation'] ??
            item['station'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
    if (explicitStation.isNotEmpty) {
      if (_matchesAny(explicitStation, ['drink', 'beverage', 'bar'])) {
        return KotStation.drinks;
      }
      if (_matchesAny(explicitStation, ['dessert', 'sweet', 'bakery'])) {
        return KotStation.desserts;
      }
      if (_matchesAny(explicitStation, ['kitchen', 'grill', 'fry', 'hot', 'main', 'wok'])) {
        return KotStation.kitchen;
      }
    }

    // 3. Category name match (follows whatever category the restaurant assigned).
    if (categoryName.isNotEmpty) {
      if (_matchesAny(categoryName, _drinkCategoryKeywords)) {
        return KotStation.drinks;
      }
      if (_matchesAny(categoryName, _dessertCategoryKeywords)) {
        return KotStation.desserts;
      }
      // When the item has a known category that is neither drinks nor desserts
      // (e.g. "Main Course", "Combos", "Soup", "Appetizers"), trust that category!
      return KotStation.kitchen;
    }

    // 4. Fallback only when no category metadata exists at all (legacy items).
    final itemName = (item['name'] ??
            item['menuItemName'] ??
            item['itemName'] ??
            item['dishName'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
    final itemNameAr = (item['name_ar'] ?? item['nameAr'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final combined = '$itemName $itemNameAr'.trim();
    if (combined.isEmpty || _matchesAny(combined, _comboOrMealGuards)) {
      return KotStation.kitchen;
    }
    if (_matchesAny(combined, _drinkItemFallbackKeywords)) {
      return KotStation.drinks;
    }
    if (_matchesAny(combined, _dessertItemFallbackKeywords)) {
      return KotStation.desserts;
    }
    return KotStation.kitchen;
  }

  /// Classifies a single order item taking branch split toggles into account.
  static KotStation classifyItem({
    required Map<String, dynamic> item,
    required bool separateDrinks,
    required bool separateDesserts,
    KotMenuCategoryLookup lookup = KotMenuCategoryLookup.empty,
    Set<String> drinksCategoryIds = const {},
    Set<String> dessertsCategoryIds = const {},
  }) {
    if (!separateDrinks && !separateDesserts) return KotStation.kitchen;
    final raw = _rawStationForItem(
      item: item,
      lookup: lookup,
      drinksCategoryIds: drinksCategoryIds,
      dessertsCategoryIds: dessertsCategoryIds,
    );
    if (raw == KotStation.drinks && separateDrinks) return KotStation.drinks;
    if (raw == KotStation.desserts && separateDesserts) {
      return KotStation.desserts;
    }
    return KotStation.kitchen;
  }

  /// Splits order items into ordered non-empty station batches:
  /// - When `combineDrinksAndDesserts` is true (default) and both toggles are ON:
  ///   `Kitchen` -> `Drinks & Desserts` (2 tickets max)
  /// - Otherwise: `Kitchen` -> `Drinks / Beverages` -> `Desserts` (3 tickets max)
  static List<KotStationBatch> partitionItems({
    required List<Map<String, dynamic>> items,
    required bool separateDrinks,
    required bool separateDesserts,
    bool combineDrinksAndDesserts = true,
    KotMenuCategoryLookup lookup = KotMenuCategoryLookup.empty,
    Set<String> drinksCategoryIds = const {},
    Set<String> dessertsCategoryIds = const {},
  }) {
    if (items.isEmpty) return const [];
    if (!separateDrinks && !separateDesserts) {
      return [KotStationBatch(station: KotStation.kitchen, items: items)];
    }

    final kitchenItems = <Map<String, dynamic>>[];
    final drinkItems = <Map<String, dynamic>>[];
    final dessertItems = <Map<String, dynamic>>[];

    for (final item in items) {
      final station = classifyItem(
        item: item,
        separateDrinks: separateDrinks,
        separateDesserts: separateDesserts,
        lookup: lookup,
        drinksCategoryIds: drinksCategoryIds,
        dessertsCategoryIds: dessertsCategoryIds,
      );
      switch (station) {
        case KotStation.kitchen:
          kitchenItems.add(item);
          break;
        case KotStation.drinks:
          drinkItems.add(item);
          break;
        case KotStation.desserts:
          dessertItems.add(item);
          break;
        case KotStation.drinksAndDesserts:
          drinkItems.add(item);
          break;
      }
    }

    if (combineDrinksAndDesserts && separateDrinks && separateDesserts) {
      final combined = [...drinkItems, ...dessertItems];
      return [
        if (kitchenItems.isNotEmpty)
          KotStationBatch(station: KotStation.kitchen, items: kitchenItems),
        if (combined.isNotEmpty)
          KotStationBatch(
            station: KotStation.drinksAndDesserts,
            items: combined,
          ),
      ];
    }

    return [
      if (kitchenItems.isNotEmpty)
        KotStationBatch(station: KotStation.kitchen, items: kitchenItems),
      if (drinkItems.isNotEmpty)
        KotStationBatch(station: KotStation.drinks, items: drinkItems),
      if (dessertItems.isNotEmpty)
        KotStationBatch(station: KotStation.desserts, items: dessertItems),
    ];
  }
}
