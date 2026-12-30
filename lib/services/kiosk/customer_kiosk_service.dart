import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants.dart';
import '../../Models/promo_models.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/qatar_phone_validator.dart';
import '../inventory/out_of_stock_resolver.dart';
import '../pos/pos_firestore_mutation_service.dart';
import '../pos/pos_order_lifecycle.dart';
import '../pos/pos_order_settings_service.dart';
import '../promotions/discount_engine.dart';
import '../../providers/customer_kiosk_provider.dart';

// ── Dynamic Attract Screen Showcase Slide Model ──────────────────────────────

enum KioskShowcaseSlideType { combo, promo, featuredItem }

class KioskShowcaseSlide {
  final String id;
  final KioskShowcaseSlideType type;
  final String badgeEn;
  final String badgeAr;
  final String title;
  final String titleAr;
  final String subtitle;
  final String subtitleAr;
  final String imageUrl;
  final String? priceLabel;
  final String? originalPriceLabel;
  final ComboModel? combo;
  final KioskMenuItem? menuItem;

  const KioskShowcaseSlide({
    required this.id,
    required this.type,
    required this.badgeEn,
    required this.badgeAr,
    required this.title,
    required this.titleAr,
    required this.subtitle,
    required this.subtitleAr,
    required this.imageUrl,
    this.priceLabel,
    this.originalPriceLabel,
    this.combo,
    this.menuItem,
  });
}

// ── Real Dine-In Table Model ──────────────────────────────────────────────────

class KioskTable {
  final String id;
  final String number;
  final String name;
  final int capacity;
  final String status; // 'available', 'occupied', 'dirty', 'reserved'
  final String? occupiedSource;
  final String? currentOrderId;

  const KioskTable({
    required this.id,
    required this.number,
    required this.name,
    this.capacity = 4,
    this.status = 'available',
    this.occupiedSource,
    this.currentOrderId,
  });

  bool get isAvailable => status == 'available';
  bool get isOccupied => status == 'occupied' || status == 'seated';
  bool get isDirty => status == 'dirty' || status == 'needs_cleaning';
  bool get isReserved => status == 'reserved';
}

// ── Kiosk Settings Model ──────────────────────────────────────────────────────

class KioskSettings {
  final String welcomeTitle;
  final String welcomeSubtitle;
  final String welcomeTitleAr;
  final String welcomeSubtitleAr;
  final int inactivityTimeoutSeconds;
  final int inactivityWarningSeconds;
  final String currency;
  final List<String> allowedOrderTypes; // 'takeaway', 'dine_in', 'both'
  final double taxPercent;
  final String? logoUrl;
  final bool kioskEnabled;
  final bool isOutOfService;
  final String outOfServiceMessage;
  final String outOfServiceMessageAr;
  final bool enablePayHere;
  final bool enablePayAtCounter;
  final bool requireTableNumberForDineIn;
  final bool allowAccessibilityMode;
  final List<String> upsellProductIds;
  final String managerPin;
  final bool managerPinConfigured;

  const KioskSettings({
    this.welcomeTitle = 'Welcome!',
    this.welcomeSubtitle = 'Tap to start your order',
    this.welcomeTitleAr = 'مرحباً بك!',
    this.welcomeSubtitleAr = 'المس الشاشة لبدء طلبك',
    this.inactivityTimeoutSeconds = 60,
    this.inactivityWarningSeconds = 15,
    this.currency = 'QAR',
    this.allowedOrderTypes = const ['takeaway', 'dine_in'],
    this.taxPercent = 0,
    this.logoUrl,
    this.kioskEnabled = true,
    this.isOutOfService = false,
    this.outOfServiceMessage =
        'This kiosk is temporarily out of service.\nPlease place your order at the front counter.',
    this.outOfServiceMessageAr =
        'جهاز الخدمة الذاتية خارج الخدمة مؤقتاً.\nيرجى التفضل بالطلب من الكاونتر الرئيسي.',
    this.enablePayHere = false,
    this.enablePayAtCounter = true,
    this.requireTableNumberForDineIn = true,
    this.allowAccessibilityMode = true,
    this.upsellProductIds = const [],
    this.managerPin = '',
    this.managerPinConfigured = false,
  });

  KioskSettings copyWith({
    String? welcomeTitle,
    String? welcomeSubtitle,
    String? welcomeTitleAr,
    String? welcomeSubtitleAr,
    int? inactivityTimeoutSeconds,
    int? inactivityWarningSeconds,
    String? currency,
    List<String>? allowedOrderTypes,
    double? taxPercent,
    String? logoUrl,
    bool? kioskEnabled,
    bool? isOutOfService,
    String? outOfServiceMessage,
    String? outOfServiceMessageAr,
    bool? enablePayHere,
    bool? enablePayAtCounter,
    bool? requireTableNumberForDineIn,
    bool? allowAccessibilityMode,
    List<String>? upsellProductIds,
    String? managerPin,
    bool? managerPinConfigured,
  }) {
    return KioskSettings(
      welcomeTitle: welcomeTitle ?? this.welcomeTitle,
      welcomeSubtitle: welcomeSubtitle ?? this.welcomeSubtitle,
      welcomeTitleAr: welcomeTitleAr ?? this.welcomeTitleAr,
      welcomeSubtitleAr: welcomeSubtitleAr ?? this.welcomeSubtitleAr,
      inactivityTimeoutSeconds:
          inactivityTimeoutSeconds ?? this.inactivityTimeoutSeconds,
      inactivityWarningSeconds:
          inactivityWarningSeconds ?? this.inactivityWarningSeconds,
      currency: currency ?? this.currency,
      allowedOrderTypes: allowedOrderTypes ?? this.allowedOrderTypes,
      taxPercent: taxPercent ?? this.taxPercent,
      logoUrl: logoUrl ?? this.logoUrl,
      kioskEnabled: kioskEnabled ?? this.kioskEnabled,
      isOutOfService: isOutOfService ?? this.isOutOfService,
      outOfServiceMessage: outOfServiceMessage ?? this.outOfServiceMessage,
      outOfServiceMessageAr:
          outOfServiceMessageAr ?? this.outOfServiceMessageAr,
      enablePayHere: enablePayHere ?? this.enablePayHere,
      enablePayAtCounter: enablePayAtCounter ?? this.enablePayAtCounter,
      requireTableNumberForDineIn:
          requireTableNumberForDineIn ?? this.requireTableNumberForDineIn,
      allowAccessibilityMode:
          allowAccessibilityMode ?? this.allowAccessibilityMode,
      upsellProductIds: upsellProductIds ?? this.upsellProductIds,
      managerPin: managerPin ?? this.managerPin,
      managerPinConfigured: managerPinConfigured ?? this.managerPinConfigured,
    );
  }

  factory KioskSettings.fromMap(Map<String, dynamic> data) {
    return KioskSettings(
      welcomeTitle: data['welcomeTitle']?.toString() ?? 'Welcome!',
      welcomeSubtitle:
          data['welcomeSubtitle']?.toString() ?? 'Tap to start your order',
      welcomeTitleAr: data['welcomeTitleAr']?.toString() ?? 'مرحباً بك!',
      welcomeSubtitleAr:
          data['welcomeSubtitleAr']?.toString() ?? 'المس الشاشة لبدء طلبك',
      inactivityTimeoutSeconds:
          (data['inactivityTimeoutSeconds'] as num?)?.toInt() ?? 60,
      inactivityWarningSeconds:
          (data['inactivityWarningSeconds'] as num?)?.toInt() ?? 15,
      currency: data['currency']?.toString() ?? 'QAR',
      allowedOrderTypes: List<String>.from(
          data['allowedOrderTypes'] ?? ['takeaway', 'dine_in']),
      taxPercent: (data['taxPercent'] as num?)?.toDouble() ?? 0,
      logoUrl: data['logoUrl']?.toString(),
      kioskEnabled: data['kioskEnabled'] != false,
      isOutOfService: data['isOutOfService'] == true,
      outOfServiceMessage: data['outOfServiceMessage']?.toString() ??
          'This kiosk is temporarily out of service.\nPlease place your order at the front counter.',
      outOfServiceMessageAr: data['outOfServiceMessageAr']?.toString() ??
          'جهاز الخدمة الذاتية خارج الخدمة مؤقتاً.\nيرجى التفضل بالطلب من الكاونتر الرئيسي.',
      enablePayHere: data['enablePayHere'] == true,
      enablePayAtCounter: data['enablePayAtCounter'] != false,
      requireTableNumberForDineIn:
          data['requireTableNumberForDineIn'] != false,
      allowAccessibilityMode: data['allowAccessibilityMode'] != false,
      upsellProductIds:
          List<String>.from(data['upsellProductIds'] ?? const []),
      managerPin: data['managerPin']?.toString() ?? '',
      managerPinConfigured: data['managerPinConfigured'] == true ||
          (data['managerPin']?.toString().trim().isNotEmpty ?? false),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'welcomeTitle': welcomeTitle,
      'welcomeSubtitle': welcomeSubtitle,
      'welcomeTitleAr': welcomeTitleAr,
      'welcomeSubtitleAr': welcomeSubtitleAr,
      'inactivityTimeoutSeconds': inactivityTimeoutSeconds,
      'inactivityWarningSeconds': inactivityWarningSeconds,
      'currency': currency,
      'allowedOrderTypes': allowedOrderTypes,
      'taxPercent': taxPercent,
      'logoUrl': logoUrl,
      'kioskEnabled': kioskEnabled,
      'isOutOfService': isOutOfService,
      'outOfServiceMessage': outOfServiceMessage,
      'outOfServiceMessageAr': outOfServiceMessageAr,
      'enablePayHere': enablePayHere,
      'enablePayAtCounter': enablePayAtCounter,
      'requireTableNumberForDineIn': requireTableNumberForDineIn,
      'allowAccessibilityMode': allowAccessibilityMode,
      'upsellProductIds': upsellProductIds,
      'managerPinConfigured': managerPinConfigured,
    };
  }

