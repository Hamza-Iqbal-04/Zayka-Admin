import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart' as intl;
import 'package:timeago/timeago.dart' as timeago;
import '../../main.dart';
import '../management/MenuManagementWidgets.dart';
import '../management/BranchManagement.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/ingredients/recipe_service.dart';
import '../../Models/RecipeModel.dart';
import '../../Models/IngredientModel.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/ingredients/recipe_validation_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../services/inventory/inventory_service.dart';
import '../../services/inventory/menu_item_stock_assessment_service.dart';
import '../../services/inventory/out_of_stock_resolver.dart';
import '../../services/upload/image_upload_service.dart';
import '../../utils/currency_formatter.dart';
import '../../services/aggregators/aggregator_controls_service.dart';

// ─── Desktop Numpad & Keyboard Intents ──────────────────────────────────────
class SaveDishIntent extends Intent {
  const SaveDishIntent();
}

class PushAggregatorsIntent extends Intent {
  const PushAggregatorsIntent();
}

class CancelOrPopIntent extends Intent {
  const CancelOrPopIntent();
}

class Toggle86AllIntent extends Intent {
  const Toggle86AllIntent();
}

/// Seamlessly converts decimal commas (common on European/regional physical numpads)
/// to standard decimal dots, preventing unparsed or dropped numbers on counter terminals.
class UsbNumpadDecimalFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final converted = newValue.text.replaceAll(',', '.');
    if (converted.isEmpty) return newValue.copyWith(text: '');
    final parts = converted.split('.');
    if (parts.length > 2) return oldValue;
    if (!RegExp(r'^\d*\.?\d*$').hasMatch(converted)) return oldValue;
    return newValue.copyWith(
      text: converted,
      selection: TextSelection.collapsed(offset: converted.length),
    );
  }
}

class DishEditScreenLarge extends StatefulWidget {
  final DocumentSnapshot? doc;
  final String? categoryId;
  const DishEditScreenLarge({super.key, this.doc, this.categoryId});

  @override
  State<DishEditScreenLarge> createState() => _DishEditScreenLargeState();
}

class _DishEditScreenLargeState extends State<DishEditScreenLarge> {
  final _formKey = GlobalKey<FormState>();

  ThemeData get _theme => Theme.of(context);
  bool get _isDark => _theme.brightness == Brightness.dark;
  Color get _primary => _theme.colorScheme.primary;
  Color get _surface => _isDark ? const Color(0xFF303134) : Colors.white;
  Color get _fieldSurface => _isDark
      ? (_theme.inputDecorationTheme.fillColor ?? const Color(0xFF303134))
      : Colors.white;
  Color get _subtleSurface =>
      _isDark ? _theme.colorScheme.surface : Colors.grey[50]!;
  Color get _border => _theme.dividerColor;
  Color get _text =>
      _theme.textTheme.bodyLarge?.color ??
      (_isDark ? Colors.white : Colors.black87);
  Color get _textMuted =>
      _theme.textTheme.bodyMedium?.color?.withValues(alpha: _isDark ? 1.0 : 0.72) ??
      (_isDark ? Colors.white : Colors.grey[600]!);

  late RecipeService _recipeService;
  late InventoryService _inventoryService;
  late MenuItemStockAssessmentService _stockAssessmentService;
  final ImageUploadService _imageUploadService = ImageUploadService();
  UploadedImageResult? _uploadedImageResult;

  // ─── Controllers ──────────────────────────────────────────────────────────
  late TextEditingController _nameController;
  late TextEditingController _nameArController;
  late TextEditingController _descController;
  late TextEditingController _descArController;
  late TextEditingController _priceController;
  late TextEditingController _imageUrlController;
  late TextEditingController _estimatedTimeController;
  late TextEditingController _sortOrderController;
  late TextEditingController _discountedPriceController;
  late TextEditingController _caloriesController;

  // Omnichannel & Aggregator Pricing Controllers
  late TextEditingController _talabatPriceController;
  late TextEditingController _keetaPriceController;
  late TextEditingController _snoonuPriceController;
  late TextEditingController _webPriceController;
  late TextEditingController _posPriceController;
  late TextEditingController _aggregatorMarkupPercentController;

  // ─── Desktop Numpad & Keyboard Focus Nodes ───────────────────────────────
  late FocusNode _nameFocusNode;
  late FocusNode _nameArFocusNode;
  late FocusNode _priceFocusNode;
  late FocusNode _prepTimeFocusNode;
  late FocusNode _discountPriceFocusNode;
  late FocusNode _talabatPriceFocusNode;
  late FocusNode _keetaPriceFocusNode;
  late FocusNode _snoonuPriceFocusNode;
  late FocusNode _webPriceFocusNode;
  late FocusNode _posPriceFocusNode;

  // ─── 2-Step Destructive Interaction States (48px Touch Safety) ───────────
  int? _pendingDeleteVariantIndex;
  Timer? _variantDeleteTimer;
  int? _pendingDeleteIngredientIndex;
  Timer? _ingredientDeleteTimer;
  int _confirm86Stage = 0; // 0: Idle, 1: Confirm 86 All, 2: Confirm Enable All
  Timer? _confirm86Timer;

  late Map<String, bool> _channelAvailability;
  bool _isLiveSyncingChannels = false;
  bool _isSyncingPrices = false;
  final AggregatorControlsService _aggregatorControlsService = AggregatorControlsService();

  // Memory-safe controller maps
  final Map<int, TextEditingController> _ingredientQtyControllers = {};
  final Map<String, TextEditingController> _variantNameControllers = {};
  final Map<String, TextEditingController> _variantPriceControllers = {};
  final Map<String, TextEditingController> _variantIngredientQtyControllers = {};
  final Map<int, TextEditingController> _instructionControllers = {};

  bool _isDirty = false;
  String? _newDishDocId;

  // Cached Forecast data
  List<Map<String, dynamic>> _cachedForecastRows = [];
  int? _cachedMaxServings;
  String? _cachedBottleneck;

  // ─── Toggles ──────────────────────────────────────────────────────────────
  late bool _isAvailable;
  late bool _isPopular;
  late bool _isOutOfStock;
  bool _isAutoOutOfStock = false;
  String? _autoOutOfStockReason;
  final Map<String, MenuItemStockAssessment> _lastAssessmentsByBranch = {};
  late bool _isHealthy;
  late bool _isSpicy;
  late bool _isVeg;
  int _preparationTime = 15;
  String? _selectedCategoryId;
  late List<String> _selectedBranchIds;
  DateTime? _discountExpiryDate;
  bool _isLoading = false;

  bool _menuInventoryIntegrationEnabled = false;
  bool _menuInventoryLookupsStarted = false;
  bool get _effectiveAutoOutOfStock =>
      _menuInventoryIntegrationEnabled && _isAutoOutOfStock;
  bool get _effectiveOutOfStock => _isOutOfStock || _effectiveAutoOutOfStock;

  static const List<int> _prepTimeOptions = [
    5,
    10,
    15,
    20,
    25,
    30,
    35,
    40,
    45,
    50,
    55,
    60
  ];

  static const List<String> _standardUnits = [
    'kg',
    'g',
    'l',
    'ml',
    'pcs',
    'unit',
    'tbsp',
    'tsp',
    'cup',
    'bunch',
    'pinch',
    'box',
    'pkt',
    'oz',
    'lb',
    'gal',
    'quart',
    'pint',
  ];

  final List<Map<String, dynamic>> _variants = [];
  final Map<String, bool> _tags = {
    'Vegan': false,
    'Gluten-Free': false,
    'Vegetarian': false,
    'Spicy': false,
    'Healthy': false,
  };

  // ─── Recipe Linking ──────────────────────────────────────────────────────
  bool _loadingRecipes = true;
  List<Map<String, dynamic>> _allRecipes = [];

  String? _linkedRecipeId;
  String? _linkedRecipeName;
  double _foodCostPct = 0.0;
  List<String> _linkedAllergens = [];

  // Integrated Recipe Editor state
  List<RecipeIngredientLine> _ingredientLines = [];
  List<String> _instructions = [''];
  double _liveRecipeCost = 0.0;
  List<IngredientModel> _allIngredients = [];
  bool _loadingIngredients = true;
  StreamSubscription? _ingredientStreamSub;

  bool get _isEdit => widget.doc != null;

  List<double> _weeklySalesData = List.filled(7, 0.0);
  bool _isLoadingSales = false;

  Future<void> _fetchWeeklySales() async {
    if (widget.doc == null) return;
    setState(() => _isLoadingSales = true);
    try {
      final now = TimeUtils.nowQatar();
      // start of day 6 days ago
      final weekAgoDate = now.subtract(const Duration(days: 6));
      final weekAgo =
          DateTime(weekAgoDate.year, weekAgoDate.month, weekAgoDate.day);

      final snap = await FirebaseFirestore.instance
          .collection('orders')
          .where('timestamp',
              isGreaterThanOrEqualTo: Timestamp.fromDate(weekAgo))
          .limit(2000) // Safety net: cap weekly sales query
          .get();

      final sales = List.filled(7, 0.0);
      for (var doc in snap.docs) {
        final data = doc.data();
        final items = data['items'] as List<dynamic>? ?? [];
        final rawTimestamp = data['timestamp'];
        final createdAt = rawTimestamp is Timestamp
            ? TimeUtils.getRestaurantTime(rawTimestamp.toDate())
            : rawTimestamp is DateTime
                ? TimeUtils.getRestaurantTime(rawTimestamp)
                : null;
        if (createdAt == null) continue;
        final daysAgo = TimeUtils.startOfRestaurantDay(now)
            .difference(TimeUtils.startOfRestaurantDay(createdAt))
            .inDays;

        if (daysAgo >= 0 && daysAgo < 7) {
          for (var item in items) {
            if (item['menuItemId'] == widget.doc!.id) {
              final qty = (item['quantity'] as num?)?.toDouble() ?? 1.0;
              final idx = 6 - daysAgo; // 6 is today, 0 is 6 days ago
              sales[idx] += qty;
            }
          }
        }
      }
      if (mounted) {
        setState(() {
          _weeklySalesData = sales;
        });
      }
    } catch (e) {
      debugPrint('Error fetching sales: $e');
    } finally {
      if (mounted) setState(() => _isLoadingSales = false);
    }
  }

  // Keep original data for diff detection
  Map<String, dynamic> _originalData = {};

