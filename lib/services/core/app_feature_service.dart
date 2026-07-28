import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'safe_change_notifier.dart';

enum AppFeatureBootstrapState {
  notStarted,
  loading,
  readyFromCache,
  readyFromServer,
  missingConfig,
  errorFallback,
}

class AppFeatureSubFeature {
  final String key;
  final String label;
  final String description;

  const AppFeatureSubFeature({
    required this.key,
    required this.label,
    required this.description,
  });
}

class AppFeatureModule {
  final String key;
  final String label;
  final String description;
  final List<AppFeatureSubFeature> subFeatures;

  const AppFeatureModule({
    required this.key,
    required this.label,
    required this.description,
    required this.subFeatures,
  });
}

class AppFeatureChange {
  final String module;
  final String? subFeature;
  final bool oldValue;
  final bool newValue;

  const AppFeatureChange({
    required this.module,
    required this.subFeature,
    required this.oldValue,
    required this.newValue,
  });
}

class AppFeatureDiagnosticLog {
  final DateTime timestamp;
  final String level;
  final String message;
  final String details;

  const AppFeatureDiagnosticLog({
    required this.timestamp,
    required this.level,
    required this.message,
    this.details = '',
  });
}

class AppFeatureService extends ChangeNotifier {
  AppFeatureService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance {
    _authSubscription = _auth.authStateChanges().listen((user) {
      if (_disposed) return;
      if (user == null) {
        unawaited(stopListening(resetResolvedState: true));
        return;
      }
      if (_subscription != null) {
        unawaited(restartListening());
      }
    });
  }

  static const int schemaVersion = 1;
  static const String configCollection = 'config';
  static const String configDocument = 'app_features';
  static const String auditCollection = 'app_feature_audit';
  static const String devAdminUid = 'Tp3cxXYKamM6RK3N3xuWtOLdN5L2';
  static const String _cacheKey = 'qore_app_feature_cache_v1';

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _subscription;
  StreamSubscription<User?>? _authSubscription;
  Timer? _bootstrapTimer;

  Map<String, dynamic> _features = _deepCopy(defaultFeatureMap);
  Map<String, dynamic> _lastRaw = <String, dynamic>{};
  AppFeatureBootstrapState _bootstrapState =
      AppFeatureBootstrapState.notStarted;
  bool _hasResolvedFeatureState = false;
  bool _hasCachedFeatureConfig = false;
  bool _serverResolved = false;
  bool _isListening = false;
  bool _isOffline = false;
  bool _isSaving = false;
  bool _disposed = false;
  Future<void>? _cacheRestoreFuture;
  Object? _lastError;
  DateTime? _lastUpdatedAt;
  String _lastUpdatedBy = '';
  String _lastUpdatedByUid = '';
  String _activeTier = 'elite';
  String _lastAppliedPreset = '';
  String _customTierName = '';
  String _customTierDescription = '';
  String _customTierBase = '';
  Map<String, Map<String, dynamic>> _tierTemplates =
      <String, Map<String, dynamic>>{};
  DateTime? _tierTemplatesUpdatedAt;
  String _tierTemplatesUpdatedBy = '';
  String _tierTemplatesUpdatedByUid = '';
  int _tierTemplateRevision = 0;
  int _revision = 0;
  int? _cacheWrittenAtMs;
  String _lastNotifySignature = '';
  DateTime? _subscriptionEndDate;
  bool _cachedSubscriptionAgeExpired = false;
  final List<AppFeatureDiagnosticLog> _diagnosticLogs = [];
  final ValueNotifier<int> diagnosticRevision = ValueNotifier<int>(0);
  final SafeChangeNotifierDispatch _notifyDispatch =
      SafeChangeNotifierDispatch();

  String? _cachedPresetName;

  void _updateFeatures(Map<String, dynamic> newFeatures) {
    _features = newFeatures;
    _cachedPresetName = null;
  }

  bool get isLoaded => isReadyForUi;
  bool get isReadyForUi => _hasResolvedFeatureState;
  bool get isConfigUnavailable =>
      (_bootstrapState == AppFeatureBootstrapState.errorFallback ||
          _bootstrapState == AppFeatureBootstrapState.missingConfig) &&
      !_hasResolvedFeatureState;
  bool get isMissingConfig =>
      _bootstrapState == AppFeatureBootstrapState.missingConfig;
  bool get isRecoveryMode =>
      isMissingConfig &&
      _hasResolvedFeatureState &&
      _auth.currentUser?.uid == devAdminUid;
  bool get isUsingCachedFeatures =>
      _bootstrapState == AppFeatureBootstrapState.readyFromCache ||
      (_bootstrapState == AppFeatureBootstrapState.errorFallback &&
          _hasCachedFeatureConfig);
  bool get hasCachedFeatureConfig => _hasCachedFeatureConfig;
  AppFeatureBootstrapState get bootstrapState => _bootstrapState;
  int? get cacheWrittenAtMs => _cacheWrittenAtMs;
  bool get isListening => _isListening;
  bool get isOffline => _isOffline;
  bool get isSaving => _isSaving;
  Object? get lastError => _lastError;
  DateTime? get lastUpdatedAt => _lastUpdatedAt;
  String get lastUpdatedBy => _lastUpdatedBy;
  String get lastUpdatedByUid => _lastUpdatedByUid;
  String get activeTier {
    final metadataTier = _tierValue(
      _activeTier,
      fallback: '',
      allowCustom: true,
    );
    if (metadataTier.isNotEmpty) return metadataTier;
    _cachedPresetName ??= matchedPresetName(_features);
    if (_cachedPresetName != 'custom') return _cachedPresetName!;
    return _activeTier == 'custom' ? 'custom' : _cachedPresetName!;
  }

  String get lastAppliedPreset => _lastAppliedPreset;
  String get customTierName => _customTierName;
  String get customTierDescription => _customTierDescription;
  String get customTierBase => _customTierBase;
  Map<String, Map<String, dynamic>> get tierTemplates =>
      _deepCopyTierTemplates(_tierTemplates);
  DateTime? get tierTemplatesUpdatedAt => _tierTemplatesUpdatedAt;
  String get tierTemplatesUpdatedBy => _tierTemplatesUpdatedBy;
  String get tierTemplatesUpdatedByUid => _tierTemplatesUpdatedByUid;
  int get tierTemplateRevision => _tierTemplateRevision;
  String get displayTierName {
    if (activeTier != 'custom') return activeTier;
    return _customTierName.trim().isEmpty ? 'Custom' : _customTierName.trim();
  }

  DateTime? get subscriptionEndDate => _subscriptionEndDate;

  bool get isSubscriptionExpired {
    if (_subscriptionEndDate == null) return false;
    final now = DateTime.now();
    // Clock-tampering protection: if device clock is set before the last known server update or cache write time, lock subscription access
    if (_lastUpdatedAt != null && now.isBefore(_lastUpdatedAt!)) {
      return true;
    }
    if (_cacheWrittenAtMs != null &&
        now.millisecondsSinceEpoch < _cacheWrittenAtMs!) {
      return true;
    }

    if (_cachedSubscriptionAgeExpired) {
      final isOfflineOrTimedOut = _isOffline ||
          _bootstrapState == AppFeatureBootstrapState.errorFallback;
      if (isOfflineOrTimedOut) {
        return true; // Enforce expiration because we are offline/timed out and cache is too old
      }
      // If we are online and connecting, don't consider expired if the actual date is in the future
      if (!_serverResolved && _subscriptionEndDate!.isAfter(now)) {
        return false;
      }
    }

    return _subscriptionEndDate!.isBefore(now);
  }

  bool get isSubscriptionExpiringSoon {
    if (_subscriptionEndDate == null) return false;
    if (isSubscriptionExpired) return false;
    final remaining = _subscriptionEndDate!.difference(DateTime.now()).inDays;
    return remaining <= 7;
  }

  int? get subscriptionDaysRemaining {
    if (_subscriptionEndDate == null) return null;
    final remaining = _subscriptionEndDate!.difference(DateTime.now()).inDays;
    return remaining >= 0 ? remaining : 0;
  }

  int get revision => _revision;
  List<AppFeatureModule> get modules => featureModules;
  Map<String, dynamic> get allModules => _deepCopy(_features);
  Map<String, dynamic> get operationalModules =>
      _normalizeFeatureMapStrict(_lastRaw.isEmpty ? _features : _lastRaw);
  String get accessSignature {
    if (!isReadyForUi) return 'pending';
    return _buildAccessSignature(_features);
  }

  String moduleSignature(String module) {
    if (!isReadyForUi) return 'pending:$module';
    final moduleMap = _moduleMap(_features, module);
    final parts = <String>[
      module,
      _boolValue(moduleMap['enabled'], fallback: true) ? '1' : '0',
    ];
    for (final definition in featureModules) {
      if (definition.key != module) continue;
      for (final sub in definition.subFeatures) {
        parts.add(
          '${sub.key}:${_boolValue(moduleMap[sub.key], fallback: true) ? '1' : '0'}',
        );
      }
      break;
    }
    return parts.join('|');
  }

  String featureSignature(String module, [String? subFeature]) {
    if (!isReadyForUi) {
      return 'pending:$module:${subFeature ?? 'enabled'}';
    }
    final value = subFeature == null || subFeature.trim().isEmpty
        ? isEnabled(module)
        : isSubFeatureEnabled(module, subFeature);
    return '$module:${subFeature ?? 'enabled'}:${value ? '1' : '0'}';
  }

  String get matchedTier => activeTier;
  List<String> get tierWarnings => customConfigWarnings(_features);
  List<AppFeatureDiagnosticLog> get diagnosticLogs =>
      List.unmodifiable(_diagnosticLogs);

  DocumentReference<Map<String, dynamic>> get _configRef =>
      _db.collection(configCollection).doc(configDocument);

