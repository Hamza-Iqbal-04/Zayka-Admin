import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../Models/promo_models.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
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

  static const List<Map<String, String>> _scopeChannels = [
    {'key': 'direct_web', 'label': 'Web & App'},
    {'key': 'pos', 'label': 'POS'},
    {'key': 'kiosk', 'label': 'Kiosk'},
    {'key': 'talabat', 'label': 'Talabat'},
    {'key': 'keeta', 'label': 'Keeta'},
    {'key': 'snoonu', 'label': 'Snoonu'},
  ];

  static const List<Map<String, String>> _comboAvailabilityChannels = [
    {'key': 'pos', 'label': 'POS'},
    {'key': 'web', 'label': 'Web & App'},
    {'key': 'kiosk', 'label': 'Kiosk'},
    {'key': 'talabat', 'label': 'Talabat'},
    {'key': 'keeta', 'label': 'Keeta'},
    {'key': 'snoonu', 'label': 'Snoonu'},
  ];

  static const List<String> _monthAbbr = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _selectedCategory = 'combos'; // combos, sales, coupons
  String _selectedFilter = 'Active'; // Active, Scheduled, Archived
  String? _selectedPromoId;
  Map<String, dynamic>? _selectedPromoData;
  List<String> _editingBranchIds = [];
  bool _isDirty = false;
  final TextEditingController _searchController = TextEditingController();

  // Editor Controllers (split cleanly per category to avoid collisions)
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _nameArController = TextEditingController();
  final TextEditingController _descController = TextEditingController();
  final TextEditingController _descArController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _valueController = TextEditingController();
  final TextEditingController _minSubtotalController = TextEditingController();
  final TextEditingController _maxDiscountController = TextEditingController();
  final TextEditingController _maxUsesPerUserController =
      TextEditingController();
  final TextEditingController _maxUsesController = TextEditingController();
  final TextEditingController _maxQtyPerOrderController =
      TextEditingController();
  final TextEditingController _priorityController = TextEditingController();
  final TextEditingController _imageUrlController = TextEditingController();

  int _inventoryLimit = 100;
  int? _lastInventoryLimit;
  int _lastInventoryRawCount = 0;

  bool _isSaving = false;
  final Set<String> _togglingIds = {};

  // Stable stream references
  Stream<QuerySnapshot<Map<String, dynamic>>>? _orderKPIStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _comboKPIStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _saleKPIStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _couponKPIStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _inventoryStream;

  List<String>? _lastKPIBranchIds;
  bool? _lastKPIIsSuperAdmin;
  List<String>? _lastInventoryBranchIds;
  bool? _lastInventoryIsSuperAdmin;
  String? _lastInventoryCategory;

  // Name & price resolution caches + subscriptions
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _categoryCacheSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _menuItemCacheSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _branchCacheSub;
  Map<String, String> _categoryMap = {};
  Map<String, String> _menuItemMap = {};
  Map<String, double> _menuItemPriceMap = {};
  List<String> _allBranchIds = [];
  Map<String, String> _branchNameMap = {};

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
        _isDirty = false;
      });
    }
  }

  void _loadCaches() {
    // Menu Categories cache
    _categoryCacheSub = FirebaseFirestore.instance
        .collection(AppConstants.collectionMenuCategories)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        final map = <String, String>{};
        for (final doc in snap.docs) {
          final data = doc.data();
          map[doc.id] = (data['name'] ?? doc.id).toString();
        }
        setState(() => _categoryMap = map);
      },
      onError: (Object error) {
        debugPrint('PromotionsScreenLarge category cache error: $error');
      },
    );

    // Menu Items cache (names + prices for combo originalTotalPrice calc)
    _menuItemCacheSub = FirebaseFirestore.instance
        .collection(AppConstants.collectionMenuItems)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        final nameMap = <String, String>{};
        final priceMap = <String, double>{};
        for (final doc in snap.docs) {
          final data = doc.data();
          nameMap[doc.id] = (data['name'] ?? doc.id).toString();
          priceMap[doc.id] = _safeDouble(data['price']);
        }
        setState(() {
          _menuItemMap = nameMap;
          _menuItemPriceMap = priceMap;
        });
      },
      onError: (Object error) {
        debugPrint('PromotionsScreenLarge menu item cache error: $error');
      },
    );

    // Branches cache (so super-admins with empty userScope.branchIds can pick branches)
    _branchCacheSub = FirebaseFirestore.instance
        .collection(AppConstants.collectionBranch)
        .snapshots()
        .listen(
      (snap) {
        if (!mounted) return;
        final ids = <String>[];
        final names = <String, String>{};
        for (final doc in snap.docs) {
          final data = doc.data();
          final name = (data['name'] ?? doc.id).toString().trim();
          ids.add(doc.id);
          names[doc.id] = name.isNotEmpty ? name : doc.id;
        }
        ids.sort((a, b) => (names[a] ?? a).compareTo(names[b] ?? b));
        setState(() {
          _allBranchIds = ids;
          _branchNameMap = names;
        });
      },
      onError: (Object error) {
        debugPrint('PromotionsScreenLarge branch cache error: $error');
      },
    );
  }

  @override
  void dispose() {
    _categoryCacheSub?.cancel();
    _menuItemCacheSub?.cancel();
    _branchCacheSub?.cancel();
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
    _maxUsesPerUserController.dispose();
    _maxUsesController.dispose();
    _maxQtyPerOrderController.dispose();
    _priorityController.dispose();
    super.dispose();
  }

  String _collectionForSelectedCategory() {
    if (_selectedCategory == 'sales') return 'promoSales';
    if (_selectedCategory == 'coupons') return AppConstants.collectionCoupons;
    return 'combos';
  }

  String _activeFieldForSelectedCategory() =>
      _selectedCategory == 'coupons' ? 'active' : 'isActive';

  String _categoryLabel(String category) {
    switch (_normalizePromotionCategory(category)) {
      case 'combos':
        return 'Combo Deals';
      case 'coupons':
        return 'Coupons';
      case 'sales':
      default:
        return 'Promo Sales';
    }
  }

  static String _normalizeDiscountType(dynamic raw) {
    final normalized = (raw ?? 'percentage').toString().trim().toLowerCase();
    if (normalized == 'flat' || normalized == 'fixed') return 'fixed';
    return 'percentage';
  }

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
    double parsed = fallback;
    if (value is num) {
      parsed = value.toDouble();
    } else if (value is String) {
      parsed = double.tryParse(value.replaceAll(',', '').trim()) ?? fallback;
    }
    return parsed.isFinite ? parsed : fallback;
  }

  static int _safeInt(dynamic value, {int fallback = 0}) {
    if (value is num) return value.isFinite ? value.toInt() : fallback;
    if (value is String) {
      return int.tryParse(value.replaceAll(',', '').trim()) ?? fallback;
    }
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

  static Map<String, dynamic> _safeData(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  static bool _isValidHttpUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return true;
    final uri = Uri.tryParse(trimmed);
    return uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  static double _orderDiscountAmount(Map<String, dynamic> data) {
    final breakdown = data['discountBreakdown'];
    if (breakdown is Map) {
      double sum = 0;
      for (final v in breakdown.values) {
        sum += _safeDouble(v);
      }
      if (sum > 0 && sum.isFinite) return sum;
    }
    final base = math.max(
      _safeDouble(data['discount']),
      _safeDouble(data['discountAmount']),
    );
    final coupon = _safeDouble(data['couponDiscount']);
    final promo = _safeDouble(data['promoDiscount']);
    final components = coupon + promo;
    if (base > 0 && components > 0) {
      if ((base - components).abs() < 0.01 || base >= components) {
        return base.isFinite ? base : 0;
      }
      return components.isFinite ? components : 0;
    }
    final total = base + components;
    return total.isFinite ? total : 0;
  }

  static double _orderRevenueAmount(Map<String, dynamic> data) {
    final amt = _safeDouble(
      data['totalAmount'] ?? data['grandTotal'] ?? data['amount'],
    );
    return amt.isFinite && amt > 0 ? amt : 0;
  }

  static String? _uniqueCustomerKey(Map<String, dynamic> data) {
    final id = (data['customerId'] ?? data['userId'] ?? '').toString().trim();
    if (id.isNotEmpty) return 'id:$id';
    final rawPhone = (data['customerPhone'] ?? '').toString().trim();
    final phone = rawPhone.replaceAll(RegExp(r'\D+'), '');
    if (phone.isNotEmpty) return 'ph:$phone';
    final name = (data['customerName'] ?? '').toString().trim().toLowerCase();
    if (name.isNotEmpty &&
        name != 'guest' &&
        name != 'walk-in' &&
        name != 'walk in') {
      return 'nm:$name';
    }
    return null;
  }

  static bool _isCampaignActiveAt(
    Map<String, dynamic> data, {
    required bool isCoupon,
    required bool isCombo,
    required DateTime now,
  }) {
    final statusField = isCoupon ? 'active' : 'isActive';
    if (!_safeBool(data[statusField], fallback: false)) return false;
    if (isCombo && !_safeBool(data['isLimitedTime'], fallback: false)) {
      return true;
    }
    final startTime = _safeDate(data['valid_from'] ?? data['startDate']);
    final endTime = _safeDate(data['valid_until'] ?? data['endDate']);
    final started = startTime == null || !startTime.isAfter(now);
    final notEnded = endTime == null || !endTime.isBefore(now);
    return started && notEnded;
  }

  static bool _isCampaignScheduledAt(
    Map<String, dynamic> data, {
    required bool isCoupon,
    required bool isCombo,
    required DateTime now,
  }) {
    final statusField = isCoupon ? 'active' : 'isActive';
    if (!_safeBool(data[statusField], fallback: false)) return false;
    if (isCombo && !_safeBool(data['isLimitedTime'], fallback: false)) {
      return false;
    }
    final startTime = _safeDate(data['valid_from'] ?? data['startDate']);
    final endTime = _safeDate(data['valid_until'] ?? data['endDate']);
    final notExpired = endTime == null || !endTime.isBefore(now);
    return startTime != null && startTime.isAfter(now) && notExpired;
  }

  static bool _isCampaignArchivedAt(
    Map<String, dynamic> data, {
    required bool isCoupon,
    required bool isCombo,
    required DateTime now,
  }) {
    final statusField = isCoupon ? 'active' : 'isActive';
    if (!_safeBool(data[statusField], fallback: false)) return true;
    if (isCombo && !_safeBool(data['isLimitedTime'], fallback: false)) {
      return false;
    }
    final endTime = _safeDate(data['valid_until'] ?? data['endDate']);
    return endTime != null && endTime.isBefore(now);
  }

  static String _formatShortDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')} ${_monthAbbr[date.month - 1]}';

  bool _matchesBranchScope(Map<String, dynamic> data, List<String> branchIds) {
    if (branchIds.isEmpty) return true;
    final docBranches = _stringList(data['branchIds'] ?? data['branchids']);
    if (docBranches.isEmpty) return true;
    return docBranches.any(branchIds.contains);
  }

  double _calculateOriginalComboPrice(List<String> itemIds) {
    double sum = 0;
    for (final id in itemIds) {
      sum += _menuItemPriceMap[id] ?? 0;
    }
    return sum.isFinite ? sum : 0;
  }

  String _getBranchDisplayName(String branchId) {
    final cached = _branchNameMap[branchId];
    if (cached != null && cached.isNotEmpty) return cached;
    return context.read<BranchFilterService>().getBranchName(branchId);
  }

  bool _canEditPromotions(UserScopeService userScope) {
    return userScope.isSuperAdmin ||
        userScope.isDevAdmin ||
        userScope.can(Permissions.canManagePromotions);
  }

  String? _validateCampaignData(
    Map<String, dynamic> data, {
    required String category,
  }) {
    final name = (data[category == 'coupons' ? 'title' : 'name'] ?? '')
        .toString()
        .trim();
    if (name.isEmpty && category != 'coupons') {
      return 'Campaign name is required.';
    }
    if (category == 'coupons') {
      final code = (data['code'] ?? '').toString().trim().toUpperCase();
      if (code.isEmpty) return 'Coupon code is required.';
      if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(code)) {
        return 'Coupon code can only contain letters, numbers, _ and -.';
      }
    }

    final rawValue = category == 'combos'
        ? data['comboPrice']
        : (category == 'sales' ? data['discountValue'] : data['value']);
    final value = _safeDouble(rawValue, fallback: double.nan);
    if (!value.isFinite || value < 0) {
      return 'Discount or price must be a valid non-negative number.';
    }
    if (category != 'combos') {
      final type = _normalizeDiscountType(
        category == 'sales' ? data['discountType'] : data['type'],
      );
      if (type == 'percentage' && value > 100) {
        return 'Percentage discounts cannot be more than 100%.';
      }
    }
    final isDateApplicable = category != 'combos' ||
        _safeBool(data['isLimitedTime'], fallback: false);
    if (isDateApplicable) {
      final start = _safeDate(data['startDate'] ?? data['valid_from']);
      final end = _safeDate(data['endDate'] ?? data['valid_until']);
      if (start != null && end != null && end.isBefore(start)) {
        return 'End date cannot be before start date.';
      }
    }
    return null;
  }

  String? _validateCampaignInputs() {
    final data = _selectedPromoData;
    if (data == null) return 'No campaign selected.';
    final name = _nameController.text.trim();
    if (name.isEmpty) return 'Campaign name is required.';
    if (_selectedCategory == 'coupons') {
      final code = _codeController.text.trim().toUpperCase();
      if (code.isEmpty) return 'Coupon code is required.';
      if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(code)) {
        return 'Coupon code can only contain letters, numbers, _ and -.';
      }
    }

    final value = _safeDouble(_valueController.text, fallback: double.nan);
    if (!value.isFinite || value < 0) {
      return 'Discount or price must be a valid non-negative number.';
    }
    if (_selectedCategory != 'combos') {
      final type = _normalizeDiscountType(
        _selectedCategory == 'sales' ? data['discountType'] : data['type'],
      );
      if (type == 'percentage' && value > 100) {
        return 'Percentage discounts cannot be more than 100%.';
      }
    }

    final minSub =
        _safeDouble(_minSubtotalController.text, fallback: double.nan);
    final maxDisc =
        _safeDouble(_maxDiscountController.text, fallback: double.nan);
    if ((_minSubtotalController.text.trim().isNotEmpty &&
            (!minSub.isFinite || minSub < 0)) ||
        (_maxDiscountController.text.trim().isNotEmpty &&
            (!maxDisc.isFinite || maxDisc < 0))) {
      return 'Minimum subtotal and max discount must be valid non-negative numbers.';
    }

    if (_selectedCategory == 'coupons') {
      if (_maxUsesPerUserController.text.trim().isNotEmpty &&
          _safeInt(_maxUsesPerUserController.text, fallback: -1) < 0) {
        return 'Max uses per user cannot be negative.';
      }
      if (_maxUsesController.text.trim().isNotEmpty &&
          _safeInt(_maxUsesController.text, fallback: -1) < 0) {
        return 'Total max uses cannot be negative.';
      }
    } else if (_selectedCategory == 'combos') {
      if (_maxQtyPerOrderController.text.trim().isNotEmpty &&
          _safeInt(_maxQtyPerOrderController.text, fallback: -1) < 1) {
        return 'Max quantity per order must be at least 1.';
      }
    } else if (_selectedCategory == 'sales') {
      if (_priorityController.text.trim().isNotEmpty &&
          _safeInt(_priorityController.text, fallback: -1) < 0) {
        return 'Priority cannot be negative.';
      }
    }

    if (_selectedCategory == 'sales' || _selectedCategory == 'combos') {
      if (!_isValidHttpUrl(_imageUrlController.text)) {
        return 'Image URL must be a valid http:// or https:// URL.';
      }
    }

    final isDateApplicable = _selectedCategory != 'combos' ||
        _safeBool(data['isLimitedTime'], fallback: false);
    if (isDateApplicable) {
      final start = _safeDate(data['startDate'] ?? data['valid_from']);
      final end = _safeDate(data['endDate'] ?? data['valid_until']);
      if (start != null && end != null && end.isBefore(start)) {
        return 'End date cannot be before start date.';
      }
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

  Future<bool> _confirmDiscardChanges() async {
    if (!_isDirty) return true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved Changes'),
        content: const Text(
          'You have unsaved edits in the campaign editor. Discard them?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('KEEP EDITING'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('DISCARD'),
          ),
        ],
      ),
    );
    return discard == true;
  }

  void _loadPromoData(Map<String, dynamic> rawData) {
    final data = Map<String, dynamic>.from(rawData);
    if (_selectedCategory == 'coupons') {
      data['type'] = _normalizeDiscountType(data['type']);
      data['active'] = _safeBool(data['active'], fallback: false);
    } else if (_selectedCategory == 'sales') {
      data['discountType'] = _normalizeDiscountType(data['discountType']);
      data['isActive'] = _safeBool(data['isActive'], fallback: false);
    } else {
      data['isActive'] = _safeBool(data['isActive'], fallback: false);
    }

    _selectedPromoData = data;
    _nameController.text = (data['name'] ?? data['title'] ?? '').toString();
    _nameArController.text =
        (data['nameAr'] ?? data['title_ar'] ?? '').toString();
    _descController.text = (data['description'] ?? '').toString();
    _descArController.text =
        (data['description_ar'] ?? data['descriptionAr'] ?? '').toString();
    _codeController.text = (data['code'] ?? '').toString().trim().toUpperCase();
    _valueController.text =
        (data['value'] ?? data['discountValue'] ?? data['comboPrice'] ?? 0)
            .toString();
    _minSubtotalController.text =
        (data['min_subtotal'] ?? data['minOrderValue'] ?? 0).toString();
    _maxDiscountController.text =
        (data['max_discount'] ?? data['maxDiscountCap'] ?? 0).toString();
    _maxUsesPerUserController.text = data['maxUsesPerUser']?.toString() ?? '';
    _maxUsesController.text = data['maxUses']?.toString() ?? '';
    _maxQtyPerOrderController.text =
        data['maxQuantityPerOrder']?.toString() ?? '';
    _priorityController.text = (data['priority']?.toString() ?? '0');
    _imageUrlController.text = (data['imageUrl'] ?? '').toString();
    _editingBranchIds = _stringList(data['branchIds'] ?? data['branchids']);
    _isDirty = false;
  }

  Map<String, dynamic> _stripFieldValues(Map<String, dynamic> input) {
    final clean = <String, dynamic>{};
    input.forEach((key, value) {
      if (value is! FieldValue) {
        clean[key] = value;
      }
    });
    return clean;
  }

  Future<bool> _updateProperties(Map<String, dynamic> updates) async {
    final promoId = _selectedPromoId;
    final currentData = _selectedPromoData;
    if (promoId == null || currentData == null || _isSaving) return false;
    final userScope = context.read<UserScopeService>();
    if (!_canEditPromotions(userScope)) {
      _showSnack('You do not have permission to edit promotions.', isError: true);
      return false;
    }

    final activeField = _activeFieldForSelectedCategory();
    if (updates[activeField] == true) {
      final merged = Map<String, dynamic>.from(currentData)..addAll(updates);
      final validationError = _validateCampaignData(
        merged,
        category: _selectedCategory,
      );
      if (validationError != null) {
        _showSnack(validationError, isError: true);
        return false;
      }
      final blockReason = await _comboAvailabilityBlockReason(merged);
      if (!mounted) return false;
      if (blockReason != null) {
        _showSnack(blockReason, isError: true);
        return false;
      }
    }

    final collection = _collectionForSelectedCategory();
    final payload = Map<String, dynamic>.from(updates)
      ..['lastUpdated'] = FieldValue.serverTimestamp();
    final localUpdates = _stripFieldValues(updates);

    if (mounted) setState(() => _isSaving = true);
    try {
      await FirebaseFirestore.instance
          .collection(collection)
          .doc(promoId)
          .update(payload);
      if (!mounted) return false;
      setState(() {
        final target = _selectedPromoData;
        if (_selectedPromoId == promoId && target != null) {
          target.addAll(localUpdates);
        }
      });
      return true;
    } catch (e) {
      _showSnack('Error updating campaign: $e', isError: true);
      return false;
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<bool> _updateProperty(String field, dynamic value) =>
      _updateProperties({field: value});

  void _forceRefreshStreams() {
    setState(() {
      _lastKPIBranchIds = null;
      _lastKPIIsSuperAdmin = null;
      _lastInventoryBranchIds = null;
      _lastInventoryIsSuperAdmin = null;
      _lastInventoryCategory = null;
      _lastInventoryLimit = null;
    });
  }

  void _updateKPIStreams(
    List<String> filterBranchIds, {
    required bool isSuperAdmin,
  }) {
    final bool branchIdsChanged = _lastKPIBranchIds == null ||
        _lastKPIBranchIds!.length != filterBranchIds.length ||
        !_lastKPIBranchIds!.every((id) => filterBranchIds.contains(id)) ||
        _lastKPIIsSuperAdmin != isSuperAdmin;

    if (branchIdsChanged) {
      if (!isSuperAdmin && filterBranchIds.isEmpty) {
        final empty = Stream<QuerySnapshot<Map<String, dynamic>>>.value(
          const SafeQuerySnapshot.empty(),
        );
        _orderKPIStream = empty;
        _comboKPIStream = empty;
        _saleKPIStream = empty;
        _couponKPIStream = empty;
      } else {
        final now = TimeUtils.nowQatar();
        final startOfPrior7Days =
            TimeUtils.restaurantDateTime(now.year, now.month, now.day)
                .subtract(const Duration(days: 13));
        final orderQuery = FirebaseFirestore.instance
            .collection(AppConstants.collectionOrders)
            .where(
              'timestamp',
              isGreaterThanOrEqualTo: Timestamp.fromDate(startOfPrior7Days),
            )
            .orderBy('timestamp', descending: true);
        _orderKPIStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: orderQuery,
          branchIds: filterBranchIds,
          isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
          sort: _sortDocsByTimestampDesc,
          operation: 'PromotionsScreenLarge.orderKPIStream',
        );
        _comboKPIStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: FirebaseFirestore.instance.collection('combos'),
          branchIds: filterBranchIds,
          isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
          filter: (doc) => _safeBool(doc.data()['isActive'], fallback: false),
          operation: 'PromotionsScreenLarge.comboKPIStream',
        );
        _saleKPIStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: FirebaseFirestore.instance.collection('promoSales'),
          branchIds: filterBranchIds,
          isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
          filter: (doc) => _safeBool(doc.data()['isActive'], fallback: false),
          operation: 'PromotionsScreenLarge.saleKPIStream',
        );
        _couponKPIStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: FirebaseFirestore.instance
              .collection(AppConstants.collectionCoupons),
          branchIds: filterBranchIds,
          isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
          filter: (doc) => _safeBool(doc.data()['active'], fallback: false),
          operation: 'PromotionsScreenLarge.couponKPIStream',
        );
      }

      _lastKPIBranchIds = List.from(filterBranchIds);
      _lastKPIIsSuperAdmin = isSuperAdmin;
    }
  }

  void _updateInventoryStream(
    List<String> filterBranchIds, {
    required bool isSuperAdmin,
  }) {
    final bool branchIdsChanged = _lastInventoryBranchIds == null ||
        _lastInventoryBranchIds!.length != filterBranchIds.length ||
        !_lastInventoryBranchIds!.every((id) => filterBranchIds.contains(id)) ||
        _lastInventoryIsSuperAdmin != isSuperAdmin;

    final bool categoryChanged = _lastInventoryCategory != _selectedCategory;
    final bool limitChanged = _lastInventoryLimit != _inventoryLimit;

    if (branchIdsChanged || categoryChanged || limitChanged) {
      if (!isSuperAdmin && filterBranchIds.isEmpty) {
        _inventoryStream = Stream<QuerySnapshot<Map<String, dynamic>>>.value(
          const SafeQuerySnapshot.empty(),
        );
      } else {
        final collection = _collectionForSelectedCategory();
        final baseQuery = FirebaseFirestore.instance
            .collection(collection)
            .limit(_inventoryLimit);
        _inventoryStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: baseQuery,
          branchIds: filterBranchIds,
          isSuperAdmin: isSuperAdmin && filterBranchIds.isEmpty,
          operation: 'PromotionsScreenLarge.inventoryStream',
        );
      }

      _lastInventoryBranchIds = List.from(filterBranchIds);
      _lastInventoryIsSuperAdmin = isSuperAdmin;
      _lastInventoryCategory = _selectedCategory;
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
    final userScope = context.read<UserScopeService>();
    if (!_canEditPromotions(userScope)) {
      _showSnack(
        'You do not have permission to create promotions.',
        isError: true,
      );
      return;
    }
    final targetCategory = _normalizePromotionCategory(category);
    if (!_guardCategory(targetCategory)) return;
    if (targetCategory != _selectedCategory) {
      setState(() {
        _selectedCategory = targetCategory;
        _selectedPromoId = null;
        _selectedPromoData = null;
        _isDirty = false;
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
      final userScope = context.read<UserScopeService>();
      if (!_canEditPromotions(userScope)) {
        _showSnack(
          'You do not have permission to edit promotions.',
          isError: true,
        );
        return;
      }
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
    final isSuperAdminScope = userScope.isSuperAdmin || userScope.isDevAdmin;
    final canEdit = _canEditPromotions(userScope);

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

    _updateKPIStreams(filterBranchIds, isSuperAdmin: isSuperAdminScope);
    _updateInventoryStream(filterBranchIds, isSuperAdmin: isSuperAdminScope);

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
            canEdit: canEdit,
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
                        canEdit: canEdit,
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
                  canEdit: canEdit,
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
    List<BoxShadow> premiumShadow, {
    required bool canEdit,
  }) {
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
          _isDirty = false;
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
                (v) async {
                  if (v == _selectedCategory) return;
                  if (!_guardCategory(v)) return;
                  final ok = await _confirmDiscardChanges();
                  if (!ok || !mounted) return;
                  setState(() {
                    _selectedCategory = v;
                    _selectedPromoId = null;
                    _selectedPromoData = null;
                    _isDirty = false;
                    _inventoryLimit = 100;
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
              final otherEnabledCategories = [
                'sales',
                'coupons',
                'combos',
              ]
                  .where((category) => category != _selectedCategory)
                  .where(_categoryEnabled)
                  .toList();
              final createActions = canEdit
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildCreateActionButton(
                          label: _createLabelForCategory(_selectedCategory),
                          icon: _createIconForCategory(_selectedCategory),
                          onPressed: () => launchCampaign(),
                          primaryColor: primaryColor,
                          showLabel: constraints.maxWidth >= 940,
                        ),
                        if (otherEnabledCategories.isNotEmpty) ...[
                          const SizedBox(width: 10),
                          _buildCreateTypeMenu(
                            categories: otherEnabledCategories,
                            primaryColor: primaryColor,
                            innerBoxBg: innerBoxBg,
                            glassBorder: glassBorder,
                          ),
                        ],
                      ],
                    )
                  : const SizedBox.shrink();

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
                    if (canEdit) ...[
                      const SizedBox(width: 14),
                      createActions,
                    ],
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
                      if (canEdit) ...[
                        const SizedBox(width: 12),
                        createActions,
                      ],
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
                hintText: 'Search campaigns (EN / AR / code)...',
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
          if (_searchController.text.isNotEmpty)
            IconButton(
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: Theme.of(context).hintColor,
              ),
              tooltip: 'Clear search',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () {
                _searchController.clear();
                setState(() {});
              },
            ),
        ],
      ),
    );
  }

  Widget _buildCreateTypeMenu({
    required List<String> categories,
    required Color primaryColor,
    required Color innerBoxBg,
    required Color glassBorder,
  }) {
    return PopupMenuButton<String>(
      tooltip: 'Create another promotion type',
      color: Theme.of(context).colorScheme.surface,
      onSelected: (category) => launchCampaign(category: category),
      itemBuilder: (context) {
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
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _orderKPIStream,
      builder: (context, orderSnapshot) {
        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _comboKPIStream,
          builder: (context, comboSnapshot) {
            return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _saleKPIStream,
              builder: (context, salesSnapshot) {
                return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: _couponKPIStream,
                  builder: (context, couponSnapshot) {
                    if (orderSnapshot.hasError ||
                        comboSnapshot.hasError ||
                        salesSnapshot.hasError ||
                        couponSnapshot.hasError) {
                      return _buildErrorCard(
                        'Unable to load promotion metrics.',
                        cardBg: cardBg,
                        glassBorder: glassBorder,
                        premiumShadow: premiumShadow,
                        primaryColor: primaryColor,
                      );
                    }

                    final isLoading =
                        (orderSnapshot.connectionState ==
                                ConnectionState.waiting &&
                            !orderSnapshot.hasData) ||
                        (comboSnapshot.connectionState ==
                                ConnectionState.waiting &&
                            !comboSnapshot.hasData) ||
                        (salesSnapshot.connectionState ==
                                ConnectionState.waiting &&
                            !salesSnapshot.hasData) ||
                        (couponSnapshot.connectionState ==
                                ConnectionState.waiting &&
                            !couponSnapshot.hasData);

                    final now = TimeUtils.nowQatar();
                    final startOfCurrent7Days = TimeUtils.restaurantDateTime(
                      now.year,
                      now.month,
                      now.day,
                    ).subtract(const Duration(days: 6));

                    bool hasBranch(Map<String, dynamic> docData) {
                      return _matchesBranchScope(docData, filterBranchIds);
                    }

                    int activePromos = 0;
                    activePromos += (comboSnapshot.data?.docs
                            .where((d) {
                              final data = _safeData(d.data());
                              return hasBranch(data) &&
                                  _isCampaignActiveAt(
                                    data,
                                    isCoupon: false,
                                    isCombo: true,
                                    now: now,
                                  );
                            })
                            .length ??
                        0);
                    activePromos += (salesSnapshot.data?.docs
                            .where((d) {
                              final data = _safeData(d.data());
                              return hasBranch(data) &&
                                  _isCampaignActiveAt(
                                    data,
                                    isCoupon: false,
                                    isCombo: false,
                                    now: now,
                                  );
                            })
                            .length ??
                        0);
                    activePromos += (couponSnapshot.data?.docs
                            .where((d) {
                              final data = _safeData(d.data());
                              return hasBranch(data) &&
                                  _isCampaignActiveAt(
                                    data,
                                    isCoupon: true,
                                    isCombo: false,
                                    now: now,
                                  );
                            })
                            .length ??
                        0);

                    double current7dRevenue = 0;
                    double prior7dRevenue = 0;
                    int ordersWithDiscount = 0;
                    int totalOrders = 0;
                    final Set<String> uniqueCustomers = {};

                    if (orderSnapshot.hasData) {
                      for (final doc in orderSnapshot.data!.docs) {
                        final data = _safeData(doc.data());
                        if (!AppConstants.isRevenueOrder(data)) continue;
                        final orderDate = _safeDate(data['timestamp']);
                        final isCurrentWindow = orderDate == null ||
                            !orderDate.isBefore(startOfCurrent7Days);
                        final discount = _orderDiscountAmount(data);
                        final revenue = _orderRevenueAmount(data);

                        if (isCurrentWindow) {
                          totalOrders++;
                          if (discount > 0) {
                            current7dRevenue += revenue;
                            ordersWithDiscount++;
                            final customerKey = _uniqueCustomerKey(data);
                            if (customerKey != null) {
                              uniqueCustomers.add(customerKey);
                            }
                          }
                        } else if (discount > 0) {
                          prior7dRevenue += revenue;
                        }
                      }
                    }

                    final double redemptionRate = totalOrders > 0
                        ? (ordersWithDiscount / totalOrders) * 100
                        : 0;
                    final String revenueTrend;
                    if (prior7dRevenue > 0) {
                      final deltaPct =
                          ((current7dRevenue - prior7dRevenue) /
                                  prior7dRevenue) *
                              100;
                      revenueTrend =
                          '${deltaPct >= 0 ? '+' : ''}${deltaPct.toStringAsFixed(1)}% vs prev 7d';
                    } else {
                      revenueTrend = 'Last 7 days';
                    }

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
                          value: isLoading
                              ? '—'
                              : CurrencyFormatter.format(current7dRevenue),
                          trend: isLoading ? 'Loading...' : revenueTrend,
                          icon: Icons.monetization_on,
                          color: primaryColor,
                          progress: current7dRevenue > 0 ? 0.86 : 0,
                        ),
                        LargeKpiMetric(
                          label: 'Active Campaigns',
                          value: isLoading ? '—' : activePromos.toString(),
                          trend: isLoading ? 'Loading...' : 'Live now',
                          icon: Icons.campaign,
                          color: Colors.blue,
                          progress:
                              (activePromos / 20).clamp(0.0, 1.0).toDouble(),
                        ),
                        LargeKpiMetric(
                          label: 'Redemption Rate',
                          value: isLoading
                              ? '—'
                              : '${redemptionRate.toStringAsFixed(1)}%',
                          trend: isLoading
                              ? 'Loading...'
                              : '$ordersWithDiscount uses (7d)',
                          icon: Icons.confirmation_number,
                          color: Colors.orange,
                          progress: totalOrders > 0
                              ? (ordersWithDiscount / totalOrders)
                                  .clamp(0.0, 1.0)
                                  .toDouble()
                              : 0,
                        ),
                        LargeKpiMetric(
                          label: 'Customer Reach',
                          value: isLoading
                              ? '—'
                              : uniqueCustomers.length.toString(),
                          trend: isLoading ? 'Loading...' : 'Unique users (7d)',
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

  Widget _buildErrorCard(
    String message, {
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    required Color primaryColor,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: Colors.red.shade400),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          TextButton.icon(
            onPressed: _forceRefreshStreams,
            icon: Icon(Icons.refresh_rounded, size: 18, color: primaryColor),
            label: Text('RETRY', style: TextStyle(color: primaryColor)),
          ),
        ],
      ),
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
    bool isDark, {
    required bool canEdit,
  }) {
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
          canEdit: canEdit,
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
    bool isDark, {
    required bool canEdit,
  }) {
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
                      '$_selectedFilter ${_categoryLabel(_selectedCategory)}',
                      style: TextStyle(
                        color: Theme.of(context).hintColor,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
                if (!canEdit)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'READ-ONLY',
                      style: TextStyle(
                        color: Colors.amber.shade800,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.8,
                      ),
                    ),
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
                    canEdit: canEdit,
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

  Widget _buildStreamedTable(
    List<String> filterBranchIds,
    Color primaryColor,
    bool isDark,
    Color innerBoxBg,
    Color glassBorder, {
    required bool canEdit,
  }) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _orderKPIStream,
      builder: (context, orderSnapshot) {
        final List<QueryDocumentSnapshot<Map<String, dynamic>>> allOrders =
            orderSnapshot.data?.docs ?? [];

        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _inventoryStream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 40,
                      color: Colors.red.shade400,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Failed to load campaigns. Please try again.',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    TextButton.icon(
                      onPressed: _forceRefreshStreams,
                      icon: Icon(Icons.refresh_rounded, color: primaryColor),
                      label: Text(
                        'RETRY',
                        style: TextStyle(color: primaryColor),
                      ),
                    ),
                  ],
                ),
              );
            }
            if (snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: CircularProgressIndicator(),
                ),
              );
            }
            if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
              _lastInventoryRawCount = 0;
              return _buildEmptyState();
            }

            final rawDocs = snapshot.data!.docs;
            _lastInventoryRawCount = rawDocs.length;
            var docs = rawDocs.toList();

            // Functional Search Filtering (EN + AR + code + desc)
            final keyword = _searchController.text.trim().toLowerCase();
            if (keyword.isNotEmpty) {
              docs = docs.where((doc) {
                final data = _safeData(doc.data());
                final name = (data['name'] ?? data['title'] ?? '')
                    .toString()
                    .toLowerCase();
                final nameAr = (data['nameAr'] ?? data['title_ar'] ?? '')
                    .toString()
                    .toLowerCase();
                final code = (data['code'] ?? '').toString().toLowerCase();
                final desc =
                    (data['description'] ?? '').toString().toLowerCase();
                final descAr =
                    (data['description_ar'] ?? data['descriptionAr'] ?? '')
                        .toString()
                        .toLowerCase();
                return name.contains(keyword) ||
                    nameAr.contains(keyword) ||
                    code.contains(keyword) ||
                    desc.contains(keyword) ||
                    descAr.contains(keyword);
              }).toList();
            }

            if (docs.isEmpty) return _buildEmptyState();

            // Status & Branch Filtering
            final now = TimeUtils.nowQatar();
            final isCoupon = _selectedCategory == 'coupons';
            final isCombo = _selectedCategory == 'combos';

            docs = docs.where((doc) {
              final data = _safeData(doc.data());
              if (filterBranchIds.isNotEmpty &&
                  !_matchesBranchScope(data, filterBranchIds)) {
                return false;
              }

              if (_selectedFilter == 'Scheduled') {
                return _isCampaignScheduledAt(
                  data,
                  isCoupon: isCoupon,
                  isCombo: isCombo,
                  now: now,
                );
              } else if (_selectedFilter == 'Active') {
                return _isCampaignActiveAt(
                  data,
                  isCoupon: isCoupon,
                  isCombo: isCombo,
                  now: now,
                );
              } else if (_selectedFilter == 'Archived') {
                return _isCampaignArchivedAt(
                  data,
                  isCoupon: isCoupon,
                  isCombo: isCombo,
                  now: now,
                );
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
                    canEdit: canEdit,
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
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> allOrders,
    Color glassBorder,
    Color primaryColor, {
    required bool canEdit,
  }) {
    final data = _safeData(doc.data());
    bool isActive = false;
    String title = '';
    String sub = '';
    String pricing = '';
    String savings = '';
    Color? savingsColor;
    double progress = 0.0;
    String impactLabel = '';
    String impactVal = '0';
    String duration = 'Permanent';

    if (_selectedCategory == 'combos') {
      isActive = _safeBool(data['isActive'], fallback: false);
      title = (data['name'] ?? 'Untitled Combo').toString().trim();
      if (title.isEmpty) title = 'Untitled Combo';
      sub = (data['description'] ?? '').toString().trim();
      final comboPrice = _safeDouble(data['comboPrice']);
      final originalTotalPrice = _safeDouble(data['originalTotalPrice']);
      pricing = CurrencyFormatter.format(comboPrice);
      final saved = originalTotalPrice - comboPrice;
      if (originalTotalPrice > 0) {
        if (saved > 0) {
          savings =
              '${(saved / originalTotalPrice * 100).toStringAsFixed(0)}% BUNDLE SAVINGS';
        } else if (saved == 0) {
          savings = 'NO BUNDLE DISCOUNT';
        } else {
          savings = 'ABOVE ITEM TOTAL';
          savingsColor = Colors.orange.shade700;
        }
      }
      impactLabel = 'REDEMPTIONS';
      final count = _safeInt(data['orderCount']);
      impactVal = formatCount(count);
      progress = (count / 100).clamp(0.0, 1.0);

      final startDate = _safeDate(data['startDate']);
      final endDate = _safeDate(data['endDate']);
      if (_safeBool(data['isLimitedTime'], fallback: false) &&
          startDate != null &&
          endDate != null) {
        duration =
            '${_formatShortDate(startDate)} - ${_formatShortDate(endDate)}';
      }
    } else if (_selectedCategory == 'sales') {
      isActive = _safeBool(data['isActive'], fallback: false);
      title = (data['name'] ?? 'Untitled Sale').toString().trim();
      if (title.isEmpty) title = 'Untitled Sale';
      final targetType = (data['targetType'] ?? 'all').toString();
      final discountType = _normalizeDiscountType(data['discountType']);
      final discountValue = _safeDouble(data['discountValue']);
      sub = 'Scope: ${targetType.replaceAll('_', ' ')}';
      pricing = discountType == 'percentage'
          ? '${discountValue.toStringAsFixed(discountValue % 1 == 0 ? 0 : 1)}% OFF'
          : 'QAR ${discountValue.toStringAsFixed(2)} OFF';
      savings =
          'MIN. QAR ${_safeDouble(data['minOrderValue']).toStringAsFixed(2)} ORDER';
      impactLabel = 'USAGES';

      int usages = _safeInt(data['usageCount'] ?? data['redemptions'] ?? 0);
      if (usages == 0) {
        final lowerTitle = title.toLowerCase();
        usages = allOrders.where((o) {
          final oData = _safeData(o.data());
          if (!AppConstants.isRevenueOrder(oData)) return false;
          final promoId = (oData['promoId'] ?? '').toString().trim();
          if (promoId.isNotEmpty && promoId == doc.id) return true;
          final promoName =
              (oData['promoName'] ?? '').toString().trim().toLowerCase();
          return lowerTitle.isNotEmpty &&
              promoName.isNotEmpty &&
              promoName == lowerTitle;
        }).length;
      }

      impactVal = formatCount(usages);
      progress = (usages / 100).clamp(0.0, 1.0);
      final startDate = _safeDate(data['startDate'] ?? data['valid_from']);
      final endDate = _safeDate(data['endDate'] ?? data['valid_until']);
      duration = startDate != null && endDate != null
          ? '${_formatShortDate(startDate)} - ${_formatShortDate(endDate)}'
          : 'Permanent';
    } else {
      isActive = _safeBool(data['active'], fallback: false);
      final rawCode = (data['code'] ?? '').toString().trim();
      title = rawCode.isNotEmpty ? rawCode.toUpperCase() : 'Untitled Coupon';
      sub = (data['title'] ?? '').toString().trim();
      final couponType = _normalizeDiscountType(data['type']);
      final couponValue = _safeDouble(data['value']);
      pricing = couponType == 'percentage'
          ? '${couponValue.toStringAsFixed(couponValue % 1 == 0 ? 0 : 1)}% OFF'
          : 'QAR ${couponValue.toStringAsFixed(2)} OFF';
      final perUser = _safeInt(data['maxUsesPerUser'], fallback: 1);
      savings = 'LIMIT $perUser PER USER';
      impactLabel = 'USES';

      int uses = _safeInt(
        data['usageCount'] ?? data['totalUses'] ?? data['redemptions'] ?? 0,
      );
      if (uses == 0 && rawCode.isNotEmpty) {
        final lowerCode = rawCode.toLowerCase();
        uses = allOrders.where((o) {
          final oData = _safeData(o.data());
          if (!AppConstants.isRevenueOrder(oData)) return false;
          final orderCode =
              (oData['couponCode'] ?? '').toString().trim().toLowerCase();
          return orderCode.isNotEmpty && orderCode == lowerCode;
        }).length;
      }

      impactVal = formatCount(uses);
      int max = _safeInt(data['maxUses'], fallback: 100);
      if (max <= 0) max = 1;
      progress = (uses / max).clamp(0.0, 1.0);

      final start = _safeDate(data['valid_from'] ?? data['startDate']);
      final end = _safeDate(data['valid_until'] ?? data['endDate']);
      if (start != null && end != null) {
        duration = '${_formatShortDate(start)} - ${_formatShortDate(end)}';
      }
    }

    final bool isSelected = _selectedPromoId == doc.id;

    return InkWell(
      onTap: () async {
        if (_selectedPromoId == doc.id) return;
        final discard = await _confirmDiscardChanges();
        if (!discard || !mounted) return;
        setState(() {
          _selectedPromoId = doc.id;
          _loadPromoData(data);
        });
      },
      child: Container(
        decoration: BoxDecoration(
          color: isSelected
              ? primaryColor.withValues(alpha: 0.05)
              : Colors.transparent,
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
              child: _buildPricingCell(
                pricing,
                savings,
                primaryColor,
                savingsColor: savingsColor,
              ),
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
              child: _buildStatusCell(
                isActive,
                doc,
                data,
                primaryColor,
                canEdit: canEdit,
              ),
            ),
            Expanded(flex: 6, child: _buildEditCell(doc, canEdit: canEdit)),
          ],
        ),
      ),
    );
  }

  String formatCount(int count) {
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}k';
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
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected
                  ? primaryColor
                  : Theme.of(context).textTheme.bodyLarge?.color,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              sub.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPricingCell(
    String price,
    String savings,
    Color primaryColor, {
    Color? savingsColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            price,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: primaryColor,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (savings.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              savings,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: savingsColor ?? Theme.of(context).hintColor,
                fontSize: 10,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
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
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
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
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
    Map<String, dynamic> data,
    Color primaryColor, {
    required bool canEdit,
  }) {
    final isBusy = _togglingIds.contains(doc.id);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: InkWell(
        onTap: (!canEdit || isBusy)
            ? null
            : () async {
                final nextActive = !active;
                final category = _selectedCategory;
                final collection = _collectionForSelectedCategory();
                final field = _activeFieldForSelectedCategory();

                setState(() => _togglingIds.add(doc.id));
                try {
                  if (nextActive) {
                    final validationError = _validateCampaignData(
                      data,
                      category: category,
                    );
                    if (validationError != null) {
                      _showSnack(validationError, isError: true);
                      return;
                    }
                    if (category == 'combos') {
                      final blockReason =
                          await _comboAvailabilityBlockReason(data);
                      if (!mounted) return;
                      if (blockReason != null) {
                        _showSnack(blockReason, isError: true);
                        return;
                      }
                    }
                  }

                  await FirebaseFirestore.instance
                      .collection(collection)
                      .doc(doc.id)
                      .update({
                    field: nextActive,
                    'lastUpdated': FieldValue.serverTimestamp(),
                  });
                  if (!mounted) return;
                  if (_selectedPromoId == doc.id && _selectedPromoData != null) {
                    setState(() {
                      _selectedPromoData![field] = nextActive;
                    });
                  }
                } catch (e) {
                  _showSnack(
                    'Unable to update campaign status: $e',
                    isError: true,
                  );
                } finally {
                  if (mounted) {
                    setState(() => _togglingIds.remove(doc.id));
                  }
                }
              },
        child: Opacity(
          opacity: (!canEdit || isBusy) ? 0.5 : 1.0,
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
                child: isBusy
                    ? Padding(
                        padding: const EdgeInsets.all(4),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: active ? Colors.white : primaryColor,
                        ),
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditCell(
    QueryDocumentSnapshot<Map<String, dynamic>> doc, {
    required bool canEdit,
  }) {
    final data = _safeData(doc.data());
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: IconButton(
        tooltip: canEdit ? 'Open full editor' : 'Read-only access',
        icon: Icon(
          Icons.edit_outlined,
          color: canEdit
              ? Theme.of(context).hintColor
              : Theme.of(context).disabledColor,
          size: 20,
        ),
        onPressed: canEdit ? () => _editPromo(doc.id, data) : null,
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
    final hasMore = _lastInventoryRawCount >= _inventoryLimit;
    if (!hasMore) {
      return const SizedBox(height: 8);
    }
    return InkWell(
      onTap: () {
        setState(() {
          _inventoryLimit += 50;
        });
      },
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 20),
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
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _orderKPIStream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildErrorCard(
            'Unable to load redemption trends.',
            cardBg: cardBg,
            glassBorder: glassBorder,
            premiumShadow: premiumShadow,
            primaryColor: primaryColor,
          );
        }

        final isLoading = snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData;
        final Map<String, int> dailyRedemptions = {};
        final List<String> last7Days = [];
        final now = TimeUtils.nowQatar();
        for (int i = 6; i >= 0; i--) {
          final date = now.subtract(Duration(days: i));
          final key = _formatShortDate(date);
          last7Days.add(key);
          dailyRedemptions[key] = 0;
        }

        if (snapshot.hasData) {
          for (final doc in snapshot.data!.docs) {
            final data = _safeData(doc.data());
            if (!AppConstants.isRevenueOrder(data)) continue;
            final date = _safeDate(data['timestamp']);
            if (date == null) continue;
            final key = _formatShortDate(date);
            if (dailyRedemptions.containsKey(key) &&
                _orderDiscountAmount(data) > 0) {
              dailyRedemptions[key] = (dailyRedemptions[key] ?? 0) + 1;
            }
          }
        }

        final maxCount = dailyRedemptions.values.isEmpty
            ? 0
            : dailyRedemptions.values.reduce((a, b) => a > b ? a : b);
        final displayMax = maxCount < 5 ? 5 : maxCount;
        const double maxBarHeight = 152.0;

        return Container(
          padding: EdgeInsets.all(
            MediaQuery.sizeOf(context).width < 1240 ? 18 : 32,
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
              const SizedBox(height: 24),
              if (isLoading)
                const SizedBox(
                  height: 224,
                  child: Center(child: CircularProgressIndicator()),
                )
              else
                SizedBox(
                  height: 224,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      ...last7Days.map((key) {
                        final count = dailyRedemptions[key] ?? 0;
                        final heightFactor =
                            (count / displayMax).clamp(0.02, 1.0);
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
                                    height: maxBarHeight * heightFactor,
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
                                          color: primaryColor.withValues(
                                            alpha: 0.15,
                                          ),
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
                        d,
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
    required bool canEdit,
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
    final data = _selectedPromoData;

    if (_selectedPromoId == null || data == null) {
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
                  canEdit ? 'Select a campaign to edit' : 'Select a campaign',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  canEdit
                      ? 'Choose a promotion from the list to modify its details, pricing, and branch assignments.'
                      : 'Choose a promotion from the list to inspect its details and configuration.',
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

    final isSuperAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;
    final availableBranchIds = isSuperAdmin
        ? (_allBranchIds.isNotEmpty ? _allBranchIds : userScope.branchIds)
        : userScope.branchIds;
    final couponType = _normalizeDiscountType(data['type']);
    final saleDiscountType = _normalizeDiscountType(data['discountType']);
    final comboOriginalTotal = _safeDouble(data['originalTotalPrice']);
    final comboPriceValue = _safeDouble(_valueController.text);
    final bool comboExceedsOriginal = _selectedCategory == 'combos' &&
        comboOriginalTotal > 0 &&
        comboPriceValue > comboOriginalTotal;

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
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              canEdit ? 'Campaign Editor' : 'Campaign Details',
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w900,
                                fontSize: compactLayout ? 18 : null,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyLarge
                                    ?.color,
                              ),
                            ),
                          ),
                          if (_isDirty && canEdit) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.orange.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'UNSAVED',
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.orange.shade800,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Configuring ${_categoryLabel(_selectedCategory)}',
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
                  onPressed: () async {
                    final discard = await _confirmDiscardChanges();
                    if (!discard || !mounted) return;
                    setState(() {
                      _selectedPromoId = null;
                      _selectedPromoData = null;
                      _isDirty = false;
                    });
                  },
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
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty('title', v.trim()),
                      ),
                      _buildEditableField(
                        'Title (AR)',
                        _nameArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty('title_ar', v.trim()),
                      ),
                      _buildEditableField(
                        'Coupon Code (locked)',
                        _codeController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        isHighlight: true,
                        readOnly: true,
                        onSaved: (_) {},
                      ),
                      _buildEditableField(
                        'Description (EN)',
                        _descController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        readOnly: !canEdit,
                        onSaved: (v) =>
                            _updateProperty('description', v.trim()),
                      ),
                      _buildEditableField(
                        'Description (AR)',
                        _descArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        readOnly: !canEdit,
                        onSaved: (v) =>
                            _updateProperty('description_ar', v.trim()),
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Applicable Branches', [
                      if (isSuperAdmin && canEdit)
                        _buildBranchMultiSelector(
                          availableBranchIds,
                          primaryColor,
                        )
                      else
                        _buildTagList(
                          _stringList(data['branchIds'] ?? data['branchids']),
                          innerBoxBg,
                          glassBorder,
                          isBranchList: true,
                        ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Channels', [
                      _buildChannelScopeSelector(
                        data,
                        primaryColor,
                        canEdit: canEdit,
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Discount Configuration', [
                      Row(
                        children: [
                          Expanded(
                            child: _buildDropdownField(
                              'Type',
                              couponType,
                              const ['percentage', 'fixed'],
                              innerBoxBg,
                              glassBorder,
                              (v) => _updateProperty('type', v),
                              optionLabels: const {
                                'percentage': 'Percentage (%)',
                                'fixed': 'Fixed Amount (QAR)',
                              },
                              enabled: canEdit,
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
                              isPercentage: couponType == 'percentage',
                              readOnly: !canEdit,
                              onSaved: (v) => _updateProperty(
                                'value',
                                _safeDouble(v),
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
                              readOnly: !canEdit,
                              onSaved: (v) => _updateProperty(
                                'min_subtotal',
                                _safeDouble(v),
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
                              readOnly: !canEdit,
                              onSaved: (v) => _updateProperty(
                                'max_discount',
                                _safeDouble(v),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Usage & Status', [
                      Row(
                        children: [
                          Expanded(
                            child: _buildEditableField(
                              'Max Uses / User',
                              _maxUsesPerUserController,
                              innerBoxBg,
                              glassBorder,
                              primaryColor,
                              readOnly: !canEdit,
                              keyboardType: TextInputType.number,
                              onSaved: (v) => _updateProperty(
                                'maxUsesPerUser',
                                v.trim().isEmpty ? null : _safeInt(v),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildEditableField(
                              'Total Max Uses',
                              _maxUsesController,
                              innerBoxBg,
                              glassBorder,
                              primaryColor,
                              readOnly: !canEdit,
                              keyboardType: TextInputType.number,
                              onSaved: (v) => _updateProperty(
                                'maxUses',
                                v.trim().isEmpty ? null : _safeInt(v),
                              ),
                            ),
                          ),
                        ],
                      ),
                      _buildToggleField(
                        'Active Status',
                        _safeBool(data['active'], fallback: false),
                        canEdit ? (v) => _updateProperty('active', v) : null,
                        primaryColor,
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Validity Period', [
                      _buildDatePickerField(
                        'Valid From',
                        data['valid_from'] ?? data['startDate'],
                        innerBoxBg,
                        glassBorder,
                        canEdit
                            ? (v) => _updateProperty('valid_from', v)
                            : null,
                      ),
                      _buildDatePickerField(
                        'Valid Until',
                        data['valid_until'] ?? data['endDate'],
                        innerBoxBg,
                        glassBorder,
                        canEdit
                            ? (v) => _updateProperty('valid_until', v)
                            : null,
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
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty('name', v.trim()),
                      ),
                      _buildEditableField(
                        'Combo Name (AR)',
                        _nameArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty('nameAr', v.trim()),
                      ),
                      _buildEditableField(
                        'Description (EN)',
                        _descController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        readOnly: !canEdit,
                        onSaved: (v) =>
                            _updateProperty('description', v.trim()),
                      ),
                      _buildEditableField(
                        'Description (AR)',
                        _descArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        readOnly: !canEdit,
                        onSaved: (v) =>
                            _updateProperty('descriptionAr', v.trim()),
                      ),
                      _buildEditableField(
                        'Image URL',
                        _imageUrlController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        onSaved: (v) {
                          final trimmed = v.trim();
                          if (!_isValidHttpUrl(trimmed)) {
                            _showSnack(
                              'Image URL must be a valid http:// or https:// URL.',
                              isError: true,
                            );
                            return;
                          }
                          _updateProperty('imageUrl', trimmed);
                        },
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Bundle Components', [
                      ..._stringList(
                        data['itemIds'] ??
                            data['targetItemIds'] ??
                            data['itemNames'],
                      ).map(
                        (token) => _buildRemovableItem(
                          token,
                          innerBoxBg,
                          glassBorder,
                          canEdit: canEdit,
                        ),
                      ),
                      if (canEdit)
                        _buildAddBtn('+ ADD MENU ITEM', primaryColor),
                      if (comboOriginalTotal > 0) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Original Items Total: ${CurrencyFormatter.format(comboOriginalTotal)}',
                          style: TextStyle(
                            color: Theme.of(context).hintColor,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Pricing & Availability', [
                      _buildPricingField(
                        'Combo Price',
                        _valueController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty(
                          'comboPrice',
                          _safeDouble(v),
                        ),
                      ),
                      if (comboExceedsOriginal)
                        Container(
                          margin: const EdgeInsets.only(bottom: 16),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: Colors.orange.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                color: Colors.orange.shade800,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Combo price exceeds the original item total (${CurrencyFormatter.format(comboOriginalTotal)}).',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.orange.shade900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      _buildEditableField(
                        'Max Qty Per Order',
                        _maxQtyPerOrderController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        keyboardType: TextInputType.number,
                        onSaved: (v) => _updateProperty(
                          'maxQuantityPerOrder',
                          _safeInt(v, fallback: 5),
                        ),
                      ),
                      _buildToggleField(
                        'Active Status',
                        _safeBool(data['isActive'], fallback: false),
                        canEdit ? (v) => _updateProperty('isActive', v) : null,
                        primaryColor,
                      ),
                      _buildToggleField(
                        'Limited Time',
                        _safeBool(data['isLimitedTime'], fallback: false),
                        canEdit
                            ? (v) => _updateProperty('isLimitedTime', v)
                            : null,
                        primaryColor,
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Channel Availability', [
                      _buildComboChannelAvailabilitySelector(
                        data,
                        primaryColor,
                        canEdit: canEdit,
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection(
                      isSuperAdmin
                          ? 'Branch Control (Super Admin)'
                          : 'Applicable Branches',
                      [
                        if (isSuperAdmin && canEdit)
                          _buildBranchMultiSelector(
                            availableBranchIds,
                            primaryColor,
                          )
                        else
                          _buildTagList(
                            _stringList(
                              data['branchIds'] ?? data['branchids'],
                            ),
                            innerBoxBg,
                            glassBorder,
                            isBranchList: true,
                          ),
                      ],
                    ),
                    if (_safeBool(data['isLimitedTime'], fallback: false)) ...[
                      const SizedBox(height: 32),
                      _buildEditorSection('Combo Validity', [
                        _buildDatePickerField(
                          'Start Date',
                          data['startDate'],
                          innerBoxBg,
                          glassBorder,
                          canEdit
                              ? (v) => _updateProperty('startDate', v)
                              : null,
                        ),
                        _buildDatePickerField(
                          'End Date',
                          data['endDate'],
                          innerBoxBg,
                          glassBorder,
                          canEdit
                              ? (v) => _updateProperty('endDate', v)
                              : null,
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
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty('name', v.trim()),
                      ),
                      _buildEditableField(
                        'Sale Name (AR)',
                        _nameArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty('nameAr', v.trim()),
                      ),
                      _buildEditableField(
                        'Description (EN)',
                        _descController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        readOnly: !canEdit,
                        onSaved: (v) =>
                            _updateProperty('description', v.trim()),
                      ),
                      _buildEditableField(
                        'Description (AR)',
                        _descArController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        maxLines: 3,
                        readOnly: !canEdit,
                        onSaved: (v) =>
                            _updateProperty('descriptionAr', v.trim()),
                      ),
                      _buildEditableField(
                        'Banner Image URL',
                        _imageUrlController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        onSaved: (v) {
                          final trimmed = v.trim();
                          if (!_isValidHttpUrl(trimmed)) {
                            _showSnack(
                              'Image URL must be a valid http:// or https:// URL.',
                              isError: true,
                            );
                            return;
                          }
                          _updateProperty('imageUrl', trimmed);
                        },
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Discount Config', [
                      Row(
                        children: [
                          Expanded(
                            child: _buildDropdownField(
                              'Type',
                              saleDiscountType,
                              const ['percentage', 'fixed'],
                              innerBoxBg,
                              glassBorder,
                              (v) => _updateProperty('discountType', v),
                              optionLabels: const {
                                'percentage': 'Percentage (%)',
                                'fixed': 'Fixed Amount (QAR)',
                              },
                              enabled: canEdit,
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
                              isPercentage: saleDiscountType == 'percentage',
                              readOnly: !canEdit,
                              onSaved: (v) => _updateProperty(
                                'discountValue',
                                _safeDouble(v),
                              ),
                            ),
                          ),
                        ],
                      ),
                      _buildDropdownField(
                        'Target Type',
                        (data['targetType'] ?? 'all').toString(),
                        const ['all', 'category', 'specific_items'],
                        innerBoxBg,
                        glassBorder,
                        (v) {
                          final targetUpdates = <String, dynamic>{
                            'targetType': v,
                          };
                          if (v == 'all') {
                            targetUpdates['targetItemIds'] = <String>[];
                            targetUpdates['itemNames'] = <String>[];
                            targetUpdates['targetCategoryIds'] = <String>[];
                          } else if (v == 'category') {
                            targetUpdates['targetItemIds'] = <String>[];
                            targetUpdates['itemNames'] = <String>[];
                          } else if (v == 'specific_items') {
                            targetUpdates['targetCategoryIds'] = <String>[];
                          }
                          _updateProperties(targetUpdates);
                        },
                        optionLabels: const {
                          'all': 'All Menu Items',
                          'category': 'Specific Categories',
                          'specific_items': 'Specific Menu Items',
                        },
                        enabled: canEdit,
                      ),
                    ]),
                    if (data['targetType'] == 'specific_items') ...[
                      const SizedBox(height: 32),
                      _buildEditorSection('Target Menu Items', [
                        ..._stringList(
                          data['targetItemIds'] ??
                              data['itemIds'] ??
                              data['itemNames'],
                        ).map(
                          (token) => _buildRemovableItem(
                            token,
                            innerBoxBg,
                            glassBorder,
                            canEdit: canEdit,
                          ),
                        ),
                        if (canEdit)
                          _buildAddBtn('+ ADD MENU ITEM', primaryColor),
                      ]),
                    ] else if (data['targetType'] == 'category') ...[
                      const SizedBox(height: 32),
                      _buildEditorSection('Target Categories', [
                        ..._stringList(data['targetCategoryIds']).map(
                          (id) => _buildRemovableCategory(
                            id,
                            innerBoxBg,
                            glassBorder,
                            canEdit: canEdit,
                          ),
                        ),
                        if (canEdit)
                          _buildAddCategoryBtn('+ ADD CATEGORY', primaryColor),
                      ]),
                    ],
                    const SizedBox(height: 32),
                    _buildEditorSection('Channels', [
                      _buildChannelScopeSelector(
                        data,
                        primaryColor,
                        canEdit: canEdit,
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection('Sale Period', [
                      _buildDatePickerField(
                        'Start Date',
                        data['startDate'] ?? data['valid_from'],
                        innerBoxBg,
                        glassBorder,
                        canEdit
                            ? (v) => _updateProperty('startDate', v)
                            : null,
                      ),
                      _buildDatePickerField(
                        'End Date',
                        data['endDate'] ?? data['valid_until'],
                        innerBoxBg,
                        glassBorder,
                        canEdit ? (v) => _updateProperty('endDate', v) : null,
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
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty(
                          'minOrderValue',
                          _safeDouble(v),
                        ),
                      ),
                      _buildPricingField(
                        'Max Discount Cap',
                        _maxDiscountController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        onSaved: (v) => _updateProperty(
                          'maxDiscountCap',
                          _safeDouble(v),
                        ),
                      ),
                      _buildToggleField(
                        'Active Status',
                        _safeBool(data['isActive'], fallback: false),
                        canEdit ? (v) => _updateProperty('isActive', v) : null,
                        primaryColor,
                      ),
                      _buildToggleField(
                        'Stackable with Coupons',
                        _safeBool(
                          data['stackableWithCoupons'],
                          fallback: false,
                        ),
                        canEdit
                            ? (v) => _updateProperty('stackableWithCoupons', v)
                            : null,
                        primaryColor,
                      ),
                      _buildEditableField(
                        'Priority',
                        _priorityController,
                        innerBoxBg,
                        glassBorder,
                        primaryColor,
                        readOnly: !canEdit,
                        keyboardType: TextInputType.number,
                        onSaved: (v) => _updateProperty(
                          'priority',
                          _safeInt(v, fallback: 0),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 32),
                    _buildEditorSection(
                      isSuperAdmin
                          ? 'Branch Control (Super Admin)'
                          : 'Applicable Branches',
                      [
                        if (isSuperAdmin && canEdit)
                          _buildBranchMultiSelector(
                            availableBranchIds,
                            primaryColor,
                          )
                        else
                          _buildTagList(
                            _stringList(
                              data['branchIds'] ?? data['branchids'],
                            ),
                            innerBoxBg,
                            glassBorder,
                            isBranchList: true,
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
          if (canEdit)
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
                      isSuperAdmin,
                      userScope.branchIds,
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
    TextInputType? keyboardType,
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
              keyboardType: keyboardType,
              onChanged: readOnly
                  ? null
                  : (_) {
                      if (!_isDirty) setState(() => _isDirty = true);
                    },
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
              onSubmitted: readOnly ? null : onSaved,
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
    Function(String) onChanged, {
    Map<String, String>? optionLabels,
    bool enabled = true,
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
                          optionLabels?[option] ?? option,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
                    onChanged: enabled
                        ? (v) {
                            if (v != null) onChanged(v);
                          }
                        : null,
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
    Function(Timestamp)? onSelected,
  ) {
    final now = TimeUtils.nowQatar();
    final minDate = DateTime(2020);
    final maxDate = DateTime(now.year + 20, 12, 31);
    final rawDate = _safeDate(value) ?? now;
    final DateTime clampedInitial = rawDate.isBefore(minDate)
        ? minDate
        : (rawDate.isAfter(maxDate) ? maxDate : rawDate);

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onSelected == null
            ? null
            : () async {
                final pickedDate = await showDatePicker(
                  context: context,
                  initialDate: clampedInitial,
                  firstDate: minDate,
                  lastDate: maxDate,
                );
                if (pickedDate == null || !mounted) return;
                final pickedTime = await showTimePicker(
                  context: context,
                  initialTime: TimeOfDay.fromDateTime(clampedInitial),
                );
                if (pickedTime == null || !mounted) return;
                final finalDate = TimeUtils.restaurantDateTime(
                  pickedDate.year,
                  pickedDate.month,
                  pickedDate.day,
                  pickedTime.hour,
                  pickedTime.minute,
                );
                onSelected(Timestamp.fromDate(finalDate));
              },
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
            InputDecorator(
              decoration: InputDecoration(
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
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                suffixIcon: Icon(
                  Icons.calendar_today_outlined,
                  size: 16,
                  color: Theme.of(context).hintColor,
                ),
              ),
              child: Text(
                _formatTs(value),
                style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatTs(dynamic ts) {
    final date = _safeDate(ts);
    if (date != null) {
      return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    }
    return 'Not set';
  }

  Widget _buildTagList(
    List tags,
    Color innerBoxBg,
    Color glassBorder, {
    bool isBranchList = false,
  }) {
    if (tags.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.amber.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.amber.withValues(alpha: 0.35)),
        ),
        child: Text(
          isBranchList ? 'All branches (global)' : 'None assigned',
          style: TextStyle(
            color: Colors.amber.shade900,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ...tags.map((t) {
          final raw = t.toString();
          final display = isBranchList ? _getBranchDisplayName(raw) : raw;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: innerBoxBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: glassBorder),
            ),
            child: Text(
              display,
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildRemovableItem(
    String token,
    Color innerBoxBg,
    Color glassBorder, {
    required bool canEdit,
  }) {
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
          if (canEdit)
            IconButton(
              icon: Icon(
                Icons.delete_outline,
                color: Theme.of(context).hintColor,
                size: 20,
              ),
              onPressed: () {
                final data = _selectedPromoData;
                if (data == null) return;
                final itemIds = _stringList(
                  data['itemIds'] ?? data['targetItemIds'],
                );
                itemIds.remove(token);
                final updatedNames = itemIds
                    .map((id) => _menuItemMap[id] ?? id)
                    .where((n) => n.isNotEmpty)
                    .toList();

                final updates = <String, dynamic>{
                  if (_selectedCategory == 'combos') 'itemIds': itemIds,
                  if (_selectedCategory != 'combos') 'targetItemIds': itemIds,
                  'itemNames': updatedNames,
                  if (_selectedCategory == 'combos')
                    'originalTotalPrice': _calculateOriginalComboPrice(itemIds),
                };
                _updateProperties(updates);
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
    final isSuperAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _PromotionItemPickerDialog(
        filterBranchIds: filterBranchIds,
        isSuperAdmin: isSuperAdmin,
      ),
    );

    final data = _selectedPromoData;
    if (selected != null &&
        _selectedPromoId != null &&
        data != null &&
        mounted) {
      final id = selected['id']?.toString().trim() ?? '';
      final name = selected['name']?.toString().trim() ?? '';
      if (id.isEmpty) return;

      final currentItemIds = _stringList(
        data['itemIds'] ?? data['targetItemIds'],
      );
      if (currentItemIds.contains(id)) return;

      currentItemIds.add(id);
      final currentItemNames = currentItemIds
          .map((itemId) => itemId == id && name.isNotEmpty
              ? name
              : (_menuItemMap[itemId] ?? itemId))
          .toList();

      final updates = <String, dynamic>{
        if (_selectedCategory == 'combos') 'itemIds': currentItemIds,
        if (_selectedCategory != 'combos') 'targetItemIds': currentItemIds,
        'itemNames': currentItemNames,
        if (_selectedCategory == 'combos')
          'originalTotalPrice': _calculateOriginalComboPrice(currentItemIds),
      };
      await _updateProperties(updates);
    }
  }

  Widget _buildRemovableCategory(
    String categoryId,
    Color innerBoxBg,
    Color glassBorder, {
    required bool canEdit,
  }) {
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
              color:
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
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
          if (canEdit)
            IconButton(
              icon: Icon(
                Icons.delete_outline,
                color: Theme.of(context).hintColor,
                size: 20,
              ),
              onPressed: () {
                final data = _selectedPromoData;
                if (data == null) return;
                final cats = _stringList(data['targetCategoryIds']);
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
    final isSuperAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _PromotionCategoryPickerDialog(
        filterBranchIds: filterBranchIds,
        isSuperAdmin: isSuperAdmin,
      ),
    );

    final data = _selectedPromoData;
    if (selected != null &&
        _selectedPromoId != null &&
        data != null &&
        mounted) {
      final id = selected['id']?.toString() ?? '';
      if (id.isEmpty) return;
      final cats = _stringList(data['targetCategoryIds']);
      if (!cats.contains(id)) {
        cats.add(id);
        await _updateProperty('targetCategoryIds', cats);
      }
    }
  }

  Widget _buildPricingField(
    String label,
    TextEditingController controller,
    Color innerBoxBg,
    Color glassBorder,
    Color primaryColor, {
    bool isPercentage = false,
    bool readOnly = false,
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
          IgnorePointer(
            ignoring: readOnly,
            child: TextField(
              controller: controller,
              readOnly: readOnly,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
              ],
              onChanged: readOnly
                  ? null
                  : (_) {
                      if (!_isDirty) setState(() => _isDirty = true);
                    },
              style: TextStyle(
                color: Theme.of(context).textTheme.bodyLarge?.color,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
              decoration: InputDecoration(
                prefixText: isPercentage ? null : 'QAR ',
                prefixStyle: TextStyle(
                  color: primaryColor,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
                suffixText: isPercentage ? '%' : null,
                suffixStyle: TextStyle(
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
              onSubmitted: readOnly ? null : onSaved,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleField(
    String label,
    bool value,
    Function(bool)? onChanged,
    Color primaryColor,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).textTheme.bodyLarge?.color,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: value,
            onChanged: onChanged,
            thumbColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.selected)) return primaryColor;
              return null;
            }),
            trackColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.selected)) {
                return primaryColor.withValues(alpha: 0.45);
              }
              return null;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildChannelScopeSelector(
    Map<String, dynamic> data,
    Color primaryColor, {
    required bool canEdit,
  }) {
    final currentScope = data['channelScope'] is Iterable
        ? _stringList(data['channelScope'])
        : <String>['direct_web', 'pos'];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _scopeChannels.map((ch) {
        final key = ch['key']!;
        final label = ch['label']!;
        final isSelected = currentScope.contains(key);
        return FilterChip(
          label: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isSelected
                  ? Colors.white
                  : Theme.of(context).textTheme.bodyLarge?.color,
            ),
          ),
          selected: isSelected,
          onSelected: !canEdit
              ? null
              : (selected) {
                  final next = List<String>.from(currentScope);
                  if (selected) {
                    if (!next.contains(key)) next.add(key);
                  } else {
                    if (next.length <= 1) {
                      _showSnack(
                        'At least one channel must remain selected.',
                        isError: true,
                      );
                      return;
                    }
                    next.remove(key);
                  }
                  _updateProperty('channelScope', next);
                },
          selectedColor: primaryColor,
          checkmarkColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildComboChannelAvailabilitySelector(
    Map<String, dynamic> data,
    Color primaryColor, {
    required bool canEdit,
  }) {
    final raw = data['channelAvailability'];
    final map = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _comboAvailabilityChannels.map((ch) {
        final key = ch['key']!;
        final label = ch['label']!;
        final isEnabled = _safeBool(map[key], fallback: true);
        return FilterChip(
          label: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isEnabled
                  ? Colors.white
                  : Theme.of(context).textTheme.bodyLarge?.color,
            ),
          ),
          selected: isEnabled,
          onSelected: !canEdit
              ? null
              : (selected) {
                  final next = <String, bool>{
                    for (final c in _comboAvailabilityChannels)
                      c['key']!: _safeBool(map[c['key']!], fallback: true),
                  };
                  next[key] = selected;
                  _updateProperty('channelAvailability', next);
                },
          selectedColor: primaryColor,
          checkmarkColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        );
      }).toList(),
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
    final data = _selectedPromoData;
    final activeField = _activeFieldForSelectedCategory();
    final isCurrentlyActive =
        data != null && _safeBool(data[activeField], fallback: false);

    final saveButton = ElevatedButton(
      onPressed: () async {
        final promoId = _selectedPromoId;
        final currentData = _selectedPromoData;
        if (promoId == null || currentData == null) return;
        final validationMessage = _validateCampaignInputs();
        if (validationMessage != null) {
          _showSnack(validationMessage, isError: true);
          return;
        }

        if (_selectedCategory == 'combos') {
          final comboPrice = _safeDouble(_valueController.text);
          final originalTotal = _safeDouble(currentData['originalTotalPrice']);
          if (originalTotal > 0 && comboPrice > originalTotal) {
            final proceed = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Combo Price Higher Than Items'),
                content: Text(
                  'The combo price (${CurrencyFormatter.format(comboPrice)}) is higher than the combined item total (${CurrencyFormatter.format(originalTotal)}). Save anyway?',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('CANCEL'),
                  ),
                  ElevatedButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('SAVE ANYWAY'),
                  ),
                ],
              ),
            );
            if (proceed != true || !mounted) return;
          }
        }

        final nameField = _selectedCategory == 'coupons' ? 'title' : 'name';
        final Map<String, dynamic> updates = {
          nameField: _nameController.text.trim(),
          if (_selectedCategory == 'coupons')
            'title_ar': _nameArController.text.trim(),
          if (_selectedCategory != 'coupons')
            'nameAr': _nameArController.text.trim(),
          'description': _descController.text.trim(),
          if (_selectedCategory == 'coupons')
            'description_ar': _descArController.text.trim(),
          if (_selectedCategory != 'coupons')
            'descriptionAr': _descArController.text.trim(),
          if (_selectedCategory == 'coupons')
            'code': _codeController.text.trim().toUpperCase(),
          if (_selectedCategory == 'combos')
            'comboPrice': _safeDouble(_valueController.text),
          if (_selectedCategory == 'combos')
            'imageUrl': _imageUrlController.text.trim(),
          if (_selectedCategory == 'combos')
            'maxQuantityPerOrder':
                _safeInt(_maxQtyPerOrderController.text, fallback: 5),
          if (_selectedCategory == 'sales')
            'discountValue': _safeDouble(_valueController.text),
          if (_selectedCategory == 'sales')
            'priority': _safeInt(_priorityController.text, fallback: 0),
          if (_selectedCategory == 'coupons')
            'value': _safeDouble(_valueController.text),
          if (_selectedCategory == 'coupons')
            'min_subtotal': _safeDouble(_minSubtotalController.text),
          if (_selectedCategory != 'coupons')
            'minOrderValue': _safeDouble(_minSubtotalController.text),
          if (_selectedCategory == 'coupons')
            'max_discount': _safeDouble(_maxDiscountController.text),
          if (_selectedCategory != 'coupons')
            'maxDiscountCap': _safeDouble(_maxDiscountController.text),
          if (_selectedCategory == 'coupons')
            'maxUsesPerUser': _maxUsesPerUserController.text.trim().isEmpty
                ? null
                : _safeInt(_maxUsesPerUserController.text),
          if (_selectedCategory == 'coupons')
            'maxUses': _maxUsesController.text.trim().isEmpty
                ? null
                : _safeInt(_maxUsesController.text),
          // C2: ONLY write the active field for the selected category!
          activeField: _safeBool(currentData[activeField], fallback: false),
          if (_selectedCategory == 'sales')
            'discountType': _normalizeDiscountType(currentData['discountType']),
          if (_selectedCategory == 'sales')
            'targetType': (currentData['targetType'] ?? 'all').toString(),
          if (_selectedCategory == 'sales')
            'imageUrl': _imageUrlController.text.trim(),
          if (_selectedCategory == 'sales')
            'stackableWithCoupons':
                _safeBool(currentData['stackableWithCoupons'], fallback: false),
          if (_selectedCategory == 'combos')
            'isLimitedTime':
                _safeBool(currentData['isLimitedTime'], fallback: false),
          if (_selectedCategory == 'coupons')
            'type': _normalizeDiscountType(currentData['type']),
          if (_selectedCategory == 'sales' || _selectedCategory == 'combos')
            'startDate': currentData['startDate'] ?? currentData['valid_from'],
          if (_selectedCategory == 'sales' || _selectedCategory == 'combos')
            'endDate': currentData['endDate'] ?? currentData['valid_until'],
          if (_selectedCategory == 'coupons')
            'valid_from':
                currentData['valid_from'] ?? currentData['startDate'],
          if (_selectedCategory == 'coupons')
            'valid_until': currentData['valid_until'] ?? currentData['endDate'],
          'lastUpdated': FieldValue.serverTimestamp(),
        };

        // Branch Assignment RBAC (uses userScope.branchIds, not filterBranchIds)
        if (isSuperAdmin) {
          updates['branchIds'] = List<String>.from(_editingBranchIds);
        } else {
          if (userAssignedBranches.isNotEmpty && _editingBranchIds.isEmpty) {
            updates['branchIds'] = List<String>.from(userAssignedBranches);
          } else {
            updates['branchIds'] = List<String>.from(_editingBranchIds);
          }
        }

        final proposedData = Map<String, dynamic>.from(currentData)
          ..addAll(_stripFieldValues(updates));
        if (_safeBool(proposedData[activeField], fallback: false)) {
          final comboBlock = await _comboAvailabilityBlockReason(proposedData);
          if (!mounted) return;
          if (comboBlock != null) {
            _showSnack(comboBlock, isError: true);
            return;
          }
        }

        final localUpdates = _stripFieldValues(updates);
        if (mounted) setState(() => _isSaving = true);
        try {
          final collection = _collectionForSelectedCategory();
          await FirebaseFirestore.instance
              .collection(collection)
              .doc(promoId)
              .update(updates);

          if (!mounted) return;
          setState(() {
            if (_selectedPromoId == promoId && _selectedPromoData != null) {
              _selectedPromoData!.addAll(localUpdates);
            }
            _isDirty = false;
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

    final secondaryAction = isCurrentlyActive
        ? _buildSecondaryBtn(
            'Archive',
            () async {
              if (_selectedPromoId == null) return;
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

              if (confirm != true || !mounted) return;
              final ok = await _updateProperty(activeField, false);
              if (!mounted) return;
              if (ok) {
                setState(() {
                  _selectedPromoId = null;
                  _selectedPromoData = null;
                  _isDirty = false;
                });
                _showSnack('Campaign archived successfully');
              }
            },
            primaryColor,
            height: buttonHeight,
            radius: buttonRadius,
            fontSize: buttonFontSize,
          )
        : _buildSecondaryBtn(
            'Restore',
            () async {
              if (_selectedPromoId == null) return;
              final ok = await _updateProperty(activeField, true);
              if (!mounted) return;
              if (ok) {
                setState(() {
                  _isDirty = false;
                });
                _showSnack('Campaign restored successfully');
              }
            },
            primaryColor,
            height: buttonHeight,
            radius: buttonRadius,
            fontSize: buttonFontSize,
          );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(flex: 2, child: saveButton),
        SizedBox(width: compactLayout ? 10 : 14),
        Expanded(child: secondaryAction),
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
    List<String> availableBranchIds,
    Color primaryColor,
  ) {
    final bool allSelected = availableBranchIds.isNotEmpty &&
        availableBranchIds.every((id) => _editingBranchIds.contains(id));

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
            if (availableBranchIds.isNotEmpty)
              TextButton(
                onPressed: () {
                  setState(() {
                    if (allSelected) {
                      _editingBranchIds.clear();
                    } else {
                      _editingBranchIds = List.from(availableBranchIds);
                    }
                    _isDirty = true;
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
        if (_editingBranchIds.isEmpty) ...[
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.public_rounded,
                  size: 16,
                  color: Colors.amber.shade800,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'No branch selected — applies globally to ALL branches.',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.amber.shade900,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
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
          child: availableBranchIds.isEmpty
              ? Text(
                  'No branches available.',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).hintColor,
                  ),
                )
              : Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ...availableBranchIds.map((id) {
                      final isSelected = _editingBranchIds.contains(id);
                      final branchName = _getBranchDisplayName(id);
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
                            _isDirty = true;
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
  final bool isSuperAdmin;

  const _PromotionItemPickerDialog({
    required this.filterBranchIds,
    required this.isSuperAdmin,
  });

  @override
  State<_PromotionItemPickerDialog> createState() =>
      _PromotionItemPickerDialogState();
}

class _PromotionItemPickerDialogState
    extends State<_PromotionItemPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _selectedCategory = 'all';
  late Stream<QuerySnapshot<Map<String, dynamic>>> _itemStream;

  @override
  void initState() {
    super.initState();
    _initStream();
  }

  @override
  void didUpdateWidget(covariant _PromotionItemPickerDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isSuperAdmin != widget.isSuperAdmin ||
        oldWidget.filterBranchIds.length != widget.filterBranchIds.length ||
        !oldWidget.filterBranchIds
            .every((id) => widget.filterBranchIds.contains(id))) {
      _initStream();
    }
  }

  void _initStream() {
    if (!widget.isSuperAdmin && widget.filterBranchIds.isEmpty) {
      _itemStream = Stream<QuerySnapshot<Map<String, dynamic>>>.value(
        const SafeQuerySnapshot.empty(),
      );
      return;
    }
    _itemStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuItems),
      branchIds: widget.filterBranchIds,
      isSuperAdmin: widget.isSuperAdmin && widget.filterBranchIds.isEmpty,
      operation: 'Promotions item picker',
    );
  }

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
          stream: _itemStream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 40,
                      color: Colors.red.shade400,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Failed to load menu items. Please try again.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    TextButton.icon(
                      onPressed: () => setState(_initStream),
                      icon: Icon(Icons.refresh_rounded, color: primary),
                      label: Text('RETRY', style: TextStyle(color: primary)),
                    ),
                  ],
                ),
              );
            }
            if (!snapshot.hasData) {
              return const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator()),
              );
            }

            final allDocs = snapshot.data!.docs.where((doc) {
              final data = doc.data();
              final isDeleted = PromotionsScreenLargeState._safeBool(
                data['isDeleted'] ?? data['deleted'],
              );
              final isActive = PromotionsScreenLargeState._safeBool(
                data['isActive'] ?? data['active'],
                fallback: true,
              );
              return !isDeleted && isActive;
            }).toList();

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
              final nameAr = (data['nameAr'] ?? '').toString().toLowerCase();
              final sku = (data['sku'] ?? '').toString().toLowerCase();
              final barcode = (data['barcode'] ?? '').toString().toLowerCase();
              final category = (data['category'] ?? '').toString().toLowerCase();
              return name.contains(query) ||
                  nameAr.contains(query) ||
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
                      hintText: 'Search dish name (EN / AR), category, SKU...',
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
                                PromotionsScreenLargeState._safeDouble(
                              data['price'],
                            );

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
  final bool isSuperAdmin;

  const _PromotionCategoryPickerDialog({
    required this.filterBranchIds,
    required this.isSuperAdmin,
  });

  @override
  State<_PromotionCategoryPickerDialog> createState() =>
      _PromotionCategoryPickerDialogState();
}

class _PromotionCategoryPickerDialogState
    extends State<_PromotionCategoryPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  late Stream<QuerySnapshot<Map<String, dynamic>>> _categoryStream;

  @override
  void initState() {
    super.initState();
    _initStream();
  }

  @override
  void didUpdateWidget(covariant _PromotionCategoryPickerDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isSuperAdmin != widget.isSuperAdmin ||
        oldWidget.filterBranchIds.length != widget.filterBranchIds.length ||
        !oldWidget.filterBranchIds
            .every((id) => widget.filterBranchIds.contains(id))) {
      _initStream();
    }
  }

  void _initStream() {
    if (!widget.isSuperAdmin && widget.filterBranchIds.isEmpty) {
      _categoryStream = Stream<QuerySnapshot<Map<String, dynamic>>>.value(
        const SafeQuerySnapshot.empty(),
      );
      return;
    }
    _categoryStream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuCategories),
      branchIds: widget.filterBranchIds,
      isSuperAdmin: widget.isSuperAdmin && widget.filterBranchIds.isEmpty,
      operation: 'Promotions category picker',
    );
  }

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
          stream: _categoryStream,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 40,
                      color: Colors.red.shade400,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Failed to load categories. Please try again.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    TextButton.icon(
                      onPressed: () => setState(_initStream),
                      icon: Icon(Icons.refresh_rounded, color: primary),
                      label: Text('RETRY', style: TextStyle(color: primary)),
                    ),
                  ],
                ),
              );
            }
            if (!snapshot.hasData) {
              return const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator()),
              );
            }

            final allDocs = snapshot.data!.docs.where((doc) {
              final data = doc.data();
              final isDeleted = PromotionsScreenLargeState._safeBool(
                data['isDeleted'] ?? data['deleted'],
              );
              return !isDeleted;
            }).toList();
            final query = _searchCtrl.text.trim().toLowerCase();
            final filtered = allDocs.where((doc) {
              final data = doc.data();
              if (query.isEmpty) return true;
              final name = (data['name'] ?? '').toString().toLowerCase();
              final nameAr = (data['nameAr'] ?? '').toString().toLowerCase();
              return name.contains(query) || nameAr.contains(query);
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
                      hintText: 'Search category name (EN / AR)...',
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
