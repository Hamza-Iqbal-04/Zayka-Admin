import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';

class AggregatorBranchRate {
  final String branchId;
  final bool isEnabled;
  final double commissionPercent;
  final double commissionPerOrder;
  final double riderRatePerDelivery;
  final String riderMode;
  final String storeId;

  const AggregatorBranchRate({
    required this.branchId,
    required this.isEnabled,
    required this.commissionPercent,
    required this.commissionPerOrder,
    required this.riderRatePerDelivery,
    required this.riderMode,
    this.storeId = '',
  });

  factory AggregatorBranchRate.fromMap(String branchId, dynamic value) {
    final data = value is Map ? Map<String, dynamic>.from(value) : {};
    return AggregatorBranchRate(
      branchId: branchId,
      isEnabled: data['isEnabled'] != false,
      commissionPercent: _clampMoney(data['commissionPercent'], max: 100),
      commissionPerOrder: _clampMoney(data['commissionPerOrder']),
      riderRatePerDelivery: _clampMoney(data['riderRatePerDelivery']),
      riderMode: AggregatorService.normalizeRiderMode(data['riderMode']),
      storeId: _string(data['storeId']),
    );
  }

  bool get hasAnyRate =>
      commissionPercent > 0 ||
      commissionPerOrder > 0 ||
      riderRatePerDelivery > 0 ||
      storeId.isNotEmpty;

  Map<String, dynamic> toFirestore() {
    return {
      'isEnabled': isEnabled,
      'commissionPercent': commissionPercent.clamp(0, 100),
      'commissionPerOrder': commissionPerOrder < 0 ? 0 : commissionPerOrder,
      'riderRatePerDelivery':
          riderRatePerDelivery < 0 ? 0 : riderRatePerDelivery,
      'riderMode': AggregatorService.normalizeRiderMode(riderMode),
      'storeId': storeId.trim(),
    };
  }
}

class RafeeqApiIntegrationConfig {
  static const String providerKey = 'rafeeq_last_mile';
  static const String qaEnvironment = 'qa';
  static const String productionEnvironment = 'production';
  static const String qaBaseUrl = 'https://qa-api-pickanddrop.rafeeq.xyz';
  static const String qaLocationId = '24115';

  final bool enabled;
  final String provider;
  final String environment;
  final String baseUrl;
  final String defaultLocationId;
  final Map<String, String> branchLocationIds;
  final String dispatchMode; // manual | on_prepared
  final int vehicleChoice;
  final bool walletBillingEnabled;
  final double lowBalanceThreshold;
  // Per-branch overrides (key = branchId)
  final Map<String, int> branchVehicleChoices;
  final Map<String, String> branchDispatchModes; // manual | on_prepared
  final Map<String, bool> branchWalletBillingEnabled;
  final bool fallbackEnabled;
  final Map<String, bool> branchFallback;

  const RafeeqApiIntegrationConfig({
    required this.enabled,
    required this.provider,
    required this.environment,
    required this.baseUrl,
    required this.defaultLocationId,
    required this.branchLocationIds,
    required this.dispatchMode,
    required this.vehicleChoice,
    this.walletBillingEnabled = true,
    this.lowBalanceThreshold = 50.0,
    this.branchVehicleChoices = const {},
    this.branchDispatchModes = const {},
    this.branchWalletBillingEnabled = const {},
    this.fallbackEnabled = false,
    this.branchFallback = const {},
  });

  factory RafeeqApiIntegrationConfig.disabled() {
    return const RafeeqApiIntegrationConfig(
      enabled: false,
      provider: providerKey,
      environment: qaEnvironment,
      baseUrl: qaBaseUrl,
      defaultLocationId: qaLocationId,
      branchLocationIds: {},
      dispatchMode: 'manual',
      vehicleChoice: 1,
      walletBillingEnabled: true,
      lowBalanceThreshold: 50.0,
      branchVehicleChoices: {},
      branchDispatchModes: {},
      branchWalletBillingEnabled: {},
      fallbackEnabled: false,
      branchFallback: {},
    );
  }

  factory RafeeqApiIntegrationConfig.fromMap(dynamic value) {
    final data = value is Map ? Map<String, dynamic>.from(value) : {};
    final environment = _normalizeRafeeqEnvironment(data['environment']);
    final baseUrl = _string(data['baseUrl']).isNotEmpty
        ? _string(data['baseUrl'])
        : qaBaseUrl;
    final vehicleChoice = int.tryParse(_string(data['vehicleChoice'])) ??
        (data['vehicleChoice'] is num
            ? (data['vehicleChoice'] as num).round()
            : 1);

    return RafeeqApiIntegrationConfig(
      enabled: data['enabled'] == true,
      provider: _string(data['provider']).isNotEmpty
          ? _string(data['provider'])
          : providerKey,
      environment: environment,
      baseUrl: environment == qaEnvironment ? qaBaseUrl : baseUrl,
      defaultLocationId: _string(data['defaultLocationId']).isNotEmpty
          ? _string(data['defaultLocationId'])
          : qaLocationId,
      branchLocationIds: _stringMap(data['branchLocationIds']),
      dispatchMode: _normalizeRafeeqDispatchMode(data['dispatchMode']),
      vehicleChoice: vehicleChoice <= 0 ? 1 : vehicleChoice,
      walletBillingEnabled: data['walletBillingEnabled'] != false,
      lowBalanceThreshold: data['lowBalanceThreshold'] is num 
          ? (data['lowBalanceThreshold'] as num).toDouble() 
          : 50.0,
      branchVehicleChoices: _intMap(data['branchVehicleChoices']),
      branchDispatchModes: _dispatchModeMap(data['branchDispatchModes']),
      branchWalletBillingEnabled: _boolMap(data['branchWalletBillingEnabled']),
      fallbackEnabled: data['fallbackEnabled'] == true || data['fallback'] == true,
      branchFallback: _boolMap(data['branchFallback']),
    );
  }

  bool get isQaPinned => environment == qaEnvironment && baseUrl == qaBaseUrl;

