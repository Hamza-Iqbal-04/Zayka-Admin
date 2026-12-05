import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Models/promo_models.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/large_kpi_card.dart';
import '../../Widgets/TimeUtils.dart';
import '../promotions/ComboMealsScreen.dart'; // For ComboMealAddEditScreen
import '../promotions/PromoSalesScreen.dart'; // For PromoSaleAddEditScreen
import '../promotions/CouponsScreen.dart'; // For CouponAddEditScreen
import '../../constants.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/inventory/out_of_stock_resolver.dart';

class PromotionsScreenLarge extends StatefulWidget {
  final String? initialCategory;

  const PromotionsScreenLarge({super.key, this.initialCategory});

  @override
  State<PromotionsScreenLarge> createState() => PromotionsScreenLargeState();
}

class PromotionsScreenLargeState extends State<PromotionsScreenLarge> {
  // Static key for global access from SettingsScreenLarge
  static final GlobalKey<PromotionsScreenLargeState> globalKey =
      GlobalKey<PromotionsScreenLargeState>();

  String _selectedCategory = 'combos'; // combos, sales, coupons
  String _selectedFilter = 'Active'; // Active, Scheduled, Archived
  String? _selectedPromoId;
  dynamic _selectedPromoData;
  List<String> _editingBranchIds = [];
  final TextEditingController _searchController = TextEditingController();

  // Editor Controllers
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _nameArController = TextEditingController();
  final TextEditingController _descController = TextEditingController();
  final TextEditingController _descArController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _valueController = TextEditingController();
  final TextEditingController _minSubtotalController = TextEditingController();
  final TextEditingController _maxDiscountController = TextEditingController();
  final TextEditingController _maxUsesController = TextEditingController();
  final TextEditingController _priorityController = TextEditingController();
  final TextEditingController _targetTypeController = TextEditingController();
  final TextEditingController _imageUrlController = TextEditingController();

  int _inventoryLimit = 100;
  int? _lastInventoryLimit;

  bool _isSaving = false;

  // Stable stream references
  Stream<QuerySnapshot>? _orderKPIStream;
  Stream<QuerySnapshot>? _comboKPIStream;
  Stream<QuerySnapshot>? _saleKPIStream;
  Stream<QuerySnapshot>? _couponKPIStream;
  Stream<QuerySnapshot>? _inventoryStream;

  List<String>? _lastKPIBranchIds;
  List<String>? _lastInventoryBranchIds;
  String? _lastInventoryCategory;
  String? _lastInventoryFilter;

