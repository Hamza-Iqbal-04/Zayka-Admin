// lib/services/pos/pos_order_settings_service.dart
// Global & per-branch configuration for POS order workflow:
// - Auto-accept timer (POS-only)
// - Dine-In service mode (table_service | counter_service | hybrid)
// - Optional buzzer / table-tent # field for counter-service dine-in
// Stored in Firestore at `settings/pos_config` with SharedPreferences offline cache.

import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Controls how Dine-In orders behave for a branch.
///
/// - [tableService]: Fixed numbered tables required; full occupy/serve/dirty/clean cycle.
/// - [counterService]: Mall food court / open seating; no tableId required, daily token # primary.
/// - [hybrid]: Table is optional; orders with a table follow table cycle, others follow counter cycle.
enum DineInServiceMode {
  tableService,
  counterService,
  hybrid;

  String get wireValue {
    switch (this) {
      case DineInServiceMode.tableService:
        return 'table_service';
      case DineInServiceMode.counterService:
        return 'counter_service';
      case DineInServiceMode.hybrid:
        return 'hybrid';
    }
  }

  String get label {
    switch (this) {
      case DineInServiceMode.tableService:
        return 'Fixed Tables';
      case DineInServiceMode.counterService:
        return 'Food Court / Counter';
      case DineInServiceMode.hybrid:
        return 'Hybrid (Tables + Open Seating)';
    }
  }

  String get shortLabel {
    switch (this) {
      case DineInServiceMode.tableService:
        return 'Table Service';
      case DineInServiceMode.counterService:
        return 'Counter Service';
      case DineInServiceMode.hybrid:
        return 'Hybrid';
    }
  }

  String get description {
    switch (this) {
      case DineInServiceMode.tableService:
        return 'Requires selecting a table. Tracks Occupy → Serve → Dirty → Clean cycle on Floor Plan.';
      case DineInServiceMode.counterService:
        return 'No table required. Uses daily Token # (plus optional Buzzer/Tent #) for open food-court seating.';
      case DineInServiceMode.hybrid:
        return 'Table optional. Pick a table for seated service, or leave blank for counter/token Dine-In.';
    }
  }

  static DineInServiceMode parse(
    dynamic raw, {
    DineInServiceMode fallback = DineInServiceMode.tableService,
  }) {
    final normalized = (raw ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    switch (normalized) {
      case 'table_service':
      case 'table':
      case 'tables':
      case 'full_service':
      case 'dine_in_table':
        return DineInServiceMode.tableService;
      case 'counter_service':
      case 'counter':
      case 'food_court':
      case 'foodcourt':
      case 'qsr':
      case 'open_seating':
        return DineInServiceMode.counterService;
      case 'hybrid':
      case 'optional':
      case 'both':
      case 'mixed':
        return DineInServiceMode.hybrid;
      default:
        return fallback;
    }
  }
}

class PosAutoAcceptConfig {
  static const int minSeconds = 5;
  static const int maxSeconds = 600;
  static const int defaultSeconds = 30;
  static const bool defaultEnabled = true;
  static const DineInServiceMode defaultDineInServiceMode =
      DineInServiceMode.tableService;
  static const bool defaultShowPagerFieldInCounterMode = false;

  /// When `true`: POS orders start as `pending` and automatically transition
  /// to `preparing` after [autoAcceptSeconds].
  /// When `false`: POS orders skip `pending` and start directly in `preparing`.
  final bool autoAcceptEnabled;
  final int autoAcceptSeconds;

  /// Per-branch or global dine-in workflow mode.
  final DineInServiceMode dineInServiceMode;

  /// When `true` in `counter_service` or `hybrid` mode, POS and Kiosk can show
  /// an optional Buzzer / Table-Tent # input for dine-in orders without tables.
  final bool showPagerFieldInCounterMode;

  final bool isBranchOverride;
  final DateTime? updatedAt;
  final String? updatedBy;

  const PosAutoAcceptConfig({
    this.autoAcceptEnabled = defaultEnabled,
    this.autoAcceptSeconds = defaultSeconds,
    this.dineInServiceMode = defaultDineInServiceMode,
    this.showPagerFieldInCounterMode = defaultShowPagerFieldInCounterMode,
    this.isBranchOverride = false,
    this.updatedAt,
    this.updatedBy,
  });

