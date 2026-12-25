// lib/services/backup/backup_service.dart
//
// Industry-grade local backup orchestrator for Zayka Admin.
// Strategy: Collection Walker + Branch Isolation + AES-256-CBC Encrypted + GZip Compressed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/web_download.dart';
import 'backup_manifest.dart';

/// Keys used to persist last-backup metadata in SharedPreferences.
const _kLastBackupTimeKey = 'backup_last_time';
const _kLastBackupPathKey = 'backup_last_path';
const _kLastBackupDocCountKey = 'backup_last_doc_count';
const _kLastBackupBranchKey = 'backup_last_branch';

/// Collections backed up as flat top-level collections.
const List<String> _kCoreCollections = [
  // Orders & Sales
  'orders',
  'Orders',
  'promoSales',
  // Menu & Catalog
  'menu_items',
  'menu_categories',
  'combos',
  'recipes',
  // Inventory & Logistics
  'ingredients',
  'inventoryOperations',
  'purchase_orders',
  'stock_transfers',
  'inventory_audit_events',
  'suppliers',
  'supplier_item_prices',
  'waste_entries',
  'stock_movements',
  'stocktakes',
  // Staff & HR
  'staff',
  'attendance',
  'attendance_config',
  'shifts',
  'payroll_runs',
  'payroll_config',
  'payroll_config_history',
  'leave_requests',
  'staff_compensation_history',
  'payroll_corrections',
  // Finance & Wallets
  'expenses',
  'company_wallets',
  'company_wallet_transactions',
  'wallet_accounts',
  'wallet_transactions',
  'wallet_holds',
  'wallet_topups',
  // Settings & System Config
  'settings',
  'aggregators',
  'Branch',
  'config',
  'coupons',
  'timingTemplates',
  // Customers & QR
  'clients',
  'marketing_campaigns',
  'qr_sessions',
  'qr_tokens',
  // Audit Logs
  'audit_logs',
  'audit_trail',
  'changeLogs',
  // POS System
  'pos_registers',
  'pos_pending_inventory_deductions',
  'pos_client_operations',
];

/// Collections that have sub-collections.
const Map<String, List<String>> _kSubCollections = {
  'clients': ['addresses'],
  'marketing_campaigns': ['recipients'],
};

/// Collections with single `branchId` field.
const Set<String> _kSingleBranchCollections = {
  'orders',
  'Orders',
  'expenses',
  'attendance',
  'shifts',
  'payroll_runs',
  'waste_entries',
  'stocktakes',
  'inventoryOperations',
  'purchase_orders',
  'stock_transfers',
  'pos_registers',
  'pos_client_operations',
};

/// Collections with `branchIds` array field.
const Set<String> _kArrayBranchCollections = {
  'menu_items',
  'menu_categories',
  'combos',
  'promoSales',
  'coupons',
  'recipes',
  'ingredients',
  'suppliers',
  'staff',
  'marketing_campaigns',
};

/// Collections that can be date-filtered.
const Set<String> _kDateFilteredCollections = {
  'orders',
  'Orders',
};

class BackupService {
  BackupService({FirebaseFirestore? db}) : _db = db ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;
  final StreamController<BackupProgress> _progressController =
      StreamController<BackupProgress>.broadcast();

  Stream<BackupProgress> get progressStream => _progressController.stream;

  // ─────────────────────────────────────────────────────────────
  // PUBLIC API
  // ─────────────────────────────────────────────────────────────