  bool get supportsTakeaway {
    if (allowedOrderTypes.isEmpty) return true;
    return allowedOrderTypes.any((t) {
      final s = t.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
      return s == 'takeaway' ||
          s == 'take_away' ||
          s == 'take_out' ||
          s == 'takeout' ||
          s == 'pickup' ||
          s == 'both';
    });
  }

  bool get supportsDineIn {
    if (allowedOrderTypes.isEmpty) return true;
    return allowedOrderTypes.any((t) {
      final s = t.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
      return s == 'dine_in' ||
          s == 'dinein' ||
          s == 'dine' ||
          s == 'eat_in' ||
          s == 'eatin' ||
          s == 'both';
    });
  }
}

// ── Menu Category Model ───────────────────────────────────────────────────────

class KioskCategory {
  final String id;
  final String name;
  final String nameAr;
  final int sortOrder;
  final String? imageUrl;
  final String iconKey;

  const KioskCategory({
    required this.id,
    required this.name,
    required this.nameAr,
    this.sortOrder = 0,
    this.imageUrl,
    this.iconKey = 'burger',
  });

  factory KioskCategory.fromDoc(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    final nameLower = (data['name']?.toString() ?? '').toLowerCase();
    String icon = 'burger';
    if (nameLower.contains('drink') || nameLower.contains('beverage')) {
      icon = 'drink';
    } else if (nameLower.contains('dessert') || nameLower.contains('ice') || nameLower.contains('sweet')) {
      icon = 'dessert';
    } else if (nameLower.contains('fries') || nameLower.contains('side') || nameLower.contains('snack')) {
      icon = 'fries';
    } else if (nameLower.contains('chicken') || nameLower.contains('nugget') || nameLower.contains('crispy')) {
      icon = 'chicken';
    } else if (nameLower.contains('breakfast') || nameLower.contains('morning')) {
      icon = 'breakfast';
    } else if (nameLower.contains('deal') || nameLower.contains('combo') || nameLower.contains('value')) {
      icon = 'star';
    }

    return KioskCategory(
      id: doc.id,
      name: data['name']?.toString() ?? 'Category',
      nameAr: data['name_ar']?.toString() ?? data['nameAr']?.toString() ?? '',
      sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
      imageUrl: (data['imageUrl'] ??
              data['image'] ??
              data['image_url'] ??
              data['photoUrl'] ??
              data['thumbnailUrl'])
          ?.toString(),
      iconKey: data['iconKey']?.toString() ?? icon,
    );
  }

  Map<String, dynamic> toCacheMap() => {
        'id': id,
        'name': name,
        'nameAr': nameAr,
        'sortOrder': sortOrder,
        'imageUrl': imageUrl,
        'iconKey': iconKey,
      };

  factory KioskCategory.fromCacheMap(Map<String, dynamic> m) {
    return KioskCategory(
      id: (m['id'] ?? '').toString(),
      name: (m['name'] ?? 'Category').toString(),
      nameAr: (m['nameAr'] ?? '').toString(),
      sortOrder: (m['sortOrder'] as num?)?.toInt() ?? 0,
      imageUrl: m['imageUrl']?.toString(),
      iconKey: (m['iconKey'] ?? 'burger').toString(),
    );
  }
}

// ── Menu Item Model ───────────────────────────────────────────────────────────

class KioskMenuItem {
  final String id;
  final String name;
  final String nameAr;
  final String description;
  final String descriptionAr;
  final double price;
  final String? imageUrl;
  final String? categoryId;
  final String? categoryName;
  final bool isAvailable;
  final bool isOutOfStock;
  final List<Map<String, dynamic>> addons; // [{id, name, name_ar, price, maxQuantity}]
  final int sortOrder;
  final double? dishCost;
  final double? taxPercent;
  final bool? isTaxInclusive;

  // QSR / Dietary attributes
  final String calories;
  final bool isVegetarian;
  final bool isSpicy;
  final bool isPopular;
  final bool comboAvailable;
  final double mediumMealPriceAddition;
  final double largeMealPriceAddition;
  final List<String> removableIngredients;

  const KioskMenuItem({
    required this.id,
    required this.name,
    required this.nameAr,
    this.description = '',
    this.descriptionAr = '',
    required this.price,
    this.imageUrl,
    this.categoryId,
    this.categoryName,
    this.isAvailable = true,
    this.isOutOfStock = false,
    this.addons = const [],
    this.sortOrder = 0,
    this.dishCost,
    this.taxPercent,
    this.isTaxInclusive,
    this.calories = '',
    this.isVegetarian = false,
    this.isSpicy = false,
    this.isPopular = false,
    this.comboAvailable = false,
    this.mediumMealPriceAddition = 8.0,
    this.largeMealPriceAddition = 12.0,
    this.removableIngredients = const [],
  });

  /// Parses menu item variants / addons / addOns / modifiers / extras in both
  /// Map (`{ id: { name, variantprice, ... } }`) and List formats so menu display
  /// and pre-checkout price-drift validation always agree.
  static List<Map<String, dynamic>> parseAddonMaps(Map<String, dynamic> data) {
    final List<Map<String, dynamic>> parsedAddons = [];
    final rawAddons = data['variants'] ??
        data['addons'] ??
        data['addOns'] ??
        data['modifiers'] ??
        data['extras'];

    void addNormalized(Map<dynamic, dynamic> val, {String? fallbackId}) {
      final map = Map<String, dynamic>.from(val);
      map['id'] ??= fallbackId ?? '${parsedAddons.length}';
      map['name'] = (map['name'] ?? map['title'] ?? fallbackId ?? 'Add-on').toString();
      final rawP = map['variantprice'] ?? map['price'] ?? map['amount'];
      map['price'] = (rawP is num)
          ? rawP.toDouble()
          : (double.tryParse(rawP?.toString() ?? '') ?? 0.0);
      final rawMax = map['maxQuantity'] ?? map['maxCount'] ?? map['max'];
      map['maxQuantity'] = (rawMax is num)
          ? rawMax.toInt()
          : (int.tryParse(rawMax?.toString() ?? '') ?? 10);
      parsedAddons.add(map);
    }

    if (rawAddons is Map) {
      rawAddons.forEach((key, val) {
        if (val is Map) addNormalized(val, fallbackId: key.toString());
      });
    } else if (rawAddons is Iterable) {
      for (final val in rawAddons) {
        if (val is Map) addNormalized(val);
      }
    }
    return parsedAddons;
  }

  factory KioskMenuItem.fromDoc(
    DocumentSnapshot doc, {
    bool? isAvailableOverride,
    bool? isOutOfStockOverride,
    String? branchId,
  }) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    final parsedAddons = parseAddonMaps(data);

    double rawPrice = (data['price'] as num?)?.toDouble() ?? 0.0;
    if (branchId != null && branchId.isNotEmpty) {
      final branchPrices = data['branchPrices'] ?? data['branchPriceOverrides'];
      if (branchPrices is Map && branchPrices[branchId] is num) {
        final bp = (branchPrices[branchId] as num).toDouble();
        if (bp > 0) rawPrice = bp;
      }
    }

    // Calorie parsing
    String cal = data['calories']?.toString() ??
        data['kcal']?.toString() ??
        data['energy']?.toString() ??
        '';
    if (cal.isNotEmpty && !cal.toLowerCase().contains('cal')) {
      cal = '$cal kcal';
    }

    // Removable ingredients (if configured in dish settings)
    final rawRemovables = data['removables'] ?? data['removableIngredients'];
    List<String> removables = [];
    if (rawRemovables is List) {
      removables = rawRemovables.map((r) => r.toString().trim()).toList();
    }

    final bool isOOS = isOutOfStockOverride ?? false;
    final bool available = isAvailableOverride ?? (data['isAvailable'] != false);

