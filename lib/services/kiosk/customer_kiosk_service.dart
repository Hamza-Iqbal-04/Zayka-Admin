import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../constants.dart';
import '../pos/pos_firestore_mutation_service.dart';
import '../../providers/customer_kiosk_provider.dart';

// ── Kiosk Settings Model ──────────────────────────────────────────────────────

class KioskSettings {
  final String welcomeTitle;
  final String welcomeSubtitle;
  final String welcomeTitleAr;
  final String welcomeSubtitleAr;
  final int inactivityTimeoutSeconds;
  final String currency;
  final List<String> allowedOrderTypes; // 'takeaway', 'dine_in', 'both'
  final double taxPercent;
  final String? logoUrl;

  const KioskSettings({
    this.welcomeTitle = 'Welcome!',
    this.welcomeSubtitle = 'Tap to start your order',
    this.welcomeTitleAr = 'مرحباً!',
    this.welcomeSubtitleAr = 'اضغط لبدء طلبك',
    this.inactivityTimeoutSeconds = 60,
    this.currency = 'QAR',
    this.allowedOrderTypes = const ['takeaway', 'dine_in'],
    this.taxPercent = 0,
    this.logoUrl,
  });

  factory KioskSettings.fromMap(Map<String, dynamic> data) {
    return KioskSettings(
      welcomeTitle: data['welcomeTitle']?.toString() ?? 'Welcome!',
      welcomeSubtitle: data['welcomeSubtitle']?.toString() ?? 'Tap to start your order',
      welcomeTitleAr: data['welcomeTitleAr']?.toString() ?? 'مرحباً!',
      welcomeSubtitleAr: data['welcomeSubtitleAr']?.toString() ?? 'اضغط لبدء طلبك',
      inactivityTimeoutSeconds: (data['inactivityTimeoutSeconds'] as num?)?.toInt() ?? 60,
      currency: data['currency']?.toString() ?? 'QAR',
      allowedOrderTypes: List<String>.from(data['allowedOrderTypes'] ?? ['takeaway', 'dine_in']),
      taxPercent: (data['taxPercent'] as num?)?.toDouble() ?? 0,
      logoUrl: data['logoUrl']?.toString(),
    );
  }

  bool get supportsTakeaway => allowedOrderTypes.contains('takeaway') || allowedOrderTypes.contains('both');
  bool get supportsDineIn => allowedOrderTypes.contains('dine_in') || allowedOrderTypes.contains('both');
}

// ── Menu Category Model ───────────────────────────────────────────────────────

class KioskCategory {
  final String id;
  final String name;
  final String nameAr;
  final int sortOrder;
  final String? imageUrl;

  const KioskCategory({
    required this.id,
    required this.name,
    required this.nameAr,
    this.sortOrder = 0,
    this.imageUrl,
  });

  factory KioskCategory.fromDoc(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    return KioskCategory(
      id: doc.id,
      name: data['name']?.toString() ?? 'Category',
      nameAr: data['name_ar']?.toString() ?? data['nameAr']?.toString() ?? '',
      sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
      imageUrl: data['imageUrl']?.toString(),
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
  final List<Map<String, dynamic>> addons; // [{name, name_ar, price}]
  final int sortOrder;
  final double? dishCost;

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
    this.addons = const [],
    this.sortOrder = 0,
    this.dishCost,
  });

  factory KioskMenuItem.fromDoc(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    final rawAddons = data['addons'] ?? data['variants'] ?? [];
    final addons = rawAddons is List
        ? rawAddons.whereType<Map>().map((a) => Map<String, dynamic>.from(a)).toList()
        : <Map<String, dynamic>>[];

    return KioskMenuItem(
      id: doc.id,
      name: data['name']?.toString() ?? 'Item',
      nameAr: data['name_ar']?.toString() ?? data['nameAr']?.toString() ?? '',
      description: data['description']?.toString() ?? '',
      descriptionAr: data['description_ar']?.toString() ?? data['descriptionAr']?.toString() ?? '',
      price: (data['price'] as num?)?.toDouble() ?? 0.0,
      imageUrl: data['imageUrl']?.toString() ?? data['image']?.toString(),
      categoryId: data['categoryId']?.toString(),
      categoryName: data['categoryName']?.toString(),
      isAvailable: data['isAvailable'] != false,
      addons: addons,
      sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
      dishCost: data['dishCost'] is num
          ? (data['dishCost'] as num).toDouble()
          : double.tryParse(data['dishCost']?.toString() ?? ''),
    );
  }

  bool get hasAddons => addons.isNotEmpty;
}

// ── Service ───────────────────────────────────────────────────────────────────

class CustomerKioskService {
  CustomerKioskService._();
  static final CustomerKioskService instance = CustomerKioskService._();

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  static const String _kioskSettingsPath = 'config/kiosk_settings';

