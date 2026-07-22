// ignore_for_file: unused_field, use_build_context_synchronously, avoid_types_as_parameter_names, curly_braces_in_flow_control_structures, prefer_final_fields, unused_local_variable, unused_import, file_names
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/AccessDeniedWidget.dart';
import '../../Widgets/Permissions.dart';
import '../../main.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/integrations/rafeeq_delivery_service.dart';
import '../../services/integrations/aggregator_order_integration_service.dart';
import '../../services/wallet/company_wallet_service.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../../constants.dart';
import 'components/ServiceWalletPanel.dart';

class AggregatorSettingsScreen extends StatefulWidget {
  const AggregatorSettingsScreen({super.key});

  @override
  State<AggregatorSettingsScreen> createState() => _AggregatorSettingsScreenState();
}

class _AggregatorSettingsScreenState extends State<AggregatorSettingsScreen> {
  final AggregatorService _service = AggregatorService();
  bool _seedingDefaults = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureDefaults();
    });
  }

  Future<void> _ensureDefaults() async {
    if (_seedingDefaults) return;
    setState(() => _seedingDefaults = true);
    try {
      await _service.ensureDefaultAggregators();
    } catch (e) {
      debugPrint('Aggregator defaults skipped: $e');
    } finally {
      if (mounted) setState(() => _seedingDefaults = false);
    }
  }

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
      length: 2,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: PreferredSize(
          preferredSize: const Size.fromHeight(kToolbarHeight + 16),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: ResponsiveHelper.isMobile(context) ? 12 : 28),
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
                    tabs: const [
                      Tab(text: 'Qore Delivery'),
                      Tab(text: 'Order Aggregators'),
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
            _OrderAggregatorsTab(
              service: _service,
              seedingDefaults: _seedingDefaults,
              onEnsureDefaults: _ensureDefaults,
            ),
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
  
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isTesting = false;
  
  AggregatorConfig? _config;
  late bool _apiEnabled;
  late String _environment;
  late String _dispatchMode;
  late bool _walletBillingEnabled;

  Map<String, dynamic>? _lastHealthCheck;
  List<_BranchOption> _branchOptions = [];
  final CompanyWalletService _walletService = CompanyWalletService();

  int _currentStep = 0;
  bool _connectionTested = false;
  bool _credentialsChangedSinceTest = false;

  @override
  void initState() {
    super.initState();
    _baseUrlController = TextEditingController();
    _defaultLocationController = TextEditingController();
    _vehicleChoiceController = TextEditingController();
    _lowBalanceThresholdController = TextEditingController();
    _branchLocationControllers = {};
    
    _baseUrlController.addListener(_onCredentialsChanged);
    _defaultLocationController.addListener(_onCredentialsChanged);
    _vehicleChoiceController.addListener(_onCredentialsChanged);
    _lowBalanceThresholdController.addListener(_onCredentialsChanged);
    
    _loadData();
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
    for (final c in _branchLocationControllers.values) c.dispose();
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
      
      _baseUrlController.text = apiIntegration.baseUrl;
      _defaultLocationController.text = apiIntegration.defaultLocationId;
      _vehicleChoiceController.text = apiIntegration.vehicleChoice.toString();
      _lowBalanceThresholdController.text = apiIntegration.lowBalanceThreshold.toStringAsFixed(2);
      
      _branchLocationControllers = {
        for (final branch in _branchOptions)
          branch.id: TextEditingController(text: apiIntegration.branchLocationIds[branch.id] ?? ''),
      };
      
      // Setup wizard logic
      if (_apiEnabled && apiIntegration.baseUrl != RafeeqApiIntegrationConfig.qaBaseUrl) {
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
      for (final entry in _branchLocationControllers.entries) {
        final val = entry.value.text.trim();
        if (val.isNotEmpty) branchLocationIds[entry.key] = val;
      }
      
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
      showAppErrorDialog(context, Exception('Could not save config: $e'));
      return false;
    } finally {
      if (mounted) setState(() => _isSaving = false);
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
        _connectionTested = true;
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
      showAppErrorDialog(context, Exception('Test failed: $e'));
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
    final isConnected = _lastHealthCheck != null && !hasError && pingMap['latencyMs'] != null;
    
    final isMobile = ResponsiveHelper.isMobile(context);
    return SingleChildScrollView(
      padding: EdgeInsets.all(isMobile ? 16 : 28),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
                if (_currentStep == 0) setState(() => _currentStep = 1);
                else if (_currentStep == 1) _testConnection();
                else if (_currentStep == 2) _saveAndActivate();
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
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        ElevatedButton.icon(
                          onPressed: _isTesting ? null : details.onStepContinue,
                          icon: _isTesting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.wifi_tethering),
                          label: Text(_isTesting ? 'Testing...' : 'Test Connection'),
                        ),
                        TextButton(onPressed: details.onStepCancel, child: const Text('Back')),
                      ],
                    ),
                  );
                } else {
                  final canSave = !_credentialsChangedSinceTest && _connectionTested;
                  return Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        ElevatedButton.icon(
                          onPressed: canSave ? _saveAndActivate : null,
                          icon: const Icon(Icons.check_circle_rounded),
                          label: const Text('Activate'),
                        ),
                        TextButton(onPressed: details.onStepCancel, child: const Text('Back')),
                      ],
                    ),
                  );
                }
              },
              steps: [
                Step(
                  title: const Text('API Credentials', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  isActive: _currentStep >= 0,
                  state: _currentStep > 0 ? StepState.complete : StepState.indexed,
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(color: primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
                        child: Text('Environment: ${_environment.toUpperCase()}', style: TextStyle(color: primary, fontWeight: FontWeight.bold)),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _baseUrlController,
                        decoration: const InputDecoration(labelText: 'Base URL', prefixIcon: Icon(Icons.link_rounded)),
                        validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                      ),
                      const SizedBox(height: 16),
                      ResponsiveHelper.isMobile(context)
                          ? Column(
                              children: [
                                TextFormField(
                                  controller: _defaultLocationController,
                                  decoration: const InputDecoration(labelText: 'Default location ID', prefixIcon: Icon(Icons.store_mall_directory_outlined)),
                                  validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                                ),
                                const SizedBox(height: 16),
                                TextFormField(
                                  controller: _vehicleChoiceController,
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(labelText: 'Vehicle choice', prefixIcon: Icon(Icons.two_wheeler_rounded)),
                                ),
                              ],
                            )
                          : Row(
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
                                  ),
                                ),
                              ],
                            ),
                      if (_branchOptions.isNotEmpty) ...[
                        const SizedBox(height: 24),
                        const Text('Branch-specific Location IDs', style: TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 12),
                        for (final branch in _branchOptions)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: TextFormField(
                              controller: _branchLocationControllers[branch.id],
                              decoration: InputDecoration(labelText: branch.name, hintText: 'Leave blank to use default', prefixIcon: const Icon(Icons.location_on_outlined)),
                            ),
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
                          child: Row(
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
                        activeThumbColor: primary,
                      ),
                      const SizedBox(height: 16),
                      DropdownButtonFormField<String>(
                        initialValue: _dispatchMode,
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
                        activeThumbColor: primary,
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

class _OrderAggregatorsTab extends StatefulWidget {
  final AggregatorService service;
  final bool seedingDefaults;
  final VoidCallback onEnsureDefaults;
  const _OrderAggregatorsTab({required this.service, required this.seedingDefaults, required this.onEnsureDefaults});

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
      showAppErrorDialog(context, Exception('Could not update aggregator: $e'));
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
      showAppErrorDialog(context, Exception('Could not remove aggregator: $e'));
    }
  }

  Future<void> _forceSync(BuildContext context, AggregatorConfig config) async {
    try {
      final integration = AggregatorOrderIntegrationService();
      await integration.forceSync(config.id);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sync requested for ${config.name}'), backgroundColor: Colors.green.shade700));
    } catch (e) {
      showAppErrorDialog(context, Exception('Force sync failed: $e'));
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
    final isMobile = ResponsiveHelper.isMobile(context);
    final hMargin = isMobile ? 16.0 : 28.0;
    final pAll = isMobile ? 14.0 : 20.0;

    return Column(
      children: [
        if (projectId.isNotEmpty && showWebhook)
          Container(
            margin: EdgeInsets.fromLTRB(hMargin, hMargin, hMargin, 0),
            padding: EdgeInsets.all(pAll),
            decoration: BoxDecoration(color: primary.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(16), border: Border.all(color: primary.withValues(alpha: 0.2))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.webhook_rounded, color: primary),
                const SizedBox(width: 14),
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
                        style: TextStyle(fontFamily: 'monospace', fontSize: isMobile ? 11 : 13, color: primary, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        Container(
          margin: EdgeInsets.fromLTRB(hMargin, hMargin, hMargin, 16),
          padding: EdgeInsets.all(pAll),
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
              if (widget.seedingDefaults)
                SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: primary)),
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
            onPressed: widget.seedingDefaults ? null : widget.onEnsureDefaults,
            icon: widget.seedingDefaults 
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.grey))
                : const Icon(Icons.refresh_rounded),
            label: Text(widget.seedingDefaults ? 'Creating Defaults...' : 'Create Default Aggregators'),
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
    final isCompact = ResponsiveHelper.isMobile(context) || ResponsiveHelper.isTablet(context);
    final isApiEnabled = (config.apiIntegration?.enabled ?? false) || (config.orderApiConfig?.enabled ?? false);
    final commissionLabel = pct > 0
        ? '${pct.toStringAsFixed(1)}% Comm'
        : (config.commissionPerOrder > 0 ? 'QAR ${config.commissionPerOrder.toStringAsFixed(2)} Fixed' : '0% Comm');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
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
            padding: EdgeInsets.all(isCompact ? 14 : 16),
            child: isCompact
                ? _buildCompactCard(context, theme, isApiEnabled, commissionLabel, rMode, hasBranches)
                : _buildStandardCard(context, theme, isApiEnabled, commissionLabel, rMode, hasBranches),
          ),
        ),
      ),
    );
  }

  Widget _buildStandardCard(
    BuildContext context,
    ThemeData theme,
    bool isApiEnabled,
    String commissionLabel,
    String rMode,
    bool hasBranches,
  ) {
    return Row(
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
    );
  }

  Widget _buildCompactCard(
    BuildContext context,
    ThemeData theme,
    bool isApiEnabled,
    String commissionLabel,
    String rMode,
    bool hasBranches,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _buildLogo(config, 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    config.name,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  if (isApiEnabled)
                    _ConnectionStatusBadge(
                      status: config.orderApiConfig?.connectionStatus ?? AggregatorApiConfig.statusNotConfigured,
                    )
                  else
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.grey.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        'API Offline',
                        style: TextStyle(color: Colors.grey.shade600, fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),
            ),
            Switch(value: config.isActive, onChanged: onToggle),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            _buildChip(theme, Icons.percent, commissionLabel, Colors.orange),
            _buildChip(theme, Icons.two_wheeler_rounded, rMode, Colors.teal),
            if (hasBranches)
              _buildChip(theme, Icons.store, '${config.branchRates.length} override branches', Colors.indigo),
          ],
        ),
        if (config.orderApiConfig?.lastError != null) ...[
          const SizedBox(height: 8),
          Text(
            'Error: ${config.orderApiConfig?.lastError ?? 'Unknown error'}',
            style: TextStyle(color: Colors.red.shade700, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
        if (config.orderApiConfig?.lastPolledAt != null) ...[
          const SizedBox(height: 4),
          Text(
            'Last synced: ${_formatTimeAgo(config.orderApiConfig!.lastPolledAt)}',
            style: TextStyle(color: theme.textTheme.bodySmall?.color, fontSize: 11),
          ),
        ],
        const SizedBox(height: 12),
        const Divider(height: 1),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (isApiEnabled)
              TextButton.icon(
                onPressed: onForceSync,
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: const Text('Sync'),
              ),
            TextButton.icon(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_rounded, size: 18),
              label: const Text('Edit'),
            ),
            TextButton.icon(
              onPressed: onDelete,
              icon: Icon(Icons.delete_outline_rounded, size: 18, color: Colors.red.shade400),
              label: Text('Delete', style: TextStyle(color: Colors.red.shade400)),
            ),
          ],
        ),
      ],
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
  late TextEditingController _orderBaseUrlCtrl;
  late double _pollingInterval;
  late String _orderEnv;
  late bool _autoAccept;
  bool _apiKeyCleared = false;
  bool _apiSecretCleared = false;

  Map<String, AggregatorBranchRate> _branchRates = {};
  Map<String, TextEditingController> _branchStoreIdCtrls = {};
  Map<String, TextEditingController> _branchCommPctCtrls = {};
  Map<String, TextEditingController> _branchCommFixCtrls = {};

  bool _isSaving = false;
  bool _isTesting = false;
  Map<String, dynamic>? _lastTestResult;
  bool _showApiKey = false;
  bool _showApiSecret = false;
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
    _orderBaseUrlCtrl = TextEditingController(text: api.baseUrl);
    _pollingInterval = api.pollingIntervalMinutes.toDouble();
    _orderEnv = api.environment;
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
    for (final ctrl in _branchStoreIdCtrls.values) {
      ctrl.addListener(_onCredentialsChanged);
    }
  }

  @override
  void dispose() {
    _apiKeyCtrl.removeListener(_onCredentialsChanged);
    _apiSecretCtrl.removeListener(_onCredentialsChanged);
    _storeIdCtrl.removeListener(_onCredentialsChanged);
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
    _orderBaseUrlCtrl.dispose();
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

  String _getApiGuides(String source) {
    if (source.contains('snoonu')) {
      return 'Snoonu API requires your API Token and Branch ID as default Store ID.';
    }
    if (source.contains('talabat')) {
      return 'Talabat setup requires Talabat Chain ID as API Key and Branch ID as default Store ID.';
    }
    if (source.contains('keeta')) {
      return 'Keeta setup requires Restaurant Token as API Key and Slug as default Store ID.';
    }
    return 'Provide API credentials to establish automated order polling.';
  }

  Future<bool> _saveChangesOnly() async {
    if (!_formKey.currentState!.validate()) return false;
    setState(() => _isSaving = true);
    try {
      final now = DateTime.now();
      final branchStoreIds = <String, String>{};
      
      for (final entry in _branchStoreIdCtrls.entries) {
        final val = entry.value.text.trim();
        if (val.isNotEmpty) {
          branchStoreIds[entry.key] = val;
          final existingRate = _branchRates[entry.key] ?? AggregatorBranchRate(
            branchId: entry.key, 
            isEnabled: true, 
            commissionPercent: 0, 
            commissionPerOrder: 0, 
            riderRatePerDelivery: 0, 
            riderMode: AggregatorService.riderModeOwn,
          );
          _branchRates[entry.key] = AggregatorBranchRate(
            branchId: entry.key,
            isEnabled: existingRate.isEnabled,
            commissionPercent: existingRate.commissionPercent,
            commissionPerOrder: existingRate.commissionPerOrder,
            riderRatePerDelivery: existingRate.riderRatePerDelivery,
            riderMode: existingRate.riderMode,
            storeId: val,
          );
        }
      }

      final orderApi = AggregatorApiConfig(
        enabled: _apiEnabled,
        apiKey: _apiKeyCleared
            ? ''
            : (_apiKeyCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiKey == '••••••••' ? '••••••••' : _apiKeyCtrl.text.trim()),
        apiSecret: _apiSecretCleared
            ? ''
            : (_apiSecretCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiSecret == '••••••••' ? '••••••••' : _apiSecretCtrl.text.trim()),
        storeId: _storeIdCtrl.text.trim(),
        branchStoreIds: branchStoreIds,
        baseUrl: _orderBaseUrlCtrl.text.trim(),
        environment: _orderEnv,
        pollingIntervalMinutes: _pollingInterval.round(),
        autoAcceptOrders: _autoAccept,
        connectionStatus: _connectionTested ? AggregatorApiConfig.statusConnected : AggregatorApiConfig.statusNotConfigured,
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
      if (mounted) showAppErrorDialog(context, Exception('Failed to save config: $e'));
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
          'enabled': _apiEnabled,
          'apiKey': _apiKeyCleared
              ? ''
              : (_apiKeyCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiKey == '••••••••' ? '••••••••' : _apiKeyCtrl.text.trim()),
          'apiSecret': _apiSecretCleared
              ? ''
              : (_apiSecretCtrl.text.trim().isEmpty && widget.config.orderApiConfig?.apiSecret == '••••••••' ? '••••••••' : _apiSecretCtrl.text.trim()),
          'storeId': _storeIdCtrl.text.trim(),
          'branchStoreIds': branchStoreIds,
          'baseUrl': _orderBaseUrlCtrl.text.trim(),
          'environment': _orderEnv,
          'pollingIntervalMinutes': _pollingInterval.round(),
          'autoAcceptOrders': _autoAccept,
          'connectionStatus': AggregatorApiConfig.statusNotConfigured,
        }
      };

      final svc = AggregatorOrderIntegrationService();
      final res = await svc.testConnection(widget.config.id, configOverride: configOverride);
      
      if (mounted) {
        setState(() {
          _lastTestResult = res;
          _connectionTested = res['success'] == true;
          if (_connectionTested) {
            _credentialsChangedSinceTest = false;
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['success'] == true ? 'Test connection successful' : 'Connection failed: ${res['error'] ?? 'Unknown error'}'),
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
        showAppErrorDialog(context, Exception('Test connection failed: $e'));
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
    final isApiConfigured = _apiKeyCtrl.text.trim().isNotEmpty || hasApiKey;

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
                  if (step == 2 && _apiEnabled && isApiConfigured && !_connectionTested) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Please run connection test first.'))
                    );
                    return;
                  }
                  setState(() => _activeStep = step);
                },
                onStepContinue: () {
                  if (_activeStep == 0) {
                    setState(() => _activeStep = 1);
                  } else if (_activeStep == 1) {
                    if (_apiEnabled && isApiConfigured && !_connectionTested) {
                      _testOrderConnection();
                    } else {
                      setState(() => _activeStep = 2);
                    }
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
                      children: [
                        ElevatedButton(
                          onPressed: (_activeStep == 2 && _credentialsChangedSinceTest) ? null : details.onStepContinue,
                          style: ElevatedButton.styleFrom(backgroundColor: primary, foregroundColor: Colors.white),
                          child: Text(_activeStep == 2 ? 'Save & Activate' : 'Next'),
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
                        ResponsiveHelper.isMobile(context)
                            ? Column(
                                children: [
                                  TextFormField(controller: _nameCtrl, enabled: !isBuiltIn, decoration: const InputDecoration(labelText: 'Name')),
                                  const SizedBox(height: 16),
                                  TextFormField(controller: _sourceCtrl, enabled: false, decoration: const InputDecoration(labelText: 'Source Key')),
                                ],
                              )
                            : Row(
                                children: [
                                  Expanded(child: TextFormField(controller: _nameCtrl, enabled: !isBuiltIn, decoration: const InputDecoration(labelText: 'Name'))),
                                  const SizedBox(width: 16),
                                  Expanded(child: TextFormField(controller: _sourceCtrl, enabled: false, decoration: const InputDecoration(labelText: 'Source Key'))),
                                ],
                              ),
                        const SizedBox(height: 16),
                        ResponsiveHelper.isMobile(context)
                            ? Column(
                                children: [
                                  TextFormField(
                                    controller: _commPctCtrl,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    decoration: const InputDecoration(labelText: 'Commission %'),
                                    validator: (v) {
                                      final val = double.tryParse(v ?? '') ?? 0;
                                      if (val < 0 || val > 100) return 'Invalid percent';
                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: 16),
                                  TextFormField(
                                    controller: _commFixCtrl,
                                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                    decoration: const InputDecoration(labelText: 'Fixed QAR'),
                                  ),
                                ],
                              )
                            : Row(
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
                          initialValue: _riderMode,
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
                            decoration: InputDecoration(
                              labelText: 'API Secret (Optional)',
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
                          const SizedBox(height: 16),
                          ResponsiveHelper.isMobile(context)
                              ? Column(
                                  children: [
                                    TextFormField(
                                      controller: _storeIdCtrl,
                                      decoration: const InputDecoration(labelText: 'Default Store ID'),
                                    ),
                                    const SizedBox(height: 16),
                                    DropdownButtonFormField<String>(
                                      initialValue: _orderEnv,
                                      decoration: const InputDecoration(labelText: 'Environment'),
                                      items: const [
                                        DropdownMenuItem(value: AggregatorApiConfig.envSandbox, child: Text('Sandbox')),
                                        DropdownMenuItem(value: AggregatorApiConfig.envProduction, child: Text('Production')),
                                      ],
                                      onChanged: (v) {
                                        if (v != null) setState(() => _orderEnv = v);
                                      },
                                    ),
                                  ],
                                )
                              : Row(
                                  children: [
                                    Expanded(
                                      child: TextFormField(
                                        controller: _storeIdCtrl,
                                        decoration: const InputDecoration(labelText: 'Default Store ID'),
                                      ),
                                    ),
                                    const SizedBox(width: 16),
                                    Expanded(
                                      child: DropdownButtonFormField<String>(
                                        initialValue: _orderEnv,
                                        decoration: const InputDecoration(labelText: 'Environment'),
                                        items: const [
                                          DropdownMenuItem(value: AggregatorApiConfig.envSandbox, child: Text('Sandbox')),
                                          DropdownMenuItem(value: AggregatorApiConfig.envProduction, child: Text('Production')),
                                        ],
                                        onChanged: (v) {
                                          if (v != null) setState(() => _orderEnv = v);
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                          const SizedBox(height: 16),
                          TextFormField(
                            controller: _orderBaseUrlCtrl,
                            decoration: const InputDecoration(labelText: 'API Base URL override (Optional)'),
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
                          ]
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
                                    child: Text(
                                      _connectionTested 
                                          ? 'Connected successfully.' 
                                          : 'Failed: ${_lastTestResult!['error'] ?? 'Unknown error'}',
                                      style: TextStyle(
                                        color: _connectionTested ? Colors.green.shade700 : Colors.red.shade700, 
                                        fontWeight: FontWeight.bold
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          if (_credentialsChangedSinceTest) ...[
                            const SizedBox(height: 12),
                            Text(
                              '⚠️ Credentials modified since last test. Please re-run connection test.',
                              style: TextStyle(color: Colors.orange.shade700, fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                          ]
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
            ResponsiveHelper.isMobile(context)
                ? Column(
                    children: [
                      TextFormField(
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
                      const SizedBox(height: 12),
                      TextFormField(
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
                    ],
                  )
                : Row(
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
      content: SingleChildScrollView(
        child: Form(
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
                riderMode: AggregatorService.riderModeOwn,
                createdAt: now,
                updatedAt: now,
                orderApiConfig: AggregatorApiConfig.disabled(),
              );
              await widget.onSave(config);
              if (mounted) Navigator.pop(context);
            } catch (e) {
              if (mounted) showAppErrorDialog(context, Exception('Failed to create: $e'));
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