    return KioskMenuItem(
      id: doc.id,
      name: data['name']?.toString() ?? 'Item',
      nameAr: data['name_ar']?.toString() ?? data['nameAr']?.toString() ?? '',
      description: data['description']?.toString() ?? '',
      descriptionAr:
          data['description_ar']?.toString() ?? data['descriptionAr']?.toString() ?? '',
      price: rawPrice,
      imageUrl: (data['imageUrl'] ??
              data['image'] ??
              data['image_url'] ??
              data['photoUrl'] ??
              data['thumbnailUrl'])
          ?.toString(),
      categoryId: data['categoryId']?.toString(),
      categoryName: data['categoryName']?.toString(),
      isAvailable: available,
      isOutOfStock: isOOS,
      addons: parsedAddons,
      sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
      dishCost: data['dishCost'] is num
          ? (data['dishCost'] as num).toDouble()
          : double.tryParse(data['dishCost']?.toString() ?? ''),
      taxPercent: data['taxPercent'] is num
          ? (data['taxPercent'] as num).toDouble()
          : double.tryParse(data['taxPercent']?.toString() ?? ''),
      isTaxInclusive: data.containsKey('isTaxInclusive')
          ? (data['isTaxInclusive'] == true)
          : (data.containsKey('taxInclusive')
              ? (data['taxInclusive'] == true)
              : null),
      calories: cal,
      isVegetarian: data['isVegetarian'] == true || data['isVeg'] == true,
      isSpicy: data['isSpicy'] == true,
      isPopular: data['isPopular'] == true || data['isFeatured'] == true,
      comboAvailable: data['comboAvailable'] == true || data['allowMealCombo'] == true,
      mediumMealPriceAddition:
          (data['mediumMealPriceAddition'] as num?)?.toDouble() ?? 8.0,
      largeMealPriceAddition:
          (data['largeMealPriceAddition'] as num?)?.toDouble() ?? 12.0,
      removableIngredients: removables,
    );
  }

  bool get hasAddons => addons.isNotEmpty;
}

// ── Payment Gateway Result ────────────────────────────────────────────────────

class PaymentGatewayResult {
  final bool isSuccess;
  final String transactionId;
  final String? authCode;
  final String? cardBrand;
  final String? last4;
  final String? errorMessage;

  const PaymentGatewayResult({
    required this.isSuccess,
    required this.transactionId,
    this.authCode,
    this.cardBrand,
    this.last4,
    this.errorMessage,
  });
}

// ── Payment Charged Recovery Exception ────────────────────────────────────────

/// Thrown when a card terminal payment succeeded but saving the Firestore order
/// failed after retries so the UI can show staff/customer the exact transaction
/// reference for manual reconciliation or refund.
class KioskPaymentChargedException implements Exception {
  final String transactionId;
  final String message;

  const KioskPaymentChargedException({
    required this.transactionId,
    required this.message,
  });

  @override
  String toString() => message;
}

// ── Service ───────────────────────────────────────────────────────────────────

class CustomerKioskService {
  CustomerKioskService._();
  static final CustomerKioskService instance = CustomerKioskService._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;
  static const String _kioskSettingsPath = 'config/kiosk_settings';

  String _branchSettingsPath(String branchId) =>
      branchId.isNotEmpty ? 'config/kiosk_settings_$branchId' : _kioskSettingsPath;

  static List<String> _capBranchIds(List<String> branchIds) => branchIds
      .map((id) => id.trim())
      .where((id) => id.isNotEmpty)
      .toSet()
      .take(10)
      .toList(growable: false);

  Timer? _telemetryTimer;
  KioskSettings _latestTelemetrySettings = const KioskSettings();
  String _telemetryBranchId = '';
  String _telemetryDeviceId = '';