  // Name resolution caches
  Map<String, String> _categoryMap = {};
  Map<String, String> _menuItemMap = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialCategory != null && widget.initialCategory!.isNotEmpty) {
      _selectedCategory = _normalizePromotionCategory(widget.initialCategory);
    }
    _loadCaches();
  }

  @override
  void didUpdateWidget(covariant PromotionsScreenLarge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialCategory != null &&
        widget.initialCategory != oldWidget.initialCategory) {
      setState(() {
        _selectedCategory = _normalizePromotionCategory(widget.initialCategory);
        _selectedPromoId = null;
        _selectedPromoData = null;
      });
    }
  }

  void _loadCaches() {
    // Menu Categories cache
    FirebaseFirestore.instance
        .collection(AppConstants.collectionMenuCategories)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      final map = <String, String>{};
      for (final doc in snap.docs) {
        final data = doc.data();
        map[doc.id] = (data['name'] ?? doc.id).toString();
      }
      setState(() => _categoryMap = map);
    });

    // Menu Items cache
    FirebaseFirestore.instance
        .collection(AppConstants.collectionMenuItems)
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      final map = <String, String>{};
      for (final doc in snap.docs) {
        final data = doc.data();
        map[doc.id] = (data['name'] ?? doc.id).toString();
      }
      setState(() => _menuItemMap = map);
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _nameController.dispose();
    _nameArController.dispose();
    _descController.dispose();
    _descArController.dispose();
    _imageUrlController.dispose();
    _codeController.dispose();
    _valueController.dispose();
    _minSubtotalController.dispose();
    _maxDiscountController.dispose();
    _maxUsesController.dispose();
    _priorityController.dispose();
    _targetTypeController.dispose();
    super.dispose();
  }

  String _collectionForSelectedCategory() {
    if (_selectedCategory == 'sales') return 'promoSales';
    if (_selectedCategory == 'coupons') return AppConstants.collectionCoupons;
    return 'combos';
  }

  String _activeFieldForSelectedCategory() =>
      _selectedCategory == 'coupons' ? 'active' : 'isActive';

  static bool _safeBool(dynamic value, {bool fallback = false}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      if (normalized == 'true' || normalized == 'yes' || normalized == '1') {
        return true;
      }
      if (normalized == 'false' || normalized == 'no' || normalized == '0') {
        return false;
      }
    }
    return fallback;
  }

  static double _safeDouble(dynamic value, {double fallback = 0}) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? fallback;
    }
    return fallback;
  }

  static int _safeInt(dynamic value, {int fallback = 0}) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  static DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return TimeUtils.getRestaurantTime(value.toDate());
    if (value is DateTime) return TimeUtils.getRestaurantTime(value);
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      return parsed == null ? null : TimeUtils.getRestaurantTime(parsed);
    }
    return null;
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((id) => id.toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static List<dynamic> _rawList(dynamic value) =>
      value is Iterable ? value.toList() : <dynamic>[];

  static Map<String, dynamic> _safeData(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  bool _matchesBranchScope(Map<String, dynamic> data, List<String> branchIds) {
    if (branchIds.isEmpty) return true;
    final docBranches = _stringList(data['branchIds']);
    if (docBranches.isEmpty) return true;
    return docBranches.any(branchIds.contains);
  }

  String? _validateCampaignInputs() {
    final name = _nameController.text.trim();
    if (name.isEmpty) return 'Campaign name is required.';
    if (_selectedCategory == 'coupons') {
      final code = _codeController.text.trim();
      if (code.isEmpty) return 'Coupon code is required.';
      if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(code)) {
        return 'Coupon code can only contain letters, numbers, _ and -.';
      }
    }

    final value = _safeDouble(_valueController.text);
    if (value < 0) return 'Discount or price cannot be negative.';
    final type = (_selectedCategory == 'sales'
            ? _selectedPromoData['discountType']
            : _selectedPromoData['type'])
        ?.toString();
    if (type == 'percentage' && value > 100) {
      return 'Percentage discounts cannot be more than 100%.';
    }
    if (_safeDouble(_minSubtotalController.text) < 0 ||
        _safeDouble(_maxDiscountController.text) < 0) {
      return 'Minimum subtotal and max discount cannot be negative.';
    }
    if (_maxUsesController.text.trim().isNotEmpty &&
        _safeInt(_maxUsesController.text, fallback: -1) < 0) {
      return 'Usage limits cannot be negative.';
    }

    final start = _safeDate(
      _selectedPromoData['startDate'] ?? _selectedPromoData['valid_from'],
    );
    final end = _safeDate(
      _selectedPromoData['endDate'] ?? _selectedPromoData['valid_until'],
    );
    if (start != null && end != null && end.isBefore(start)) {
      return 'End date cannot be before start date.';
    }
    return null;
  }

  Future<String?> _comboAvailabilityBlockReason(
    Map<String, dynamic> comboData,
  ) async {
    if (_selectedCategory != 'combos') return null;
    final tokens = _stringList(
      comboData['itemIds'] ??
          comboData['itemNames'] ??
          comboData['targetItemIds'] ??
          comboData['targetItemNames'],
    );
    if (tokens.isEmpty) return 'Combo must include at least one menu item.';

    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final selectedBranchId = branchFilter.selectedBranchId;
    final ingredientTrackingEnabled =
        FeatureAccessMatrix.menuInventoryIntegration.allowsOperational(
      context.read<AppFeatureService>(),
    );

    for (final token in tokens) {
      final menuDoc = await _findMenuItemForComboToken(token);
      if (menuDoc == null) {
        return 'Combo item "$token" could not be found.';
      }

      final data = menuDoc.data() ?? <String, dynamic>{};
      final name = (data['name'] ?? token).toString();
      final isActive =
          _safeBool(data['isActive'] ?? data['active'], fallback: true);
      final isDeleted = _safeBool(data['isDeleted'] ?? data['deleted']);
      if (!isActive || isDeleted) {
        return '$name is not currently sellable.';
      }

      final reason = OutOfStockResolver.resolve(
        data,
        selectedBranchId: selectedBranchId,
        fallbackBranchIds: branchIds,
        ingredientTrackingEnabled: ingredientTrackingEnabled,
      );
      if (reason != OutOfStockReason.none) {
        final reasonLabel = reason == OutOfStockReason.manual
            ? 'manually out of stock'
            : 'out of stock from ingredient availability';
        return '$name is $reasonLabel. Remove it from the combo or restock it.';
      }
    }
    return null;
  }

  Future<DocumentSnapshot<Map<String, dynamic>>?> _findMenuItemForComboToken(
    String token,
  ) async {
    final clean = token.trim();
    if (clean.isEmpty) return null;
    final menuItems =
        FirebaseFirestore.instance.collection(AppConstants.collectionMenuItems);

    final byId = await menuItems.doc(clean).get();
    if (byId.exists) return byId;

    final byName =
        await menuItems.where('name', isEqualTo: clean).limit(1).get();
    if (byName.docs.isNotEmpty) return byName.docs.first;

    final byNameAr =
        await menuItems.where('nameAr', isEqualTo: clean).limit(1).get();
    if (byNameAr.docs.isNotEmpty) return byNameAr.docs.first;

    return null;
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      showAppErrorDialog(context, Exception(message));
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  void _loadPromoData(Map<String, dynamic> data) {
    _selectedPromoData = data;
    _nameController.text = (data['name'] ?? data['title'] ?? '').toString();
    _nameArController.text =
        (data['nameAr'] ?? data['title_ar'] ?? '').toString();
    _descController.text = (data['description'] ?? '').toString();
    _descArController.text =
        (data['description_ar'] ?? data['descriptionAr'] ?? '').toString();
    _codeController.text = (data['code'] ?? '').toString();
    _valueController.text =
        (data['value'] ?? data['discountValue'] ?? data['comboPrice'] ?? 0)
            .toString();
    _minSubtotalController.text =
        (data['min_subtotal'] ?? data['minOrderValue'] ?? 0).toString();
    _maxDiscountController.text =
        (data['max_discount'] ?? data['maxDiscountCap'] ?? 0).toString();
    _maxUsesController.text = (data['maxUsesPerUser']?.toString() ?? '');
    _priorityController.text = (data['priority']?.toString() ?? '0');
    _targetTypeController.text = (data['targetType'] ?? 'all').toString();
    _imageUrlController.text = (data['imageUrl'] ?? '').toString();
    _editingBranchIds = _stringList(data['branchIds'] ?? data['branchids']);
  }

  Future<void> _updateProperty(String field, dynamic value) async {
    if (_selectedPromoId == null) return;
    final collection = _collectionForSelectedCategory();

    if (mounted) setState(() => _isSaving = true);
    try {
      await FirebaseFirestore.instance
          .collection(collection)
          .doc(_selectedPromoId)
          .update({field: value, 'lastUpdated': FieldValue.serverTimestamp()});
      if (!mounted) return;
      setState(() {
        _selectedPromoData[field] = value;
        if (field == 'targetType') {
          _targetTypeController.text = value.toString();
        }
      });
    } catch (e) {
      _showSnack('Error updating $field: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _updateKPIStreams(List<String> filterBranchIds) {
    final bool branchIdsChanged = _lastKPIBranchIds == null ||
        _lastKPIBranchIds!.length != filterBranchIds.length ||
        !_lastKPIBranchIds!.every((id) => filterBranchIds.contains(id));

    if (branchIdsChanged) {
      final orderQuery = FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .orderBy('timestamp', descending: true)
          .limit(500);
      _orderKPIStream = BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: orderQuery,
        branchIds: filterBranchIds,
        isSuperAdmin: filterBranchIds.isEmpty,
        sort: _sortDocsByTimestampDesc,
        operation: 'PromotionsScreenLarge.orderKPIStream',
      );
      _comboKPIStream = FirebaseFirestore.instance
          .collection('combos')
          .where('isActive', isEqualTo: true)
          .snapshots();
      _saleKPIStream = FirebaseFirestore.instance
          .collection('promoSales')
          .where('isActive', isEqualTo: true)
          .snapshots();
      _couponKPIStream = FirebaseFirestore.instance
          .collection(AppConstants.collectionCoupons)
          .where('active', isEqualTo: true)
          .snapshots();

      _lastKPIBranchIds = List.from(filterBranchIds);
    }
  }

  void _updateInventoryStream(List<String> filterBranchIds) {
    final bool branchIdsChanged = _lastInventoryBranchIds == null ||
        _lastInventoryBranchIds!.length != filterBranchIds.length ||
        !_lastInventoryBranchIds!.every((id) => filterBranchIds.contains(id));

    final bool categoryChanged = _lastInventoryCategory != _selectedCategory;
    final bool filterChanged = _lastInventoryFilter != _selectedFilter;
    final bool limitChanged = _lastInventoryLimit != _inventoryLimit;

    if (branchIdsChanged || categoryChanged || filterChanged || limitChanged) {
      String collection = 'combos';
      if (_selectedCategory == 'sales') collection = 'promoSales';
      if (_selectedCategory == 'coupons') {
        collection = AppConstants.collectionCoupons;
      }

      Query query = FirebaseFirestore.instance
          .collection(collection)
          .limit(_inventoryLimit);

      _inventoryStream = query.snapshots();

      _lastInventoryBranchIds = List.from(filterBranchIds);
      _lastInventoryCategory = _selectedCategory;
      _lastInventoryFilter = _selectedFilter;
      _lastInventoryLimit = _inventoryLimit;
    }
  }

  int _sortDocsByTimestampDesc(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    int timestampMs(dynamic value) {
      if (value is Timestamp) return value.millisecondsSinceEpoch;
      if (value is DateTime) return value.millisecondsSinceEpoch;
      if (value is num) return value.toInt();
      return 0;
    }

    return timestampMs(
      b.data()['timestamp'],
    ).compareTo(timestampMs(a.data()['timestamp']));
  }

  String _normalizePromotionCategory(String? category) {
    switch ((category ?? _selectedCategory).trim().toLowerCase()) {
      case 'combo':
      case 'combos':
        return 'combos';
      case 'sale':
      case 'sales':
      case 'campaign':
      case 'campaigns':
      case 'promo_sale':
      case 'promosales':
        return 'sales';
      case 'coupon':
      case 'coupons':
        return 'coupons';
      default:
        return _selectedCategory;
    }
  }

  FeatureAccessRequirement _requirementForCategory(String category) {
    switch (_normalizePromotionCategory(category)) {
      case 'combos':
        return const FeatureAccessRequirement(
          label: 'Combo Meals',
          anyOf: [FeatureKey('promotions', 'combo_meals')],
        );
      case 'coupons':
        return const FeatureAccessRequirement(
          label: 'Coupons',
          anyOf: [FeatureKey('promotions', 'coupons')],
        );
      case 'sales':
      default:
        return const FeatureAccessRequirement(
          label: 'Promo Sales',
          anyOf: [FeatureKey('promotions', 'promo_sales')],
        );
    }
  }

  bool _categoryEnabled(String category) {
    return _requirementForCategory(
      category,
    ).allows(context.read<AppFeatureService>(), isDevAdmin: false);
  }

  bool _guardCategory(String category) {
    final requirement = _requirementForCategory(category);
    if (requirement.allows(
      context.read<AppFeatureService>(),
      isDevAdmin: false,
    )) {
      return true;
    }
    showAppErrorDialog(
      context,
      Exception(FeatureAccessMatrix.unavailableMessage(requirement)),
      title: 'Notice',
    );
    return false;
  }

  String _createLabelForCategory(String category) {
    switch (_normalizePromotionCategory(category)) {
      case 'combos':
        return 'New Combo';
      case 'coupons':
        return 'New Coupon';
      case 'sales':
      default:
        return 'New Campaign';
    }
  }

  IconData _createIconForCategory(String category) {
    switch (_normalizePromotionCategory(category)) {
      case 'combos':
        return Icons.fastfood_outlined;
      case 'coupons':
        return Icons.confirmation_number_outlined;
      case 'sales':
      default:
        return Icons.campaign_outlined;
    }
  }

  void launchCampaign({String? category}) =>
      _launchCreateFlow(category: category);

  void _launchCreateFlow({String? category}) {
    final targetCategory = _normalizePromotionCategory(category);
    if (!_guardCategory(targetCategory)) return;
    if (targetCategory != _selectedCategory) {
      setState(() {
        _selectedCategory = targetCategory;
        _selectedPromoId = null;
        _selectedPromoData = null;
      });
    }

    final Widget screen;
    switch (targetCategory) {
      case 'combos':
        screen = const ComboMealAddEditScreen();
        break;
      case 'coupons':
        screen = const CouponAddEditScreen();
        break;
      case 'sales':
      default:
        screen = const PromoSaleAddEditScreen();
        break;
    }

    Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  void _editPromo(String id, Map<String, dynamic> data) {
    try {
      if (!_guardCategory(_selectedCategory)) return;
      if (_selectedCategory == 'combos') {
        final combo = ComboModel.fromMap(data, id);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) =>
                ComboMealAddEditScreen(comboModel: combo, docId: id),
          ),
        );
      } else if (_selectedCategory == 'sales') {
        final sale = PromoSaleModel.fromMap(data, id);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) =>
                PromoSaleAddEditScreen(saleModel: sale, docId: id),
          ),
        );
      } else {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) =>
                CouponAddEditScreen(initialData: data, docId: id),
          ),
        );
      }
    } catch (e) {
      _showSnack(
        'This campaign has invalid data and cannot be opened: $e',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );

    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final primaryColor = theme.colorScheme.primary;

    final isDark = theme.brightness == Brightness.dark;

    // ✅ Google Dark Mode Palette & Premium Containers
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withValues(alpha: 0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withValues(alpha: 0.4)
            : Colors.black.withValues(alpha: 0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      ),
    ];

    _updateKPIStreams(filterBranchIds);
    _updateInventoryStream(filterBranchIds);

    return Scaffold(
      backgroundColor: Colors.transparent, // ✅ Matches global wrapper
      body: Column(
        children: [
          // ✅ Master Filter Card now logically houses the Category Tabs and New Campaign Button
          _buildMasterFilterCard(
            primaryColor,
            cardBg,
            innerBoxBg,
            glassBorder,
            premiumShadow,
          ),
          // ── Body ────────────────────────────────────────────
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compactWorkspace = constraints.maxWidth < 1240;
                final contentPadding = compactWorkspace
                    ? const EdgeInsets.fromLTRB(20, 20, 20, 24)
                    : const EdgeInsets.symmetric(horizontal: 32, vertical: 32);
                final mainContent = SingleChildScrollView(
                  padding: contentPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildKPISection(
                        filterBranchIds,
                        textTheme,
                        primaryColor,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                      ),
                      const SizedBox(height: 24),
                      _buildMainWorkspace(
                        filterBranchIds,
                        textTheme,
                        primaryColor,
                        cardBg,
                        innerBoxBg,
                        glassBorder,
                        premiumShadow,
                        isDark,
                      ),
                    ],
                  ),
                );
                final editor = _buildEditorSidebar(
                  textTheme,
                  userScope,
                  filterBranchIds,
                  primaryColor,
                  cardBg,
                  innerBoxBg,
                  glassBorder,
                  premiumShadow,
                  isDark,
                  compactLayout: compactWorkspace,
                );

                if (compactWorkspace) {
                  final minMainHeight =
                      constraints.maxHeight < 760 ? 56.0 : 72.0;
                  final maxEditorHeight = math.max(
                    360.0,
                    constraints.maxHeight - minMainHeight,
                  );
                  final editorHeight = math.min(
                    maxEditorHeight,
                    math.max(560.0, constraints.maxHeight * 0.9),
                  );
                  return Column(
                    children: [
                      Expanded(child: mainContent),
                      if (_selectedPromoId != null)
                        SizedBox(height: editorHeight, child: editor),
                    ],
                  );
                }

                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: mainContent),
                    editor,
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMasterFilterCard(
    Color primaryColor,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final enabledCategories = [
      'combos',
      'sales',
      'coupons',
    ].where(_categoryEnabled).toList();
    if (enabledCategories.isNotEmpty &&
        !enabledCategories.contains(_selectedCategory)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _selectedCategory = enabledCategories.first;
          _selectedPromoId = null;
          _selectedPromoData = null;
        });
      });
    }
    return LayoutBuilder(
      builder: (context, outerConstraints) {
        final compactCard = outerConstraints.maxWidth < 960;
        return Container(
          padding: EdgeInsets.all(compactCard ? 12 : 16),
          margin: EdgeInsets.fromLTRB(
            compactCard ? 16 : 32,
            compactCard ? 16 : 24,
            compactCard ? 16 : 32,
            0,
          ),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: glassBorder),
            boxShadow: premiumShadow,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
          final compact = constraints.maxWidth < 1180;
          final veryCompact = constraints.maxWidth < 880;
          final categoryTabs = _buildPillToggle(
            enabledCategories,
            _selectedCategory,
            (v) {
              if (!_guardCategory(v)) return;
              setState(() {
                _selectedCategory = v;
                _selectedPromoId = null;
                _selectedPromoData = null;
              });
            },
            primaryColor,
            innerBoxBg,
            glassBorder,
          );
          final statusTabs = _buildPillToggle(
            ['Active', 'Scheduled', 'Archived'],
            _selectedFilter,
            (v) {
              setState(() => _selectedFilter = v);
            },
            primaryColor,
            innerBoxBg,
            glassBorder,
          );
          final createActions = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildCreateActionButton(
                label: _createLabelForCategory(_selectedCategory),
                icon: _createIconForCategory(_selectedCategory),
                onPressed: () => launchCampaign(),
                primaryColor: primaryColor,
                showLabel: constraints.maxWidth >= 940,
              ),
              const SizedBox(width: 10),
              _buildCreateTypeMenu(
                primaryColor: primaryColor,
                innerBoxBg: innerBoxBg,
                glassBorder: glassBorder,
              ),
            ],
          );

          if (!compact) {
            return Row(
              children: [
                categoryTabs,
                _buildToolbarDivider(glassBorder),
                statusTabs,
                _buildToolbarDivider(glassBorder),
                Expanded(
                  child: _buildCampaignSearchField(innerBoxBg, glassBorder),
                ),
                const SizedBox(width: 14),
                createActions,
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      child: Row(
                        children: [
                          categoryTabs,
                          SizedBox(width: veryCompact ? 8 : 12),
                          statusTabs,
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  createActions,
                ],
              ),
              const SizedBox(height: 12),
              _buildCampaignSearchField(innerBoxBg, glassBorder),
            ],
          );
        },
      ),
    );
      },
    );
  }

  Widget _buildToolbarDivider(Color glassBorder) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Container(width: 1, height: 34, color: glassBorder),
    );
  }

  Widget _buildCampaignSearchField(Color innerBoxBg, Color glassBorder) {
    return Container(
      height: 46,
      constraints: const BoxConstraints(minWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        children: [
          Icon(
            Icons.search_rounded,
            color: Theme.of(context).hintColor,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() {}),
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                hintText: 'Search campaigns...',
                hintStyle: TextStyle(
                  color: Theme.of(context).hintColor,
                  fontSize: 14,
                ),
                border: InputBorder.none,
                isDense: true,
                filled: false,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCreateTypeMenu({
    required Color primaryColor,
    required Color innerBoxBg,
    required Color glassBorder,
  }) {
    return PopupMenuButton<String>(
      tooltip: 'Create another promotion type',
      color: Theme.of(context).colorScheme.surface,
      onSelected: (category) => launchCampaign(category: category),
      itemBuilder: (context) {
        final categories = [
          'sales',
          'coupons',
          'combos',
        ].where((category) => category != _selectedCategory).toList();
        return categories.map((category) {
          return PopupMenuItem<String>(
            value: category,
            child: Row(
              children: [
                Icon(
                  _createIconForCategory(category),
                  size: 18,
                  color: primaryColor,
                ),
                const SizedBox(width: 10),
                Text(_createLabelForCategory(category)),
              ],
            ),
          );
        }).toList();
      },
      child: Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: innerBoxBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: glassBorder),
        ),
        child: Icon(Icons.add_rounded, color: primaryColor, size: 20),
      ),
    );
  }

  Widget _buildCreateActionButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
    required Color primaryColor,
    bool showLabel = true,
  }) {
    return SizedBox(
      width: showLabel ? null : 42,
      height: 42,
      child: Tooltip(
        message: 'Create $label',
        child: showLabel
            ? ElevatedButton.icon(
                onPressed: onPressed,
                icon: Icon(icon, size: 18),
                label: Text(
                  'Create $label',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: primaryColor,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              )
            : ElevatedButton(
                onPressed: onPressed,
                style: ElevatedButton.styleFrom(
                  backgroundColor: primaryColor,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: EdgeInsets.zero,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Icon(icon, size: 18),
              ),
      ),
    );
  }

  Widget _buildPillToggle(
    List<String> options,
    String currentValue,
    ValueChanged<String> onChanged,
    Color primary,
    Color innerBoxBg,
    Color glassBorder,
  ) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: options.map((opt) {
          final isSelected = opt == currentValue;
          String label = opt;
          if (opt == 'combos') label = 'Combos';
          if (opt == 'sales') label = 'Sales';
          if (opt == 'coupons') label = 'Coupons';

          return GestureDetector(
            onTap: () => onChanged(opt),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: isSelected ? primary : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isSelected ? primary : Colors.transparent,
                ),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color:
                      isSelected ? Colors.white : Theme.of(context).hintColor,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildKPISection(
    List<String> filterBranchIds,
    TextTheme textTheme,
    Color primaryColor,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    return StreamBuilder<QuerySnapshot>(
      stream: _orderKPIStream,
      builder: (context, orderSnapshot) {
        return StreamBuilder<QuerySnapshot>(
          stream: _comboKPIStream,
          builder: (context, comboSnapshot) {
            return StreamBuilder<QuerySnapshot>(
              stream: _saleKPIStream,
              builder: (context, salesSnapshot) {
                return StreamBuilder<QuerySnapshot>(
                  stream: _couponKPIStream,
                  builder: (context, couponSnapshot) {
                    bool hasBranch(Map<String, dynamic> docData) {
                      if (filterBranchIds.isEmpty) return true;
                      List<dynamic> bIds = docData['branchIds'] is List
                          ? docData['branchIds']
                          : [];
                      if (bIds.isEmpty) return true;
                      return filterBranchIds.any((id) => bIds.contains(id));
                    }

                    int activePromos = 0;
                    activePromos += (comboSnapshot.data?.docs
                            .where((d) => hasBranch(_safeData(d.data())))
                            .length ??
                        0);
                    activePromos += (salesSnapshot.data?.docs
                            .where((d) => hasBranch(_safeData(d.data())))
                            .length ??
                        0);
                    activePromos += (couponSnapshot.data?.docs
                            .where((d) => hasBranch(_safeData(d.data())))
                            .length ??
                        0);

                    double totalRevenue = 0;
                    int ordersWithDiscount = 0;
                    int totalOrders = 0;
                    Set<String> uniqueCustomers = {};

                    if (orderSnapshot.hasData) {
                      final validOrders = orderSnapshot.data!.docs.where((doc) {
                        final data = _safeData(doc.data());
                        return AppConstants.isRevenueOrder(data);
                      }).toList();

                      totalOrders = validOrders.length;

                      for (var doc in validOrders) {
                        final data = _safeData(doc.data());
                        double discount = _safeDouble(
                          data['discountAmount'] ?? data['discount'],
                        );
                        if (discount > 0) {
                          totalRevenue += _safeDouble(
                            data['totalAmount'] ??
                                data['grandTotal'] ??
                                data['amount'],
                          );
                          ordersWithDiscount++;
                          uniqueCustomers.add(
                            data['customerName']?.toString() ??
                                data['customerPhone']?.toString() ??
                                'Guest',
                          );
                        }
                      }
                    }

                    totalOrders = totalOrders.clamp(1, 999999);

                    double redemptionRate =
                        (ordersWithDiscount / totalOrders) * 100;

                    final appText =
                        Theme.of(context).textTheme.bodyLarge?.color ??
                            Colors.black87;
                    final appTextVariant = Theme.of(context).hintColor;

                    return LargeKpiGrid(
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                      appTextVariant: appTextVariant,
                      appText: appText,
                      metrics: [
                        LargeKpiMetric(
                          label: 'Deal Revenue',
                          value: CurrencyFormatter.format(totalRevenue),
                          trend: '+12.4%',
                          icon: Icons.monetization_on,
                          color: primaryColor,
                          progress: totalRevenue > 0 ? 0.86 : 0,
                        ),
                        LargeKpiMetric(
                          label: 'Active Campaigns',
                          value: activePromos.toString(),
                          trend: 'In Market',
                          icon: Icons.campaign,
                          color: Colors.blue,
                          progress:
                              (activePromos / 20).clamp(0.0, 1.0).toDouble(),
                        ),
                        LargeKpiMetric(
                          label: 'Redemption Rate',
                          value: '${redemptionRate.toStringAsFixed(3)}%',
                          trend: '$ordersWithDiscount uses',
                          icon: Icons.confirmation_number,
                          color: Colors.orange,
                          progress: totalOrders > 0
                              ? ordersWithDiscount / totalOrders
                              : 0,
                        ),
                        LargeKpiMetric(
                          label: 'Customer Reach',
                          value: uniqueCustomers.length.toString(),
                          trend: 'Unique users',
                          icon: Icons.groups,
                          color: Colors.teal,
                          progress: (uniqueCustomers.length / 100)
                              .clamp(0.0, 1.0)
                              .toDouble(),
                        ),
                      ],
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildMainWorkspace(
    List<String> filterBranchIds,
    TextTheme textTheme,
    Color primaryColor,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    bool isDark,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildInventoryTableContainer(
          filterBranchIds,
          textTheme,
          primaryColor,
          cardBg,
          innerBoxBg,
          glassBorder,
          premiumShadow,
          isDark,
        ),
        const SizedBox(height: 32),
        _buildPerformanceChart(
          cardBg,
          glassBorder,
          premiumShadow,
          primaryColor,
        ),
      ],
    );
  }

  Widget _buildInventoryTableContainer(
    List<String> filterBranchIds,
    TextTheme textTheme,
    Color primaryColor,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    bool isDark,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Campaign Inventory',
                      style: textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Managing Active ${_selectedCategory.replaceAll('_', ' ')} Bundles',
                      style: TextStyle(
                        color: Theme.of(context).hintColor,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    _buildTableAction('FILTER', Icons.filter_list),
                    const SizedBox(width: 16),
                    _buildTableAction('SORT', Icons.sort),
                  ],
                ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final tableWidth =
                  constraints.maxWidth < 980 ? 980.0 : constraints.maxWidth;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: tableWidth,
                  child: _buildStreamedTable(
                    filterBranchIds,
                    primaryColor,
                    isDark,
                    innerBoxBg,
                    glassBorder,
                  ),
                ),
              );
            },
          ),
          _buildTableFooter(glassBorder, primaryColor),
        ],
      ),
    );
  }

  Widget _buildTableAction(String label, IconData icon) {
    return Row(
      children: [
        Icon(icon, color: Theme.of(context).hintColor, size: 16),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: Theme.of(context).hintColor,
            fontSize: 12,
            fontWeight: FontWeight.w900,
            letterSpacing: 1,
          ),
        ),
      ],
    );
  }

  Widget _buildStreamedTable(
    List<String> filterBranchIds,
    Color primaryColor,
    bool isDark,
    Color innerBoxBg,
    Color glassBorder,
  ) {
    return StreamBuilder<QuerySnapshot>(
      stream: _orderKPIStream,
      builder: (context, orderSnapshot) {
        final List<QueryDocumentSnapshot> allOrders =
            orderSnapshot.data?.docs ?? [];

        return StreamBuilder<QuerySnapshot>(
          stream: _inventoryStream,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              );
            }
            if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
              return _buildEmptyState();
            }

            var docs = snapshot.data!.docs;

            // Functional Search Filtering
            if (_searchController.text.isNotEmpty) {
              final keyword = _searchController.text.toLowerCase();
              docs = docs.where((doc) {
                final data = _safeData(doc.data());
                final name = (data['name'] ?? data['title'] ?? '')
                    .toString()
                    .toLowerCase();
                final code = (data['code'] ?? '').toString().toLowerCase();
                final desc =
                    (data['description'] ?? '').toString().toLowerCase();
                return name.contains(keyword) ||
                    code.contains(keyword) ||
                    desc.contains(keyword);
              }).toList();
            }

            if (docs.isEmpty) return _buildEmptyState();

            // Status Filtering
            final now = TimeUtils.nowQatar();
            final isCoupon = _selectedCategory == 'coupons';
            final statusField = isCoupon ? 'active' : 'isActive';

            docs = docs.where((doc) {
              final data = _safeData(doc.data());
              final bool isFieldActive = _safeBool(data[statusField]);
              final startTime = _safeDate(
                data['valid_from'] ?? data['startDate'],
              );
              final endTime = _safeDate(data['valid_until'] ?? data['endDate']);

              if (filterBranchIds.isNotEmpty) {
                if (!_matchesBranchScope(data, filterBranchIds)) {
                  return false;
                }
              }

              bool isExpired = endTime != null && endTime.isBefore(now);

              if (_selectedFilter == 'Scheduled') {
                return isFieldActive &&
                    startTime != null &&
                    startTime.isAfter(now) &&
                    !isExpired;
              } else if (_selectedFilter == 'Active') {
                bool isStarted = startTime == null || startTime.isBefore(now);
                bool isNotEnded = endTime == null || endTime.isAfter(now);
                return isFieldActive && isStarted && isNotEnded && !isExpired;
              } else if (_selectedFilter == 'Archived') {
                bool isInactive = !isFieldActive;
                return isInactive || isExpired;
              }
              return true;
            }).toList();

            if (docs.isEmpty) return _buildEmptyState();

            return Column(
              children: [
                _buildTableHeaderUI(isDark, innerBoxBg, glassBorder),
                ...docs.map(
                  (doc) => _buildTableRowUI(
                    doc,
                    allOrders,
                    glassBorder,
                    primaryColor,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildTableHeaderUI(bool isDark, Color innerBoxBg, Color glassBorder) {
    return Container(
      decoration: BoxDecoration(
        color: innerBoxBg,
        border: Border(
          bottom: BorderSide(color: glassBorder),
          top: BorderSide(color: glassBorder),
        ),
      ),
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        children: [
          _buildHeaderCellUI('Offer / Bundle Details', flex: 25),
          _buildHeaderCellUI('Pricing Dynamics', flex: 18),
          _buildHeaderCellUI('Impact Metrics', flex: 15),
          _buildHeaderCellUI('Duration', flex: 12),
          _buildHeaderCellUI('Status', flex: 10),
          _buildHeaderCellUI('Edit', flex: 6, align: TextAlign.right),
        ],
      ),
    );
  }

  Widget _buildHeaderCellUI(
    String label, {
    int flex = 1,
    TextAlign align = TextAlign.left,
  }) {
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Text(
          label.toUpperCase(),
          textAlign: align,
          style: TextStyle(
            color: Theme.of(context).hintColor,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
          ),
        ),
      ),
    );
  }

  Widget _buildTableRowUI(
    QueryDocumentSnapshot doc,
    List<QueryDocumentSnapshot> allOrders,
    Color glassBorder,
    Color primaryColor,
  ) {
    final data = _safeData(doc.data());
    bool isActive = false;
    String title = '';
    String sub = '';
    String pricing = '';
    String savings = '';
    double progress = 0.0;
    String impactLabel = '';
    String impactVal = '0';
    String duration = 'Permanent';

    if (_selectedCategory == 'combos') {
      isActive = _safeBool(data['isActive']);
      title = (data['name'] ?? 'Untitled Combo').toString();
      final description = (data['description'] ?? '').toString();
      sub = description.length > 40
          ? '${description.substring(0, 40)}...'
          : description;
      final comboPrice = _safeDouble(data['comboPrice']);
      final originalTotalPrice = _safeDouble(data['originalTotalPrice']);
      pricing = CurrencyFormatter.format(comboPrice);
      double saved = originalTotalPrice - comboPrice;
      if (originalTotalPrice > 0) {
        savings =
            '${(saved / originalTotalPrice * 100).toStringAsFixed(0)}% BUNDLE SAVINGS';
      }
      impactLabel = 'REDEMPTIONS';
      int count = _safeInt(data['orderCount']);
      impactVal = count.toString();
      progress = (count / 100).clamp(0.0, 1.0);

      final startDate = _safeDate(data['startDate']);
      final endDate = _safeDate(data['endDate']);
      if (_safeBool(data['isLimitedTime']) &&
          startDate != null &&
          endDate != null) {
        duration =
            '${startDate.month}/${startDate.day} - ${endDate.month}/${endDate.day}';
      }
    } else if (_selectedCategory == 'sales') {
      isActive = _safeBool(data['isActive']);
      title = (data['name'] ?? 'Untitled Sale').toString();
      final targetType = (data['targetType'] ?? 'all').toString();
      final discountType = (data['discountType'] ?? 'percentage').toString();
      final discountValue = _safeDouble(data['discountValue']);
      sub = 'Scope: $targetType';
      pricing = discountType == 'percentage'
          ? '$discountValue% OFF'
          : 'QAR $discountValue OFF';
      savings = 'MIN. QAR ${_safeDouble(data['minOrderValue'])} ORDER';
      impactLabel = 'USAGES';

      int usages = _safeInt(data['usageCount'] ?? data['redemptions'] ?? 0);
      if (usages == 0) {
        usages = allOrders.where((o) {
          final oData = _safeData(o.data());
          return oData['promoId'] == doc.id || oData['promoName'] == title;
        }).length;
      }

      impactVal = formatCount(usages);
      progress = (usages / 100).clamp(0.0, 1.0);
      final startDate = _safeDate(data['startDate']);
      final endDate = _safeDate(data['endDate']);
      duration = startDate != null && endDate != null
          ? '${startDate.month}/${startDate.day} - ${endDate.month}/${endDate.day}'
          : 'Permanent';
    } else {
      isActive = _safeBool(data['active']);
      title = (data['code'] ?? '').toString();
      sub = (data['title'] ?? 'New User Welcome').toString();
      pricing = data['type'] == 'percentage'
          ? '${data['value']}% OFF'
          : 'QAR ${data['value']} FLAT';
      savings = 'LIMIT ${data['maxUsesPerUser'] ?? 1} PER USER';
      impactLabel = 'USES';

      int uses = _safeInt(
        data['usageCount'] ?? data['totalUses'] ?? data['redemptions'] ?? 0,
      );
      if (uses == 0) {
        uses = allOrders.where((o) {
          final oData = _safeData(o.data());
          return oData['couponCode'] == title;
        }).length;
      }

      impactVal = formatCount(uses);
      int max = _safeInt(data['maxUses'], fallback: 100);
      if (max <= 0) max = 1;
      progress = (uses / max).clamp(0.0, 1.0);

      final start = _safeDate(data['valid_from']);
      final end = _safeDate(data['valid_until']);
      if (start != null && end != null) {
        duration = '${start.month}/${start.day} - ${end.month}/${end.day}';
      }
    }

    bool isSelected = _selectedPromoId == doc.id;

    return InkWell(
      onTap: () {
        setState(() {
          _selectedPromoId = doc.id;
          _loadPromoData(data);
        });
      },
      child: Container(
        decoration: BoxDecoration(
          color:
              isSelected ? primaryColor.withValues(alpha: 0.05) : Colors.transparent,
          border: Border(bottom: BorderSide(color: glassBorder)),
        ),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              flex: 25,
              child: _buildDetailsCell(title, sub, isSelected, primaryColor),
            ),
            Expanded(
              flex: 18,
              child: _buildPricingCell(pricing, savings, primaryColor),
            ),
            Expanded(
              flex: 15,
              child: _buildImpactCell(
                impactLabel,
                impactVal,
                progress,
                primaryColor,
                glassBorder,
              ),
            ),
            Expanded(flex: 12, child: _buildTextCell(duration)),
            Expanded(
              flex: 10,
              child: _buildStatusCell(isActive, doc, primaryColor),
            ),
            Expanded(flex: 6, child: _buildEditCell(doc)),
          ],
        ),
      ),
    );
  }

  String formatCount(int count) {
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(3)}k';
    return count.toString();
  }

  Widget _buildDetailsCell(
    String title,
    String sub,
    bool selected,
    Color primaryColor,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: selected
                  ? primaryColor
                  : Theme.of(context).textTheme.bodyLarge?.color,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            sub.toUpperCase(),
            style: TextStyle(
              color: Theme.of(context).hintColor,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPricingCell(String price, String savings, Color primaryColor) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            price,
            style: TextStyle(
              color: primaryColor,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            savings,
            style: TextStyle(
              color: Theme.of(context).hintColor,
              fontSize: 10,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImpactCell(
    String label,
    String value,
    double progress,
    Color primaryColor,
    Color glassBorder,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: Theme.of(context).hintColor,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            height: 6,
            width: double.infinity,
            decoration: BoxDecoration(
              color: glassBorder,
              borderRadius: BorderRadius.circular(3),
            ),
            child: FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: progress,
              child: Container(
                decoration: BoxDecoration(
                  color: primaryColor,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextCell(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Text(
        text,
        style: TextStyle(
          color: Theme.of(context).hintColor,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildStatusCell(
    bool active,
    QueryDocumentSnapshot doc,
    Color primaryColor,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: InkWell(
        onTap: () async {
          final collection = _collectionForSelectedCategory();
          final field = _activeFieldForSelectedCategory();
          try {
            await FirebaseFirestore.instance
                .collection(collection)
                .doc(doc.id)
                .update({
              field: !active,
              'lastUpdated': FieldValue.serverTimestamp(),
            });
          } catch (e) {
            _showSnack('Unable to update campaign status: $e', isError: true);
          }
        },
        child: Container(
          width: 44,
          height: 24,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: active
                ? primaryColor.withValues(alpha: 0.2)
                : Theme.of(context).dividerColor,
            borderRadius: BorderRadius.circular(12),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 200),
            alignment: active ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: active ? primaryColor : Colors.white,
                shape: BoxShape.circle,
                boxShadow: const [
                  BoxShadow(color: Colors.black12, blurRadius: 2),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditCell(QueryDocumentSnapshot doc) {
    final data = _safeData(doc.data());
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: IconButton(
        icon: Icon(
          Icons.edit_outlined,
          color: Theme.of(context).hintColor,
          size: 20,
        ),
        onPressed: () => _editPromo(doc.id, data),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      padding: const EdgeInsets.all(48),
      alignment: Alignment.center,
      child: Column(
        children: [
          Icon(Icons.inventory_2_outlined, size: 64, color: Colors.grey[300]),
          const SizedBox(height: 16),
          Text(
            'No campaigns found',
            style: TextStyle(
              color: Theme.of(context).hintColor,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTableFooter(Color glassBorder, Color primaryColor) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return InkWell(
      onTap: () {
        setState(() {
          _inventoryLimit += 50;
        });
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 24),
        decoration: BoxDecoration(
          color: isDark ? theme.colorScheme.surface : Colors.transparent,
          border: Border(top: BorderSide(color: glassBorder)),
        ),
        child: Text(
          'LOAD MORE CAMPAIGNS',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: primaryColor,
            fontSize: 12,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.5,
          ),
        ),
      ),
    );
  }

  Widget _buildPerformanceChart(
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color primaryColor,
  ) {
    return StreamBuilder<QuerySnapshot>(
      stream: _orderKPIStream,
      builder: (context, snapshot) {
        Map<String, int> dailyRedemptions = {};
        List<String> last7Days = [];
        for (int i = 6; i >= 0; i--) {
          final date = TimeUtils.nowQatar().subtract(Duration(days: i));
          final key = '${date.day}/${date.month}';
          last7Days.add(key);
          dailyRedemptions[key] = 0;
        }

        if (snapshot.hasData) {
          for (var doc in snapshot.data!.docs) {
            final data = _safeData(doc.data());
            final date = _safeDate(data['timestamp']);
            if (date != null) {
              final key = '${date.day}/${date.month}';
              if (dailyRedemptions.containsKey(key)) {
                if (_safeDouble(
                      data['discount'] ??
                          data['discountAmount'] ??
                          data['couponDiscount'],
                    ) >
                    0) {
                  dailyRedemptions[key] = (dailyRedemptions[key] ?? 0) + 1;
                }
              }
            }
          }
        }

        final maxCount = dailyRedemptions.values.isEmpty
            ? 1
            : dailyRedemptions.values.reduce((a, b) => a > b ? a : b);
        final displayMax = maxCount < 5 ? 5 : maxCount;

        return Container(
          padding: EdgeInsets.all(
            MediaQuery.sizeOf(context).width < 1100 ? 18 : 32,
          ),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: glassBorder),
            boxShadow: premiumShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Daily Redemption Trends',
                    style: TextStyle(
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: primaryColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'PEAK: $maxCount',
                      style: TextStyle(
                        color: primaryColor,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 32),
              SizedBox(
                height: 200,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    ...last7Days.map((key) {
                      int count = dailyRedemptions[key] ?? 0;
                      double heightFactor = (count / displayMax).clamp(
                        0.01,
                        1.0,
                      );
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Tooltip(
                            message: '$count redemptions on $key',
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                if (count > 0)
                                  Text(
                                    count.toString(),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: primaryColor,
                                    ),
                                  ),
                                const SizedBox(height: 6),
                                AnimatedContainer(
                                  duration: const Duration(milliseconds: 500),
                                  height: 180 * heightFactor,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        primaryColor.withValues(alpha: 0.8),
                                        primaryColor.withValues(alpha: 0.3),
                                      ],
                                    ),
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(8),
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: primaryColor.withValues(alpha: 0.15),
                                        blurRadius: 8,
                                        offset: const Offset(0, 4),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  ...last7Days.map(
                    (d) => Expanded(
                      child: Text(
                        d.split(' ')[0],
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).hintColor,
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEditorSidebar(
    TextTheme textTheme,
    UserScopeService userScope,
    List<String> filterBranchIds,
    Color primaryColor,
    Color cardBg,
    Color innerBoxBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    bool isDark, {
    bool compactLayout = false,
  }) {
    final borderRadius = BorderRadius.circular(compactLayout ? 18 : 24);
    final headerPadding = compactLayout
        ? const EdgeInsets.fromLTRB(16, 12, 12, 10)
        : const EdgeInsets.all(24);
    final bodyPadding = compactLayout
        ? const EdgeInsets.symmetric(horizontal: 16)
        : const EdgeInsets.symmetric(horizontal: 24);
    final double desktopSidebarWidth =
        MediaQuery.sizeOf(context).width < 1260 ? 360 : 420;

    if (_selectedPromoId == null) {
      return Container(
        width: compactLayout ? double.infinity : desktopSidebarWidth,
        margin: compactLayout
            ? const EdgeInsets.fromLTRB(16, 0, 16, 16)
            : const EdgeInsets.fromLTRB(0, 24, 24, 24),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: borderRadius,
          border: Border.all(color: glassBorder),
          boxShadow: premiumShadow,
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(48),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.05),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.edit_note_rounded,
                    size: 64,
                    color: primaryColor,
                  ),
                ),
                const SizedBox(height: 32),
                Text(
                  'Select a campaign to edit',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Choose a promotion from the list to modify its details, pricing, and branch assignments.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).hintColor,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      width: compactLayout ? double.infinity : desktopSidebarWidth,
      margin: compactLayout
          ? const EdgeInsets.fromLTRB(16, 0, 16, 16)
          : const EdgeInsets.fromLTRB(0, 24, 24, 24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: borderRadius,
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        children: [
          if (compactLayout)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).hintColor.withValues(alpha: 0.28),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          Padding(
            padding: headerPadding,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Campaign Editor',
                        style: textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w900,
                          fontSize: compactLayout ? 18 : null,
                          color: Theme.of(context).textTheme.bodyLarge?.color,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Configuring ${_selectedCategory.replaceAll('_', ' ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(context).hintColor,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, color: Theme.of(context).hintColor),
                  onPressed: () => setState(() => _selectedPromoId = null),
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: bodyPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_selectedCategory == 'coupons') ...[
                    _buildEditorSection('Coupon Identity', [
                      _buildEditableField(
                        'Title (EN)',
                        _nameController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty('title', v),
                      ),
                      _buildEditableField(
                        'Title (AR)',
                        _nameArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty('title_ar', v),
                      ),
                      _buildEditableField(
                        'Coupon Code',
                        _codeController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        isHighlight: true,
                        onSaved: (v) => _updateProperty('code', v),
                      ),
                      _buildEditableField(
                        'Description (EN)',
                        _descController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        onSaved: (v) => _updateProperty('description', v),
                      ),
                      _buildEditableField(
                        'Description (AR)',
                        _descArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        onSaved: (v) => _updateProperty('description_ar', v),
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Applicable Branches', [
                      if (userScope.isSuperAdmin)
                        _buildBranchMultiSelector(
                          userScope.branchIds,
                          primaryColor,
                        )
                      else
                        _buildTagList(
                          _rawList(_selectedPromoData['branchIds']),
                          innerBoxBg,
                          glassBorder,
                        ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Discount Configuration', [
                      Row(
                        children: [
                          Expanded(
                            child: _buildDropdownField(
                              'Type',
                              _selectedPromoData['type'] ?? 'percentage',
                              ['percentage', 'flat'],
                              innerBoxBg,
                              glassBorder,
                              (v) => _updateProperty('type', v),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildPricingField(
                              'Value',
                              _valueController,
                              innerBoxBg,
                              glassBorder,
                              primaryColor,
                              onSaved: (v) => _updateProperty(
                                'value',
                                double.tryParse(v) ?? 0,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: _buildPricingField(
                              'Min Subtotal',
                              _minSubtotalController,
                              innerBoxBg,
                              glassBorder,
                              primaryColor,
                              onSaved: (v) => _updateProperty(
                                'min_subtotal',
                                double.tryParse(v) ?? 0,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildPricingField(
                              'Max Discount',
                              _maxDiscountController,
                              innerBoxBg,
                              glassBorder,
                              primaryColor,
                              onSaved: (v) => _updateProperty(
                                'max_discount',
                                double.tryParse(v) ?? 0,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Usage & Status', [
                      _buildEditableField(
                        'Max Uses Per User',
                        _maxUsesController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) =>
                            _updateProperty('maxUsesPerUser', int.tryParse(v)),
                      ),
                      _buildToggleField(
                        'Active Status',
                        _selectedPromoData['active'] ?? true,
                        (v) => _updateProperty('active', v),
                        primaryColor,
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Validity Period', [
                      _buildDatePickerField(
                        'Valid From',
                        _selectedPromoData['valid_from'] ??
                            _selectedPromoData['startDate'],
                        innerBoxBg,
                        glassBorder,
                        (v) {
                          final field = _selectedCategory == 'sales'
                              ? 'startDate'
                              : 'valid_from';
                          _updateProperty(field, v);
                        },
                      ),
                      _buildDatePickerField(
                        'Valid Until',
                        _selectedPromoData['valid_until'] ??
                            _selectedPromoData['endDate'],
                        innerBoxBg,
                        glassBorder,
                        (v) {
                          final field = _selectedCategory == 'sales'
                              ? 'endDate'
                              : 'valid_until';
                          _updateProperty(field, v);
                        },
                      ),
                    ]),
                  ] else if (_selectedCategory == 'combos') ...[
                    _buildEditorSection('Combo Identity', [
                      _buildEditableField(
                        'Combo Name (EN)',
                        _nameController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty('name', v),
                      ),
                      _buildEditableField(
                        'Combo Name (AR)',
                        _nameArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty('nameAr', v),
                      ),
                      _buildEditableField(
                        'Description (EN)',
                        _descController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        onSaved: (v) => _updateProperty('description', v),
                      ),
                      _buildEditableField(
                        'Description (AR)',
                        _descArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        onSaved: (v) => _updateProperty('descriptionAr', v),
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Bundle Components', [
                      ..._rawList(
                        _selectedPromoData['itemNames'] ??
                            _selectedPromoData['itemIds'] ??
                            _selectedPromoData['targetItemIds'],
                      ).map(
                        (name) => _buildRemovableItem(
                          name.toString(),
                          innerBoxBg,
                          glassBorder,
                        ),
                      ),
                      _buildAddBtn('+ ADD MENU ITEM', primaryColor),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Pricing & Availability', [
                      _buildPricingField(
                        'Combo Price',
                        _valueController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty(
                          'comboPrice',
                          double.tryParse(v) ?? 0,
                        ),
                      ),
                      _buildEditableField(
                        'Max Qty Per Order',
                        _maxUsesController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty(
                          'maxQuantityPerOrder',
                          int.tryParse(v),
                        ),
                      ),
                      _buildToggleField(
                        'Active Status',
                        _selectedPromoData['isActive'] ?? true,
                        (v) => _updateProperty('isActive', v),
                        primaryColor,
                      ),
                      _buildToggleField(
                        'Limited Time',
                        _selectedPromoData['isLimitedTime'] ?? false,
                        (v) => _updateProperty('isLimitedTime', v),
                        primaryColor,
                      ),
                    ]),
                    const SizedBox(height: 32),
                    if (userScope.isSuperAdmin)
                      _buildEditorSection('Branch Control (Super Admin)', [
                        _buildBranchMultiSelector(
                          userScope.branchIds,
                          primaryColor,
                        ),
                      ]),
                    if (_selectedPromoData['isLimitedTime'] == true) ...[
                      const SizedBox(height: 32),
                      _buildEditorSection('Combo Validity', [
                        _buildDatePickerField(
                          'Start Date',
                          _selectedPromoData['startDate'],
                          innerBoxBg,
                          glassBorder,
                          (v) => _updateProperty('startDate', v),
                        ),
                        _buildDatePickerField(
                          'End Date',
                          _selectedPromoData['endDate'],
                          innerBoxBg,
                          glassBorder,
                          (v) => _updateProperty('endDate', v),
                        ),
                      ]),
                    ],
                  ] else if (_selectedCategory == 'sales') ...[
                    _buildEditorSection('Sale Identity', [
                      _buildEditableField(
                        'Sale Name (EN)',
                        _nameController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty('name', v),
                      ),
                      _buildEditableField(
                        'Sale Name (AR)',
                        _nameArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty('nameAr', v),
                      ),
                      _buildEditableField(
                        'Description (EN)',
                        _descController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        onSaved: (v) => _updateProperty('description', v),
                      ),
                      _buildEditableField(
                        'Description (AR)',
                        _descArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        onSaved: (v) => _updateProperty('descriptionAr', v),
                      ),
                      _buildEditableField(
                        'Banner Image URL',
                        _imageUrlController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty('imageUrl', v),
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Discount Config', [
                      Row(
                        children: [
                          Expanded(
                            child: _buildDropdownField(
                              'Type',
                              _selectedPromoData['discountType'] ??
                                  'percentage',
                              ['percentage', 'flat'],
                              innerBoxBg,
                              glassBorder,
                              (v) => _updateProperty('discountType', v),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildPricingField(
                              'Value',
                              _valueController,
                              innerBoxBg,
                              glassBorder,
                              primaryColor,
                              onSaved: (v) => _updateProperty(
                                'discountValue',
                                double.tryParse(v) ?? 0,
                              ),
                            ),
                          ),
                        ],
                      ),
                      _buildDropdownField(
                        'Target Type',
                        _selectedPromoData['targetType'] ?? 'all',
                        ['all', 'category', 'specific_items'],
                        innerBoxBg,
                        glassBorder,
                        (v) => _updateProperty('targetType', v),
                      ),
                    ]),
                    if (_selectedPromoData['targetType'] ==
                        'specific_items') ...[
                      const SizedBox(height: 32),
                      _buildEditorSection('Bundle Components', [
                        ..._rawList(
                          _selectedPromoData['itemNames'] ??
                              _selectedPromoData['itemIds'] ??
                              _selectedPromoData['targetItemIds'],
                        ).map(
                          (name) => _buildRemovableItem(
                            name.toString(),
                            innerBoxBg,
                            glassBorder,
                          ),
                        ),
                        _buildAddBtn('+ ADD MENU ITEM', primaryColor),
                      ]),
                    ] else if (_selectedPromoData['targetType'] ==
                        'category') ...[
                      const SizedBox(height: 32),
                      _buildEditorSection('Target Categories', [
                        ..._rawList(_selectedPromoData['targetCategoryIds'])
                            .map(
                              (id) => _buildRemovableCategory(
                                id.toString(),
                                innerBoxBg,
                                glassBorder,
                              ),
                            ),
                        _buildAddCategoryBtn('+ ADD CATEGORY', primaryColor),
                      ]),
                    ],
                    const SizedBox(height: 32),
                    _buildEditorSection('Sale Period', [
                      _buildDatePickerField(
                        'Start Date',
                        _selectedPromoData['startDate'] ??
                            _selectedPromoData['valid_from'],
                        innerBoxBg,
                        glassBorder,
                        (v) => _updateProperty('startDate', v),
                      ),
                      _buildDatePickerField(
                        'End Date',
                        _selectedPromoData['endDate'] ??
                            _selectedPromoData['valid_until'],
                        innerBoxBg,
                        glassBorder,
                        (v) => _updateProperty('endDate', v),
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Rules & Constraints', [
                      _buildPricingField(
                        'Min Order Value',
                        _minSubtotalController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty(
                          'minOrderValue',
                          double.tryParse(v) ?? 0,
                        ),
                      ),
                      _buildPricingField(
                        'Max Discount Cap',
                        _maxDiscountController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) => _updateProperty(
                          'maxDiscountCap',
                          double.tryParse(v) ?? 0,
                        ),
                      ),
                      _buildToggleField(
                        'Active Status',
                        _selectedPromoData['isActive'] ?? true,
                        (v) => _updateProperty('isActive', v),
                        primaryColor,
                      ),
                      _buildToggleField(
                        'Stackable with Coupons',
                        _selectedPromoData['stackableWithCoupons'] ?? false,
                        (v) => _updateProperty('stackableWithCoupons', v),
                        primaryColor,
                      ),
                      _buildEditableField(
                        'Priority',
                        _priorityController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        onSaved: (v) =>
                            _updateProperty('priority', int.tryParse(v)),
                      ),
                    ]),
                    const SizedBox(height: 32),
                    if (userScope.isSuperAdmin)
                      _buildEditorSection('Branch Control (Super Admin)', [
                        _buildBranchMultiSelector(
                          userScope.branchIds,
                          primaryColor,
                        ),
                      ]),
                  ],
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
          Container(
            padding: EdgeInsets.fromLTRB(
              compactLayout ? 20 : 32,
              compactLayout ? 12 : 18,
              compactLayout ? 20 : 32,
              compactLayout ? 14 : 24,
            ),
            decoration: BoxDecoration(
              color: cardBg,
              border: Border(top: BorderSide(color: glassBorder)),
            ),
            child: _isSaving
                ? SizedBox(
                    height: compactLayout ? 48 : 56,
                    child: const Center(child: CircularProgressIndicator()),
                  )
                : _buildEditorFooter(
                    userScope.isSuperAdmin,
                    filterBranchIds,
                    primaryColor,
                    compactLayout: compactLayout,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditorSection(String label, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: Theme.of(context).hintColor,
            fontSize: 11,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(height: 16),
        ...children,
      ],
    );
  }

  Widget _buildEditableField(
    String label,
    TextEditingController controller,
    Color innerBoxBg,
    Color glassBorder,
    Color primaryColor, {
    bool isHighlight = false,
    int maxLines = 1,
    bool readOnly = false,
    required Function(String) onSaved,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: Theme.of(context).hintColor,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (isHighlight)
                Icon(Icons.verified, color: primaryColor, size: 16),
            ],
          ),
          const SizedBox(height: 8),
          IgnorePointer(
            ignoring: readOnly,
            child: TextField(
              controller: controller,
              maxLines: maxLines,
              readOnly: readOnly,
              style: TextStyle(
                color: isHighlight
                    ? primaryColor
                    : Theme.of(context).textTheme.bodyLarge?.color,
                fontSize: 14,
                fontWeight: isHighlight ? FontWeight.bold : FontWeight.w600,
              ),
              decoration: InputDecoration(
                filled: true,
                fillColor: isHighlight
                    ? primaryColor.withValues(alpha: 0.08)
                    : innerBoxBg,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: glassBorder),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: isHighlight
                        ? primaryColor.withValues(alpha: 0.28)
                        : glassBorder,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: primaryColor, width: 2),
                ),
                isDense: true,
                contentPadding: const EdgeInsets.all(16),
              ),
              textInputAction: maxLines == 1
                  ? TextInputAction.done
                  : TextInputAction.newline,
              onSubmitted: onSaved,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDropdownField(
    String label,
    String value,
    List<String> options,
    Color innerBoxBg,
    Color glassBorder,
    Function(String) onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: Theme.of(context).hintColor,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: innerBoxBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: glassBorder),
            ),
            child: DropdownButtonHideUnderline(
              child: Builder(
                builder: (context) {
                  final displayItems = SafeDropdown.uniqueItems<String>(
                    options.map(
                      (option) => DropdownMenuItem<String>(
                        value: option,
                        child: Text(
                          option,
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                    ),
                  );
                  final safeValue =
                      SafeDropdown.value<String>(value, displayItems) ??
                          SafeDropdown.fallbackValue(displayItems);
                  return DropdownButton<String>(
                    value: safeValue,
                    dropdownColor: Theme.of(context).cardColor,
                    style: TextStyle(
                      color: Theme.of(context).textTheme.bodyLarge?.color,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                    items: displayItems,
                    onChanged: (v) {
                      if (v != null) onChanged(v);
                    },
                    isExpanded: true,
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDatePickerField(
    String label,
    dynamic value,
    Color innerBoxBg,
    Color glassBorder,
    Function(Timestamp) onSelected,
  ) {
    final DateTime date = _safeDate(value) ?? TimeUtils.nowQatar();
    return InkWell(
      onTap: () async {
        final pickedDate = await showDatePicker(
          context: context,
          initialDate: date,
          firstDate: DateTime(2020),
          lastDate: DateTime(2030),
        );
        if (pickedDate != null) {
          if (!mounted) return;
          final pickedTime = await showTimePicker(
            context: context,
            initialTime: TimeOfDay.fromDateTime(date),
          );
          if (pickedTime != null) {
            final finalDate = TimeUtils.restaurantDateTime(
              pickedDate.year,
              pickedDate.month,
              pickedDate.day,
              pickedTime.hour,
              pickedTime.minute,
            );
            onSelected(Timestamp.fromDate(finalDate));
          }
        }
      },
      child: _buildEditableField(
        label,
        TextEditingController(text: _formatTs(value)),
        innerBoxBg,
        glassBorder,
        Theme.of(context).colorScheme.primary,
        readOnly: true,
        onSaved: (_) {},
      ),
    );
  }

  String _formatTs(dynamic ts) {
    final date = _safeDate(ts);
    if (date != null) {
      return '${date.day}/${date.month}/${date.year} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    }
    return ts?.toString() ?? 'N/A';
  }

  Widget _buildTagList(List tags, Color innerBoxBg, Color glassBorder) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ...tags.map(
          (t) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: innerBoxBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: glassBorder),
            ),
            child: Text(
              t.toString(),
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRemovableItem(String token, Color innerBoxBg, Color glassBorder) {
    final displayName = _menuItemMap[token] ?? token;
    return Container(
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayName,
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (_menuItemMap.containsKey(token) && token != displayName) ...[
                  const SizedBox(height: 2),
                  Text(
                    'ID: $token',
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontSize: 10,
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            icon: Icon(
              Icons.delete_outline,
              color: Theme.of(context).hintColor,
              size: 20,
            ),
            onPressed: () {
              final itemNames = _stringList(_selectedPromoData['itemNames']);
              final itemIds = _stringList(
                _selectedPromoData['itemIds'] ??
                    _selectedPromoData['targetItemIds'],
              );
              itemNames.remove(token);
              itemNames.remove(displayName);
              itemIds.remove(token);
              itemIds.removeWhere(
                (id) => _menuItemMap[id] == token || id == token,
              );

              if (_selectedCategory == 'combos') {
                _updateProperty('itemIds', itemIds);
                if (_selectedPromoData.containsKey('itemNames')) {
                  _updateProperty('itemNames', itemNames);
                }
              } else {
                _updateProperty('targetItemIds', itemIds);
                if (_selectedPromoData.containsKey('itemNames')) {
                  _updateProperty('itemNames', itemNames);
                }
              }
            },
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }

  Widget _buildAddBtn(String label, Color primaryColor) {
    return InkWell(
      onTap: _showItemPicker,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(
            color: primaryColor.withValues(alpha: 0.3),
            width: 2,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: primaryColor,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  void _showItemPicker() async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final filterBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _PromotionItemPickerDialog(
        filterBranchIds: filterBranchIds,
      ),
    );

    if (selected != null && _selectedPromoId != null && mounted) {
      final id = selected['id']?.toString() ?? '';
      final name = selected['name']?.toString() ?? '';
      if (id.isEmpty && name.isEmpty) return;

      final currentItemIds = _stringList(
        _selectedPromoData['itemIds'] ?? _selectedPromoData['targetItemIds'],
      );
      final currentItemNames = _stringList(_selectedPromoData['itemNames']);

      if (!currentItemIds.contains(id) && !currentItemNames.contains(name)) {
        if (id.isNotEmpty) currentItemIds.add(id);
        if (name.isNotEmpty) currentItemNames.add(name);

        if (_selectedCategory == 'combos') {
          _updateProperty('itemIds', currentItemIds);
          _updateProperty('itemNames', currentItemNames);
        } else {
          _updateProperty('targetItemIds', currentItemIds);
          _updateProperty('itemNames', currentItemNames);
        }
      }
    }
  }

  Widget _buildRemovableCategory(
    String categoryId,
    Color innerBoxBg,
    Color glassBorder,
  ) {
    final categoryName = _categoryMap[categoryId] ?? categoryId;
    return Container(
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.category_outlined,
              color: Theme.of(context).colorScheme.primary,
              size: 16,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  categoryName,
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (categoryName != categoryId) ...[
                  const SizedBox(height: 2),
                  Text(
                    'ID: $categoryId',
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontSize: 10,
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            icon: Icon(
              Icons.delete_outline,
              color: Theme.of(context).hintColor,
              size: 20,
            ),
            onPressed: () {
              final cats = _stringList(_selectedPromoData['targetCategoryIds']);
              cats.remove(categoryId);
              _updateProperty('targetCategoryIds', cats);
            },
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }

  Widget _buildAddCategoryBtn(String label, Color primaryColor) {
    return InkWell(
      onTap: _showCategoryPicker,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(
            color: primaryColor.withValues(alpha: 0.3),
            width: 2,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: primaryColor,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  void _showCategoryPicker() async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final filterBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _PromotionCategoryPickerDialog(
        filterBranchIds: filterBranchIds,
      ),
    );

    if (selected != null && _selectedPromoId != null && mounted) {
      final id = selected['id']?.toString() ?? '';
      if (id.isEmpty) return;
      final cats = _stringList(_selectedPromoData['targetCategoryIds']);
      if (!cats.contains(id)) {
        cats.add(id);
        _updateProperty('targetCategoryIds', cats);
      }
    }
  }

  Widget _buildPricingField(
    String label,
    TextEditingController controller,
    Color innerBoxBg,
    Color glassBorder,
    Color primaryColor, {
    required Function(String) onSaved,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: Theme.of(context).hintColor,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            style: TextStyle(
              color: Theme.of(context).textTheme.bodyLarge?.color,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
            decoration: InputDecoration(
              prefixText: 'QAR ',
              prefixStyle: TextStyle(
                color: primaryColor,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
              filled: true,
              fillColor: innerBoxBg,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: glassBorder),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: glassBorder),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: primaryColor, width: 2),
              ),
              isDense: true,
              contentPadding: const EdgeInsets.all(16),
            ),
            onSubmitted: onSaved,
            onEditingComplete: () => onSaved(controller.text),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleField(
    String label,
    bool value,
    Function(bool) onChanged,
    Color primaryColor,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              color: Theme.of(context).textTheme.bodyLarge?.color,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          Switch(value: value, onChanged: onChanged, activeColor: primaryColor),
        ],
      ),
    );
  }

  Widget _buildEditorFooter(
    bool isSuperAdmin,
    List<String> userAssignedBranches,
    Color primaryColor, {
    bool compactLayout = false,
  }) {
    final buttonHeight = compactLayout ? 48.0 : 56.0;
    final buttonRadius = compactLayout ? 12.0 : 16.0;
    final buttonFontSize = compactLayout ? 14.0 : 16.0;
    final saveButton = ElevatedButton(
      onPressed: () async {
        if (_selectedPromoId == null) return;
        final validationMessage = _validateCampaignInputs();
        if (validationMessage != null) {
          _showSnack(validationMessage, isError: true);
          return;
        }

        final nameField = _selectedCategory == 'coupons' ? 'title' : 'name';
        final Map<String, dynamic> updates = {
          nameField: _nameController.text,
          if (_selectedCategory == 'coupons')
            'title_ar': _nameArController.text,
          if (_selectedCategory != 'coupons') 'nameAr': _nameArController.text,
          'description': _descController.text,
          if (_selectedCategory == 'coupons')
            'description_ar': _descArController.text,
          if (_selectedCategory != 'coupons')
            'descriptionAr': _descArController.text,
          if (_selectedCategory == 'coupons') 'code': _codeController.text,
          if (_selectedCategory == 'combos')
            'comboPrice': double.tryParse(_valueController.text) ?? 0.0,
          if (_selectedCategory == 'sales')
            'discountValue': double.tryParse(_valueController.text) ?? 0.0,
          if (_selectedCategory == 'coupons')
            'value': double.tryParse(_valueController.text) ?? 0.0,
          if (_selectedCategory == 'coupons')
            'min_subtotal': double.tryParse(_minSubtotalController.text) ?? 0.0,
          if (_selectedCategory != 'coupons')
            'minOrderValue':
                double.tryParse(_minSubtotalController.text) ?? 0.0,
          if (_selectedCategory == 'coupons')
            'max_discount': double.tryParse(_maxDiscountController.text) ?? 0.0,
          if (_selectedCategory != 'coupons')
            'maxDiscountCap':
                double.tryParse(_maxDiscountController.text) ?? 0.0,
          'maxUsesPerUser': int.tryParse(_maxUsesController.text) ?? 0,
          'priority': int.tryParse(_priorityController.text) ?? 0,
          'active': _selectedPromoData['active'] ?? true,
          'isActive': _selectedPromoData['isActive'] ?? true,
          if (_selectedCategory == 'sales')
            'discountType': _selectedPromoData['discountType'] ?? 'percentage',
          if (_selectedCategory == 'sales')
            'targetType':
                _selectedPromoData['targetType'] ?? _targetTypeController.text,
          if (_selectedCategory == 'sales')
            'imageUrl': _imageUrlController.text,
          if (_selectedCategory == 'sales')
            'stackableWithCoupons':
                _selectedPromoData['stackableWithCoupons'] ?? false,
          if (_selectedCategory == 'combos')
            'isLimitedTime': _selectedPromoData['isLimitedTime'] ?? false,
          if (_selectedCategory == 'coupons')
            'type': _selectedPromoData['type'] ?? 'percentage',
          if (_selectedCategory == 'sales' || _selectedCategory == 'combos')
            'startDate': _selectedPromoData['startDate'] ??
                _selectedPromoData['valid_from'],
          if (_selectedCategory == 'sales' || _selectedCategory == 'combos')
            'endDate': _selectedPromoData['endDate'] ??
                _selectedPromoData['valid_until'],
          if (_selectedCategory == 'coupons')
            'valid_from': _selectedPromoData['valid_from'] ??
                _selectedPromoData['startDate'],
          if (_selectedCategory == 'coupons')
            'valid_until': _selectedPromoData['valid_until'] ??
                _selectedPromoData['endDate'],
          'branchIds': _editingBranchIds,
          'lastUpdated': FieldValue.serverTimestamp(),
        };

        // Branch Assignment RBAC
        if (isSuperAdmin) {
          updates['branchIds'] = _editingBranchIds;
        } else {
          if (userAssignedBranches.isNotEmpty && (_editingBranchIds.isEmpty)) {
            updates['branchIds'] = userAssignedBranches;
          } else {
            updates['branchIds'] = _editingBranchIds;
          }
        }

        final proposedData = Map<String, dynamic>.from(_selectedPromoData)
          ..addAll(updates);
        final comboBlock = await _comboAvailabilityBlockReason(proposedData);
        if (comboBlock != null) {
          _showSnack(comboBlock, isError: true);
          return;
        }

        if (mounted) setState(() => _isSaving = true);
        try {
          final collection = _collectionForSelectedCategory();
          await FirebaseFirestore.instance
              .collection(collection)
              .doc(_selectedPromoId)
              .update(updates);

          if (!mounted) return;
          setState(() {
            updates.forEach((key, value) {
              _selectedPromoData[key] = value;
            });
          });

          _showSnack('Campaign updates saved successfully');
        } catch (e) {
          _showSnack('Save failed: $e', isError: true);
        } finally {
          if (mounted) setState(() => _isSaving = false);
        }
      },
      style: ElevatedButton.styleFrom(
        backgroundColor: primaryColor,
        foregroundColor: Colors.white,
        minimumSize: Size(double.infinity, buttonHeight),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(buttonRadius),
        ),
        elevation: 0,
        shadowColor: Colors.transparent,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          'Save Campaign Updates',
          maxLines: 1,
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: buttonFontSize,
          ),
        ),
      ),
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(flex: 2, child: saveButton),
        SizedBox(width: compactLayout ? 10 : 14),
        Expanded(
          child: _buildSecondaryBtn(
            'Archive Campaign',
            () async {
              if (_selectedPromoId == null) return;
              String field =
                  _selectedCategory == 'coupons' ? 'active' : 'isActive';

              final confirm = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Archive Campaign?'),
                  content: const Text(
                    'This will hide the campaign from customers and move it to the Archived tab.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('CANCEL'),
                    ),
                    ElevatedButton(
                      onPressed: () => Navigator.pop(context, true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                      ),
                      child: const Text('ARCHIVE'),
                    ),
                  ],
                ),
              );

              if (confirm == true) {
                await _updateProperty(field, false);
                setState(() => _selectedPromoId = null);
                _showSnack('Campaign archived successfully');
              }
            },
            primaryColor,
            height: buttonHeight,
            radius: buttonRadius,
            fontSize: buttonFontSize,
          ),
        ),
      ],
    );
  }

  Widget _buildSecondaryBtn(
    String label,
    VoidCallback onTap,
    Color primaryColor, {
    double height = 56,
    double radius = 16,
    double fontSize = 16,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        height: height,
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark
              ? primaryColor.withValues(alpha: 0.14)
              : Colors.grey[100],
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: Theme.of(context).brightness == Brightness.dark
                ? primaryColor
                : Colors.transparent,
          ),
        ),
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              color: Theme.of(context).brightness == Brightness.dark
                  ? Colors.white
                  : Theme.of(context).hintColor,
              fontWeight: FontWeight.bold,
              fontSize: fontSize,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBranchMultiSelector(
    List<String> userAssignedBranches,
    Color primaryColor,
  ) {
    final bool allSelected = userAssignedBranches.isNotEmpty &&
        userAssignedBranches.every((id) => _editingBranchIds.contains(id));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Assigned Branches',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).hintColor,
              ),
            ),
            TextButton(
              onPressed: () {
                setState(() {
                  if (allSelected) {
                    _editingBranchIds.clear();
                  } else {
                    _editingBranchIds = List.from(userAssignedBranches);
                  }
                });
              },
              child: Text(
                allSelected ? 'CLEAR ALL' : 'SELECT ALL',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: primaryColor,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          width: double.infinity,
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF202124)
                : const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Theme.of(context).dividerColor),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ...userAssignedBranches.map((id) {
                final isSelected = _editingBranchIds.contains(id);
                final branchFilter = context.read<BranchFilterService>();
                final branchName = branchFilter.getBranchName(id);
                return FilterChip(
                  label: Text(
                    branchName,
                    style: TextStyle(
                      fontSize: 12,
                      color: isSelected
                          ? Colors.white
                          : Theme.of(context).textTheme.bodyLarge?.color,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  selected: isSelected,
                  onSelected: (val) {
                    setState(() {
                      if (val) {
                        if (!_editingBranchIds.contains(id)) {
                          _editingBranchIds.add(id);
                        }
                      } else {
                        _editingBranchIds.remove(id);
                      }
                    });
                  },
                  selectedColor: primaryColor,
                  backgroundColor: Theme.of(context).cardColor,
                  checkmarkColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                );
              }),
            ],
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  SEARCHABLE PROMOTION ITEM PICKER MODAL DIALOG
// ═══════════════════════════════════════════════════════════════════════════
class _PromotionItemPickerDialog extends StatefulWidget {
  final List<String> filterBranchIds;

  const _PromotionItemPickerDialog({required this.filterBranchIds});

  @override
  State<_PromotionItemPickerDialog> createState() =>
      _PromotionItemPickerDialogState();
}

class _PromotionItemPickerDialogState
    extends State<_PromotionItemPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _selectedCategory = 'all';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final userScope = context.read<UserScopeService>();

    final itemStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuItems),
      branchIds: widget.filterBranchIds,
      isSuperAdmin: (userScope.isSuperAdmin || userScope.isDevAdmin) &&
          widget.filterBranchIds.isEmpty,
      operation: 'Promotions item picker',
    );

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: isDark ? const Color(0xFF2B2D30) : Colors.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: Container(
        width: math.min(580.0, MediaQuery.sizeOf(context).width - 32),
        constraints: BoxConstraints(
          maxHeight: math.min(640.0, MediaQuery.sizeOf(context).height - 48),
        ),
        child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: itemStream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Center(
                  child: Text('Failed to load menu items. Please try again.'),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator()),
              );
            }

            final allDocs = snapshot.data!.docs;
            final categories = <String>{'all'};
            for (final doc in allDocs) {
              final cat = (doc.data()['category'] ?? '').toString().trim();
              if (cat.isNotEmpty) categories.add(cat);
            }

            final query = _searchCtrl.text.trim().toLowerCase();
            final filtered = allDocs.where((doc) {
              final data = doc.data();
              if (_selectedCategory != 'all') {
                final cat = (data['category'] ?? '').toString().trim();
                if (cat.toLowerCase() != _selectedCategory.toLowerCase()) {
                  return false;
                }
              }
              if (query.isEmpty) return true;
              final name = (data['name'] ?? '').toString().toLowerCase();
              final sku = (data['sku'] ?? '').toString().toLowerCase();
              final barcode = (data['barcode'] ?? '').toString().toLowerCase();
              final category = (data['category'] ?? '').toString().toLowerCase();
              return name.contains(query) ||
                  sku.contains(query) ||
                  barcode.contains(query) ||
                  category.contains(query);
            }).toList();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 14, 12),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.restaurant_menu,
                          color: primary,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Select Menu Item',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Choose a dish to add to this promotion bundle',
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.textTheme.bodySmall?.color,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),

                // Search Bar
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: TextField(
                    controller: _searchCtrl,
                    autofocus: true,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Search dish name, category, SKU...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {});
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: isDark
                          ? const Color(0xFF1E1F22)
                          : const Color(0xFFF1F3F4),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                    ),
                  ),
                ),

                // Category Chips
                if (categories.length > 2)
                  SizedBox(
                    height: 36,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: categories.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (context, idx) {
                        final cat = categories.elementAt(idx);
                        final isSelected =
                            _selectedCategory.toLowerCase() == cat.toLowerCase();
                        return ChoiceChip(
                          label: Text(
                            cat == 'all' ? 'All Dishes' : cat,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: isSelected
                                  ? Colors.white
                                  : (isDark ? Colors.white70 : Colors.black87),
                            ),
                          ),
                          selected: isSelected,
                          selectedColor: primary,
                          backgroundColor: isDark
                              ? const Color(0xFF1E1F22)
                              : const Color(0xFFE8EAED),
                          onSelected: (val) {
                            if (val) {
                              setState(() => _selectedCategory = cat);
                            }
                          },
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        );
                      },
                    ),
                  ),

                const SizedBox(height: 6),

                // Results List
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.search_off_rounded,
                                size: 48,
                                color: theme.disabledColor,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'No matching dishes found',
                                style: TextStyle(
                                  color: theme.textTheme.bodySmall?.color,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 6),
                          itemBuilder: (context, idx) {
                            final doc = filtered[idx];
                            final data = doc.data();
                            final name =
                                (data['name'] ?? 'Unnamed item').toString();
                            final category =
                                (data['category'] ?? '').toString();
                            final price =
                                (data['price'] as num?)?.toDouble() ?? 0.0;

                            return Material(
                              color: isDark
                                  ? const Color(0xFF1E1F22)
                                  : const Color(0xFFF8F9FA),
                              borderRadius: BorderRadius.circular(12),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => Navigator.pop(context, {
                                  'id': doc.id,
                                  'name': name,
                                  'price': price,
                                }),
                                child: Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isDark
                                          ? const Color(0xFF3C4043)
                                          : const Color(0xFFE0E0E0),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: primary.withValues(alpha: 0.12),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Icon(
                                          Icons.restaurant,
                                          size: 16,
                                          color: primary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              name,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(height: 4),
                                            Row(
                                              children: [
                                                if (category.isNotEmpty) ...[
                                                  Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 1.5,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: isDark
                                                          ? const Color(0xFF303134)
                                                          : const Color(0xFFE8EAED),
                                                      borderRadius:
                                                          BorderRadius.circular(4),
                                                    ),
                                                    child: Text(
                                                      category,
                                                      style: TextStyle(
                                                        fontSize: 10,
                                                        color: theme.textTheme
                                                            .bodySmall?.color,
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 8),
                                                ],
                                                Text(
                                                  'QAR ${price.toStringAsFixed(2)}',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: theme.textTheme
                                                        .bodySmall?.color,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Icon(
                                        Icons.add_circle_outline,
                                        size: 20,
                                        color: primary,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  SEARCHABLE PROMOTION CATEGORY PICKER MODAL DIALOG
// ═══════════════════════════════════════════════════════════════════════════
class _PromotionCategoryPickerDialog extends StatefulWidget {
  final List<String> filterBranchIds;

  const _PromotionCategoryPickerDialog({required this.filterBranchIds});

  @override
  State<_PromotionCategoryPickerDialog> createState() =>
      _PromotionCategoryPickerDialogState();
}

class _PromotionCategoryPickerDialogState
    extends State<_PromotionCategoryPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final userScope = context.read<UserScopeService>();

    final categoryStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuCategories),
      branchIds: widget.filterBranchIds,
      isSuperAdmin: (userScope.isSuperAdmin || userScope.isDevAdmin) &&
          widget.filterBranchIds.isEmpty,
      operation: 'Promotions category picker',
    );

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: isDark ? const Color(0xFF2B2D30) : Colors.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: Container(
        width: math.min(520.0, MediaQuery.sizeOf(context).width - 32),
        constraints: BoxConstraints(
          maxHeight: math.min(600.0, MediaQuery.sizeOf(context).height - 48),
        ),
        child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: categoryStream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Center(
                  child:
                      const Text('Failed to load categories. Please try again.'),
                ),
              );
            }
            if (!snapshot.hasData) {
              return const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator()),
              );
            }

            final allDocs = snapshot.data!.docs;
            final query = _searchCtrl.text.trim().toLowerCase();
            final filtered = allDocs.where((doc) {
              final data = doc.data();
              if (query.isEmpty) return true;
              final name = (data['name'] ?? '').toString().toLowerCase();
              return name.contains(query);
            }).toList();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 14, 12),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.category_outlined,
                          color: primary,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Select Target Category',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Apply discount to all dishes in this category',
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.textTheme.bodySmall?.color,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),

                // Search Bar
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: TextField(
                    controller: _searchCtrl,
                    autofocus: true,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Search category name...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {});
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: isDark
                          ? const Color(0xFF1E1F22)
                          : const Color(0xFFF1F3F4),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 6),

                // Results List
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.search_off_rounded,
                                size: 48,
                                color: theme.disabledColor,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'No matching categories found',
                                style: TextStyle(
                                  color: theme.textTheme.bodySmall?.color,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 6),
                          itemBuilder: (context, idx) {
                            final doc = filtered[idx];
                            final data = doc.data();
                            final name =
                                (data['name'] ?? 'Unnamed category').toString();

                            return Material(
                              color: isDark
                                  ? const Color(0xFF1E1F22)
                                  : const Color(0xFFF8F9FA),
                              borderRadius: BorderRadius.circular(12),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => Navigator.pop(context, {
                                  'id': doc.id,
                                  'name': name,
                                }),
                                child: Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isDark
                                          ? const Color(0xFF3C4043)
                                          : const Color(0xFFE0E0E0),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: primary.withValues(alpha: 0.12),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Icon(
                                          Icons.category,
                                          size: 16,
                                          color: primary,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              name,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'ID: ${doc.id}',
                                              style: TextStyle(
                                                fontSize: 10,
                                                color: theme.textTheme
                                                    .bodySmall?.color,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Icon(
                                        Icons.add_circle_outline,
                                        size: 20,
                                        color: primary,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
