import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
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
  final String? originalOperationId;
  final List<String> existingOrderIds;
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
    this.originalOperationId,
    this.existingOrderIds = const <String>[],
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
        if (originalOperationId != null && originalOperationId!.isNotEmpty)
          'originalOperationId': originalOperationId,
        if (existingOrderIds.isNotEmpty) 'existingOrderIds': existingOrderIds,
        'status': status,
      };

  factory QueuedOfflineOrder.fromMap(Map<String, dynamic> map) {
    final rawPayload = map['orderPayload'] is Map
        ? Map<String, dynamic>.from(map['orderPayload'] as Map)
        : <String, dynamic>{};
    return QueuedOfflineOrder(
      localVaultId: map['localVaultId']?.toString() ?? '',
      branchId: map['branchId']?.toString() ?? '',
      terminalDeviceId: map['terminalDeviceId']?.toString() ?? '',
      createdAt: DateTime.tryParse(map['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      orderPayload: rawPayload,
      semanticFingerprint: map['semanticFingerprint']?.toString() ?? '',
      orderType: map['orderType']?.toString() ?? 'dineIn',
      tableId: map['tableId']?.toString(),
      tableName: map['tableName']?.toString(),
      customerName: map['customerName']?.toString(),
      customerPhone: map['customerPhone']?.toString(),
      totalAmount: (map['totalAmount'] as num?)?.toDouble() ?? 0.0,
      itemCount: (map['itemCount'] as num?)?.toInt() ?? 0,
      originalOperationId: map['originalOperationId']?.toString() ??
          rawPayload['orderOperationId']?.toString(),
      existingOrderIds: (map['existingOrderIds'] as List?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[],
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
      originalOperationId: originalOperationId,
      existingOrderIds: existingOrderIds,
      status: status ?? this.status,
    );
  }
}

/// Enterprise LocalStorage Vault for POS Orders.
/// Persists pending offline orders to disk (SharedPreferences / HTML5 localStorage).
/// Survives browser closures, tab refreshes, PC crashes, and sudden power cuts.
class OfflinePosStorageQueue {
  static const String storageKey = 'offline_pos_order_vault_v1';
  static const String quarantineStorageKey =
      'offline_pos_order_vault_quarantine_v1';
  static const String deviceIdKey = 'zayka_pos_terminal_device_id_v1';
  static const String _vaultKeyPrefsKey = 'zayka_pos_terminal_vault_key_v2';
  static const String _storageSalt = 'ZaykaPosOfflineOrderVaultHmacSalt_2026';
  static const int _warnOrderCountThreshold = 50;
  static const int _warnByteSizeThreshold = 1536 * 1024; // 1.5 MB
  static const String _storageFullMessage =
      'Offline storage is full — reconnect to sync queued orders before taking more.';
  static const _uuid = Uuid();

  static String? _cachedDeviceId;
  static List<int>? _cachedVaultKey;
  static String? _cachedVaultKeyRaw;
  static int _quarantinedCount = 0;
  static String? _lastVaultWarning;
  static Future<void> _vaultLock = Future<void>.value();

  /// Count of undecryptable/corrupted raw entries preserved in quarantine.
  static int get quarantinedCount => _quarantinedCount;

  /// Latest vault integrity or quota warning surfaced for UI/diagnostics.
  static String? get lastVaultWarning => _lastVaultWarning;

  static Future<T> _synchronized<T>(Future<T> Function() action) {
    final prev = _vaultLock;
    final completer = Completer<void>();
    _vaultLock = completer.future;
    return prev.catchError((_) {}).then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
      }
    });
  }

  static Future<SharedPreferences> _freshPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (_) {}
    return prefs;
  }

  static Future<List<int>?> _getVaultKey(
    SharedPreferences prefs, {
    required bool createIfMissing,
  }) async {
    final existing = prefs.getString(_vaultKeyPrefsKey);
    if (existing != null &&
        existing.isNotEmpty &&
        existing == _cachedVaultKeyRaw &&
        _cachedVaultKey != null &&
        _cachedVaultKey!.isNotEmpty) {
      return _cachedVaultKey!;
    }
    if (existing != null && existing.isNotEmpty) {
      try {
        final decoded = base64Decode(existing);
        if (decoded.length >= 16) {
          _cachedVaultKeyRaw = existing;
          _cachedVaultKey = decoded;
          return decoded;
        }
      } catch (_) {}
    }

    final existingEntries = prefs.getStringList(storageKey) ?? const <String>[];
    if (existingEntries.isNotEmpty) {
      final quarantinedExisting =
          prefs.getStringList(quarantineStorageKey) ?? const <String>[];
      _quarantinedCount = quarantinedExisting.length;
      final warning = existing != null && existing.isNotEmpty
          ? 'Vault key corrupted while ${existingEntries.length} queued offline order(s) exist. Preserving existing raw entries untouched.'
          : 'Vault key missing while ${existingEntries.length} queued offline order(s) exist. Preserving existing raw entries untouched.';
      _lastVaultWarning = warning;
      debugPrint('🚨 [OfflinePosVault] $warning');
      return null;
    }

    if (!createIfMissing) {
      return null;
    }

    final random = Random.secure();
    final keyBytes = List<int>.generate(32, (_) => random.nextInt(256));
    final encoded = base64Encode(keyBytes);
    await prefs.setString(_vaultKeyPrefsKey, encoded);
    _cachedVaultKeyRaw = encoded;
    _cachedVaultKey = keyBytes;
    return keyBytes;
  }

  static Future<void> _quarantineEntries(
    SharedPreferences prefs,
    List<String> entries,
    String reason,
  ) async {
    if (entries.isEmpty) return;
    final existingQuarantine =
        List<String>.from(prefs.getStringList(quarantineStorageKey) ?? const []);
    final seen = existingQuarantine.toSet();
    for (final raw in entries) {
      if (seen.add(raw)) {
        existingQuarantine.add(raw);
      }
    }
    bool ok;
    try {
      ok = await prefs.setStringList(quarantineStorageKey, existingQuarantine);
    } catch (e) {
      _lastVaultWarning = _storageFullMessage;
      debugPrint('🚨 [OfflinePosVault] Failed to write quarantine storage: $e');
      throw StateError(_storageFullMessage);
    }
    if (!ok) {
      _lastVaultWarning = _storageFullMessage;
      debugPrint('🚨 [OfflinePosVault] Failed to persist quarantine storage.');
      throw StateError(_storageFullMessage);
    }
    _quarantinedCount = existingQuarantine.length;
    _lastVaultWarning = reason;
    debugPrint(
      '🚨 [OfflinePosVault] Quarantined ${entries.length} undecryptable vault entry(ies) '
      '(total quarantined: $_quarantinedCount). Reason: $reason',
    );
  }

  static int _estimateStorageBytes(List<String> entries) {
    var total = 0;
    for (final entry in entries) {
      total += utf8.encode(entry).length;
    }
    return total;
  }

  static void _checkQuotaWarning(List<String> entries) {
    final approxBytes = _estimateStorageBytes(entries);
    if (entries.length >= _warnOrderCountThreshold ||
        approxBytes >= _warnByteSizeThreshold) {
      final kb = (approxBytes / 1024).toStringAsFixed(1);
      final warning =
          'Offline vault approaching storage quota (${entries.length} orders, $kb KB). Reconnect to sync soon.';
      _lastVaultWarning = warning;
      debugPrint('⚠️ [OfflinePosVault] $warning');
    }
  }

  static Future<void> _writeVaultList(
    SharedPreferences prefs,
    List<String> entries,
  ) async {
    _checkQuotaWarning(entries);
    bool ok;
    try {
      ok = await prefs.setStringList(storageKey, entries);
    } catch (e) {
      _lastVaultWarning = _storageFullMessage;
      debugPrint('🚨 [OfflinePosVault] setStringList failed: $e');
      throw StateError(_storageFullMessage);
    }
    if (!ok) {
      _lastVaultWarning = _storageFullMessage;
      debugPrint('🚨 [OfflinePosVault] setStringList returned false.');
      throw StateError(_storageFullMessage);
    }
  }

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
      final rawQty = raw['quantity'] ?? raw['qty'] ?? 1;
      final qtyNum = rawQty is num
          ? rawQty.toDouble()
          : (double.tryParse(rawQty.toString()) ?? 1.0);
      final normalizedQty = qtyNum % 1 == 0
          ? qtyNum.toInt().toString()
          : qtyNum.toStringAsFixed(2);
      return '$itemId:$normalizedQty';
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
    String? originalOperationId,
    List<String> existingOrderIds = const <String>[],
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
      originalOperationId: originalOperationId,
      existingOrderIds: existingOrderIds,
      status: 'pending',
    );

    await _saveOrder(queued);
    debugPrint('💾 [OfflinePosVault] Safely locked order $vaultId in persistent storage disk');
    return queued;
  }

  /// Retrieves all pending orders from local storage disk
  static Future<List<QueuedOfflineOrder>> getPendingOrders({String? branchId}) async {
    return _synchronized(() async {
      try {
        final prefs = await _freshPrefs();
        final list = prefs.getStringList(storageKey) ?? [];
        _quarantinedCount =
            (prefs.getStringList(quarantineStorageKey) ?? const []).length;
        final orders = <QueuedOfflineOrder>[];
        var unreadableCount = 0;

        for (final raw in list) {
          final unsealed = await _unsealPayload(raw, prefs);
          if (unsealed != null && unsealed.isNotEmpty) {
            try {
              final map = jsonDecode(unsealed) as Map<String, dynamic>;
              final order = QueuedOfflineOrder.fromMap(map);
              if (order.status != 'pending') continue;
              if (branchId == null || branchId.isEmpty || order.branchId == branchId) {
                orders.add(order);
              }
            } catch (e) {
              unreadableCount++;
              debugPrint('⚠️ [OfflinePosVault] Error parsing vault entry: $e');
            }
          } else {
            unreadableCount++;
          }
        }

        if (unreadableCount > 0) {
          _lastVaultWarning =
              'Detected $unreadableCount unreadable offline vault entry(ies). Raw entries were preserved untouched.';
          debugPrint('🚨 [OfflinePosVault] $_lastVaultWarning');
        }

        // Sort by creation time (FIFO)
        orders.sort((a, b) => a.createdAt.compareTo(b.createdAt));
        return orders;
      } catch (e) {
        debugPrint('⚠️ [OfflinePosVault] Error reading vault: $e');
        return [];
      }
    });
  }

  /// Removes an order from disk storage once server confirms upload
  static Future<void> removeOrder(String localVaultId) async {
    return _synchronized(() async {
      try {
        final prefs = await _freshPrefs();
        final list = prefs.getStringList(storageKey) ?? [];
        final retained = <String>[];
        final toQuarantine = <String>[];
        for (final raw in list) {
          final unsealed = await _unsealPayload(raw, prefs);
          if (unsealed == null) {
            toQuarantine.add(raw);
            continue;
          }
          try {
            final map = jsonDecode(unsealed) as Map<String, dynamic>;
            if (map['localVaultId'] != localVaultId) {
              retained.add(raw);
            }
          } catch (_) {
            toQuarantine.add(raw);
          }
        }
        if (toQuarantine.isNotEmpty) {
          await _quarantineEntries(
            prefs,
            toQuarantine,
            'Moved ${toQuarantine.length} undecryptable entry(ies) to quarantine during removeOrder($localVaultId).',
          );
        }
        await _writeVaultList(prefs, retained);
        debugPrint('🗑️ [OfflinePosVault] Removed synced order $localVaultId from vault');
      } catch (e) {
        debugPrint('⚠️ [OfflinePosVault] Error removing order: $e');
        rethrow;
      }
    });
  }

  /// Marks an order as discarded (e.g. after cashier confirms it was already placed on another terminal)
  static Future<void> markDiscarded(String localVaultId) async {
    await removeOrder(localVaultId);
  }

  /// Clears all orders from the local vault (use for debug or factory reset)
  static Future<void> clearVault() async {
    return _synchronized(() async {
      final prefs = await _freshPrefs();
      await prefs.remove(storageKey);
      _quarantinedCount =
          (prefs.getStringList(quarantineStorageKey) ?? const []).length;
      if (_quarantinedCount == 0) {
        _lastVaultWarning = null;
      }
    });
  }

  // ── Internal Storage & Tamper Protection ──────────────────────────────────

  static Future<void> _saveOrder(QueuedOfflineOrder order) async {
    return _synchronized(() async {
      final prefs = await _freshPrefs();
      final list = prefs.getStringList(storageKey) ?? [];
      final retained = <String>[];
      final toQuarantine = <String>[];
      for (final raw in list) {
        final unsealed = await _unsealPayload(raw, prefs);
        if (unsealed == null) {
          toQuarantine.add(raw);
          continue;
        }
        try {
          final map = jsonDecode(unsealed) as Map<String, dynamic>;
          if (map['localVaultId'] != order.localVaultId) {
            retained.add(raw);
          }
        } catch (_) {
          toQuarantine.add(raw);
        }
      }

      final encodable = _makeEncodable(order.toMap());
      final jsonStr = jsonEncode(encodable);
      final sealed = await _sealPayload(jsonStr, prefs);
      if (toQuarantine.isNotEmpty) {
        await _quarantineEntries(
          prefs,
          toQuarantine,
          'Moved ${toQuarantine.length} undecryptable entry(ies) to quarantine during saveOrder(${order.localVaultId}).',
        );
      }
      retained.add(sealed);
      await _writeVaultList(prefs, retained);
    });
  }

  static List<int> _keystreamXor(
    List<int> bytes,
    List<int> key,
    List<int> nonce,
  ) {
    final out = List<int>.filled(bytes.length, 0);
    var offset = 0;
    var counter = 0;
    final hmac = Hmac(sha256, key);
    while (offset < bytes.length) {
      final blockInput = <int>[
        ...nonce,
        (counter >> 24) & 0xff,
        (counter >> 16) & 0xff,
        (counter >> 8) & 0xff,
        counter & 0xff,
      ];
      final block = hmac.convert(blockInput).bytes;
      for (var i = 0; i < block.length && offset < bytes.length; i++, offset++) {
        out[offset] = bytes[offset] ^ block[i];
      }
      counter++;
    }
    return out;
  }

  static Future<String> _sealPayload(
    String jsonStr,
    SharedPreferences prefs,
  ) async {
    final key = await _getVaultKey(prefs, createIfMissing: true);
    if (key == null) {
      throw StateError(
        _lastVaultWarning ??
            'Offline vault key is missing or corrupted — existing queued entries preserved untouched.',
      );
    }
    final random = Random.secure();
    final nonce = List<int>.generate(16, (_) => random.nextInt(256));
    final nonceB64 = base64Encode(nonce);
    final cipherBytes = _keystreamXor(utf8.encode(jsonStr), key, nonce);
    final b64 = base64Encode(cipherBytes);
    final sig = Hmac(sha256, key)
        .convert(utf8.encode('$nonceB64|$b64'))
        .toString();
    return jsonEncode({
      '_sealed': true,
      'v': 2,
      'nonce': nonceB64,
      'payload': b64,
      'sig': sig,
    });
  }

  static Future<String?> _unsealPayload(
    String raw,
    SharedPreferences prefs,
  ) async {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['_sealed'] == true) {
        if (decoded['v'] == 2) {
          final nonceB64 = decoded['nonce']?.toString() ?? '';
          final b64 = decoded['payload']?.toString() ?? '';
          final sig = decoded['sig']?.toString() ?? '';
          if (nonceB64.isEmpty || b64.isEmpty || sig.isEmpty) return null;
          final key = await _getVaultKey(prefs, createIfMissing: false);
          if (key == null) return null;
          final expectedSig = Hmac(sha256, key)
              .convert(utf8.encode('$nonceB64|$b64'))
              .toString();
          if (sig != expectedSig) {
            debugPrint('⚠️ [OfflinePosVault] Tampering detected in v2 vault entry! Signature mismatch.');
            return null;
          }
          final plainBytes = _keystreamXor(
            base64Decode(b64),
            key,
            base64Decode(nonceB64),
          );
          return utf8.decode(plainBytes);
        }
        // Legacy v1 checksum compatibility for migration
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
    if (value is Timestamp) {
      return {
        '__vaultType': 'timestamp',
        'seconds': value.seconds,
        'nanoseconds': value.nanoseconds,
      };
    }
    if (value is GeoPoint) {
      return {
        '__vaultType': 'geopoint',
        'latitude': value.latitude,
        'longitude': value.longitude,
      };
    }
    if (value is FieldValue) {
      return {'__vaultType': 'serverTimestamp'};
    }
    if (value is DateTime) {
      return {
        '__vaultType': 'datetime',
        'iso': value.toIso8601String(),
      };
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), _makeEncodable(v)));
    }
    if (value is Iterable) {
      return value.map(_makeEncodable).toList();
    }
    return value.toString();
  }

  /// Restores structured Firestore values (`Timestamp`, `GeoPoint`,
  /// `FieldValue.serverTimestamp`) from serialized vault maps (and repairs legacy
  /// stringified `FieldValue(...)` / `Timestamp(...)` entries).
  static dynamic rehydratePayload(dynamic value) {
    if (value is Map) {
      final marker = value['__vaultType']?.toString();
      if (marker == 'timestamp') {
        final sec = (value['seconds'] as num?)?.toInt() ?? 0;
        final nsec = (value['nanoseconds'] as num?)?.toInt() ?? 0;
        return Timestamp(sec, nsec);
      }
      if (marker == 'geopoint') {
        final lat = (value['latitude'] as num?)?.toDouble() ?? 0.0;
        final lng = (value['longitude'] as num?)?.toDouble() ?? 0.0;
        return GeoPoint(lat, lng);
      }
      if (marker == 'serverTimestamp') {
        return FieldValue.serverTimestamp();
      }
      if (marker == 'datetime') {
        final parsed = DateTime.tryParse(value['iso']?.toString() ?? '');
        return parsed != null
            ? Timestamp.fromDate(parsed)
            : FieldValue.serverTimestamp();
      }
      return value.map(
        (k, v) => MapEntry(k.toString(), rehydratePayload(v)),
      );
    }
    if (value is List) {
      return value.map(rehydratePayload).toList();
    }
    if (value is String) {
      if (value.startsWith('FieldValue(')) {
        return FieldValue.serverTimestamp();
      }
      final tsMatch = RegExp(
        r'^Timestamp\(seconds=(\d+),\s*nanoseconds=(\d+)\)$',
      ).firstMatch(value);
      if (tsMatch != null) {
        return Timestamp(
          int.parse(tsMatch.group(1)!),
          int.parse(tsMatch.group(2)!),
        );
      }
    }
    return value;
  }

  @visibleForTesting
  static dynamic encodeForTesting(dynamic value) => _makeEncodable(value);
}