  /// Creates a local backup file and triggers save/download.
  Future<BackupResult> createBackup({
    BackupDateRangeConfig dateRangeConfig = BackupDateRangeConfig.allTime,
    String? password,
    String? branchId,
    String? branchName,
  }) async {
    try {
      _emit('Initializing backup engine...', 0, 100, 'reading');

      String appVersion = '1.0.0';
      try {
        final appInfo = await PackageInfo.fromPlatform();
        appVersion = appInfo.version;
      } catch (_) {}

      final projectId = _db.app.options.projectId;

      // ── 1. Walk all collections safely ─────────────────────────
      final Map<String, dynamic> collectionsMap = {};
      int totalDocs = 0;

      for (int i = 0; i < _kCoreCollections.length; i++) {
        final collectionName = _kCoreCollections[i];
        _emit('Reading collection: $collectionName', totalDocs, totalDocs + 500, 'reading');

        try {
          final docs = await _readCollection(
            collectionName,
            dateRangeConfig: _kDateFilteredCollections.contains(collectionName)
                ? dateRangeConfig
                : null,
            branchId: (branchId != null && branchId.isNotEmpty && branchId != 'all')
                ? branchId
                : null,
            totalSoFar: totalDocs,
          );
          if (docs.isNotEmpty) {
            collectionsMap[collectionName] = docs;
            totalDocs += docs.length;
          }
        } catch (e) {
          debugPrint('[BackupService] Warning: collection $collectionName skipped: $e');
        }
      }

      // ── 2. Walk Sub-collections ──────────────────────────────
      for (final entry in _kSubCollections.entries) {
        final parentName = entry.key;
        final subNames = entry.value;
        final parentDocs =
            collectionsMap[parentName] as List<Map<String, dynamic>>? ?? [];

        for (final subName in subNames) {
          for (final parentDoc in parentDocs) {
            final parentId = parentDoc['__id'] as String?;
            if (parentId == null) continue;

            try {
              final subDocs = await _readSubCollection(
                parentCollection: parentName,
                parentId: parentId,
                subCollection: subName,
              );
              if (subDocs.isNotEmpty) {
                parentDoc['__sub_$subName'] = subDocs;
                totalDocs += subDocs.length;
              }
            } catch (e) {
              debugPrint('[BackupService] Warning: sub-collection $subName of $parentId skipped: $e');
            }
          }
        }
      }

      // ── 3. Build JSON Envelope ───────────────────────────────
      _emit('Compressing payload...', totalDocs, totalDocs, 'compressing');

      final manifest = BackupManifest(
        schemaVersion: BackupManifest.currentSchemaVersion,
        appVersion: appVersion,
        createdAt: DateTime.now().toUtc(),
        projectId: projectId,
        totalDocuments: totalDocs,
        totalCollections: collectionsMap.length,
        isEncrypted: password != null && password.isNotEmpty,
        branchId: branchId,
        branchName: branchName,
        ordersFrom: dateRangeConfig.from,
        ordersTo: dateRangeConfig.to,
      );

      final envelope = {
        'manifest': manifest.toJson(),
        'collections': collectionsMap,
      };

      // ── 4. Serialize to JSON & GZip Compress ──────────────────
      final jsonBytes = utf8.encode(jsonEncode(envelope));
      final gzipped = GZipEncoder().encode(jsonBytes) as List<int>;

      // ── 5. Optionally AES-256-CBC Encrypt ─────────────────────
      Uint8List finalBytes;
      if (password != null && password.isNotEmpty) {
        _emit('Encrypting with AES-256-CBC...', totalDocs, totalDocs, 'encrypting');
        finalBytes = _encryptBytes(Uint8List.fromList(gzipped), password);
      } else {
        finalBytes = Uint8List.fromList(gzipped);
      }

      // ── 6. Save/Download to Device ────────────────────────────
      _emit('Delivering file to device...', totalDocs, totalDocs, 'saving');
      final filePath = await _saveToDevice(finalBytes, password != null && password.isNotEmpty);

      // ── 7. Persist Metadata in SharedPreferences ─────────────
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kLastBackupTimeKey, DateTime.now().toIso8601String());
        await prefs.setString(_kLastBackupPathKey, filePath);
        await prefs.setInt(_kLastBackupDocCountKey, totalDocs);
        if (branchName != null) {
          await prefs.setString(_kLastBackupBranchKey, branchName);
        }
      } catch (_) {}

      _progressController.add(BackupProgress(
        currentCollection: 'Completed',
        documentsProcessed: totalDocs,
        totalEstimated: totalDocs,
        phase: 'done',
      ));