  static const PosAutoAcceptConfig defaults = PosAutoAcceptConfig();

  Duration get delay => Duration(seconds: clampSeconds(autoAcceptSeconds));

  static int clampSeconds(int value) {
    if (value < minSeconds) return minSeconds;
    if (value > maxSeconds) return maxSeconds;
    return value;
  }

  static int _parseSeconds(dynamic raw, {int fallback = defaultSeconds}) {
    if (raw is int) return clampSeconds(raw);
    if (raw is num) return clampSeconds(raw.round());
    final parsed = int.tryParse(raw?.toString().trim() ?? '');
    if (parsed == null) return fallback;
    return clampSeconds(parsed);
  }

  static bool _parseBool(dynamic raw, {bool fallback = defaultEnabled}) {
    if (raw is bool) return raw;
    if (raw is String) {
      final lower = raw.trim().toLowerCase();
      if (lower == 'true' || lower == '1') return true;
      if (lower == 'false' || lower == '0') return false;
    }
    return fallback;
  }

  static DateTime? _parseDate(dynamic raw) {
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return null;
  }

  factory PosAutoAcceptConfig.fromMap(
    Map<String, dynamic>? map, {
    bool isBranchOverride = false,
    PosAutoAcceptConfig fallback = defaults,
  }) {
    if (map == null || map.isEmpty) {
      return isBranchOverride ? fallback : defaults;
    }
    return PosAutoAcceptConfig(
      autoAcceptEnabled: _parseBool(
        map['posAutoAcceptEnabled'] ?? map['autoAcceptEnabled'],
        fallback: fallback.autoAcceptEnabled,
      ),
      autoAcceptSeconds: _parseSeconds(
        map['posAutoAcceptSeconds'] ?? map['autoAcceptSeconds'],
        fallback: fallback.autoAcceptSeconds,
      ),
      dineInServiceMode: DineInServiceMode.parse(
        map['dineInServiceMode'],
        fallback: fallback.dineInServiceMode,
      ),
      showPagerFieldInCounterMode: _parseBool(
        map['showPagerFieldInCounterMode'],
        fallback: fallback.showPagerFieldInCounterMode,
      ),
      isBranchOverride: isBranchOverride,
      updatedAt: _parseDate(map['updatedAt']),
      updatedBy: map['updatedBy']?.toString(),
    );
  }

  Map<String, dynamic> toMap() => {
        'posAutoAcceptEnabled': autoAcceptEnabled,
        'posAutoAcceptSeconds': clampSeconds(autoAcceptSeconds),
        'dineInServiceMode': dineInServiceMode.wireValue,
        'showPagerFieldInCounterMode': showPagerFieldInCounterMode,
      };

  Map<String, dynamic> toCacheMap() => {
        'posAutoAcceptEnabled': autoAcceptEnabled,
        'posAutoAcceptSeconds': clampSeconds(autoAcceptSeconds),
        'dineInServiceMode': dineInServiceMode.wireValue,
        'showPagerFieldInCounterMode': showPagerFieldInCounterMode,
        'isBranchOverride': isBranchOverride,
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
        if (updatedBy != null) 'updatedBy': updatedBy,
      };

  PosAutoAcceptConfig copyWith({
    bool? autoAcceptEnabled,
    int? autoAcceptSeconds,
    DineInServiceMode? dineInServiceMode,
    bool? showPagerFieldInCounterMode,
    bool? isBranchOverride,
    DateTime? updatedAt,
    String? updatedBy,
  }) {
    return PosAutoAcceptConfig(
      autoAcceptEnabled: autoAcceptEnabled ?? this.autoAcceptEnabled,
      autoAcceptSeconds: autoAcceptSeconds != null
          ? clampSeconds(autoAcceptSeconds)
          : this.autoAcceptSeconds,
      dineInServiceMode: dineInServiceMode ?? this.dineInServiceMode,
      showPagerFieldInCounterMode:
          showPagerFieldInCounterMode ?? this.showPagerFieldInCounterMode,
      isBranchOverride: isBranchOverride ?? this.isBranchOverride,
      updatedAt: updatedAt ?? this.updatedAt,
      updatedBy: updatedBy ?? this.updatedBy,
    );
  }

