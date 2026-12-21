import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../constants.dart';
import '../../Models/promo_models.dart';
import '../inventory/out_of_stock_resolver.dart';
import '../pos/pos_firestore_mutation_service.dart';
import '../../providers/customer_kiosk_provider.dart';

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
      imageUrl: data['imageUrl']?.toString(),
      iconKey: data['iconKey']?.toString() ?? icon,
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
    this.calories = '',
    this.isVegetarian = false,
    this.isSpicy = false,
    this.isPopular = false,
    this.comboAvailable = false,
    this.mediumMealPriceAddition = 8.0,
    this.largeMealPriceAddition = 12.0,
    this.removableIngredients = const [],
  });

  factory KioskMenuItem.fromDoc(
    DocumentSnapshot doc, {
    bool? isAvailableOverride,
    bool? isOutOfStockOverride,
    String? branchId,
  }) {
    final data = doc.data() as Map<String, dynamic>? ?? {};

    // ── Universal Restaurant Addon / Variant Parsing ──
    // Supports Map format: { variantId: { name, variantprice, maxQuantity, ... } }
    // and List format: [ { name, price, ... } ]
    final List<Map<String, dynamic>> parsedAddons = [];
    final rawAddons = data['variants'] ??
        data['addons'] ??
        data['addOns'] ??
        data['modifiers'] ??
        data['extras'];

    if (rawAddons is Map) {
      rawAddons.forEach((key, val) {
        if (val is Map) {
          final map = Map<String, dynamic>.from(val);
          map['id'] ??= key.toString();
          map['name'] = (map['name'] ?? map['title'] ?? key).toString();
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
      });
    } else if (rawAddons is Iterable) {
      for (final val in rawAddons) {
        if (val is Map) {
          final map = Map<String, dynamic>.from(val);
          map['id'] ??= map['id']?.toString() ?? '${parsedAddons.length}';
          map['name'] = (map['name'] ?? map['title'] ?? 'Add-on').toString();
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
      }
    }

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
      imageUrl: data['imageUrl']?.toString() ?? data['image']?.toString(),
      categoryId: data['categoryId']?.toString(),
      categoryName: data['categoryName']?.toString(),
      isAvailable: available,
      isOutOfStock: isOOS,
      addons: parsedAddons,
      sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
      dishCost: data['dishCost'] is num
          ? (data['dishCost'] as num).toDouble()
          : double.tryParse(data['dishCost']?.toString() ?? ''),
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

// ── Service ───────────────────────────────────────────────────────────────────

class CustomerKioskService {
  CustomerKioskService._();
  static final CustomerKioskService instance = CustomerKioskService._();

  FirebaseFirestore get _db => FirebaseFirestore.instance;
  static const String _kioskSettingsPath = 'config/kiosk_settings';

  String _branchSettingsPath(String branchId) =>
      branchId.isNotEmpty ? 'config/kiosk_settings_$branchId' : _kioskSettingsPath;

  Timer? _telemetryTimer;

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
    final id = deviceId ?? 'kiosk_${branchId.isNotEmpty ? branchId : 'global'}_default';
    _sendHeartbeat(branchId: branchId, deviceId: id, settings: settings);
    _telemetryTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      _sendHeartbeat(branchId: branchId, deviceId: id, settings: settings);
    });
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

  Stream<bool> watchBranchStatus(String branchId) {
    if (branchId.isEmpty) return Stream.value(true);
    try {
      return _db
          .collection(AppConstants.collectionBranch)
          .doc(branchId)
          .snapshots()
          .map((doc) {
        if (!doc.exists) return true;
        final data = doc.data();
        if (data == null) return true;
        // If explicitly manually closed, branch is closed:
        if (data['manuallyClosed'] == true) return false;
        // If explicitly opened or scheduled open:
        if (data['manuallyOpened'] == true ||
            data['isOpen'] == true ||
            data['status'] == 'open' ||
            data['isScheduledOpen'] == true) {
          return true;
        }
        // If isOpen is explicitly false without manual open override:
        if (data['isOpen'] == false) return false;
        // Fail-open default for kiosk operation:
        return true;
      });
    } catch (_) {
      return Stream.value(true);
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
    if (branchIds.isEmpty) return const Stream.empty();
    return _db
        .collection('combos')
        .where('branchIds', arrayContainsAny: branchIds)
        .snapshots()
        .map((snap) {
      final now = DateTime.now();
      final combos = snap.docs
          .map((d) => ComboModel.fromMap(d.data(), d.id))
          .where((c) {
            if (!c.isActive) return false;
            if (c.isLimitedTime) {
              if (c.startDate != null && now.isBefore(c.startDate!)) return false;
              if (c.endDate != null && now.isAfter(c.endDate!)) return false;
            }
            if (c.availableDays != null &&
                c.availableDays!.isNotEmpty &&
                !c.availableDays!.contains(now.weekday)) {
              return false;
            }
            if (c.availableStartHour != null && now.hour < c.availableStartHour!) {
              return false;
            }
            if (c.availableEndHour != null && now.hour >= c.availableEndHour!) {
              return false;
            }
            return true;
          })
          .toList();
      combos.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      return combos;
    });
  }

  Future<void> saveSettings(KioskSettings settings, {String? branchId}) async {
    try {
      final path = _branchSettingsPath(branchId ?? '');
      await _db.doc(path).set({
        ...settings.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('⚠️ CustomerKioskService.saveSettings error: $e');
      rethrow;
    }
  }

  // ── Menu Categories ───────────────────────────────────────────────────────────

  Stream<List<KioskCategory>> watchCategories(List<String> branchIds) {
    if (branchIds.isEmpty) return const Stream.empty();
    return _db
        .collection(AppConstants.collectionMenuCategories)
        .where('branchIds', arrayContainsAny: branchIds)
        .snapshots()
        .map((snap) {
      final cats = snap.docs.map(KioskCategory.fromDoc).toList();
      cats.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      return cats;
    });
  }

  // ── Menu Items ────────────────────────────────────────────────────────────────

  Stream<List<KioskMenuItem>> watchMenuItems({
    required List<String> branchIds,
    String? categoryId,
  }) {
    if (branchIds.isEmpty) return const Stream.empty();
    Query<Map<String, dynamic>> query = _db
        .collection(AppConstants.collectionMenuItems)
        .where('branchIds', arrayContainsAny: branchIds);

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
        final isKioskChannelAllowed = channelAvail == null ||
            (channelAvail is Map && channelAvail['kiosk'] != false);

        if (!isMasterAvailable || !isKioskChannelAllowed) {
          // Completely hide from kiosk menu!
          continue;
        }

        // 2. Out of Stock check (manual branch OOS or computed ingredient OOS):
        final isOOS = OutOfStockResolver.isOutOfStockForAnyBranch(
              data,
              branchIds,
              ingredientTrackingEnabled: true,
            ) ||
            (data['isOutOfStock'] == true);

        final item = KioskMenuItem.fromDoc(
          doc,
          isAvailableOverride: !isOOS,
          isOutOfStockOverride: isOOS,
          branchId: branchIds.length == 1 ? branchIds.first : null,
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

    // Real-time pre-checkout stock validation check
    for (final item in cartItems) {
      if (item.productId.trim().isNotEmpty) {
        try {
          final docSnap = await _db
              .collection(AppConstants.collectionMenuItems)
              .doc(item.productId)
              .get();
          if (docSnap.exists) {
            final data = docSnap.data();
            if (data != null) {
              final isOOS = OutOfStockResolver.isOutOfStockForAnyBranch(
                    data,
                    [branchId],
                    ingredientTrackingEnabled: true,
                  ) ||
                  (data['isOutOfStock'] == true) ||
                  (data['isAvailable'] == false) ||
                  (data['availableForOrder'] == false);
              if (isOOS) {
                throw Exception(
                    'Item "${item.name}" is currently sold out. Please remove it from your cart.');
              }
            }
          }
        } catch (e) {
          if (e.toString().contains('sold out')) rethrow;
        }
      }
    }

    final posItems = cartItems.map((i) => i.toPosCartItem()).toList();
    final subtotal = double.parse(
      posItems.fold(0.0, (acc, i) => acc + i.subtotal).toStringAsFixed(2),
    ).clamp(0.0, 999999.0);

    final taxAmount = double.parse(
      (subtotal * settings.taxPercent / 100).toStringAsFixed(2),
    ).clamp(0.0, 999999.0);

    final total = double.parse((subtotal + taxAmount).toStringAsFixed(2));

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

    final cleanTableId = tableId?.trim() ?? '';
    final cleanTableNumber = tableNumber?.trim() ?? '';
    final cleanTableName = tableName?.trim() ?? '';

    final orderData = <String, dynamic>{
      'branchIds': [branchId],
      'branchId': branchId,
      'items': posItems.map((i) => i.toOrderItemMap()).toList(),
      'subtotal': subtotal,
      'discount': 0.0,
      'discountPercent': 0.0,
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
      if (customerPhone?.isNotEmpty == true) 'customerPhone': customerPhone,
      'currency': settings.currency,
      if (taxAmount > 0) 'taxAmount': taxAmount,
      if (taxAmount > 0) 'exclusiveTaxAmount': taxAmount,
      if (taxAmount > 0) 'taxPercent': settings.taxPercent,
      if (orderType == KioskOrderType.dineIn && cleanTableId.isNotEmpty)
        'tableId': cleanTableId,
      if (orderType == KioskOrderType.dineIn && cleanTableNumber.isNotEmpty)
        'tableNumber': cleanTableNumber,
      'tableName': orderType == KioskOrderType.dineIn
          ? (cleanTableName.isNotEmpty
              ? cleanTableName
              : (cleanTableNumber.isNotEmpty
                  ? 'Table $cleanTableNumber'
                  : 'Eat In'))
          : 'Take Out',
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
      orderData['kioskPaymentChoice'] = 'pay_here';
      orderData['transactionId'] =
          transactionId ?? 'TXN-${DateTime.now().millisecondsSinceEpoch}';
      if (cardBrand != null) orderData['cardBrand'] = cardBrand;
      if (last4 != null) orderData['cardLast4'] = last4;
      orderData['paidAmount'] = total;
      orderData['paidAt'] = FieldValue.serverTimestamp();
    } else {
      // Pay at counter -> Held from KDS, routed to POS orders screen so cashier can click "LOAD ORDER" & tender
      orderData['status'] = AppConstants.statusPending;
      orderData['orderStatus'] = AppConstants.statusPending;
      orderData['isPaid'] = false;
      orderData['paymentStatus'] = 'pending';
      orderData['paymentMethod'] = 'counter';
      orderData['kioskUnpaid'] = true;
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
}