  Future<String> getOrCreateDeviceId(String branchId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? id = prefs.getString('kiosk_device_id');
      if (id == null || id.isEmpty) {
        final randomPart = (1000 + math.Random().nextInt(9000)).toString();
        final timestampPart =
            DateTime.now().millisecondsSinceEpoch.toRadixString(36);
        id = 'kiosk_${branchId.isNotEmpty ? branchId : 'global'}_${timestampPart}_$randomPart';
        await prefs.setString('kiosk_device_id', id);
      }
      return id;
    } catch (_) {
      return 'kiosk_${branchId.isNotEmpty ? branchId : 'global'}_default';
    }
  }

  void startTelemetryHeartbeat({
    required String branchId,
    required KioskSettings settings,
    String? deviceId,
  }) {
    _telemetryTimer?.cancel();
    _telemetryBranchId = branchId;
    _latestTelemetrySettings = settings;
    _telemetryDeviceId = deviceId ??
        'kiosk_${branchId.isNotEmpty ? branchId : 'global'}_default';
    _sendHeartbeat(
      branchId: _telemetryBranchId,
      deviceId: _telemetryDeviceId,
      settings: _latestTelemetrySettings,
    );
    _telemetryTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      _sendHeartbeat(
        branchId: _telemetryBranchId,
        deviceId: _telemetryDeviceId,
        settings: _latestTelemetrySettings,
      );
    });
  }

  /// Keeps telemetry heartbeats in sync with live Firestore setting changes.
  void updateTelemetrySettings(KioskSettings settings) {
    _latestTelemetrySettings = settings;
    if (_telemetryTimer != null && _telemetryDeviceId.isNotEmpty) {
      _sendHeartbeat(
        branchId: _telemetryBranchId,
        deviceId: _telemetryDeviceId,
        settings: settings,
      );
    }
  }

  void stopTelemetryHeartbeat() {
    _telemetryTimer?.cancel();
    _telemetryTimer = null;
  }

  Future<void> _sendHeartbeat({
    required String branchId,
    required String deviceId,
    required KioskSettings settings,
  }) async {
    try {
      await _db.collection('kiosk_devices').doc(deviceId).set({
        'deviceId': deviceId,
        'branchId': branchId,
        'branchIds': branchId.isNotEmpty ? [branchId] : const <String>[],
        'isOnline': true,
        'isOutOfService': settings.isOutOfService,
        'kioskEnabled': settings.kioskEnabled,
        'lastHeartbeat': FieldValue.serverTimestamp(),
        'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('⚠️ Telemetry heartbeat failed: $e');
    }
  }

  static bool _isBranchDataOpen(Map<String, dynamic>? data) {
    if (data == null) return false;
    if (data['manuallyClosed'] == true) return false;
    if (data['manuallyOpened'] == true ||
        data['isOpen'] == true ||
        data['status'] == 'open' ||
        data['isScheduledOpen'] == true) {
      return true;
    }
    if (data['isOpen'] == false) return false;
    // Closed by default if doc omits all open-state markers
    return false;
  }

  Stream<bool> watchBranchStatus(String branchId) {
    if (branchId.trim().isEmpty) return Stream.value(false);
    try {
      return _db
          .collection(AppConstants.collectionBranch)
          .doc(branchId.trim())
          .snapshots()
          .map((doc) => doc.exists && _isBranchDataOpen(doc.data()))
          .handleError((e) {
        debugPrint('⚠️ watchBranchStatus error for $branchId: $e');
      });
    } catch (_) {
      return Stream.value(false);
    }
  }

  Stream<KioskSettings> watchSettings({String? branchId}) {
    final path = _branchSettingsPath(branchId ?? '');
    return _db.doc(path).snapshots().asyncMap((snap) async {
      if (snap.exists) {
        return KioskSettings.fromMap(snap.data() ?? {});
      }
      if (path != _kioskSettingsPath) {
        final globalSnap = await _db.doc(_kioskSettingsPath).get();
        if (globalSnap.exists) {
          return KioskSettings.fromMap(globalSnap.data() ?? {});
        }
      }
      return const KioskSettings();
    });
  }

  Future<KioskSettings> getSettings({String? branchId}) async {
    try {
      final path = _branchSettingsPath(branchId ?? '');
      final snap = await _db.doc(path).get().timeout(
            const Duration(seconds: 8),
          );
      if (snap.exists) {
        return KioskSettings.fromMap(snap.data() ?? {});
      }
      if (path != _kioskSettingsPath) {
        final globalSnap = await _db.doc(_kioskSettingsPath).get().timeout(
              const Duration(seconds: 5),
            );
        if (globalSnap.exists) {
          return KioskSettings.fromMap(globalSnap.data() ?? {});
        }
      }
      return const KioskSettings();
    } catch (e) {
      debugPrint('⚠️ KioskService: could not load settings — $e');
      return const KioskSettings();
    }
  }

  Future<void> updateKioskServiceStatus({
    required bool isOutOfService,
    String? reason,
    String? branchId,
  }) async {
    try {
      final path = _branchSettingsPath(branchId ?? '');
      await _db.doc(path).set({
        'isOutOfService': isOutOfService,
        if (reason != null) 'outOfServiceMessage': reason,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('⚠️ Failed to update kiosk status: $e');
      rethrow;
    }
  }

  /// Secure server-side Kiosk Manager Exit PIN management (salted scrypt hash).
  Future<void> setManagerPin({
    required String pin,
    String? branchId,
  }) async {
    final fn = FirebaseFunctions.instanceFor(region: 'us-central1');
    await fn.httpsCallable('setKioskManagerPin').call({
      'branchId': branchId ?? '',
      'pin': pin.trim(),
    });
  }

  Future<Map<String, dynamic>> verifyManagerPin({
    required String pin,
    String? branchId,
  }) async {
    final fn = FirebaseFunctions.instanceFor(region: 'us-central1');
    final res = await fn.httpsCallable('verifyKioskManagerPin').call({
      'branchId': branchId ?? '',
      'pin': pin.trim(),
    });
    return Map<String, dynamic>.from(res.data as Map? ?? const {});
  }

  /// Live stream of real branch tables synced with Admin Floor Plan & Waiter app.
  Stream<List<KioskTable>> watchBranchTables(String branchId) {
    if (branchId.trim().isEmpty) return const Stream.empty();
    return _db
        .collection(AppConstants.collectionBranch)
        .doc(branchId.trim())
        .snapshots()
        .map((snap) {
      final data = snap.data();
      if (data == null) return const <KioskTable>[];
      Map<String, dynamic>? rawTables;
      for (final root in const ['Tables', 'DineInTables', 'tables']) {
        final candidate = data[root];
        if (candidate is Map && candidate.isNotEmpty) {
          rawTables = Map<String, dynamic>.from(candidate);
          break;
        }
      }
      if (rawTables == null) return const <KioskTable>[];
      final tables = <KioskTable>[];
      rawTables.forEach((key, value) {
        if (value is! Map) return;
        final m = Map<String, dynamic>.from(value);
        final rawStatus = (m['status'] ?? 'available').toString().trim().toLowerCase();
        final normStatus = rawStatus == 'needs_cleaning' ? 'dirty' : rawStatus;
        final numStr = (m['tableNumber'] ?? m['number'] ?? key).toString().trim();
        final nameStr = (m['tableName'] ?? m['name'] ?? 'Table $numStr').toString().trim();
        final cap = (m['capacity'] is num)
            ? (m['capacity'] as num).toInt()
            : (int.tryParse(m['seats']?.toString() ?? '') ?? 4);
        tables.add(KioskTable(
          id: key.toString(),
          number: numStr,
          name: nameStr,
          capacity: cap,
          status: normStatus,
          occupiedSource: m['occupiedSource']?.toString(),
          currentOrderId: m['currentOrderId']?.toString(),
        ));
      });
      tables.sort((a, b) {
        final ai = int.tryParse(a.number.replaceAll(RegExp(r'\D'), ''));
        final bi = int.tryParse(b.number.replaceAll(RegExp(r'\D'), ''));
        if (ai != null && bi != null && ai != bi) return ai.compareTo(bi);
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return tables;
    });
  }

  /// Live stream of real active Firebase combo deals for the given branches.
  Stream<List<ComboModel>> watchBranchCombos(List<String> branchIds) {
    final scopedIds = _capBranchIds(branchIds);
    if (scopedIds.isEmpty) return const Stream.empty();
    return _db
        .collection('combos')
        .where('branchIds', arrayContainsAny: scopedIds)
        .snapshots()
        .map((snap) {
      final now = TimeUtils.nowQatar();
      final combos = snap.docs
          .where((d) =>
              DiscountEngine.isComboAvailableNow(d.data(), now, channel: 'kiosk'))
          .map((d) => ComboModel.fromMap(d.data(), d.id))
          .toList();
      combos.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      return combos;
    });
  }

  /// Live stream of active `promoSales` documents scoped to the branch & kiosk channel.
  Stream<List<PromoSaleModel>> watchActivePromoSales(List<String> branchIds) {
    final scopedIds = _capBranchIds(branchIds);
    if (scopedIds.isEmpty) return Stream.value(const <PromoSaleModel>[]);
    return _db
        .collection('promoSales')
        .where('branchIds', arrayContainsAny: scopedIds)
        .snapshots()
        .map((snap) {
      final now = TimeUtils.nowQatar();
      final sales = snap.docs
          .map((d) => PromoSaleModel.fromMap(d.data(), d.id))
          .where((s) {
            if (!s.isActive) return false;
            if (now.isBefore(s.startDate)) return false;
            if (now.isAfter(s.endDate)) return false;
            if (s.channelScope.isNotEmpty &&
                !s.channelScope
                    .map((c) => c.trim().toLowerCase())
                    .contains('kiosk')) {
              return false;
            }
            return true;
          })
          .toList();
      sales.sort((a, b) => b.priority.compareTo(a.priority));
      return sales;
    }).handleError((Object error, StackTrace stack) {
      debugPrint('⚠️ Error watching active kiosk promoSales: $error');
    });
  }

  /// Pure ordering helper: active combos with images first, then active promo
  /// sales with images, then popular/featured menu items with images.
  static List<KioskShowcaseSlide> buildShowcaseSlides({
    required List<ComboModel> combos,
    required List<PromoSaleModel> promos,
    required List<KioskMenuItem> menuItems,
    required String currency,
    int maxSlides = 8,
  }) {
    final slides = <KioskShowcaseSlide>[];
    final seenUrls = <String>{};

    for (final c in combos) {
      final url = c.imageUrl?.trim() ?? '';
      if (url.isEmpty || !seenUrls.add(url)) continue;
      final hasSavings =
          c.originalTotalPrice > c.comboPrice + 0.01 && c.comboPrice > 0;
      slides.add(
        KioskShowcaseSlide(
          id: 'combo_${c.comboId}',
          type: KioskShowcaseSlideType.combo,
          badgeEn: 'COMBO DEAL',
          badgeAr: 'عرض كومبو',
          title: c.name,
          titleAr: (c.nameAr?.trim().isNotEmpty == true) ? c.nameAr! : c.name,
          subtitle: c.description,
          subtitleAr: (c.descriptionAr?.trim().isNotEmpty == true)
              ? c.descriptionAr!
              : c.description,
          imageUrl: url,
          priceLabel: '$currency ${c.comboPrice.toStringAsFixed(2)}',
          originalPriceLabel: hasSavings
              ? '$currency ${c.originalTotalPrice.toStringAsFixed(2)}'
              : null,
          combo: c,
        ),
      );
      if (slides.length >= maxSlides) return slides;
    }

    for (final p in promos) {
      final url = p.imageUrl.trim();
      if (url.isEmpty || !seenUrls.add(url)) continue;
      final badgeEn = p.discountType == 'percentage'
          ? '${p.discountValue.toStringAsFixed(p.discountValue % 1 == 0 ? 0 : 1)}% OFF'
          : '$currency ${p.discountValue.toStringAsFixed(2)} OFF';
      final badgeAr = p.discountType == 'percentage'
          ? 'خصم ${p.discountValue.toStringAsFixed(p.discountValue % 1 == 0 ? 0 : 1)}%'
          : 'خصم $currency ${p.discountValue.toStringAsFixed(2)}';
      slides.add(
        KioskShowcaseSlide(
          id: 'promo_${p.saleId}',
          type: KioskShowcaseSlideType.promo,
          badgeEn: badgeEn,
          badgeAr: badgeAr,
          title: p.name,
          titleAr: (p.nameAr?.trim().isNotEmpty == true) ? p.nameAr! : p.name,
          subtitle: p.description,
          subtitleAr: (p.descriptionAr?.trim().isNotEmpty == true)
              ? p.descriptionAr!
              : p.description,
          imageUrl: url,
        ),
      );
      if (slides.length >= maxSlides) return slides;
    }

    final featuredItems = menuItems
        .where((i) =>
            i.isAvailable &&
            !i.isOutOfStock &&
            (i.imageUrl?.trim().isNotEmpty ?? false))
        .toList()
      ..sort((a, b) {
        if (a.isPopular == b.isPopular) return 0;
        return a.isPopular ? -1 : 1;
      });

    for (final item in featuredItems) {
      final url = item.imageUrl!.trim();
      if (!seenUrls.add(url)) continue;
      slides.add(
        KioskShowcaseSlide(
          id: 'item_${item.id}',
          type: KioskShowcaseSlideType.featuredItem,
          badgeEn: item.isPopular ? 'BESTSELLER' : 'FRESH FROM WOK',
          badgeAr: item.isPopular ? 'الأكثر طلباً' : 'طازج الآن',
          title: item.name,
          titleAr: item.nameAr.trim().isNotEmpty ? item.nameAr : item.name,
          subtitle: item.description,
          subtitleAr: item.descriptionAr.trim().isNotEmpty
              ? item.descriptionAr
              : item.description,
          imageUrl: url,
          priceLabel: '$currency ${item.price.toStringAsFixed(2)}',
          menuItem: item,
        ),
      );
      if (slides.length >= maxSlides) return slides;
    }

    return slides;
  }

  /// Combined live stream of real offers, combos, and featured dishes for the
  /// attract screen carousel. Emits immediately even if one collection is empty.
  Stream<List<KioskShowcaseSlide>> watchShowcaseSlides({
    required List<String> branchIds,
    required String currency,
  }) {
    if (branchIds.isEmpty) {
      return Stream.value(const <KioskShowcaseSlide>[]);
    }
    final combos$ = watchBranchCombos(branchIds)
        .onErrorReturn(const <ComboModel>[])
        .startWith(const <ComboModel>[]);
    final promos$ = watchActivePromoSales(branchIds)
        .onErrorReturn(const <PromoSaleModel>[])
        .startWith(const <PromoSaleModel>[]);
    final items$ = watchMenuItems(branchIds: branchIds)
        .onErrorReturn(const <KioskMenuItem>[])
        .startWith(const <KioskMenuItem>[]);

    return Rx.combineLatest3<List<ComboModel>, List<PromoSaleModel>,
        List<KioskMenuItem>, List<KioskShowcaseSlide>>(
      combos$,
      promos$,
      items$,
      (combos, promos, items) => buildShowcaseSlides(
        combos: combos,
        promos: promos,
        menuItems: items,
        currency: currency,
      ),
    );
  }

  Future<void> saveSettings(KioskSettings settings, {String? branchId}) async {
    try {
      final path = _branchSettingsPath(branchId ?? '');
      await _db.doc(path).set({
        ...settings.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)).timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint('⚠️ CustomerKioskService.saveSettings error: $e');
      rethrow;
    }
  }

  // ── Menu Categories ───────────────────────────────────────────────────────────

  // In-memory + local storage category cache for instant, flicker-free rail renders.
  final Map<String, List<KioskCategory>> _categoriesMemoryCache = {};
  final Map<String, Stream<List<KioskCategory>>> _categoriesStreams = {};

  String _categoriesCacheKey(List<String> scopedIds) {
    final sorted = List<String>.from(scopedIds)..sort();
    return sorted.join(',');
  }

  Future<List<KioskCategory>?> _readCachedCategories(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('kiosk_categories_cache_$key');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map((m) => KioskCategory.fromCacheMap(Map<String, dynamic>.from(m)))
          .where((c) => c.id.isNotEmpty)
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCachedCategories(
    String key,
    List<KioskCategory> cats,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(cats.map((c) => c.toCacheMap()).toList());
      await prefs.setString('kiosk_categories_cache_$key', encoded);
    } catch (_) {}
  }

  /// Clears cached kiosk categories (e.g. when manager triggers "Refresh Menu").
  void clearCategoryCache() {
    _categoriesMemoryCache.clear();
    _categoriesStreams.clear();
  }

  Stream<List<KioskCategory>> watchCategories(List<String> branchIds) {
    final scopedIds = _capBranchIds(branchIds);
    if (scopedIds.isEmpty) return const Stream.empty();
    final cacheKey = _categoriesCacheKey(scopedIds);

    final existing = _categoriesStreams[cacheKey];
    if (existing != null) return existing;

    final live$ = _db
        .collection(AppConstants.collectionMenuCategories)
        .where('branchIds', arrayContainsAny: scopedIds)
        .snapshots()
        .map((snap) {
      final cats = snap.docs.map(KioskCategory.fromDoc).toList();
      cats.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      _categoriesMemoryCache[cacheKey] = cats;
      unawaited(_writeCachedCategories(cacheKey, cats));
      return cats;
    });

    final cached = _categoriesMemoryCache[cacheKey];
    Stream<List<KioskCategory>> stream;
    if (cached != null) {
      stream = live$.startWith(cached);
    } else {
      stream = Stream.fromFuture(_readCachedCategories(cacheKey))
          .where((c) => c != null && c.isNotEmpty)
          .cast<List<KioskCategory>>()
          .doOnData((c) => _categoriesMemoryCache.putIfAbsent(cacheKey, () => c))
          .concatWith([live$]);
    }

    final shared = stream.shareReplay(maxSize: 1);
    _categoriesStreams[cacheKey] = shared;
    return shared;
  }

  // ── Menu Items ────────────────────────────────────────────────────────────────

  Stream<List<KioskMenuItem>> watchMenuItems({
    required List<String> branchIds,
    String? categoryId,
    bool ingredientTrackingEnabled = true,
  }) {
    final scopedIds = _capBranchIds(branchIds);
    if (scopedIds.isEmpty) return const Stream.empty();
    Query<Map<String, dynamic>> query = _db
        .collection(AppConstants.collectionMenuItems)
        .where('branchIds', arrayContainsAny: scopedIds);

    if (categoryId != null && categoryId.isNotEmpty) {
      query = query.where('categoryId', isEqualTo: categoryId);
    }

    return query.snapshots().map((snap) {
      final List<KioskMenuItem> items = [];
      for (final doc in snap.docs) {
        final data = doc.data();

        // 1. "Available for order" toggle check:
        // When master isAvailable is false or availableForOrder is false, or kiosk channel is disabled -> HIDE completely!
        final isMasterAvailable = (data['isAvailable'] != false) &&
            (data['availableForOrder'] != false);
        final channelAvail = data['channelAvailability'];
        final rawBranchAvail = data['channelAvailabilityByBranch'];
        final branchChannelAvail = (rawBranchAvail is Map &&
                scopedIds.length == 1 &&
                rawBranchAvail[scopedIds.first] is Map)
            ? rawBranchAvail[scopedIds.first] as Map
            : null;
        final isKioskChannelAllowed =
            (branchChannelAvail == null || branchChannelAvail['kiosk'] != false) &&
                (channelAvail == null ||
                    (channelAvail is Map && channelAvail['kiosk'] != false));

        if (!isMasterAvailable || !isKioskChannelAllowed) {
          // Completely hide from kiosk menu!
          continue;
        }

        // 2. Out of Stock check (manual branch OOS or computed ingredient OOS):
        final isOOS = OutOfStockResolver.isOutOfStockForAnyBranch(
              data,
              scopedIds,
              ingredientTrackingEnabled: ingredientTrackingEnabled,
            ) ||
            (data['isOutOfStock'] == true);

        final item = KioskMenuItem.fromDoc(
          doc,
          isAvailableOverride: !isOOS,
          isOutOfStockOverride: isOOS,
          branchId: scopedIds.length == 1 ? scopedIds.first : null,
        );
        items.add(item);
      }

      items.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      return items;
    });
  }

  // ── Card Terminal Adapter Guard (Pay-at-Counter MVP) ───────────────────────

  /// Real EFTPOS terminal integration is not configured yet.
  /// Never return fake approved payments in production.
  Future<PaymentGatewayResult> processKioskCardPayment({
    required double amount,
    required String currency,
    void Function(KioskGatewayStatus status)? onStatusChange,
  }) async {
    onStatusChange?.call(KioskGatewayStatus.error);
    return const PaymentGatewayResult(
      isSuccess: false,
      transactionId: '',
      errorMessage:
          'Card payment at this kiosk is not enabled yet. Please pay at the counter or with your waiter.',
    );
  }

  // ── Two-Phase Commit State Machine ──────────────────────────────────────────

  Future<String> recordPaymentDraft({
    required String branchId,
    required double total,
    required List<KioskCartItem> cartItems,
    required KioskOrderType orderType,
    String? tableId,
    String? tableNumber,
    String? tableName,
    String? operationId,
    String? customerName,
    String? customerPhone,
    required KioskSettings settings,
  }) async {
    final draftId = 'draft_${branchId}_${DateTime.now().millisecondsSinceEpoch}';
    try {
      await _db.collection('kiosk_pending_transactions').doc(draftId).set({
        'draftId': draftId,
        'branchId': branchId,
        'branchIds': branchId.isNotEmpty ? [branchId] : const <String>[],
        'total': total,
        'orderType': orderType == KioskOrderType.dineIn ? 'dine_in' : 'takeaway',
        'tableNumber': tableNumber,
        'customerName': customerName,
        'customerPhone': customerPhone,
        'itemCount': cartItems.fold(0, (acc, i) => acc + i.quantity),
        'currency': settings.currency,
        'status': 'authorizing',
        'createdAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('⚠️ Could not record payment draft: $e');
    }
    return draftId;
  }

  Future<void> updatePaymentDraft({
    required String draftId,
    required String status,
    String? transactionId,
    String? orderId,
    String? error,
  }) async {
    if (draftId.isEmpty) return;
    try {
      await _db.collection('kiosk_pending_transactions').doc(draftId).set({
        'status': status,
        if (transactionId != null) 'transactionId': transactionId,
        if (orderId != null) 'orderId': orderId,
        if (error != null) 'error': error,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('⚠️ Could not update payment draft $draftId: $e');
    }
  }

  // ── Order submission ──────────────────────────────────────────────────────────

  Future<String> submitKioskOrder({
    required String branchId,
    required List<KioskCartItem> cartItems,
    required KioskOrderType orderType,
    String? tableId,
    String? tableNumber,
    String? tableName,
    String? operationId,
    String? customerName,
    String? customerPhone,
    required KioskSettings settings,
    required bool isBranchOpen,
    KioskPaymentChoice paymentChoice = KioskPaymentChoice.counter,
    String? transactionId,
    String? cardBrand,
    String? last4,
  }) async {
    if (!isBranchOpen) {
      throw Exception(
          'Branch is currently closed. We cannot accept orders right now.');
    }
    if (branchId.trim().isEmpty) {
      throw Exception('Branch ID is required to submit kiosk order.');
    }
    if (cartItems.isEmpty) {
      throw Exception('Cart is empty.');
    }

    // Compulsory Qatar mobile number check (defense-in-depth beyond UI).
    final rawPhone = customerPhone?.trim() ?? '';
    if (!QatarPhoneValidator.isValidQatarMobile(rawPhone)) {
      throw Exception(
          'A valid 8-digit Qatar mobile number is required to place your order.');
    }
    final normalizedPhone = QatarPhoneValidator.formatInternational(rawPhone);

    // Dine-in table requirement check (defense-in-depth beyond UI).
    // Respect per-branch food-court / counter_service mode from `settings/pos_config`:
    // when a branch is set to counter_service or hybrid, table selection is optional.
    await PosOrderSettingsService.instance.ensureLoaded();
    final isCounterModeAllowed =
        PosOrderSettingsService.instance.isCounterDineInAllowed(branchId);
    final isCounterOnlyBranch = PosOrderSettingsService.instance
            .resolveDineInServiceMode(branchId) ==
        DineInServiceMode.counterService;
    final cleanTableId = isCounterOnlyBranch ? '' : (tableId?.trim() ?? '');
    final isCounterDineIn =
        orderType == KioskOrderType.dineIn && cleanTableId.isEmpty;
    final effectivePager = isCounterDineIn
        ? (() {
            final candidate = (tableNumber ?? '').trim();
            if (candidate.isEmpty) return '';
            return candidate.length > 20 ? candidate.substring(0, 20) : candidate;
          })()
        : '';
    if (orderType == KioskOrderType.dineIn &&
        settings.requireTableNumberForDineIn &&
        !isCounterModeAllowed &&
        cleanTableId.isEmpty) {
      throw Exception(
          'Please select an available table before placing your Dine In order.');
    }

    // Basic cart integrity checks before hitting Firestore.
    for (final item in cartItems) {
      if (item.productId.trim().isEmpty) {
        throw Exception('Invalid item in cart. Please remove it and try again.');
      }
      if (item.quantity <= 0 || item.quantity > 99) {
        throw Exception(
            'Invalid quantity for "${item.name}". Please review your cart.');
      }
      if (item.price.isNaN || item.price.isInfinite || item.price < 0) {
        throw Exception(
            'Invalid price for "${item.name}". Please remove it and try again.');
      }
      if (item.comboPriceAddition.isNaN ||
          item.comboPriceAddition.isInfinite ||
          item.comboPriceAddition < 0) {
        throw Exception(
            'Invalid meal upgrade price for "${item.name}". Please review your cart.');
      }
      for (final addon in item.addons) {
        if (addon.price.isNaN || addon.price.isInfinite || addon.price < 0) {
          throw Exception(
              'Invalid add-on price for "${item.name}". Please review your cart.');
        }
      }
    }

    // Re-check branch open state & ingredient tracking flag from server at submit time.
    bool ingredientTrackingEnabled = true;
    try {
      final branchSnap = await _db
          .collection(AppConstants.collectionBranch)
          .doc(branchId.trim())
          .get()
          .timeout(const Duration(seconds: 8));
      if (!branchSnap.exists || !_isBranchDataOpen(branchSnap.data())) {
        throw Exception(
            'Branch is currently closed. We cannot accept orders right now.');
      }
      final bData = branchSnap.data();
      if (bData != null && bData['ingredientTrackingEnabled'] is bool) {
        ingredientTrackingEnabled = bData['ingredientTrackingEnabled'] as bool;
      }
    } catch (e) {
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('branch is currently closed')) rethrow;
      if (errStr.contains('offline') ||
          errStr.contains('network') ||
          errStr.contains('unavailable') ||
          errStr.contains('timeout') ||
          errStr.contains('deadline')) {
        throw Exception(
            'Network connection lost while verifying branch status. Please try again.');
      }
      rethrow;
    }

    // Real-time parallel pre-checkout validation:
    // - Combo deals validated against `combos/{comboId}` + their component `menu_items`
    // - Regular dishes validated against `menu_items/{productId}` including base price,
    //   meal upgrade price, and add-on existence/price drift.
    final uniqueMenuIds = <String>{};
    final uniqueComboIds = <String>{};
    for (final item in cartItems) {
      if (item.isComboDeal) {
        uniqueComboIds.add((item.comboDealId ?? item.productId).trim());
      } else {
        uniqueMenuIds.add(item.productId.trim());
      }
    }

    Future<DocumentSnapshot<Map<String, dynamic>>> fetchDoc(
      String collection,
      String id,
    ) async {
      try {
        return await _db
            .collection(collection)
            .doc(id)
            .get()
            .timeout(const Duration(seconds: 8));
      } catch (e) {
        final errStr = e.toString().toLowerCase();
        if (errStr.contains('offline') ||
            errStr.contains('network') ||
            errStr.contains('unavailable') ||
            errStr.contains('timeout') ||
            errStr.contains('deadline')) {
          throw Exception(
              'Network connection lost while verifying your order. Please try again.');
        }
        rethrow;
      }
    }

    final menuDocMap = <String, DocumentSnapshot<Map<String, dynamic>>>{};
    final comboDocMap = <String, DocumentSnapshot<Map<String, dynamic>>>{};

    final menuFutures = uniqueMenuIds.map((id) async {
      menuDocMap[id] = await fetchDoc(AppConstants.collectionMenuItems, id);
    });
    final comboFutures = uniqueComboIds.map((id) async {
      comboDocMap[id] = await fetchDoc('combos', id);
    });
    await Future.wait([...menuFutures, ...comboFutures]);

    final qatarNow = TimeUtils.nowQatar();
    final comboComponentIdsToFetch = <String>{};
    final comboQuantitiesById = <String, int>{};
    for (final item in cartItems) {
      if (!item.isComboDeal) continue;
      final cid = (item.comboDealId ?? item.productId).trim();
      comboQuantitiesById[cid] = (comboQuantitiesById[cid] ?? 0) + item.quantity;
    }

    for (final item in cartItems) {
      if (!item.isComboDeal) continue;
      final cid = (item.comboDealId ?? item.productId).trim();
      final snap = comboDocMap[cid];
      if (snap == null || !snap.exists || snap.data() == null) {
        throw Exception(
            'Combo "${item.name}" is no longer available. Please remove it from your cart.');
      }
      final data = snap.data()!;
      final combo = ComboModel.fromMap(data, snap.id);
      if (!DiscountEngine.isComboAvailableNow(data, qatarNow, channel: 'kiosk')) {
        throw Exception(
            'Combo "${item.name}" is currently unavailable. Please remove it from your cart.');
      }
      final totalQtyForCombo = comboQuantitiesById[cid] ?? item.quantity;
      if (combo.maxQuantityPerOrder > 0 &&
          totalQtyForCombo > combo.maxQuantityPerOrder) {
        throw Exception(
            'Maximum ${combo.maxQuantityPerOrder} of "${item.name}" allowed per order.');
      }
      if (combo.comboPrice >= 0 && (combo.comboPrice - item.price).abs() > 0.01) {
        throw Exception(
            'Price for combo "${item.name}" was just updated. Please remove and re-add it to refresh your total.');
      }
      for (final compId in combo.itemIds) {
        final trimmed = compId.trim();
        if (trimmed.isNotEmpty && !menuDocMap.containsKey(trimmed)) {
          comboComponentIdsToFetch.add(trimmed);
        }
      }
    }

    if (comboComponentIdsToFetch.isNotEmpty) {
      await Future.wait(comboComponentIdsToFetch.map((id) async {
        menuDocMap[id] = await fetchDoc(AppConstants.collectionMenuItems, id);
      }));
    }

    bool isMenuItemDataSoldOut(Map<String, dynamic> data) {
      final channelAvail = data['channelAvailability'];
      final rawBranchAvail = data['channelAvailabilityByBranch'];
      final branchChannelAvail = (rawBranchAvail is Map &&
              branchId.isNotEmpty &&
              rawBranchAvail[branchId] is Map)
          ? rawBranchAvail[branchId] as Map
          : null;
      final isKioskChannelAllowed =
          (branchChannelAvail == null || branchChannelAvail['kiosk'] != false) &&
              (channelAvail == null ||
                  (channelAvail is Map && channelAvail['kiosk'] != false));
      return OutOfStockResolver.isOutOfStockForAnyBranch(
            data,
            [branchId],
            ingredientTrackingEnabled: ingredientTrackingEnabled,
          ) ||
          (data['isOutOfStock'] == true) ||
          (data['isAvailable'] == false) ||
          (data['availableForOrder'] == false) ||
          !isKioskChannelAllowed;
    }

    for (final item in cartItems) {
      if (item.isComboDeal) {
        final cid = (item.comboDealId ?? item.productId).trim();
        final combo = ComboModel.fromMap(comboDocMap[cid]!.data()!, cid);
        for (final compId in combo.itemIds) {
          final compSnap = menuDocMap[compId.trim()];
          if (compSnap == null || !compSnap.exists || compSnap.data() == null ||
              isMenuItemDataSoldOut(compSnap.data()!)) {
            throw Exception(
                'Combo "${item.name}" has a sold-out item right now. Please remove it from your cart.');
          }
        }
        continue;
      }

      final docSnap = menuDocMap[item.productId.trim()];
      if (docSnap == null || !docSnap.exists || docSnap.data() == null) {
        throw Exception(
            'Item "${item.name}" is no longer available. Please remove it from your cart.');
      }
      final data = docSnap.data()!;
      if (isMenuItemDataSoldOut(data)) {
        throw Exception(
            'Item "${item.name}" is currently sold out. Please remove it from your cart.');
      }

      // Check base price drift (respecting branch-level price overrides).
      double serverPrice = (data['price'] as num?)?.toDouble() ?? item.price;
      final branchPrices = data['branchPrices'] ?? data['branchPriceOverrides'];
      if (branchPrices is Map && branchPrices[branchId] is num) {
        final bp = (branchPrices[branchId] as num).toDouble();
        if (bp > 0) serverPrice = bp;
      }
      if (serverPrice >= 0 && (serverPrice - item.price).abs() > 0.01) {
        throw Exception(
            'Price for "${item.name}" was just updated. Please remove and re-add it to refresh your total.');
      }

      // Check meal upgrade price drift.
      if (item.comboType == KioskComboMealType.mediumMeal) {
        final serverAdd =
            (data['mediumMealPriceAddition'] as num?)?.toDouble() ?? 8.0;
        if ((serverAdd - item.comboPriceAddition).abs() > 0.01) {
          throw Exception(
              'Meal upgrade price for "${item.name}" was updated. Please remove and re-add it.');
        }
      } else if (item.comboType == KioskComboMealType.largeMeal) {
        final serverAdd =
            (data['largeMealPriceAddition'] as num?)?.toDouble() ?? 12.0;
        if ((serverAdd - item.comboPriceAddition).abs() > 0.01) {
          throw Exception(
              'Meal upgrade price for "${item.name}" was updated. Please remove and re-add it.');
        }
      }

      // Check add-on existence and price drift (supports Map & List variants/modifiers).
      if (item.addons.isNotEmpty) {
        final serverAddons = KioskMenuItem.parseAddonMaps(data);
        for (final chosen in item.addons) {
          Map<String, dynamic>? matched;
          final chosenId = chosen.id?.trim() ?? '';
          final chosenName = chosen.name.trim().toLowerCase();
          for (final m in serverAddons) {
            final sId = m['id']?.toString().trim() ?? '';
            final sName = m['name']?.toString().trim().toLowerCase() ?? '';
            if ((chosenId.isNotEmpty && sId == chosenId) ||
                (chosenName.isNotEmpty && sName == chosenName)) {
              matched = m;
              break;
            }
          }
          if (matched == null) {
            throw Exception(
                'Add-on "${chosen.name}" for "${item.name}" is no longer available. Please remove and re-add the item.');
          }
          final serverAddonPrice = (matched['price'] as num?)?.toDouble() ?? 0.0;
          if ((serverAddonPrice - chosen.price).abs() > 0.01) {
            throw Exception(
                'Add-on price for "${chosen.name}" was just updated. Please remove and re-add "${item.name}".');
          }
        }
      }
    }

    final posItems = cartItems.map((i) => i.toPosCartItem()).toList();
    final subtotal = double.parse(
      posItems.fold(0.0, (acc, i) => acc + i.subtotal).toStringAsFixed(2),
    ).clamp(0.0, 999999.0);

    // Evaluate active promoSales for this branch & kiosk channel at checkout
    List<PromoSaleModel> activeSales = const [];
    try {
      final promoSnap = await _db
          .collection('promoSales')
          .where('branchIds', arrayContains: branchId)
          .get();
      activeSales = promoSnap.docs
          .map((d) => PromoSaleModel.fromMap(d.data(), d.id))
          .toList();
    } catch (e) {
      debugPrint('⚠️ Failed to fetch promoSales at kiosk checkout: $e');
    }

    final discountLines = <DiscountCartLine>[];
    for (int idx = 0; idx < cartItems.length; idx++) {
      final srcItem = cartItems[idx];
      final posItem = posItems[idx];
      discountLines.add(DiscountCartLine(
        productId: srcItem.productId,
        categoryId: srcItem.categoryId,
        unitPrice: srcItem.unitPrice,
        quantity: srcItem.quantity,
        lineSubtotal: posItem.subtotal,
        isComboDeal: srcItem.isComboDeal,
      ));
    }

    final promoResult = DiscountEngine.evaluatePromoSales(
      sales: activeSales,
      lines: discountLines,
      subtotal: subtotal,
      channel: 'kiosk',
      nowQatar: qatarNow,
    );
    final promoDiscount = promoResult.discountAmount;

    // Respect per-item taxPercent / isTaxInclusive when present on menu docs
    double rawExclusiveTax = 0.0;
    double rawInclusiveTax = 0.0;
    for (int idx = 0; idx < cartItems.length; idx++) {
      final srcItem = cartItems[idx];
      final lineSub = posItems[idx].subtotal;
      double itemTaxPct = settings.taxPercent;
      bool itemIsTaxInclusive = false;
      if (!srcItem.isComboDeal) {
        final menuData = menuDocMap[srcItem.productId.trim()]?.data();
        if (menuData != null) {
          final rawPct = menuData['taxPercent'];
          final parsedPct = rawPct is num
              ? rawPct.toDouble()
              : double.tryParse(rawPct?.toString() ?? '');
          if (parsedPct != null && parsedPct.isFinite && parsedPct >= 0) {
            itemTaxPct = parsedPct;
          }
          if (menuData.containsKey('isTaxInclusive')) {
            itemIsTaxInclusive = menuData['isTaxInclusive'] == true;
          } else if (menuData.containsKey('taxInclusive')) {
            itemIsTaxInclusive = menuData['taxInclusive'] == true;
          }
        }
      }
      if (itemTaxPct <= 0) continue;
      if (itemIsTaxInclusive) {
        rawInclusiveTax += lineSub * (itemTaxPct / (100.0 + itemTaxPct));
      } else {
        rawExclusiveTax += lineSub * (itemTaxPct / 100.0);
      }
    }

    final effectiveTax = DiscountEngine.computeEffectiveTax(
      subtotal: subtotal,
      orderDiscount: promoDiscount,
      exclusiveTax: rawExclusiveTax,
      inclusiveTax: rawInclusiveTax,
    );
    final exclusiveTaxAmount = effectiveTax.exclusiveTax.clamp(0.0, 999999.0);
    final inclusiveTaxAmount = effectiveTax.inclusiveTax.clamp(0.0, 999999.0);
    final taxAmount = effectiveTax.totalTax.clamp(0.0, 999999.0);

    final total = double.parse(
      ((subtotal - promoDiscount).clamp(0.0, double.infinity) +
              exclusiveTaxAmount)
          .toStringAsFixed(2),
    );

    if (total.isNaN || total.isInfinite || total < 0) {
      throw Exception('Invalid order total.');
    }

    final isPaidAtKiosk = paymentChoice == KioskPaymentChoice.payHere;

    final actor = PosMutationActor.current(
      role: 'kiosk',
      branchIds: [branchId],
    );

    final resolvedOperationId = (operationId != null && operationId.trim().isNotEmpty)
        ? operationId.trim()
        : 'kiosk_${branchId}_${DateTime.now().microsecondsSinceEpoch}';

    final normalizedOrderType = orderType == KioskOrderType.dineIn
        ? AppConstants.orderTypeDineIn
        : AppConstants.orderTypeTakeaway;

    final cleanTableNumber = tableNumber?.trim() ?? '';
    final cleanTableName = tableName?.trim() ?? '';

    final orderItemMaps = <Map<String, dynamic>>[];
    for (int idx = 0; idx < posItems.length; idx++) {
      final map = posItems[idx].toOrderItemMap();
      final srcItem = cartItems[idx];
      if (srcItem.isComboDeal) {
        final cid = (srcItem.comboDealId ?? srcItem.productId).trim();
        final comboSnap = comboDocMap[cid];
        final comboData = comboSnap?.data();
        final combo =
            comboData != null ? ComboModel.fromMap(comboData, cid) : null;
        map['isCombo'] = true;
        map['comboId'] = cid;
        if (combo != null) {
          map['originalTotalPrice'] = combo.originalTotalPrice;
          map['comboPrice'] = combo.comboPrice;
          final comboSubItems = <Map<String, dynamic>>[];
          double summedDishCost = 0.0;
          bool allHaveCost = combo.itemIds.isNotEmpty;
          for (final compId in combo.itemIds) {
            final trimmedId = compId.trim();
            if (trimmedId.isEmpty) continue;
            final compData = menuDocMap[trimmedId]?.data();
            final rawCost = compData?['dishCost'] ??
                compData?['recipeCost'] ??
                compData?['foodCost'];
            final unitCost = rawCost is num
                ? rawCost.toDouble()
                : double.tryParse(rawCost?.toString() ?? '');
            if (unitCost != null && unitCost > 0) {
              summedDishCost += unitCost;
            } else {
              allHaveCost = false;
            }
            double compPrice = (compData?['price'] as num?)?.toDouble() ?? 0.0;
            final branchPrices =
                compData?['branchPrices'] ?? compData?['branchPriceOverrides'];
            if (branchPrices is Map && branchPrices[branchId] is num) {
              final bp = (branchPrices[branchId] as num).toDouble();
              if (bp > 0) compPrice = bp;
            }
            comboSubItems.add({
              'menuItemId': trimmedId,
              'name': compData?['name']?.toString() ?? '',
              if ((compData?['name_ar'] ?? compData?['nameAr']) != null)
                'nameAr':
                    (compData?['name_ar'] ?? compData?['nameAr']).toString(),
              'quantity': 1,
              'price': compPrice,
              if (unitCost != null && unitCost > 0) 'dishCost': unitCost,
            });
          }
          if (comboSubItems.isNotEmpty) {
            map['comboSubItems'] = comboSubItems;
          }
          if (allHaveCost && summedDishCost > 0) {
            map['dishCost'] = double.parse(summedDishCost.toStringAsFixed(2));
          }
        }
      }
      orderItemMaps.add(map);
    }

    final orderData = <String, dynamic>{
      'branchIds': [branchId],
      'branchId': branchId,
      'items': orderItemMaps,
      'subtotal': subtotal,
      'discount': promoDiscount,
      'discountPercent': 0.0,
      if (promoDiscount > 0) ...{
        'promoDiscount': promoDiscount,
        if (promoResult.promoId != null) 'promoId': promoResult.promoId,
        if (promoResult.promoName != null) 'promoName': promoResult.promoName,
        'discountBreakdown': promoResult.breakdown,
      },
      'totalAmount': total,
      'itemCount': posItems.fold(0, (acc, i) => acc + i.quantity),
      'Order_type': normalizedOrderType,
      'orderType': normalizedOrderType,
      'source': 'kiosk',
      'orderSource': 'kiosk',
      'posOrder': true,
      'kioskOrderType':
          orderType == KioskOrderType.dineIn ? 'dine_in' : 'takeaway',
      'diningOption':
          orderType == KioskOrderType.dineIn ? 'eat_in' : 'take_out',
      'packagingPreference':
          orderType == KioskOrderType.dineIn ? 'eat_in' : 'take_out',
      'customerName': customerName?.isNotEmpty == true
          ? customerName
          : 'Kiosk Customer',
      'customerPhone': normalizedPhone,
      'currency': settings.currency,
      if (taxAmount > 0) ...{
        'taxAmount': taxAmount,
        'exclusiveTaxAmount': exclusiveTaxAmount,
        'inclusiveTaxAmount': inclusiveTaxAmount,
        'taxPercent': settings.taxPercent,
      },
      if (orderType == KioskOrderType.dineIn && cleanTableId.isNotEmpty) ...{
        'tableId': cleanTableId,
        'dineInServiceMode': 'table',
        if (cleanTableNumber.isNotEmpty) 'tableNumber': cleanTableNumber,
        'tableName': cleanTableName.isNotEmpty
            ? cleanTableName
            : (cleanTableNumber.isNotEmpty
                ? 'Table $cleanTableNumber'
                : 'Table $cleanTableId'),
      } else if (orderType == KioskOrderType.dineIn) ...{
        // Food-court / counter-service dine-in: never store fake placeholders
        // like "Eat In" or "Counter" in tableId/tableName/tableNumber.
        'dineInServiceMode': 'counter',
        if (effectivePager.isNotEmpty) 'pagerNumber': effectivePager,
      },
      'timestamp': FieldValue.serverTimestamp(),
      'createdAt': FieldValue.serverTimestamp(),
    };

    if (isPaidAtKiosk) {
      // Paid directly at kiosk terminal -> Immediately visible on KDS in preparing stage!
      orderData['status'] = AppConstants.statusPreparing;
      orderData['orderStatus'] = AppConstants.statusPreparing;
      orderData['isPaid'] = true;
      orderData['paymentStatus'] = 'paid';
      orderData['paymentMethod'] = 'card';
      orderData['kioskPaymentMethod'] = 'kiosk_card';
      orderData['paymentMode'] = 'card';
      orderData['kioskUnpaid'] = false;
      orderData['kdsActive'] = true;
      orderData['autoAcceptEnabled'] = false;
      orderData['kioskPaymentChoice'] = 'pay_here';
      orderData['transactionId'] =
          transactionId ?? 'TXN-${DateTime.now().millisecondsSinceEpoch}';
      if (cardBrand != null) orderData['cardBrand'] = cardBrand;
      if (last4 != null) orderData['cardLast4'] = last4;
      orderData['paidAmount'] = total;
      orderData['paidAt'] = FieldValue.serverTimestamp();
    } else {
      // Pay at cashier -> Strictly stays `pending` (no auto-accept, held from KDS)
      // until the cashier takes payment and releases the order to `preparing`.
      orderData['status'] = AppConstants.statusPending;
      orderData['orderStatus'] = AppConstants.statusPending;
      orderData['isPaid'] = false;
      orderData['paymentStatus'] = PosOrderLifecycle.paymentUnpaid;
      orderData['paymentMethod'] = 'counter';
      orderData['paymentTiming'] = 'pay_at_cashier';
      orderData['kioskUnpaid'] = true;
      orderData['kdsActive'] = false;
      orderData['autoAcceptEnabled'] = false;
      orderData['kitchenDecisionStatus'] = 'awaiting_payment';
      orderData['kioskPaymentChoice'] = 'counter';
    }

    int attempts = 0;
    while (attempts < 3) {
      attempts++;
      try {
        final result = await PosFirestoreMutationService.instance.submitOrder(
          orderData: orderData,
          branchId: branchId,
          operationId: resolvedOperationId,
          actor: actor,
          allowOfflineQueuing: false,
        );

        return result.orderId;
      } catch (e) {
        if (!isPaidAtKiosk || attempts >= 3) {
          if (isPaidAtKiosk) {
            final txRef = transactionId?.trim().isNotEmpty == true
                ? transactionId!.trim()
                : 'UNKNOWN';
            throw KioskPaymentChargedException(
              transactionId: txRef,
              message:
                  'Your card payment succeeded (Ref: $txRef), but sending the order failed. Please show this screen to a cashier immediately — do NOT pay again.',
            );
          }
          final errStr = e.toString().toLowerCase();
          if (errStr.contains('offline') ||
              errStr.contains('network') ||
              errStr.contains('unavailable') ||
              errStr.contains('deadline')) {
            throw Exception(
                'Network connection lost. Please check connection or pay at the counter.');
          }
          rethrow;
        }
        await Future.delayed(Duration(milliseconds: 1000 * attempts));
      }
    }
    throw Exception('Failed to submit kiosk order after $attempts attempts.');
  }

  /// Stream the orderNumber once it appears on the Firestore order document.
  Stream<String?> watchOrderNumber(String orderId) {
    if (orderId.isEmpty) return const Stream.empty();
    return _db
        .collection(AppConstants.collectionOrders)
        .doc(orderId)
        .snapshots()
        .map((snap) {
      final data = snap.data();
      if (data == null) return null;
      final num = data['orderNumber'];
      return num?.toString();
    });
  }

  /// Stream live kiosk order state (token, payment status, kitchen stage) so the
  /// confirmation screen updates instantly when the cashier settles payment.
  Stream<Map<String, dynamic>?> watchOrderStatus(String orderId) {
    if (orderId.isEmpty) return const Stream.empty();
    return _db
        .collection(AppConstants.collectionOrders)
        .doc(orderId)
        .snapshots()
        .map((snap) {
      if (!snap.exists) return null;
      return snap.data();
    });
  }
}