  Map<String, dynamic> toFirestore() {
    final safeEnvironment = _normalizeRafeeqEnvironment(environment);
    return {
      'enabled': enabled,
      'provider': providerKey,
      'environment': safeEnvironment,
      'baseUrl': safeEnvironment == qaEnvironment ? qaBaseUrl : baseUrl.trim(),
      'defaultLocationId': defaultLocationId.trim().isNotEmpty
          ? defaultLocationId.trim()
          : qaLocationId,
      'branchLocationIds': branchLocationIds.map(
        (branchId, locationId) => MapEntry(branchId, locationId.trim()),
      )..removeWhere((_, locationId) => locationId.isEmpty),
      'dispatchMode': _normalizeRafeeqDispatchMode(dispatchMode),
      'vehicleChoice': vehicleChoice <= 0 ? 1 : vehicleChoice,
      'walletBillingEnabled': walletBillingEnabled,
      'lowBalanceThreshold': lowBalanceThreshold,
      'branchVehicleChoices': branchVehicleChoices
          .map((k, v) => MapEntry(k, v <= 0 ? 1 : v))
          ..removeWhere((_, v) => v <= 0),
      'branchDispatchModes': branchDispatchModes
          .map((k, v) => MapEntry(k, _normalizeRafeeqDispatchMode(v)))
          ..removeWhere((_, v) => v.isEmpty),
      'branchWalletBillingEnabled': branchWalletBillingEnabled,
      'fallbackEnabled': fallbackEnabled,
      'branchFallback': branchFallback,
      'credentialsStorage': 'firebase_functions_secrets',
    };
  }

  RafeeqApiIntegrationConfig copyWith({
    bool? enabled,
    String? provider,
    String? environment,
    String? baseUrl,
    String? defaultLocationId,
    Map<String, String>? branchLocationIds,
    String? dispatchMode,
    int? vehicleChoice,
    bool? walletBillingEnabled,
    double? lowBalanceThreshold,
    Map<String, int>? branchVehicleChoices,
    Map<String, String>? branchDispatchModes,
    Map<String, bool>? branchWalletBillingEnabled,
    bool? fallbackEnabled,
    Map<String, bool>? branchFallback,
  }) {
    return RafeeqApiIntegrationConfig(
      enabled: enabled ?? this.enabled,
      provider: provider ?? this.provider,
      environment: environment ?? this.environment,
      baseUrl: baseUrl ?? this.baseUrl,
      defaultLocationId: defaultLocationId ?? this.defaultLocationId,
      branchLocationIds: branchLocationIds ?? this.branchLocationIds,
      dispatchMode: dispatchMode ?? this.dispatchMode,
      vehicleChoice: vehicleChoice ?? this.vehicleChoice,
      walletBillingEnabled: walletBillingEnabled ?? this.walletBillingEnabled,
      lowBalanceThreshold: lowBalanceThreshold ?? this.lowBalanceThreshold,
      branchVehicleChoices: branchVehicleChoices ?? this.branchVehicleChoices,
      branchDispatchModes: branchDispatchModes ?? this.branchDispatchModes,
      branchWalletBillingEnabled: branchWalletBillingEnabled ?? this.branchWalletBillingEnabled,
      fallbackEnabled: fallbackEnabled ?? this.fallbackEnabled,
      branchFallback: branchFallback ?? this.branchFallback,
    );
  }
}

class SenditIntegrationConfig {
  final bool autoDispatch;
  final bool fallback;
  final Map<String, bool> branchAutoDispatch;
  final Map<String, bool> branchFallback;

  const SenditIntegrationConfig({
    required this.autoDispatch,
    required this.fallback,
    required this.branchAutoDispatch,
    required this.branchFallback,
  });

  factory SenditIntegrationConfig.disabled() {
    return const SenditIntegrationConfig(
      autoDispatch: false,
      fallback: false,
      branchAutoDispatch: {},
      branchFallback: {},
    );
  }

  factory SenditIntegrationConfig.fromMap(dynamic value) {
    final data = value is Map ? Map<String, dynamic>.from(value) : {};
    return SenditIntegrationConfig(
      autoDispatch: data['autoDispatch'] == true,
      fallback: data['fallback'] == true,
      branchAutoDispatch: _boolMap(data['branchAutoDispatch']),
      branchFallback: _boolMap(data['branchFallback']),
    );
  }

  Map<String, dynamic> toFirestore() {
    return {
      'autoDispatch': autoDispatch,
      'fallback': fallback,
      'branchAutoDispatch': branchAutoDispatch,
      'branchFallback': branchFallback,
    };
  }

  SenditIntegrationConfig copyWith({
    bool? autoDispatch,
    bool? fallback,
    Map<String, bool>? branchAutoDispatch,
    Map<String, bool>? branchFallback,
  }) {
    return SenditIntegrationConfig(
      autoDispatch: autoDispatch ?? this.autoDispatch,
      fallback: fallback ?? this.fallback,
      branchAutoDispatch: branchAutoDispatch ?? this.branchAutoDispatch,
      branchFallback: branchFallback ?? this.branchFallback,
    );
  }
}

class AggregatorApiConfig {
  static const String statusNotConfigured = 'not_configured';
  static const String statusConnected = 'connected';
  static const String statusError = 'error';
  static const String statusPolling = 'polling';

  static const String envSandbox = 'sandbox';
  static const String envProduction = 'production';

  final bool enabled;
  final String apiKey;
  final String apiSecret;
  final String storeId;
  final String chainId;
  final String baseUrl;
  final String environment;
  final int pollingIntervalMinutes;
  final bool autoAcceptOrders;
  final DateTime? lastPolledAt;
  final String? lastError;
  final String connectionStatus;
  final Map<String, String> branchStoreIds;
  final String webhookSecret;
  final String webhookUrl;
  final String authMode;
  final String apiProfile;
  final String authHeaderMode;
  final String defaultBranchId;
  final String authPath;
  final String ordersPath;
  final String statusPath;
  final String acceptMethod;
  final bool? hasApiKey;
  final bool? hasApiSecret;
  final bool? hasWebhookSecret;
  final int? lastIngestedCount;
  final int? consecutiveErrors;
  final DateTime? lastSuccessAt;

