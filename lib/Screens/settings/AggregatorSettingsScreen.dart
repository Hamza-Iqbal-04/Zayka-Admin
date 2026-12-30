// ignore_for_file: unused_field, use_build_context_synchronously, avoid_types_as_parameter_names, curly_braces_in_flow_control_structures, prefer_final_fields, unused_local_variable, unused_import, file_names
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/AccessDeniedWidget.dart';
import '../../Widgets/Permissions.dart';
import '../../main.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/aggregators/aggregator_controls_service.dart';
import '../../services/integrations/rafeeq_delivery_service.dart';
import '../../services/integrations/aggregator_order_integration_service.dart';
import '../../services/wallet/company_wallet_service.dart';
import '../../utils/currency_formatter.dart';
import '../../constants.dart';
import 'components/ServiceWalletPanel.dart';

class AggregatorSettingsScreen extends StatefulWidget {
  const AggregatorSettingsScreen({super.key});

  @override
  State<AggregatorSettingsScreen> createState() => _AggregatorSettingsScreenState();
}

class _AggregatorSettingsScreenState extends State<AggregatorSettingsScreen> {
  final AggregatorService _service = AggregatorService();

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final isAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;
    if (!isAdmin && !userScope.can(Permissions.canManageSettings)) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Aggregator Setup'),
          centerTitle: true,
          backgroundColor: Colors.transparent,
          elevation: 0,
        ),
        body: const Center(
          child: AccessDeniedWidget(permission: 'manage settings / integrations'),
        ),
      );
    }

    return DefaultTabController(
      key: ValueKey(isAdmin),
      length: isAdmin ? 3 : 2,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(kToolbarHeight + 16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                    unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                    tabs: [
                      const Tab(text: 'Qore Delivery'),
                      const Tab(text: 'Order Aggregators'),
                      if (isAdmin) const Tab(text: 'Diagnostics Center'),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        body: TabBarView(
          children: [
            _RafeeqManagementTab(service: _service),
            _OrderAggregatorsTab(service: _service),
            if (isAdmin) _RafeeqDiagnosticsTab(service: _service),
          ],
        ),
      ),
    );
  }
}

class _ConnectionStatusBadge extends StatelessWidget {
  final String status;
  const _ConnectionStatusBadge({required this.status});
  @override
  Widget build(BuildContext context) {
    Color bgColor;
    Color textColor;
    IconData icon;
    String label;
    switch (status) {
      case AggregatorApiConfig.statusConnected:
        bgColor = Colors.green.withValues(alpha: 0.15);
        textColor = Colors.green.shade700;
        icon = Icons.check_circle_rounded;
        label = 'Connected';
        break;
      case AggregatorApiConfig.statusError:
        bgColor = Colors.red.withValues(alpha: 0.15);
        textColor = Colors.red.shade700;
        icon = Icons.error_rounded;
        label = 'Error';
        break;
      case AggregatorApiConfig.statusPolling:
        bgColor = Colors.blue.withValues(alpha: 0.15);
        textColor = Colors.blue.shade700;
        icon = Icons.sync_rounded;
        label = 'Polling';
        break;
      case AggregatorApiConfig.statusNotConfigured:
      default:
        bgColor = Colors.grey.withValues(alpha: 0.15);
        textColor = Colors.grey.shade700;
        icon = Icons.settings_rounded;
        label = 'Not Configured';
        break;
    }
    if (Theme.of(context).brightness == Brightness.dark) {
      switch (status) {
        case AggregatorApiConfig.statusConnected: textColor = Colors.greenAccent; break;
        case AggregatorApiConfig.statusError: textColor = Colors.redAccent; break;
        case AggregatorApiConfig.statusPolling: textColor = Colors.lightBlueAccent; break;
        case AggregatorApiConfig.statusNotConfigured:
        default: textColor = Colors.grey.shade400; break;
      }
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: bgColor, borderRadius: BorderRadius.circular(12)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: textColor),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(color: textColor, fontSize: 11, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _RafeeqManagementTab extends StatefulWidget {
  final AggregatorService service;
  const _RafeeqManagementTab({required this.service});
  @override
  State<_RafeeqManagementTab> createState() => _RafeeqManagementTabState();
}

class _RafeeqManagementTabState extends State<_RafeeqManagementTab> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _baseUrlController;
  late TextEditingController _defaultLocationController;
  late TextEditingController _vehicleChoiceController;
  late TextEditingController _lowBalanceThresholdController;
  late Map<String, TextEditingController> _branchLocationControllers;
  late Map<String, TextEditingController> _branchVehicleControllers;
  late Map<String, String> _branchDispatchModes;
  late Map<String, bool> _branchWalletBillingEnabled;
  
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isTesting = false;
  
  AggregatorConfig? _config;
  late bool _apiEnabled;
  late String _environment;
  late String _dispatchMode;
  late bool _walletBillingEnabled;
  late bool _fallbackEnabled;
  late Map<String, bool> _branchFallback;

  Map<String, dynamic>? _lastHealthCheck;
  List<_BranchOption> _branchOptions = [];

  int _currentStep = 0;
  bool _connectionTested = false;
  bool _credentialsChangedSinceTest = false;

  // API keys management
  final TextEditingController _clientIdController = TextEditingController();
  final TextEditingController _clientSecretController = TextEditingController();
  final TextEditingController _webhookSecretController = TextEditingController();
  bool _isSavingKeys = false;
  bool _isLoadingKeyStatus = false;
  bool _showClientSecret = false;
  bool _showWebhookSecret = false;
  Map<String, dynamic>? _apiKeyStatus;

  @override
  void initState() {
    super.initState();
    _baseUrlController = TextEditingController();
    _defaultLocationController = TextEditingController();
    _vehicleChoiceController = TextEditingController();
    _lowBalanceThresholdController = TextEditingController();
    _branchLocationControllers = {};
    _branchVehicleControllers = {};
    _branchDispatchModes = {};
    _branchWalletBillingEnabled = {};
    
    _baseUrlController.addListener(_onCredentialsChanged);
    _defaultLocationController.addListener(_onCredentialsChanged);
    _vehicleChoiceController.addListener(_onCredentialsChanged);
    _lowBalanceThresholdController.addListener(_onCredentialsChanged);
    
    _loadData();
    _loadApiKeyStatus();
  }

  @override
  void dispose() {
    _baseUrlController.removeListener(_onCredentialsChanged);
    _defaultLocationController.removeListener(_onCredentialsChanged);
    _vehicleChoiceController.removeListener(_onCredentialsChanged);
    _lowBalanceThresholdController.removeListener(_onCredentialsChanged);
    _baseUrlController.dispose();
    _defaultLocationController.dispose();
    _vehicleChoiceController.dispose();
    _lowBalanceThresholdController.dispose();
    _clientIdController.dispose();
    _clientSecretController.dispose();
    _webhookSecretController.dispose();
    for (final c in _branchLocationControllers.values) c.dispose();
    for (final c in _branchVehicleControllers.values) c.dispose();
    super.dispose();
  }

  void _onCredentialsChanged() {
    if (_connectionTested && !_credentialsChangedSinceTest) {
      setState(() {
        _credentialsChangedSinceTest = true;
        _connectionTested = false;
      });
    }
    
    final url = _baseUrlController.text.trim().toLowerCase();
    if (url.contains('qa-api') || url.contains('test')) {
      if (_environment != RafeeqApiIntegrationConfig.qaEnvironment) {
        setState(() => _environment = RafeeqApiIntegrationConfig.qaEnvironment);
      }
    } else {
      if (_environment != RafeeqApiIntegrationConfig.productionEnvironment) {
        setState(() => _environment = RafeeqApiIntegrationConfig.productionEnvironment);
      }
    }
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final configs = await widget.service.getConfigsOnce();
      if (!mounted) return;
      _config = configs.where((c) => c.sourceKey == 'rafeeq').firstOrNull;
      
      final branchFilter = context.read<BranchFilterService>();
      final userScope = context.read<UserScopeService>();
      final branchIds = userScope.isSuperAdmin 
          ? await _loadAllBranchIds()
          : (userScope.branchIds.toSet().toList()..sort());
      
      if (!mounted) return;
      if (branchIds.isNotEmpty) await branchFilter.loadBranchNames(branchIds);
      
      if (!mounted) return;
      _branchOptions = branchIds.map((id) => _BranchOption(id: id, name: branchFilter.getBranchName(id))).toList();

      final apiIntegration = _config?.apiIntegration ?? RafeeqApiIntegrationConfig.disabled();
      _apiEnabled = apiIntegration.enabled;
      _environment = apiIntegration.environment;
      _dispatchMode = apiIntegration.dispatchMode;
      _walletBillingEnabled = apiIntegration.walletBillingEnabled;
      _fallbackEnabled = apiIntegration.fallbackEnabled;
      
      _baseUrlController.text = apiIntegration.baseUrl;
      _defaultLocationController.text = apiIntegration.defaultLocationId;
      _vehicleChoiceController.text = apiIntegration.vehicleChoice.toString();
      _lowBalanceThresholdController.text = apiIntegration.lowBalanceThreshold.toStringAsFixed(2);
      
      // Dispose existing controllers before reallocating to avoid memory leaks
      for (final c in _branchLocationControllers.values) {
        c.dispose();
      }
      for (final c in _branchVehicleControllers.values) {
        c.dispose();
      }

      _branchLocationControllers = {
        for (final branch in _branchOptions)
          branch.id: TextEditingController(text: apiIntegration.branchLocationIds[branch.id] ?? ''),
      };
      _branchVehicleControllers = {
        for (final branch in _branchOptions)
          branch.id: TextEditingController(
            text: apiIntegration.branchVehicleChoices.containsKey(branch.id)
                ? apiIntegration.branchVehicleChoices[branch.id].toString()
                : ''),
      };
      _branchDispatchModes = {
        for (final branch in _branchOptions)
          branch.id: apiIntegration.branchDispatchModes[branch.id] ?? '',
      };
      _branchWalletBillingEnabled = {
        for (final branch in _branchOptions)
          branch.id: apiIntegration.branchWalletBillingEnabled.containsKey(branch.id)
              ? apiIntegration.branchWalletBillingEnabled[branch.id]!
              : apiIntegration.walletBillingEnabled,
      };
      _branchFallback = {
        for (final branch in _branchOptions)
          branch.id: apiIntegration.branchFallback.containsKey(branch.id)
              ? apiIntegration.branchFallback[branch.id]!
              : apiIntegration.fallbackEnabled,
      };
      
      // Setup wizard logic
      if (_apiEnabled && apiIntegration.baseUrl.isNotEmpty) {
        _currentStep = 2;
        _connectionTested = true;
      }
      
      
    } catch (e) {
      debugPrint('Failed to load config: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<List<String>> _loadAllBranchIds() async {
    final snap = await FirebaseFirestore.instance.collection(AppConstants.collectionBranch).get();
    return snap.docs.map((doc) => doc.id).toList()..sort();
  }

  Future<void> _loadApiKeyStatus() async {
    setState(() => _isLoadingKeyStatus = true);
    try {
      final res = await RafeeqDeliveryService().getApiKeyStatus();
      if (mounted) {
        setState(() {
          _apiKeyStatus = res;
          _isLoadingKeyStatus = false;
        });
      }
    } catch (e) {
      debugPrint('Failed to load API key status: $e');
      if (mounted) setState(() => _isLoadingKeyStatus = false);
    }
  }

  Future<void> _saveApiKeys() async {
    final clientId = _clientIdController.text.trim();
    final clientSecret = _clientSecretController.text.trim();
    final webhookSecret = _webhookSecretController.text.trim();

    if (clientId.isEmpty && clientSecret.isEmpty && webhookSecret.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('Please provide at least one key to update'), backgroundColor: Colors.red.shade700));
      }
      return;
    }

    setState(() => _isSavingKeys = true);
    try {
      await RafeeqDeliveryService().setApiKeys(
        clientId: clientId.isNotEmpty ? clientId : null,
        clientSecret: clientSecret.isNotEmpty ? clientSecret : null,
        webhookSecret: webhookSecret.isNotEmpty ? webhookSecret : null,
        allowProduction: _environment == RafeeqApiIntegrationConfig.productionEnvironment ? true : null,
      );
      if (mounted) {
        _clientIdController.clear();
        _clientSecretController.clear();
        _webhookSecretController.clear();
        setState(() {
          _showClientSecret = false;
          _showWebhookSecret = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('API Keys updated successfully'), backgroundColor: Colors.green.shade700));
        _loadApiKeyStatus(); // Refresh status
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Failed to save API keys. Please try again.'));
      }
    } finally {
      if (mounted) setState(() => _isSavingKeys = false);
    }
  }

  String _rafeeqWebhookUrl() {
    final projectId = Firebase.apps.isNotEmpty ? Firebase.app().options.projectId : 'mddprod-2954f';
    return 'https://us-central1-$projectId.cloudfunctions.net/rafeeqWebhook';
  }

  void _generateRafeeqWebhookSecret() {
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    setState(() {
      _webhookSecretController.text = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      _showWebhookSecret = true;
    });
  }