  // ── Settings & Branch ────────────────────────────────────────────────────────

  Stream<bool> watchBranchStatus(String branchId) {
    if (branchId.isEmpty) return Stream.value(false);
    return _db.collection(AppConstants.collectionBranch).doc(branchId).snapshots().map((doc) {
      if (!doc.exists) return false;
      return doc.data()?['isOpen'] == true;
    });
  }

  Stream<KioskSettings> watchSettings() {
    return _db
        .doc(_kioskSettingsPath)
        .snapshots()
        .map((snap) => snap.exists
            ? KioskSettings.fromMap(snap.data() ?? {})
            : const KioskSettings());
  }

  Future<KioskSettings> getSettings() async {
    try {
      final snap = await _db.doc(_kioskSettingsPath).get().timeout(
            const Duration(seconds: 8),
          );
      return snap.exists
          ? KioskSettings.fromMap(snap.data() ?? {})
          : const KioskSettings();
    } catch (e) {
      debugPrint('⚠️ KioskService: could not load settings — $e');
      return const KioskSettings();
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

    return query
        .snapshots()
        .map((snap) {
          final items = snap.docs.map(KioskMenuItem.fromDoc).toList();
          items.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
          return items;
        });
  }

  // ── Order submission ──────────────────────────────────────────────────────────

  Future<String> submitKioskOrder({
    required String branchId,
    required List<KioskCartItem> cartItems,
    required KioskOrderType orderType,
    String? tableNumber,
    String? customerName,
    String? customerPhone,
    required KioskSettings settings,
    required bool isBranchOpen,
  }) async {
    if (!isBranchOpen) {
      throw Exception('Branch is currently closed. We cannot accept orders right now.');
    }
    if (branchId.trim().isEmpty) {
      throw Exception('Branch ID is required to submit kiosk order.');
    }
    if (cartItems.isEmpty) {
      throw Exception('Cart is empty.');
    }

    final posItems = cartItems.map((i) => i.toPosCartItem()).toList();
    final subtotal = double.parse(
      posItems.fold(0.0, (acc, i) => acc + i.subtotal).toStringAsFixed(2),
    ).clamp(0.0, 999999.0); // Prevent negatives or infinity

    final taxAmount = double.parse(
      (subtotal * settings.taxPercent / 100).toStringAsFixed(2),
    ).clamp(0.0, 999999.0);
    
    final total = double.parse((subtotal + taxAmount).toStringAsFixed(2));

    if (total.isNaN || total.isInfinite || total < 0) {
      throw Exception('Invalid order total.');
    }

    final orderTypeStr = 'kiosk';

    final actor = PosMutationActor.current(
      role: 'kiosk',
      branchIds: [branchId],
    );

    final operationId =
        'kiosk_${branchId}_${DateTime.now().microsecondsSinceEpoch}';

    final orderData = <String, dynamic>{
      'branchIds': [branchId],
      'branchId': branchId,
      'items': posItems.map((i) => i.toOrderItemMap()).toList(),
      'subtotal': subtotal,
      'discount': 0.0,
      'discountPercent': 0.0,
      'totalAmount': total,
      'itemCount': posItems.fold(0, (acc, i) => acc + i.quantity),
      'status': AppConstants.statusPending,
      'Order_type': orderTypeStr,
      'orderType': orderTypeStr,
      'source': 'kiosk',
      'orderSource': 'kiosk',
      'posOrder': true,
      'kioskOrderType': orderType == KioskOrderType.dineIn ? 'dine_in' : 'takeaway',
      'kioskUnpaid': true,
      'customerName': customerName?.isNotEmpty == true ? customerName : 'Kiosk Customer',
      if (customerPhone?.isNotEmpty == true) 'customerPhone': customerPhone,
      'currency': settings.currency,
      if (taxAmount > 0) 'taxAmount': taxAmount,
      if (taxAmount > 0) 'taxPercent': settings.taxPercent,
      if (tableNumber != null && tableNumber.isNotEmpty) 'tableNumber': tableNumber,
      if (orderType == KioskOrderType.dineIn) 'tableId': 'kiosk_dine_in',
      if (orderType == KioskOrderType.dineIn) 'tableName': 'Kiosk Dine-In',
      'createdAt': FieldValue.serverTimestamp(),
    };

    try {
      final result = await PosFirestoreMutationService.instance.submitOrder(
        orderData: orderData,
        branchId: branchId,
        operationId: operationId,
        actor: actor,
        allowOfflineQueuing: false,
      );

      return result.orderId;
    } catch (e) {
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('offline') || errStr.contains('network') || errStr.contains('unavailable') || errStr.contains('deadline')) {
        throw Exception('Network connection lost. Please check connection and try again.');
      }
      rethrow;
    }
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
      return num != null ? num.toString() : null;
    });
  }
}