  void startListening() {
    if (_disposed) return;
    if (_subscription != null) return;
    if (_auth.currentUser == null) {
      _bootstrapTimer?.cancel();
      if (!_hasResolvedFeatureState) {
        _bootstrapState = AppFeatureBootstrapState.notStarted;
        _notifySafely();
      }
      _logDiagnostic('Feature listener waiting for authenticated staff scope');
      return;
    }
    _logDiagnostic('Feature listener starting');
    _serverResolved = false;
    if (!_hasResolvedFeatureState) {
      _bootstrapState = AppFeatureBootstrapState.loading;
      _startBootstrapTimeout();
      _notifySafely();
    }
    unawaited(_restoreCacheIfNeeded());
    _isListening = true;
    _subscription = _configRef.snapshots().listen(
      _handleSnapshot,
      onError: (error) {
        _subscription?.cancel();
        _subscription = null;
        _isListening = false;
        _lastError = error;
        _isOffline = _looksOffline(error);
        _bootstrapState = AppFeatureBootstrapState.errorFallback;
        _bootstrapTimer?.cancel();
        debugPrint('⚠️ [AppFeatureService] Listener error: $error');
        _logDiagnostic(
          'Feature listener error',
          level: 'warning',
          details: error.toString(),
        );
        _notifySafely();
      },
    );
  }

  Future<void> stopListening({bool resetResolvedState = false}) async {
    await _subscription?.cancel();
    _subscription = null;
    _isListening = false;
    _serverResolved = false;
    _bootstrapTimer?.cancel();
    if (resetResolvedState) {
      _hasResolvedFeatureState = false;
      _lastError = null;
      _isOffline = false;
      _bootstrapState = AppFeatureBootstrapState.notStarted;
      _cacheRestoreFuture = null;
      _cachedSubscriptionAgeExpired = false;
    } else if (!_hasResolvedFeatureState) {
      _bootstrapState = AppFeatureBootstrapState.notStarted;
    }
    _notifySafely();
  }

  Future<void> restartListening() async {
    if (_disposed) return;
    _logDiagnostic('Feature listener restarting');
    await _subscription?.cancel();
    _subscription = null;
    _isListening = false;
    _serverResolved = false;
    if (!_hasResolvedFeatureState) {
      _bootstrapState = AppFeatureBootstrapState.loading;
      _startBootstrapTimeout();
      _notifySafely();
    }
    startListening();
  }

  void _handleSnapshot(DocumentSnapshot<Map<String, dynamic>> snapshot) {
    if (_disposed) return;
    _serverResolved = true;
    _lastError = null;
    // A missing config document is a valid first-run state, not proof that the
    // browser is offline. Firestore Web can briefly report a cache snapshot for
    // a missing document; treating that as offline blocks the dev admin from
    // initializing the flags with the Elite preset.
    _isOffline = false;
    final data = snapshot.data();

    if (!snapshot.exists || data == null) {
      if (snapshot.metadata.isFromCache) {
        if (!_hasResolvedFeatureState) {
          _bootstrapState = AppFeatureBootstrapState.loading;
          _notifySafely();
        }
        return;
      }
      _lastRaw = <String, dynamic>{};
      _updateFeatures(_deepCopy(defaultFeatureMap));
      _lastUpdatedAt = null;
      _lastUpdatedBy = '';
      _lastUpdatedByUid = '';
      _activeTier = 'elite';
      _lastAppliedPreset = '';
      _customTierName = '';
      _customTierDescription = '';
      _customTierBase = '';
      _tierTemplates = <String, Map<String, dynamic>>{};
      _tierTemplatesUpdatedAt = null;
      _tierTemplatesUpdatedBy = '';
      _tierTemplatesUpdatedByUid = '';
      _tierTemplateRevision = 0;
      _revision = 0;
      _bootstrapState = AppFeatureBootstrapState.missingConfig;
      _hasResolvedFeatureState = _auth.currentUser?.uid == devAdminUid;
      _bootstrapTimer?.cancel();
      _logDiagnostic(
        _hasResolvedFeatureState
            ? 'Feature config is missing; dev recovery mode enabled'
            : 'Feature config is missing; operational UI blocked',
        level: _hasResolvedFeatureState ? 'warning' : 'error',
      );
      _notifySafely();
      return;
    }

    _lastRaw = _deepCopy(data);
    _updateFeatures(_normalizeFeatureMap(data));
    _lastUpdatedAt = _dateValue(data['updatedAt']);
    _lastUpdatedBy = (data['updatedBy'] ?? '').toString();
    _lastUpdatedByUid = (data['updatedByUid'] ?? '').toString();
    _activeTier = _tierValue(
      data['activeTier'],
      fallback: matchedPresetName(_features),
      allowCustom: true,
    );
    _lastAppliedPreset = _tierValue(
      data['lastAppliedPreset'],
      fallback: '',
      allowCustom: false,
    );
    _customTierName = (data['customTierName'] ?? '').toString();
    _customTierDescription = (data['customTierDescription'] ?? '').toString();
    _customTierBase = _tierValue(
      data['customTierBase'],
      fallback: '',
      allowCustom: false,
    );
    _tierTemplates = _parseTierTemplates(data['tierTemplates']);
    _tierTemplatesUpdatedAt = _dateValue(data['tierTemplatesUpdatedAt']);
    _tierTemplatesUpdatedBy = (data['tierTemplatesUpdatedBy'] ?? '').toString();
    _tierTemplatesUpdatedByUid =
        (data['tierTemplatesUpdatedByUid'] ?? '').toString();
    _tierTemplateRevision = _intValue(data['tierTemplateRevision']);
    _revision = _intValue(data['revision']);
    _subscriptionEndDate = _dateValue(data['subscriptionEndDate']);
    if (!snapshot.metadata.isFromCache) {
      _cachedSubscriptionAgeExpired = false;
    }
    _bootstrapState = snapshot.metadata.isFromCache
        ? AppFeatureBootstrapState.readyFromCache
        : AppFeatureBootstrapState.readyFromServer;
    _hasResolvedFeatureState = true;
    _bootstrapTimer?.cancel();
    if (!snapshot.metadata.isFromCache) {
      unawaited(_persistCache());
    }
    _logDiagnostic(
      snapshot.metadata.isFromCache
          ? 'Feature config restored from Firestore cache'
          : 'Feature config ready from server',
      details: 'revision=$_revision tier=$activeTier',
    );
    _notifySafely();
  }

  bool isEnabled(String module) {
    if (!isReadyForUi) return false;
    final moduleData = _features[module];
    if (moduleData is! Map) return true;
    return _boolValue(moduleData['enabled'], fallback: true);
  }

  bool isEnabledStrict(String module) {
    if (!isReadyForUi) return false;
    final normalized = operationalModules;
    final moduleData = normalized[module];
    if (moduleData is! Map) return false;
    return moduleData['enabled'] == true;
  }

  bool isSubFeatureEnabled(String module, String subFeature) {
    if (!isReadyForUi) return false;
    if (!isEnabled(module)) return false;
    final moduleData = _features[module];
    if (moduleData is! Map) return true;
    return _boolValue(moduleData[subFeature], fallback: true);
  }

  bool isSubFeatureEnabledStrict(String module, String subFeature) {
    if (!isReadyForUi) return false;
    if (!isEnabledStrict(module)) return false;
    final normalized = operationalModules;
    final moduleData = normalized[module];
    if (moduleData is! Map) return false;
    return moduleData[subFeature] == true;
  }

  bool isFeatureAllowed(String module, [String? subFeature]) {
    if (subFeature == null || subFeature.trim().isEmpty) {
      return isEnabled(module);
    }
    return isSubFeatureEnabled(module, subFeature);
  }

  bool isFeatureAllowedStrict(String module, [String? subFeature]) {
    if (subFeature == null || subFeature.trim().isEmpty) {
      return isEnabledStrict(module);
    }
    return isSubFeatureEnabledStrict(module, subFeature);
  }