  Future<bool> _saveConfigOnly() async {
    if (!_formKey.currentState!.validate()) return false;
    if (_config == null) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Qore Delivery aggregator configuration not found. Please try refreshing page to seed default config.'),
        );
      }
      return false;
    }
    
    setState(() => _isSaving = true);
    try {
      final branchLocationIds = <String, String>{};
      final branchVehicleChoices = <String, int>{};
      final branchDispatchModes = <String, String>{};
      final branchWalletBillingEnabled = <String, bool>{};
      final branchFallback = <String, bool>{};
      for (final entry in _branchLocationControllers.entries) {
        final val = entry.value.text.trim();
        if (val.isNotEmpty) branchLocationIds[entry.key] = val;
      }
      for (final entry in _branchVehicleControllers.entries) {
        final val = int.tryParse(entry.value.text.trim());
        if (val != null && val > 0) branchVehicleChoices[entry.key] = val;
      }
      for (final entry in _branchDispatchModes.entries) {
        if (entry.value.isNotEmpty) branchDispatchModes[entry.key] = entry.value;
      }
      branchWalletBillingEnabled.addAll(_branchWalletBillingEnabled
          .map((k, v) => MapEntry(k, v)));
      branchFallback.addAll(_branchFallback
          .map((k, v) => MapEntry(k, v)));
      
      final apiIntegration = RafeeqApiIntegrationConfig(
        enabled: _apiEnabled,
        provider: RafeeqApiIntegrationConfig.providerKey,
        environment: _environment,
        baseUrl: _baseUrlController.text.trim().isNotEmpty ? _baseUrlController.text.trim() : RafeeqApiIntegrationConfig.qaBaseUrl,
        defaultLocationId: _defaultLocationController.text.trim().isNotEmpty ? _defaultLocationController.text.trim() : RafeeqApiIntegrationConfig.qaLocationId,
        branchLocationIds: branchLocationIds,
        dispatchMode: _dispatchMode,
        vehicleChoice: int.tryParse(_vehicleChoiceController.text.trim()) ?? 1,
        walletBillingEnabled: _walletBillingEnabled,
        lowBalanceThreshold: double.tryParse(_lowBalanceThresholdController.text.trim()) ?? 50.0,
        branchVehicleChoices: branchVehicleChoices,
        branchDispatchModes: branchDispatchModes,
        branchWalletBillingEnabled: branchWalletBillingEnabled,
        fallbackEnabled: _fallbackEnabled,
        branchFallback: branchFallback,
      );
      
      final nextConfig = _config!.copyWith(
        apiIntegration: apiIntegration,
        isActive: _config!.isActive,
      );
      
      await widget.service.upsertConfig(nextConfig);
      _config = nextConfig;
      return true;
    } catch (e) {
      if (!mounted) return false;
      showAppErrorDialog(context, Exception('Could not save configuration. Please try again.'));
      return false;
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _togglePlatformActive(bool isActive) async {
    if (_config == null) return;
    try {
      final next = _config!.copyWith(isActive: isActive);
      await widget.service.upsertConfig(next);
      setState(() => _config = next);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(isActive ? 'Qore Delivery activated on platform' : 'Qore Delivery disabled on platform'),
            backgroundColor: isActive ? Colors.green.shade700 : Colors.orange.shade700,
          ),
        );
      }
    } catch (e) {
      if (mounted) showAppErrorDialog(context, Exception('Could not update status. Please try again.'));
    }
  }

  Future<void> _testConnection() async {
    final saved = await _saveConfigOnly();
    if (!saved) return;

    setState(() {
      _isTesting = true;
      _credentialsChangedSinceTest = false;
    });
    
    try {
      final result = await RafeeqDeliveryService().healthCheck(pingApi: true);
      if (!mounted) return;
      setState(() {
        _lastHealthCheck = result;
        _connectionTested = result['error'] == null;
      });
      
      if (result['error'] == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('Connection successful'), backgroundColor: Colors.green.shade700));
        if (_currentStep == 1) setState(() => _currentStep = 2);
      } else {
        throw Exception(result['error']);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _lastHealthCheck = {'error': e.toString()};
      });
      showAppErrorDialog(context, Exception('Connection test failed. Please verify settings and retry.'));
    } finally {
      if (mounted) setState(() => _isTesting = false);
    }
  }

  Future<void> _saveAndActivate() async {
    if (!_connectionTested || _credentialsChangedSinceTest) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('Test connection first after changing credentials'), backgroundColor: Colors.red.shade700));
      return;
    }
    final saved = await _saveConfigOnly();
    if (saved && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: const Text('Qore settings activated'), backgroundColor: Colors.green.shade700));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final effectiveBranchId = branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    
    final hasError = _lastHealthCheck?['error'] != null;
    final pingMap = _lastHealthCheck?['ping'] is Map ? _lastHealthCheck!['ping'] as Map : {};
    final secretsMap = _lastHealthCheck?['config'] is Map && (_lastHealthCheck!['config'] as Map)['secrets'] is Map
        ? (_lastHealthCheck!['config'] as Map)['secrets'] as Map
        : {};
    final isConnected = _lastHealthCheck != null && !hasError && pingMap['latencyMs'] != null;

    final isPlatformActive = _config?.isActive ?? true;
    
    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Platform Status Card
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: BoxDecoration(
                color: isPlatformActive ? Colors.green.withValues(alpha: 0.08) : Colors.grey.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: isPlatformActive ? Colors.green.withValues(alpha: 0.3) : Colors.grey.shade400),
              ),
              child: Row(
                children: [
                  Icon(
                    isPlatformActive ? Icons.check_circle_rounded : Icons.pause_circle_filled_rounded,
                    color: isPlatformActive ? Colors.green.shade700 : Colors.grey.shade600,
                    size: 24,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isPlatformActive ? 'Qore Delivery Active on Platform' : 'Qore Delivery Disabled',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: isPlatformActive ? Colors.green.shade800 : Colors.grey.shade800,
                          ),
                        ),
                        Text(
                          isPlatformActive
                              ? 'Rafeeq/Qore is available as a delivery provider option in POS & online orders.'
                              : 'Qore delivery options are hidden across POS and checkout.',
                          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: isPlatformActive,
                    onChanged: (val) => _togglePlatformActive(val),
                    activeThumbColor: Colors.white,
                    activeTrackColor: Colors.green.shade700,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            ServiceWalletPanel(branchId: effectiveBranchId),
            const SizedBox(height: 32),
            
            Text('Qore Delivery Setup', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: theme.colorScheme.primary)),
            const SizedBox(height: 24),
            
            Stepper(
              physics: const NeverScrollableScrollPhysics(),
              currentStep: _currentStep,
              onStepTapped: (step) {
                if (step == 2 && !_connectionTested) return;
                setState(() => _currentStep = step);
              },
              onStepContinue: () {
                if (_currentStep == 0) {
                  if (_formKey.currentState!.validate()) {
                    setState(() => _currentStep = 1);
                  }
                } else if (_currentStep == 1) {
                  _testConnection();
                } else if (_currentStep == 2) {
                  _saveAndActivate();
                }
              },
              onStepCancel: () {
                if (_currentStep > 0) setState(() => _currentStep -= 1);
              },
              controlsBuilder: (context, details) {
                if (_currentStep == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: ElevatedButton(onPressed: details.onStepContinue, child: const Text('Next')),
                  );
                } else if (_currentStep == 1) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Row(
                      children: [
                        ElevatedButton.icon(
                          onPressed: _isTesting ? null : details.onStepContinue,
                          icon: _isTesting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.wifi_tethering),
                          label: Text(_isTesting ? 'Testing...' : 'Test Connection'),
                        ),
                        const SizedBox(width: 12),
                        TextButton(onPressed: details.onStepCancel, child: const Text('Back')),
                      ],
                    ),
                  );
                } else {
                  final canSave = !_credentialsChangedSinceTest && _connectionTested;
                  return Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Row(
                      children: [
                        ElevatedButton.icon(
                          onPressed: canSave ? _saveAndActivate : null,
                          icon: const Icon(Icons.check_circle_rounded),
                          label: const Text('Activate'),
                        ),
                        const SizedBox(width: 12),
                        TextButton(onPressed: details.onStepCancel, child: const Text('Back')),
                      ],
                    ),
                  );
                }
              },
              steps: [
                Step(
                  title: const Text('API Configuration & Credentials', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  isActive: _currentStep >= 0,
                  state: _currentStep > 0 ? StepState.complete : StepState.indexed,
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Environment Badge & Prod Warning
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: _environment == 'production' ? Colors.orange.withValues(alpha: 0.15) : primary.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Environment: ${_environment.toUpperCase()}',
                              style: TextStyle(
                                color: _environment == 'production' ? Colors.orange.shade800 : primary,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_environment == 'production') ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.amber.shade50,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.amber.shade400),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.warning_amber_rounded, color: Colors.amber.shade900),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Production Mode: Ensure RAFEEQ_ALLOW_PRODUCTION=true is set in your Cloud Functions environment before going live.',
                                  style: TextStyle(color: Colors.amber.shade900, fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),

                      // API Credentials Panel
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: theme.dividerColor),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.security_rounded, size: 20, color: primary),
                                const SizedBox(width: 8),
                                const Text(
                                  'API Credentials',
                                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                                if (_isLoadingKeyStatus)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 12),
                                    child: SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            
                            // Status indicators based on the async status
                            if (_apiKeyStatus != null) ...[
                              Builder(builder: (context) {
                                final effective = _apiKeyStatus!['effective'] as Map? ?? {};
                                final isComplete = effective['isComplete'] == true;
                                final source = effective['source']?.toString() ?? 'unknown';
                                final firestoreUi = _apiKeyStatus!['firestoreUi'] as Map? ?? {};
                                
                                String statusText = 'Keys missing';
                                if (isComplete) {
                                  if (source == 'secret_manager') {
                                    statusText = 'Loaded securely from Secret Manager';
                                  } else if (source == 'firestore_ui' || source == 'firestore_ui_partial') {
                                    statusText = 'Loaded from UI configuration';
                                  } else {
                                    statusText = 'Configured ($source)';
                                  }
                                }

                                return Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  margin: const EdgeInsets.only(bottom: 16),
                                  decoration: BoxDecoration(
                                    color: isComplete ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: isComplete ? Colors.green.shade300 : Colors.red.shade300,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        isComplete ? Icons.check_circle : Icons.error_outline,
                                        size: 16,
                                        color: isComplete ? Colors.green.shade700 : Colors.red.shade700,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              statusText,
                                              style: TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                                color: isComplete ? Colors.green.shade800 : Colors.red.shade800,
                                              ),
                                            ),
                                            if (firestoreUi['clientIdPreview'] != null)
                                              Text(
                                                'Client ID ends in: ${firestoreUi['clientIdPreview']}',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: isComplete ? Colors.green.shade900 : Colors.red.shade900,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                            ],

                            const SizedBox(height: 8),
                            const Text(
                              'Update Credentials (Optional)',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Enter new keys below to update them. Leave blank to keep current keys.',
                              style: TextStyle(fontSize: 12, color: theme.textTheme.bodySmall?.color),
                            ),
                            const SizedBox(height: 12),
                            
                            // Client ID Input
                            TextFormField(
                              controller: _clientIdController,
                              decoration: const InputDecoration(
                                labelText: 'New Client ID',
                                prefixIcon: Icon(Icons.badge_outlined),
                                hintText: 'Leave blank to keep existing',
                              ),
                            ),
                            const SizedBox(height: 12),
                            
                            // Client Secret Input
                            TextFormField(
                              controller: _clientSecretController,
                              obscureText: !_showClientSecret,
                              decoration: InputDecoration(
                                labelText: 'New Client Secret',
                                prefixIcon: const Icon(Icons.password_rounded),
                                hintText: 'Leave blank to keep existing',
                                suffixIcon: IconButton(
                                  icon: Icon(_showClientSecret ? Icons.visibility_off : Icons.visibility),
                                  onPressed: () => setState(() => _showClientSecret = !_showClientSecret),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),

                            // Webhook Secret Input
                            TextFormField(
                              controller: _webhookSecretController,
                              obscureText: !_showWebhookSecret,
                              decoration: InputDecoration(
                                labelText: 'Webhook Secret (HMAC-SHA256 / Bearer)',
                                prefixIcon: const Icon(Icons.verified_user_outlined),
                                hintText: (_apiKeyStatus?['firestoreUi']?['webhookSecretPreview'] != null)
                                    ? 'Saved (${_apiKeyStatus!['firestoreUi']['webhookSecretPreview']})'
                                    : 'Paste or generate webhook secret',
                                suffixIcon: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.auto_fix_high_rounded),
                                      tooltip: 'Generate Secure Secret',
                                      onPressed: _generateRafeeqWebhookSecret,
                                    ),
                                    IconButton(
                                      icon: Icon(_showWebhookSecret ? Icons.visibility_off : Icons.visibility),
                                      onPressed: () => setState(() => _showWebhookSecret = !_showWebhookSecret),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surface,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: theme.dividerColor),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: SelectableText(
                                      'Webhook URL: ${_rafeeqWebhookUrl()}',
                                      style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.copy_rounded, size: 18),
                                    tooltip: 'Copy Rafeeq Webhook URL',
                                    onPressed: () {
                                      Clipboard.setData(ClipboardData(text: _rafeeqWebhookUrl()));
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(content: Text('Rafeeq Webhook URL copied to clipboard')),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                            
                            // Save Button
                            Align(
                              alignment: Alignment.centerRight,
                              child: FilledButton.icon(
                                onPressed: _isSavingKeys ? null : _saveApiKeys,
                                icon: _isSavingKeys
                                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                    : const Icon(Icons.save_rounded, size: 18),
                                label: Text(_isSavingKeys ? 'Saving...' : 'Save Keys'),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),

                      TextFormField(
                        controller: _baseUrlController,
                        decoration: const InputDecoration(labelText: 'Base URL', prefixIcon: Icon(Icons.link_rounded)),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _defaultLocationController,
                              decoration: const InputDecoration(labelText: 'Default location ID', prefixIcon: Icon(Icons.store_mall_directory_outlined)),
                              validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: TextFormField(
                              controller: _vehicleChoiceController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Vehicle choice', prefixIcon: Icon(Icons.two_wheeler_rounded)),
                              validator: (v) => int.tryParse((v ?? '').trim()) == null ? 'Must be a number (e.g. 1)' : null,
                            ),
                          ),
                        ],
                      ),
                      if (_branchOptions.isNotEmpty) ...[
                        const SizedBox(height: 28),
                        const Divider(),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Icon(Icons.store_rounded, size: 18, color: primary),
                            const SizedBox(width: 8),
                            const Text(
                              'Per-Branch Configuration',
                              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Each branch can have its own Rafeeq location ID, vehicle type, and dispatch mode. Leave a field blank to use the global default above.',
                          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                        ),
                        const SizedBox(height: 16),
                        for (final branch in _branchOptions)
                          _BranchConfigCard(
                            branch: branch,
                            locationController: _branchLocationControllers[branch.id]!,
                            vehicleController: _branchVehicleControllers[branch.id]!,
                            dispatchMode: _branchDispatchModes[branch.id] ?? '',
                            walletBillingEnabled: _branchWalletBillingEnabled[branch.id] ?? _walletBillingEnabled,
                            fallbackEnabled: _branchFallback[branch.id] ?? _fallbackEnabled,
                            onDispatchModeChanged: (val) => setState(() => _branchDispatchModes[branch.id] = val),
                            onWalletBillingChanged: (val) => setState(() => _branchWalletBillingEnabled[branch.id] = val),
                            onFallbackChanged: (val) => setState(() => _branchFallback[branch.id] = val),
                          ),
                      ],
                    ],
                  ),
                ),
                Step(
                  title: const Text('Test Connection', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  isActive: _currentStep >= 1,
                  state: _connectionTested && !_credentialsChangedSinceTest ? StepState.complete : StepState.indexed,
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('We need to verify your credentials before proceeding.'),
                      if (_lastHealthCheck != null) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: isConnected ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: isConnected ? Colors.green : Colors.red),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(isConnected ? Icons.check_circle : Icons.error, color: isConnected ? Colors.green : Colors.red),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      isConnected ? 'Connected (${pingMap['latencyMs']}ms)' : 'Failed: ${_lastHealthCheck!['error']}',
                                      style: TextStyle(color: isConnected ? Colors.green.shade700 : Colors.red.shade700, fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                ],
                              ),
                              if (secretsMap.isNotEmpty) ...[
                                const Divider(height: 20),
                                Row(
                                  children: [
                                    Text('Secrets status: ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: theme.textTheme.bodySmall?.color)),
                                    Icon(
                                      secretsMap['isComplete'] == true ? Icons.check_circle_outline : Icons.error_outline,
                                      size: 14,
                                      color: secretsMap['isComplete'] == true ? Colors.green : Colors.red,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      secretsMap['isComplete'] == true ? 'Complete' : 'Incomplete (Missing Client ID / Secret)',
                                      style: TextStyle(fontSize: 12, color: secretsMap['isComplete'] == true ? Colors.green.shade700 : Colors.red.shade700),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      if (_credentialsChangedSinceTest) ...[
                        const SizedBox(height: 16),
                        Text('Credentials changed. Please test again.', style: TextStyle(color: Colors.orange.shade700, fontWeight: FontWeight.bold)),
                      ]
                    ],
                  ),
                ),

                Step(
                  title: const Text('Dispatch & Wallet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  isActive: _currentStep >= 2,
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        value: _apiEnabled,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Enable Qore API'),
                        subtitle: const Text('Allow system to automatically or manually create deliveries.'),
                        onChanged: (val) => setState(() => _apiEnabled = val),
                      ),
                      const SizedBox(height: 12),
                      SwitchListTile(
                        value: _fallbackEnabled,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Enable Last Mile Overflow'),
                        subtitle: const Text('Automatically dispatch orders to Rafeeq Last Mile when own fleet riders are unavailable.'),
                        onChanged: (val) => setState(() => _fallbackEnabled = val),
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        value: _dispatchMode,
                        decoration: const InputDecoration(labelText: 'Dispatch mode', prefixIcon: Icon(Icons.send_time_extension_outlined)),
                        items: const [
                          DropdownMenuItem(value: 'manual', child: Text('Manual')),
                          DropdownMenuItem(value: 'on_prepared', child: Text('Auto on prepared')),
                        ],
                        onChanged: (value) {
                          if (value != null) setState(() => _dispatchMode = value);
                        },
                      ),
                      const SizedBox(height: 24),
                      const Text('Wallet Configuration', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        value: _walletBillingEnabled,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Wallet Billing'),
                        subtitle: const Text('Deduct delivery fees automatically from company wallet per order.'),
                        onChanged: (val) => setState(() => _walletBillingEnabled = val),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _lowBalanceThresholdController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Low balance alert threshold (QAR)', prefixIcon: Icon(Icons.warning_amber_rounded)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BranchOption {
  final String id;
  final String name;
  const _BranchOption({required this.id, required this.name});
}

class _BranchConfigCard extends StatelessWidget {
  final _BranchOption branch;
  final TextEditingController locationController;
  final TextEditingController vehicleController;
  final String dispatchMode;
  final bool walletBillingEnabled;
  final bool fallbackEnabled;
  final ValueChanged<String> onDispatchModeChanged;
  final ValueChanged<bool> onWalletBillingChanged;
  final ValueChanged<bool> onFallbackChanged;

  const _BranchConfigCard({
    required this.branch,
    required this.locationController,
    required this.vehicleController,
    required this.dispatchMode,
    required this.walletBillingEnabled,
    required this.fallbackEnabled,
    required this.onDispatchModeChanged,
    required this.onWalletBillingChanged,
    required this.onFallbackChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(14),
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Branch header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: primary.withValues(alpha: 0.08),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
            ),
            child: Row(
              children: [
                Icon(Icons.store_rounded, size: 16, color: primary),
                const SizedBox(width: 8),
                Text(
                  branch.name,
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: primary),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Location ID
                TextFormField(
                  controller: locationController,
                  decoration: const InputDecoration(
                    labelText: 'Rafeeq Location ID',
                    hintText: 'Leave blank to use global default',
                    prefixIcon: Icon(Icons.location_on_outlined),
                    helperText: 'The location_id Rafeeq assigned for this branch',
                  ),
                ),
                const SizedBox(height: 12),
                // Vehicle Choice + Dispatch Mode side-by-side
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: vehicleController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Vehicle Choice',
                          hintText: 'e.g. 1 (default)',
                          prefixIcon: Icon(Icons.two_wheeler_rounded),
                          helperText: 'Overrides global vehicle setting',
                        ),
                        validator: (v) {
                          if ((v ?? '').trim().isEmpty) return null; // blank = use default
                          return int.tryParse(v!.trim()) == null ? 'Must be a number' : null;
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: (dispatchMode == 'manual' || dispatchMode == 'on_prepared')
                            ? dispatchMode
                            : null,
                        decoration: const InputDecoration(
                          labelText: 'Dispatch Mode',
                          prefixIcon: Icon(Icons.send_time_extension_outlined),
                          helperText: 'Overrides global dispatch setting',
                        ),
                        hint: const Text('Use global default'),
                        items: const [
                          DropdownMenuItem(value: 'manual', child: Text('Manual')),
                          DropdownMenuItem(value: 'on_prepared', child: Text('Auto on prepared')),
                        ],
                        onChanged: (val) => onDispatchModeChanged(val ?? ''),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // Overflow toggle
                SwitchListTile(
                  value: fallbackEnabled,
                  contentPadding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  title: const Text('Last Mile Overflow for this branch'),
                  subtitle: const Text('Use Rafeeq as overflow when own fleet is exhausted'),
                  onChanged: onFallbackChanged,
                ),
                const SizedBox(height: 4),
                // Wallet billing toggle
                SwitchListTile(
                  value: walletBillingEnabled,
                  contentPadding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  title: const Text('Wallet Billing for this branch'),
                  subtitle: const Text('Deduct delivery fees from wallet per order'),
                  onChanged: onWalletBillingChanged,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}



class _OrderAggregatorsTab extends StatefulWidget {
  final AggregatorService service;
  const _OrderAggregatorsTab({required this.service});

  @override
  State<_OrderAggregatorsTab> createState() => _OrderAggregatorsTabState();
}

class _OrderAggregatorsTabState extends State<_OrderAggregatorsTab> {
  AggregatorConfig? _selectedConfig;
  List<_BranchOption> _branchOptions = [];

  @override
  void initState() {
    super.initState();
    _loadBranches();
  }

  Future<void> _loadBranches() async {
    try {
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final branchIds = userScope.isSuperAdmin 
          ? await _loadAllBranchIds()
          : (userScope.branchIds.toSet().toList()..sort());
      
      if (!mounted) return;
      if (branchIds.isNotEmpty) await branchFilter.loadBranchNames(branchIds);
      if (!mounted) return;
      setState(() {
        _branchOptions = branchIds.map((id) => _BranchOption(id: id, name: branchFilter.getBranchName(id))).toList();
      });
    } catch (e) {
      debugPrint('Failed to load branches in OrderAggregatorsTab: $e');
    }
  }

  Future<List<String>> _loadAllBranchIds() async {
    final snap = await FirebaseFirestore.instance.collection(AppConstants.collectionBranch).get();
    return snap.docs.map((doc) => doc.id).toList()..sort();
  }

  Future<void> _toggleAggregator(BuildContext context, AggregatorConfig config, bool enabled) async {
    try {
      await widget.service.upsertConfig(config.copyWith(isActive: enabled));
    } catch (e) {
      showAppErrorDialog(context, Exception('Could not update aggregator. Please try again.'));
    }
  }

  Future<void> _deleteAggregator(BuildContext context, AggregatorConfig config) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(config.isBuiltIn ? 'Disable Aggregator' : 'Delete Aggregator'),
        content: Text(config.isBuiltIn ? '${config.name} is a built-in source. It will be disabled, not deleted.' : 'Delete ${config.name}? Existing orders keep their saved deductions.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), style: ElevatedButton.styleFrom(backgroundColor: Colors.red), child: Text(config.isBuiltIn ? 'Disable' : 'Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.service.deleteConfig(config);
      setState(() => _selectedConfig = null);
    } catch (e) {
      showAppErrorDialog(context, Exception('Could not remove aggregator. Please try again.'));
    }
  }

  Future<void> _forceSync(BuildContext context, AggregatorConfig config) async {
    try {
      final integration = AggregatorOrderIntegrationService();
      final res = await integration.forceSync(config.id);
      if (!context.mounted) return;
      final success = res['success'] == true;
      if (success) {
        final fetched = res['fetched'] ?? 0;
        final ingested = res['ingested'] ?? 0;
        final accepted = res['accepted'] ?? 0;
        final skipped = res['skipped'] ?? 0;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${config.name} sync done: $fetched fetched, $ingested new, $accepted auto-accepted, $skipped skipped',
            ),
            backgroundColor: Colors.green.shade700,
          ),
        );
      } else {
        final reason = (res['reason'] ?? res['message'] ?? res['error'] ?? 'Unknown error').toString();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${config.name} sync skipped: $reason'),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      showAppErrorDialog(context, Exception('Force sync failed for ${config.name}: $e'));
    }
  }

  Future<void> _openAddAggregatorDialog(BuildContext context, List<AggregatorConfig> existing) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _NewAggregatorDialog(
        existingAggregators: existing,
        branchOptions: _branchOptions,
        onSave: (next) async {
          await widget.service.upsertConfig(next);
          setState(() => _selectedConfig = next);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;

    return StreamBuilder<List<AggregatorConfig>>(
      stream: widget.service.streamConfigs(),
      builder: (context, snapshot) {
        final allAggregators = snapshot.data ?? const <AggregatorConfig>[];
        final aggregators = allAggregators.where((a) => a.sourceKey != 'rafeeq').toList();
        final activeCount = aggregators.where((a) => a.isActive).length;
        final avgCommission = activeCount == 0 
            ? 0.0 
            : aggregators.where((a) => a.isActive).fold<double>(0, (sum, a) => sum + a.commissionPercent) / activeCount;
        final branchOverrideCount = aggregators.fold<int>(0, (sum, a) => sum + a.branchRates.length);

        if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
          return Center(child: CircularProgressIndicator(color: primary));
        }

        AggregatorConfig? selected;
        if (_selectedConfig != null) {
          final found = aggregators.where((a) => a.id == _selectedConfig!.id).firstOrNull;
          if (found != null) {
            selected = found;
          } else {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _selectedConfig != null) {
                setState(() => _selectedConfig = null);
              }
            });
          }
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final isLargeScreen = constraints.maxWidth > 900;
            
            final toolbar = _buildToolbar(
              context: context,
              primary: primary,
              isDark: isDark,
              activeCount: activeCount,
              avgCommission: avgCommission,
              branchOverrideCount: branchOverrideCount,
              aggregators: aggregators,
            );

            if (aggregators.isEmpty) {
              return CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(child: toolbar),
                  SliverFillRemaining(hasScrollBody: false, child: _buildEmptyState(context, primary)),
                ],
              );
            }

            final listWidget = _buildListPanel(context, aggregators, selected);

            if (isLargeScreen) {
              return Column(
                children: [
                  toolbar,
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 2,
                            child: listWidget,
                          ),
                          const SizedBox(width: 24),
                          Expanded(
                            flex: 3,
                            child: selected != null
                                ? _AggregatorSetupPanel(
                                    key: ValueKey('setup-${selected.id}'),
                                    config: selected,
                                    branchOptions: _branchOptions,
                                    onSave: (next) async {
                                      await widget.service.upsertConfig(next);
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('${next.name} configurations updated'), backgroundColor: Colors.green.shade700)
                                      );
                                    },
                                    onCancel: () => setState(() => _selectedConfig = null),
                                    onDelete: () => _deleteAggregator(context, selected!),
                                    onForceSync: () => _forceSync(context, selected!),
                                  )
                                : _buildSelectionPlaceholder(context, theme),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }

            // Mobile/Tablet Single Column Wizard Navigation
            if (selected != null) {
              return Column(
                children: [
                  AppBar(
                    leading: IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => setState(() => _selectedConfig = null),
                    ),
                    title: Text('Configure ${selected.name}'),
                    backgroundColor: Colors.transparent,
                    elevation: 0,
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: _AggregatorSetupPanel(
                        key: ValueKey('setup-${selected.id}'),
                        config: selected,
                        branchOptions: _branchOptions,
                        onSave: (next) async {
                          await widget.service.upsertConfig(next);
                          setState(() => _selectedConfig = null);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('${next.name} configurations updated'), backgroundColor: Colors.green.shade700)
                          );
                        },
                        onCancel: () => setState(() => _selectedConfig = null),
                        onDelete: () => _deleteAggregator(context, selected!),
                        onForceSync: () => _forceSync(context, selected!),
                      ),
                    ),
                  ),
                ],
              );
            }

            return CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: toolbar),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _AggregatorCard(
                            config: aggregators[index],
                            isSelected: false,
                            onEdit: () => setState(() => _selectedConfig = aggregators[index]),
                            onToggle: (enabled) => _toggleAggregator(context, aggregators[index], enabled),
                            onDelete: () => _deleteAggregator(context, aggregators[index]),
                            onForceSync: () => _forceSync(context, aggregators[index]),
                          ),
                        );
                      },
                      childCount: aggregators.length,
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildListPanel(BuildContext context, List<AggregatorConfig> aggregators, AggregatorConfig? selected) {
    return ListView.builder(
      itemCount: aggregators.length,
      itemBuilder: (context, index) {
        final config = aggregators[index];
        final isSelected = selected?.id == config.id;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _AggregatorCard(
            config: config,
            isSelected: isSelected,
            onEdit: () => setState(() => _selectedConfig = config),
            onToggle: (enabled) => _toggleAggregator(context, config, enabled),
            onDelete: () => _deleteAggregator(context, config),
            onForceSync: () => _forceSync(context, config),
          ),
        );
      },
    );
  }

  Widget _buildSelectionPlaceholder(BuildContext context, ThemeData theme) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.dividerColor),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.hub_outlined, size: 64, color: theme.colorScheme.primary.withValues(alpha: 0.25)),
            const SizedBox(height: 16),
            Text(
              'Select an aggregator to configure API credentials and branch parameters',
              style: TextStyle(color: theme.textTheme.bodyMedium?.color, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbar({required BuildContext context, required Color primary, required bool isDark, required int activeCount, required double avgCommission, required int branchOverrideCount, required List<AggregatorConfig> aggregators}) {
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final border = isDark ? const Color(0xFF3C4043).withValues(alpha: 0.45) : Colors.black.withValues(alpha: 0.06);
    final projectId = Firebase.app().options.projectId;

    final userScope = context.read<UserScopeService>();
    final showWebhook = userScope.isSuperAdmin || userScope.isDevAdmin;

    return Column(
      children: [
        if (projectId.isNotEmpty && showWebhook)
          Container(
            margin: const EdgeInsets.fromLTRB(28, 28, 28, 0),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: primary.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(16), border: Border.all(color: primary.withValues(alpha: 0.2))),
            child: Row(
              children: [
                Icon(Icons.webhook_rounded, color: primary),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Aggregator Webhook URL', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      const SizedBox(height: 4),
                      Text('Configure your aggregator portals to push orders to this URL:', style: TextStyle(fontSize: 13, color: Theme.of(context).textTheme.bodySmall?.color)),
                      const SizedBox(height: 8),
                      SelectableText(
                        'https://us-central1-$projectId.cloudfunctions.net/aggregatorWebhookReceiver?source={sourceKey}',
                        style: TextStyle(fontFamily: 'monospace', fontSize: 13, color: primary, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        Container(
          margin: const EdgeInsets.fromLTRB(28, 28, 28, 16),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: cardBg, borderRadius: BorderRadius.circular(18), border: Border.all(color: border)),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _MetricPill(icon: Icons.hub_outlined, label: 'Active aggregators', value: activeCount.toString(), color: primary),
              _MetricPill(icon: Icons.percent_rounded, label: 'Avg commission', value: '${avgCommission.toStringAsFixed(1)}%', color: Colors.orange),
              _MetricPill(icon: Icons.delivery_dining_rounded, label: 'Rider costing', value: 'Per delivery', color: Colors.teal),
              _MetricPill(icon: Icons.account_tree_outlined, label: 'Branch overrides', value: branchOverrideCount.toString(), color: Colors.indigo),
              ElevatedButton.icon(
                onPressed: () => _openAddAggregatorDialog(context, aggregators),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Add Aggregator'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: primary, 
                  foregroundColor: Colors.white, 
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14), 
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(BuildContext context, Color primary) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.hub_outlined, size: 56, color: primary.withValues(alpha: 0.35)),
          const SizedBox(height: 16),
          Text('No order aggregators configured', style: TextStyle(color: Theme.of(context).textTheme.bodyLarge?.color, fontWeight: FontWeight.w800, fontSize: 18)),
          const SizedBox(height: 8),
          Text('Add Keeta, Snoonu, or Talabat to manage API connections.', style: TextStyle(color: Theme.of(context).textTheme.bodySmall?.color)),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: () => _openAddAggregatorDialog(context, const []),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add Aggregator'),
          ),
        ],
      ),
    );
  }
}

class _MetricPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;
  const _MetricPill({required this.icon, required this.label, required this.value, required this.color});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: TextStyle(color: color.withValues(alpha: 0.8), fontSize: 11, fontWeight: FontWeight.w600)),
              Text(value, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w800)),
            ],
          ),
        ],
      ),
    );
  }
}

