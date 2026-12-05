import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../Widgets/TimeUtils.dart';

/// Representation of an offline order safely locked in persistent hard-drive/localStorage vault
class QueuedOfflineOrder {
  final String localVaultId;
  final String branchId;
  final String terminalDeviceId;
  final DateTime createdAt;
  final Map<String, dynamic> orderPayload;
  final String semanticFingerprint;
  final String orderType;
  final String? tableId;
  final String? tableName;
  final String? customerName;
  final String? customerPhone;
  final double totalAmount;
  final int itemCount;
  final String status; // 'pending', 'quarantined_duplicate', 'discarded'

  const QueuedOfflineOrder({
    required this.localVaultId,
    required this.branchId,
    required this.terminalDeviceId,
    required this.createdAt,
    required this.orderPayload,
    required this.semanticFingerprint,
    required this.orderType,
    this.tableId,
    this.tableName,
    this.customerName,
    this.customerPhone,
    required this.totalAmount,
    required this.itemCount,
    this.status = 'pending',
  });

  Map<String, dynamic> toMap() => {
        'localVaultId': localVaultId,
        'branchId': branchId,
        'terminalDeviceId': terminalDeviceId,
        'createdAt': createdAt.toIso8601String(),
        'orderPayload': orderPayload,
        'semanticFingerprint': semanticFingerprint,
        'orderType': orderType,
        'tableId': tableId,
        'tableName': tableName,
        'customerName': customerName,
        'customerPhone': customerPhone,
        'totalAmount': totalAmount,
        'itemCount': itemCount,
        'status': status,
      };

  factory QueuedOfflineOrder.fromMap(Map<String, dynamic> map) {
    return QueuedOfflineOrder(
      localVaultId: map['localVaultId']?.toString() ?? '',
      branchId: map['branchId']?.toString() ?? '',
      terminalDeviceId: map['terminalDeviceId']?.toString() ?? '',
      createdAt: DateTime.tryParse(map['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      orderPayload: Map<String, dynamic>.from(map['orderPayload'] is Map ? map['orderPayload'] : {}),
      semanticFingerprint: map['semanticFingerprint']?.toString() ?? '',
      orderType: map['orderType']?.toString() ?? 'dineIn',
      tableId: map['tableId']?.toString(),
      tableName: map['tableName']?.toString(),
      customerName: map['customerName']?.toString(),
      customerPhone: map['customerPhone']?.toString(),
      totalAmount: (map['totalAmount'] as num?)?.toDouble() ?? 0.0,
      itemCount: (map['itemCount'] as num?)?.toInt() ?? 0,
      status: map['status']?.toString() ?? 'pending',
    );
  }

  QueuedOfflineOrder copyWith({
    String? status,
  }) {
    return QueuedOfflineOrder(
      localVaultId: localVaultId,
      branchId: branchId,
      terminalDeviceId: terminalDeviceId,
      createdAt: createdAt,
      orderPayload: orderPayload,
      semanticFingerprint: semanticFingerprint,
      orderType: orderType,
      tableId: tableId,
      tableName: tableName,
      customerName: customerName,
      customerPhone: customerPhone,
      totalAmount: totalAmount,
      itemCount: itemCount,
      status: status ?? this.status,
    );
  }
}

/// Enterprise LocalStorage Vault for POS Orders.
/// Persists pending offline orders to disk (SharedPreferences / HTML5 localStorage).
/// Survives browser closures, tab refreshes, PC crashes, and sudden power cuts.
class OfflinePosStorageQueue {
  static const String storageKey = 'offline_pos_order_vault_v1';
  static const String deviceIdKey = 'zayka_pos_terminal_device_id_v1';
  static const String _storageSalt = 'ZaykaPosOfflineOrderVaultHmacSalt_2026';
  static const _uuid = Uuid();

  static String? _cachedDeviceId;

  /// Retrieves or generates a persistent device UUID for this physical terminal
  static Future<String> getTerminalDeviceId() async {
    if (_cachedDeviceId != null && _cachedDeviceId!.isNotEmpty) {
      return _cachedDeviceId!;
    }
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(deviceIdKey);
    if (id == null || id.isEmpty) {
      id = 'pos_term_${_uuid.v4().substring(0, 12)}';
      await prefs.setString(deviceIdKey, id);
    }
    _cachedDeviceId = id;
    return id;
  }

  /// Calculates a deterministic semantic fingerprint for an order based on items, customer, table, and total
  static String calculateSemanticFingerprint({
    required String branchId,
    String? tableId,
    String? customerPhone,
    required List<dynamic> items,
    required double totalAmount,
  }) {
    // Normalize and sort items to produce invariant hash
    final normalizedItems = items.map((raw) {
      if (raw is! Map) return '';
      final itemId = raw['productId'] ?? raw['itemId'] ?? raw['menuItemId'] ?? '';
      final qty = raw['quantity'] ?? raw['qty'] ?? 1;
      return '$itemId:$qty';
    }).toList()
      ..sort();

    final rawString = [
      branchId.trim().toLowerCase(),
      (tableId ?? '').trim().toLowerCase(),
      (customerPhone ?? '').trim().replaceAll(RegExp(r'[^0-9]'), ''),
      totalAmount.toStringAsFixed(2),
      normalizedItems.join('|'),
    ].join('::');

    return sha256.convert(utf8.encode(rawString)).toString();
  }

  /// Saves an offline order safely to local storage disk before any network attempt
  static Future<QueuedOfflineOrder> queueOrder({
    required String branchId,
    required Map<String, dynamic> orderPayload,
    required String orderType,
    String? tableId,
    String? tableName,
    String? customerName,
    String? customerPhone,
    required double totalAmount,
    required int itemCount,
    String? existingVaultId,
  }) async {
    final terminalDeviceId = await getTerminalDeviceId();
    final items = (orderPayload['items'] as List?) ?? [];
    final fingerprint = calculateSemanticFingerprint(
      branchId: branchId,
      tableId: tableId,
      customerPhone: customerPhone,
      items: items,
      totalAmount: totalAmount,
    );

    final vaultId = existingVaultId ?? 'vault_${_uuid.v4().substring(0, 16)}';
    final now = TimeUtils.nowQatar();

    final queued = QueuedOfflineOrder(
      localVaultId: vaultId,
      branchId: branchId,
      terminalDeviceId: terminalDeviceId,
      createdAt: now,
      orderPayload: orderPayload,
      semanticFingerprint: fingerprint,
      orderType: orderType,
      tableId: tableId,
      tableName: tableName,
      customerName: customerName,
      customerPhone: customerPhone,
      totalAmount: totalAmount,
      itemCount: itemCount,
      status: 'pending',
    );

    await _saveOrder(queued);
    debugPrint('💾 [OfflinePosVault] Safely locked order $vaultId in persistent storage disk');
    return queued;
  }

  /// Retrieves all pending orders from local storage disk
  static Future<List<QueuedOfflineOrder>> getPendingOrders({String? branchId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(storageKey) ?? [];
      final orders = <QueuedOfflineOrder>[];

      for (final raw in list) {
        final unsealed = _unsealPayload(raw);
        if (unsealed != null && unsealed.isNotEmpty) {
          try {
            final map = jsonDecode(unsealed) as Map<String, dynamic>;
            final order = QueuedOfflineOrder.fromMap(map);
            if (branchId == null || branchId.isEmpty || order.branchId == branchId) {
              orders.add(order);
            }
          } catch (e) {
            debugPrint('⚠️ [OfflinePosVault] Error parsing vault entry: $e');
          }
        }
      }

      // Sort by creation time (FIFO)
      orders.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      return orders;
    } catch (e) {
      debugPrint('⚠️ [OfflinePosVault] Error reading vault: $e');
      return [];
    }
  }

  /// Removes an order from disk storage once server confirms upload
  static Future<void> removeOrder(String localVaultId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(storageKey) ?? [];
      list.removeWhere((raw) {
        final unsealed = _unsealPayload(raw);
        if (unsealed == null) return true; // prune corrupted
        try {
          final map = jsonDecode(unsealed) as Map<String, dynamic>;
          return map['localVaultId'] == localVaultId;
        } catch (_) {
          return true;
        }
      });
      await prefs.setStringList(storageKey, list);
      debugPrint('🗑️ [OfflinePosVault] Removed synced order $localVaultId from vault');
    } catch (e) {
      debugPrint('⚠️ [OfflinePosVault] Error removing order: $e');
    }
  }

  /// Marks an order as discarded (e.g. after cashier confirms it was already placed on another terminal)
  static Future<void> markDiscarded(String localVaultId) async {
    await removeOrder(localVaultId);
  }

  /// Clears all orders from the local vault (use for debug or factory reset)
  static Future<void> clearVault() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(storageKey);
  }