  Future<bool> waitUntilReadyForUi({
    Duration timeout = const Duration(seconds: 8),
  }) {
    if (isReadyForUi || isConfigUnavailable) {
      return Future.value(isReadyForUi);
    }
    final completer = Completer<bool>();
    late VoidCallback listener;
    listener = () {
      if (!isReadyForUi && !isConfigUnavailable) return;
      removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(isReadyForUi);
      }
    };
    addListener(listener);
    return completer.future.timeout(timeout, onTimeout: () {
      removeListener(listener);
      return isReadyForUi;
    });
  }

  Future<void> updateFeature({
    required String module,
    String? subFeature,
    required bool enabled,
  }) async {
    final cleanModule = module.trim();
    final cleanSubFeature = subFeature?.trim();
    if (cleanModule.isEmpty) {
      throw Exception('Feature module is required.');
    }
    await _assertDevAdminWrite();
    _assertKnownFeature(cleanModule, cleanSubFeature);
    if (_isOffline) {
      _logDiagnostic(
        'Blocked feature update while offline',
        level: 'warning',
        details: cleanModule,
      );
      throw Exception('Feature changes require internet connection.');
    }
    await _runFeatureTransaction(
      action: 'toggle',
      presetName: null,
      expectedRevision: _revision,
      mutate: (current) {
        final moduleMap = _moduleMap(current, cleanModule);
        final field = cleanSubFeature == null || cleanSubFeature.isEmpty
            ? 'enabled'
            : cleanSubFeature;
        final oldValue = _boolValue(moduleMap[field], fallback: true);
        moduleMap[field] = enabled;
        current[cleanModule] = moduleMap;
        if (oldValue != enabled) {
          _markCustomTier(current);
        }
        return [
          AppFeatureChange(
            module: cleanModule,
            subFeature: field == 'enabled' ? null : field,
            oldValue: oldValue,
            newValue: enabled,
          ),
        ];
      },
    );
  }

  Future<void> applyPreset(String presetName) async {
    final normalized = presetName.trim().toLowerCase();
    if (!presets.containsKey(normalized)) {
      throw Exception('Unknown feature preset "$presetName".');
    }
    final preset = effectivePreset(normalized);
    final presetErrors = validatePresetMap(preset);
    if (presetErrors.isNotEmpty) {
      throw Exception(
        'Feature preset "$presetName" is invalid: ${presetErrors.join(', ')}',
      );
    }
    await _assertDevAdminWrite();
    if (_isOffline) {
      _logDiagnostic(
        'Blocked preset apply while offline',
        level: 'warning',
        details: normalized,
      );
      throw Exception('Feature changes require internet connection.');
    }
    await _runFeatureTransaction(
      action: 'preset_apply',
      presetName: normalized,
      expectedRevision: _revision,
      mutate: (current) {
        final before = _normalizeFeatureMap(current);
        _mergeKnownFeatures(current, preset);
        current['activeTier'] = normalized;
        current['lastAppliedPreset'] = normalized;
        current['customTierBase'] = normalized;
        final after = _normalizeFeatureMap(current);
        return diffFeatureMaps(before, after);
      },
    );
  }

  Future<void> saveCustomTier({
    required String name,
    String description = '',
  }) async {
    final cleanName = name.trim();
    final cleanDescription = description.trim();
    if (cleanName.isEmpty) {
      throw Exception('Custom tier name is required.');
    }
    if (cleanName.length > 60) {
      throw Exception('Custom tier name must be 60 characters or less.');
    }
    if (cleanDescription.length > 240) {
      throw Exception(
          'Custom tier description must be 240 characters or less.');
    }
    await _assertDevAdminWrite();
    if (_isOffline) {
      _logDiagnostic(
        'Blocked custom tier save while offline',
        level: 'warning',
        details: cleanName,
      );
      throw Exception('Feature changes require internet connection.');
    }
    await _runFeatureTransaction(
      action: _customTierName.trim().isEmpty
          ? 'custom_tier_save'
          : 'custom_tier_rename',
      presetName: null,
      expectedRevision: _revision,
      mutate: (current) {
        current['activeTier'] = 'custom';
        current['customTierName'] = cleanName;
        current['customTierDescription'] = cleanDescription;
        current['customTierBase'] = _baseTierForCustom(current);
        return const <AppFeatureChange>[];
      },
    );
  }

  Future<void> updateSubscriptionEndDate(DateTime? newDate) async {
    await _assertDevAdminWrite();
    if (_isOffline) {
      _logDiagnostic(
        'Blocked subscription end date update while offline',
        level: 'warning',
      );
      throw Exception('Feature changes require internet connection.');
    }
    await _runFeatureTransaction(
      action: 'update_subscription_date',
      presetName: null,
      expectedRevision: _revision,
      mutate: (current) {
        if (newDate == null) {
          current.remove('subscriptionEndDate');
        } else {
          current['subscriptionEndDate'] = Timestamp.fromDate(newDate);
        }
        return const <AppFeatureChange>[];
      },
    );
  }

  List<AppFeatureChange> previewPreset(String presetName) {
    final normalized = presetName.trim().toLowerCase();
    if (!presets.containsKey(normalized)) return const [];
    final preset = effectivePreset(normalized);
    final current = _deepCopy(_lastRaw.isEmpty ? _features : _lastRaw);
    final before = _normalizeFeatureMap(current);
    _mergeKnownFeatures(current, preset);
    final after = _normalizeFeatureMap(current);
    return diffFeatureMaps(before, after);
  }

  Future<void> initializeDefaults() => applyPreset('elite');

  Map<String, dynamic> effectivePreset(String presetName) {
    final normalized = presetName.trim().toLowerCase();
    if (!presets.containsKey(normalized)) {
      throw Exception('Unknown feature preset "$presetName".');
    }
    final custom = _tierTemplates[normalized];
    if (custom != null && validatePresetMap(custom).isEmpty) {
      return _deepCopy(custom);
    }
    if (custom != null) {
      _logDiagnostic(
        'Saved tier template is invalid; using factory preset',
        level: 'warning',
        details: normalized,
      );
    }
    return factoryPreset(normalized);
  }

  bool isTierTemplateCustomized(String presetName) {
    final normalized = presetName.trim().toLowerCase();
    if (!presets.containsKey(normalized)) return false;
    final custom = _tierTemplates[normalized];
    if (custom == null) return false;
    return diffFeatureMaps(custom, factoryPreset(normalized)).isNotEmpty;
  }

  Future<void> saveTierTemplate({
    required String presetName,
    required Map<String, dynamic> template,
  }) async {
    final normalized = presetName.trim().toLowerCase();
    if (!presets.containsKey(normalized)) {
      throw Exception('Unknown feature preset "$presetName".');
    }
    final cleanTemplate = _featureOnlyMap(_normalizeRawForWrite(template));
    final errors = validatePresetMap(cleanTemplate);
    if (errors.isNotEmpty) {
      throw Exception('Tier template is invalid: ${errors.join(', ')}');
    }
    await _assertDevAdminWrite();
    if (_isOffline) {
      _logDiagnostic(
        'Blocked tier template save while offline',
        level: 'warning',
        details: normalized,
      );
      throw Exception('Feature changes require internet connection.');
    }
    await _runFeatureTransaction(
      action: 'tier_template_save',
      presetName: normalized,
      expectedRevision: _revision,
      mutate: (current) {
        final before = _normalizeFeatureMap(current);
        final existingTemplate = _effectivePresetFromRaw(current, normalized);
        final templateChanged =
            diffFeatureMaps(existingTemplate, cleanTemplate).isNotEmpty ||
                !_hasSavedTierTemplate(current, normalized);
        final isActive = _tierValue(
              current['activeTier'],
              fallback: matchedPresetName(current),
              allowCustom: true,
            ) ==
            normalized;

        if (!templateChanged && !isActive) {
          return const <AppFeatureChange>[];
        }

        if (templateChanged) {
          final templates = _tierTemplatesForWrite(current);
          templates[normalized] = _deepCopy(cleanTemplate);
          current['tierTemplates'] = templates;
          current['tierTemplateRevision'] =
              _intValue(current['tierTemplateRevision']) + 1;
        }

        if (isActive) {
          _mergeKnownFeatures(current, cleanTemplate);
          current['activeTier'] = normalized;
          current['lastAppliedPreset'] = normalized;
          current['customTierBase'] = normalized;
        }

        final after = _normalizeFeatureMap(current);
        return diffFeatureMaps(before, after);
      },
    );
  }

  Future<void> resetTierTemplate(String presetName) async {
    final normalized = presetName.trim().toLowerCase();
    if (!presets.containsKey(normalized)) {
      throw Exception('Unknown feature preset "$presetName".');
    }
    final factory = factoryPreset(normalized);
    await _assertDevAdminWrite();
    if (_isOffline) {
      _logDiagnostic(
        'Blocked tier template reset while offline',
        level: 'warning',
        details: normalized,
      );
      throw Exception('Feature changes require internet connection.');
    }
    await _runFeatureTransaction(
      action: 'tier_template_reset',
      presetName: normalized,
      expectedRevision: _revision,
      mutate: (current) {
        final before = _normalizeFeatureMap(current);
        final hasSavedTemplate = _hasSavedTierTemplate(current, normalized);
        final isActive = _tierValue(
              current['activeTier'],
              fallback: matchedPresetName(current),
              allowCustom: true,
            ) ==
            normalized;

        if (!hasSavedTemplate && !isActive) {
          return const <AppFeatureChange>[];
        }

        if (hasSavedTemplate) {
          final templates = _tierTemplatesForWrite(current);
          templates.remove(normalized);
          current['tierTemplates'] = templates;
          current['tierTemplateRevision'] =
              _intValue(current['tierTemplateRevision']) + 1;
        }

        if (isActive) {
          _mergeKnownFeatures(current, factory);
          current['activeTier'] = normalized;
          current['lastAppliedPreset'] = normalized;
          current['customTierBase'] = normalized;
        }

        final after = _normalizeFeatureMap(current);
        return diffFeatureMaps(before, after);
      },
    );
  }

  Future<void> _restoreCacheIfNeeded() {
    _cacheRestoreFuture ??= _restoreCache();
    return _cacheRestoreFuture!;
  }

  Future<void> _restoreCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString(_cacheKey);
      if (cached == null || cached.trim().isEmpty) return;
      final decoded = jsonDecode(cached);
      if (decoded is! Map) return;
      final payload = Map<String, dynamic>.from(decoded);
      final featuresRaw = payload['features'];
      if (featuresRaw is! Map) return;
      if (_disposed || _serverResolved) return;

      _updateFeatures(
          _normalizeFeatureMap(Map<String, dynamic>.from(featuresRaw)));
      _lastRaw = _deepCopy(_features);
      _revision = _intValue(payload['revision']);
      _lastUpdatedAt = _dateValue(payload['updatedAtMs']);
      _lastUpdatedBy = (payload['updatedBy'] ?? '').toString();
      _lastUpdatedByUid = (payload['updatedByUid'] ?? '').toString();
      _activeTier = _tierValue(
        payload['activeTier'],
        fallback: matchedPresetName(_features),
        allowCustom: true,
      );
      _lastAppliedPreset = _tierValue(
        payload['lastAppliedPreset'],
        fallback: '',
        allowCustom: false,
      );
      _customTierName = (payload['customTierName'] ?? '').toString();
      _customTierDescription =
          (payload['customTierDescription'] ?? '').toString();
      _customTierBase = _tierValue(
        payload['customTierBase'],
        fallback: '',
        allowCustom: false,
      );
      _tierTemplates = _parseTierTemplates(payload['tierTemplates']);
      _tierTemplatesUpdatedAt = _dateValue(payload['tierTemplatesUpdatedAtMs']);
      _tierTemplatesUpdatedBy =
          (payload['tierTemplatesUpdatedBy'] ?? '').toString();
      _tierTemplatesUpdatedByUid =
          (payload['tierTemplatesUpdatedByUid'] ?? '').toString();
      _tierTemplateRevision = _intValue(payload['tierTemplateRevision']);

      final cachedAt = _intValue(payload['cachedAtMs']);
      final subscriptionEnd = _dateValue(payload['subscriptionEndDateMs']);
      if (cachedAt > 0 && subscriptionEnd != null) {
        final age = DateTime.now().millisecondsSinceEpoch - cachedAt;
        if (age > 24 * 60 * 60 * 1000) {
          _subscriptionEndDate = subscriptionEnd;
          _cachedSubscriptionAgeExpired = true;
          _logDiagnostic(
            'Cached subscription state expired (>24h age check)',
            level: 'warning',
          );
        } else {
          _subscriptionEndDate = subscriptionEnd;
          _cachedSubscriptionAgeExpired = false;
        }
      } else {
        _subscriptionEndDate = subscriptionEnd;
        _cachedSubscriptionAgeExpired = false;
      }
      _cacheWrittenAtMs = cachedAt;
      _hasCachedFeatureConfig = true;
      _hasResolvedFeatureState = true;
      _bootstrapState = _lastError == null
          ? AppFeatureBootstrapState.readyFromCache
          : AppFeatureBootstrapState.errorFallback;
      _bootstrapTimer?.cancel();
      _logDiagnostic(
        'Feature config restored from local cache',
        details: 'revision=$_revision tier=$activeTier',
      );
      _notifySafely();
    } catch (error) {
      debugPrint('⚠️ [AppFeatureService] Cache restore failed: $error');
      _logDiagnostic(
        'Feature cache restore failed',
        level: 'warning',
        details: error.toString(),
      );
    }
  }

  Future<void> _persistCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedAtMs = DateTime.now().millisecondsSinceEpoch;
      await prefs.setString(
        _cacheKey,
        jsonEncode({
          'schemaVersion': schemaVersion,
          'revision': _revision,
          'updatedAtMs': _lastUpdatedAt?.millisecondsSinceEpoch,
          'updatedBy': _lastUpdatedBy,
          'updatedByUid': _lastUpdatedByUid,
          'activeTier': _activeTier,
          'lastAppliedPreset': _lastAppliedPreset,
          'customTierName': _customTierName,
          'customTierDescription': _customTierDescription,
          'customTierBase': _customTierBase,
          'tierTemplates': _tierTemplates,
          'tierTemplatesUpdatedAtMs':
              _tierTemplatesUpdatedAt?.millisecondsSinceEpoch,
          'tierTemplatesUpdatedBy': _tierTemplatesUpdatedBy,
          'tierTemplatesUpdatedByUid': _tierTemplatesUpdatedByUid,
          'tierTemplateRevision': _tierTemplateRevision,
          'cachedAtMs': cachedAtMs,
          'features': _features,
          'subscriptionEndDateMs': _subscriptionEndDate?.millisecondsSinceEpoch,
        }),
      );
      _cacheWrittenAtMs = cachedAtMs;
      _hasCachedFeatureConfig = true;
    } catch (error) {
      debugPrint('⚠️ [AppFeatureService] Cache persist failed: $error');
      _logDiagnostic(
        'Feature cache persist failed',
        level: 'warning',
        details: error.toString(),
      );
    }
  }

  void _startBootstrapTimeout() {
    _bootstrapTimer?.cancel();
    _bootstrapTimer = Timer(const Duration(seconds: 8), () {
      if (_disposed || _hasResolvedFeatureState) return;
      _lastError ??= TimeoutException(
        'Workspace feature configuration did not load in time.',
      );
      _isOffline = true;
      _bootstrapState = AppFeatureBootstrapState.errorFallback;

      if (!_hasCachedFeatureConfig) {
        _logDiagnostic(
          'No feature cache available; operational UI remains blocked',
          level: 'warning',
        );
      } else {
        _logDiagnostic(
          'Feature bootstrap timed out (using cached config)',
          level: 'warning',
        );
      }

      _notifySafely();

      // Schedule a reconnection attempt after 15 seconds
      if (!_disposed) {
        Timer(const Duration(seconds: 15), () {
          if (_disposed || _serverResolved) return;
          _logDiagnostic('Attempting reconnection after bootstrap timeout');
          restartListening();
        });
      }
    });
  }

  Future<void> _runFeatureTransaction({
    required String action,
    required String? presetName,
    required int expectedRevision,
    required List<AppFeatureChange> Function(Map<String, dynamic> current)
        mutate,
  }) async {
    _isSaving = true;
    _notifyControlListeners();
    try {
      await _db.runTransaction<void>((transaction) async {
        final snap = await transaction.get(_configRef);
        final raw =
            snap.data() == null ? <String, dynamic>{} : _deepCopy(snap.data()!);
        final current = _normalizeRawForWrite(raw);
        final metadataBefore = _metadataSnapshot(current);
        final revisionBefore = _intValue(current['revision']);
        if (revisionBefore != expectedRevision) {
          throw Exception(
            'Feature settings changed in another tab or device. Review the latest config and try again.',
          );
        }
        final changes = mutate(current)
            .where((change) => change.oldValue != change.newValue)
            .toList();
        final metadataAfter = _metadataSnapshot(current);
        final metadataChanged = !_mapsEqual(metadataBefore, metadataAfter);
        if (changes.isEmpty && !metadataChanged) {
          _logDiagnostic(
            'Skipped no-op feature write',
            details: action,
          );
          return;
        }
        final revisionAfter = revisionBefore + 1;
        final user = _auth.currentUser;
        final userEmail = user?.email ?? '';
        final userUid = user?.uid ?? '';
        current['schemaVersion'] = schemaVersion;
        current['revision'] = revisionAfter;
        current['updatedAt'] = FieldValue.serverTimestamp();
        current['updatedBy'] = userEmail;
        current['updatedByUid'] = userUid;
        if (action.startsWith('tier_template_')) {
          current['tierTemplatesUpdatedAt'] = FieldValue.serverTimestamp();
          current['tierTemplatesUpdatedBy'] = userEmail;
          current['tierTemplatesUpdatedByUid'] = userUid;
        }

        transaction.set(_configRef, current, SetOptions(merge: true));
        final auditRef = _db.collection(auditCollection).doc();
        transaction.set(
          auditRef,
          _buildAuditPayload(
            changedAt: FieldValue.serverTimestamp(),
            changedBy: userEmail,
            changedByUid: userUid,
            action: action,
            presetName: presetName,
            revisionBefore: revisionBefore,
            revisionAfter: revisionAfter,
            changes: changes,
            metadataBefore: metadataBefore,
            metadataAfter: metadataAfter,
          ),
        );
        _logDiagnostic(
          'Feature write committed',
          details:
              'action=$action revision=$revisionAfter changes=${changes.length}',
        );
      });
    } catch (error) {
      _logDiagnostic(
        'Feature write failed',
        level: 'error',
        details: error.toString(),
      );
      rethrow;
    } finally {
      _isSaving = false;
      _notifyControlListeners();
    }
  }

  Future<void> _assertDevAdminWrite() async {
    final user = _auth.currentUser;
    if (user == null) {
      throw Exception('Only the developer administrator can change features.');
    }
    try {
      final idTokenResult = await user.getIdTokenResult();
      final role = idTokenResult.claims?['role']?.toString().toLowerCase().trim();
      if (role == 'dev_admin' || role == 'devadmin' || role == 'super_admin') {
        return;
      }
      
      // Fallback to checking Firestore staff collection if custom claims aren't set
      final emailOrUid = user.email ?? user.uid;
      final staffDoc = await _db.collection('staff').doc(emailOrUid).get();
      if (staffDoc.exists) {
        final staffRole = staffDoc.data()?['role']?.toString().toLowerCase().trim();
        if (staffRole == 'dev_admin' || staffRole == 'devadmin' || staffRole == 'super_admin') {
          return;
        }
      }
    } catch (e) {
      _logDiagnostic('Role check fallback failed', level: 'warning', details: e.toString());
    }
    if (user.uid != devAdminUid) {
      _logDiagnostic(
        'Feature write denied',
        level: 'warning',
        details: 'uid=${user.uid}',
      );
      throw Exception('Only the developer administrator can change features.');
    }
  }

  void _assertKnownFeature(String module, String? subFeature) {
    AppFeatureModule? definition;
    for (final item in featureModules) {
      if (item.key == module) {
        definition = item;
        break;
      }
    }
    if (definition == null) {
      throw Exception('Unknown feature module "$module".');
    }
    final cleanSubFeature = subFeature?.trim();
    if (cleanSubFeature == null || cleanSubFeature.isEmpty) return;
    final known = definition.subFeatures.any(
      (item) => item.key == cleanSubFeature,
    );
    if (!known) {
      throw Exception('Unknown feature "$module.$cleanSubFeature".');
    }
  }

  void recordDiagnostic(
    String message, {
    String level = 'info',
    String details = '',
  }) {
    _logDiagnostic(message, level: level, details: details);
  }

  static List<AppFeatureChange> diffFeatureMaps(
    Map<String, dynamic> before,
    Map<String, dynamic> after,
  ) {
    final changes = <AppFeatureChange>[];
    for (final module in featureModules) {
      final beforeModule = _moduleMap(before, module.key);
      final afterModule = _moduleMap(after, module.key);
      final oldMaster = _boolValue(beforeModule['enabled'], fallback: true);
      final newMaster = _boolValue(afterModule['enabled'], fallback: true);
      if (oldMaster != newMaster) {
        changes.add(AppFeatureChange(
          module: module.key,
          subFeature: null,
          oldValue: oldMaster,
          newValue: newMaster,
        ));
      }
      for (final sub in module.subFeatures) {
        final oldValue = _boolValue(beforeModule[sub.key], fallback: true);
        final newValue = _boolValue(afterModule[sub.key], fallback: true);
        if (oldValue != newValue) {
          changes.add(AppFeatureChange(
            module: module.key,
            subFeature: sub.key,
            oldValue: oldValue,
            newValue: newValue,
          ));
        }
      }
    }
    return changes;
  }

  static String matchedPresetName(Map<String, dynamic> raw) {
    final current = _normalizeFeatureMap(raw);
    for (final entry in presets.entries) {
      if (diffFeatureMaps(current, entry.value).isEmpty) {
        return entry.key;
      }
    }
    return 'custom';
  }

  static Map<String, dynamic> factoryPreset(String presetName) {
    final normalized = presetName.trim().toLowerCase();
    final preset = presets[normalized];
    if (preset == null) {
      throw Exception('Unknown feature preset "$presetName".');
    }
    return _deepCopy(preset);
  }

  static Map<String, dynamic> effectivePresetForTesting(
    Map<String, dynamic> raw,
    String presetName,
  ) =>
      _effectivePresetFromRaw(raw, presetName.trim().toLowerCase());

  static Map<String, dynamic> simulateToggleForTesting(
    Map<String, dynamic> raw, {
    required String module,
    String? subFeature,
    required bool enabled,
  }) {
    if (!isKnownModule(module)) {
      throw Exception('Unknown feature module "$module".');
    }
    if (subFeature != null &&
        subFeature.isNotEmpty &&
        !isKnownSubFeature(module, subFeature)) {
      throw Exception('Unknown feature "$module.$subFeature".');
    }
    final current = _normalizeRawForWrite(raw);
    final moduleMap = _moduleMap(current, module);
    moduleMap[subFeature == null || subFeature.isEmpty
        ? 'enabled'
        : subFeature] = enabled;
    current[module] = moduleMap;
    _markCustomTier(current);
    return current;
  }

  static Map<String, dynamic> simulatePresetForTesting(
    Map<String, dynamic> raw,
    String presetName,
  ) {
    final current = _normalizeRawForWrite(raw);
    final normalized = presetName.trim().toLowerCase();
    final preset = _effectivePresetFromRaw(current, normalized);
    _mergeKnownFeatures(current, preset);
    current['activeTier'] = normalized;
    current['lastAppliedPreset'] = normalized;
    current['customTierBase'] = normalized;
    return current;
  }

  static Map<String, dynamic> buildAuditPayloadForTesting({
    required String action,
    required String? presetName,
    required int revisionBefore,
    required int revisionAfter,
    required List<AppFeatureChange> changes,
    required Map<String, dynamic> metadataBefore,
    required Map<String, dynamic> metadataAfter,
  }) {
    return _buildAuditPayload(
      changedAt: 'serverTimestamp',
      changedBy: 'dev@example.com',
      changedByUid: devAdminUid,
      action: action,
      presetName: presetName,
      revisionBefore: revisionBefore,
      revisionAfter: revisionAfter,
      changes: changes,
      metadataBefore: metadataBefore,
      metadataAfter: metadataAfter,
    );
  }

  static List<String> validatePresetMap(Map<String, dynamic> raw) {
    final errors = <String>[];
    for (final module in featureModules) {
      final moduleRaw = raw[module.key];
      if (moduleRaw is! Map) {
        errors.add('${module.key} is missing');
        continue;
      }
      if (moduleRaw['enabled'] is! bool) {
        errors.add('${module.key}.enabled must be boolean');
      }
      final masterEnabled = _boolValue(moduleRaw['enabled'], fallback: true);
      for (final sub in module.subFeatures) {
        if (moduleRaw[sub.key] is! bool) {
          errors.add('${module.key}.${sub.key} must be boolean');
          continue;
        }
        if (!masterEnabled && moduleRaw[sub.key] == true) {
          errors.add('${module.key}.${sub.key} cannot be on in a preset when '
              '${module.key}.enabled is off');
        }
      }
    }
    return errors;
  }

  static List<String> customConfigWarnings(Map<String, dynamic> raw) {
    final normalized = _normalizeFeatureMap(raw);
    if (matchedPresetName(normalized) != 'custom') return const [];
    final warnings = <String>[];

    for (final module in featureModules) {
      final moduleMap = _moduleMap(normalized, module.key);
      final masterEnabled = _boolValue(moduleMap['enabled'], fallback: true);
      if (!masterEnabled) {
        final preservedOn = module.subFeatures
            .where((sub) => _boolValue(moduleMap[sub.key], fallback: true))
            .map((sub) => sub.label)
            .toList();
        if (preservedOn.isNotEmpty) {
          warnings.add(
            '${module.label} master is off; preserved sub-feature values will reactivate only when the master toggle is turned back on.',
          );
        }
      }
    }

    final pos = _moduleMap(normalized, 'pos');
    final posEnabled = _boolValue(pos['enabled'], fallback: true);
    if (posEnabled &&
        !_boolValue(pos['floor_management'], fallback: true) &&
        _boolValue(pos['table_reservations'], fallback: true)) {
      warnings.add(
        'Table Reservations is on while Floor Management is off; reservations will remain available only as a standalone POS mode.',
      );
    }
    if (posEnabled &&
        !_boolValue(pos['delivery_orders'], fallback: true) &&
        _boolValue(pos['qr_ordering'], fallback: true)) {
      warnings.add(
        'QR Ordering is on while Delivery Orders is off; QR dine-in requests remain available, but the POS delivery board stays hidden.',
      );
    }

    return warnings;
  }

  static bool isKnownModule(String module) =>
      featureModules.any((item) => item.key == module);

  static bool isKnownSubFeature(String module, String subFeature) {
    for (final item in featureModules) {
      if (item.key != module) continue;
      return item.subFeatures.any((sub) => sub.key == subFeature);
    }
    return false;
  }

  static Map<String, dynamic> metadataSnapshotForTesting(
    Map<String, dynamic> raw,
  ) =>
      _metadataSnapshot(raw);

  static Map<String, dynamic> _normalizeRawForWrite(Map<String, dynamic> raw) {
    final current = _deepCopy(raw);
    for (final module in featureModules) {
      final moduleMap = _moduleMap(current, module.key);
      moduleMap['enabled'] = _boolValue(moduleMap['enabled'], fallback: true);
      for (final sub in module.subFeatures) {
        moduleMap[sub.key] = _boolValue(
          moduleMap[sub.key],
          fallback: _defaultSubFeatureValueFor(raw, module.key, sub.key),
        );
      }
      current[module.key] = moduleMap;
    }
    return current;
  }

  static void _markCustomTier(Map<String, dynamic> current) {
    current['activeTier'] = 'custom';
    current['customTierBase'] = _baseTierForCustom(current);
    current['customTierName'] =
        (current['customTierName'] ?? 'Custom Tier').toString().trim().isEmpty
            ? 'Custom Tier'
            : current['customTierName'];
  }

  static String _baseTierForCustom(Map<String, dynamic> current) {
    final active = _tierValue(
      current['activeTier'],
      fallback: '',
      allowCustom: false,
    );
    if (active.isNotEmpty) return active;
    final existingBase = _tierValue(
      current['customTierBase'],
      fallback: '',
      allowCustom: false,
    );
    if (existingBase.isNotEmpty) return existingBase;
    final lastApplied = _tierValue(
      current['lastAppliedPreset'],
      fallback: '',
      allowCustom: false,
    );
    if (lastApplied.isNotEmpty) return lastApplied;
    final matched = matchedPresetName(current);
    return matched == 'custom' ? 'elite' : matched;
  }

  static Map<String, dynamic> _metadataSnapshot(Map<String, dynamic> raw) {
    return {
      'activeTier': _tierValue(
        raw['activeTier'],
        fallback: matchedPresetName(raw),
        allowCustom: true,
      ),
      'lastAppliedPreset': _tierValue(
        raw['lastAppliedPreset'],
        fallback: '',
        allowCustom: false,
      ),
      'customTierName': (raw['customTierName'] ?? '').toString().trim(),
      'customTierDescription':
          (raw['customTierDescription'] ?? '').toString().trim(),
      'customTierBase': _tierValue(
        raw['customTierBase'],
        fallback: '',
        allowCustom: false,
      ),
      'tierTemplateRevision': _intValue(raw['tierTemplateRevision']),
      'subscriptionEndDate': raw['subscriptionEndDate'],
    };
  }

  static bool _mapsEqual(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final valA = entry.value;
      final valB = b[entry.key];
      if (valA is Map && valB is Map) {
        if (!_mapsEqual(
          Map<String, dynamic>.from(valA),
          Map<String, dynamic>.from(valB),
        )) {
          return false;
        }
      } else if (valA is List && valB is List) {
        if (!_listsEqual(valA, valB)) return false;
      } else if (valA is Timestamp && valB is Timestamp) {
        if (valA.microsecondsSinceEpoch != valB.microsecondsSinceEpoch) {
          return false;
        }
      } else if (valA is DateTime && valB is DateTime) {
        if (valA.millisecondsSinceEpoch != valB.millisecondsSinceEpoch) {
          return false;
        }
      } else {
        if (valA != valB) return false;
      }
    }
    return true;
  }

  static bool _listsEqual(List a, List b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      final valA = a[i];
      final valB = b[i];
      if (valA is Map && valB is Map) {
        if (!_mapsEqual(
          Map<String, dynamic>.from(valA),
          Map<String, dynamic>.from(valB),
        )) {
          return false;
        }
      } else if (valA is List && valB is List) {
        if (!_listsEqual(valA, valB)) return false;
      } else if (valA is Timestamp && valB is Timestamp) {
        if (valA.microsecondsSinceEpoch != valB.microsecondsSinceEpoch) {
          return false;
        }
      } else if (valA is DateTime && valB is DateTime) {
        if (valA.millisecondsSinceEpoch != valB.millisecondsSinceEpoch) {
          return false;
        }
      } else {
        if (valA != valB) return false;
      }
    }
    return true;
  }

  static Map<String, dynamic> _buildAuditPayload({
    required dynamic changedAt,
    required String changedBy,
    required String changedByUid,
    required String action,
    required String? presetName,
    required int revisionBefore,
    required int revisionAfter,
    required List<AppFeatureChange> changes,
    required Map<String, dynamic> metadataBefore,
    required Map<String, dynamic> metadataAfter,
  }) {
    final metadataChanges = <String, Map<String, dynamic>>{};
    metadataAfter.forEach((key, value) {
      final oldValue = metadataBefore[key];
      if (oldValue != value) {
        metadataChanges[key] = {
          'oldValue': oldValue,
          'newValue': value,
        };
      }
    });
    final changesSummary = changes
        .map((change) {
          final label = change.subFeature == null
              ? '${change.module}.enabled'
              : '${change.module}.${change.subFeature}';
          return '$label ${change.oldValue ? 'ON' : 'OFF'} -> ${change.newValue ? 'ON' : 'OFF'}';
        })
        .take(12)
        .join(', ');
    return {
      'changedAt': changedAt,
      'changedBy': changedBy,
      'changedByUid': changedByUid,
      'action': action,
      'module': changes.length == 1 ? changes.first.module : null,
      'subFeature': changes.length == 1 ? changes.first.subFeature : null,
      'oldValue': changes.length == 1 ? changes.first.oldValue : null,
      'newValue': changes.length == 1 ? changes.first.newValue : null,
      'presetName': presetName,
      'revisionBefore': revisionBefore,
      'revisionAfter': revisionAfter,
      'activeTierBefore': metadataBefore['activeTier'],
      'activeTierAfter': metadataAfter['activeTier'],
      'changedCount': changes.length,
      'metadataChangeCount': metadataChanges.length,
      'changesSummary': changesSummary.isEmpty
          ? 'Metadata updated'
          : changes.length > 12
              ? '$changesSummary, +${changes.length - 12} more'
              : changesSummary,
      'source': 'app_control',
      'clientVersion': schemaVersion,
      'metadataChanges': metadataChanges,
      'changes': changes
          .map((change) => {
                'module': change.module,
                'subFeature': change.subFeature,
                'oldValue': change.oldValue,
                'newValue': change.newValue,
              })
          .toList(),
    };
  }

  @visibleForTesting
  static Map<String, dynamic> normalizeRawForWriteForTesting(
    Map<String, dynamic> raw,
  ) =>
      _normalizeRawForWrite(raw);

  static Map<String, dynamic> _featureRootMap(Map<String, dynamic> raw) {
    final nested = raw['features'];
    if (nested is Map) return Map<String, dynamic>.from(nested);
    return raw;
  }

  static Map<String, dynamic> _featureOnlyMap(Map<String, dynamic> raw) {
    final normalized = _normalizeRawForWrite(raw);
    return {
      for (final module in featureModules)
        module.key: _deepCopy(
          Map<String, dynamic>.from(normalized[module.key] as Map),
        ),
    };
  }

  static Map<String, Map<String, dynamic>> _deepCopyTierTemplates(
    Map<String, Map<String, dynamic>> source,
  ) {
    return source.map(
      (key, value) => MapEntry(key, _deepCopy(value)),
    );
  }

  static Map<String, Map<String, dynamic>> _parseTierTemplates(dynamic raw) {
    if (raw is! Map) return <String, Map<String, dynamic>>{};
    final templates = <String, Map<String, dynamic>>{};
    raw.forEach((key, value) {
      final normalized = key.toString().trim().toLowerCase();
      if (!presets.containsKey(normalized) || value is! Map) return;
      final template = _featureOnlyMap(Map<String, dynamic>.from(value));
      if (validatePresetMap(template).isNotEmpty) return;
      templates[normalized] = template;
    });
    return templates;
  }

  static bool _hasSavedTierTemplate(
    Map<String, dynamic> raw,
    String presetName,
  ) {
    final templates = raw['tierTemplates'];
    if (templates is! Map) return false;
    final template = templates[presetName];
    if (template is! Map) return false;
    final normalized = _featureOnlyMap(Map<String, dynamic>.from(template));
    return validatePresetMap(normalized).isEmpty;
  }

  static Map<String, Map<String, dynamic>> _tierTemplatesForWrite(
    Map<String, dynamic> raw,
  ) {
    return _deepCopyTierTemplates(_parseTierTemplates(raw['tierTemplates']));
  }

  static Map<String, dynamic> _effectivePresetFromRaw(
    Map<String, dynamic> raw,
    String presetName,
  ) {
    final normalized = presetName.trim().toLowerCase();
    if (!presets.containsKey(normalized)) {
      throw Exception('Unknown feature preset "$presetName".');
    }
    final templates = _parseTierTemplates(raw['tierTemplates']);
    final custom = templates[normalized];
    if (custom != null) return _deepCopy(custom);
    return factoryPreset(normalized);
  }

  static Map<String, dynamic> _normalizeFeatureMap(Map<String, dynamic> raw) {
    final root = _featureRootMap(raw);
    final normalized = <String, dynamic>{};
    for (final module in featureModules) {
      final moduleMap = _moduleMap(root, module.key);
      normalized[module.key] = {
        'enabled': _boolValue(moduleMap['enabled'], fallback: true),
        for (final sub in module.subFeatures)
          sub.key: _boolValue(
            moduleMap[sub.key],
            fallback: _defaultSubFeatureValueFor(root, module.key, sub.key),
          ),
      };
    }
    return normalized;
  }

  static Map<String, dynamic> _normalizeFeatureMapStrict(
    Map<String, dynamic> raw,
  ) {
    final root = _featureRootMap(raw);
    final normalized = <String, dynamic>{};
    for (final module in featureModules) {
      final moduleMap = _moduleMap(root, module.key);
      normalized[module.key] = {
        'enabled': moduleMap['enabled'] == true,
        for (final sub in module.subFeatures)
          sub.key: moduleMap.containsKey(sub.key)
              ? moduleMap[sub.key] == true
              : _defaultSubFeatureValueFor(root, module.key, sub.key),
      };
    }
    return normalized;
  }

  static bool _defaultSubFeatureValueFor(
    Map<String, dynamic> raw,
    String module,
    String subFeature,
  ) {
    final featuresRoot = raw['features'] is Map
        ? Map<String, dynamic>.from(raw['features'] as Map)
        : raw;
    final moduleMap = _moduleMap(featuresRoot, module);
    if (module == 'finance' && subFeature == 'wallet') {
      if (!moduleMap.containsKey(subFeature)) {
        final tier = _tierValue(
          raw['activeTier'],
          fallback: _tierValue(
            raw['lastAppliedPreset'],
            fallback: _tierValue(
              raw['customTierBase'],
              fallback: '',
              allowCustom: false,
            ),
            allowCustom: false,
          ),
          allowCustom: false,
        );
        if (tier == 'basic') return false;
      }
    }
    if (module == 'ai' &&
        (subFeature == 'ai_reorder' || subFeature == 'ai_trending')) {
      if (!moduleMap.containsKey(subFeature)) {
        final tier = _tierValue(
          raw['activeTier'],
          fallback: _tierValue(
            raw['lastAppliedPreset'],
            fallback: _tierValue(
              raw['customTierBase'],
              fallback: '',
              allowCustom: false,
            ),
            allowCustom: false,
          ),
          allowCustom: false,
        );
        if (tier == 'basic' || tier == 'intermediate') {
          return false;
        }
      }
    }
    return true;
  }

  static Map<String, dynamic> normalizeFeatureMap(Map<String, dynamic> raw) =>
      _normalizeFeatureMap(raw);

  static Map<String, dynamic> normalizeFeatureMapStrict(
    Map<String, dynamic> raw,
  ) =>
      _normalizeFeatureMapStrict(raw);

  static String accessSignatureForTesting(Map<String, dynamic> raw) =>
      _buildAccessSignature(_normalizeFeatureMap(raw));

  @visibleForTesting
  static Map<String, dynamic> normalizeFeatureMapForTesting(
    Map<String, dynamic> raw,
  ) =>
      _normalizeFeatureMap(raw);

  @visibleForTesting
  static Map<String, dynamic> normalizeFeatureMapStrictForTesting(
    Map<String, dynamic> raw,
  ) =>
      _normalizeFeatureMapStrict(raw);

  static void _mergeKnownFeatures(
    Map<String, dynamic> target,
    Map<String, dynamic> source,
  ) {
    for (final module in featureModules) {
      final sourceModule = _moduleMap(source, module.key);
      final targetModule = _moduleMap(target, module.key);
      targetModule['enabled'] =
          _boolValue(sourceModule['enabled'], fallback: true);
      for (final sub in module.subFeatures) {
        targetModule[sub.key] =
            _boolValue(sourceModule[sub.key], fallback: true);
      }
      target[module.key] = targetModule;
    }
  }

  static Map<String, dynamic> _moduleMap(
    Map<String, dynamic> data,
    String module,
  ) {
    final raw = data[module];
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return <String, dynamic>{};
  }

  static bool _boolValue(dynamic value, {required bool fallback}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      if (['true', 'yes', '1', 'on', 'enabled'].contains(normalized)) {
        return true;
      }
      if (['false', 'no', '0', 'off', 'disabled'].contains(normalized)) {
        return false;
      }
    }
    return fallback;
  }

  static String _tierValue(
    dynamic value, {
    required String fallback,
    required bool allowCustom,
  }) {
    final normalized = (value ?? '').toString().trim().toLowerCase();
    if (presets.containsKey(normalized)) return normalized;
    if (allowCustom && normalized == 'custom') return normalized;
    return fallback;
  }

  static int _intValue(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    return DateTime.tryParse(value?.toString() ?? '');
  }

  static Map<String, dynamic> _deepCopy(Map<String, dynamic> source) {
    return source.map((key, value) {
      if (value is Map) {
        return MapEntry(key, _deepCopy(Map<String, dynamic>.from(value)));
      }
      if (value is List) {
        return MapEntry(
          key,
          value
              .map(
                  (e) => e is Map ? _deepCopy(Map<String, dynamic>.from(e)) : e)
              .toList(),
        );
      }
      return MapEntry(key, value);
    });
  }

  static bool _looksOffline(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains('unavailable') ||
        text.contains('network') ||
        text.contains('offline') ||
        text.contains('timeout');
  }

  void _notifySafely({bool force = false}) {
    if (_disposed) return;
    final signature = _buildNotifySignature();
    if (!force && signature == _lastNotifySignature) return;
    _lastNotifySignature = signature;
    _notifyDispatch.notify(
      isDisposed: () => _disposed,
      hasListeners: () => hasListeners,
      notifyListeners: notifyListeners,
    );
  }

  String _buildNotifySignature() {
    return [
      'ready=${_hasResolvedFeatureState ? 1 : 0}',
      'state=${_bootstrapState.name}',
      'offline=${_isOffline ? 1 : 0}',
      'cache=${_hasCachedFeatureConfig ? 1 : 0}',
      'rev=$_revision',
      'templateRev=$_tierTemplateRevision',
      'tier=$activeTier',
      'last=$_lastAppliedPreset',
      'custom=$_customTierName|$_customTierDescription|$_customTierBase',
      'templates=${_buildTierTemplateSignature(_tierTemplates)}',
      'updated=${_lastUpdatedAt?.millisecondsSinceEpoch ?? 0}',
      'by=$_lastUpdatedByUid',
      'templateBy=$_tierTemplatesUpdatedByUid',
      'sub=${_subscriptionEndDate?.millisecondsSinceEpoch ?? 0}',
      'features=${_buildAccessSignature(_features)}',
    ].join('||');
  }

  static String _buildAccessSignature(Map<String, dynamic> raw) {
    final normalized = _normalizeFeatureMap(raw);
    final parts = <String>[];
    for (final module in featureModules) {
      final moduleMap = _moduleMap(normalized, module.key);
      parts.add(
        '${module.key}:${_boolValue(moduleMap['enabled'], fallback: true) ? '1' : '0'}',
      );
      for (final sub in module.subFeatures) {
        parts.add(
          '${module.key}.${sub.key}:${_boolValue(moduleMap[sub.key], fallback: true) ? '1' : '0'}',
        );
      }
    }
    return parts.join('|');
  }

  static String _buildTierTemplateSignature(
    Map<String, Map<String, dynamic>> templates,
  ) {
    final parts = <String>[];
    for (final preset in presets.keys) {
      final template = templates[preset];
      if (template == null) {
        parts.add('$preset:factory');
      } else {
        parts.add('$preset:${_buildAccessSignature(template)}');
      }
    }
    return parts.join('||');
  }

  void _notifyControlListeners() {
    if (_disposed) return;
    diagnosticRevision.value++;
  }

  void _logDiagnostic(
    String message, {
    String level = 'info',
    String details = '',
  }) {
    final normalizedLevel = level.trim().toLowerCase().isEmpty
        ? 'info'
        : level.trim().toLowerCase();
    _diagnosticLogs.insert(
      0,
      AppFeatureDiagnosticLog(
        timestamp: DateTime.now(),
        level: normalizedLevel,
        message: message,
        details: details,
      ),
    );
    if (_diagnosticLogs.length > 100) {
      _diagnosticLogs.removeRange(100, _diagnosticLogs.length);
    }
    _notifyControlListeners();
    debugPrint(
      'ℹ️ [AppFeatureService][$normalizedLevel] $message'
      '${details.trim().isEmpty ? '' : ' — $details'}',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _bootstrapTimer?.cancel();
    _subscription?.cancel();
    _authSubscription?.cancel();
    diagnosticRevision.dispose();
    super.dispose();
  }

  static const List<AppFeatureModule> featureModules = [
    AppFeatureModule(
      key: 'pos',
      label: 'POS',
      description: 'Point-of-sale terminal, table flow, and checkout controls.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'qr_ordering',
          label: 'QR Ordering',
          description: 'Customer QR table ordering and request flow.',
        ),
        AppFeatureSubFeature(
          key: 'floor_management',
          label: 'Floor Management',
          description: 'Dine-in floor plan and table operations.',
        ),
        AppFeatureSubFeature(
          key: 'table_reservations',
          label: 'Table Reservations',
          description: 'Reservation panel and table hold workflow.',
        ),
        AppFeatureSubFeature(
          key: 'kitchen_display',
          label: 'Kitchen Display',
          description: 'Kitchen display access from POS.',
        ),
        AppFeatureSubFeature(
          key: 'bulk_orders',
          label: 'Bulk Orders',
          description: 'Bulk/event order flow.',
        ),
        AppFeatureSubFeature(
          key: 'delivery_orders',
          label: 'Delivery Orders',
          description: 'POS order board and delivery order panel.',
        ),
        AppFeatureSubFeature(
          key: 'split_billing',
          label: 'Split Billing',
          description: 'Split and itemized payment tools.',
        ),
        AppFeatureSubFeature(
          key: 'cash_register',
          label: 'Cash Register',
          description: 'Register open/close guard and reconciliation.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'orders',
      label: 'Orders',
      description: 'Order history and order operations.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'order_history',
          label: 'Order History',
          description: 'Order list, details, and receipts.',
        ),
        AppFeatureSubFeature(
          key: 'manual_assignment',
          label: 'Manual Assignment',
          description: 'Manual rider assignment from order operations.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'delivery',
      label: 'Delivery',
      description: 'Rider management and manual delivery assignment.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'riders',
          label: 'Riders',
          description: 'Rider directory, availability, and live map.',
        ),
        AppFeatureSubFeature(
          key: 'manual_assignment',
          label: 'Manual Assignment',
          description: 'Manual rider assignment queue.',
        ),
        AppFeatureSubFeature(
          key: 'sendit_integration',
          label: 'Sendit Aggregator Integration',
          description:
              'Allow restaurant owners to access and configure the Sendit fleet aggregator settings.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'inventory',
      label: 'Inventory',
      description: 'Stock control, waste, stocktake, and central kitchen.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'stock_management',
          label: 'Stock Management',
          description: 'Stock overview, stock list, and stock movements.',
        ),
        AppFeatureSubFeature(
          key: 'waste_tracking',
          label: 'Waste Tracking',
          description: 'Waste entries and waste reporting.',
        ),
        AppFeatureSubFeature(
          key: 'stocktake',
          label: 'Stocktake',
          description: 'Stocktake and audit controls.',
        ),
        AppFeatureSubFeature(
          key: 'central_kitchen',
          label: 'Central Kitchen',
          description: 'Central kitchen transfers and branch requests.',
        ),
        AppFeatureSubFeature(
          key: 'actual_vs_theoretical',
          label: 'Actual vs Theoretical',
          description: 'Variance and recipe consumption analysis.',
        ),
        AppFeatureSubFeature(
          key: 'global_stock_visibility',
          label: 'Global Stock Visibility',
          description: 'Network stock visibility across branches.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'supply_chain',
      label: 'Supply Chain',
      description: 'Procurement, suppliers, ingredients, and recipes.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'purchase_orders',
          label: 'Purchase Orders',
          description: 'Purchase requests, purchase orders, and receiving.',
        ),
        AppFeatureSubFeature(
          key: 'suppliers',
          label: 'Suppliers',
          description: 'Supplier directory and price lists.',
        ),
        AppFeatureSubFeature(
          key: 'ingredients',
          label: 'Ingredients',
          description: 'Ingredient master data and costing.',
        ),
        AppFeatureSubFeature(
          key: 'recipes',
          label: 'Recipes',
          description: 'Recipe setup and dish costing.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'finance',
      label: 'Finance',
      description: 'Expenses, payroll, and payable controls.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'expenses',
          label: 'Expenses',
          description: 'Expense management and payable invoices.',
        ),
        AppFeatureSubFeature(
          key: 'payroll',
          label: 'Payroll',
          description: 'Payroll runs, payslips, and payroll settings.',
        ),
        AppFeatureSubFeature(
          key: 'wallet',
          label: 'Wallet',
          description:
              'Customer points wallet, redemption, and ledger controls.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'promotions',
      label: 'Promotions',
      description: 'Coupons, promos, combos, and customer outreach.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'coupons',
          label: 'Coupons',
          description: 'Coupon and discount setup.',
        ),
        AppFeatureSubFeature(
          key: 'combo_meals',
          label: 'Combo Meals',
          description: 'Combo meal configuration.',
        ),
        AppFeatureSubFeature(
          key: 'promo_sales',
          label: 'Promo Sales',
          description: 'Promotional sale campaigns.',
        ),
        AppFeatureSubFeature(
          key: 'customer_outreach',
          label: 'Customer Outreach',
          description: 'Customer audience and campaign tools.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'reports',
      label: 'Reports',
      description: 'Sales, finance, and operational reports.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'sales_report',
          label: 'Sales Report',
          description: 'Sales analytics and exports.',
        ),
        AppFeatureSubFeature(
          key: 'finance_report',
          label: 'Finance Report',
          description: 'P&L, balance sheet, and cashflow reporting.',
        ),
        AppFeatureSubFeature(
          key: 'operations_report',
          label: 'Operations Report',
          description: 'Operational analytics and KPIs.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'human_resources',
      label: 'Human Resources',
      description: 'Staff, attendance, leave, and payroll-adjacent HR tools.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'staff_management',
          label: 'Staff Management',
          description: 'Employee directory and staff setup.',
        ),
        AppFeatureSubFeature(
          key: 'attendance',
          label: 'Attendance',
          description: 'Clock-in/out and attendance analytics.',
        ),
        AppFeatureSubFeature(
          key: 'leave_management',
          label: 'Leave Management',
          description: 'Leave request and absence management.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'settings',
      label: 'Settings',
      description: 'Operational and app configuration screens.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'aggregator_settings',
          label: 'Aggregator Settings',
          description: 'Aggregator setup and commission settings.',
        ),
        AppFeatureSubFeature(
          key: 'theme_settings',
          label: 'Theme Settings',
          description: 'App theme and visual identity settings.',
        ),
        AppFeatureSubFeature(
          key: 'timing_management',
          label: 'Timing Management',
          description: 'Restaurant timings and service windows.',
        ),
        AppFeatureSubFeature(
          key: 'branch_management',
          label: 'Branch Management',
          description: 'Branch information and delivery settings.',
        ),
        AppFeatureSubFeature(
          key: 'menu_management',
          label: 'Menu Management',
          description: 'Menu item and category management.',
        ),
        AppFeatureSubFeature(
          key: 'table_management',
          label: 'Table Management',
          description: 'Floor layout and table setup.',
        ),
        AppFeatureSubFeature(
          key: 'ingredients_recipes',
          label: 'Ingredients & Recipes',
          description: 'Ingredient and recipe settings entry points.',
        ),
      ],
    ),
    AppFeatureModule(
      key: 'ai',
      label: 'AI Features',
      description: 'Ask Qore, AI briefings, and insight panels.',
      subFeatures: [
        AppFeatureSubFeature(
          key: 'ask_qore',
          label: 'Ask Qore',
          description: 'AI chat assistant.',
        ),
        AppFeatureSubFeature(
          key: 'ai_insights',
          label: 'AI Insights',
          description: 'AI-generated operational insights.',
        ),
        AppFeatureSubFeature(
          key: 'ai_reorder',
          label: 'AI Reorder',
          description: 'AI smart reorder suggestions in inventory.',
        ),
        AppFeatureSubFeature(
          key: 'ai_trending',
          label: 'AI Trending',
          description: 'AI menu trend suggestions and trending tabs.',
        ),
      ],
    ),
  ];

  static final Map<String, dynamic> defaultFeatureMap = _buildAllEnabledMap();

  static final Map<String, Map<String, dynamic>> presets = {
    'basic': _buildBasicPreset(),
    'intermediate': _buildIntermediatePreset(),
    'elite': _buildAllEnabledMap(),
  };

  static Map<String, dynamic> _buildAllEnabledMap() {
    return {
      for (final module in featureModules)
        module.key: {
          'enabled': true,
          for (final sub in module.subFeatures) sub.key: true,
        },
    };
  }

  static Map<String, dynamic> _buildBasicPreset() {
    final map = _buildAllEnabledMap();
    void setModule(String module, bool value) {
      final moduleMap = _moduleMap(map, module);
      moduleMap['enabled'] = value;
      for (final sub in featureModules
          .firstWhere((item) => item.key == module)
          .subFeatures) {
        moduleMap[sub.key] = value;
      }
      map[module] = moduleMap;
    }

    // Mass-market Basic: operational POS, order history, delivery/Sendit,
    // expenses, sales reports, staff directory, and core restaurant settings.
    _set(map, 'inventory', {
      'enabled': true,
      'stock_management': true,
      'waste_tracking': false,
      'stocktake': false,
      'central_kitchen': false,
      'actual_vs_theoretical': false,
      'global_stock_visibility': false,
    });
    setModule('supply_chain', false);
    setModule('promotions', false);
    setModule('ai', false);
    _set(map, 'pos', {
      'qr_ordering': false,
      'floor_management': false,
      'table_reservations': false,
      'bulk_orders': false,
      'split_billing': false,
      'kitchen_display': true,
      'delivery_orders': true,
      'cash_register': true,
    });
    _set(map, 'orders', {'manual_assignment': false});
    _set(map, 'delivery', {
      'riders': true,
      'manual_assignment': false,
      'sendit_integration': true,
    });
    _set(map, 'finance', {'payroll': false, 'wallet': false});
    _set(map, 'reports', {
      'finance_report': false,
      'operations_report': false,
    });
    _set(map, 'human_resources', {
      'attendance': false,
      'leave_management': false,
    });
    _set(map, 'settings', {
      'aggregator_settings': true,
      'theme_settings': false,
      'ingredients_recipes': false,
    });
    return map;
  }

  static Map<String, dynamic> _buildIntermediatePreset() {
    final map = _buildAllEnabledMap();
    _set(map, 'pos', {'floor_management': false});
    _set(map, 'inventory', {'central_kitchen': false});
    _set(map, 'supply_chain', {
      'ingredients': false,
      'recipes': false,
    });
    _set(map, 'promotions', {
      'promo_sales': false,
      'customer_outreach': false,
    });
    _set(map, 'reports', {'operations_report': false});
    _set(map, 'ai', {
      'ai_insights': false,
      'ai_reorder': false,
      'ai_trending': false,
    });
    return map;
  }

  static void _set(
    Map<String, dynamic> map,
    String module,
    Map<String, bool> values,
  ) {
    final moduleMap = _moduleMap(map, module);
    values.forEach((key, value) => moduleMap[key] = value);
    map[module] = moduleMap;
  }

  /// Generates the initial feature flag map for a new client based on Industry and Tier.
  /// Industry controls which modules make operational sense;
  /// Tier controls feature depth within each module.
  static Map<String, dynamic> industryPreset(String industry, String tier) {
    final base = factoryPreset(tier.trim().toLowerCase());
    return _applyIndustryOverrides(_deepCopy(base), industry.trim().toLowerCase());
  }

  static Map<String, dynamic> _applyIndustryOverrides(
    Map<String, dynamic> map,
    String industry,
  ) {
    switch (industry) {
      case 'grocery':
        return _applyGroceryOverrides(map);
      case 'garage':
        return _applyGarageOverrides(map);
      case 'retail':
      case 'electronics':
      case 'toy_shop':
        return _applyRetailOverrides(map);
      case 'salon':
        return _applySalonOverrides(map);
      case 'pharmacy':
        return _applyPharmacyOverrides(map);
      case 'food':
      default:
        return map; // food: factory preset untouched
    }
  }

  static Map<String, dynamic> _applyGroceryOverrides(Map<String, dynamic> map) {
    _set(map, 'pos', {
      'floor_management': false,
      'table_reservations': false,
      'qr_ordering': false,
      'kitchen_display': false,
      'bulk_orders': true,
      'delivery_orders': true,
      'split_billing': false,
      'cash_register': true,
    });
    _set(map, 'supply_chain', {
      'ingredients': false,
      'recipes': false,
      'purchase_orders': true,
      'suppliers': true,
    });
    _set(map, 'delivery', {
      'riders': true,
      'manual_assignment': true,
      'sendit_integration': true,
    });
    _set(map, 'settings', {
      'table_management': false,
      'ingredients_recipes': false,
      'aggregator_settings': true,
    });
    return map;
  }

  static Map<String, dynamic> _applyGarageOverrides(Map<String, dynamic> map) {
    _set(map, 'pos', {
      'floor_management': false,
      'table_reservations': false,
      'qr_ordering': false,
      'kitchen_display': true, // Workshop Display
      'bulk_orders': false,
      'delivery_orders': false,
      'split_billing': true,
      'cash_register': true,
    });
    _set(map, 'delivery', {
      'riders': false,
      'manual_assignment': false,
      'sendit_integration': false,
    });
    _set(map, 'supply_chain', {
      'ingredients': true, // Spare Parts
      'recipes': false,
      'purchase_orders': true,
      'suppliers': true,
    });
    _set(map, 'promotions', {
      'combo_meals': false,
      'promo_sales': true,
      'coupons': true,
      'customer_outreach': false,
    });
    _set(map, 'settings', {
      'table_management': false,
      'aggregator_settings': false,
      'ingredients_recipes': true,
    });
    return map;
  }

  static Map<String, dynamic> _applyRetailOverrides(Map<String, dynamic> map) {
    _set(map, 'pos', {
      'floor_management': false,
      'table_reservations': false,
      'qr_ordering': false,
      'kitchen_display': false,
      'bulk_orders': true,
      'delivery_orders': true,
      'split_billing': true,
      'cash_register': true,
    });
    _set(map, 'delivery', {
      'riders': true,
      'sendit_integration': false,
    });
    _set(map, 'supply_chain', {
      'ingredients': false,
      'recipes': false,
      'purchase_orders': true,
      'suppliers': true,
    });
    _set(map, 'settings', {
      'table_management': false,
      'aggregator_settings': false,
      'ingredients_recipes': false,
    });
    return map;
  }

  static Map<String, dynamic> _applySalonOverrides(Map<String, dynamic> map) {
    _set(map, 'pos', {
      'floor_management': true, // Station layout
      'table_reservations': true, // Appointments
      'qr_ordering': false,
      'kitchen_display': false,
      'bulk_orders': false,
      'delivery_orders': false,
      'split_billing': false,
      'cash_register': true,
    });
    _set(map, 'delivery', {
      'riders': false,
      'manual_assignment': false,
      'sendit_integration': false,
    });
    _set(map, 'supply_chain', {
      'ingredients': true, // Salon Products
      'recipes': false,
      'purchase_orders': true,
      'suppliers': true,
    });
    _set(map, 'settings', {
      'table_management': true, // Station Setup
      'aggregator_settings': false,
      'ingredients_recipes': false,
    });
    return map;
  }

  static Map<String, dynamic> _applyPharmacyOverrides(Map<String, dynamic> map) {
    _set(map, 'pos', {
      'floor_management': false,
      'table_reservations': false,
      'qr_ordering': false,
      'kitchen_display': true, // Dispensing Queue
      'bulk_orders': false,
      'delivery_orders': true,
      'split_billing': false,
      'cash_register': true,
    });
    _set(map, 'delivery', {
      'riders': true,
      'sendit_integration': false,
    });
    _set(map, 'supply_chain', {
      'ingredients': true, // Medicines
      'recipes': false,
      'purchase_orders': true,
      'suppliers': true,
    });
    _set(map, 'settings', {
      'table_management': false,
      'aggregator_settings': false,
      'ingredients_recipes': false,
    });
    _set(map, 'promotions', {
      'combo_meals': false,
      'promo_sales': false,
      'coupons': false,
      'customer_outreach': false,
    });
    return map;
  }
}