  const AggregatorApiConfig({
    required this.enabled,
    required this.apiKey,
    required this.apiSecret,
    required this.storeId,
    this.chainId = '',
    required this.baseUrl,
    required this.environment,
    required this.pollingIntervalMinutes,
    required this.autoAcceptOrders,
    this.lastPolledAt,
    this.lastError,
    required this.connectionStatus,
    this.branchStoreIds = const {},
    this.webhookSecret = '',
    this.webhookUrl = '',
    this.authMode = '',
    this.apiProfile = '',
    this.authHeaderMode = '',
    this.defaultBranchId = '',
    this.authPath = '',
    this.ordersPath = '',
    this.statusPath = '',
    this.acceptMethod = '',
    this.hasApiKey,
    this.hasApiSecret,
    this.hasWebhookSecret,
    this.lastIngestedCount,
    this.consecutiveErrors,
    this.lastSuccessAt,
  });

  factory AggregatorApiConfig.disabled() {
    return const AggregatorApiConfig(
      enabled: false,
      apiKey: '',
      apiSecret: '',
      storeId: '',
      chainId: '',
      baseUrl: '',
      environment: envSandbox,
      pollingIntervalMinutes: 2,
      autoAcceptOrders: false,
      connectionStatus: statusNotConfigured,
      webhookSecret: '',
      webhookUrl: '',
    );
  }

  factory AggregatorApiConfig.fromMap(dynamic value) {
    final data = value is Map ? Map<String, dynamic>.from(value) : {};
    return AggregatorApiConfig(
      enabled: data['enabled'] == true,
      apiKey: _string(data['apiKey']),
      apiSecret: _string(data['apiSecret']),
      storeId: _string(data['storeId']),
      chainId: _string(data['chainId']),
      baseUrl: _string(data['baseUrl']),
      environment: _normalizeApiEnvironment(data['environment']),
      pollingIntervalMinutes:
          (data['pollingIntervalMinutes'] is num)
              ? (data['pollingIntervalMinutes'] as num).toInt().clamp(1, 60)
              : 2,
      autoAcceptOrders: data['autoAcceptOrders'] == true,
      lastPolledAt: _date(data['lastPolledAt']),
      lastError: data['lastError']?.toString(),
      connectionStatus: _normalizeConnectionStatus(data['connectionStatus']),
      branchStoreIds: _stringMap(data['branchStoreIds']),
      webhookSecret: _string(data['webhookSecret']),
      webhookUrl: _string(data['webhookUrl']),
      authMode: _string(data['authMode']),
      apiProfile: _string(data['apiProfile']),
      authHeaderMode: _string(data['authHeaderMode']),
      defaultBranchId: _string(data['defaultBranchId']),
      authPath: _string(data['authPath']),
      ordersPath: _string(data['ordersPath']),
      statusPath: _string(data['statusPath']),
      acceptMethod: _string(data['acceptMethod']),
      hasApiKey: data['hasApiKey'] is bool ? data['hasApiKey'] as bool : null,
      hasApiSecret: data['hasApiSecret'] is bool ? data['hasApiSecret'] as bool : null,
      hasWebhookSecret: data['hasWebhookSecret'] is bool ? data['hasWebhookSecret'] as bool : null,
      lastIngestedCount: data['lastIngestedCount'] is num ? (data['lastIngestedCount'] as num).toInt() : null,
      consecutiveErrors: data['consecutiveErrors'] is num ? (data['consecutiveErrors'] as num).toInt() : null,
      lastSuccessAt: _date(data['lastSuccessAt']),
    );
  }

  bool get hasAnyStoreId =>
      storeId.trim().isNotEmpty ||
      branchStoreIds.values.any((v) => v.trim().isNotEmpty);

  bool get isConfigured =>
      (apiKey.isNotEmpty || hasApiKey == true) && hasAnyStoreId;

  bool get hasError => connectionStatus == statusError;

  bool get isConnected => connectionStatus == statusConnected;

  Map<String, dynamic> toFirestore() {
    return {
      'enabled': enabled,
      'apiKey': apiKey,
      'apiSecret': apiSecret,
      'storeId': storeId.trim(),
      'chainId': chainId.trim(),
      'baseUrl': baseUrl.trim(),
      'environment': _normalizeApiEnvironment(environment),
      'pollingIntervalMinutes': pollingIntervalMinutes.clamp(1, 60),
      'autoAcceptOrders': autoAcceptOrders,
      'connectionStatus': _normalizeConnectionStatus(connectionStatus),
      'branchStoreIds': branchStoreIds.map(
        (branchId, storeId) => MapEntry(branchId, storeId.trim()),
      )..removeWhere((_, storeId) => storeId.isEmpty),
      'webhookSecret': webhookSecret.trim(),
      'webhookUrl': webhookUrl.trim(),
      'authMode': authMode.trim(),
      'apiProfile': apiProfile.trim(),
      'authHeaderMode': authHeaderMode.trim(),
      'defaultBranchId': defaultBranchId.trim(),
      'authPath': authPath.trim(),
      'ordersPath': ordersPath.trim(),
      'statusPath': statusPath.trim(),
      'acceptMethod': acceptMethod.trim(),
      // Health fields (lastPolledAt, lastError, lastSuccessAt, etc.) are written by Cloud Functions
    };
  }