  String get formattedDelay {
    final sec = clampSeconds(autoAcceptSeconds);
    if (sec % 60 == 0) {
      final mins = sec ~/ 60;
      return mins == 1 ? '1 min' : '$mins mins';
    }
    if (sec > 60) {
      final mins = sec ~/ 60;
      final rem = sec % 60;
      return '${mins}m ${rem}s';
    }
    return '${sec}s';
  }
}

class PosOrderSettingsService extends ChangeNotifier {
  PosOrderSettingsService._();

  static final PosOrderSettingsService instance = PosOrderSettingsService._();

  static const String settingsCollection = 'settings';
  static const String posConfigDocId = 'pos_config';
  static const String _cacheKey = 'pos_auto_accept_config_v1';
  static const Duration _writeTimeout = Duration(seconds: 15);
  static const Duration _retryDelay = Duration(seconds: 5);

  PosAutoAcceptConfig _globalConfig = PosAutoAcceptConfig.defaults;
  Map<String, PosAutoAcceptConfig> _branchOverrides = const {};
  Map<String, Map<String, dynamic>> _rawBranchOverrides = const {};
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _sub;
  StreamSubscription<User?>? _authSub;
  Timer? _retryTimer;
  bool _cacheLoaded = false;
  bool _watching = false;
  bool _authBound = false;
  DateTime? _lastSyncedAt;
  String? _lastSyncError;

  PosAutoAcceptConfig get globalConfig => _globalConfig;
  Map<String, PosAutoAcceptConfig> get branchOverrides =>
      Map.unmodifiable(_branchOverrides);
  List<String> get overriddenBranchIds =>
      _branchOverrides.keys.toList(growable: false)..sort();
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? get lastSyncError => _lastSyncError;
  bool get isWatching => _watching;
  bool get isSynced => _lastSyncedAt != null && _lastSyncError == null;

  /// Returns true if [branchId] has its own explicit override stored.
  bool hasBranchOverride(String? branchId) {
    final clean = (branchId ?? '').trim();
    return clean.isNotEmpty && _branchOverrides.containsKey(clean);
  }

  /// Synchronously resolves effective POS config for [branchId].
  /// Safe to call even before Firestore responds (uses cached or safe defaults).
  PosAutoAcceptConfig resolveForBranch(String? branchId) {
    final clean = (branchId ?? '').trim();
    if (clean.isNotEmpty) {
      final override = _branchOverrides[clean];
      if (override != null) return override;
    }
    return _globalConfig;
  }

  /// Resolves the effective dine-in service mode for [branchId].
  DineInServiceMode resolveDineInServiceMode(String? branchId) =>
      resolveForBranch(branchId).dineInServiceMode;

  /// Returns true when fixed table selection is mandatory for dine-in orders.
  bool isTableRequiredForDineIn(String? branchId) =>
      resolveDineInServiceMode(branchId) == DineInServiceMode.tableService;

  /// Returns true when table-less food-court / counter dine-in orders are allowed.
  bool isCounterDineInAllowed(String? branchId) =>
      resolveDineInServiceMode(branchId) != DineInServiceMode.tableService;

  /// Returns true when the Floor Plan tab should be visible in POS for [branchId].
  bool shouldShowFloorPlan(String? branchId) =>
      resolveDineInServiceMode(branchId) != DineInServiceMode.counterService;

  /// Returns true when the optional Buzzer / Table-Tent # input should be shown.
  bool shouldShowPagerField(String? branchId) {
    final cfg = resolveForBranch(branchId);
    return cfg.dineInServiceMode != DineInServiceMode.tableService &&
        cfg.showPagerFieldInCounterMode;
  }

  @visibleForTesting
  void applyConfigForTest(Map<String, dynamic>? data) {
    _applyDocData(data);
  }