class _AggregatorCard extends StatelessWidget {
  final AggregatorConfig config;
  final bool isSelected;
  final VoidCallback onEdit;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;
  final VoidCallback onForceSync;

  const _AggregatorCard({
    required this.config,
    required this.isSelected,
    required this.onEdit,
    required this.onToggle,
    required this.onDelete,
    required this.onForceSync,
  });

  static String _formatTimeAgo(DateTime? dateTime) {
    if (dateTime == null) return 'Never';
    final diff = DateTime.now().difference(dateTime);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  Widget _buildLogo(AggregatorConfig config, double size) {
    String? assetPath;
    if (config.sourceKey == 'snoonu') assetPath = 'assets/snoonu_logo.png';
    else if (config.sourceKey == 'talabat') assetPath = 'assets/talabat_logo.png';
    else if (config.sourceKey == 'keeta') assetPath = 'assets/keeta_logo.png';
    else if (config.sourceKey == 'rafeeq') assetPath = 'assets/rafeeq_logo.png';
    
    if (assetPath != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.25),
        child: Image.asset(assetPath, width: size, height: size, fit: BoxFit.cover),
      );
    }
    
    final logoUrl = config.logoUrl.trim();
    if (logoUrl.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.25),
        child: logoUrl.startsWith('http')
            ? Image.network(logoUrl, width: size, height: size, fit: BoxFit.cover)
            : Image.asset(logoUrl, width: size, height: size, fit: BoxFit.cover),
      );
    }
    
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.blueGrey.shade100,
        borderRadius: BorderRadius.circular(size * 0.25),
      ),
      child: const Icon(Icons.hub_outlined, color: Colors.blueGrey),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final cardBg = theme.colorScheme.surface;
    final border = isSelected ? primary.withValues(alpha: 0.8) : theme.dividerColor;
    final hasBranches = config.branchRates.isNotEmpty;
    final rMode = config.riderMode == AggregatorService.riderModeOwn ? 'Own Rider' : 'Aggregator Rider';
    final double pct = config.commissionPercent;
    final double fixed = config.commissionPerOrder;
    final String commissionLabel = (pct == 0 && fixed == 0)
        ? 'Commission: Not set'
        : '${pct.toStringAsFixed(1)}%${fixed > 0 ? ' + QAR ${fixed.toStringAsFixed(2)}' : ''}';

    final isApiEnabled = config.orderApiConfig?.enabled ?? false;

    return Container(
      decoration: BoxDecoration(
        color: cardBg, 
        borderRadius: BorderRadius.circular(16), 
        border: Border.all(color: border, width: isSelected ? 2 : 1),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onEdit,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Switch(value: config.isActive, onChanged: onToggle),
                const SizedBox(width: 12),
                _buildLogo(config, 48),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(config.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16), maxLines: 1, overflow: TextOverflow.ellipsis)),
                          const SizedBox(width: 8),
                          if (isApiEnabled)
                            _ConnectionStatusBadge(status: config.orderApiConfig?.connectionStatus ?? AggregatorApiConfig.statusNotConfigured)
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(color: Colors.grey.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
                              child: Text('API Offline', style: TextStyle(color: Colors.grey.shade600, fontSize: 10, fontWeight: FontWeight.bold)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          _buildChip(theme, Icons.percent, commissionLabel, Colors.orange),
                          _buildChip(theme, Icons.two_wheeler_rounded, rMode, Colors.teal),
                          if (hasBranches) _buildChip(theme, Icons.store, '${config.branchRates.length} override branches', Colors.indigo),
                        ],
                      ),
                      if (config.orderApiConfig?.lastError != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Error: ${config.orderApiConfig?.lastError ?? 'Unknown error'}',
                          style: TextStyle(color: Colors.red.shade700, fontSize: 12, fontWeight: FontWeight.w600),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (config.orderApiConfig?.lastPolledAt != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Last synced: ${_formatTimeAgo(config.orderApiConfig!.lastPolledAt)}',
                          style: TextStyle(color: theme.textTheme.bodySmall?.color, fontSize: 11),
                        ),
                      ],
                    ],
                  ),
                ),
                Tooltip(
                  message: isApiEnabled 
                      ? 'Force Sync Orders' 
                      : 'API Sync Disabled (Configure and enable API integration first)',
                  child: IconButton(
                    onPressed: isApiEnabled ? onForceSync : null, 
                    icon: const Icon(Icons.sync_rounded), 
                  ),
                ),
                IconButton(onPressed: onEdit, icon: const Icon(Icons.edit_rounded), tooltip: 'Edit'),
                IconButton(onPressed: onDelete, icon: Icon(Icons.delete_outline_rounded, color: Colors.red.shade400), tooltip: 'Delete'),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChip(ThemeData theme, IconData icon, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
        ],
      ),
    );
  }
}