  AggregatorApiConfig copyWith({
    bool? enabled,
    String? apiKey,
    String? apiSecret,
    String? storeId,
    String? chainId,
    String? baseUrl,
    String? environment,
    int? pollingIntervalMinutes,
    bool? autoAcceptOrders,
    DateTime? lastPolledAt,
    String? lastError,
    String? connectionStatus,
    Map<String, String>? branchStoreIds,
    String? webhookSecret,
    String? webhookUrl,
    String? authMode,
    String? apiProfile,
    String? authHeaderMode,
    String? defaultBranchId,
    String? authPath,
    String? ordersPath,
    String? statusPath,
    String? acceptMethod,
    bool? hasApiKey,
    bool? hasApiSecret,
    bool? hasWebhookSecret,
    int? lastIngestedCount,
    int? consecutiveErrors,
    DateTime? lastSuccessAt,
  }) {
    return AggregatorApiConfig(
      enabled: enabled ?? this.enabled,
      apiKey: apiKey ?? this.apiKey,
      apiSecret: apiSecret ?? this.apiSecret,
      storeId: storeId ?? this.storeId,
      chainId: chainId ?? this.chainId,
      baseUrl: baseUrl ?? this.baseUrl,
      environment: environment ?? this.environment,
      pollingIntervalMinutes:
          pollingIntervalMinutes ?? this.pollingIntervalMinutes,
      autoAcceptOrders: autoAcceptOrders ?? this.autoAcceptOrders,
      lastPolledAt: lastPolledAt ?? this.lastPolledAt,
      lastError: lastError ?? this.lastError,
      connectionStatus: connectionStatus ?? this.connectionStatus,
      branchStoreIds: branchStoreIds ?? this.branchStoreIds,
      webhookSecret: webhookSecret ?? this.webhookSecret,
      webhookUrl: webhookUrl ?? this.webhookUrl,
      authMode: authMode ?? this.authMode,
      apiProfile: apiProfile ?? this.apiProfile,
      authHeaderMode: authHeaderMode ?? this.authHeaderMode,
      defaultBranchId: defaultBranchId ?? this.defaultBranchId,
      authPath: authPath ?? this.authPath,
      ordersPath: ordersPath ?? this.ordersPath,
      statusPath: statusPath ?? this.statusPath,
      acceptMethod: acceptMethod ?? this.acceptMethod,
      hasApiKey: hasApiKey ?? this.hasApiKey,
      hasApiSecret: hasApiSecret ?? this.hasApiSecret,
      hasWebhookSecret: hasWebhookSecret ?? this.hasWebhookSecret,
      lastIngestedCount: lastIngestedCount ?? this.lastIngestedCount,
      consecutiveErrors: consecutiveErrors ?? this.consecutiveErrors,
      lastSuccessAt: lastSuccessAt ?? this.lastSuccessAt,
    );
  }
}

class AggregatorConfig {
  final String id;
  final String name;
  final String sourceKey;
  final bool isActive;
  final bool isBuiltIn;
  final String logoUrl;
  final double commissionPercent;
  final double commissionPerOrder;
  final double riderRatePerDelivery;
  final String riderMode; // aggregator | own
  final Map<String, AggregatorBranchRate> branchRates;
  final RafeeqApiIntegrationConfig? apiIntegration;
  final SenditIntegrationConfig? senditIntegration;
  final AggregatorApiConfig? orderApiConfig;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const AggregatorConfig({
    required this.id,
    required this.name,
    required this.sourceKey,
    required this.isActive,
    required this.isBuiltIn,
    this.logoUrl = '',
    required this.commissionPercent,
    required this.commissionPerOrder,
    required this.riderRatePerDelivery,
    required this.riderMode,
    this.branchRates = const {},
    this.apiIntegration,
    this.senditIntegration,
    this.orderApiConfig,
    this.createdAt,
    this.updatedAt,
  });

  factory AggregatorConfig.fromMap(String id, Map<String, dynamic> data) {
    final name =
        _string(data['name']).isNotEmpty ? _string(data['name']) : id;
    final rawSource = _string(data['sourceKey']).isNotEmpty
        ? _string(data['sourceKey'])
        : _string(data['source']).isNotEmpty
            ? _string(data['source'])
            : name;

    return AggregatorConfig(
      id: id,
      name: name,
      sourceKey: AggregatorService.normalizeSource(rawSource),
      isActive: data['isActive'] != false,
      isBuiltIn: data['isBuiltIn'] == true,
      logoUrl: _string(data['logoUrl']).isNotEmpty
          ? _string(data['logoUrl'])
          : _string(data['logoURL']),
      commissionPercent: _clampMoney(data['commissionPercent'], max: 100),
      commissionPerOrder: _clampMoney(data['commissionPerOrder']),
      riderRatePerDelivery: _clampMoney(data['riderRatePerDelivery']),
      riderMode: AggregatorService.normalizeRiderMode(
          data['riderMode'] ?? data['deliveryBy']),
      branchRates: _branchRates(data['branchRates']),
      apiIntegration: AggregatorService.normalizeSource(rawSource) == 'rafeeq'
          ? RafeeqApiIntegrationConfig.fromMap(data['apiIntegration'])
          : RafeeqApiIntegrationConfig.disabled(),
      senditIntegration: SenditIntegrationConfig.fromMap(data['senditIntegration']),
      orderApiConfig: AggregatorApiConfig.fromMap(data['orderApiConfig']),
      createdAt: _date(data['createdAt']),
      updatedAt: _date(data['updatedAt']),
    );
  }

  factory AggregatorConfig.fromFirestore(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data() ?? {};
    return AggregatorConfig.fromMap(doc.id, data);
  }

  factory AggregatorConfig.fallback({
    required String id,
    required String name,
    required String sourceKey,
  }) {
    return AggregatorConfig(
      id: id,
      name: name,
      sourceKey: AggregatorService.normalizeSource(sourceKey),
      isActive: true,
      isBuiltIn: true,
      logoUrl: '',
      commissionPercent: 0,
      commissionPerOrder: 0,
      riderRatePerDelivery: 0,
      riderMode: AggregatorService.riderModeAggregator,
      branchRates: const {},
      apiIntegration: AggregatorService.normalizeSource(sourceKey) == 'rafeeq'
          ? RafeeqApiIntegrationConfig.disabled()
          : null,
      senditIntegration: AggregatorService.normalizeSource(sourceKey) == 'sendit'
          ? SenditIntegrationConfig.disabled()
          : null,
      orderApiConfig: null,
    );
  }