  // â”€â”€ Helpers â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  void _markDirty() {
    if (!_isDirty && mounted) setState(() => _isDirty = true);
  }

  void _onPriceChanged() {
    _markDirty();
    if (_menuInventoryIntegrationEnabled) {
      _recalcLiveRecipeCost();
    } else if (mounted) {
      setState(() {});
    }
  }

  String _getStringFromDynamic(dynamic value, [String defaultValue = '']) {
    if (value == null) return defaultValue;
    if (value is String) return value;
    if (value is num) return value.toString();
    return defaultValue;
  }

  @override
  void initState() {
    super.initState();
    final data = widget.doc?.data() as Map<String, dynamic>? ?? {};
    _originalData = Map<String, dynamic>.from(data);
    _newDishDocId = widget.doc?.id ?? FirebaseFirestore.instance.collection('menu_items').doc().id;

    _recipeService = RecipeService();
    _inventoryService = InventoryService();
    _stockAssessmentService = MenuItemStockAssessmentService();
    _menuInventoryIntegrationEnabled = FeatureAccessMatrix
        .menuInventoryIntegration
        .allowsOperational(context.read<AppFeatureService>());
    if (!_menuInventoryIntegrationEnabled) {
      _loadingIngredients = false;
      _loadingRecipes = false;
    }

    _nameController = TextEditingController(text: data['name'] ?? '');
    _nameArController = TextEditingController(
        text: (data['name_ar'] ?? data['nameAr'] ?? '').toString());
    _descController = TextEditingController(text: data['description'] ?? '');
    _descArController = TextEditingController(
        text: (data['description_ar'] ?? data['descriptionAr'] ?? '')
            .toString());
    _priceController =
        TextEditingController(text: (data['price'] as num?)?.toString() ?? '');
    _imageUrlController = TextEditingController(text: data['imageUrl'] ?? '');
    _discountedPriceController = TextEditingController(
        text: (data['discountedPrice'] as num?)?.toString() ?? '');
    _estimatedTimeController = TextEditingController(
        text: _getStringFromDynamic(data['EstimatedTime'], '25-35'));
    _sortOrderController = TextEditingController(
        text: _getStringFromDynamic(data['sortOrder'], '0'));
    _caloriesController = TextEditingController(
        text: (data['calories'] as num?)?.toString() ?? '');

    _nameController.addListener(_markDirty);
    _nameArController.addListener(_markDirty);
    _descController.addListener(_markDirty);
    _descArController.addListener(_markDirty);
    _priceController.addListener(_markDirty);
    _priceController.addListener(_onPriceChanged);
    _imageUrlController.addListener(_markDirty);
    _discountedPriceController.addListener(_markDirty);
    _estimatedTimeController.addListener(_markDirty);
    _sortOrderController.addListener(_markDirty);
    _caloriesController.addListener(_markDirty);

    final channelPricesData = data['channelPrices'] as Map<String, dynamic>? ?? {};
    _talabatPriceController = TextEditingController(
      text: (channelPricesData['talabat'] != null && (channelPricesData['talabat'] as num) > 0)
          ? channelPricesData['talabat'].toString()
          : '',
    );
    _keetaPriceController = TextEditingController(
      text: (channelPricesData['keeta'] != null && (channelPricesData['keeta'] as num) > 0)
          ? channelPricesData['keeta'].toString()
          : '',
    );
    _snoonuPriceController = TextEditingController(
      text: (channelPricesData['snoonu'] != null && (channelPricesData['snoonu'] as num) > 0)
          ? channelPricesData['snoonu'].toString()
          : '',
    );
    _webPriceController = TextEditingController(
      text: (channelPricesData['web'] != null && (channelPricesData['web'] as num) > 0)
          ? channelPricesData['web'].toString()
          : '',
    );
    _posPriceController = TextEditingController(
      text: (channelPricesData['pos'] != null && (channelPricesData['pos'] as num) > 0)
          ? channelPricesData['pos'].toString()
          : '',
    );
    _aggregatorMarkupPercentController = TextEditingController();

    _talabatPriceController.addListener(_markDirty);
    _talabatPriceController.addListener(_onPriceChanged);
    _keetaPriceController.addListener(_markDirty);
    _keetaPriceController.addListener(_onPriceChanged);
    _snoonuPriceController.addListener(_markDirty);
    _snoonuPriceController.addListener(_onPriceChanged);
    _webPriceController.addListener(_markDirty);
    _webPriceController.addListener(_onPriceChanged);
    _posPriceController.addListener(_markDirty);
    _posPriceController.addListener(_onPriceChanged);

    // ── Initialize FocusNodes for Numpad & Keyboard Traversal ──
    _nameFocusNode = FocusNode();
    _nameArFocusNode = FocusNode();
    _priceFocusNode = FocusNode();
    _prepTimeFocusNode = FocusNode();
    _discountPriceFocusNode = FocusNode();
    _talabatPriceFocusNode = FocusNode();
    _keetaPriceFocusNode = FocusNode();
    _snoonuPriceFocusNode = FocusNode();
    _webPriceFocusNode = FocusNode();
    _posPriceFocusNode = FocusNode();

    // Auto-select price on focus for rapid USB numpad entry without backspacing
    _priceFocusNode.addListener(() {
      if (_priceFocusNode.hasFocus && _priceController.text.isNotEmpty) {
        _priceController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _priceController.text.length,
        );
      }
    });

    final rawChannelAvail = data['channelAvailability'] as Map<String, dynamic>? ?? {};
    final isBaseAvail = data['isAvailable'] ?? true;
    _channelAvailability = {
      'pos': rawChannelAvail['pos'] ?? isBaseAvail,
      'web': rawChannelAvail['web'] ?? isBaseAvail,
      'talabat': rawChannelAvail['talabat'] ?? isBaseAvail,
      'keeta': rawChannelAvail['keeta'] ?? isBaseAvail,
      'snoonu': rawChannelAvail['snoonu'] ?? isBaseAvail,
    };

    final expiryTimestamp = data['discountExpiryDate'] as Timestamp?;
    _discountExpiryDate = expiryTimestamp?.toDate();

    _isAvailable = data['isAvailable'] ?? true;
    _isPopular = data['isPopular'] ?? false;
    _isHealthy = data['tags']?['Healthy'] ?? false;
    _isSpicy = data['tags']?['Spicy'] ?? false;
    _isVeg = data['isVeg'] ?? (data['tags']?['Vegetarian'] ?? false);
    _preparationTime = (data['preparationTime'] as num?)?.toInt() ?? 15;
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final activeBranch = branchFilter.selectedBranchId;
    _selectedCategoryId = data['categoryId'] ?? widget.categoryId;
    _selectedBranchIds = List<String>.from(data['branchIds'] ?? []);
    if (_selectedBranchIds.isEmpty) {
      if (activeBranch != null &&
          activeBranch.isNotEmpty &&
          activeBranch != BranchFilterService.allBranchesValue) {
        _selectedBranchIds = [activeBranch];
      } else if (userScope.branchIds.isNotEmpty) {
        _selectedBranchIds = List<String>.from(userScope.branchIds);
      }
    }
    _linkedAllergens = List<String>.from(data['allergenWarnings'] ?? []);

    final rawVariants = data['variants'] ??
        data['addons'] ??
        data['addOns'] ??
        data['modifiers'] ??
        data['extras'];
    if (rawVariants is Map) {
      _variants.addAll(rawVariants.entries.map((entry) {
        final val = entry.value is Map
            ? Map<String, dynamic>.from(entry.value as Map)
            : <String, dynamic>{};
        return {
          'id': entry.key.toString(),
          'name': val['name'] ?? val['title'] ?? '',
          'variantprice': ((val['variantprice'] ?? val['price'] ?? val['amount'])
                      as num?)
                  ?.toDouble() ??
              0.0,
          if (val['recipeId'] != null) 'recipeId': val['recipeId'],
          if (val['ingredientId'] != null) 'ingredientId': val['ingredientId'],
          if (val['ingredientQuantity'] != null)
            'ingredientQuantity': val['ingredientQuantity'],
          if (val['ingredientUnit'] != null)
            'ingredientUnit': val['ingredientUnit'],
          if (val['ingredients'] != null) 'ingredients': val['ingredients'],
        };
      }));
    } else if (rawVariants is Iterable) {
      _variants.addAll(rawVariants.whereType<Map>().map((val) {
        final map = Map<String, dynamic>.from(val);
        return {
          'id': map['id']?.toString() ?? UniqueKey().toString(),
          'name': map['name'] ?? map['title'] ?? '',
          'variantprice': ((map['variantprice'] ?? map['price'] ?? map['amount'])
                      as num?)
                  ?.toDouble() ??
              0.0,
          if (map['recipeId'] != null) 'recipeId': map['recipeId'],
          if (map['ingredientId'] != null) 'ingredientId': map['ingredientId'],
          if (map['ingredientQuantity'] != null)
            'ingredientQuantity': map['ingredientQuantity'],
          if (map['ingredientUnit'] != null)
            'ingredientUnit': map['ingredientUnit'],
          if (map['ingredients'] != null) 'ingredients': map['ingredients'],
        };
      }));
    }

    final tagsData = data['tags'] as Map<String, dynamic>? ?? {};
    _tags.forEach((key, _) {
      _tags[key] = tagsData[key] ?? false;
    });

    final filterService = context.read<BranchFilterService>();
    final currentBranch = filterService.selectedBranchId;
    final fallbackBranch = userScope.branchIds.isNotEmpty ? userScope.branchIds.first : '';
    final itemBranchIds = List<String>.from(data['branchIds'] ?? []);

    if (currentBranch != null && currentBranch.isNotEmpty) {
      _isOutOfStock = OutOfStockResolver.isManualOOS(data, currentBranch);
      // Ingredient OOS is gated: returns false on Basic / Intermediate tiers.
      _isAutoOutOfStock = OutOfStockResolver.isIngredientOOS(
        data,
        currentBranch,
        ingredientTrackingEnabled: _menuInventoryIntegrationEnabled,
      );
      _autoOutOfStockReason =
          MenuItemStockAssessmentService.computedUnavailableReasonForBranch(
              data, currentBranch);
    } else {
      final targetBranchIds = itemBranchIds.isNotEmpty
          ? itemBranchIds
          : (fallbackBranch.isNotEmpty ? [fallbackBranch] : <String>[]);
      _isOutOfStock = OutOfStockResolver.isOutOfStockForAnyBranch(
        data,
        targetBranchIds,
        ingredientTrackingEnabled: false, // manual-only scan on no-branch context
      );
      // Ingredient OOS: gated by feature flag across all candidate branches.
      _isAutoOutOfStock = _menuInventoryIntegrationEnabled &&
          targetBranchIds.any((b) => OutOfStockResolver.isIngredientOOS(
                data,
                b,
                ingredientTrackingEnabled: _menuInventoryIntegrationEnabled,
              ));
      final firstOosBranch = targetBranchIds
          .where((b) => OutOfStockResolver.isIngredientOOS(
                data,
                b,
                ingredientTrackingEnabled: _menuInventoryIntegrationEnabled,
              ))
          .firstOrNull;
      _autoOutOfStockReason = firstOosBranch != null
          ? MenuItemStockAssessmentService.computedUnavailableReasonForBranch(
              data, firstOosBranch)
          : null;
    }

    // Load existing recipe link
    _linkedRecipeId = data['recipeId'] as String?;

    if (_menuInventoryIntegrationEnabled) {
      _ensureMenuInventoryLookupsStarted();
    }

    // Defer heavy data loads until after the first frame to prevent Flutter web
    // rendering errors ("Cannot hit test a render box that has never been laid out").
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fetchWeeklySales();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = FeatureAccessMatrix.menuInventoryIntegration
        .allowsOperational(Provider.of<AppFeatureService>(context));
    if (_menuInventoryIntegrationEnabled == enabled) {
      if (enabled) _ensureMenuInventoryLookupsStarted();
      return;
    }
    _menuInventoryIntegrationEnabled = enabled;
    if (enabled) {
      _refreshAutoOutOfStockState();
      _ensureMenuInventoryLookupsStarted();
    } else {
      _stopMenuInventoryLookups();
    }
  }

  void _refreshAutoOutOfStockState() {
    final userScope = context.read<UserScopeService>();
    final filterService = context.read<BranchFilterService>();
    final currentBranch = filterService.selectedBranchId ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : '');
    // Gated by feature flag: returns false on Basic / Intermediate tiers.
    _isAutoOutOfStock = currentBranch.isNotEmpty &&
        OutOfStockResolver.isIngredientOOS(
          _originalData,
          currentBranch,
          ingredientTrackingEnabled: _menuInventoryIntegrationEnabled,
        );
    _autoOutOfStockReason =
        _menuInventoryIntegrationEnabled && currentBranch.isNotEmpty
            ? MenuItemStockAssessmentService.computedUnavailableReasonForBranch(
                _originalData,
                currentBranch,
              )
            : null;
  }

  void _ensureMenuInventoryLookupsStarted() {
    if (!_menuInventoryIntegrationEnabled || _menuInventoryLookupsStarted) {
      return;
    }
    _menuInventoryLookupsStarted = true;
    _loadingIngredients = true;
    _loadingRecipes = true;
    _loadIngredients();
    _fetchAllRecipes();
    final recipeId = _linkedRecipeId;
    if (recipeId != null && recipeId.trim().isNotEmpty) {
      _loadLinkedRecipeDetails(recipeId);
    }
  }

  void _stopMenuInventoryLookups() {
    _menuInventoryLookupsStarted = false;
    _ingredientStreamSub?.cancel();
    _ingredientStreamSub = null;
    _allIngredients = [];
    _allRecipes = [];
    _ingredientLines = [];
    _instructions = [''];
    _linkedRecipeName = null;
    _foodCostPct = 0.0;
    _linkedAllergens = [];
    _liveRecipeCost = 0.0;
    _isAutoOutOfStock = false;
    _autoOutOfStockReason = null;
    _loadingIngredients = false;
    _loadingRecipes = false;
  }

  Future<void> _loadIngredients() async {
    if (!_menuInventoryIntegrationEnabled) return;
    final userScope = context.read<UserScopeService>();
    final branchIds = userScope.branchIds;

    // ✅ FIX: Store subscription to cancel in dispose()
    _ingredientStreamSub?.cancel();
    _ingredientStreamSub = _inventoryService
        .streamIngredients(branchIds, isSuperAdmin: userScope.isSuperAdmin)
        .listen(
      (snap) {
        if (!_menuInventoryIntegrationEnabled) return;
        if (mounted) {
          setState(() {
            _allIngredients = snap;
            _loadingIngredients = false;
          });
          _recalcLiveRecipeCost();
        }
      },
      onError: (Object error) {
        debugPrint('DishEditScreenLarge ingredient stream error: $error');
        if (mounted) {
          setState(() => _loadingIngredients = false);
        }
      },
    );
  }

  Future<void> _fetchAllRecipes() async {
    if (!_menuInventoryIntegrationEnabled) return;
    try {
      final userScope = context.read<UserScopeService>();
      final scopedBranchIds = InventoryBranchQueryHelper.normalizeBranchIds(
        userScope.branchIds,
      );
      if (scopedBranchIds.isEmpty && !userScope.isSuperAdmin) {
        if (mounted) setState(() => _loadingRecipes = false);
        return;
      }
      final baseQuery = FirebaseFirestore.instance
          .collection('recipes')
          .where('isActive', isEqualTo: true);
      final docs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery: baseQuery,
        branchIds: scopedBranchIds,
        isSuperAdmin: userScope.isSuperAdmin,
      );
      if (!mounted) return;
      final recipes = docs.map((d) => {'id': d.id, ...d.data()}).toList();
      // Sort client-side by name to avoid needing a composite Firestore index
      recipes.sort((a, b) => (a['name']?.toString() ?? '')
          .toLowerCase()
          .compareTo((b['name']?.toString() ?? '').toLowerCase()));
      setState(() {
        _allRecipes = recipes;
        _loadingRecipes = false;
        // Auto-fill from existing linked recipe
        if (_linkedRecipeId != null) {
          _applyRecipeLink(
              recipes.firstWhere((r) => r['id'] == _linkedRecipeId,
                  orElse: () => {}),
              currentPrice: double.tryParse(_priceController.text) ?? 0.0);
        }
      });
    } catch (e) {
      debugPrint('Error fetching recipes for picker: $e');
      if (mounted && _menuInventoryIntegrationEnabled) {
        setState(() => _loadingRecipes = false);
      }
    }
  }

  Future<void> _loadLinkedRecipeDetails(String recipeId) async {
    if (!_menuInventoryIntegrationEnabled) return;
    try {
      final recipe = await _recipeService.getRecipe(recipeId);
      if (recipe != null && mounted && _menuInventoryIntegrationEnabled) {
        setState(() {
          _ingredientLines = List.from(recipe.ingredients);
          _instructions = recipe.instructions.isNotEmpty
              ? List.from(recipe.instructions)
              : [''];
          _recalcLiveRecipeCost();
        });
      }
    } catch (e) {
      debugPrint('Error loading recipe details: $e');
    }
  }

  void _recalcLiveRecipeCost() {
    if (!_menuInventoryIntegrationEnabled || !mounted) return;
    double cost = 0.0;
    int? maxServings;
    String? bottleneckName;
    final List<Map<String, dynamic>> forecastRows = [];

    final Map<String, double> requiredByIngredient = {};
    final Map<String, IngredientModel> ingredientLookup = {};

    for (final line in _ingredientLines) {
      if (line.ingredientId.isEmpty) continue;
      final ingredient =
          _allIngredients.where((i) => i.id == line.ingredientId).firstOrNull;
      if (ingredient == null) continue;

      double qty = line.quantity;
      // ✅ Unit-aware cost: convert recipe line unit → ingredient's base unit
      final lineUnit = line.unit.trim();
      final ingUnit = ingredient.unit.trim();
      if (lineUnit.isNotEmpty && ingUnit.isNotEmpty && lineUnit != ingUnit) {
        final converted = IngredientService.convertUnit(qty, lineUnit, ingUnit);
        if (converted == null) continue;
        qty = converted;
      }
      final rawYield = ingredient.yieldPercent;
      final effectiveYield =
          (rawYield > 0 && rawYield <= 100) ? rawYield / 100.0 : 1.0;
      final grossQty = qty / effectiveYield;
      cost += ingredient.costPerUnit * grossQty;

      if (grossQty > 0) {
        requiredByIngredient[ingredient.id] =
            (requiredByIngredient[ingredient.id] ?? 0.0) + grossQty;
        ingredientLookup[ingredient.id] = ingredient;
      }
    }

    for (final entry in requiredByIngredient.entries) {
      final ingredient = ingredientLookup[entry.key]!;
      final grossQty = entry.value;
      final filter = context.read<BranchFilterService>();
      final activeBranch = filter.selectedBranchId;
      double availableStock;
      if (activeBranch != null && activeBranch.isNotEmpty) {
        availableStock = ingredient.getAvailable(activeBranch);
      } else if (_selectedBranchIds.isNotEmpty) {
        // Bottleneck across selected branches to avoid false pooled stock
        double minStock = double.infinity;
        for (final bid in _selectedBranchIds) {
          final bStock = ingredient.getAvailable(bid);
          if (bStock < minStock) minStock = bStock;
        }
        availableStock = minStock.isFinite ? minStock : 0.0;
      } else {
        availableStock = ingredient.currentStock;
      }
      final possible = (availableStock / grossQty).floor();
      final statusColor = possible <= 0
          ? Colors.red
          : possible < 10
              ? Colors.orange
              : Colors.green;

      forecastRows.add({
        'name': ingredient.name,
        'stock': availableStock,
        'unit': ingredient.unit,
        'possible': possible,
        'statusColor': statusColor,
      });

      if (maxServings == null || possible < maxServings) {
        maxServings = possible;
        bottleneckName = ingredient.name;
      }
    }
    setState(() {
      _liveRecipeCost = cost;
      final currentPrice = double.tryParse(_priceController.text) ?? 0.0;
      _foodCostPct =
          (currentPrice > 0 && cost > 0) ? (cost / currentPrice) * 100 : 0.0;
      _cachedForecastRows = forecastRows;
      _cachedMaxServings = maxServings;
      _cachedBottleneck = bottleneckName;
    });
  }

  IngredientModel? _ingredientForLine(RecipeIngredientLine line) {
    return _allIngredients.where((i) => i.id == line.ingredientId).firstOrNull;
  }

  bool _canConvertRecipeUnit(String fromUnit, String toUnit) {
    return IngredientService.canConvertUnit(fromUnit, toUnit);
  }

  String _preferredRecipeUnitForIngredient(
    IngredientModel ingredient,
    String currentUnit,
  ) {
    final cleanCurrent = currentUnit.trim();
    if (cleanCurrent.isNotEmpty &&
        _canConvertRecipeUnit(cleanCurrent, ingredient.unit)) {
      return cleanCurrent;
    }
    return ingredient.unit;
  }

  double _quantityForUnitChange(
    RecipeIngredientLine line,
    String nextUnit,
    IngredientModel? ingredient,
  ) {
    if (line.quantity <= 0) return line.quantity;
    final previousUnit = line.unit.trim().isNotEmpty
        ? line.unit.trim()
        : (ingredient?.unit.trim() ?? '');
    if (previousUnit.isEmpty || nextUnit.trim().isEmpty) return line.quantity;
    final converted =
        IngredientService.convertUnit(line.quantity, previousUnit, nextUnit);
    return converted ?? line.quantity;
  }

  String _formatRecipeQuantity(double value) {
    if (!value.isFinite || value <= 0) return '';
    final fixed = value.abs() >= 100
        ? value.toStringAsFixed(2)
        : value.toStringAsFixed(4);
    return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  String? _validateRecipeLinesForSave() {
    if (!_menuInventoryIntegrationEnabled) return null;
    return RecipeValidationService.validateForStockControl(
      lines: _ingredientLines,
      availableIngredients: _allIngredients,
    );
  }

  List<RecipeIngredientLine> _normalizedRecipeLinesForSave() {
    return _ingredientLines
        .where((line) => line.ingredientId.trim().isNotEmpty)
        .map((line) {
      final ingredient = _ingredientForLine(line);
      final rawUnit = line.unit.trim().isNotEmpty
          ? line.unit.trim()
          : (ingredient?.unit ?? '');
      return line.copyWith(
        ingredientName: ingredient?.name ?? line.ingredientName,
        unit: rawUnit.isEmpty ? '' : IngredientService.normalizeUnit(rawUnit),
      );
    }).toList();
  }

  void _applyRecipeLink(Map<String, dynamic> recipe,
      {double currentPrice = 0.0}) {
    if (recipe.isEmpty) return;
    final cost = (recipe['totalCost'] as num?)?.toDouble() ?? 0.0;
    final allergens = List<String>.from(recipe['allergenTags'] ?? []);
    final prepMins = (recipe['prepTimeMinutes'] as num?)?.toInt();
    setState(() {
      _linkedRecipeId = recipe['id'] as String?;
      _linkedRecipeName = recipe['name'] as String?;
      _linkedAllergens = allergens;
      _foodCostPct =
          (currentPrice > 0 && cost > 0) ? (cost / currentPrice) * 100 : 0.0;
      if (prepMins != null) _preparationTime = prepMins.clamp(5, 60);
    });
  }

  @override
  void dispose() {
    _nameController.removeListener(_markDirty);
    _nameArController.removeListener(_markDirty);
    _descController.removeListener(_markDirty);
    _descArController.removeListener(_markDirty);
    _priceController.removeListener(_markDirty);
    _priceController.removeListener(_onPriceChanged);
    _imageUrlController.removeListener(_markDirty);
    _discountedPriceController.removeListener(_markDirty);
    _estimatedTimeController.removeListener(_markDirty);
    _sortOrderController.removeListener(_markDirty);
    _caloriesController.removeListener(_markDirty);

    _ingredientStreamSub?.cancel();
    _nameController.dispose();
    _nameArController.dispose();
    _descController.dispose();
    _descArController.dispose();
    _priceController.dispose();
    _imageUrlController.dispose();
    _estimatedTimeController.dispose();
    _sortOrderController.dispose();
    _discountedPriceController.dispose();
    _caloriesController.dispose();
    _talabatPriceController.removeListener(_markDirty);
    _talabatPriceController.removeListener(_onPriceChanged);
    _keetaPriceController.removeListener(_markDirty);
    _keetaPriceController.removeListener(_onPriceChanged);
    _snoonuPriceController.removeListener(_markDirty);
    _snoonuPriceController.removeListener(_onPriceChanged);
    _webPriceController.removeListener(_markDirty);
    _webPriceController.removeListener(_onPriceChanged);
    _posPriceController.removeListener(_markDirty);
    _posPriceController.removeListener(_onPriceChanged);
    _talabatPriceController.dispose();
    _keetaPriceController.dispose();
    _snoonuPriceController.dispose();
    _webPriceController.dispose();
    _posPriceController.dispose();
    _aggregatorMarkupPercentController.dispose();

    // ── Dispose FocusNodes & Timers ──
    _nameFocusNode.dispose();
    _nameArFocusNode.dispose();
    _priceFocusNode.dispose();
    _prepTimeFocusNode.dispose();
    _discountPriceFocusNode.dispose();
    _talabatPriceFocusNode.dispose();
    _keetaPriceFocusNode.dispose();
    _snoonuPriceFocusNode.dispose();
    _webPriceFocusNode.dispose();
    _posPriceFocusNode.dispose();

    _variantDeleteTimer?.cancel();
    _ingredientDeleteTimer?.cancel();
    _confirm86Timer?.cancel();

    for (var controller in _ingredientQtyControllers.values) {
      controller.dispose();
    }
    for (var controller in _variantNameControllers.values) {
      controller.dispose();
    }
    for (var controller in _variantPriceControllers.values) {
      controller.dispose();
    }
    for (var controller in _variantIngredientQtyControllers.values) {
      controller.dispose();
    }
    for (var controller in _instructionControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  // ─── Detect changed fields ────────────────────────────────────────────────
  List<String> _getChangedFields() {
    final changes = <String>[];
    if (_nameController.text.trim() != (_originalData['name'] ?? '')) {
      changes.add('Name');
    }
    if (_nameArController.text.trim() != (_originalData['name_ar'] ?? '')) {
      changes.add('Name (Arabic)');
    }
    if (_descController.text.trim() != (_originalData['description'] ?? '')) {
      changes.add('Description');
    }
    if (_descArController.text.trim() !=
        (_originalData['description_ar'] ?? '')) {
      changes.add('Description (Arabic)');
    }
    final newPrice = double.tryParse(_priceController.text) ?? 0.0;
    final oldPrice = (_originalData['price'] as num?)?.toDouble() ?? 0.0;
    if (newPrice != oldPrice) changes.add('Price');

    final newDiscount = double.tryParse(_discountedPriceController.text);
    final oldDiscount = (_originalData['discountedPrice'] as num?)?.toDouble();
    if (newDiscount != oldDiscount) changes.add('Discounted Price');

    if (_imageUrlController.text.trim() != (_originalData['imageUrl'] ?? '')) {
      changes.add('Image');
    }
    if (_selectedCategoryId != _originalData['categoryId']) {
      changes.add('Category');
    }
    if (_isAvailable != (_originalData['isAvailable'] ?? true)) {
      changes.add('Availability');
    }
    if (_isPopular != (_originalData['isPopular'] ?? false)) {
      changes.add('Popular');
    }
    if (_isVeg != (_originalData['isVeg'] ?? false)) changes.add('Veg/Non-Veg');
    if (_isHealthy != (_originalData['tags']?['Healthy'] ?? false)) {
      changes.add('Healthy');
    }
    if (_isSpicy != (_originalData['tags']?['Spicy'] ?? false)) {
      changes.add('Spicy');
    }
    final oldPrepTime =
        (_originalData['preparationTime'] as num?)?.toInt() ?? 15;
    if (_menuInventoryIntegrationEnabled && _preparationTime != oldPrepTime) {
      changes.add('Preparation Time');
    }

    if (_estimatedTimeController.text.trim() !=
        _getStringFromDynamic(_originalData['EstimatedTime'], '25-35')) {
      changes.add('Est. Delivery Time');
    }
    final newSort = int.tryParse(_sortOrderController.text) ?? 0;
    final oldSort = (_originalData['sortOrder'] is num)
        ? (_originalData['sortOrder'] as num).toInt()
        : (int.tryParse(_originalData['sortOrder']?.toString() ?? '0') ?? 0);
    if (newSort != oldSort) changes.add('Sort Order');

    final newCalories = int.tryParse(_caloriesController.text.trim());
    final oldCalories = (_originalData['calories'] as num?)?.toInt();
    if (newCalories != oldCalories) changes.add('Calories');

    if (_menuInventoryIntegrationEnabled &&
        _linkedRecipeId != _originalData['recipeId']) {
      changes.add('Linked Recipe');
    }

    // Branches
    final oldBranches = List<String>.from(_originalData['branchIds'] ?? []);
    final currentBranches = List<String>.from(_selectedBranchIds);
    oldBranches.sort();
    currentBranches.sort();
    if (oldBranches.join(',') != currentBranches.join(',')) {
      changes.add('Branches');
    }

    // Discount Expiry
    final oldExpiry = (_originalData['discountExpiryDate'] as Timestamp?)?.toDate();
    if (_discountExpiryDate != oldExpiry) {
      changes.add('Discount Expiry');
    }

    // Allergens
    final oldAllergens = List<String>.from(_originalData['allergenWarnings'] ?? []);
    final currentAllergens = List<String>.from(_linkedAllergens);
    oldAllergens.sort();
    currentAllergens.sort();
    if (oldAllergens.join(',') != currentAllergens.join(',')) {
      changes.add('Allergens');
    }

    // Channel prices
    final oldChannelPrices = Map<String, dynamic>.from(_originalData['channelPrices'] ?? {});
    final currentChannelPrices = <String, double>{};
    final tP = double.tryParse(_talabatPriceController.text.trim());
    if (tP != null && tP > 0) currentChannelPrices['talabat'] = tP;
    final kP = double.tryParse(_keetaPriceController.text.trim());
    if (kP != null && kP > 0) currentChannelPrices['keeta'] = kP;
    final sP = double.tryParse(_snoonuPriceController.text.trim());
    if (sP != null && sP > 0) currentChannelPrices['snoonu'] = sP;
    final wP = double.tryParse(_webPriceController.text.trim());
    if (wP != null && wP > 0) currentChannelPrices['web'] = wP;
    final pP = double.tryParse(_posPriceController.text.trim());
    if (pP != null && pP > 0) currentChannelPrices['pos'] = pP;
    bool channelPriceDiff = false;
    for (final k in {'talabat', 'keeta', 'snoonu', 'web', 'pos'}) {
      final oldVal = (oldChannelPrices[k] as num?)?.toDouble() ?? 0.0;
      final newVal = currentChannelPrices[k] ?? 0.0;
      if ((oldVal - newVal).abs() > 0.001) {
        channelPriceDiff = true;
        break;
      }
    }
    if (channelPriceDiff) changes.add('Aggregator Prices');

    // Variants
    final oldVariants = _originalData['variants'] as Map? ?? {};
    if (oldVariants.length != _variants.length) {
      changes.add('Variants');
    } else {
      bool variantDiff = false;
      for (final v in _variants) {
        final id = v['id'].toString();
        final oldV = oldVariants[id] as Map?;
        if (oldV == null ||
            oldV['name'] != v['name'] ||
            ((oldV['variantprice'] as num?)?.toDouble() ?? 0.0) !=
                ((v['variantprice'] as num?)?.toDouble() ?? 0.0)) {
          variantDiff = true;
          break;
        }
      }
      if (variantDiff) changes.add('Variants');
    }

    // If no specific change detected but something was saved, mark generic
    return changes;
  }

  // ─── Save ─────────────────────────────────────────────────────────────────
  Future<void> _saveMenuItem() async {
    if (!_formKey.currentState!.validate()) return;
    if (!mounted) return;

    if (_selectedCategoryId == null || _selectedCategoryId!.trim().isEmpty) {
      _showError('Please select a menu category.');
      return;
    }

    final userScope = context.read<UserScopeService>();
    final db = FirebaseFirestore.instance;

    List<String> branchIdsToSave;
    if (userScope.isSuperAdmin) {
      if (_selectedBranchIds.isEmpty && userScope.branchIds.isNotEmpty) {
        _selectedBranchIds = List<String>.from(userScope.branchIds);
      }
      branchIdsToSave = _selectedBranchIds;
    } else {
      branchIdsToSave = _selectedBranchIds
          .where((id) => userScope.branchIds.contains(id))
          .toList();
      if (branchIdsToSave.isEmpty && userScope.branchIds.isNotEmpty) {
        branchIdsToSave = List<String>.from(userScope.branchIds);
      }
    }

    if (branchIdsToSave.isEmpty) {
      if (!mounted) return;
      _showError(userScope.isSuperAdmin
          ? 'Please select at least one branch'
          : 'No branch assigned. Please contact administrator.');
      return;
    }

    for (var variant in _variants) {
      if (variant['name'].toString().trim().isEmpty) {
        _showError('All variant rows must have a name. Please enter a name or remove empty variant rows.');
        return;
      }
    }

    final recipeValidationMessage = _validateRecipeLinesForSave();
    if (recipeValidationMessage != null) {
      _showError(recipeValidationMessage);
      return;
    }

    final canSave = _menuInventoryIntegrationEnabled
        ? await _confirmInventoryBeforeSave(branchIdsToSave)
        : true;
    if (!canSave || !mounted) {
      return;
    }

    setState(() => _isLoading = true);

    final Map<String, Map<String, dynamic>> variantsMap = {};
    for (var variant in _variants) {
      if (variant['name'].toString().isNotEmpty) {
        final variantId = variant['id'].toString();
        variantsMap[variantId] = {
          'id': variantId,
          'name': variant['name'],
          'variantprice': variant['variantprice'],
          if (variant['recipeId'] != null) 'recipeId': variant['recipeId'],
          if (variant['ingredientId'] != null)
            'ingredientId': variant['ingredientId'],
          if (variant['ingredientQuantity'] != null)
            'ingredientQuantity': variant['ingredientQuantity'],
          if (variant['ingredientUnit'] != null)
            'ingredientUnit': variant['ingredientUnit'],
          if (variant['ingredients'] != null)
            'ingredients': variant['ingredients'],
        };
      }
    }

    final double? discountedPrice =
        double.tryParse(_discountedPriceController.text);

    // Build channel prices map
    final Map<String, dynamic> channelPricesMap = {};
    final tPrice = double.tryParse(_talabatPriceController.text.trim());
    if (tPrice != null && tPrice > 0) channelPricesMap['talabat'] = tPrice;
    final kPrice = double.tryParse(_keetaPriceController.text.trim());
    if (kPrice != null && kPrice > 0) channelPricesMap['keeta'] = kPrice;
    final sPrice = double.tryParse(_snoonuPriceController.text.trim());
    if (sPrice != null && sPrice > 0) channelPricesMap['snoonu'] = sPrice;
    final wPrice = double.tryParse(_webPriceController.text.trim());
    if (wPrice != null && wPrice > 0) channelPricesMap['web'] = wPrice;
    final pPrice = double.tryParse(_posPriceController.text.trim());
    if (pPrice != null && pPrice > 0) channelPricesMap['pos'] = pPrice;

    final data = {
      'name': _nameController.text.trim(),
      'name_ar': _nameArController.text.trim(),
      'nameAr': _nameArController.text.trim(),
      'description': _descController.text.trim(),
      'description_ar': _descArController.text.trim(),
      'descriptionAr': _descArController.text.trim(),
      'price': double.tryParse(_priceController.text) ?? 0.0,
      'discountedPrice': (discountedPrice != null && discountedPrice > 0)
          ? discountedPrice
          : null,
      'imageUrl': _imageUrlController.text.trim(),
      'EstimatedTime': _estimatedTimeController.text.trim(),
      'sortOrder': int.tryParse(_sortOrderController.text) ?? 0,
      'isAvailable': _isAvailable,
      'channelAvailability': _channelAvailability,
      'channelPrices': channelPricesMap.isNotEmpty ? channelPricesMap : null,
      'isPopular': _isPopular,
      'isVeg': _isVeg,
      'calories': int.tryParse(_caloriesController.text.trim()),
      'preparationTime': _preparationTime,
      'categoryId': _selectedCategoryId,
      'branchIds': branchIdsToSave,
      'tags': _tags,
      'variants': variantsMap.isNotEmpty ? variantsMap : null,
      'addons': variantsMap.isNotEmpty ? variantsMap.values.toList() : null,
      'discountExpiryDate': _discountExpiryDate != null
          ? Timestamp.fromDate(_discountExpiryDate!)
          : null,
      'lastUpdated': FieldValue.serverTimestamp(),
    };
    if (_menuInventoryIntegrationEnabled) {
      data.addAll({
        'recipeId': _linkedRecipeId,
        'prepTimeMinutes': _preparationTime,
        'allergenWarnings': _linkedAllergens,
        'foodCostPercentage': _ingredientLines.isNotEmpty ? _foodCostPct : null,
        'dishCost': _ingredientLines.isNotEmpty ? _liveRecipeCost : null,
      });
    }
    _applyImageFields(data);

    try {
      final String docId = _isEdit
          ? widget.doc!.id
          : _newDishDocId!;

      // ── Handle Recipe saving/updating ──
      String? finalRecipeId = _linkedRecipeId;
      if (_menuInventoryIntegrationEnabled && finalRecipeId != null) {
        final cleanInstructions =
            _instructions.where((s) => s.trim().isNotEmpty).toList();
        final cleanIngredients = _normalizedRecipeLinesForSave();
        // Update linked recipe even if all ingredients were cleared, so stale
        // ingredients are never kept deducting on future orders.
        final existingRecipe = await _recipeService.getRecipe(finalRecipeId);
        if (existingRecipe != null) {
          final dishName = _nameController.text.trim();
          final isExclusiveRecipe =
              existingRecipe.linkedMenuItemId == null ||
                  existingRecipe.linkedMenuItemId!.isEmpty ||
                  existingRecipe.linkedMenuItemId == docId ||
                  existingRecipe.name == '$dishName Recipe' ||
                  existingRecipe.name == 'New Recipe';
          if (isExclusiveRecipe) {
            final recipeNameToKeep = dishName.isNotEmpty
                ? '$dishName Recipe'
                : existingRecipe.name;
            final updatedRecipe = existingRecipe.copyWith(
              branchIds: branchIdsToSave,
              name: recipeNameToKeep,
              description: _descController.text.trim(),
              ingredients: cleanIngredients,
              totalCost: _liveRecipeCost,
              instructions: cleanInstructions,
              prepTimeMinutes: _preparationTime,
              linkedMenuItemId: docId,
              linkedMenuItemName: dishName,
              updatedAt: TimeUtils.nowQatar(),
            );
            await _recipeService.updateRecipe(updatedRecipe);
          }
        }
      } else if (_menuInventoryIntegrationEnabled &&
          (_ingredientLines.isNotEmpty ||
              _instructions.any((s) => s.trim().isNotEmpty))) {
        final cleanInstructions =
            _instructions.where((s) => s.trim().isNotEmpty).toList();
        final cleanIngredients = _normalizedRecipeLinesForSave();
        if (cleanInstructions.isNotEmpty || cleanIngredients.isNotEmpty) {
          final newRecipeId = db.collection('recipes').doc().id;
          final newRecipe = RecipeModel(
            id: newRecipeId,
            branchIds: branchIdsToSave,
            name: _nameController.text.trim(),
            description: _descController.text.trim(),
            ingredients: cleanIngredients,
            totalCost: _liveRecipeCost,
            instructions: cleanInstructions,
            prepTimeMinutes: _preparationTime,
            yield_: '',
            servingSize: '',
            difficultyLevel: 'medium',
            categoryTags: [],
            allergenTags: [],
            photoUrls: [],
            linkedMenuItemId: docId,
            linkedMenuItemName: _nameController.text.trim(),
            isActive: true,
            createdAt: TimeUtils.nowQatar(),
            updatedAt: TimeUtils.nowQatar(),
          );
          // Skip stubbing menu_items before the main dish save succeeds.
          await _recipeService.addRecipe(newRecipe, syncMenuItem: false);
          finalRecipeId = newRecipeId;
        }
      }

      if (_menuInventoryIntegrationEnabled) {
        data['recipeId'] = finalRecipeId;
      }

      if (_menuInventoryIntegrationEnabled &&
          _originalData['recipeId'] != null &&
          _linkedRecipeId == null) {
        try {
          final oldRecipeId = _originalData['recipeId'].toString();
          final oldRecipe = await _recipeService.getRecipe(oldRecipeId);
          if (oldRecipe != null && oldRecipe.linkedMenuItemId == docId) {
            await _recipeService.updateRecipe(oldRecipe.copyWith(
              linkedMenuItemId: '',
              linkedMenuItemName: '',
              updatedAt: TimeUtils.nowQatar(),
            ));
          }
        } catch (e) {
          debugPrint('Error unlinking old recipe: $e');
        }
      }

      final changedFields = _isEdit ? _getChangedFields() : ['Created'];

      bool pushToAggregators = false;
      if (_isEdit && (changedFields.contains('Aggregator Prices') || changedFields.contains('Channel Availability'))) {
        final shouldPush = await showDialog<bool>(
          context: context,
          builder: (ctx) => Shortcuts(
            shortcuts: {
              LogicalKeySet(LogicalKeyboardKey.escape): const CancelOrPopIntent(),
            },
            child: Actions(
              actions: {
                CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
                  onInvoke: (_) => Navigator.of(ctx).pop(false),
                ),
              },
              child: AlertDialog(
                backgroundColor: _surface,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                title: Row(
                  children: [
                    Icon(Icons.cloud_upload_rounded, color: _primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('Push to Connected Aggregators?',
                          style: TextStyle(color: _text)),
                    ),
                  ],
                ),
                content: Text(
                  'You modified channel prices or availability for this dish.\n\n'
                  'Would you like to sync these changes directly to connected aggregators (Talabat, Keeta) now?',
                  style: TextStyle(color: _textMuted),
                ),
                actions: [
                  TextButton(
                    style: TextButton.styleFrom(minimumSize: const Size(130, 48)),
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Save in App Only'),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
                    icon: const Icon(Icons.cloud_upload_rounded, size: 16),
                    label: const Text('Save & Push Live'),
                    onPressed: () => Navigator.pop(ctx, true),
                  ),
                ],
              ),
            ),
          ),
        );
        if (shouldPush == true) {
          pushToAggregators = true;
        }
      }

      if (!mounted) return;
      if (_isEdit) {
        if (_menuInventoryIntegrationEnabled) {
          final computedFields = MenuItemStockAssessmentService.buildComputedAvailabilityFields(
            targetBranchIds: branchIdsToSave,
            assessmentsByBranch: _lastAssessmentsByBranch,
            isManualOutOfStock: _isOutOfStock,
            existingData: widget.doc?.data() as Map<String, dynamic>?,
            updatedBy: userScope.userIdentifier,
          );
          data.addAll(computedFields);
        } else {
          final filterService = context.read<BranchFilterService>();
          final currentBranch = filterService.selectedBranchId;
          final List<String> branchIdsForStock = (currentBranch != null && currentBranch.isNotEmpty)
              ? <String>[currentBranch]
              : List<String>.from(_selectedBranchIds.isNotEmpty ? _selectedBranchIds : branchIdsToSave);

          if (!_isOutOfStock || branchIdsForStock.isNotEmpty) {
            final oosData = MenuItemStockAssessmentService.manualOutOfStockUpdate(
              branchIds: branchIdsForStock.isNotEmpty
                  ? branchIdsForStock
                  : <String>['_placeholder_'],
              isOutOfStock: _isOutOfStock,
              updatedBy: userScope.userIdentifier,
            );
            data.addAll(oosData);
          }
        }
        await db.collection('menu_items').doc(docId).update(data);
      } else {
        if (_menuInventoryIntegrationEnabled) {
          final computedFields = MenuItemStockAssessmentService.buildComputedAvailabilityFields(
            targetBranchIds: branchIdsToSave,
            assessmentsByBranch: _lastAssessmentsByBranch,
            isManualOutOfStock: _isOutOfStock,
            updatedBy: userScope.userIdentifier,
          );
          data.addAll(computedFields);
        } else {
          data.addAll(MenuItemStockAssessmentService.manualOutOfStockCreateFields(
            branchIds: branchIdsToSave,
            isOutOfStock: _isOutOfStock,
            updatedBy: userScope.userIdentifier,
          ));
        }
        await db.collection('menu_items').doc(docId).set(data);
      }

      await _deletePreviousUploadedImageIfReplaced('menu_items/');

      if (_selectedCategoryId != null && branchIdsToSave.isNotEmpty) {
        try {
          await db
              .collection('menu_categories')
              .doc(_selectedCategoryId)
              .update({
            'branchIds': FieldValue.arrayUnion(branchIdsToSave),
          });
        } catch (e) {
          debugPrint('Could not auto-link category: $e');
        }
      }

      // Write edit history log
      if (changedFields.isNotEmpty) {
        await db
            .collection('menu_items')
            .doc(docId)
            .collection('edit_history')
            .add({
          'editedBy': userScope.userIdentifier,
          'editedAt': FieldValue.serverTimestamp(),
          'changedFields': changedFields,
        });
      }

      if (pushToAggregators) {
        try {
          final filterService = context.read<BranchFilterService>();
          final effBranch = filterService.effectiveSelectedBranchId(userScope.branchIds) ??
              (branchIdsToSave.isNotEmpty ? branchIdsToSave.first : '');
          await _aggregatorControlsService.syncMenuItemToAggregators(
            itemId: docId,
            branchId: effBranch,
            channelPrices: channelPricesMap,
            channelAvailability: _channelAvailability,
          );
        } catch (e) {
          debugPrint('[DishEditScreenLarge] Post-save aggregator sync warning: $e');
        }
      }

      _showSuccess(pushToAggregators
          ? 'Menu item saved and pushed to connected aggregators!'
          : (_isEdit
              ? 'Menu item updated successfully!'
              : 'Menu item added successfully!'));
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      _showError('Error saving menu item: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<bool> _confirmInventoryBeforeSave(List<String> branchIdsToSave) async {
    if (!_menuInventoryIntegrationEnabled) return true;
    final itemName = _nameController.text.trim().isNotEmpty
        ? _nameController.text.trim()
        : 'This dish';

    if (_ingredientLines.isNotEmpty && _loadingIngredients) {
      _showError(
        'Ingredient inventory is still loading. Please wait a moment and try again.',
      );
      return false;
    }

    _lastAssessmentsByBranch.clear();

    // Evaluate stock individually for every branch being saved
    for (final branchId in branchIdsToSave) {
      final branchAssessment = _stockAssessmentService.assessDraftMenuItem(
        menuItemId: widget.doc?.id ?? '__draft__',
        menuItemName: itemName,
        recipeId: _linkedRecipeId,
        recipeName: _linkedRecipeName,
        ingredientLines: _ingredientLines,
        ingredients: _allIngredients,
        quantity: 1,
        branchIds: [branchId],
      );
      _lastAssessmentsByBranch[branchId] = branchAssessment;
    }

    final filterService = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();

    // Overall assessment across branches for confirmation prompt
    final branchesToPrompt = filterService.selectedBranchId != null
        ? [filterService.selectedBranchId!]
        : (branchIdsToSave.isNotEmpty ? branchIdsToSave : userScope.branchIds);

    final assessment = _stockAssessmentService.assessDraftMenuItem(
      menuItemId: widget.doc?.id ?? '__draft__',
      menuItemName: itemName,
      recipeId: _linkedRecipeId,
      recipeName: _linkedRecipeName,
      ingredientLines: _ingredientLines,
      ingredients: _allIngredients,
      quantity: 1,
      branchIds: branchesToPrompt,
    );

    final String branchContext = filterService.selectedBranchId != null
        ? filterService.getBranchName(filterService.selectedBranchId!)
        : 'All Saved Branches';

    if (!assessment.needsAttention) {
      return true;
    }

    final hasBlockingIssues = assessment.hasBlockingIssues;
    final hasLowStockIssues = assessment.hasLowStockIssues;

    final accentColor = hasBlockingIssues
        ? Colors.red
        : hasLowStockIssues
            ? Colors.orange
            : Colors.blue;
    final summaryColor = hasBlockingIssues
        ? Colors.red.shade700
        : hasLowStockIssues
            ? Colors.orange.shade800
            : Colors.blue.shade700;
    final title = hasBlockingIssues
        ? 'Out-of-Stock Ingredients'
        : hasLowStockIssues
            ? 'Low-Stock Ingredients'
            : 'Inventory Link Warning';
    final summary = hasBlockingIssues
        ? 'This dish currently depends on ingredients that are out of stock.'
        : hasLowStockIssues
            ? 'This dish currently depends on low-stock ingredients.'
            : 'This dish is not fully connected to inventory tracking yet.';

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: !hasBlockingIssues,
      builder: (dialogContext) => Shortcuts(
        shortcuts: {
          LogicalKeySet(LogicalKeyboardKey.escape): const CancelOrPopIntent(),
        },
        child: Actions(
          actions: {
            CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
              onInvoke: (_) => Navigator.of(dialogContext).pop(false),
            ),
          },
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                Icon(
                  hasBlockingIssues
                      ? Icons.cancel_rounded
                      : Icons.inventory_2_rounded,
                  color: accentColor,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(title)),
              ],
            ),
            content: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 560,
                maxHeight: (MediaQuery.sizeOf(dialogContext).height * 0.65).clamp(240.0, 520.0),
              ),
              child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: accentColor.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: accentColor.withOpacity(0.08),
                    ),
                  ),
                  child: Text(
                    summary,
                    style: TextStyle(
                      color: summaryColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (hasBlockingIssues && branchesToPrompt.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    'If you continue, POS will block this dish dynamically until the ingredient stock is refilled. This will not create a manual out-of-stock override for $branchContext.',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.red.shade700,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (assessment.warnings.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'Warnings',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...assessment.warnings.map(
                    (warning) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: accentColor,
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: Text(warning)),
                        ],
                      ),
                    ),
                  ),
                ],
                if (assessment.ingredientIssues.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'Affected Ingredients',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ...assessment.ingredientIssues.map(
                    (issue) => Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: issue.isBlocking
                            ? Colors.red.withOpacity(0.08)
                            : Colors.orange.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: issue.isBlocking
                              ? Colors.red.withOpacity(0.08)
                              : Colors.orange.withOpacity(0.08),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  issue.ingredientName,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: Colors.black,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: issue.isBlocking
                                      ? Colors.red.withOpacity(0.08)
                                      : Colors.orange.withOpacity(0.08),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  issue.statusLabel,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: issue.isBlocking
                                        ? Colors.red.shade700
                                        : Colors.orange.shade800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Available: ${issue.availableStock.toStringAsFixed(2)} ${issue.unit}  |  Need: ${issue.requiredStock.toStringAsFixed(2)} ${issue.unit}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[700],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Possible servings at current stock: ${issue.possibleServings}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[700],
                            ),
                          ),
                          if (issue.note?.isNotEmpty == true) ...[
                            const SizedBox(height: 4),
                            Text(
                              issue.note!,
                              style: TextStyle(
                                fontSize: 12,
                                color: issue.isBlocking
                                    ? Colors.red.shade700
                                    : Colors.orange.shade800,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(120, 48)),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Back to Editor'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              minimumSize: const Size(140, 48),
              backgroundColor: accentColor,
              foregroundColor: Colors.white,
            ),
            child: Text(
              hasBlockingIssues
                  ? 'Save Anyway'
                  : hasLowStockIssues
                      ? 'Save Anyway'
                      : 'Save Without Tracking',
            ),
          ),
        ],
      ),
    ),
  ),
);

    return confirmed == true;
  }

  void _showError(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: Colors.green,
        content: Row(
          children: [
            const Icon(Icons.check_circle, color: Colors.white, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
  }

  void _applyImageFields(Map<String, dynamic> data) {
    final imageUrl = _imageUrlController.text.trim();
    if (_uploadedImageResult != null &&
        imageUrl == _uploadedImageResult!.downloadUrl) {
      data.addAll({
        'imageUrl': _uploadedImageResult!.downloadUrl,
        'imageStoragePath': _uploadedImageResult!.storagePath,
        'imageContentType': _uploadedImageResult!.contentType,
        'imageSizeBytes': _uploadedImageResult!.sizeBytes,
        'imageOriginalSizeBytes': _uploadedImageResult!.originalSizeBytes,
        'imageOriginalName': _uploadedImageResult!.originalName,
        'imageCompressed': _uploadedImageResult!.compressed,
        'imageMetadata': _uploadedImageResult!.toFirestore(),
        'imageUpdatedAt': FieldValue.serverTimestamp(),
      });
      return;
    }

    final originalImageUrl = (_originalData['imageUrl'] ?? '').toString();
    if (imageUrl.isEmpty || imageUrl != originalImageUrl) {
      data.addAll({
        'imageStoragePath': null,
        'imageContentType': null,
        'imageSizeBytes': null,
        'imageOriginalSizeBytes': null,
        'imageOriginalName': null,
        'imageCompressed': null,
        'imageMetadata': null,
        'imageUpdatedAt':
            imageUrl.isEmpty ? null : FieldValue.serverTimestamp(),
      });
    }
  }

  Future<void> _deletePreviousUploadedImageIfReplaced(
    String expectedPrefix,
  ) async {
    final uploaded = _uploadedImageResult;
    if (uploaded == null) return;
    final oldPath = (_originalData['imageStoragePath'] ?? '').toString().trim();
    if (oldPath.isEmpty ||
        oldPath == uploaded.storagePath ||
        !oldPath.startsWith(expectedPrefix)) {
      return;
    }
    await _imageUploadService.deleteImageByPath(oldPath);
  }

  // â”€â”€ Image upload â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
  Future<void> _uploadMenuImage() async {
    final result = await _imageUploadService.pickCompressAndUploadImage(
      context: context,
      storageFolder: 'menu_items',
      filePrefix: _isEdit ? widget.doc!.id : _nameController.text.trim(),
      quality: 82,
      maxWidth: 1400,
      maxHeight: 1400,
      maxFileSizeBytes: 1200 * 1024,
    );
    if (result == null || !mounted) return;
    setState(() {
      _uploadedImageResult = result;
      _imageUrlController.text = result.downloadUrl;
    });
    _showSuccess('Image compressed and uploaded successfully!');
  }

  void _handleImageUrlChanged(String value) {
    if (_uploadedImageResult != null &&
        value.trim() != _uploadedImageResult!.downloadUrl) {
      _uploadedImageResult = null;
    }
    setState(() {});
  }

  // ─── Variant helpers ──────────────────────────────────────────────────────
  void _addVariant() {
    if (!mounted) return;
    setState(() {
      _variants.add({
        'id': TimeUtils.nowQatar().millisecondsSinceEpoch.toString(),
        'name': '',
        'variantprice': 0.0,
      });
    });
  }

  Future<bool> _confirmDiscardIfNeeded() async {
    if (!_isDirty) return true;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => Shortcuts(
        shortcuts: {
          LogicalKeySet(LogicalKeyboardKey.escape): const CancelOrPopIntent(),
        },
        child: Actions(
          actions: {
            CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
              onInvoke: (_) => Navigator.of(ctx).pop(false),
            ),
          },
          child: AlertDialog(
            title: const Text('Discard Unsaved Changes?'),
            content: const Text(
              'You have unsaved changes on this dish. Are you sure you want to discard them?',
            ),
            actions: [
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(120, 48)),
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep Editing'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(120, 48),
                  backgroundColor: Colors.red,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Discard', style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      ),
    );
    return confirm == true;
  }

  Future<void> _handlePop() async {
    if (await _confirmDiscardIfNeeded()) {
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _removeVariant(int index) {
    if (!mounted) return;
    final v = _variants[index];
    final varId = v['id'].toString();
    _variantNameControllers.remove(varId)?.dispose();
    _variantPriceControllers.remove(varId)?.dispose();
    _variantIngredientQtyControllers.remove(varId)?.dispose();
    setState(() => _variants.removeAt(index));
  }

  // ─── 2-Step Interaction Handlers (Ergonomic Touch Protection) ─────────────
  void _initiateVariantDelete(int index) {
    if (_pendingDeleteVariantIndex == index) {
      _variantDeleteTimer?.cancel();
      _pendingDeleteVariantIndex = null;
      _removeVariant(index);
    } else {
      _variantDeleteTimer?.cancel();
      setState(() => _pendingDeleteVariantIndex = index);
      _variantDeleteTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _pendingDeleteVariantIndex = null);
      });
    }
  }

  void _initiateIngredientDelete(int idx) {
    if (_pendingDeleteIngredientIndex == idx) {
      _ingredientDeleteTimer?.cancel();
      _pendingDeleteIngredientIndex = null;
      setState(() {
        _ingredientQtyControllers.remove(idx)?.dispose();
        for (int i = idx; i < _ingredientLines.length - 1; i++) {
          final next = _ingredientQtyControllers.remove(i + 1);
          if (next != null) _ingredientQtyControllers[i] = next;
        }
        _ingredientLines.removeAt(idx);
        _recalcLiveRecipeCost();
        _isDirty = true;
      });
      _markDirty();
    } else {
      _ingredientDeleteTimer?.cancel();
      setState(() => _pendingDeleteIngredientIndex = idx);
      _ingredientDeleteTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _pendingDeleteIngredientIndex = null);
      });
    }
  }

  void _handleToggle86All() {
    final allAreOff = _channelAvailability.values.every((v) => !v);
    if (_confirm86Stage == 0) {
      setState(() => _confirm86Stage = allAreOff ? 2 : 1);
      _confirm86Timer?.cancel();
      _confirm86Timer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _confirm86Stage = 0);
      });
    } else {
      _confirm86Timer?.cancel();
      final enable = _confirm86Stage == 2;
      setState(() {
        _channelAvailability.updateAll((key, _) => enable);
        _confirm86Stage = 0;
        _isDirty = true;
      });
      _markDirty();
      HapticFeedback.heavyImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(enable
              ? 'All 5 channels restored to ACTIVE.'
              : 'EMERGENCY 86: All 5 channels set to SOLD OUT!'),
          backgroundColor:
              enable ? Colors.green.shade800 : Colors.red.shade900,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  // ─── Branch select (Bounded Height & Escape Dismissible) ──────────────────
  void _showMultiSelect() async {
    final userScope = context.read<UserScopeService>();
    showDialog(
      context: context,
      builder: (ctx) => Shortcuts(
        shortcuts: {
          LogicalKeySet(LogicalKeyboardKey.escape): const DismissIntent(),
        },
        child: Actions(
          actions: {
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) => Navigator.of(ctx).pop(),
            ),
          },
          child: AlertDialog(
            title: const Text('Select Branches'),
            content: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 480,
                maxHeight: (MediaQuery.sizeOf(ctx).height * 0.7).clamp(280.0, 520.0),
              ),
              child: MultiBranchSelector(
                selectedIds: _selectedBranchIds,
                allowedBranchIds:
                    userScope.isSuperAdmin ? null : userScope.branchIds,
                maxHeight:
                    (MediaQuery.sizeOf(ctx).height * 0.52).clamp(220.0, 420.0),
                onChanged: (selected) {
                  if (!mounted) return;
                  setState(() {
                    _selectedBranchIds = selected;
                    _isDirty = true;
                    _recalcLiveRecipeCost();
                  });
                  _markDirty();
                },
              ),
            ),
            actions: [
              ElevatedButton(
                style: ElevatedButton.styleFrom(minimumSize: const Size(90, 48)),
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Done'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ─── BUILD (Docked Dual-Panel Layout & Keyboard Traversal) ──────────────────
  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final filterService = context.watch<BranchFilterService>();
    final isSuperAdmin = userScope.isSuperAdmin;
    final branchContext = filterService.selectedBranchId != null
        ? filterService.getBranchName(filterService.selectedBranchId!)
        : 'All Branches';

    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldPop = await _confirmDiscardIfNeeded();
        if (shouldPop && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Shortcuts(
        shortcuts: <ShortcutActivator, Intent>{
          LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyS):
              const SaveDishIntent(),
          LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyS):
              const SaveDishIntent(),
          LogicalKeySet(LogicalKeyboardKey.control, LogicalKeyboardKey.keyP):
              const PushAggregatorsIntent(),
          LogicalKeySet(LogicalKeyboardKey.meta, LogicalKeyboardKey.keyP):
              const PushAggregatorsIntent(),
          LogicalKeySet(LogicalKeyboardKey.alt, LogicalKeyboardKey.digit8):
              const Toggle86AllIntent(),
          LogicalKeySet(LogicalKeyboardKey.escape): const CancelOrPopIntent(),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            SaveDishIntent: CallbackAction<SaveDishIntent>(
              onInvoke: (_) {
                if (!_isLoading) _saveMenuItem();
                return null;
              },
            ),
            PushAggregatorsIntent: CallbackAction<PushAggregatorsIntent>(
              onInvoke: (_) {
                if (_isEdit && !_isSyncingPrices) _syncPricesNow();
                return null;
              },
            ),
            Toggle86AllIntent: CallbackAction<Toggle86AllIntent>(
              onInvoke: (_) {
                _handleToggle86All();
                return null;
              },
            ),
            CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
              onInvoke: (_) {
                _handlePop();
                return null;
              },
            ),
          },
          child: FocusTraversalGroup(
            policy: OrderedTraversalPolicy(),
            child: Scaffold(
              backgroundColor: _theme.scaffoldBackgroundColor,
              body: Column(
                children: [
                  // ── Sticky Header bar ──────────────────────────────────────
                  _buildHeader(),
                  // ── Docked Dual-Panel Workspace (Zero Scroll Hell) ──────────
                  Expanded(
                    child: Form(
                      key: _formKey,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          // Left Operational Pane: Core Specs, Recipe, Ingredients, Variants
                          final leftCol = Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildBasicDetailsCard(),
                              if (_menuInventoryIntegrationEnabled) ...[
                                const SizedBox(height: 18),
                                _buildRecipeLinkCard(),
                              ],
                              const SizedBox(height: 18),
                              _buildVariantsCard(),
                              const SizedBox(height: 18),
                              _buildTagsCard(),
                              const SizedBox(height: 18),
                              if (_isEdit) _buildEditHistoryCard(),
                            ],
                          );

                          // Right Operational Pane: Omnichannel Pricing, Channels (86), Branches, Margin Metrics
                          final rightCol = Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildAggregatorPricingCard(),
                              const SizedBox(height: 18),
                              _buildAvailabilityCard(branchContext),
                              if (isSuperAdmin ||
                                  userScope.branchIds.length > 1) ...[
                                const SizedBox(height: 18),
                                _buildBranchAssignmentCard(),
                              ],
                              const SizedBox(height: 18),
                              _buildRightInfoSidebar(),
                              const SizedBox(height: 18),
                              _buildGalleryCard(),
                            ],
                          );

                          // Stacked fallback for displays < 1050px
                          if (constraints.maxWidth < 1050) {
                            return SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                              physics: const ClampingScrollPhysics(),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  leftCol,
                                  const SizedBox(height: 20),
                                  rightCol,
                                ],
                              ),
                            );
                          }

                          // Docked Multi-Panel Layout (1366x768 to 4K):
                          // Left Pane and Right Pane scroll independently with zero overflow!
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Left Pane: 58% width
                                Expanded(
                                  flex: 58,
                                  child: Scrollbar(
                                    thumbVisibility: true,
                                    child: SingleChildScrollView(
                                      physics: const ClampingScrollPhysics(),
                                      padding: const EdgeInsets.only(right: 12, bottom: 20),
                                      child: leftCol,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                // Right Pane: 42% width
                                Expanded(
                                  flex: 42,
                                  child: Scrollbar(
                                    thumbVisibility: true,
                                    child: SingleChildScrollView(
                                      physics: const ClampingScrollPhysics(),
                                      padding: const EdgeInsets.only(left: 4, bottom: 20),
                                      child: rightCol,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  // ── Persistent Sticky Operational Footer ───────────────────
                  _buildStickyDockedFooter(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─── STICKY HEADER ─────────────────────────────────────────────────────────
  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: _surface,
        border: Border(bottom: BorderSide(color: _border)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            offset: const Offset(0, 2),
            blurRadius: 6,
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: _handlePop,
            tooltip: 'Back to menu (Esc)',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        _isEdit
                            ? (_nameController.text.isNotEmpty
                                ? _nameController.text
                                : 'Edit Dish')
                            : 'New Dish',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: _text),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: _isEdit
                            ? Colors.green.shade50
                            : Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: _isEdit
                              ? Colors.green.shade200
                              : Colors.blue.shade200,
                        ),
                      ),
                      child: Text(
                        _isEdit ? 'Editing' : 'New',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: _isEdit
                              ? Colors.green.shade700
                              : Colors.blue.shade700,
                        ),
                      ),
                    ),
                    if (_isDirty) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.amber.shade300),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Colors.amber.shade800)),
                            const SizedBox(width: 5),
                            Text('Unsaved Changes',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.amber.shade900)),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                if (_isEdit)
                  Text(
                    'ID: ${widget.doc!.id}',
                    style: TextStyle(
                      fontSize: 11,
                      color: _textMuted,
                      fontFamily: 'monospace',
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: _isLoading ? null : _handlePop,
            style: OutlinedButton.styleFrom(
              foregroundColor: _text,
              minimumSize: const Size(76, 44),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Cancel (Esc)'),
          ),
          const SizedBox(width: 8),
          ElevatedButton.icon(
            onPressed: _isLoading ? null : _saveMenuItem,
            icon: _isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(Colors.white)),
                  )
                : const Icon(Icons.save_rounded, size: 18),
            label: Text(_isEdit ? 'Save Changes (Ctrl+S)' : 'Create Dish (Ctrl+S)'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(124, 44),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              elevation: 0,
            ),
          ),
        ],
      ),
    );
  }

  // ─── STICKY DOCKED FOOTER (Real-time Ledger & Pinned Actions) ───────────────
  Widget _buildStickyDockedFooter() {
    final basePrice = double.tryParse(_priceController.text.trim()) ?? 0.0;
    final grossProfit = basePrice > 0
        ? (basePrice - _liveRecipeCost).clamp(0.0, double.infinity)
        : 0.0;
    final foodCostRatio =
        basePrice > 0 ? (_liveRecipeCost / basePrice) * 100 : 0.0;

    Color marginColor;
    String marginLabel;
    if (foodCostRatio <= 0) {
      marginColor = Colors.grey;
      marginLabel = 'No Recipe Linked';
    } else if (foodCostRatio <= 28) {
      marginColor = Colors.green.shade700;
      marginLabel = 'Optimal Margin';
    } else if (foodCostRatio <= 35) {
      marginColor = Colors.amber.shade800;
      marginLabel = 'Target Margin';
    } else {
      marginColor = Colors.red.shade700;
      marginLabel = 'High Food Cost';
    }

    final all86 = _channelAvailability.values.every((v) => !v);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: BoxDecoration(
        color: _surface,
        border: Border(top: BorderSide(color: _border)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            offset: const Offset(0, -3),
            blurRadius: 8,
          ),
        ],
      ),
      child: Row(
        children: [
          // ── Real-time Financial Ledger ──
          Expanded(
            child: Wrap(
              spacing: 16,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                // In-store Price
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Price: ',
                        style: TextStyle(fontSize: 12, color: _textMuted)),
                    Text('QAR ${basePrice.toStringAsFixed(2)}',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: _text)),
                  ],
                ),
                // Recipe Cost
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Recipe Cost: ',
                        style: TextStyle(fontSize: 12, color: _textMuted)),
                    Text(
                      _liveRecipeCost > 0
                          ? 'QAR ${_liveRecipeCost.toStringAsFixed(2)}'
                          : '--',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: _text),
                    ),
                  ],
                ),
                // Food Cost Margin Pill
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: marginColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: marginColor.withOpacity(0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle, color: marginColor)),
                      const SizedBox(width: 6),
                      Text(
                        foodCostRatio > 0
                            ? '${foodCostRatio.toStringAsFixed(1)}% FC ($marginLabel)'
                            : marginLabel,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: marginColor),
                      ),
                    ],
                  ),
                ),
                // Gross Profit
                if (basePrice > 0 && _liveRecipeCost > 0)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Profit: ',
                          style: TextStyle(fontSize: 12, color: _textMuted)),
                      Text('+QAR ${grossProfit.toStringAsFixed(2)}',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Colors.green.shade700)),
                    ],
                  ),
                // Max Servings / Bottleneck
                if (_cachedMaxServings != null)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: _cachedMaxServings! > 0
                          ? Colors.blue.withOpacity(0.1)
                          : Colors.red.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                          color: _cachedMaxServings! > 0
                              ? Colors.blue.withOpacity(0.3)
                              : Colors.red.withOpacity(0.3)),
                    ),
                    child: Text(
                      '${_cachedMaxServings!} Servings Avail${_cachedBottleneck != null ? " (${_cachedBottleneck!})" : ""}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: _cachedMaxServings! > 0
                            ? Colors.blue.shade800
                            : Colors.red.shade800,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // ── Operational Pinned Actions ──
          // Emergency 2-Step 86 All Toggle
          OutlinedButton.icon(
            onPressed: _handleToggle86All,
            icon: Icon(
              _confirm86Stage > 0
                  ? Icons.warning_amber_rounded
                  : (all86
                      ? Icons.check_circle_outline
                      : Icons.block_flipped),
              size: 16,
              color: _confirm86Stage > 0
                  ? Colors.white
                  : (all86 ? Colors.green : Colors.red),
            ),
            label: Text(
              _confirm86Stage == 1
                  ? 'TAP AGAIN TO CONFIRM 86 ALL'
                  : _confirm86Stage == 2
                      ? 'TAP TO ENABLE ALL'
                      : (all86
                          ? 'Enable All Channels'
                          : '86 All Channels (Alt+8)'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: _confirm86Stage > 0
                    ? Colors.white
                    : (all86 ? Colors.green : Colors.red),
              ),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: _confirm86Stage > 0
                  ? (_confirm86Stage == 1
                      ? Colors.red.shade800
                      : Colors.green.shade800)
                  : Colors.transparent,
              side: BorderSide(
                color: _confirm86Stage > 0
                    ? Colors.transparent
                    : (all86
                        ? Colors.green.shade400
                        : Colors.red.shade400),
                width: 1.5,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              minimumSize: const Size(120, 48),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
          ),
          const SizedBox(width: 10),
          // Push to Aggregators Now
          if (_isEdit) ...[
            FilledButton.tonalIcon(
              onPressed: _isSyncingPrices ? null : _syncPricesNow,
              icon: _isSyncingPrices
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_upload_rounded, size: 16),
              label: const Text('Push Aggregators (Ctrl+P)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              style: FilledButton.styleFrom(
                minimumSize: const Size(130, 48),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(width: 10),
          ],
          // Primary Save Changes
          ElevatedButton.icon(
            onPressed: _isLoading ? null : _saveMenuItem,
            icon: _isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(Colors.white),
                    ),
                  )
                : const Icon(Icons.save_rounded, size: 18),
            label: Text(
                _isEdit
                    ? 'Save Changes (Ctrl+S)'
                    : 'Create Dish (Ctrl+S)',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(140, 48),
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              elevation: 1,
            ),
          ),
        ],
      ),
    );
  }

  // ─── BASIC DETAILS ─────────────────────────────────────────────────────────
  Widget _buildBasicDetailsCard() {
    final userScope = context.watch<UserScopeService>();
    return _card(
      icon: Icons.edit_note_rounded,
      title: 'Basic Details',
      child: Column(
        children: [
          // Name row
          Row(
            children: [
              Expanded(
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(1.0),
                  child: _textField(
                    controller: _nameController,
                    focusNode: _nameFocusNode,
                    nextFocusNode: _nameArFocusNode,
                    label: 'Dish Name *',
                    validator: (v) => v!.isEmpty ? 'Name is required' : null,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(2.0),
                  child: _textField(
                    controller: _nameArController,
                    focusNode: _nameArFocusNode,
                    nextFocusNode: _priceFocusNode,
                    label: 'Dish Name (Arabic)',
                    textDirection: TextDirection.rtl,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Category + Price
          Row(
            children: [
              Expanded(
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(3.0),
                  child: CategoryDropdown(
                    selectedId: _selectedCategoryId,
                    userScope: userScope,
                    onChanged: (id) => setState(() => _selectedCategoryId = id),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(4.0),
                  child: _textField(
                    controller: _priceController,
                    focusNode: _priceFocusNode,
                    nextFocusNode: _prepTimeFocusNode,
                    label: 'Price (QAR) *',
                    prefixText: 'QAR ',
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [UsbNumpadDecimalFormatter()],
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Price is required';
                      final p = double.tryParse(v.trim());
                      if (p == null || !p.isFinite || p < 0) {
                        return 'Enter a valid price >= 0';
                      }
                      return null;
                    },
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Discounted price + Calories
          Row(
            children: [
              Expanded(
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(6.0),
                  child: _textField(
                    controller: _discountedPriceController,
                    focusNode: _discountPriceFocusNode,
                    label: 'Discounted Price',
                    prefixText: 'QAR ',
                    helperText: 'Optional',
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [UsbNumpadDecimalFormatter()],
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return null;
                      final dp = double.tryParse(v.trim());
                      if (dp == null || !dp.isFinite || dp <= 0) {
                        return 'Enter a valid price > 0';
                      }
                      final sp = double.tryParse(_priceController.text.trim());
                      if (sp != null && dp >= sp) {
                        return 'Must be less than selling price';
                      }
                      return null;
                    },
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _textField(
                  controller: _caloriesController,
                  label: 'Calories',
                  suffixText: 'kcal',
                  helperText: 'Optional',
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    final c = int.tryParse(v.trim());
                    if (c == null || c < 0) return 'Must be >= 0';
                    return null;
                  },
                ),
              ),
            ],
          ),
          // Discount expiry date
          if (_discountedPriceController.text.isNotEmpty) ...[
            const SizedBox(height: 12),
            _buildDiscountExpiryRow(),
          ],
          const SizedBox(height: 16),
          // Prep time + Est delivery
          Row(
            children: [
              Expanded(
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(5.0),
                  child: DropdownButtonFormField<int>(
                    focusNode: _prepTimeFocusNode,
                    value: SafeDropdown.value(
                      _preparationTime,
                      SafeDropdown.uniqueItems(
                        _prepTimeOptions.map(
                          (t) => DropdownMenuItem<int>(
                            value: t,
                            child: Text('$t mins'),
                          ),
                        ),
                      ),
                    ),
                    dropdownColor: _surface,
                    style: TextStyle(color: _text),
                    decoration: InputDecoration(
                      labelText: 'Prep Time *',
                      border: const OutlineInputBorder(),
                      filled: true,
                      fillColor: _fieldSurface,
                    ),
                    items: SafeDropdown.uniqueItems(
                      _prepTimeOptions.map(
                        (t) => DropdownMenuItem<int>(
                          value: t,
                          child: Text('$t mins'),
                        ),
                      ),
                    ),
                    onChanged: (v) {
                      if (v != null) setState(() => _preparationTime = v);
                    },
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _textField(
                  controller: _estimatedTimeController,
                  label: 'Est. Delivery Time',
                  suffixText: 'mins',
                  helperText: 'e.g., 25-35',
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _textField(
                  controller: _sortOrderController,
                  label: 'Sort Order',
                  helperText: 'Lower = first',
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    final s = int.tryParse(v.trim());
                    if (s == null || s < 0) return 'Must be >= 0';
                    return null;
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Description
          _textField(
            controller: _descController,
            label: 'Description',
            maxLines: 3,
          ),
          const SizedBox(height: 16),
          _textField(
            controller: _descArController,
            label: 'Description (Arabic)',
            maxLines: 3,
            textDirection: TextDirection.rtl,
          ),
        ],
      ),
    );
  }

  Widget _buildDiscountExpiryRow() {
    final now = TimeUtils.nowQatar();
    final today = DateTime(now.year, now.month, now.day);
    DateTime safeInitial;
    if (_discountExpiryDate != null && !_discountExpiryDate!.isBefore(today)) {
      safeInitial = _discountExpiryDate!;
    } else {
      safeInitial = today.add(const Duration(days: 7));
    }
    if (safeInitial.isBefore(today)) {
      safeInitial = today;
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.event_note, color: Colors.amber),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Discount Expiry Date',
                    style:
                        TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                Text(
                  _discountExpiryDate == null
                      ? 'No expiry set (Always active)'
                      : 'Expires: ${intl.DateFormat('MMM dd, yyyy').format(_discountExpiryDate!)}',
                  style: TextStyle(color: _textMuted, fontSize: 13),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: safeInitial,
                firstDate: today,
                lastDate: today.add(const Duration(days: 365)),
              );
              if (picked != null) {
                setState(() {
                  _discountExpiryDate = picked;
                  _isDirty = true;
                });
                _markDirty();
              }
            },
            icon: const Icon(Icons.calendar_today, size: 16),
            label: Text(_discountExpiryDate == null ? 'Set' : 'Change'),
          ),
          if (_discountExpiryDate != null)
            IconButton(
              icon: const Icon(Icons.clear, size: 16, color: Colors.red),
              onPressed: () {
                setState(() {
                  _discountExpiryDate = null;
                  _isDirty = true;
                });
                _markDirty();
              },
            ),
        ],
      ),
    );
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  VARIANTS
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  Widget _buildVariantsCard() {
    return _card(
      icon: Icons.tune_rounded,
      title: 'Variants & Add-ons',
      trailing: TextButton.icon(
        onPressed: _addVariant,
        icon: const Icon(Icons.add, size: 18),
        label: const Text('Add Variant / Add-on'),
        style: TextButton.styleFrom(foregroundColor: _primary),
      ),
      child: Column(
        children: [
          if (_variants.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: _subtleSurface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _border),
              ),
              child: Center(
                child: Column(
                  children: [
                    Icon(Icons.layers_clear_outlined,
                        size: 32, color: _textMuted),
                    const SizedBox(height: 8),
                    Text(
                      'No variants or add-ons configured for this dish',
                      style: TextStyle(
                          color: _textMuted, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Click "Add Variant / Add-on" above to add customizable options (e.g. Extra Cheese, Double Patty).',
                      style: TextStyle(color: _textMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
            )
          else
            ..._variants.asMap().entries.map((entry) {
              final i = entry.key;
              final v = entry.value;
              final varId = v['id'].toString();
              final nameCtrl = _variantNameControllers.putIfAbsent(
                varId,
                () => TextEditingController(text: v['name'] ?? ''),
              );
              final priceCtrl = _variantPriceControllers.putIfAbsent(
                varId,
                () => TextEditingController(
                  text: (v['variantprice'] as num?)?.toStringAsFixed(2) ?? '0.00',
                ),
              );
              final qtyCtrl = _variantIngredientQtyControllers.putIfAbsent(
                varId,
                () => TextEditingController(
                  text: (v['ingredientQuantity'] as num?)?.toString() ?? '1',
                ),
              );

              final String linkType = v['ingredientId'] != null &&
                      v['ingredientId'].toString().isNotEmpty
                  ? 'ingredient'
                  : (v['recipeId'] != null &&
                          v['recipeId'].toString().isNotEmpty
                      ? 'recipe'
                      : 'none');

              return Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.layers_outlined, size: 20, color: _primary),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: nameCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Variant / Add-on Name (e.g. Extra Cheese)',
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                            ),
                            onChanged: (val) {
                              _variants[i]['name'] = val;
                              _isDirty = true;
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: priceCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Extra Price',
                              border: OutlineInputBorder(),
                              prefixText: 'QAR ',
                              contentPadding: EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                            ),
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            inputFormatters: [
                              FilteringTextInputFormatter.allow(
                                  RegExp(r'[0-9.]')),
                            ],
                            onChanged: (val) {
                              final parsed = double.tryParse(val) ?? 0.0;
                              _variants[i]['variantprice'] =
                                  parsed >= 0 ? parsed : 0.0;
                              _isDirty = true;
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_pendingDeleteVariantIndex == i)
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.red.shade800,
                              foregroundColor: Colors.white,
                              minimumSize: const Size(110, 48),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 8),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8)),
                            ),
                            icon: const Icon(Icons.warning_amber_rounded,
                                size: 16),
                            label: const Text('Confirm?',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold)),
                            onPressed: () => _initiateVariantDelete(i),
                          )
                        else
                          IconButton(
                            icon: const Icon(Icons.delete_outline,
                                color: Colors.red, size: 22),
                            onPressed: () => _initiateVariantDelete(i),
                            tooltip: 'Remove Variant (2-Step)',
                            constraints: const BoxConstraints(
                                minWidth: 48, minHeight: 48),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // Linkage Type & Settings
                    Row(
                      children: [
                        const Text(
                          'Stock Link:',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 12),
                        ChoiceChip(
                          label: const Text('None'),
                          selected: linkType == 'none',
                          onSelected: (selected) {
                            if (selected) {
                              setState(() {
                                v.remove('recipeId');
                                v.remove('ingredientId');
                                v.remove('ingredientQuantity');
                                v.remove('ingredientUnit');
                                _isDirty = true;
                              });
                            }
                          },
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Raw Ingredient'),
                          selected: linkType == 'ingredient',
                          onSelected: (selected) {
                            if (selected) {
                              setState(() {
                                v.remove('recipeId');
                                if (_allIngredients.isNotEmpty) {
                                  v['ingredientId'] = _allIngredients.first.id;
                                  v['ingredientUnit'] =
                                      _allIngredients.first.unit;
                                  v['ingredientQuantity'] = 1.0;
                                }
                                _isDirty = true;
                              });
                            }
                          },
                        ),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          label: const Text('Sub-Recipe'),
                          selected: linkType == 'recipe',
                          onSelected: (selected) {
                            if (selected) {
                              setState(() {
                                v.remove('ingredientId');
                                v.remove('ingredientQuantity');
                                v.remove('ingredientUnit');
                                if (_allRecipes.isNotEmpty) {
                                  v['recipeId'] =
                                      _allRecipes.first['id']?.toString();
                                }
                                _isDirty = true;
                              });
                            }
                          },
                        ),
                      ],
                    ),
                    if (linkType == 'ingredient' && _allIngredients.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: DropdownButtonFormField<String>(
                              value: _allIngredients.any((ing) =>
                                      ing.id == v['ingredientId']?.toString())
                                  ? v['ingredientId']?.toString()
                                  : null,
                              hint: v['ingredientId'] != null &&
                                      !_allIngredients.any((ing) =>
                                          ing.id == v['ingredientId']?.toString())
                                  ? const Text('Unavailable ingredient')
                                  : null,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Select Raw Ingredient',
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                prefixIcon: Icon(Icons.egg_alt_outlined, size: 18),
                              ),
                              items: _allIngredients.map((ing) {
                                return DropdownMenuItem<String>(
                                  value: ing.id,
                                  child: Text(
                                    '${ing.name} (${ing.unit})',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                );
                              }).toList(),
                              onChanged: (selectedId) {
                                if (selectedId == null) return;
                                final found = _allIngredients
                                    .where((item) => item.id == selectedId)
                                    .firstOrNull;
                                setState(() {
                                  v['ingredientId'] = selectedId;
                                  if (found != null) {
                                    v['ingredientUnit'] = found.unit;
                                  }
                                  _isDirty = true;
                                });
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: qtyCtrl,
                              decoration: InputDecoration(
                                labelText: 'Qty per add-on',
                                suffixText: v['ingredientUnit']?.toString() ??
                                    'unit',
                                border: const OutlineInputBorder(),
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                              ),
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              onChanged: (val) {
                                final trimmed = val.trim();
                                if (trimmed.isEmpty) {
                                  v['ingredientQuantity'] = null;
                                  _isDirty = true;
                                  return;
                                }
                                final parsed = double.tryParse(trimmed);
                                if (parsed != null && parsed > 0) {
                                  v['ingredientQuantity'] = parsed;
                                  _isDirty = true;
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (linkType == 'recipe' && _allRecipes.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String?>(
                        value: _allRecipes.any((r) =>
                                r['id']?.toString() == v['recipeId']?.toString())
                            ? v['recipeId']?.toString()
                            : null,
                        hint: v['recipeId'] != null &&
                                !_allRecipes.any((r) =>
                                    r['id']?.toString() ==
                                    v['recipeId']?.toString())
                            ? const Text('Unavailable recipe')
                            : null,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Linked Sub-Recipe / Kitchen Prep',
                          border: OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(
                              horizontal: 12, vertical: 10),
                          prefixIcon:
                              Icon(Icons.restaurant_menu_outlined, size: 18),
                        ),
                        items: _allRecipes.map((r) {
                          final rId = r['id']?.toString() ?? '';
                          final rName = r['name']?.toString() ?? 'Recipe';
                          return DropdownMenuItem<String?>(
                            value: rId,
                            child: Text(rName, overflow: TextOverflow.ellipsis),
                          );
                        }).toList(),
                        onChanged: (selectedId) {
                          setState(() {
                            v['recipeId'] = selectedId;
                            _isDirty = true;
                          });
                        },
                      ),
                    ],
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  TAGS & ATTRIBUTES
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  Widget _buildTagsCard() {
    return _card(
      icon: Icons.local_offer_rounded,
      title: 'Tags & Attributes',
      child: Column(
        children: [
          // Veg / Non-veg toggle
          _vegToggle(),
          const Divider(height: 24),
          _toggleRow('Healthy', _isHealthy, Icons.fitness_center, (val) {
            setState(() {
              _isHealthy = val;
              _tags['Healthy'] = val;
              _isDirty = true;
            });
            _markDirty();
          }),
          _toggleRow('Spicy', _isSpicy, Icons.local_fire_department, (val) {
            setState(() {
              _isSpicy = val;
              _tags['Spicy'] = val;
              _isDirty = true;
            });
            _markDirty();
          }),
          _toggleRow('Popular', _isPopular, Icons.star, (val) {
            setState(() {
              _isPopular = val;
              _isDirty = true;
            });
            _markDirty();
          }),
        ],
      ),
    );
  }

  Widget _vegToggle() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: _isVeg
            ? Colors.green.withValues(alpha: 0.08)
            : Colors.red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _isVeg ? Colors.green : Colors.red),
      ),
      child: SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Row(
          children: [
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                border: Border.all(
                  color: _isVeg ? Colors.green : Colors.red,
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Center(
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: _isVeg ? Colors.green : Colors.red,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              _isVeg ? 'Vegetarian' : 'Non-Vegetarian',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: _isVeg ? Colors.green[700] : Colors.red[700],
              ),
            ),
          ],
        ),
        value: _isVeg,
        onChanged: (val) {
          setState(() {
            _isVeg = val;
            _tags['Vegetarian'] = val;
            _isDirty = true;
          });
          _markDirty();
        },
        activeColor: _primary,
        inactiveTrackColor: Colors.red.withValues(alpha: 0.3),
      ),
    );
  }

  Widget _toggleRow(
      String title, bool value, IconData icon, ValueChanged<bool> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        secondary: Icon(icon, color: _primary, size: 22),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
        value: value,
        onChanged: onChanged,
        activeColor: _primary,
      ),
    );
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  GALLERY (right column)
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  Widget _buildGalleryCard() {
    final hasImage = _imageUrlController.text.isNotEmpty;

    return _card(
      icon: Icons.image_rounded,
      title: 'Dish Image',
      child: Column(
        children: [
          Container(
            height: 180,
            width: double.infinity,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: _subtleSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _border,
                style: hasImage ? BorderStyle.solid : BorderStyle.none,
              ),
            ),
            child: hasImage
                ? AppCachedImage(
                    imageUrl: _imageUrlController.text,
                    fit: BoxFit.cover,
                    fallbackIcon: Icons.broken_image_outlined,
                    fallbackColor: _textMuted,
                    backgroundColor: _subtleSurface,
                    fallbackIconSize: 34,
                  )
                : Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add_photo_alternate_outlined,
                            size: 36, color: _textMuted),
                        const SizedBox(height: 8),
                        Text('No image', style: TextStyle(color: _textMuted)),
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _imageUrlController,
                  decoration: const InputDecoration(
                    labelText: 'Image URL',
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                  style: const TextStyle(fontSize: 13),
                  onChanged: _handleImageUrlChanged,
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: _isLoading ? null : _uploadMenuImage,
                icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                label: const Text('Upload'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _primary,
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  AVAILABILITY (right column)
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  Widget _buildAvailabilityCard(String branchContext) {
    final effectiveOut = _effectiveOutOfStock;
    final effectiveAutoOut = _effectiveAutoOutOfStock;
    final outColor = effectiveAutoOut ? Colors.red : Colors.orange;
    final outSubtitle = effectiveAutoOut && _isOutOfStock
        ? 'Manual override is on, and ingredients are also out for $branchContext'
        : effectiveAutoOut
            ? (_autoOutOfStockReason?.isNotEmpty == true
                ? 'Auto: $_autoOutOfStockReason'
                : 'Auto: ingredient stock is blocking this dish')
            : _isOutOfStock
                ? 'Manually hidden from $branchContext'
                : 'Item is available';

    return _card(
      icon: Icons.storefront_rounded,
      title: 'Availability & Channels',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _toggleRow(
              'Available for Order (Master)', _isAvailable, Icons.check_circle_outline,
              (val) {
            setState(() {
              _isAvailable = val;
              if (!val) {
                _channelAvailability.updateAll((key, value) => false);
              } else {
                _channelAvailability.updateAll((key, value) => true);
              }
              _isDirty = true;
            });
            _markDirty();
          }),
          const Divider(height: 16),
          // Out of stock toggle
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: effectiveOut
                  ? outColor.withValues(alpha: _isDark ? 0.16 : 0.08)
                  : _subtleSurface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: effectiveOut ? outColor : _border),
            ),
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Row(
                children: [
                  Icon(Icons.inventory_2,
                      color: effectiveOut ? outColor : _textMuted, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Out of Stock',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: effectiveOut ? outColor : _text,
                          ),
                        ),
                        Text(
                          outSubtitle,
                          style: TextStyle(
                            fontSize: 12,
                            color: effectiveOut ? outColor : _textMuted,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              value: effectiveOut,
              onChanged: (val) {
                if (!val && effectiveAutoOut) {
                  final hadManualOverride = _isOutOfStock;
                  setState(() {
                    _isOutOfStock = false;
                    _isDirty = true;
                  });
                  _markDirty();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        hadManualOverride
                            ? 'Manual override removed. This dish will stay out of stock until ingredients are restocked.'
                            : 'This dish is controlled by ingredient stock. Restock the ingredient to make it available.',
                      ),
                    ),
                  );
                  return;
                }
                setState(() {
                  _isOutOfStock = val;
                  _isDirty = true;
                });
                _markDirty();
              },
              activeColor: _primary,
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          const SizedBox(height: 12),

          // Channel specific section
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Text(
                    'Channel Availability (86 Control)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: _textMuted,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: _primary.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '${_channelAvailability.values.where((v) => v).length} of 5 Active',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: _primary,
                      ),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  // Fast 2-step 86 All Toggle Pill
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: const Size(100, 36),
                      backgroundColor: _confirm86Stage > 0
                          ? (_confirm86Stage == 1
                              ? Colors.red.shade800
                              : Colors.green.shade800)
                          : Colors.transparent,
                      side: BorderSide(
                        color: _confirm86Stage > 0
                            ? Colors.transparent
                            : Colors.orange.shade400,
                      ),
                    ),
                    icon: Icon(
                      _confirm86Stage > 0
                          ? Icons.warning_amber_rounded
                          : Icons.power_settings_new_rounded,
                      size: 14,
                      color: _confirm86Stage > 0 ? Colors.white : Colors.orange.shade800,
                    ),
                    label: Text(
                      _confirm86Stage == 1
                          ? 'CONFIRM 86 ALL?'
                          : _confirm86Stage == 2
                              ? 'CONFIRM ENABLE ALL?'
                              : '86 All Channels',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _confirm86Stage > 0 ? Colors.white : Colors.orange.shade900,
                      ),
                    ),
                    onPressed: _handleToggle86All,
                  ),
                  if (_isEdit)
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: const Size(90, 36),
                      ),
                      icon: _isLiveSyncingChannels
                          ? const SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync_rounded, size: 14),
                      label: const Text('Live Sync 86',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      onPressed: _isLiveSyncingChannels ? null : _sync86Now,
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),

          _buildChannelSwitch('pos', 'In-Store POS', Icons.point_of_sale_rounded, Colors.blue, 'In-Store / Dine-in'),
          _buildChannelSwitch('web', 'Web & Mobile App', Icons.language_rounded, Colors.teal, 'Direct (0% Commission)'),
          _buildChannelSwitch('talabat', 'Talabat', Icons.delivery_dining_rounded, Colors.orange, 'Delivery Hero Partner API'),
          _buildChannelSwitch('keeta', 'Keeta', Icons.shopping_bag_outlined, Colors.amber.shade800, 'Keeta Open API v1'),
          _buildChannelSwitch('snoonu', 'Snoonu', Icons.storefront_rounded, Colors.red, 'S-Cloud / Webhooks'),
        ],
      ),
    );
  }

  Widget _buildChannelSwitch(String channelKey, String label, IconData icon, Color color, String subtitle) {
    final isEnabled = _channelAvailability[channelKey] ?? true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Material(
        color: isEnabled ? color.withOpacity(0.04) : _subtleSurface,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            setState(() {
              _channelAvailability[channelKey] = !isEnabled;
              _isDirty = true;
            });
            _markDirty();
          },
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isEnabled ? color.withOpacity(0.3) : _border,
                width: 1.5,
              ),
            ),
            child: Row(
              children: [
                Icon(icon, size: 20, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: isEnabled ? FontWeight.bold : FontWeight.w500,
                          color: isEnabled ? _text : _textMuted,
                        ),
                      ),
                      Text(
                        subtitle,
                        style: TextStyle(fontSize: 11, color: _textMuted),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    color: isEnabled
                        ? Colors.green.withOpacity(0.14)
                        : Colors.red.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: isEnabled ? Colors.green.shade400 : Colors.red.shade400,
                    ),
                  ),
                  child: Text(
                    isEnabled ? 'ACTIVE' : 'SOLD OUT (86)',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: isEnabled ? Colors.green.shade700 : Colors.red.shade700,
                    ),
                  ),
                ),
                Switch.adaptive(
                  value: isEnabled,
                  activeColor: color,
                  onChanged: (val) {
                    setState(() {
                      _channelAvailability[channelKey] = val;
                      _isDirty = true;
                    });
                    _markDirty();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _sync86Now() async {
    if (widget.doc == null) return;
    setState(() => _isLiveSyncingChannels = true);
    final userScope = context.read<UserScopeService>();
    final filter = context.read<BranchFilterService>();

    final List<String> targetBranches = userScope.isSuperAdmin
        ? (_selectedBranchIds.isNotEmpty
            ? _selectedBranchIds
            : [filter.effectiveSelectedBranchId(userScope.branchIds) ?? ''])
        : _selectedBranchIds.where((b) => userScope.branchIds.contains(b)).toList();

    if (targetBranches.isEmpty) {
      final fallbackBranch = filter.effectiveSelectedBranchId(userScope.branchIds) ??
          (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : '');
      if (fallbackBranch.isNotEmpty) targetBranches.add(fallbackBranch);
    }

    try {
      final List<dynamic> allResults = [];
      for (final branchId in targetBranches) {
        if (branchId.isEmpty) continue;
        final res = await _aggregatorControlsService.syncMenuItemToAggregators(
          itemId: widget.doc!.id,
          branchId: branchId,
          channelAvailability: _channelAvailability,
        );
        if (res['results'] is List) {
          allResults.addAll(res['results'] as List);
        }
      }
      if (!mounted) return;
      _showSyncResultsDialog(
        title: 'Channel Availability (86) Sync Results',
        results: allResults,
        branchCount: targetBranches.length,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: const Text('Sync failed. Please try again.'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _isLiveSyncingChannels = false);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────────
  //  AGGREGATOR & OMNICHANNEL PRICING CARD
  // ─────────────────────────────────────────────────────────────────────────────
  Widget _buildAggregatorPricingCard() {
    final basePrice = double.tryParse(_priceController.text.trim()) ?? 0.0;

    return _card(
      icon: Icons.price_change_outlined,
      title: 'Aggregator & Channel Pricing',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Set platform-specific menu prices. (Leave 0 or empty to inherit base price)',
                  style: TextStyle(fontSize: 12, color: _textMuted),
                ),
              ),
              if (_isEdit)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: _primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  icon: _isSyncingPrices
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.cloud_upload_rounded, size: 16),
                  label: const Text('Push to Aggregators Now', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  onPressed: _isSyncingPrices ? null : _syncPricesNow,
                ),
            ],
          ),
          const SizedBox(height: 12),

          // Base Price Reference Banner
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: _primary.withOpacity(0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _primary.withOpacity(0.2)),
            ),
            child: Row(
              children: [
                Icon(Icons.storefront_rounded, size: 16, color: _primary),
                const SizedBox(width: 8),
                Text(
                  'Base In-Store / Dine-in Price: ',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: _text),
                ),
                Text(
                  'QAR ${basePrice.toStringAsFixed(2)}',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: _primary),
                ),
                const Spacer(),
                Flexible(
                  child: Text(
                    'Aggregator markups calculated against base price',
                    style: TextStyle(fontSize: 11, color: _textMuted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Quick Markup Toolbar (48px Touch Standard)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _subtleSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.calculate_outlined, size: 18, color: _primary),
                    const SizedBox(width: 8),
                    Text(
                      'Quick Markup Presets (Apply to Delivery Aggregators)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _text,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _buildPresetChip('+10%', 10.0),
                    _buildPresetChip('+15%', 15.0),
                    _buildPresetChip('+20%', 20.0),
                    _buildPresetChip('+25%', 25.0),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(110, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      icon: const Icon(Icons.exposure_zero_rounded, size: 16),
                      label: const Text('Round .50', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                      onPressed: () {
                        final base = double.tryParse(_priceController.text.trim()) ?? 0.0;
                        if (base <= 0) return;
                        setState(() {
                          _roundControllerToHalf(_talabatPriceController);
                          _roundControllerToHalf(_keetaPriceController);
                          _roundControllerToHalf(_snoonuPriceController);
                          _isDirty = true;
                        });
                        _markDirty();
                      },
                    ),
                    SizedBox(
                      width: 90,
                      height: 48,
                      child: TextField(
                        controller: _aggregatorMarkupPercentController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                        decoration: const InputDecoration(
                          hintText: 'Custom %',
                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(110, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: () {
                        final pct = double.tryParse(
                            _aggregatorMarkupPercentController.text.replaceAll('%', '').trim());
                        if (pct != null && pct > 0) {
                          _applyPresetMarkup(pct);
                        }
                      },
                      child: const Text('Apply Custom', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(7.0),
                      child: _textField(
                        controller: _talabatPriceController,
                        focusNode: _talabatPriceFocusNode,
                        nextFocusNode: _keetaPriceFocusNode,
                        label: 'Talabat Price (QAR)',
                        prefixText: 'QAR ',
                        helperText: 'Talabat Delivery Hero menu price',
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [UsbNumpadDecimalFormatter()],
                      ),
                    ),
                    _buildMarkupBadge(_talabatPriceController),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(8.0),
                      child: _textField(
                        controller: _keetaPriceController,
                        focusNode: _keetaPriceFocusNode,
                        nextFocusNode: _snoonuPriceFocusNode,
                        label: 'Keeta Price (QAR)',
                        prefixText: 'QAR ',
                        helperText: 'Keeta Open API merchant price',
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [UsbNumpadDecimalFormatter()],
                      ),
                    ),
                    _buildMarkupBadge(_keetaPriceController),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(9.0),
                      child: _textField(
                        controller: _snoonuPriceController,
                        focusNode: _snoonuPriceFocusNode,
                        nextFocusNode: _webPriceFocusNode,
                        label: 'Snoonu Price (QAR)',
                        prefixText: 'QAR ',
                        helperText: 'Snoonu S-Cloud catalog price',
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [UsbNumpadDecimalFormatter()],
                      ),
                    ),
                    _buildMarkupBadge(_snoonuPriceController),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(10.0),
                      child: _textField(
                        controller: _webPriceController,
                        focusNode: _webPriceFocusNode,
                        nextFocusNode: _posPriceFocusNode,
                        label: 'Direct Web / App Price (QAR)',
                        prefixText: 'QAR ',
                        helperText: 'Direct customer ordering price (0% commission)',
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [UsbNumpadDecimalFormatter()],
                      ),
                    ),
                    _buildMarkupBadge(_webPriceController),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(11.0),
                      child: _textField(
                        controller: _posPriceController,
                        focusNode: _posPriceFocusNode,
                        label: 'POS Price Override (QAR)',
                        prefixText: 'QAR ',
                        helperText: 'Optional special in-store price override',
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [UsbNumpadDecimalFormatter()],
                      ),
                    ),
                    _buildMarkupBadge(_posPriceController),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPresetChip(String label, double percent) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48, minWidth: 64),
      child: ActionChip(
        label: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
        backgroundColor: _surface,
        side: BorderSide(color: _primary.withOpacity(0.4), width: 1.5),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        onPressed: () => _applyPresetMarkup(percent),
      ),
    );
  }

  void _applyPresetMarkup(double percent) {
    final base = double.tryParse(_priceController.text.trim()) ?? 0.0;
    if (base <= 0) return;
    final markedUp = (base * (1 + (percent / 100))).toStringAsFixed(2);
    setState(() {
      _talabatPriceController.text = markedUp;
      _keetaPriceController.text = markedUp;
      _snoonuPriceController.text = markedUp;
      _isDirty = true;
    });
    _markDirty();
  }

  void _roundControllerToHalf(TextEditingController controller) {
    final val = double.tryParse(controller.text.trim());
    if (val != null && val > 0) {
      final rounded = ((val * 2).round() / 2).toStringAsFixed(2);
      controller.text = rounded;
    }
  }

  Widget _buildMarkupBadge(TextEditingController controller) {
    final basePrice = double.tryParse(_priceController.text.trim()) ?? 0.0;
    final channelPrice = double.tryParse(controller.text.trim());

    if (channelPrice == null || channelPrice <= 0) {
      return Padding(
        padding: const EdgeInsets.only(top: 4, left: 4),
        child: Text(
          basePrice > 0 ? 'Uses base price (QAR ${basePrice.toStringAsFixed(2)})' : 'Enter price override',
          style: TextStyle(fontSize: 11, color: _textMuted),
        ),
      );
    }

    if (basePrice <= 0) {
      return Padding(
        padding: const EdgeInsets.only(top: 4, left: 4),
        child: Text(
          'QAR ${channelPrice.toStringAsFixed(2)}',
          style: TextStyle(fontSize: 11, color: _textMuted),
        ),
      );
    }

    final diff = channelPrice - basePrice;
    final pct = (diff / basePrice) * 100;

    if (diff.abs() < 0.01) {
      return Padding(
        padding: const EdgeInsets.only(top: 4, left: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.check_circle_outline, size: 12, color: Colors.blue),
            const SizedBox(width: 4),
            Text('Matches base price', style: TextStyle(fontSize: 11, color: Colors.blue.shade700)),
          ],
        ),
      );
    }

    final isHigher = diff > 0;
    final color = isHigher ? Colors.green.shade700 : Colors.orange.shade800;
    final sign = isHigher ? '+' : '';

    return Padding(
      padding: const EdgeInsets.only(top: 4, left: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(isHigher ? Icons.trending_up_rounded : Icons.trending_down_rounded, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            '$sign${pct.toStringAsFixed(1)}% ($sign${CurrencyFormatter.format(diff)} vs base)',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }

  Future<void> _syncPricesNow() async {
    if (widget.doc == null) {
      _showError('Please save the dish before pushing prices to aggregators.');
      return;
    }
    setState(() => _isSyncingPrices = true);
    final userScope = context.read<UserScopeService>();
    final filter = context.read<BranchFilterService>();
    final effBranch = filter.effectiveSelectedBranchId(userScope.branchIds) ??
        (_selectedBranchIds.isNotEmpty
            ? _selectedBranchIds.first
            : (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : ''));

    final Map<String, dynamic> pricesMap = {};
    final tP = double.tryParse(_talabatPriceController.text.trim());
    if (tP != null && tP > 0) pricesMap['talabat'] = tP;
    final kP = double.tryParse(_keetaPriceController.text.trim());
    if (kP != null && kP > 0) pricesMap['keeta'] = kP;
    final sP = double.tryParse(_snoonuPriceController.text.trim());
    if (sP != null && sP > 0) pricesMap['snoonu'] = sP;
    final wP = double.tryParse(_webPriceController.text.trim());
    if (wP != null && wP > 0) pricesMap['web'] = wP;
    final pP = double.tryParse(_posPriceController.text.trim());
    if (pP != null && pP > 0) pricesMap['pos'] = pP;

    try {
      final res = await _aggregatorControlsService.syncMenuItemToAggregators(
        itemId: widget.doc!.id,
        branchId: effBranch,
        channelPrices: pricesMap,
        channelAvailability: _channelAvailability,
      );

      if (!mounted) return;
      _showSyncResultsDialog(
        title: 'Price & Availability Push Results',
        results: res['results'] as List<dynamic>? ?? [],
      );
    } catch (e) {
      if (!mounted) return;
      _showError('Push to aggregators failed: $e');
    } finally {
      if (mounted) setState(() => _isSyncingPrices = false);
    }
  }

  void _showSyncResultsDialog({
    required String title,
    required List<dynamic> results,
    int? branchCount,
  }) {
    showDialog(
      context: context,
      builder: (ctx) {
        return Shortcuts(
          shortcuts: {
            LogicalKeySet(LogicalKeyboardKey.escape): const CancelOrPopIntent(),
          },
          child: Actions(
            actions: {
              CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
                onInvoke: (_) => Navigator.of(ctx).pop(),
              ),
            },
            child: AlertDialog(
              backgroundColor: _surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: _border),
              ),
              title: Row(
                children: [
                  Icon(Icons.cloud_done_rounded, color: _primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: _text,
                      ),
                    ),
                  ),
                ],
              ),
              content: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 480,
                  maxHeight: (MediaQuery.sizeOf(ctx).height * 0.6).clamp(240.0, 420.0),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Real-time omnichannel synchronization status across connected platforms:',
                        style: TextStyle(fontSize: 12, color: _textMuted),
                      ),
                      const SizedBox(height: 12),
                      if (results.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.green.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.check_circle_outline, color: Colors.green, size: 20),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Updated locally and in database. Connect aggregator API keys in Settings to push live.',
                                  style: TextStyle(fontSize: 12, color: Colors.green),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        ...results.map((r) {
                          final map = r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
                          final agg = (map['aggregator'] ?? 'Aggregator').toString().toUpperCase();
                          final isSuccess = map['success'] == true;
                          final isConfigured = map['configured'] != false;
                          final isManual = map['manualActionRequired'] == true;
                          final msg = (map['message'] ?? map['error'] ?? (isSuccess ? 'Successfully synchronized' : 'Sync error')).toString();

                          Color statusColor;
                          IconData statusIcon;
                          if (!isConfigured) {
                            statusColor = Colors.grey;
                            statusIcon = Icons.info_outline;
                          } else if (isManual) {
                            statusColor = Colors.amber.shade700;
                            statusIcon = Icons.announcement_outlined;
                          } else if (isSuccess) {
                            statusColor = Colors.green;
                            statusIcon = Icons.check_circle_rounded;
                          } else {
                            statusColor = Colors.red;
                            statusIcon = Icons.error_outline_rounded;
                          }

                          return Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: statusColor.withOpacity(0.08),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: statusColor.withOpacity(0.3)),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(statusIcon, color: statusColor, size: 20),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            agg,
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 13,
                                              color: statusColor,
                                            ),
                                          ),
                                          const Spacer(),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: statusColor.withOpacity(0.2),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              !isConfigured
                                                  ? 'NOT SETUP'
                                                  : (isManual
                                                      ? 'MANUAL / S-CLOUD'
                                                      : (isSuccess
                                                          ? 'SYNCED'
                                                          : (map['retryable'] == true || map['statusCode'] == 429
                                                              ? 'QUEUED RETRY'
                                                              : 'FAILED'))),
                                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: statusColor),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        msg,
                                        style: TextStyle(fontSize: 12, color: _text),
                                      ),
                                      if (!isSuccess && isConfigured) ...[
                                        const SizedBox(height: 6),
                                        Row(
                                          children: [
                                            OutlinedButton.icon(
                                              icon: const Icon(Icons.refresh_rounded, size: 14),
                                              label: const Text('Retry Channel', style: TextStyle(fontSize: 11)),
                                              style: OutlinedButton.styleFrom(
                                                visualDensity: VisualDensity.compact,
                                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                                foregroundColor: Colors.red.shade700,
                                                side: BorderSide(color: Colors.red.shade300),
                                              ),
                                              onPressed: () {
                                                Navigator.of(ctx).pop();
                                                _syncPricesNow();
                                              },
                                            ),
                                          ],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: _subtleSurface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: _border),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.point_of_sale_rounded, color: Colors.blue, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'POS & Web Apps: Updated live in database and instantly active.',
                                style: TextStyle(fontSize: 11, color: _textMuted),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(100, 48),
                    backgroundColor: _primary,
                  ),
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }


  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  BRANCH ASSIGNMENT (right column, super admin only)
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  Widget _buildBranchAssignmentCard() {
    final filterService = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final allowedBranches = userScope.isSuperAdmin
        ? (filterService.branchNames.isNotEmpty
            ? filterService.branchNames.keys.toList()
            : userScope.branchIds)
        : userScope.branchIds;

    return _card(
      icon: Icons.business_rounded,
      title: 'Branch Assignment',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('${_selectedBranchIds.length} branch(es) selected',
                  style:
                      TextStyle(color: _primary, fontWeight: FontWeight.w600)),
              Row(
                children: [
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _selectedBranchIds = List<String>.from(allowedBranches);
                        _isDirty = true;
                        _recalcLiveRecipeCost();
                      });
                      _markDirty();
                    },
                    child: const Text('All', style: TextStyle(fontSize: 12)),
                  ),
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _selectedBranchIds.clear();
                        _isDirty = true;
                        _recalcLiveRecipeCost();
                      });
                      _markDirty();
                    },
                    child: const Text('Clear', style: TextStyle(fontSize: 12, color: Colors.red)),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: _showMultiSelect,
            icon: const Icon(Icons.business_outlined, size: 18),
            label: const Text('Choose Branches'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(double.infinity, 44),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
          ),
          if (_selectedBranchIds.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _selectedBranchIds.map((bid) {
                final name = filterService.getBranchName(bid);
                final label = name.isNotEmpty ? name : bid;
                return InputChip(
                  label: Text(
                    label,
                    style: TextStyle(
                      color: _isDark ? Colors.white : _primary,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  backgroundColor: _primary.withValues(alpha: 0.14),
                  deleteIconColor: _primary,
                  onDeleted: () {
                    setState(() {
                      _selectedBranchIds.remove(bid);
                      _isDirty = true;
                      _recalcLiveRecipeCost();
                    });
                    _markDirty();
                  },
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: _primary.withValues(alpha: 0.3)),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  EDIT HISTORY (left column, bottom)
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  Widget _buildEditHistoryCard() {
    return _card(
      icon: Icons.history_rounded,
      title: 'Edit History',
      child: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('menu_items')
            .doc(widget.doc!.id)
            .collection('edit_history')
            .orderBy('editedAt', descending: true)
            .limit(20)
            .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
            return Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: _subtleSurface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _border),
              ),
              child: Center(
                child: Text('No edit history yet',
                    style: TextStyle(color: _textMuted)),
              ),
            );
          }

          final docs = snapshot.data!.docs;
          return Column(
            children: docs.map((doc) {
              final data = doc.data() as Map<String, dynamic>;
              final editedBy = data['editedBy'] ?? 'Unknown';
              final changedFields =
                  List<String>.from(data['changedFields'] ?? []);
              final editedAt = data['editedAt'] as Timestamp?;
              final timeStr = editedAt != null
                  ? timeago.format(editedAt.toDate())
                  : 'just now';
              final dateStr = editedAt != null
                  ? intl.DateFormat('MMM dd, yyyy Â· hh:mm a')
                      .format(editedAt.toDate())
                  : '';

              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _subtleSurface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _border),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: _primary.withOpacity(0.16),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.edit,
                          size: 14, color: _isDark ? Colors.white : _primary),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          RichText(
                            text: TextSpan(
                              style: TextStyle(fontSize: 13, color: _text),
                              children: [
                                TextSpan(
                                  text: editedBy,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold),
                                ),
                                const TextSpan(text: ' changed '),
                                TextSpan(
                                  text: changedFields.join(', '),
                                  style: TextStyle(
                                      fontStyle: FontStyle.italic,
                                      color: _isDark ? Colors.white : _primary),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Text(timeStr,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: _textMuted,
                                      fontWeight: FontWeight.w500)),
                              if (dateStr.isNotEmpty) ...[
                                Text(' Â· ',
                                    style: TextStyle(color: _textMuted)),
                                Text(dateStr,
                                    style: TextStyle(
                                        fontSize: 11, color: _textMuted)),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          );
        },
      ),
    );
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  SHARED COMPONENTS
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  Widget _card({
    required IconData icon,
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: _primary, size: 22),
              const SizedBox(width: 10),
              Text(title,
                  style: TextStyle(
                      fontSize: 16, fontWeight: FontWeight.bold, color: _text)),
              if (trailing != null) ...[const Spacer(), trailing],
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _textField({
    required TextEditingController controller,
    required String label,
    String? prefixText,
    String? suffixText,
    String? helperText,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    TextDirection? textDirection,
    int maxLines = 1,
    String? Function(String?)? validator,
    ValueChanged<String>? onChanged,
    FocusNode? focusNode,
    FocusNode? nextFocusNode,
    TextInputAction? textInputAction,
    bool autofocus = false,
  }) {
    return TextFormField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      maxLines: maxLines,
      textDirection: textDirection,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      validator: validator,
      onChanged: onChanged,
      textInputAction: textInputAction ??
          (nextFocusNode != null ? TextInputAction.next : null),
      onFieldSubmitted: nextFocusNode != null
          ? (_) => nextFocusNode.requestFocus()
          : null,
      decoration: InputDecoration(
        labelText: label,
        prefixText: prefixText,
        suffixText: suffixText,
        helperText: helperText,
        border: const OutlineInputBorder(),
        filled: true,
        fillColor: _fieldSurface,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
    );
  }

  // â”€â”€ HTML Dark Recipe Theme Colors (Adapted to App Theme) â”€â”€
  Color get _rPrimary => _primary;
  Color get _rTextMain => _text;
  Color get _rSurface =>
      _isDark ? _theme.colorScheme.surface : const Color(0xFFFAFAFA);
  Color get _rBorder => _border;
  Color get _rTextSubtle => _textMuted;

  Widget _buildRecipeLinkCard() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Recipe & Ingredients',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _loadingRecipes ? null : _showRecipePickerDialog,
                    icon: const Icon(Icons.link, size: 16),
                    label: const Text('Link Existing'),
                  ),
                  if (_linkedRecipeId != null) ...[
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: () async {
                        final confirm = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => Shortcuts(
                            shortcuts: {
                              LogicalKeySet(LogicalKeyboardKey.escape):
                                  const CancelOrPopIntent(),
                            },
                            child: Actions(
                              actions: {
                                CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
                                  onInvoke: (_) => Navigator.of(ctx).pop(false),
                                ),
                              },
                              child: AlertDialog(
                                title: const Text('Unlink Recipe?'),
                                content: const Text(
                                  'Are you sure you want to unlink this recipe? This will remove all recipe ingredients and steps from this dish.',
                                ),
                                actions: [
                                  TextButton(
                                    style: TextButton.styleFrom(
                                        minimumSize: const Size(100, 48)),
                                    onPressed: () => Navigator.pop(ctx, false),
                                    child: const Text('Cancel'),
                                  ),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(
                                      minimumSize: const Size(110, 48),
                                      backgroundColor: Colors.red,
                                    ),
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: const Text('Unlink',
                                        style: TextStyle(color: Colors.white)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                        if (confirm != true || !mounted) return;

                        setState(() {
                          _linkedRecipeId = null;
                          _linkedRecipeName = null;
                          _foodCostPct = 0.0;
                          _linkedAllergens = [];
                          _ingredientLines = [];
                          for (var c in _instructionControllers.values) {
                            c.dispose();
                          }
                          _instructionControllers.clear();
                          _instructions = [''];
                          _recalcLiveRecipeCost();
                          _isDirty = true;
                        });
                      },
                      icon: const Icon(Icons.link_off,
                          size: 18, color: Colors.red),
                      label: const Text('Unlink',
                          style: TextStyle(color: Colors.red)),
                    ),
                  ],
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_linkedRecipeName != null)
            Container(
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: _primary.withOpacity(0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _primary.withOpacity(0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.link, color: _primary, size: 20),
                  const SizedBox(width: 12),
                  Text('Linked to: ',
                      style:
                          TextStyle(fontWeight: FontWeight.w600, color: _text)),
                  Text(_linkedRecipeName!,
                      style: TextStyle(
                          color: _isDark ? Colors.white : _primary,
                          fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          _sectionLabel('Ingredients'),
          const SizedBox(height: 12),
          _loadingIngredients
              ? const Center(child: CircularProgressIndicator())
              : _buildIngredientTable(),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                setState(() {
                  _ingredientLines.add(const RecipeIngredientLine(
                    ingredientId: '',
                    ingredientName: '',
                    quantity: 1,
                    unit: '',
                  ));
                  _isDirty = true;
                });
              },
              icon: const Icon(Icons.add_circle_outline, size: 20),
              label: const Text('Add Ingredient'),
            ),
          ),
          const Divider(height: 40),
          _sectionLabel('Preparation Steps'),
          const SizedBox(height: 12),
          _buildInstructionsList(),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() {
                _instructions.add('');
                _isDirty = true;
              }),
              icon: const Icon(Icons.add_task, size: 20),
              label: const Text('Add Step'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String label) {
    return Row(
      children: [
        Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(
              color: _primary, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 10),
        Text(label,
            style: TextStyle(
                fontSize: 14, fontWeight: FontWeight.bold, color: _text)),
      ],
    );
  }

  Widget _buildIngredientTable() {
    if (_ingredientLines.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(24),
        width: double.infinity,
        decoration: BoxDecoration(
          color: _subtleSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _border, style: BorderStyle.solid),
        ),
        child: Column(
          children: [
            Icon(Icons.inventory_2_outlined, color: _textMuted, size: 32),
            const SizedBox(height: 12),
            Text('No ingredients added yet.',
                style: TextStyle(color: _textMuted)),
          ],
        ),
      );
    }
    return Column(
      children: List.generate(_ingredientLines.length, (idx) {
        return _buildIngredientRow(idx, _ingredientLines[idx]);
      }),
    );
  }

  Widget _buildIngredientRow(int idx, RecipeIngredientLine line) {
    // Get or create stable controller for this row
    final qtyCtrl = _ingredientQtyControllers.putIfAbsent(idx, () {
      final ctrl = TextEditingController(
          text: line.quantity > 0 ? line.quantity.toString() : '');
      return ctrl;
    });

    // Update text if it's different but not if user is actively typing a dot
    final currentText = qtyCtrl.text;
    final modelValue = line.quantity;
    final parsedValue = double.tryParse(currentText) ?? 0.0;

    if (modelValue != parsedValue && !currentText.endsWith('.')) {
      qtyCtrl.text = _formatRecipeQuantity(modelValue);
    }

    final selectedIngredient =
        _allIngredients.where((i) => i.id == line.ingredientId).firstOrNull;
    final ingredientItems = SafeDropdown.uniqueItems(
      _allIngredients.map(
        (i) => DropdownMenuItem<String>(
          value: i.id,
          child: Text(i.name, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
    final safeIngredientId = SafeDropdown.value(
      line.ingredientId.isNotEmpty ? line.ingredientId : null,
      ingredientItems,
    );
    final unitItems = SafeDropdown.uniqueItems(
      _standardUnits.map(
        (u) => DropdownMenuItem<String>(
          value: u,
          child: Text(u, style: const TextStyle(fontSize: 11)),
        ),
      ),
    );
    final lineUnit = line.unit.trim();
    final ingredientUnit = selectedIngredient?.unit.trim() ?? '';
    final unitToDisplay = lineUnit.isNotEmpty ? lineUnit : ingredientUnit;
    final String? requestedUnit = unitToDisplay.isEmpty
        ? null
        : _standardUnits.where((u) {
            return IngredientService.unitsAreEquivalent(u, unitToDisplay);
          }).firstOrNull;
    final safeUnit = SafeDropdown.value(
      requestedUnit,
      unitItems,
      fallback: SafeDropdown.fallbackValue(unitItems),
    );

    final effYield = (selectedIngredient != null &&
            selectedIngredient.yieldPercent > 0 &&
            selectedIngredient.yieldPercent <= 100)
        ? selectedIngredient.yieldPercent / 100.0
        : 1.0;
    final convertedQty = (selectedIngredient != null && line.quantity > 0)
        ? (line.unit.isNotEmpty && line.unit != selectedIngredient.unit
            ? (IngredientService.convertUnit(line.quantity, line.unit, selectedIngredient.unit) ?? line.quantity)
            : line.quantity)
        : 0.0;
    final lineCost = (selectedIngredient != null && convertedQty > 0)
        ? (selectedIngredient.costPerUnit * convertedQty) / effYield
        : 0.0;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _border),
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
                color: _primary.withOpacity(0.16), shape: BoxShape.circle),
            child: Text('${idx + 1}',
                style: TextStyle(
                    color: _isDark ? Colors.white : _primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 12)),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: DropdownButtonFormField<String>(
              value: safeIngredientId,
              hint: const Text('Select Ingredient',
                  style: TextStyle(fontSize: 13)),
              isExpanded: true,
              dropdownColor: _surface,
              style: TextStyle(fontSize: 13, color: _text),
              decoration: InputDecoration(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                isDense: true,
              ),
              items: ingredientItems,
              onChanged: (newId) {
                if (newId == null) return;
                final ing =
                    _allIngredients.where((i) => i.id == newId).firstOrNull;
                if (ing == null) return;
                final nextUnit = _preferredRecipeUnitForIngredient(
                  ing,
                  line.unit,
                );
                final nextQty =
                    _quantityForUnitChange(line, nextUnit, selectedIngredient);
                setState(() {
                  _ingredientLines[idx] = line.copyWith(
                    ingredientId: newId,
                    ingredientName: ing.name,
                    quantity: nextQty,
                    unit: nextUnit,
                  );
                  qtyCtrl.text = _formatRecipeQuantity(nextQty);
                  _recalcLiveRecipeCost();
                });
              },
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 80,
            child: TextFormField(
              controller: qtyCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                labelText: 'Qty',
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                isDense: true,
              ),
              onChanged: (v) {
                final qty = double.tryParse(v) ?? 0.0;
                setState(() {
                  _ingredientLines[idx] = line.copyWith(quantity: qty);
                  _recalcLiveRecipeCost();
                });
              },
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 90,
            child: DropdownButtonFormField<String>(
              value: safeUnit,
              dropdownColor: _surface,
              style: TextStyle(fontSize: 12, color: _text),
              decoration: InputDecoration(
                labelText: 'Unit',
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                isDense: true,
              ),
              items: unitItems,
              onChanged: (v) {
                if (v == null) return;
                if (selectedIngredient != null &&
                    !_canConvertRecipeUnit(v, selectedIngredient.unit)) {
                  _showError(
                    '${selectedIngredient.name} is stocked in ${selectedIngredient.unit}. $v cannot be used for this recipe line because mass and volume cannot be converted safely.',
                  );
                  return;
                }
                final nextQty =
                    _quantityForUnitChange(line, v, selectedIngredient);
                setState(() {
                  _ingredientLines[idx] =
                      line.copyWith(unit: v, quantity: nextQty);
                  qtyCtrl.text = _formatRecipeQuantity(nextQty);
                  _recalcLiveRecipeCost();
                });
              },
            ),
          ),
          if (selectedIngredient != null && selectedIngredient.yieldPercent < 100) ...[
            const SizedBox(width: 8),
            Tooltip(
              message:
                  'Yield: ${selectedIngredient.yieldPercent.toStringAsFixed(0)}% (Raw needed: ${((line.quantity > 0 ? line.quantity : 1.0) / effYield).toStringAsFixed(2)} ${line.unit.isNotEmpty ? line.unit : selectedIngredient.unit})',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.pie_chart_outline, size: 13, color: Colors.amber.shade700),
                    const SizedBox(width: 3),
                    Text(
                      '${selectedIngredient.yieldPercent.toStringAsFixed(0)}%',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.amber.shade800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: _isDark ? Colors.white10 : Colors.grey.shade100,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              CurrencyFormatter.format(lineCost),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: _textMuted,
              ),
            ),
          ),
          if (_pendingDeleteIngredientIndex == idx)
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade800,
                foregroundColor: Colors.white,
                minimumSize: const Size(100, 48),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              icon: const Icon(Icons.warning_amber_rounded, size: 16),
              label: const Text('Confirm?', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
              onPressed: () => _initiateIngredientDelete(idx),
            )
          else
            IconButton(
              icon: const Icon(Icons.delete_outline, color: Colors.red, size: 22),
              onPressed: () => _initiateIngredientDelete(idx),
              tooltip: 'Remove Ingredient (2-Step)',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
        ],
      ),
    );
  }

  Widget _buildInstructionsList() {
    return Column(
      children: List.generate(_instructions.length, (idx) {
        return _buildInstructionRow(idx, _instructions[idx],
            key: ValueKey('step_$idx'));
      }),
    );
  }

  Widget _buildInstructionRow(int idx, String text, {required Key key}) {
    final ctr = _instructionControllers.putIfAbsent(
      idx,
      () => TextEditingController(text: text),
    );
    if (ctr.text != text && !ctr.text.startsWith(text)) {
      ctr.text = text;
    }

    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
                color: _primary.withOpacity(0.16), shape: BoxShape.circle),
            child: Text('${idx + 1}',
                style: TextStyle(
                    color: _isDark ? Colors.white : _primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 11)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextFormField(
              controller: ctr,
              maxLines: null,
              style: TextStyle(fontSize: 13, color: _text),
              decoration: const InputDecoration(
                hintText: 'Describe this step...',
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
              onChanged: (v) {
                _instructions[idx] = v;
                _isDirty = true;
              },
            ),
          ),
          IconButton(
            icon: const Icon(Icons.remove_circle_outline,
                color: Colors.grey, size: 18),
            onPressed: () {
              setState(() {
                _instructionControllers.remove(idx)?.dispose();
                for (int i = idx; i < _instructions.length - 1; i++) {
                  final next = _instructionControllers.remove(i + 1);
                  if (next != null) _instructionControllers[i] = next;
                }
                _instructions.removeAt(idx);
                _isDirty = true;
              });
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showRecipePickerDialog() async {
    if (!_menuInventoryIntegrationEnabled) return;
    String localSearch = '';
    bool localLoading = _loadingRecipes;

    await showDialog<void>(
      context: context,
      builder: (ctx) => Shortcuts(
        shortcuts: {
          LogicalKeySet(LogicalKeyboardKey.escape): const CancelOrPopIntent(),
        },
        child: Actions(
          actions: {
            CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
              onInvoke: (_) => Navigator.of(ctx).pop(),
            ),
          },
          child: StatefulBuilder(
            builder: (ctx, setLocal) => AlertDialog(
              shape:
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              title: Row(
                children: [
                  const Expanded(
                    child: Text('Link Recipe',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  // Refresh button
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 20),
                    tooltip: 'Refresh recipes',
                    onPressed: () async {
                      setLocal(() => localLoading = true);
                      await _fetchAllRecipes();
                      if (ctx.mounted) setLocal(() => localLoading = false);
                    },
                  ),
                ],
              ),
              content: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 480,
                  maxHeight: (MediaQuery.sizeOf(ctx).height * 0.68)
                      .clamp(260.0, 520.0),
                ),
                child: SizedBox(
                  width: 480,
                  child: Column(
                    children: [
                      // Create New Recipe button
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                    onPressed: () async {
                      Navigator.pop(ctx); // close picker first
                      await _createNewRecipeInline();
                    },
                    icon: const Icon(Icons.add_circle_outline, size: 18),
                    label: const Text('Create New Recipe'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _isDark ? Colors.white : _primary,
                      side: BorderSide(color: _primary),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 12),
                // Search
                TextField(
                  decoration: InputDecoration(
                    hintText: 'Search recipes...',
                    prefixIcon: Icon(Icons.search, color: _primary),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300)),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300)),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: _primary, width: 1.5)),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    isDense: true,
                  ),
                  onChanged: (v) =>
                      setLocal(() => localSearch = v.toLowerCase()),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: localLoading
                      ? Center(
                          child: CircularProgressIndicator(color: _primary))
                      : Builder(builder: (_) {
                          final filtered = _allRecipes.where((r) {
                            final name =
                                r['name']?.toString().toLowerCase() ?? '';
                            return localSearch.isEmpty ||
                                name.contains(localSearch);
                          }).toList();
                          if (filtered.isEmpty) {
                            return Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.menu_book_outlined,
                                      size: 40, color: _textMuted),
                                  const SizedBox(height: 12),
                                  Text(
                                    _allRecipes.isEmpty
                                        ? 'No recipes found.\nCreate one using the button above.'
                                        : 'No matching recipes.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: _textMuted),
                                  ),
                                ],
                              ),
                            );
                          }
                          return ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (_, i) {
                              final recipe = filtered[i];
                              final isSelected =
                                  recipe['id'] == _linkedRecipeId;
                              final ingCount =
                                  (recipe['ingredients'] as List?)?.length ?? 0;
                              return ListTile(
                                dense: true,
                                leading: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? _primary.withOpacity(0.16)
                                        : _subtleSurface,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Icon(Icons.menu_book,
                                      size: 18,
                                      color:
                                          isSelected ? _primary : _textMuted),
                                ),
                                title: Text(recipe['name'] ?? '',
                                    style: TextStyle(
                                        fontWeight: isSelected
                                            ? FontWeight.bold
                                            : FontWeight.normal,
                                        color: isSelected
                                            ? (_isDark
                                                ? Colors.white
                                                : _primary)
                                            : _text)),
                                subtitle: Text(
                                  '$ingCount ingredients Â· QAR ${((recipe['totalCost'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(2)}',
                                  style: const TextStyle(
                                      fontSize: 12, color: Colors.grey),
                                ),
                                trailing: isSelected
                                    ? Icon(Icons.check_circle, color: _primary)
                                    : null,
                                onTap: () {
                                  _applyRecipeLink(recipe,
                                      currentPrice: double.tryParse(
                                              _priceController.text) ??
                                          0.0);
                                  // Also load the full recipe details (ingredients/instructions)
                                  if (recipe['id'] != null) {
                                    _loadLinkedRecipeDetails(
                                        recipe['id'] as String);
                                  }
                                  Navigator.pop(ctx);
                                },
                              );
                            },
                          );
                        }),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(100, 48)),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    ),
  ),
),
);
  }

  /// Creates a new recipe inline from DishEditScreen, auto-naming it
  /// after the current dish and auto-linking it.
  Future<void> _createNewRecipeInline() async {
    if (!_menuInventoryIntegrationEnabled) return;
    final userScope = context.read<UserScopeService>();
    final branchIds = userScope.branchIds;
    final dishName = _nameController.text.trim();
    final newRecipeId =
        FirebaseFirestore.instance.collection('recipes').doc().id;
    final targetDishId = _isEdit
        ? widget.doc!.id
        : (_newDishDocId ?? FirebaseFirestore.instance.collection('menu_items').doc().id);

    final newRecipe = RecipeModel(
      id: newRecipeId,
      branchIds: branchIds,
      name: dishName.isNotEmpty ? '$dishName Recipe' : 'New Recipe',
      description: '',
      ingredients: [],
      totalCost: 0,
      instructions: [''],
      prepTimeMinutes: _preparationTime,
      yield_: '',
      servingSize: '',
      difficultyLevel: 'medium',
      categoryTags: [],
      allergenTags: [],
      photoUrls: [],
      linkedMenuItemId: targetDishId,
      linkedMenuItemName: dishName,
      isActive: true,
      createdAt: TimeUtils.nowQatar(),
      updatedAt: TimeUtils.nowQatar(),
    );

    try {
      await _recipeService.addRecipe(newRecipe);
      if (!mounted) return;

      final recipeMap = {'id': newRecipeId, ...newRecipe.toFirestore()};
      setState(() {
        _allRecipes.removeWhere((r) => r['id'] == newRecipeId);
        _allRecipes.add(recipeMap);
        _allRecipes.sort((a, b) => (a['name']?.toString() ?? '')
            .toLowerCase()
            .compareTo((b['name']?.toString() ?? '').toLowerCase()));

        _linkedRecipeId = newRecipeId;
        _linkedRecipeName = newRecipe.name;
        _ingredientLines = [];
        _instructions = [''];
        _liveRecipeCost = 0;
        _foodCostPct = 0;
        _isDirty = true;
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              '"${newRecipe.name}" created and linked! Add ingredients below.'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Could not create recipe. Please try again.'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  Widget _buildRightInfoSidebar() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_isEdit) ...[
            _buildActiveOffersCard(),
            const SizedBox(height: 20),
          ],
          if (_menuInventoryIntegrationEnabled) ...[
            _buildCostSummaryCard(),
            const SizedBox(height: 20),
            _buildAllergenProfileCard(),
            const SizedBox(height: 20),
            _buildInventoryForecastCard(),
            const SizedBox(height: 20),
          ],
          _buildWeeklySalesCard(),
        ],
      ),
    );
  }

  Widget _buildActiveOffersCard() {
    if (!_isEdit || widget.doc == null) return const SizedBox.shrink();

    final userScope = context.watch<UserScopeService>();
    final filterService = context.watch<BranchFilterService>();
    final currentBranch = filterService.selectedBranchId ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : '');
    final effectiveBranchIds =
        filterService.getFilterBranchIds(userScope.branchIds);
    final isSuperAdminScope =
        (userScope.isSuperAdmin || userScope.isDevAdmin) &&
            effectiveBranchIds.isEmpty;

    return StreamBuilder<QuerySnapshot>(
      stream: BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: FirebaseFirestore.instance.collection('promoSales'),
        branchIds: effectiveBranchIds,
        isSuperAdmin: isSuperAdminScope,
        filter: (doc) => doc.data()['isActive'] == true,
        operation: 'DishEditScreenLarge.activePromoSales',
      ),
      builder: (context, salesSnapshot) {
        return StreamBuilder<QuerySnapshot>(
          stream: BranchQuerySnapshotHelper.streamByBranches(
            baseQuery: FirebaseFirestore.instance.collection('combos'),
            branchIds: effectiveBranchIds,
            isSuperAdmin: isSuperAdminScope,
            filter: (doc) => doc.data()['isActive'] == true,
            operation: 'DishEditScreenLarge.activeCombos',
          ),
          builder: (context, combosSnapshot) {
            if (salesSnapshot.connectionState == ConnectionState.waiting ||
                combosSnapshot.connectionState == ConnectionState.waiting) {
              return Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _rSurface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _rBorder),
                ),
                child: const Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }

            final now = TimeUtils.nowQatar();
            final activeSales = <Map<String, dynamic>>[];
            final activeCombos = <Map<String, dynamic>>[];

            // Parse promoSales
            if (salesSnapshot.hasData) {
              for (var doc in salesSnapshot.data!.docs) {
                final data = doc.data() as Map<String, dynamic>;
                final startDate = (data['startDate'] as Timestamp?)?.toDate();
                final endDate = (data['endDate'] as Timestamp?)?.toDate();

                // 1. Time range check
                if (startDate != null && now.isBefore(startDate)) continue;
                if (endDate != null && now.isAfter(endDate)) continue;

                // 2. Branch overlap check
                final promoBranchIds = List<String>.from(
                    data['branchIds'] ?? data['branchids'] ?? []);
                final dishBranchIds = _selectedBranchIds;

                bool branchMatch = false;
                if (currentBranch.isNotEmpty) {
                  if (promoBranchIds.isEmpty ||
                      promoBranchIds.contains(currentBranch)) {
                    branchMatch = true;
                  }
                } else {
                  if (promoBranchIds.isEmpty || dishBranchIds.isEmpty) {
                    branchMatch = true;
                  } else {
                    branchMatch = promoBranchIds
                        .any((bid) => dishBranchIds.contains(bid));
                  }
                }
                if (!branchMatch) continue;

                // 3. Target scope check
                final targetType = data['targetType']?.toString() ?? 'all';
                bool targetMatch = false;
                if (targetType == 'all') {
                  targetMatch = true;
                } else if (targetType == 'category') {
                  final targetCategoryIds =
                      List<String>.from(data['targetCategoryIds'] ?? []);
                  if (_selectedCategoryId != null &&
                      targetCategoryIds.contains(_selectedCategoryId)) {
                    targetMatch = true;
                  }
                } else if (targetType == 'specific_items') {
                  final targetItemIds =
                      List<String>.from(data['targetItemIds'] ?? []);
                  if (targetItemIds.contains(widget.doc!.id)) {
                    targetMatch = true;
                  }
                }
                if (!targetMatch) continue;

                activeSales.add({
                  'id': doc.id,
                  'name': data['name'] ?? 'Campaign',
                  'discountType': data['discountType'] ?? 'percentage',
                  'discountValue':
                      (data['discountValue'] as num?)?.toDouble() ?? 0.0,
                  'endDate': endDate,
                });
              }
            }

            // Parse combos
            if (combosSnapshot.hasData) {
              for (var doc in combosSnapshot.data!.docs) {
                final data = doc.data() as Map<String, dynamic>;
                final startDate = (data['startDate'] as Timestamp?)?.toDate();
                final endDate = (data['endDate'] as Timestamp?)?.toDate();
                final isLimited = data['isLimitedTime'] ?? false;

                // 1. Time range check if limited
                if (isLimited) {
                  if (startDate != null && now.isBefore(startDate)) continue;
                  if (endDate != null && now.isAfter(endDate)) continue;
                }

                // 2. Branch overlap check
                final comboBranchIds = List<String>.from(
                    data['branchIds'] ?? data['branchids'] ?? []);
                final dishBranchIds = _selectedBranchIds;

                bool branchMatch = false;
                if (currentBranch.isNotEmpty) {
                  if (comboBranchIds.isEmpty ||
                      comboBranchIds.contains(currentBranch)) {
                    branchMatch = true;
                  }
                } else {
                  if (comboBranchIds.isEmpty || dishBranchIds.isEmpty) {
                    branchMatch = true;
                  } else {
                    branchMatch = comboBranchIds
                        .any((bid) => dishBranchIds.contains(bid));
                  }
                }
                if (!branchMatch) continue;

                // 3. Item check
                final itemIds = List<String>.from(data['itemIds'] ?? []);
                if (!itemIds.contains(widget.doc!.id)) continue;

                activeCombos.add({
                  'id': doc.id,
                  'name': data['name'] ?? 'Combo Bundle',
                  'comboPrice': (data['comboPrice'] as num?)?.toDouble() ?? 0.0,
                  'originalPrice':
                      (data['originalTotalPrice'] as num?)?.toDouble() ?? 0.0,
                  'endDate': isLimited ? endDate : null,
                });
              }
            }

            if (activeSales.isEmpty && activeCombos.isEmpty) {
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: _subtleSurface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _border),
                ),
                child: Row(
                  children: [
                    Icon(Icons.campaign_outlined, color: _textMuted, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'No running offers on this item.',
                        style: TextStyle(color: _textMuted, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              );
            }

            return Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: _isDark
                      ? [
                          const Color(0xFF4527A0).withOpacity(0.25),
                          const Color(0xFF673AB7).withOpacity(0.15),
                        ]
                      : [
                          const Color(0xFFF3E5F5),
                          const Color(0xFFEDE7F6),
                        ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _isDark
                      ? const Color(0xFF673AB7).withOpacity(0.4)
                      : const Color(0xFFD1C4E9),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: _primary.withOpacity(0.04),
                    blurRadius: 10,
                    spreadRadius: 1,
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.campaign_rounded,
                        color: _isDark
                            ? const Color(0xFFB39DDB)
                            : const Color(0xFF5E35B1),
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Running Promotions',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: _isDark
                              ? const Color(0xFFEDE7F6)
                              : const Color(0xFF4527A0),
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (activeSales.isNotEmpty) ...[
                    ...activeSales.map((sale) {
                      final discountVal = sale['discountValue'];
                      final isPercentage = sale['discountType'] == 'percentage';
                      final discountStr = isPercentage
                          ? '${discountVal.toStringAsFixed(0)}% OFF'
                          : 'QAR ${discountVal.toStringAsFixed(2)} OFF';
                      final endDate = sale['endDate'] as DateTime?;
                      final expiryText = endDate != null
                          ? 'Ends ${intl.DateFormat('MMM dd').format(endDate)}'
                          : 'Ongoing';

                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8.0),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              margin: const EdgeInsets.only(top: 2),
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: _isDark
                                    ? const Color(0xFF5E35B1)
                                    : const Color(0xFFD1C4E9),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.percent_rounded,
                                  size: 10, color: Colors.white),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    sale['name'],
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: _text,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '$discountStr · $expiryText',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: _isDark
                                          ? const Color(0xFFB2FF59)
                                          : const Color(0xFF2E7D32),
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                  if (activeCombos.isNotEmpty) ...[
                    if (activeSales.isNotEmpty) const Divider(height: 16),
                    ...activeCombos.map((combo) {
                      final price = combo['comboPrice'];
                      final orig = combo['originalPrice'];
                      final saving = orig > price ? (orig - price) : 0.0;
                      final endDate = combo['endDate'] as DateTime?;
                      final expiryText = endDate != null
                          ? 'Ends ${intl.DateFormat('MMM dd').format(endDate)}'
                          : 'Ongoing';

                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8.0),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              margin: const EdgeInsets.only(top: 2),
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: Colors.amber.shade700,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.fastfood_outlined,
                                  size: 10, color: Colors.white),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    combo['name'],
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: _text,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'In Bundle @ QAR ${price.toStringAsFixed(2)} (Save QAR ${saving.toStringAsFixed(2)}) · $expiryText',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.amber.shade800,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildCostSummaryCard() {
    final sellingPrice = double.tryParse(_priceController.text) ?? 0.0;
    final dishCost = _liveRecipeCost;
    final margin = sellingPrice > 0
        ? ((sellingPrice - dishCost) / sellingPrice) * 100
        : 0.0;
    final foodCostPct = sellingPrice > 0 && dishCost > 0
        ? (dishCost / sellingPrice) * 100
        : 0.0;
    final hasRecipe = _ingredientLines.isNotEmpty;

    Color marginColor;
    String marginLabel;
    IconData marginIcon;
    if (margin >= 60) {
      marginColor = Colors.green;
      marginLabel = 'Healthy';
      marginIcon = Icons.trending_up_rounded;
    } else if (margin >= 40) {
      marginColor = Colors.orange;
      marginLabel = 'Moderate';
      marginIcon = Icons.trending_flat_rounded;
    } else {
      marginColor = Colors.red;
      marginLabel = margin > 0 ? 'Low' : 'N/A';
      marginIcon =
          margin > 0 ? Icons.trending_down_rounded : Icons.remove_rounded;
    }

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _rSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _rBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_balance_wallet_outlined,
                  color: _rPrimary, size: 18),
              const SizedBox(width: 8),
              Text('Cost Analysis',
                  style: TextStyle(
                      color: _rTextMain,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 16),
          if (!hasRecipe)
            Text('Add recipe ingredients to see cost analysis.',
                style: TextStyle(color: _rTextSubtle, fontSize: 12))
          else ...[
            // Selling Price
            _costRow('Selling Price', CurrencyFormatter.format(sellingPrice),
                Colors.blue),
            const SizedBox(height: 10),
            // Dish Cost
            _costRow('Total Dish Cost', CurrencyFormatter.format(dishCost),
                Colors.deepOrange),
            const SizedBox(height: 10),
            // Food Cost %
            _costRow('Food Cost', '${foodCostPct.toStringAsFixed(1)}%',
                Colors.amber.shade700),
            const SizedBox(height: 14),
            // Margin Banner
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: marginColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: marginColor.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(marginIcon, color: marginColor, size: 20),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Profit Margin',
                          style: TextStyle(
                              color: marginColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w500)),
                      Text('${margin.toStringAsFixed(1)}%',
                          style: TextStyle(
                              color: marginColor,
                              fontSize: 20,
                              fontWeight: FontWeight.bold)),
                    ],
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: marginColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(marginLabel,
                        style: TextStyle(
                            color: marginColor,
                            fontSize: 11,
                            fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _costRow(String label, String value, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: TextStyle(color: _rTextSubtle, fontSize: 12)),
        Text(value,
            style: TextStyle(
                color: color, fontSize: 13, fontWeight: FontWeight.bold)),
      ],
    );
  }

  final List<Map<String, dynamic>> _commonAllergens = [
    {'label': 'Dairy', 'icon': Icons.water_drop, 'color': Colors.blue},
    {'label': 'Eggs', 'icon': Icons.egg, 'color': Colors.orangeAccent},
    {'label': 'Gluten', 'icon': Icons.local_pizza, 'color': Colors.amber},
    {'label': 'Nuts', 'icon': Icons.cookie, 'color': Colors.brown},
    {'label': 'Soy', 'icon': Icons.grass, 'color': Colors.green},
    {'label': 'Fish', 'icon': Icons.set_meal, 'color': Colors.teal},
    {'label': 'Shellfish', 'icon': Icons.bug_report, 'color': Colors.redAccent},
  ];

  void _showAllergenDialog() {
    showDialog(
      context: context,
      builder: (ctx) {
        return Shortcuts(
          shortcuts: {
            LogicalKeySet(LogicalKeyboardKey.escape): const CancelOrPopIntent(),
          },
          child: Actions(
            actions: {
              CancelOrPopIntent: CallbackAction<CancelOrPopIntent>(
                onInvoke: (_) => Navigator.of(ctx).pop(),
              ),
            },
            child: StatefulBuilder(
              builder: (context, setStateDialog) {
                return AlertDialog(
                  backgroundColor: _surface,
                  title: const Text('Edit Allergen Profile'),
                  content: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 440,
                      maxHeight: (MediaQuery.sizeOf(ctx).height * 0.65)
                          .clamp(240.0, 480.0),
                    ),
                    child: SingleChildScrollView(
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: _commonAllergens.map((alg) {
                          final label = alg['label'] as String;
                          final isSelected = _linkedAllergens.contains(label);
                          return FilterChip(
                            materialTapTargetSize: MaterialTapTargetSize.padded,
                            selected: isSelected,
                            label: Text(label),
                            avatar: Icon(alg['icon'] as IconData,
                                color: alg['color'] as Color, size: 16),
                            onSelected: (val) {
                              setStateDialog(() {
                                if (val) {
                                  _linkedAllergens.add(label);
                                } else {
                                  _linkedAllergens.remove(label);
                                }
                              });
                              setState(() {
                                _isDirty = true;
                              });
                              _markDirty();
                            },
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      style: TextButton.styleFrom(
                          minimumSize: const Size(100, 48)),
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Done'),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildAllergenProfileCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
          color: _rSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _rBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Allergen Profile',
                  style: TextStyle(
                      color: _rTextMain,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
              IconButton(
                  icon: Icon(Icons.edit, size: 16, color: _rPrimary),
                  onPressed: _showAllergenDialog),
            ],
          ),
          const SizedBox(height: 16),
          if (_linkedAllergens.isEmpty)
            Text('No allergens selected.',
                style: TextStyle(color: _rTextSubtle, fontSize: 13))
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _linkedAllergens.map((tag) {
                final commonMatch = _commonAllergens
                    .where((a) => a['label'] == tag)
                    .firstOrNull;
                final icon =
                    (commonMatch?['icon'] as IconData?) ?? Icons.warning_amber_rounded;
                final color =
                    (commonMatch?['color'] as Color?) ?? Colors.orange.shade700;

                return Container(
                  padding: const EdgeInsets.symmetric(
                      vertical: 8, horizontal: 12),
                  decoration: BoxDecoration(
                      color: _surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _rBorder)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, color: color, size: 16),
                      const SizedBox(width: 6),
                      Text(tag,
                          style: TextStyle(
                              color: _rTextSubtle, fontSize: 12)),
                    ],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildInventoryForecastCard() {
    final hasRecipe = _ingredientLines.isNotEmpty;
    final maxServings = _cachedMaxServings;
    final bottleneckName = _cachedBottleneck;
    final forecastRows = _cachedForecastRows;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
          color: _rSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _rBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Inventory Forecast',
              style: TextStyle(
                  color: _rTextMain,
                  fontSize: 14,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 16),
          if (!hasRecipe)
            Text('Add recipe ingredients to enable forecasting.',
                style: TextStyle(color: _rTextSubtle, fontSize: 12))
          else if (forecastRows.isEmpty)
            Text('No valid ingredient data to forecast.',
                style: TextStyle(color: _rTextSubtle, fontSize: 12))
          else ...[
            // Max servings banner
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: (maxServings != null && maxServings > 0
                        ? Colors.green
                        : Colors.red)
                    .withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: (maxServings != null && maxServings > 0
                            ? Colors.green
                            : Colors.red)
                        .withOpacity(0.3)),
              ),
              child: Row(
                children: [
                  Icon(
                    maxServings != null && maxServings > 0
                        ? Icons.restaurant_rounded
                        : Icons.warning_amber_rounded,
                    color: maxServings != null && maxServings > 0
                        ? Colors.green
                        : Colors.red,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Can make ${maxServings ?? 0} more servings',
                          style: TextStyle(
                            color: maxServings != null && maxServings > 0
                                ? Colors.green.shade800
                                : Colors.red.shade800,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (bottleneckName != null)
                          Text(
                            'Bottleneck: $bottleneckName',
                            style: TextStyle(
                                color: Colors.grey.shade600, fontSize: 11),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            // Ingredient rows
            ...forecastRows.map((row) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: row['statusColor'] as Color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          row['name'] as String,
                          style: TextStyle(fontSize: 12, color: _rTextMain),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '${(row['stock'] as double).toStringAsFixed(3)} ${row['unit']}',
                        style: TextStyle(fontSize: 11, color: _rTextSubtle),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color:
                              (row['statusColor'] as Color).withOpacity(0.12),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '${row['possible']}x',
                          style: TextStyle(
                            color: row['statusColor'] as Color,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                )),
          ],
        ],
      ),
    );
  }

  Widget _buildWeeklySalesCard() {
    final now = TimeUtils.nowQatar();
    final dayLabels = List.generate(7, (i) {
      final d = now.subtract(Duration(days: 6 - i));
      const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return names[d.weekday - 1];
    });

    final maxSale = _weeklySalesData.fold<double>(0.0, (a, b) => a > b ? a : b);
    final totalSales = _weeklySalesData.fold<double>(0.0, (a, b) => a + b);
    final hasData = maxSale > 0;

    final heights = hasData
        ? _weeklySalesData
            .map((v) => maxSale > 0 ? (v / maxSale).clamp(0.05, 1.0) : 0.05)
            .toList()
        : List.filled(7, 0.05);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
          color: _rSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _rBorder)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Weekly Sales',
                  style: TextStyle(
                      color: _rTextMain,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
              Row(
                children: [
                  if (hasData)
                    Text('${totalSales.toStringAsFixed(0)} sold',
                        style: TextStyle(
                            color: Colors.green.shade700,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.refresh, size: 18),
                    tooltip: 'Refresh sales',
                    onPressed: _isLoadingSales ? null : _fetchWeeklySales,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_isLoadingSales)
            SizedBox(
              height: 100,
              child: Center(
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: _primary)),
            )
          else if (!hasData && !_isEdit)
            SizedBox(
              height: 100,
              child: Center(
                  child: Text('Save the dish first to see sales data.',
                      style: TextStyle(color: _rTextSubtle, fontSize: 12))),
            )
          else if (!hasData && _isEdit)
            SizedBox(
              height: 100,
              child: Center(
                  child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.bar_chart_outlined, color: _textMuted, size: 28),
                  const SizedBox(height: 6),
                  Text('No sales recorded this week',
                      style: TextStyle(color: _rTextSubtle, fontSize: 12)),
                ],
              )),
            )
          else ...[
            SizedBox(
              height: 100,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: List.generate(7, (i) {
                  final h = heights[i];
                  final qty = _weeklySalesData[i];
                  return Expanded(
                    child: Tooltip(
                      message: '${qty.toStringAsFixed(0)} sold',
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        child: FractionallySizedBox(
                          heightFactor: h,
                          alignment: Alignment.bottomCenter,
                          child: Container(
                            decoration: BoxDecoration(
                              color: _rPrimary.withOpacity(h > 0.8
                                  ? 1.0
                                  : h > 0.5
                                      ? 0.6
                                      : 0.25),
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(3)),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: dayLabels
                  .map((l) => Expanded(
                      child: Center(
                          child: Text(l,
                              style: TextStyle(
                                  color: _rTextSubtle, fontSize: 10)))))
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }
}