class _AggregatorSetupPanel extends StatefulWidget {
  final AggregatorConfig config;
  final List<_BranchOption> branchOptions;
  final Future<void> Function(AggregatorConfig) onSave;
  final VoidCallback onCancel;
  final VoidCallback onDelete;
  final VoidCallback onForceSync;

  const _AggregatorSetupPanel({
    super.key,
    required this.config,
    required this.branchOptions,
    required this.onSave,
    required this.onCancel,
    required this.onDelete,
    required this.onForceSync,
  });

  @override
  State<_AggregatorSetupPanel> createState() => _AggregatorSetupPanelState();
}

class _AggregatorSetupPanelState extends State<_AggregatorSetupPanel> {
  final _formKey = GlobalKey<FormState>();
  int _activeStep = 0;

  late TextEditingController _nameCtrl;
  late TextEditingController _sourceCtrl;
  late TextEditingController _commPctCtrl;
  late TextEditingController _commFixCtrl;
  late TextEditingController _riderRateCtrl;
  late String _riderMode;
  late bool _apiEnabled;
  late TextEditingController _apiKeyCtrl;
  late TextEditingController _apiSecretCtrl;
  late TextEditingController _storeIdCtrl;
  late TextEditingController _chainIdCtrl;
  late TextEditingController _webhookSecretCtrl;
  late TextEditingController _orderBaseUrlCtrl;
  late TextEditingController _authPathCtrl;
  late TextEditingController _ordersPathCtrl;
  late TextEditingController _statusPathCtrl;
  late double _pollingInterval;
  late String _orderEnv;
  late String _authMode;
  late String _apiProfile;
  late String _authHeaderMode;
  late String _acceptMethod;
  late String _defaultBranchId;
  late bool _autoAccept;
  bool _apiKeyCleared = false;
  bool _apiSecretCleared = false;
  bool _webhookSecretCleared = false;

  Map<String, AggregatorBranchRate> _branchRates = {};
  Map<String, TextEditingController> _branchStoreIdCtrls = {};
  Map<String, TextEditingController> _branchCommPctCtrls = {};
  Map<String, TextEditingController> _branchCommFixCtrls = {};

  bool _isSaving = false;
  bool _isTesting = false;
  Map<String, dynamic>? _lastTestResult;
  bool _showApiKey = false;
  bool _showApiSecret = false;
  bool _showWebhookSecret = false;
  bool _credentialsChangedSinceTest = false;
  bool _connectionTested = false;