  Map<String, dynamic> toFirestore({bool includeCreatedAt = false}) {
    return {
      'name': name.trim(),
      'sourceKey': AggregatorService.normalizeSource(sourceKey),
      'isActive': isActive,
      'isBuiltIn': isBuiltIn,
      'logoUrl': logoUrl.trim(),
      'commissionPercent': commissionPercent.clamp(0, 100),
      'commissionPerOrder': commissionPerOrder < 0 ? 0 : commissionPerOrder,
      'riderRatePerDelivery':
          riderRatePerDelivery < 0 ? 0 : riderRatePerDelivery,
      'riderMode': AggregatorService.normalizeRiderMode(riderMode),
      'branchRates': branchRates.map(
        (branchId, rate) => MapEntry(branchId, rate.toFirestore()),
      ),
      if (apiIntegration != null ||
          AggregatorService.normalizeSource(sourceKey) == 'rafeeq')
        'apiIntegration':
            (apiIntegration ?? RafeeqApiIntegrationConfig.disabled())
                .toFirestore(),
      if (senditIntegration != null ||
          AggregatorService.normalizeSource(sourceKey) == 'sendit')
        'senditIntegration':
            (senditIntegration ?? SenditIntegrationConfig.disabled())
                .toFirestore(),
      if (orderApiConfig != null)
        'orderApiConfig': orderApiConfig!.toFirestore(),
      if (includeCreatedAt) 'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  AggregatorConfig copyWith({
    String? id,
    String? name,
    String? sourceKey,
    bool? isActive,
    bool? isBuiltIn,
    String? logoUrl,
    double? commissionPercent,
    double? commissionPerOrder,
    double? riderRatePerDelivery,
    String? riderMode,
    Map<String, AggregatorBranchRate>? branchRates,
    RafeeqApiIntegrationConfig? apiIntegration,
    SenditIntegrationConfig? senditIntegration,
    AggregatorApiConfig? orderApiConfig,
  }) {
    return AggregatorConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      sourceKey: sourceKey ?? this.sourceKey,
      isActive: isActive ?? this.isActive,
      isBuiltIn: isBuiltIn ?? this.isBuiltIn,
      logoUrl: logoUrl ?? this.logoUrl,
      commissionPercent: commissionPercent ?? this.commissionPercent,
      commissionPerOrder: commissionPerOrder ?? this.commissionPerOrder,
      riderRatePerDelivery: riderRatePerDelivery ?? this.riderRatePerDelivery,
      riderMode: riderMode ?? this.riderMode,
      branchRates: branchRates ?? this.branchRates,
      apiIntegration: apiIntegration ?? this.apiIntegration,
      senditIntegration: senditIntegration ?? this.senditIntegration,
      orderApiConfig: orderApiConfig ?? this.orderApiConfig,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

class AggregatorOrderCharge {
  final bool isAggregator;
  final String sourceKey;
  final String displayName;
  final String riderMode;
  final double grossOrderAmount;
  final double commissionPercent;
  final double commissionPercentAmount;
  final double commissionPerOrderAmount;
  final double aggregatorRiderFee;
  final double ownRiderCost;
  final double totalAggregatorDeduction;
  final double netReceivableFromAggregator;
  final double netAfterOwnRiderCost;

  const AggregatorOrderCharge({
    required this.isAggregator,
    required this.sourceKey,
    required this.displayName,
    required this.riderMode,
    required this.grossOrderAmount,
    required this.commissionPercent,
    required this.commissionPercentAmount,
    required this.commissionPerOrderAmount,
    required this.aggregatorRiderFee,
    required this.ownRiderCost,
    required this.totalAggregatorDeduction,
    required this.netReceivableFromAggregator,
    required this.netAfterOwnRiderCost,
  });

  bool get usesAggregatorRider =>
      riderMode == AggregatorService.riderModeAggregator;

  bool get requiresOwnRider =>
      !isAggregator || riderMode == AggregatorService.riderModeOwn;

  bool get isThirdPartyRiderFlow => isAggregator && usesAggregatorRider;

  double get totalDeliveryCost => aggregatorRiderFee + ownRiderCost;

  double get totalCostImpact => totalAggregatorDeduction + ownRiderCost;

  Map<String, dynamic> toOrderSnapshotFields() {
    return {
      'isAggregatorOrder': isAggregator,
      'aggregatorSource': sourceKey,
      'aggregatorName': displayName,
      'aggregatorRiderMode': riderMode,
      'usingAggregatorRider': usesAggregatorRider,
      'aggregatorCommissionPercent': commissionPercent,
      'aggregatorCommissionAmount': commissionPercentAmount,
      'aggregatorFixedCommission': commissionPerOrderAmount,
      'aggregatorRiderFee': aggregatorRiderFee,
      'ownRiderDeliveryCost': ownRiderCost,
      'aggregatorDeductionAmount': totalAggregatorDeduction,
      'aggregatorNetReceivable': netReceivableFromAggregator,
      'aggregatorNetAfterOwnRiderCost': netAfterOwnRiderCost,
    };
  }
}

class AggregatorSummary {
  final int orderCount;
  final double grossSales;
  final double aggregatorDeductions;
  final double ownRiderCost;
  final double netReceivable;
  final double netAfterOwnRiderCost;
  final Map<String, int> countBySource;
  final Map<String, double> deductionsBySource;
  final Map<String, double> grossBySource;
  final Map<String, double> ownRiderCostBySource;

  const AggregatorSummary({
    required this.orderCount,
    required this.grossSales,
    required this.aggregatorDeductions,
    required this.ownRiderCost,
    required this.netReceivable,
    required this.netAfterOwnRiderCost,
    required this.countBySource,
    required this.deductionsBySource,
    required this.grossBySource,
    required this.ownRiderCostBySource,
  });

  factory AggregatorSummary.empty() => const AggregatorSummary(
        orderCount: 0,
        grossSales: 0,
        aggregatorDeductions: 0,
        ownRiderCost: 0,
        netReceivable: 0,
        netAfterOwnRiderCost: 0,
        countBySource: {},
        deductionsBySource: {},
        grossBySource: {},
        ownRiderCostBySource: {},
      );
}

class AggregatorService {
  static const String riderModeAggregator = 'aggregator';
  static const String riderModeOwn = 'own';

  static const Map<String, String> defaultAggregatorNames = {
    'snoonu': 'Snoonu',
    'talabat': 'Talabat',
    'rafeeq': 'Rafeeq',
    'keeta': 'Keeta',
    'sendit': 'Sendit',
  };

  static const Set<String> _nonAggregatorSources = {
    '',
    'pos',
    'app',
    'website',
    'web',
    'delivery',
    'pickup',
    'takeaway',
    'take_away',
    'dine_in',
    'dinein',
    'table',
    'reservation',
    'bulk',
    'event',
    'qr',
    'qr_table',
    'whatsapp',
  };

  final FirebaseFirestore _db;

  AggregatorService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _collection =>
      _db.collection(AppConstants.collectionAggregators);

  Stream<List<AggregatorConfig>> streamConfigs() {
    return _collection.orderBy('name').snapshots().map((snapshot) {
      final configs =
          snapshot.docs.map(AggregatorConfig.fromFirestore).toList();
      configs.sort((a, b) {
        if (a.isBuiltIn != b.isBuiltIn) return a.isBuiltIn ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return configs;
    });
  }

  Future<List<AggregatorConfig>> getConfigsOnce() async {
    try {
      final snapshot = await _collection.get();
      return snapshot.docs.map(AggregatorConfig.fromFirestore).toList();
    } catch (e) {
      debugPrint('AggregatorService: failed to load configs: $e');
      return const [];
    }
  }

  Future<void> ensureDefaultAggregators() async {
    await ConnectionUtils.requireOnline(action: 'initialize aggregators');
    final batch = _db.batch();
    for (final entry in defaultAggregatorNames.entries) {
      final ref = _collection.doc(entry.key);
      final snap = await ref.get();
      if (snap.exists) continue;
      batch.set(ref, {
        'name': entry.value,
        'sourceKey': entry.key,
        'isActive': true,
        'isBuiltIn': true,
        'commissionPercent': 0,
        'commissionPerOrder': 0,
        'riderRatePerDelivery': 0,
        'riderMode': riderModeAggregator,
        if (entry.key == 'rafeeq')
          'apiIntegration': RafeeqApiIntegrationConfig.disabled().toFirestore(),
        if (entry.key == 'sendit')
          'senditIntegration': SenditIntegrationConfig.disabled().toFirestore(),
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  Future<void> upsertConfig(AggregatorConfig config) async {
    await ConnectionUtils.requireOnline(action: 'save aggregators');
    final sourceKey = normalizeSource(config.sourceKey);
    if (sourceKey.isEmpty) {
      throw ArgumentError('Aggregator source key is required.');
    }
    if (_nonAggregatorSources.contains(sourceKey)) {
      throw ArgumentError('This source key is reserved by the system.');
    }
    final docId = config.id.trim().isNotEmpty ? config.id : sourceKey;
    final docSnap = await _collection.doc(docId).get();
    final existingData = docSnap.exists ? docSnap.data() : null;
    final existingSourceKey = existingData != null ? normalizeSource(existingData['sourceKey']) : null;

    if (existingSourceKey != sourceKey) {
      final duplicateCheck = await _collection.where('sourceKey', isEqualTo: sourceKey).limit(1).get();
      if (duplicateCheck.docs.isNotEmpty && duplicateCheck.docs.first.id != docId) {
        throw ArgumentError(
          'Another aggregator already uses the source key "$sourceKey".',
        );
      }
    }

    await _collection.doc(docId).set(
          config.copyWith(sourceKey: sourceKey).toFirestore(
                includeCreatedAt: config.id.trim().isEmpty,
              ),
          SetOptions(merge: true),
        );
  }

  Future<void> deleteConfig(AggregatorConfig config) async {
    await ConnectionUtils.requireOnline(action: 'delete aggregators');
    if (config.isBuiltIn) {
      await _collection.doc(config.id).update({
        'isActive': false,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return;
    }
    await _collection.doc(config.id).delete();
  }

  static String normalizeSource(dynamic value) {
    final raw = _string(value).trim().toLowerCase();
    if (raw.isEmpty) return '';
    final normalized = raw
        .replaceAll('&', 'and')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    if (normalized == 'rafeq' || normalized == 'rafeeq') return 'rafeeq';
    if (normalized == 'keta') return 'keeta';
    return normalized;
  }

  static String normalizeRiderMode(dynamic value) {
    final raw = _string(value).toLowerCase().trim();
    if (raw == 'own' ||
        raw == 'own_rider' ||
        raw == 'restaurant' ||
        raw == 'restaurant_rider') {
      return riderModeOwn;
    }
    return riderModeAggregator;
  }

  static bool isKnownAggregatorSource(dynamic source) {
    return defaultAggregatorNames.containsKey(normalizeSource(source));
  }

  static String sourceFromOrder(Map<String, dynamic> data) {
    for (final key in const [
      'aggregatorSource',
      'aggregator',
      'source',
      'Order_source',
      'order_source',
      'orderSource',
      'platform',
      'channel',
      'salesChannel',
      'thirdParty',
    ]) {
      final normalized = normalizeSource(data[key]);
      if (normalized.isNotEmpty) return normalized;
    }
    return '';
  }

  static List<String> branchIdsFromOrder(Map<String, dynamic> data) {
    final ids = <String>[];
    final rawList = data['branchIds'];
    if (rawList is Iterable) {
      ids.addAll(
          rawList.map((id) => id.toString()).where((id) => id.isNotEmpty));
    }
    return ids.toSet().toList();
  }

  static AggregatorBranchRate? resolveBranchRateForOrder(
    Map<String, dynamic> data,
    AggregatorConfig? config,
  ) {
    if (config == null || config.branchRates.isEmpty) return null;
    for (final branchId in branchIdsFromOrder(data)) {
      final rate = config.branchRates[branchId];
      if (rate != null && rate.isEnabled) return rate;
    }
    return null;
  }

  static String displayNameForSource(
    dynamic source, {
    List<AggregatorConfig> configs = const [],
    Map<String, dynamic>? orderData,
  }) {
    if (orderData != null) {
      final embeddedName = _string(orderData['aggregatorName']);
      if (embeddedName.isNotEmpty) return embeddedName;
    }

    final key = normalizeSource(source);
    if (key.isEmpty) return 'App';

    final config = resolveConfigForSource(key, configs, includeInactive: true);
    if (config != null) return config.name;

    final fallback = defaultAggregatorNames[key];
    if (fallback != null) return fallback;

    return key
        .split('_')
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }

  static bool isAggregatorOrderData(
    Map<String, dynamic> data, {
    List<AggregatorConfig> configs = const [],
  }) {
    if (data['isAggregatorOrder'] == true) return true;
    final sourceKey = sourceFromOrder(data);
    if (sourceKey.isEmpty || _nonAggregatorSources.contains(sourceKey)) {
      return false;
    }
    final configured = resolveConfigForSource(
      sourceKey,
      configs,
      includeInactive: true,
    );
    // Historical reports must not change just because an aggregator was later
    // disabled. Active/branch-enabled controls creation; stored orders with a
    // configured third-party source remain aggregator orders.
    if (configured != null) return true;
    if (isKnownAggregatorSource(sourceKey)) return true;
    return _string(data['aggregatorName']).isNotEmpty ||
        _string(data['aggregatorId']).isNotEmpty;
  }

  static AggregatorConfig? resolveConfigForSource(
    dynamic source,
    List<AggregatorConfig> configs, {
    bool includeInactive = false,
  }) {
    final key = normalizeSource(source);
    if (key.isEmpty) return null;
    for (final config in configs) {
      final sourceMatches = normalizeSource(config.sourceKey) == key;
      final nameMatches = normalizeSource(config.name) == key;
      if (!sourceMatches && !nameMatches) continue;
      if (includeInactive || config.isActive) return config;
      return null;
    }
    return null;
  }

  static AggregatorOrderCharge calculateOrderCharge(
    Map<String, dynamic> data, {
    AggregatorConfig? config,
    List<AggregatorConfig> configs = const [],
  }) {
    final sourceKey = sourceFromOrder(data);
    final effectiveConfig = config ??
        resolveConfigForSource(
          sourceKey,
          configs,
          includeInactive: true,
        );
    final branchRate = resolveBranchRateForOrder(data, effectiveConfig);
    final isAggregator = isAggregatorOrderData(data, configs: configs);
    if (!isAggregator) {
      return const AggregatorOrderCharge(
        isAggregator: false,
        sourceKey: '',
        displayName: 'App',
        riderMode: riderModeAggregator,
        grossOrderAmount: 0,
        commissionPercent: 0,
        commissionPercentAmount: 0,
        commissionPerOrderAmount: 0,
        aggregatorRiderFee: 0,
        ownRiderCost: 0,
        totalAggregatorDeduction: 0,
        netReceivableFromAggregator: 0,
        netAfterOwnRiderCost: 0,
      );
    }

    final gross = _firstPositive([
      data['aggregatorGrossOrderAmount'],
      data['totalAmount'],
      data['grandTotal'],
      data['finalTotal'],
      data['netTotal'],
      data['amount'],
      data['total'],
    ]);
    final displayName = _string(data['aggregatorName']).isNotEmpty
        ? _string(data['aggregatorName'])
        : displayNameForSource(
            sourceKey,
            configs: configs,
            orderData: data,
          );
    final riderMode = normalizeRiderMode(
      data['aggregatorRiderMode'] ??
          data['riderMode'] ??
          (data['usingAggregatorRider'] == true
              ? riderModeAggregator
              : data['usingAggregatorRider'] == false
                  ? riderModeOwn
                  : null) ??
          branchRate?.riderMode ??
          effectiveConfig?.riderMode,
    );

    final pct = _clampMoney(
      data['aggregatorCommissionPercent'] ??
          branchRate?.commissionPercent ??
          effectiveConfig?.commissionPercent,
      max: 100,
    );
    final pctAmount = _firstPositive([
      data['aggregatorCommissionAmount'],
      data['commissionAmount'],
      gross * (pct / 100),
    ]);
    final fixed = _clampMoney(
      data['aggregatorFixedCommission'] ??
          data['commissionPerOrder'] ??
          branchRate?.commissionPerOrder ??
          effectiveConfig?.commissionPerOrder,
    );
    final configuredRiderRate = _clampMoney(
      data['riderRatePerDelivery'] ??
          branchRate?.riderRatePerDelivery ??
          effectiveConfig?.riderRatePerDelivery,
    );
    final aggregatorRiderFee = riderMode == riderModeAggregator
        ? _firstPositive([
            data['aggregatorRiderFee'],
            data['aggregatorDeliveryFee'],
            configuredRiderRate,
          ])
        : 0.0;
    final ownRiderCost = riderMode == riderModeOwn
        ? _firstPositive([
            data['ownRiderDeliveryCost'],
            data['ownRiderCost'],
            configuredRiderRate,
          ])
        : 0.0;

    final computedDeduction = pctAmount + fixed + aggregatorRiderFee;
    final totalDeduction = _firstPositive([
      data['aggregatorDeductionAmount'],
      data['aggregatorTotalDeduction'],
      computedDeduction,
    ]);
    final netReceivable = gross - totalDeduction;
    final netAfterOwnRider = netReceivable - ownRiderCost;

    return AggregatorOrderCharge(
      isAggregator: true,
      sourceKey: sourceKey.isNotEmpty
          ? sourceKey
          : normalizeSource(effectiveConfig?.sourceKey ?? displayName),
      displayName: displayName,
      riderMode: riderMode,
      grossOrderAmount: gross,
      commissionPercent: pct,
      commissionPercentAmount: _roundMoney(pctAmount),
      commissionPerOrderAmount: _roundMoney(fixed),
      aggregatorRiderFee: _roundMoney(aggregatorRiderFee),
      ownRiderCost: _roundMoney(ownRiderCost),
      totalAggregatorDeduction: _roundMoney(totalDeduction),
      netReceivableFromAggregator: _roundMoney(netReceivable),
      netAfterOwnRiderCost: _roundMoney(netAfterOwnRider),
    );
  }

  static AggregatorSummary summarizeOrders(
    Iterable<Map<String, dynamic>> orders, {
    List<AggregatorConfig> configs = const [],
    bool billableOnly = true,
  }) {
    int count = 0;
    double gross = 0;
    double deductions = 0;
    double ownRider = 0;
    double net = 0;
    double netAfterOwn = 0;
    final countBySource = <String, int>{};
    final deductionsBySource = <String, double>{};
    final grossBySource = <String, double>{};
    final ownRiderBySource = <String, double>{};

    for (final order in orders) {
      if (billableOnly && !isBillableOrder(order)) continue;
      final charge = calculateOrderCharge(order, configs: configs);
      if (!charge.isAggregator) continue;
      count++;
      gross += charge.grossOrderAmount;
      deductions += charge.totalAggregatorDeduction;
      ownRider += charge.ownRiderCost;
      net += charge.netReceivableFromAggregator;
      netAfterOwn += charge.netAfterOwnRiderCost;
      countBySource[charge.displayName] =
          (countBySource[charge.displayName] ?? 0) + 1;
      deductionsBySource[charge.displayName] =
          (deductionsBySource[charge.displayName] ?? 0) +
              charge.totalAggregatorDeduction;
      grossBySource[charge.displayName] =
          (grossBySource[charge.displayName] ?? 0) + charge.grossOrderAmount;
      ownRiderBySource[charge.displayName] =
          (ownRiderBySource[charge.displayName] ?? 0) + charge.ownRiderCost;
    }

    return AggregatorSummary(
      orderCount: count,
      grossSales: _roundMoney(gross),
      aggregatorDeductions: _roundMoney(deductions),
      ownRiderCost: _roundMoney(ownRider),
      netReceivable: _roundMoney(net),
      netAfterOwnRiderCost: _roundMoney(netAfterOwn),
      countBySource: countBySource,
      deductionsBySource: _roundMoneyMap(deductionsBySource),
      grossBySource: _roundMoneyMap(grossBySource),
      ownRiderCostBySource: _roundMoneyMap(ownRiderBySource),
    );
  }

  static String normalizedOrderStatus(Map<String, dynamic> order) {
    return AppConstants.normalizeStatus(
      (order['status'] ?? order['orderStatus'] ?? '').toString(),
    ).toLowerCase().trim().replaceAll('-', '_').replaceAll(' ', '_');
  }

  static bool isBillableOrder(Map<String, dynamic> order) {
    return AppConstants.isRevenueOrder(order);
  }

  static Map<String, dynamic> buildOrderSnapshotFields({
    required AggregatorConfig config,
    required double totalAmount,
    List<String> branchIds = const [],
  }) {
    final charge = calculateOrderCharge(
      {
        'totalAmount': totalAmount,
        'source': config.sourceKey,
        'isAggregatorOrder': true,
        if (branchIds.isNotEmpty) 'branchIds': branchIds,
      },
      config: config,
    );
    return charge.toOrderSnapshotFields();
  }
}

Map<String, bool> _boolMap(dynamic value) {
  if (value is! Map) return const {};
  final parsed = <String, bool>{};
  value.forEach((key, rawValue) {
    final mapKey = _string(key);
    if (mapKey.isNotEmpty) {
      parsed[mapKey] = rawValue == true;
    }
  });
  return parsed;
}

String _string(dynamic value) => value?.toString().trim() ?? '';

Map<String, String> _stringMap(dynamic value) {
  if (value is! Map) return const {};
  final parsed = <String, String>{};
  value.forEach((key, rawValue) {
    final mapKey = _string(key);
    final mapValue = _string(rawValue);
    if (mapKey.isNotEmpty && mapValue.isNotEmpty) {
      parsed[mapKey] = mapValue;
    }
  });
  return parsed;
}

String _normalizeRafeeqEnvironment(dynamic value) {
  final raw = _string(value).toLowerCase();
  if (raw == 'production' || raw == 'prod') {
    return RafeeqApiIntegrationConfig.productionEnvironment;
  }
  return RafeeqApiIntegrationConfig.qaEnvironment;
}

String _normalizeRafeeqDispatchMode(dynamic value) {
  final raw = _string(value).toLowerCase();
  if (raw == 'on_prepared' ||
      raw == 'prepared' ||
      raw == 'auto' ||
      raw == 'automatic') {
    return 'on_prepared';
  }
  return 'manual';
}

DateTime? _date(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

Map<String, AggregatorBranchRate> _branchRates(dynamic value) {
  if (value is! Map) return const {};
  final parsed = <String, AggregatorBranchRate>{};
  value.forEach((key, rateData) {
    final branchId = key.toString();
    if (branchId.isEmpty) return;
    final rate = AggregatorBranchRate.fromMap(branchId, rateData);
    parsed[branchId] = rate;
  });
  return parsed;
}

double _clampMoney(dynamic value, {double max = double.infinity}) {
  double parsed;
  if (value is num) {
    parsed = value.toDouble();
  } else if (value is String) {
    parsed = double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
  } else {
    parsed = 0.0;
  }
  if (parsed.isNaN || parsed.isInfinite || parsed < 0) return 0.0;
  if (parsed > max) return max;
  return _roundMoney(parsed);
}

double _firstPositive(Iterable<dynamic> values) {
  for (final value in values) {
    final parsed = _clampMoney(value);
    if (parsed > 0) return parsed;
  }
  return 0.0;
}

double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));

Map<String, double> _roundMoneyMap(Map<String, double> values) {
  return values.map((key, value) => MapEntry(key, _roundMoney(value)));
}

String _normalizeApiEnvironment(dynamic value) {
  final raw = _string(value).toLowerCase();
  if (raw == 'production' || raw == 'prod' || raw == 'live') {
    return AggregatorApiConfig.envProduction;
  }
  return AggregatorApiConfig.envSandbox;
}

String _normalizeConnectionStatus(dynamic value) {
  final raw = _string(value).toLowerCase();
  const valid = {
    AggregatorApiConfig.statusNotConfigured,
    AggregatorApiConfig.statusConnected,
    AggregatorApiConfig.statusError,
    AggregatorApiConfig.statusPolling,
  };
  return valid.contains(raw) ? raw : AggregatorApiConfig.statusNotConfigured;
}

Map<String, int> _intMap(dynamic value) {
  if (value is! Map) return const {};
  final parsed = <String, int>{};
  value.forEach((key, v) {
    final k = key.toString();
    if (k.isEmpty) return;
    final n = v is num ? v.toInt() : int.tryParse(v.toString());
    if (n != null && n > 0) parsed[k] = n;
  });
  return parsed;
}

Map<String, String> _dispatchModeMap(dynamic value) {
  if (value is! Map) return const {};
  final parsed = <String, String>{};
  value.forEach((key, v) {
    final k = key.toString();
    if (k.isEmpty) return;
    final mode = _normalizeRafeeqDispatchMode(v);
    parsed[k] = mode;
  });
  return parsed;
}