      return BackupResult.success(
        filePath: filePath,
        docCount: totalDocs,
        collectionCount: collectionsMap.length,
      );
    } catch (e, st) {
      debugPrint('[BackupService] ERROR: $e\n$st');
      return BackupResult.failure(e.toString());
    }
  }

  // ─────────────────────────────────────────────────────────────
  // LAST BACKUP METADATA
  // ─────────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>?> lastBackupInfo() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final time = prefs.getString(_kLastBackupTimeKey);
      if (time == null) return null;
      return {
        'time': DateTime.tryParse(time),
        'path': prefs.getString(_kLastBackupPathKey),
        'docCount': prefs.getInt(_kLastBackupDocCountKey) ?? 0,
        'branch': prefs.getString(_kLastBackupBranchKey),
      };
    } catch (_) {
      return null;
    }
  }

  // ─────────────────────────────────────────────────────────────
  // PRIVATE HELPERS
  // ─────────────────────────────────────────────────────────────

  /// Reads a Firestore collection with branch filtering and fallback resilience.
  Future<List<Map<String, dynamic>>> _readCollection(
    String collectionName, {
    BackupDateRangeConfig? dateRangeConfig,
    String? branchId,
    int totalSoFar = 0,
  }) async {
    final List<Map<String, dynamic>> results = [];
    DocumentSnapshot? lastDoc;

    while (true) {
      Query query = _db.collection(collectionName).limit(500);

      // Apply branch filtering where relevant
      if (branchId != null) {
        if (_kSingleBranchCollections.contains(collectionName)) {
          query = query.where('branchIds', arrayContains: branchId);
        } else if (_kArrayBranchCollections.contains(collectionName)) {
          query = query.where('branchIds', arrayContains: branchId);
        }
      }

      // Apply date filtering where relevant
      if (dateRangeConfig?.from != null) {
        query = query.where('createdAt',
            isGreaterThanOrEqualTo: Timestamp.fromDate(dateRangeConfig!.from!));
      }
      if (dateRangeConfig?.to != null) {
        query = query.where('createdAt',
            isLessThanOrEqualTo: Timestamp.fromDate(dateRangeConfig!.to!));
      }

      if (lastDoc != null) {
        query = query.startAfterDocument(lastDoc);
      }

      QuerySnapshot snapshot;
      try {
        snapshot = await query.get();
      } catch (e) {
        // If composite index is missing or field query failed, fallback to plain limit + in-memory filter
        debugPrint('[BackupService] Query failed on $collectionName ($e), using resilient in-memory filter fallback.');
        query = _db.collection(collectionName).limit(500);
        if (lastDoc != null) query = query.startAfterDocument(lastDoc);
        snapshot = await query.get();

        if (snapshot.docs.isEmpty) break;

        for (final doc in snapshot.docs) {
          final data = doc.data() as Map<String, dynamic>? ?? {};
          // In-memory branch filter check
          if (branchId != null) {
            final rawBranchIds = data['branchIds'];
            final rawBranchId = data['branchId']?.toString().trim();
            final List<String> docBranchIds = rawBranchIds is List
                ? rawBranchIds.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
                : (rawBranchId != null && rawBranchId.isNotEmpty ? [rawBranchId] : []);
            if (!docBranchIds.contains(branchId)) continue;
          }
          // In-memory date filter check
          if (dateRangeConfig?.from != null) {
            final createdAt = (data['createdAt'] as Timestamp?)?.toDate();
            if (createdAt != null && createdAt.isBefore(dateRangeConfig!.from!)) continue;
          }
          if (dateRangeConfig?.to != null) {
            final createdAt = (data['createdAt'] as Timestamp?)?.toDate();
            if (createdAt != null && createdAt.isAfter(dateRangeConfig!.to!)) continue;
          }

          results.add({'__id': doc.id, ..._sanitize(data)});
        }

        lastDoc = snapshot.docs.last;
        _emit(collectionName, totalSoFar + results.length, totalSoFar + results.length + 500, 'reading');
        if (snapshot.docs.length < 500) break;
        continue;
      }

      if (snapshot.docs.isEmpty) break;

      for (final doc in snapshot.docs) {
        results.add({'__id': doc.id, ..._sanitize(doc.data() as Map<String, dynamic>)});
      }

      lastDoc = snapshot.docs.last;

      _emit(
        collectionName,
        totalSoFar + results.length,
        totalSoFar + results.length + 500,
        'reading',
      );

      if (snapshot.docs.length < 500) break;
    }

    return results;
  }

  /// Reads a sub-collection for a parent doc.
  Future<List<Map<String, dynamic>>> _readSubCollection({
    required String parentCollection,
    required String parentId,
    required String subCollection,
  }) async {
    final List<Map<String, dynamic>> results = [];
    DocumentSnapshot? lastDoc;

    while (true) {
      Query query = _db
          .collection(parentCollection)
          .doc(parentId)
          .collection(subCollection)
          .limit(500);

      if (lastDoc != null) query = query.startAfterDocument(lastDoc);

      final snapshot = await query.get();
      if (snapshot.docs.isEmpty) break;

      for (final doc in snapshot.docs) {
        results.add({'__id': doc.id, ..._sanitize(doc.data() as Map<String, dynamic>)});
      }

      lastDoc = snapshot.docs.last;
      if (snapshot.docs.length < 500) break;
    }

    return results;
  }

  /// Sanitizes Firestore data types into JSON-safe representations.
  Map<String, dynamic> _sanitize(Map<String, dynamic> map) {
    return map.map((key, value) => MapEntry(key, _sanitizeValue(value)));
  }

  dynamic _sanitizeValue(dynamic v) {
    if (v == null) return null;
    if (v is Timestamp) {
      return {
        '__type': 'Timestamp',
        'seconds': v.seconds,
        'nanoseconds': v.nanoseconds,
      };
    }
    if (v is GeoPoint) {
      return {
        '__type': 'GeoPoint',
        'latitude': v.latitude,
        'longitude': v.longitude,
      };
    }
    if (v is DocumentReference) {
      return {
        '__type': 'DocumentReference',
        'path': v.path,
      };
    }
    if (v is Map) {
      return v.map((key, val) => MapEntry(key.toString(), _sanitizeValue(val)));
    }
    if (v is List) {
      return v.map(_sanitizeValue).toList();
    }
    return v;
  }

  /// AES-256-CBC encryption using PBKDF2-derived key.
  Uint8List _encryptBytes(Uint8List plaintext, String password) {
    final random = Random.secure();
    final salt = Uint8List.fromList(List.generate(16, (_) => random.nextInt(256)));
    final ivBytes = Uint8List.fromList(List.generate(16, (_) => random.nextInt(256)));

    final key = _deriveKey(password, salt);
    final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
    final encrypted = encrypter.encryptBytes(plaintext, iv: enc.IV(ivBytes));

    final builder = BytesBuilder();
    builder.add(salt);
    builder.add(ivBytes);
    builder.add(encrypted.bytes);
    return builder.toBytes();
  }

  enc.Key _deriveKey(String password, Uint8List salt) {
    final passwordBytes = utf8.encode(password);
    final derived = _pbkdf2Sha256(passwordBytes, salt, 100000, 32);
    return enc.Key(derived);
  }

  Uint8List _pbkdf2Sha256(
      List<int> password, List<int> salt, int iterations, int keyLength) {
    var u = _hmacSha256(password, [...salt, 0, 0, 0, 1]);
    final result = Uint8List.fromList(u);
    for (int i = 1; i < iterations; i++) {
      u = _hmacSha256(password, u);
      for (int j = 0; j < result.length; j++) {
        result[j] ^= u[j];
      }
    }
    return result.sublist(0, keyLength);
  }

  List<int> _hmacSha256(List<int> key, List<int> data) {
    final keyBytes =
        Uint8List.fromList(key.length > 64 ? _sha256(key) : key);
    final paddedKey = Uint8List(64);
    paddedKey.setRange(0, keyBytes.length, keyBytes);
    final ipad = Uint8List(64 + data.length);
    final opad = Uint8List(64 + 32);
    for (int i = 0; i < 64; i++) {
      ipad[i] = paddedKey[i] ^ 0x36;
      opad[i] = paddedKey[i] ^ 0x5c;
    }
    ipad.setRange(64, ipad.length, data);
    final inner = _sha256(ipad);
    opad.setRange(64, opad.length, inner);
    return _sha256(opad);
  }

  List<int> _sha256(List<int> data) {
    final digest = sha256.convert(data).bytes;
    return digest;
  }

  /// Universal Multi-Platform File Saver.
  /// Works reliably on Web (browser download), Desktop, and Mobile.
  Future<String> _saveToDevice(Uint8List bytes, bool isEncrypted) async {
    final now = DateTime.now();
    final stamp =
        '${now.year}${_p(now.month)}${_p(now.day)}_${_p(now.hour)}${_p(now.minute)}';
    final fullFileName = 'zayka_backup_$stamp.zayka_backup';

    // 1. Web: Directly trigger browser download via HTML anchor with full filename
    if (kIsWeb) {
      downloadRawBytes(bytes, fullFileName);
      return fullFileName;
    }

    // 2. Native Desktop & Mobile: FileSaver + local write fallback
    try {
      final savedPath = await FileSaver.instance.saveFile(
        name: fullFileName,
        bytes: bytes,
        fileExtension: 'zayka_backup',
        mimeType: MimeType.other,
      );
      if (savedPath.isNotEmpty) {
        return savedPath;
      }
    } catch (e) {
      debugPrint('[BackupService] FileSaver save error: $e');
    }

    try {
      Directory saveDir;
      if (Platform.isAndroid) {
        final dirs = await getExternalStorageDirectories();
        saveDir = dirs?.isNotEmpty == true
            ? dirs!.first
            : await getApplicationDocumentsDirectory();
      } else {
        saveDir = await getApplicationDocumentsDirectory();
      }
      final file = File('${saveDir.path}/$fullFileName');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (e) {
      debugPrint('[BackupService] Local file fallback save error: $e');
    }

    return fullFileName;
  }

  void _emit(String collection, int done, int total, String phase) {
    if (!_progressController.isClosed) {
      _progressController.add(BackupProgress(
        currentCollection: collection,
        documentsProcessed: done,
        totalEstimated: total,
        phase: phase,
      ));
    }
  }

  String _p(int n) => n.toString().padLeft(2, '0');

  void dispose() {
    _progressController.close();
  }
}