  @override
  void initState() {
    super.initState();
    final c = widget.config;
    _nameCtrl = TextEditingController(text: c.name);
    _sourceCtrl = TextEditingController(text: c.sourceKey);
    _commPctCtrl = TextEditingController(text: c.commissionPercent.toString());
    _commFixCtrl = TextEditingController(text: c.commissionPerOrder.toString());
    _riderRateCtrl = TextEditingController(text: c.riderRatePerDelivery.toString());
    _riderMode = c.riderMode;
    _branchRates = Map.from(c.branchRates);

    final api = c.orderApiConfig ?? AggregatorApiConfig.disabled();
    _apiEnabled = api.enabled;
    _apiKeyCtrl = TextEditingController(text: (api.apiKey == '••••••••') ? '' : api.apiKey);
    _apiSecretCtrl = TextEditingController(text: (api.apiSecret == '••••••••') ? '' : api.apiSecret);
    _storeIdCtrl = TextEditingController(text: api.storeId);
    _chainIdCtrl = TextEditingController(text: api.chainId);
    _webhookSecretCtrl = TextEditingController(text: (api.webhookSecret == '••••••••') ? '' : api.webhookSecret);
    _orderBaseUrlCtrl = TextEditingController(text: api.baseUrl);
    _authPathCtrl = TextEditingController(text: api.authPath);
    _ordersPathCtrl = TextEditingController(text: api.ordersPath);
    _statusPathCtrl = TextEditingController(text: api.statusPath);
    _pollingInterval = api.pollingIntervalMinutes.toDouble();
    _orderEnv = api.environment;
    const validAuthModes = {'', 'dh_v2_login', 'oauth_token'};
    const validApiProfiles = {'', 'open_platform', 'middleware_proxy'};
    const validAuthHeaderModes = {'', 'both', 'bearer', 'x_api_key'};
    const validAcceptMethods = {'', 'put', 'post'};
    _authMode = validAuthModes.contains(api.authMode) ? api.authMode : '';
    _apiProfile = validApiProfiles.contains(api.apiProfile) ? api.apiProfile : '';
    _authHeaderMode = validAuthHeaderModes.contains(api.authHeaderMode.toLowerCase())
        ? api.authHeaderMode.toLowerCase()
        : '';
    _acceptMethod = validAcceptMethods.contains(api.acceptMethod.toLowerCase())
        ? api.acceptMethod.toLowerCase()
        : '';
    _defaultBranchId = widget.branchOptions.any((b) => b.id == api.defaultBranchId)
        ? api.defaultBranchId
        : '';
    _autoAccept = api.autoAcceptOrders;
    _connectionTested = api.connectionStatus == AggregatorApiConfig.statusConnected;

    for (final b in widget.branchOptions) {
      _branchStoreIdCtrls[b.id] = TextEditingController(text: api.branchStoreIds[b.id] ?? _branchRates[b.id]?.storeId ?? '');
      final cur = _branchRates[b.id];
      _branchCommPctCtrls[b.id] = TextEditingController(text: cur != null && cur.commissionPercent > 0 ? cur.commissionPercent.toString() : '');
      _branchCommFixCtrls[b.id] = TextEditingController(text: cur != null && cur.commissionPerOrder > 0 ? cur.commissionPerOrder.toString() : '');
    }

    _apiKeyCtrl.addListener(_onCredentialsChanged);
    _apiSecretCtrl.addListener(_onCredentialsChanged);
    _storeIdCtrl.addListener(_onCredentialsChanged);
    _chainIdCtrl.addListener(_onCredentialsChanged);
    _orderBaseUrlCtrl.addListener(_onCredentialsChanged);
    _authPathCtrl.addListener(_onCredentialsChanged);
    _ordersPathCtrl.addListener(_onCredentialsChanged);
    _statusPathCtrl.addListener(_onCredentialsChanged);
    for (final ctrl in _branchStoreIdCtrls.values) {
      ctrl.addListener(_onCredentialsChanged);
    }
  }

  @override
  void dispose() {
    _apiKeyCtrl.removeListener(_onCredentialsChanged);
    _apiSecretCtrl.removeListener(_onCredentialsChanged);
    _storeIdCtrl.removeListener(_onCredentialsChanged);
    _chainIdCtrl.removeListener(_onCredentialsChanged);
    _orderBaseUrlCtrl.removeListener(_onCredentialsChanged);
    _authPathCtrl.removeListener(_onCredentialsChanged);
    _ordersPathCtrl.removeListener(_onCredentialsChanged);
    _statusPathCtrl.removeListener(_onCredentialsChanged);
    for (final ctrl in _branchStoreIdCtrls.values) {
      ctrl.removeListener(_onCredentialsChanged);
      ctrl.dispose();
    }
    for (final ctrl in _branchCommPctCtrls.values) {
      ctrl.dispose();
    }
    for (final ctrl in _branchCommFixCtrls.values) {
      ctrl.dispose();
    }
    _nameCtrl.dispose();
    _sourceCtrl.dispose();
    _commPctCtrl.dispose();
    _commFixCtrl.dispose();
    _riderRateCtrl.dispose();
    _apiKeyCtrl.dispose();
    _apiSecretCtrl.dispose();
    _storeIdCtrl.dispose();
    _chainIdCtrl.dispose();
    _webhookSecretCtrl.dispose();
    _orderBaseUrlCtrl.dispose();
    _authPathCtrl.dispose();
    _ordersPathCtrl.dispose();
    _statusPathCtrl.dispose();
    super.dispose();
  }

  void _onCredentialsChanged() {
    if (_connectionTested && !_credentialsChangedSinceTest) {
      setState(() {
        _credentialsChangedSinceTest = true;
        _connectionTested = false;
      });
    }
  }

  String _resolvedWebhookUrl() {
    final saved = widget.config.orderApiConfig?.webhookUrl.trim() ?? '';
    if (saved.isNotEmpty) return saved;
    final projectId = Firebase.apps.isNotEmpty ? (Firebase.app().options.projectId) : 'mddprod-2954f';
    final source = Uri.encodeQueryComponent(widget.config.sourceKey.toLowerCase().trim());
    return 'https://us-central1-$projectId.cloudfunctions.net/aggregatorWebhookReceiver?source=$source';
  }

  void _generateWebhookSecret() {
    final rng = Random.secure();
    final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    setState(() {
      _webhookSecretCleared = false;
      _webhookSecretCtrl.text = hex;
      _showWebhookSecret = true;
    });
  }

  String _defaultBaseUrlFor(String source, String env) {
    final s = source.toLowerCase();
    final isProd = env == AggregatorApiConfig.envProduction;
    if (s.contains('talabat')) {
      return isProd
          ? 'https://integration-middleware.restaurant-partners.com'
          : 'https://integration-middleware.stg.restaurant-partners.com';
    }
    if (s.contains('keeta')) {
      return isProd
          ? 'https://open.mykeeta.com'
          : 'https://sandbox-open.mykeeta.com';
    }
    if (s.contains('snoonu')) {
      return isProd
          ? 'https://api.snoonu.com'
          : 'https://sandbox-api.snoonu.com';
    }
    return '';
  }

  String _getApiGuides(String source) {
    final s = source.toLowerCase();
    if (s.contains('snoonu')) {
      return 'Snoonu direct API requires an approved Snoonu B2B/S-Cloud partner API Key and Merchant Store ID. Note: Snoonu item 86 & store pause require manual updates inside Snoonu Business Manager unless enabled by Snoonu.';
    }
    if (s.contains('talabat')) {
      return 'Talabat (Delivery Hero Middleware) uses Partner Username/Client ID as API Key, Password/Client Secret as API Secret, Chain Code as Chain ID, and Vendor ID / Branch IDs below.';
    }
    if (s.contains('keeta')) {
      return 'Keeta Open Platform (open.mykeeta.com) uses App ID as API Key, App Secret as API Secret (required for OAuth & HMAC sig), and Shop ID as Store ID.';
    }
    return 'Provide API credentials and at least one Store ID to enable order sync.';
  }