  // ── Internal Storage & Tamper Protection ──────────────────────────────────

  static Future<void> _saveOrder(QueuedOfflineOrder order) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(storageKey) ?? [];

    // Remove existing if updating
    list.removeWhere((raw) {
      final unsealed = _unsealPayload(raw);
      if (unsealed == null) return true;
      try {
        final map = jsonDecode(unsealed) as Map<String, dynamic>;
        return map['localVaultId'] == order.localVaultId;
      } catch (_) {
        return true;
      }
    });

    final encodable = _makeEncodable(order.toMap());
    final jsonStr = jsonEncode(encodable);
    list.add(_sealPayload(jsonStr));
    await prefs.setStringList(storageKey, list);
  }

  static String _sealPayload(String jsonStr) {
    final bytes = utf8.encode(jsonStr);
    final b64 = base64Encode(bytes);
    final hash = sha256.convert(utf8.encode(b64 + _storageSalt)).toString();
    return jsonEncode({'_sealed': true, 'payload': b64, 'sig': hash});
  }

  static String? _unsealPayload(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['_sealed'] == true) {
        final b64 = decoded['payload']?.toString() ?? '';
        final sig = decoded['sig']?.toString() ?? '';
        final expectedSig =
            sha256.convert(utf8.encode(b64 + _storageSalt)).toString();
        if (sig != expectedSig) {
          debugPrint('⚠️ [OfflinePosVault] Tampering detected in vault entry! Signature mismatch.');
          return null;
        }
        return utf8.decode(base64Decode(b64));
      }
      return raw;
    } catch (_) {
      return null;
    }
  }

  static dynamic _makeEncodable(dynamic value) {
    if (value == null || value is num || value is bool || value is String) {
      return value;
    }
    if (value is DateTime) {
      return value.toIso8601String();
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), _makeEncodable(v)));
    }
    if (value is Iterable) {
      return value.map(_makeEncodable).toList();
    }
    return value.toString();
  }
}