  @visibleForTesting
  void resetForTest() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _sub?.cancel();
    _sub = null;
    _watching = false;
    _globalConfig = PosAutoAcceptConfig.defaults;
    _branchOverrides = const {};
    _rawBranchOverrides = const {};
    _lastSyncedAt = null;
    _lastSyncError = null;
    notifyListeners();
  }

  /// Stops active Firestore listeners and clears in-memory state on sign-out.
  /// Keeps the auth listener attached so signing back in resumes live sync.
  void resetForLogout() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _sub?.cancel();
    _sub = null;
    _watching = false;
    _globalConfig = PosAutoAcceptConfig.defaults;
    _branchOverrides = const {};
    _rawBranchOverrides = const {};
    _lastSyncedAt = null;
    _lastSyncError = null;
    notifyListeners();
  }

  /// Loads offline cache (once), binds auth state changes, and starts a live
  /// Firestore listener once a user is authenticated. Safe to call repeatedly
  /// and safe in headless tests where Firebase isn't initialized.
  Future<void> ensureLoaded() async {
    if (!_cacheLoaded) {
      _cacheLoaded = true;
      await _loadFromCache();
    }
    if (Firebase.apps.isEmpty) return;
    _bindAuthListener();
    final hasUser = _hasAuthenticatedUser();
    if (!hasUser) {
      return;
    }
    if (_watching && _sub != null) return;
    _startWatching();
  }

  bool _hasAuthenticatedUser() {
    try {
      return FirebaseAuth.instance.currentUser != null;
    } catch (_) {
      return false;
    }
  }

  void _bindAuthListener() {
    if (_authBound) return;
    _authBound = true;
    try {
      _authSub = FirebaseAuth.instance.authStateChanges().listen((user) {
        if (user == null) {
          resetForLogout();
        } else {
          if (!_watching || _sub == null) {
            _startWatching();
          }
        }
      });
    } catch (e) {
      _authBound = false;
      debugPrint('PosOrderSettingsService auth listener skipped: $e');
    }
  }

  /// Forces an immediate server fetch and ensures the live listener is active.
  Future<void> refreshFromServer() async {
    if (Firebase.apps.isEmpty) return;
    if (!_hasAuthenticatedUser()) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection(settingsCollection)
          .doc(posConfigDocId)
          .get(const GetOptions(source: Source.server))
          .timeout(_writeTimeout);
      _lastSyncedAt = DateTime.now();
      _lastSyncError = null;
      _applyDocData(snap.data());
      unawaited(_saveToCache());
      if (!_watching || _sub == null) {
        _startWatching();
      }
    } catch (e) {
      _lastSyncError = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  void _startWatching() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _sub?.cancel();
    _sub = null;
    _watching = true;
    try {
      _sub = FirebaseFirestore.instance
          .collection(settingsCollection)
          .doc(posConfigDocId)
          .snapshots()
          .listen(
        (snap) {
          _lastSyncedAt = DateTime.now();
          _lastSyncError = null;
          _applyDocData(snap.data());
          unawaited(_saveToCache());
        },
        onError: (Object error) {
          debugPrint('PosOrderSettingsService snapshot error: $error');
          _sub?.cancel();
          _sub = null;
          _watching = false;
          _lastSyncError = error.toString();
          notifyListeners();
          if (_hasAuthenticatedUser()) {
            _retryTimer?.cancel();
            _retryTimer = Timer(_retryDelay, () {
              if (_hasAuthenticatedUser() && !_watching) {
                _startWatching();
              }
            });
          }
        },
      );
    } catch (e) {
      _sub = null;
      _watching = false;
      _lastSyncError = e.toString();
      notifyListeners();
      debugPrint('PosOrderSettingsService failed to start watch: $e');
    }
  }

  void _applyDocData(Map<String, dynamic>? data) {
    final nextGlobal = PosAutoAcceptConfig.fromMap(data);
    final nextOverrides = <String, PosAutoAcceptConfig>{};
    final nextRawOverrides = <String, Map<String, dynamic>>{};
    final rawOverrides = data?['branchOverrides'];
    if (rawOverrides is Map) {
      rawOverrides.forEach((key, value) {
        final branchId = key?.toString().trim() ?? '';
        if (branchId.isEmpty || value is! Map) return;
        final mapped = Map<String, dynamic>.from(value);
        nextRawOverrides[branchId] = mapped;
        nextOverrides[branchId] = PosAutoAcceptConfig.fromMap(
          mapped,
          isBranchOverride: true,
          fallback: nextGlobal,
        );
      });
    }
    _globalConfig = nextGlobal;
    _rawBranchOverrides = nextRawOverrides;
    _branchOverrides = nextOverrides;
    notifyListeners();
  }

  Future<void> _loadFromCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final globalMap = decoded['global'];
      final overridesMap = decoded['branchOverrides'];
      final nextGlobal = globalMap is Map
          ? PosAutoAcceptConfig.fromMap(Map<String, dynamic>.from(globalMap))
          : PosAutoAcceptConfig.defaults;
      final nextOverrides = <String, PosAutoAcceptConfig>{};
      if (overridesMap is Map) {
        overridesMap.forEach((key, value) {
          final branchId = key?.toString().trim() ?? '';
          if (branchId.isEmpty || value is! Map) return;
          nextOverrides[branchId] = PosAutoAcceptConfig.fromMap(
            Map<String, dynamic>.from(value),
            isBranchOverride: true,
            fallback: nextGlobal,
          );
        });
      }
      _globalConfig = nextGlobal;
      _branchOverrides = nextOverrides;
      notifyListeners();
    } catch (e) {
      debugPrint('PosOrderSettingsService cache read error: $e');
    }
  }

  Future<void> _saveToCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = jsonEncode({
        'global': _globalConfig.toCacheMap(),
        'branchOverrides': _branchOverrides.map(
          (k, v) => MapEntry(k, v.toCacheMap()),
        ),
      });
      await prefs.setString(_cacheKey, payload);
    } catch (e) {
      debugPrint('PosOrderSettingsService cache write error: $e');
    }
  }

  /// Saves global or branch-specific POS order workflow config.
  Future<void> saveConfig({
    String? branchId,
    required bool autoAcceptEnabled,
    required int autoAcceptSeconds,
    DineInServiceMode? dineInServiceMode,
    bool? showPagerFieldInCounterMode,
    required String updatedBy,
  }) async {
    final cleanBranchId = (branchId ?? '').trim();
    final clampedSeconds = PosAutoAcceptConfig.clampSeconds(autoAcceptSeconds);
    final current = resolveForBranch(cleanBranchId.isEmpty ? null : cleanBranchId);
    final effectiveMode = dineInServiceMode ?? current.dineInServiceMode;
    final effectiveShowPager =
        showPagerFieldInCounterMode ?? current.showPagerFieldInCounterMode;
    final docRef = FirebaseFirestore.instance
        .collection(settingsCollection)
        .doc(posConfigDocId);

    if (cleanBranchId.isEmpty) {
      await docRef.set({
        'posAutoAcceptEnabled': autoAcceptEnabled,
        'posAutoAcceptSeconds': clampedSeconds,
        'dineInServiceMode': effectiveMode.wireValue,
        'showPagerFieldInCounterMode': effectiveShowPager,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': updatedBy.trim(),
      }, SetOptions(merge: true)).timeout(_writeTimeout);
      final nextGlobal = PosAutoAcceptConfig(
        autoAcceptEnabled: autoAcceptEnabled,
        autoAcceptSeconds: clampedSeconds,
        dineInServiceMode: effectiveMode,
        showPagerFieldInCounterMode: effectiveShowPager,
        updatedAt: DateTime.now(),
        updatedBy: updatedBy.trim(),
      );
      _globalConfig = nextGlobal;
      // Re-apply fallback inheritance for partial branch overrides in memory.
      if (_rawBranchOverrides.isNotEmpty) {
        final recomputed = <String, PosAutoAcceptConfig>{};
        _rawBranchOverrides.forEach((id, rawMap) {
          recomputed[id] = PosAutoAcceptConfig.fromMap(
            rawMap,
            isBranchOverride: true,
            fallback: nextGlobal,
          );
        });
        _branchOverrides = recomputed;
      }
      _lastSyncedAt = DateTime.now();
      _lastSyncError = null;
    } else {
      final overrideMap = <String, dynamic>{
        'posAutoAcceptEnabled': autoAcceptEnabled,
        'posAutoAcceptSeconds': clampedSeconds,
        'dineInServiceMode': effectiveMode.wireValue,
        'showPagerFieldInCounterMode': effectiveShowPager,
        'updatedAt': Timestamp.now(),
        'updatedBy': updatedBy.trim(),
      };
      await docRef.set({
        'branchOverrides': {
          cleanBranchId: overrideMap,
        },
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': updatedBy.trim(),
      }, SetOptions(merge: true)).timeout(_writeTimeout);
      _rawBranchOverrides = {
        ..._rawBranchOverrides,
        cleanBranchId: overrideMap,
      };
      _branchOverrides = {
        ..._branchOverrides,
        cleanBranchId: PosAutoAcceptConfig(
          autoAcceptEnabled: autoAcceptEnabled,
          autoAcceptSeconds: clampedSeconds,
          dineInServiceMode: effectiveMode,
          showPagerFieldInCounterMode: effectiveShowPager,
          isBranchOverride: true,
          updatedAt: DateTime.now(),
          updatedBy: updatedBy.trim(),
        ),
      };
      _lastSyncedAt = DateTime.now();
      _lastSyncError = null;
    }

    await _saveToCache();
    notifyListeners();
  }

  /// Saves Global Default AND clears all per-branch overrides so every branch
  /// immediately uses these exact settings.
  Future<void> saveGlobalAndApplyToAllBranches({
    required bool autoAcceptEnabled,
    required int autoAcceptSeconds,
    required DineInServiceMode dineInServiceMode,
    required bool showPagerFieldInCounterMode,
    required String updatedBy,
  }) async {
    final clampedSeconds = PosAutoAcceptConfig.clampSeconds(autoAcceptSeconds);
    final docRef = FirebaseFirestore.instance
        .collection(settingsCollection)
        .doc(posConfigDocId);
    await docRef.set({
      'posAutoAcceptEnabled': autoAcceptEnabled,
      'posAutoAcceptSeconds': clampedSeconds,
      'dineInServiceMode': dineInServiceMode.wireValue,
      'showPagerFieldInCounterMode': showPagerFieldInCounterMode,
      'branchOverrides': FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': updatedBy.trim(),
    }, SetOptions(merge: true)).timeout(_writeTimeout);

    _globalConfig = PosAutoAcceptConfig(
      autoAcceptEnabled: autoAcceptEnabled,
      autoAcceptSeconds: clampedSeconds,
      dineInServiceMode: dineInServiceMode,
      showPagerFieldInCounterMode: showPagerFieldInCounterMode,
      updatedAt: DateTime.now(),
      updatedBy: updatedBy.trim(),
    );
    _rawBranchOverrides = const {};
    _branchOverrides = const {};
    _lastSyncedAt = DateTime.now();
    _lastSyncError = null;
    await _saveToCache();
    notifyListeners();
  }

  /// Removes a branch-specific override so the branch inherits Global defaults.
  Future<void> clearBranchOverride({
    required String branchId,
    required String updatedBy,
  }) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) return;
    final docRef = FirebaseFirestore.instance
        .collection(settingsCollection)
        .doc(posConfigDocId);
    await docRef.set({
      'branchOverrides': {
        cleanBranchId: FieldValue.delete(),
      },
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': updatedBy.trim(),
    }, SetOptions(merge: true)).timeout(_writeTimeout);
    final next = Map<String, PosAutoAcceptConfig>.from(_branchOverrides);
    next.remove(cleanBranchId);
    final nextRaw = Map<String, Map<String, dynamic>>.from(_rawBranchOverrides);
    nextRaw.remove(cleanBranchId);
    _branchOverrides = next;
    _rawBranchOverrides = nextRaw;
    _lastSyncedAt = DateTime.now();
    _lastSyncError = null;
    await _saveToCache();
    notifyListeners();
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _sub?.cancel();
    _authSub?.cancel();
    _watching = false;
    _authBound = false;
    super.dispose();
  }
}