  Future<bool> _saveChangesOnly() async {
    if (!_formKey.currentState!.validate()) return false;
    setState(() => _isSaving = true);
    try {
      final now = DateTime.now();
      final branchStoreIds = <String, String>{};
      
      for (final entry in _branchStoreIdCtrls.entries) {
        final val = entry.value.text.trim();
        final existingRate = _branchRates[entry.key];
        if (val.isNotEmpty) {
          branchStoreIds[entry.key] = val;
          final baseRate = existingRate ?? AggregatorBranchRate(
            branchId: entry.key,
            isEnabled: true,
            commissionPercent: 0,
            commissionPerOrder: 0,
            riderRatePerDelivery: 0,
            riderMode: AggregatorService.riderModeOwn,
          );
          _branchRates[entry.key] = AggregatorBranchRate(
            branchId: entry.key,
            isEnabled: baseRate.isEnabled,
            commissionPercent: baseRate.commissionPercent,
            commissionPerOrder: baseRate.commissionPerOrder,
            riderRatePerDelivery: baseRate.riderRatePerDelivery,
            riderMode: baseRate.riderMode,
            storeId: val,
          );
        } else if (existingRate != null && existingRate.storeId.isNotEmpty) {
          _branchRates[entry.key] = AggregatorBranchRate(
            branchId: entry.key,
            isEnabled: existingRate.isEnabled,
            commissionPercent: existingRate.commissionPercent,
            commissionPerOrder: existingRate.commissionPerOrder,
            riderRatePerDelivery: existingRate.riderRatePerDelivery,
            riderMode: existingRate.riderMode,
            storeId: '',
          );
        }
      }

      if (_apiEnabled && branchStoreIds.isEmpty && _storeIdCtrl.text.trim().isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('At least one Store ID or Default Store ID must be mapped before activating the API.')),
          );
        }
        return false;
      }

      final preservedStatus = _connectionTested
          ? AggregatorApiConfig.statusConnected
          : (_credentialsChangedSinceTest
              ? AggregatorApiConfig.statusNotConfigured
              : (widget.config.orderApiConfig?.connectionStatus ?? AggregatorApiConfig.statusNotConfigured));

      final orderApi = AggregatorApiConfig(
        enabled: _apiEnabled,
        apiKey: _apiKeyCleared
            ? ''
            : (_apiKeyCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiKey == '••••••••' ? '••••••••' : _apiKeyCtrl.text.trim()),
        apiSecret: _apiSecretCleared
            ? ''
            : (_apiSecretCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiSecret == '••••••••' ? '••••••••' : _apiSecretCtrl.text.trim()),
        storeId: _storeIdCtrl.text.trim(),
        chainId: _chainIdCtrl.text.trim(),
        branchStoreIds: branchStoreIds,
        baseUrl: _orderBaseUrlCtrl.text.trim(),
        environment: _orderEnv,
        pollingIntervalMinutes: _pollingInterval.round(),
        autoAcceptOrders: _autoAccept,
        connectionStatus: preservedStatus,
        webhookSecret: _webhookSecretCleared
            ? ''
            : (_webhookSecretCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.webhookSecret == '••••••••' ? '••••••••' : _webhookSecretCtrl.text.trim()),
        webhookUrl: _resolvedWebhookUrl(),
        authMode: _authMode,
        apiProfile: _apiProfile,
        authHeaderMode: _authHeaderMode,
        defaultBranchId: _defaultBranchId,
        authPath: _authPathCtrl.text.trim(),
        ordersPath: _ordersPathCtrl.text.trim(),
        statusPath: _statusPathCtrl.text.trim(),
        acceptMethod: _acceptMethod,
      );

      final nextConfig = AggregatorConfig(
        id: widget.config.id,
        sourceKey: widget.config.sourceKey,
        name: _nameCtrl.text.trim(),
        isActive: widget.config.isActive,
        isBuiltIn: widget.config.isBuiltIn,
        riderMode: _riderMode,
        commissionPercent: double.tryParse(_commPctCtrl.text.trim()) ?? 0,
        commissionPerOrder: double.tryParse(_commFixCtrl.text.trim()) ?? 0,
        riderRatePerDelivery: double.tryParse(_riderRateCtrl.text.trim()) ?? 0,
        branchRates: _branchRates,
        apiIntegration: widget.config.apiIntegration,
        orderApiConfig: orderApi,
        createdAt: widget.config.createdAt ?? now,
        updatedAt: now,
      );

      await widget.onSave(nextConfig);
      return true;
    } catch (e) {
      if (mounted) showAppErrorDialog(context, Exception('Failed to save configuration. Please try again.'));
      return false;
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _testOrderConnection() async {
    setState(() => _isTesting = true);
    try {
      final branchStoreIds = <String, String>{};
      for (final entry in _branchStoreIdCtrls.entries) {
        if (entry.value.text.trim().isNotEmpty) {
          branchStoreIds[entry.key] = entry.value.text.trim();
        }
      }

      final configOverride = {
        'id': widget.config.id,
        'sourceKey': widget.config.sourceKey,
        'orderApiConfig': {
          'enabled': true,
          'apiKey': _apiKeyCleared
              ? ''
              : (_apiKeyCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiKey == '••••••••' ? '••••••••' : _apiKeyCtrl.text.trim()),
          'apiSecret': _apiSecretCleared
              ? ''
              : (_apiSecretCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiSecret == '••••••••' ? '••••••••' : _apiSecretCtrl.text.trim()),
          'storeId': _storeIdCtrl.text.trim(),
          'chainId': _chainIdCtrl.text.trim(),
          'branchStoreIds': branchStoreIds,
          'baseUrl': _orderBaseUrlCtrl.text.trim(),
          'environment': _orderEnv,
          'authMode': _authMode,
          'apiProfile': _apiProfile,
          'authHeaderMode': _authHeaderMode,
          'authPath': _authPathCtrl.text.trim(),
          'ordersPath': _ordersPathCtrl.text.trim(),
          'statusPath': _statusPathCtrl.text.trim(),
          'acceptMethod': _acceptMethod,
          'defaultBranchId': _defaultBranchId,
          'pollingIntervalMinutes': _pollingInterval.round(),
          'autoAcceptOrders': _autoAccept,
          'connectionStatus': AggregatorApiConfig.statusNotConfigured,
        }
      };

      final svc = AggregatorOrderIntegrationService();
      final res = await svc.testConnection(widget.config.id, configOverride: configOverride);
      
      if (mounted) {
        final msg = (res['message'] ?? res['error'] ?? 'Unknown error').toString();
        setState(() {
          _lastTestResult = res;
          _connectionTested = res['success'] == true;
          if (_connectionTested) {
            _credentialsChangedSinceTest = false;
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['success'] == true ? msg : 'Connection failed: $msg'),
            backgroundColor: res['success'] == true ? Colors.green.shade700 : Colors.red.shade700
          )
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _lastTestResult = {'success': false, 'error': e.toString()};
          _connectionTested = false;
        });
        showAppErrorDialog(context, Exception('Test connection failed. Please verify credentials and retry.'));
      }
    } finally {
      if (mounted) setState(() => _isTesting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isBuiltIn = widget.config.isBuiltIn;
    final hasApiKey = widget.config.orderApiConfig?.apiKey == '••••••••' && !_apiKeyCleared;
    final hasApiSecret = widget.config.orderApiConfig?.apiSecret == '••••••••' && !_apiSecretCleared;
    final hasWebhookSecret = widget.config.orderApiConfig?.webhookSecret == '••••••••' && !_webhookSecretCleared;
    final isApiConfigured = _apiKeyCtrl.text.trim().isNotEmpty || hasApiKey;
    final sourceLower = widget.config.sourceKey.toLowerCase();
    final isOAuthProvider = sourceLower == 'talabat' || sourceLower == 'keeta';
    final hasStoreConfigured = _storeIdCtrl.text.trim().isNotEmpty ||
        _branchStoreIdCtrls.values.any((c) => c.text.trim().isNotEmpty);

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.dividerColor),
      ),
      child: Form(
        key: _formKey,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Setup wizard: ${widget.config.name}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                    ),
                  ),
                  IconButton(onPressed: widget.onCancel, icon: const Icon(Icons.close_rounded)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: Stepper(
                physics: const ClampingScrollPhysics(),
                currentStep: _activeStep,
                onStepTapped: (step) {
                  setState(() => _activeStep = step);
                },
                onStepContinue: () {
                  if (_activeStep == 0) {
                    setState(() => _activeStep = 1);
                  } else if (_activeStep == 1) {
                    setState(() => _activeStep = 2);
                  } else {
                    _saveChangesOnly();
                  }
                },
                onStepCancel: () {
                  if (_activeStep > 0) {
                    setState(() => _activeStep -= 1);
                  } else {
                    widget.onCancel();
                  }
                },
                controlsBuilder: (context, details) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ElevatedButton(
                          onPressed: _isSaving ? null : details.onStepContinue,
                          style: ElevatedButton.styleFrom(backgroundColor: primary, foregroundColor: Colors.white),
                          child: Text(_activeStep == 2 ? (_isSaving ? 'Saving...' : 'Save & Activate') : 'Next'),
                        ),
                        if (_activeStep == 1)
                          OutlinedButton.icon(
                            onPressed: _isSaving ? null : _saveChangesOnly,
                            icon: const Icon(Icons.save_outlined, size: 18),
                            label: Text(_isSaving ? 'Saving...' : 'Save Draft'),
                          ),
                        TextButton(
                          onPressed: details.onStepCancel,
                          child: const Text('Back'),
                        ),
                      ],
                    ),
                  );
                },
                steps: [
                  Step(
                    title: const Text('Identity & Financials'),
                    isActive: _activeStep >= 0,
                    state: _activeStep > 0 ? StepState.complete : StepState.indexed,
                    content: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: TextFormField(controller: _nameCtrl, enabled: !isBuiltIn, decoration: const InputDecoration(labelText: 'Name'))),
                            const SizedBox(width: 16),
                            Expanded(child: TextFormField(controller: _sourceCtrl, enabled: false, decoration: const InputDecoration(labelText: 'Source Key'))),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: _commPctCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'Commission %'),
                                validator: (v) {
                                  final val = double.tryParse(v ?? '') ?? 0;
                                  if (val < 0 || val > 100) return 'Invalid percent';
                                  return null;
                                },
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: TextFormField(
                                controller: _commFixCtrl,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'Fixed QAR'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        DropdownButtonFormField<String>(
                          value: _riderMode,
                          decoration: const InputDecoration(labelText: 'Rider Mode'),
                          items: const [
                            DropdownMenuItem(value: AggregatorService.riderModeOwn, child: Text('Own Rider')),
                            DropdownMenuItem(value: AggregatorService.riderModeAggregator, child: Text('Aggregator Rider')),
                          ],
                          onChanged: (v) => setState(() => _riderMode = v ?? AggregatorService.riderModeOwn),
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _riderRateCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'Rider Fee / Rate per delivery'),
                        ),
                        if (widget.branchOptions.isNotEmpty) ...[
                          const SizedBox(height: 24),
                          const Align(alignment: Alignment.centerLeft, child: Text('Branch Commission Overrides', style: TextStyle(fontWeight: FontWeight.bold))),
                          const SizedBox(height: 12),
                          for (final b in widget.branchOptions) ...[
                            _buildBranchOverrideRow(b),
                            const SizedBox(height: 12),
                          ]
                        ]
                      ],
                    ),
                  ),
                  Step(
                    title: const Text('API Credentials'),
                    isActive: _activeStep >= 1,
                    state: _activeStep > 1 ? StepState.complete : StepState.indexed,
                    content: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Enable API Integration'),
                          subtitle: const Text('Automatically sync aggregator orders to the KDS dashboard.'),
                          value: _apiEnabled,
                          onChanged: (val) => setState(() => _apiEnabled = val),
                        ),
                        if (_apiEnabled) ...[
                          const SizedBox(height: 12),
                          Card(
                            elevation: 0,
                            color: primary.withValues(alpha: 0.05),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: BorderSide(color: primary.withValues(alpha: 0.15)),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Row(
                                children: [
                                  Icon(Icons.info_outline_rounded, color: primary),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      _getApiGuides(widget.config.sourceKey),
                                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: primary),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                           TextFormField(
                            controller: _apiKeyCtrl,
                            obscureText: !_showApiKey,
                            decoration: InputDecoration(
                              labelText: 'API Key / Token',
                              hintText: hasApiKey ? '•••••••• (Saved)' : 'Enter API Key',
                              suffixIcon: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (hasApiKey)
                                    IconButton(
                                      icon: const Icon(Icons.clear_rounded, color: Colors.red),
                                      onPressed: () {
                                        setState(() {
                                          _apiKeyCleared = true;
                                          _apiKeyCtrl.clear();
                                          _onCredentialsChanged();
                                        });
                                      },
                                      tooltip: 'Clear Saved API Key',
                                    ),
                                  IconButton(
                                    icon: Icon(_showApiKey ? Icons.visibility_off : Icons.visibility),
                                    onPressed: () => setState(() => _showApiKey = !_showApiKey),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _apiSecretCtrl,
                            obscureText: !_showApiSecret,
                            validator: (v) {
                              if (_apiEnabled && isOAuthProvider && (v ?? '').trim().isEmpty && !hasApiSecret) {
                                return 'API Secret is required for ${widget.config.name}';
                              }
                              return null;
                            },
                            decoration: InputDecoration(
                              labelText: isOAuthProvider ? 'API Secret *' : 'API Secret (Optional)',
                              hintText: hasApiSecret ? '•••••••• (Saved)' : 'Enter API Secret',
                              suffixIcon: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (hasApiSecret)
                                    IconButton(
                                      icon: const Icon(Icons.clear_rounded, color: Colors.red),
                                      onPressed: () {
                                        setState(() {
                                          _apiSecretCleared = true;
                                          _apiSecretCtrl.clear();
                                          _onCredentialsChanged();
                                        });
                                      },
                                      tooltip: 'Clear Saved API Secret',
                                    ),
                                  IconButton(
                                    icon: Icon(_showApiSecret ? Icons.visibility_off : Icons.visibility),
                                    onPressed: () => setState(() => _showApiSecret = !_showApiSecret),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (sourceLower == 'talabat') ...[
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                Expanded(
                                  child: TextFormField(
                                    controller: _chainIdCtrl,
                                    decoration: const InputDecoration(
                                      labelText: 'Chain Code / ID (Recommended for Talabat)',
                                      hintText: 'Required for Delivery Hero catalog & item 86 endpoints',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: DropdownButtonFormField<String>(
                                    value: _authMode,
                                    decoration: const InputDecoration(labelText: 'Talabat Auth Profile'),
                                    items: const [
                                      DropdownMenuItem(value: '', child: Text('Auto-detect from Base URL')),
                                      DropdownMenuItem(value: 'dh_v2_login', child: Text('Delivery Hero Middleware (/v2/login)')),
                                      DropdownMenuItem(value: 'oauth_token', child: Text('OAuth2 Proxy (/v2/oauth/token)')),
                                    ],
                                    onChanged: (v) {
                                      setState(() => _authMode = v ?? '');
                                      _onCredentialsChanged();
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (sourceLower == 'keeta') ...[
                            const SizedBox(height: 16),
                            DropdownButtonFormField<String>(
                              value: _apiProfile,
                              decoration: const InputDecoration(labelText: 'Keeta API Profile'),
                              items: const [
                                DropdownMenuItem(value: '', child: Text('Auto-detect from Base URL')),
                                DropdownMenuItem(value: 'open_platform', child: Text('Keeta Open Platform (open.mykeeta.com + sig)')),
                                DropdownMenuItem(value: 'middleware_proxy', child: Text('Keeta Middleware Proxy (/open/api/v1)')),
                              ],
                              onChanged: (v) {
                                setState(() => _apiProfile = v ?? '');
                                _onCredentialsChanged();
                              },
                            ),
                          ],
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: TextFormField(
                                  controller: _storeIdCtrl,
                                  validator: (v) {
                                    if (_apiEnabled && !hasStoreConfigured && (v ?? '').trim().isEmpty) {
                                      return 'Enter Default Store ID or map a Branch Store ID below';
                                    }
                                    return null;
                                  },
                                  decoration: const InputDecoration(labelText: 'Default Store ID'),
                                ),
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  value: _orderEnv,
                                  decoration: const InputDecoration(labelText: 'Environment'),
                                  items: const [
                                    DropdownMenuItem(value: AggregatorApiConfig.envSandbox, child: Text('Sandbox')),
                                    DropdownMenuItem(value: AggregatorApiConfig.envProduction, child: Text('Production')),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) {
                                      setState(() => _orderEnv = v);
                                      _onCredentialsChanged();
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _orderBaseUrlCtrl,
                            decoration: InputDecoration(
                              labelText: 'API Base URL override (Optional)',
                              hintText: _defaultBaseUrlFor(widget.config.sourceKey, _orderEnv).isNotEmpty
                                  ? 'Default: ${_defaultBaseUrlFor(widget.config.sourceKey, _orderEnv)}'
                                  : 'Leave blank to use default',
                              helperText: _defaultBaseUrlFor(widget.config.sourceKey, _orderEnv).isNotEmpty
                                  ? 'Using ${_orderEnv.toUpperCase()} default: ${_defaultBaseUrlFor(widget.config.sourceKey, _orderEnv)}'
                                  : null,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (_orderEnv == AggregatorApiConfig.envProduction &&
                              !hasWebhookSecret &&
                              _webhookSecretCtrl.text.trim().isEmpty)
                            Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.amber.shade50,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: Colors.amber.shade400),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.warning_amber_rounded, color: Colors.amber.shade900, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Production webhooks require a Webhook Secret for HMAC-SHA256 verification. Generate or paste one below before going live.',
                                      style: TextStyle(color: Colors.amber.shade900, fontSize: 12, fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _webhookSecretCtrl,
                            obscureText: !_showWebhookSecret,
                            decoration: InputDecoration(
                              labelText: 'Webhook Secret (HMAC-SHA256)',
                              hintText: hasWebhookSecret ? '•••••••• (Saved)' : 'Paste or generate webhook secret',
                              suffixIcon: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.auto_fix_high_rounded),
                                    tooltip: 'Generate Secure Webhook Secret',
                                    onPressed: _generateWebhookSecret,
                                  ),
                                  if (hasWebhookSecret)
                                    IconButton(
                                      icon: const Icon(Icons.clear_rounded, color: Colors.red),
                                      tooltip: 'Clear Saved Webhook Secret',
                                      onPressed: () {
                                        setState(() {
                                          _webhookSecretCleared = true;
                                          _webhookSecretCtrl.clear();
                                        });
                                      },
                                    ),
                                  IconButton(
                                    icon: Icon(_showWebhookSecret ? Icons.visibility_off : Icons.visibility),
                                    onPressed: () => setState(() => _showWebhookSecret = !_showWebhookSecret),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: theme.dividerColor),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: SelectableText(
                                    'Webhook URL: ${_resolvedWebhookUrl()}',
                                    style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.copy_rounded, size: 18),
                                  tooltip: 'Copy Webhook URL',
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: _resolvedWebhookUrl()));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('Webhook URL copied to clipboard')),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          Row(
                            children: [
                              const Icon(Icons.timer_outlined, size: 18),
                              const SizedBox(width: 8),
                              Text('Polling Interval: ${_pollingInterval.round()} mins'),
                            ],
                          ),
                          Slider(
                            value: _pollingInterval,
                            min: 1,
                            max: 60,
                            divisions: 59,
                            label: '${_pollingInterval.round()}m',
                            onChanged: (val) => setState(() => _pollingInterval = val),
                          ),
                          const SizedBox(height: 16),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Auto-accept new orders'),
                            value: _autoAccept,
                            onChanged: (val) => setState(() => _autoAccept = val),
                          ),
                          if (_autoAccept) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.orange.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: Colors.orange.shade300),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.warning_amber_rounded, color: Colors.orange.shade700),
                                  const SizedBox(width: 12),
                                  const Expanded(
                                    child: Text(
                                      'Auto-accept will automatically process all incoming aggregator orders and push them directly to KDS. Make sure your kitchen capacity is synchronized.',
                                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (widget.branchOptions.isNotEmpty) ...[
                            const SizedBox(height: 24),
                            const Text('Branch-specific Store IDs', style: TextStyle(fontWeight: FontWeight.bold)),
                            const SizedBox(height: 12),
                            for (final b in widget.branchOptions)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: TextFormField(
                                  controller: _branchStoreIdCtrls[b.id],
                                  decoration: InputDecoration(
                                    labelText: '${b.name} Store ID',
                                    hintText: 'Falls back to default: ${_storeIdCtrl.text.trim()}',
                                  ),
                                ),
                              ),
                          ],
                          const SizedBox(height: 16),
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: const Text('Advanced Endpoint Overrides & Fallback', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: const Text('Leave blank unless the provider specifies custom API paths.', style: TextStyle(fontSize: 12)),
                            children: [
                              const SizedBox(height: 8),
                              if (widget.branchOptions.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: DropdownButtonFormField<String>(
                                    value: _defaultBranchId,
                                    decoration: const InputDecoration(
                                      labelText: 'Fallback Branch for Unmapped Store IDs',
                                      helperText: 'Prevents orders from being hidden if a portal sends an unmapped ID',
                                    ),
                                    items: [
                                      const DropdownMenuItem(value: '', child: Text('None (Flag as needsBranchMapping)')),
                                      ...widget.branchOptions.map((b) => DropdownMenuItem(value: b.id, child: Text(b.name))),
                                    ],
                                    onChanged: (v) => setState(() => _defaultBranchId = v ?? ''),
                                  ),
                                ),
                              if (sourceLower == 'snoonu')
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: DropdownButtonFormField<String>(
                                    value: _authHeaderMode,
                                    decoration: const InputDecoration(
                                      labelText: 'Snoonu Auth Header Mode',
                                      helperText: 'Switch only if Snoonu rejects dual Authorization + X-Api-Key headers',
                                    ),
                                    items: const [
                                      DropdownMenuItem(value: '', child: Text('Default (Send Bearer + X-Api-Key)')),
                                      DropdownMenuItem(value: 'bearer', child: Text('Authorization: Bearer only')),
                                      DropdownMenuItem(value: 'x_api_key', child: Text('X-Api-Key only')),
                                    ],
                                    onChanged: (v) => setState(() {
                                      _authHeaderMode = v ?? '';
                                      _onCredentialsChanged();
                                    }),
                                  ),
                                ),
                              TextFormField(
                                controller: _authPathCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Auth Token Path Override (Optional)',
                                  hintText: 'e.g. /v2/login or /api/open/base/oauth/token',
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _ordersPathCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Orders Poll Path Override (Optional)',
                                  hintText: 'e.g. /v2/orders or /partner/v1/orders',
                                ),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    flex: 2,
                                    child: TextFormField(
                                      controller: _statusPathCtrl,
                                      decoration: const InputDecoration(
                                        labelText: 'Status Update Path Override (Optional)',
                                        hintText: 'Supports {orderId} / {orderToken}',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: DropdownButtonFormField<String>(
                                      value: _acceptMethod,
                                      decoration: const InputDecoration(labelText: 'HTTP Method'),
                                      items: const [
                                        DropdownMenuItem(value: '', child: Text('Default')),
                                        DropdownMenuItem(value: 'put', child: Text('PUT')),
                                        DropdownMenuItem(value: 'post', child: Text('POST')),
                                      ],
                                      onChanged: (v) => setState(() => _acceptMethod = v ?? ''),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                            ],
                          ),
                        ]
                      ],
                    ),
                  ),
                  Step(
                    title: const Text('Verification & Activation'),
                    isActive: _activeStep >= 2,
                    state: _connectionTested ? StepState.complete : StepState.indexed,
                    content: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_apiEnabled && isApiConfigured) ...[
                          const Text('Run connection diagnostics to verify credentials.'),
                          const SizedBox(height: 16),
                          Center(
                            child: ElevatedButton.icon(
                              onPressed: _isTesting ? null : _testOrderConnection,
                              icon: _isTesting 
                                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) 
                                  : const Icon(Icons.cable_rounded),
                              label: Text(_isTesting ? 'Testing API...' : 'Test Connection'),
                            ),
                          ),
                          if (_lastTestResult != null) ...[
                            const SizedBox(height: 16),
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: _connectionTested ? Colors.green.withValues(alpha: 0.1) : Colors.red.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: _connectionTested ? Colors.green : Colors.red),
                              ),
                              child: Row(
                                children: [
                                  Icon(_connectionTested ? Icons.check_circle : Icons.error, color: _connectionTested ? Colors.green : Colors.red),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _connectionTested
                                              ? ((_lastTestResult!['message'] ?? 'Connected successfully.').toString())
                                              : 'Failed: ${_lastTestResult!['message'] ?? _lastTestResult!['error'] ?? 'Unknown error'}',
                                          style: TextStyle(
                                            color: _connectionTested ? Colors.green.shade700 : Colors.red.shade700,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        if ((_lastTestResult!['resolvedBaseUrl'] ?? '').toString().isNotEmpty)
                                          Padding(
                                            padding: const EdgeInsets.only(top: 4),
                                            child: Text(
                                              'Endpoint: ${_lastTestResult!['resolvedBaseUrl']}  •  Auth: ${_lastTestResult!['authProfile'] ?? 'default'}  •  Store: ${_lastTestResult!['storeIdTested'] ?? ''}',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: theme.textTheme.bodySmall?.color,
                                                fontFamily: 'monospace',
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (_credentialsChangedSinceTest) ...[
                            const SizedBox(height: 12),
                            Text(
                              '⚠️ Credentials modified since last test. Re-run Test Connection to verify live connectivity (you can still click Save & Activate to save your draft credentials first).',
                              style: TextStyle(color: Colors.orange.shade700, fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                          ],
                          const SizedBox(height: 20),
                          const Align(
                            alignment: Alignment.centerLeft,
                            child: Text('Recent Sync Logs', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                          ),
                          const SizedBox(height: 8),
                          StreamBuilder<List<SyncLogEntry>>(
                            stream: AggregatorControlsService().watchSyncLogs(widget.config.id, limit: 10),
                            builder: (context, logSnap) {
                              final logs = logSnap.data ?? const <SyncLogEntry>[];
                              if (logs.isEmpty) {
                                return Text(
                                  'No sync activity recorded yet.',
                                  style: TextStyle(fontSize: 12, color: theme.textTheme.bodySmall?.color),
                                );
                              }
                              return Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: theme.dividerColor),
                                ),
                                child: Column(
                                  children: logs.take(8).map((entry) {
                                    final ok = entry.isSuccess;
                                    final detail = entry.results is Map
                                        ? ((entry.results as Map)['message'] ?? (entry.results as Map)['error'] ?? '').toString()
                                        : '';
                                    return ListTile(
                                      dense: true,
                                      leading: Icon(
                                        ok ? Icons.check_circle_outline : Icons.error_outline,
                                        size: 18,
                                        color: ok ? Colors.green.shade700 : Colors.red.shade700,
                                      ),
                                      title: Text(
                                        '${entry.action} (${entry.branchId})',
                                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                      ),
                                      subtitle: detail.isNotEmpty
                                          ? Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))
                                          : null,
                                      trailing: entry.timestamp != null
                                          ? Text(
                                              _AggregatorCard._formatTimeAgo(entry.timestamp),
                                              style: const TextStyle(fontSize: 10),
                                            )
                                          : null,
                                    );
                                  }).toList(),
                                ),
                              );
                            },
                          ),
                        ] else ...[
                          const Text('Manual configuration. API sync disabled. Click Save & Activate to apply changes.')
                        ]
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBranchOverrideRow(_BranchOption b) {
    final cur = _branchRates[b.id] ?? AggregatorBranchRate(branchId: b.id, isEnabled: false, commissionPercent: 0, commissionPerOrder: 0, riderRatePerDelivery: 0, riderMode: AggregatorService.riderModeOwn);
    final pctCtrl = _branchCommPctCtrls[b.id] ??= TextEditingController(text: cur.commissionPercent > 0 ? cur.commissionPercent.toString() : '');
    final fixCtrl = _branchCommFixCtrls[b.id] ??= TextEditingController(text: cur.commissionPerOrder > 0 ? cur.commissionPerOrder.toString() : '');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(b.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
              Switch(
                value: cur.isEnabled,
                onChanged: (val) {
                  setState(() {
                    _branchRates[b.id] = AggregatorBranchRate(
                      branchId: b.id,
                      isEnabled: val,
                      commissionPercent: cur.commissionPercent,
                      commissionPerOrder: cur.commissionPerOrder,
                      riderRatePerDelivery: cur.riderRatePerDelivery,
                      riderMode: cur.riderMode,
                      storeId: cur.storeId,
                    );
                  });
                },
              ),
            ],
          ),
          if (cur.isEnabled) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: pctCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Comm %', isDense: true),
                    onChanged: (v) {
                      setState(() {
                        final pct = double.tryParse(v) ?? 0.0;
                        _branchRates[b.id] = AggregatorBranchRate(
                          branchId: b.id,
                          isEnabled: true,
                          commissionPercent: pct,
                          commissionPerOrder: cur.commissionPerOrder,
                          riderRatePerDelivery: cur.riderRatePerDelivery,
                          riderMode: cur.riderMode,
                          storeId: cur.storeId,
                        );
                      });
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: fixCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Fixed QAR', isDense: true),
                    onChanged: (v) {
                      setState(() {
                        final fix = double.tryParse(v) ?? 0.0;
                        _branchRates[b.id] = AggregatorBranchRate(
                          branchId: b.id,
                          isEnabled: true,
                          commissionPercent: cur.commissionPercent,
                          commissionPerOrder: fix,
                          riderRatePerDelivery: cur.riderRatePerDelivery,
                          riderMode: cur.riderMode,
                          storeId: cur.storeId,
                        );
                      });
                    },
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _NewAggregatorDialog extends StatefulWidget {
  final List<AggregatorConfig> existingAggregators;
  final List<_BranchOption> branchOptions;
  final Future<void> Function(AggregatorConfig) onSave;

  const _NewAggregatorDialog({
    required this.existingAggregators,
    required this.branchOptions,
    required this.onSave,
  });

  @override
  State<_NewAggregatorDialog> createState() => _NewAggregatorDialogState();
}

class _NewAggregatorDialogState extends State<_NewAggregatorDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _sourceCtrl = TextEditingController();
  bool _isSaving = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _sourceCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('New Custom Aggregator'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _nameCtrl,
              decoration: const InputDecoration(labelText: 'Aggregator Name (e.g. Snoonu Qore)'),
              validator: (v) {
                final text = (v ?? '').trim();
                if (text.isEmpty) return 'Required';
                final isDuplicateName = widget.existingAggregators.any((a) => a.name.toLowerCase() == text.toLowerCase());
                if (isDuplicateName) return 'An aggregator with this name already exists';
                return null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _sourceCtrl,
              decoration: const InputDecoration(labelText: 'Source Key (e.g. snoonu_qore)'),
              validator: (v) {
                final text = (v ?? '').trim().toLowerCase();
                if (text.isEmpty) return 'Required';
                if (text.contains(' ')) return 'Key cannot contain spaces';

                // Reserved system keys:
                final reservedKeys = {
                  '',
                  'pos',
                  'app',
                  'mobile_app',
                  'customer_app',
                  'website',
                  'web',
                  'web_app',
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
                if (reservedKeys.contains(text)) {
                  return 'This key is reserved by the system';
                }

                final isDuplicateKey = widget.existingAggregators.any((a) => a.sourceKey.toLowerCase() == text);
                if (isDuplicateKey) return 'This source key is already in use';
                return null;
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _isSaving ? null : () async {
            if (!_formKey.currentState!.validate()) return;
            setState(() => _isSaving = true);
            try {
              final now = DateTime.now();
              final config = AggregatorConfig(
                id: FirebaseFirestore.instance.collection('aggregators').doc().id,
                name: _nameCtrl.text.trim(),
                sourceKey: _sourceCtrl.text.trim().toLowerCase(),
                isActive: true,
                isBuiltIn: false,
                commissionPercent: 0,
                commissionPerOrder: 0,
                riderRatePerDelivery: 0,
                riderMode: AggregatorService.riderModeAggregator,
                createdAt: now,
                updatedAt: now,
                orderApiConfig: AggregatorApiConfig.disabled(),
              );
              await widget.onSave(config);
              if (mounted) Navigator.pop(context);
            } catch (e) {
              if (mounted) showAppErrorDialog(context, Exception('Failed to create aggregator. Please try again.'));
            } finally {
              if (mounted) setState(() => _isSaving = false);
            }
          },
          child: _isSaving 
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) 
              : const Text('Create'),
        ),
      ],
    );
  }
}

// ─── Rafeeq Integration Diagnostics Center (Super Admin Only) ─────────────────
class _RafeeqDiagnosticsTab extends StatefulWidget {
  final AggregatorService service;
  const _RafeeqDiagnosticsTab({required this.service});

  @override
  State<_RafeeqDiagnosticsTab> createState() => _RafeeqDiagnosticsTabState();
}

class _RafeeqDiagnosticsTabState extends State<_RafeeqDiagnosticsTab> {
  bool _isRunningAll = false;
  String? _runningSingleSuite;
  Map<String, dynamic>? _lastReport;
  String _selectedWebhookEvent = 'completed';
  bool _confirmProductionTest = false;
  final Set<String> _expandedTraces = {};

  Future<void> _runDiagnostics({String suite = 'all'}) async {
    setState(() {
      if (suite == 'all') {
        _isRunningAll = true;
      } else {
        _runningSingleSuite = suite;
      }
    });

    try {
      final res = await RafeeqDeliveryService().runDiagnosticsSuite(
        suite: suite,
        confirmProductionTest: _confirmProductionTest,
        webhookEvent: _selectedWebhookEvent,
      );

      if (!mounted) return;
      setState(() {
        if (suite == 'all' || _lastReport == null) {
          _lastReport = res;
        } else {
          // Merge single test into existing report
          final existingTests = List<Map<String, dynamic>>.from(
              _lastReport!['tests'] as List? ?? []);
          final newTests = List<Map<String, dynamic>>.from(
              res['tests'] as List? ?? []);
          
          for (final nt in newTests) {
            final idx = existingTests.indexWhere((t) => t['id'] == nt['id']);
            if (idx >= 0) {
              existingTests[idx] = nt;
            } else {
              existingTests.add(nt);
            }
          }
          
          final passed = existingTests.where((t) => t['status'] == 'PASS').length;
          final failed = existingTests.where((t) => t['status'] == 'FAIL').length;
          
          _lastReport = {
            ..._lastReport!,
            'timestamp': res['timestamp'],
            'summary': {
              'passedCount': passed,
              'failedCount': failed,
              'totalCount': existingTests.length,
              'overallStatus': failed == 0 ? 'PASS' : 'FAIL',
            },
            'tests': existingTests,
          };
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(suite == 'all'
              ? 'Full Diagnostics Suite Completed'
              : 'Diagnostic Test "$suite" Completed'),
          backgroundColor: Colors.green.shade700,
        ),
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Diagnostics could not run. Please try again.'));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isRunningAll = false;
          _runningSingleSuite = null;
        });
      }
    }
  }

  void _exportReport() {
    if (_lastReport == null) return;
    final jsonStr = const JsonEncoder.withIndent('  ').convert(_lastReport);
    Clipboard.setData(ClipboardData(text: jsonStr));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Diagnostic report copied to clipboard!'),
        backgroundColor: Colors.blue.shade700,
      ),
    );
  }

  void _showAuditLogs() async {
    showDialog(
      context: context,
      builder: (ctx) {
        final media = MediaQuery.sizeOf(ctx);
        return AlertDialog(
          title: const Text('Diagnostics Audit Logs (Super Admin)'),
          content: SizedBox(
            width: (media.width - 64).clamp(280.0, 600.0).toDouble(),
            height: (media.height - 160).clamp(240.0, 400.0).toDouble(),
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: FirebaseFirestore.instance
                .collection('rafeeq_diagnostics_logs')
                .orderBy('executedAt', descending: true)
                .limit(25)
                .snapshots(),
            builder: (context, snapshot) {
              if (snapshot.hasError) return const Text('Error loading diagnostic audit logs.');
              if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
              final docs = snapshot.data!.docs;
              if (docs.isEmpty) return const Center(child: Text('No diagnostic audit logs recorded yet.'));

              return ListView.separated(
                itemCount: docs.length,
                separatorBuilder: (_, __) => const Divider(),
                itemBuilder: (context, idx) {
                  final data = docs[idx].data();
                  final status = data['overallStatus']?.toString() ?? 'UNKNOWN';
                  final isPass = status == 'PASS';
                  final timeStr = data['executedAt'] is Timestamp
                      ? (data['executedAt'] as Timestamp).toDate().toLocal().toString()
                      : 'Recently';

                  return ListTile(
                    leading: Icon(
                      isPass ? Icons.check_circle_rounded : Icons.error_rounded,
                      color: isPass ? Colors.green : Colors.red,
                    ),
                    title: Text('Execution by ${data['executedByEmail']}'),
                    subtitle: Text('$timeStr | Env: ${data['environment']} | Duration: ${data['suiteDurationMs']}ms'),
                    trailing: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: isPass ? Colors.green.withValues(alpha: 0.15) : Colors.red.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${data['passedCount']}/${data['totalCount']} PASS',
                        style: TextStyle(
                          color: isPass ? Colors.green.shade800 : Colors.red.shade800,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final userScope = context.watch<UserScopeService>();

    if (!userScope.isSuperAdmin && !userScope.isDevAdmin) {
      return const Center(
        child: AccessDeniedWidget(permission: 'Super Admin Access Required'),
      );
    }

    final summary = _lastReport?['summary'] as Map?;
    final testsList = (_lastReport?['tests'] as List?)?.cast<Map>() ?? [];
    final overallStatus = summary?['overallStatus']?.toString() ?? 'IDLE';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Security Header Banner
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.purple.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.purple.shade300),
            ),
            child: Row(
              children: [
                Icon(Icons.verified_user_rounded, color: Colors.purple.shade700, size: 28),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SUPER ADMIN DIAGNOSTICS CENTER',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 14,
                          color: Colors.purple.shade900,
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Restricted engineering tool to audit Rafeeq REST contracts, connectivity, payload validity, and webhook pipelines.',
                        style: TextStyle(fontSize: 12, color: Colors.purple.shade900.withValues(alpha: 0.8)),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _showAuditLogs,
                  icon: const Icon(Icons.history_rounded, size: 18),
                  label: const Text('Audit Logs'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // Control Toolbar & Overall Status Summary
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: _isRunningAll ? null : () => _runDiagnostics(suite: 'all'),
                icon: _isRunningAll
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.play_circle_fill_rounded),
                label: Text(_isRunningAll ? 'Running All...' : 'Run All Diagnostics'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                  backgroundColor: primary,
                  foregroundColor: Colors.white,
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: _lastReport == null ? null : _exportReport,
                icon: const Icon(Icons.copy_all_rounded, size: 18),
                label: const Text('Export JSON Report'),
              ),
              const Spacer(),
              if (summary != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: overallStatus == 'PASS'
                        ? Colors.green.withValues(alpha: 0.15)
                        : Colors.red.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: overallStatus == 'PASS' ? Colors.green.shade400 : Colors.red.shade400,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        overallStatus == 'PASS' ? Icons.check_circle_rounded : Icons.error_rounded,
                        color: overallStatus == 'PASS' ? Colors.green.shade700 : Colors.red.shade700,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${summary['passedCount']} / ${summary['totalCount']} PASSED (${summary['totalDurationMs']}ms)',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: overallStatus == 'PASS' ? Colors.green.shade800 : Colors.red.shade800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 28),

          // Diagnostic Test Cards List
          _buildDiagnosticCard(
            id: 'auth',
            title: '1. Authentication & Credentials Audit',
            subtitle: 'Verifies presence and completeness of Client ID & Client Secret in Secret Manager / UI.',
            testData: _findTest(testsList, 'auth'),
          ),
          _buildDiagnosticCard(
            id: 'connectivity',
            title: '2. API Connectivity & Latency Ping',
            subtitle: 'Pings Base URL, checks SSL, HTTP status, and measures network latency.',
            testData: _findTest(testsList, 'connectivity'),
          ),
          _buildDiagnosticCard(
            id: 'config',
            title: '3. Configuration Audit & Branch Mappings',
            subtitle: 'Validates location IDs, environment settings, and checks for unmapped branches.',
            testData: _findTest(testsList, 'config'),
          ),
          _buildDiagnosticCard(
            id: 'endpoints',
            title: '4. API Endpoints Specification Audit',
            subtitle: 'Audits REST endpoint definitions (POST Order, GET Order, TRACK, Cancel) against spec.',
            testData: _findTest(testsList, 'endpoints'),
          ),
          _buildDiagnosticCard(
            id: 'payload',
            title: '5. Payload Specification Compliance Audit',
            subtitle: 'Generates mock payload and audits all mandatory fields against official specification.',
            testData: _findTest(testsList, 'payload'),
          ),
          _buildDiagnosticCard(
            id: 'test_delivery',
            title: '6. Sandbox Test Delivery Execution',
            subtitle: 'Executes E2E test delivery order creation, GET order, and tracking retrieval in QA environment.',
            testData: _findTest(testsList, 'test_delivery'),
            customControls: Row(
              children: [
                const Text('Force Production Execution: ', style: TextStyle(fontSize: 12)),
                Switch(
                  value: _confirmProductionTest,
                  onChanged: (val) => setState(() => _confirmProductionTest = val),
                  activeThumbColor: Colors.white,
                  activeTrackColor: Colors.orange,
                ),
              ],
            ),
          ),
          _buildDiagnosticCard(
            id: 'webhook_sim',
            title: '7. Webhook Pipeline & Event Simulation',
            subtitle: 'Simulates driver-assigned, out-for-delivery, completed, and cancelled webhook events.',
            testData: _findTest(testsList, 'webhook_sim'),
            customControls: Row(
              children: [
                const Text('Simulate Event: ', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                DropdownButton<String>(
                  value: _selectedWebhookEvent,
                  isDense: true,
                  items: const [
                    DropdownMenuItem(value: 'driver-assigned', child: Text('driver-assigned')),
                    DropdownMenuItem(value: 'delivery-started', child: Text('delivery-started')),
                    DropdownMenuItem(value: 'completed', child: Text('completed')),
                    DropdownMenuItem(value: 'cancelled', child: Text('cancelled')),
                  ],
                  onChanged: (val) {
                    if (val != null) setState(() => _selectedWebhookEvent = val);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Map? _findTest(List<Map> tests, String id) {
    return tests.where((t) => t['id'] == id).firstOrNull;
  }

  Widget _buildDiagnosticCard({
    required String id,
    required String title,
    required String subtitle,
    Map? testData,
    Widget? customControls,
  }) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isRunning = _runningSingleSuite == id || _isRunningAll;

    final status = testData?['status']?.toString() ?? 'IDLE';
    final isPass = status == 'PASS';
    final isFail = status == 'FAIL';
    final summaryText = testData?['summary']?.toString();
    final latencyMs = testData?['responseTimeMs'];
    final httpStatus = testData?['httpStatus'];
    final isExpanded = _expandedTraces.contains(id);

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isPass
              ? Colors.green.withValues(alpha: 0.5)
              : isFail
                  ? Colors.red.withValues(alpha: 0.5)
                  : theme.dividerColor,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Status Icon
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isPass
                        ? Colors.green.withValues(alpha: 0.15)
                        : isFail
                            ? Colors.red.withValues(alpha: 0.15)
                            : Colors.grey.withValues(alpha: 0.15),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isPass
                        ? Icons.check_circle_rounded
                        : isFail
                            ? Icons.error_rounded
                            : Icons.science_rounded,
                    color: isPass
                        ? Colors.green.shade700
                        : isFail
                            ? Colors.red.shade700
                            : Colors.grey.shade700,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                          const SizedBox(width: 12),
                          if (status != 'IDLE')
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: isPass ? Colors.green.withValues(alpha: 0.15) : Colors.red.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                status,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: isPass ? Colors.green.shade800 : Colors.red.shade800,
                                ),
                              ),
                            ),
                          if (httpStatus != null) ...[
                            const SizedBox(width: 8),
                            Text('HTTP $httpStatus', style: TextStyle(fontSize: 11, color: Colors.grey.shade600, fontWeight: FontWeight.bold)),
                          ],
                          if (latencyMs != null) ...[
                            const SizedBox(width: 8),
                            Text('${latencyMs}ms', style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(subtitle, style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
                      if (summaryText != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: isPass ? Colors.green.withValues(alpha: 0.08) : Colors.red.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            summaryText,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isPass ? Colors.green.shade900 : Colors.red.shade900,
                            ),
                          ),
                        ),
                      ],
                      if (customControls != null) ...[
                        const SizedBox(height: 12),
                        customControls,
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    ElevatedButton.icon(
                      onPressed: isRunning ? null : () => _runDiagnostics(suite: id),
                      icon: isRunning
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.play_arrow_rounded, size: 16),
                      label: Text(isRunning ? 'Testing...' : 'Run Test'),
                    ),
                    if (testData != null) ...[
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: () {
                          setState(() {
                            if (isExpanded) {
                              _expandedTraces.remove(id);
                            } else {
                              _expandedTraces.add(id);
                            }
                          });
                        },
                        icon: Icon(isExpanded ? Icons.expand_less_rounded : Icons.code_rounded, size: 16),
                        label: Text(isExpanded ? 'Hide Trace' : 'View Trace'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),

          // Sanitized Raw Trace Drawer
          if (isExpanded && testData != null) ...[
            const Divider(height: 1),
            Container(
              padding: const EdgeInsets.all(16),
              color: Colors.black.withValues(alpha: 0.04),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.lock_outline_rounded, size: 14, color: Colors.grey),
                      const SizedBox(width: 6),
                      const Text(
                        'Sanitized Request & Response Trace (Secrets Masked)',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        tooltip: 'Copy Trace JSON',
                        onPressed: () {
                          final jsonStr = const JsonEncoder.withIndent('  ').convert(testData);
                          Clipboard.setData(ClipboardData(text: jsonStr));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Trace JSON copied to clipboard!')),
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      const JsonEncoder.withIndent('  ').convert({
                        'request': testData['request'],
                        'response': testData['response'],
                      }),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: Color(0xFF9CDCFFE0),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
