import os

with open('lib/Screens/settings/scratch_aggregator.dart', 'a') as f:
    f.write('''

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

  @override
  void initState() {
    super.initState();
    _baseUrlController = TextEditingController();
    _defaultLocationController = TextEditingController();
    _vehicleChoiceController = TextEditingController();
    _branchLocationControllers = {};
    _loadData();
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _defaultLocationController.dispose();
    _vehicleChoiceController.dispose();
    for (final c in _branchLocationControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final configs = await widget.service.getConfigsOnce();
      _config = configs.where((c) => c.sourceKey == 'rafeeq').firstOrNull;
      
      final branchFilter = context.read<BranchFilterService>();
      final userScope = context.read<UserScopeService>();
      final branchIds = userScope.isSuperAdmin 
          ? await _loadAllBranchIds()
          : (userScope.branchIds.toSet().toList()..sort());
      
      if (branchIds.isNotEmpty) {
        await branchFilter.loadBranchNames(branchIds);
      }
      
      if (!mounted) return;
      
      _branchOptions = branchIds
          .map((id) => _BranchOption(id: id, name: branchFilter.getBranchName(id)))
          .toList();

      final apiIntegration = _config?.apiIntegration ?? RafeeqApiIntegrationConfig.disabled();
      
      _apiEnabled = apiIntegration.enabled;
      _environment = apiIntegration.environment;
      _dispatchMode = apiIntegration.dispatchMode;
      _walletBillingEnabled = apiIntegration.walletBillingEnabled;
      
      _baseUrlController.text = apiIntegration.baseUrl;
      _defaultLocationController.text = apiIntegration.defaultLocationId;
      _vehicleChoiceController.text = apiIntegration.vehicleChoice.toString();
      
      _branchLocationControllers = {
        for (final branch in _branchOptions)
          branch.id: TextEditingController(
            text: apiIntegration.branchLocationIds[branch.id] ?? '',
          ),
      };
      
    } catch (e) {
      debugPrint('Failed to load Rafeeq config: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<List<String>> _loadAllBranchIds() async {
    final snap = await FirebaseFirestore.instance.collection(AppConstants.collectionBranch).get();
    return snap.docs.map((doc) => doc.id).toList()..sort();
  }

  Future<void> _testConnection() async {
    setState(() => _isTesting = true);
    try {
      final result = await RafeeqDeliveryService().healthCheck(pingApi: true);
      if (!mounted) return;
      setState(() {
        _lastHealthCheck = result;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Connection successful'),
          backgroundColor: Colors.green.shade700,
        ),
      );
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

  Future<void> _saveConfig() async {
    if (!_formKey.currentState!.validate()) return;
    if (_config == null) return;
    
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
        baseUrl: _baseUrlController.text.trim().isNotEmpty 
            ? _baseUrlController.text.trim()
            : RafeeqApiIntegrationConfig.qaBaseUrl,
        defaultLocationId: _defaultLocationController.text.trim().isNotEmpty
            ? _defaultLocationController.text.trim()
            : RafeeqApiIntegrationConfig.qaLocationId,
        branchLocationIds: branchLocationIds,
        dispatchMode: _dispatchMode,
        vehicleChoice: int.tryParse(_vehicleChoiceController.text.trim()) ?? 1,
        walletBillingEnabled: _walletBillingEnabled,
      );
      
      final nextConfig = _config!.copyWith(
        apiIntegration: apiIntegration,
        isActive: _config!.isActive, // preserve
      );
      
      await widget.service.upsertConfig(nextConfig);
      
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Rafeeq settings saved'),
          backgroundColor: Colors.green.shade700,
        ),
      );
      
      // refresh
      await _loadData();
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Could not save Rafeeq config: $e'));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Center(child: CircularProgressIndicator());
    }
    
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isQa = _environment == RafeeqApiIntegrationConfig.qaEnvironment;
    
    if (isQa && _baseUrlController.text != RafeeqApiIntegrationConfig.qaBaseUrl) {
      _baseUrlController.text = RafeeqApiIntegrationConfig.qaBaseUrl;
    }

    final hasError = _lastHealthCheck?['error'] != null;
    final pingMap = _lastHealthCheck?['ping'] is Map ? _lastHealthCheck!['ping'] as Map : {};
    final isConnected = _lastHealthCheck != null && !hasError && pingMap['latencyMs'] != null;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Status Card
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: theme.dividerColor),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isConnected 
                          ? Colors.green.withValues(alpha: 0.1)
                          : hasError 
                              ? Colors.red.withValues(alpha: 0.1)
                              : Colors.grey.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isConnected ? Icons.wifi_tethering : hasError ? Icons.error_outline : Icons.wifi_off_rounded,
                      color: isConnected ? Colors.green : hasError ? Colors.red : Colors.grey,
                      size: 32,
                    ),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Connection Status',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: theme.textTheme.bodyMedium?.color,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Text(
                              isConnected 
                                  ? 'Connected (${pingMap['latencyMs']} ms)'
                                  : hasError
                                      ? 'Error'
                                      : 'Not Tested Yet',
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                color: isConnected ? Colors.green : hasError ? Colors.red : null,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _isTesting ? null : _testConnection,
                    icon: _isTesting
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh_rounded),
                    label: Text(_isTesting ? 'Testing...' : 'Test Connection'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            
            // Configuration Card
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: theme.dividerColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'API Configuration',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 20),
                  SwitchListTile(
                    value: _apiEnabled,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Enable Rafeeq dispatch API'),
                    subtitle: const Text('Allow system to automatically or manually create deliveries with Rafeeq API.'),
                    onChanged: (val) => setState(() => _apiEnabled = val),
                    activeColor: primary,
                  ),
                  const SizedBox(height: 16),
                  
                  // Wallet Billing Toggle
                  SwitchListTile(
                    value: _walletBillingEnabled,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Wallet Billing'),
                    subtitle: const Text('Deduct delivery fees automatically from company wallet per order.'),
                    onChanged: (val) => setState(() => _walletBillingEnabled = val),
                    activeColor: primary,
                  ),
                  const SizedBox(height: 24),
                  
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _environment,
                          decoration: const InputDecoration(
                            labelText: 'Environment',
                            prefixIcon: Icon(Icons.cloud_queue_rounded),
                          ),
                          items: const [
                            DropdownMenuItem(value: RafeeqApiIntegrationConfig.qaEnvironment, child: Text('QA')),
                            DropdownMenuItem(value: RafeeqApiIntegrationConfig.productionEnvironment, child: Text('Production')),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(() {
                                _environment = value;
                                if (value == RafeeqApiIntegrationConfig.qaEnvironment) {
                                  _baseUrlController.text = RafeeqApiIntegrationConfig.qaBaseUrl;
                                }
                              });
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _dispatchMode,
                          decoration: const InputDecoration(
                            labelText: 'Dispatch mode',
                            prefixIcon: Icon(Icons.send_time_extension_outlined),
                          ),
                          items: const [
                            DropdownMenuItem(value: 'manual', child: Text('Manual')),
                            DropdownMenuItem(value: 'on_prepared', child: Text('Auto on prepared')),
                          ],
                          onChanged: (value) {
                            if (value != null) setState(() => _dispatchMode = value);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _baseUrlController,
                    enabled: !isQa,
                    decoration: const InputDecoration(
                      labelText: 'Base URL',
                      prefixIcon: Icon(Icons.link_rounded),
                    ),
                    validator: (value) {
                      if (!_apiEnabled) return null;
                      final text = value?.trim() ?? '';
                      if (text.isEmpty) return 'Rafeeq base URL is required';
                      if (_environment == RafeeqApiIntegrationConfig.qaEnvironment && text != RafeeqApiIntegrationConfig.qaBaseUrl) {
                        return 'QA must use the Rafeeq QA base URL';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _defaultLocationController,
                          enabled: _apiEnabled,
                          decoration: const InputDecoration(
                            labelText: 'Default location ID',
                            prefixIcon: Icon(Icons.store_mall_directory_outlined),
                          ),
                          validator: (value) {
                            if (!_apiEnabled) return null;
                            if ((value ?? '').trim().isEmpty) return 'Location ID is required';
                            return null;
                          },
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: TextFormField(
                          controller: _vehicleChoiceController,
                          enabled: _apiEnabled,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Vehicle choice',
                            prefixIcon: Icon(Icons.two_wheeler_rounded),
                          ),
                          validator: (value) {
                            if (!_apiEnabled) return null;
                            final parsed = int.tryParse((value ?? '').trim());
                            if (parsed == null || parsed <= 0) return 'Enter a valid vehicle choice';
                            return null;
                          },
                        ),
                      ),
                    ],
                  ),
                  
                  if (_branchOptions.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    Text(
                      'Branch-specific Location IDs',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 12),
                    for (final branch in _branchOptions)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: TextFormField(
                          controller: _branchLocationControllers[branch.id],
                          enabled: _apiEnabled,
                          decoration: InputDecoration(
                            labelText: branch.name,
                            hintText: 'Leave blank to use default',
                            prefixIcon: const Icon(Icons.location_on_outlined),
                          ),
                        ),
                      ),
                  ],
                  
                  const SizedBox(height: 24),
                  Align(
                    alignment: Alignment.centerRight,
                    child: ElevatedButton.icon(
                      onPressed: _isSaving ? null : _saveConfig,
                      icon: _isSaving
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.save_rounded),
                      label: Text(_isSaving ? 'Saving...' : 'Save Rafeeq Settings'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                      ),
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
}

class _OrderAggregatorsTab extends StatelessWidget {
  final AggregatorService service;
  final bool seedingDefaults;
  final VoidCallback onEnsureDefaults;

  const _OrderAggregatorsTab({
    required this.service,
    required this.seedingDefaults,
    required this.onEnsureDefaults,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;

    return StreamBuilder<List<AggregatorConfig>>(
      stream: service.streamConfigs(),
      builder: (context, snapshot) {
        // filter out rafeeq since it has its own tab
        final allAggregators = snapshot.data ?? const <AggregatorConfig>[];
        final aggregators = allAggregators.where((a) => a.sourceKey != 'rafeeq').toList();
        
        final activeCount = aggregators.where((a) => a.isActive).length;
        final avgCommission = activeCount == 0
            ? 0.0
            : aggregators.where((a) => a.isActive).fold<double>(0, (sum, a) => sum + a.commissionPercent) / activeCount;
        final branchOverrideCount = aggregators.fold<int>(0, (sum, a) => sum + a.branchRates.length);

        return CustomScrollView(
          slivers: [
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(28, 28, 28, 0),
              sliver: SliverToBoxAdapter(
                child: ServiceWalletPanel(),
              ),
            ),
            SliverToBoxAdapter(
              child: _buildToolbar(
                context: context,
                primary: primary,
                isDark: isDark,
                activeCount: activeCount,
                avgCommission: avgCommission,
                branchOverrideCount: branchOverrideCount,
              ),
            ),
            if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData)
              SliverFillRemaining(
                child: Center(child: CircularProgressIndicator(color: primary)),
              )
            else if (aggregators.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _buildEmptyState(context, primary),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(28, 8, 28, 28),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _AggregatorCard(
                          config: aggregators[index],
                          onEdit: () => _openAggregatorDialog(context, aggregators[index]),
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
  }

  Widget _buildToolbar({
    required BuildContext context,
    required Color primary,
    required bool isDark,
    required int activeCount,
    required double avgCommission,
    required int branchOverrideCount,
  }) {
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final border = isDark ? const Color(0xFF3C4043).withOpacity(0.45) : Colors.black.withOpacity(0.06);

    return Container(
      margin: const EdgeInsets.fromLTRB(28, 28, 28, 16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: border),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _MetricPill(icon: Icons.hub_outlined, label: 'Active aggregators', value: activeCount.toString(), color: primary),
          _MetricPill(icon: Icons.percent_rounded, label: 'Avg commission', value: '${avgCommission.toStringAsFixed(1)}%', color: Colors.orange),
          _MetricPill(icon: Icons.delivery_dining_rounded, label: 'Rider costing', value: 'Per delivery', color: Colors.teal),
          _MetricPill(icon: Icons.account_tree_outlined, label: 'Branch overrides', value: branchOverrideCount.toString(), color: Colors.indigo),
          if (seedingDefaults)
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: primary),
            ),
          ElevatedButton.icon(
            onPressed: () => _openAggregatorDialog(context, null),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add Aggregator'),
            style: ElevatedButton.styleFrom(
              backgroundColor: primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, Color primary) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.hub_outlined, size: 56, color: primary.withOpacity(0.35)),
          const SizedBox(height: 16),
          Text(
            'No order aggregators configured',
            style: TextStyle(
              color: Theme.of(context).textTheme.bodyLarge?.color,
              fontWeight: FontWeight.w800,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Add Keeta, Snoonu, or Talabat to manage API connections.',
            style: TextStyle(color: Theme.of(context).textTheme.bodySmall?.color),
          ),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: onEnsureDefaults,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Create Default Aggregators'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleAggregator(BuildContext context, AggregatorConfig config, bool enabled) async {
    try {
      await service.upsertConfig(config.copyWith(isActive: enabled));
    } catch (e) {
      showAppErrorDialog(context, Exception('Could not update aggregator: $e'));
    }
  }

  Future<void> _deleteAggregator(BuildContext context, AggregatorConfig config) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(config.isBuiltIn ? 'Disable Aggregator' : 'Delete Aggregator'),
        content: Text(
          config.isBuiltIn
              ? '${config.name} is a built-in source. It will be disabled, not deleted.'
              : 'Delete ${config.name}? Existing orders keep their saved deductions.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: Text(config.isBuiltIn ? 'Disable' : 'Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await service.deleteConfig(config);
    } catch (e) {
      showAppErrorDialog(context, Exception('Could not remove aggregator: $e'));
    }
  }

  Future<void> _forceSync(BuildContext context, AggregatorConfig config) async {
    try {
      final integration = AggregatorOrderIntegrationService();
      await integration.forceSync(config.id);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Sync requested for ${config.name}'),
          backgroundColor: Colors.green.shade700,
        ),
      );
    } catch (e) {
      showAppErrorDialog(context, Exception('Force sync failed: $e'));
    }
  }

  Future<void> _openAggregatorDialog(BuildContext context, AggregatorConfig? config) async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    
    Future<List<String>> loadAllBranchIds() async {
      final snap = await FirebaseFirestore.instance.collection(AppConstants.collectionBranch).get();
      return snap.docs.map((doc) => doc.id).toList()..sort();
    }
    
    final branchIds = userScope.isSuperAdmin
        ? await loadAllBranchIds()
        : (userScope.branchIds.toSet().toList()..sort());
        
    if (branchIds.isNotEmpty) {
      await branchFilter.loadBranchNames(branchIds);
    }
    
    final branches = branchIds
        .map((id) => _BranchOption(id: id, name: branchFilter.getBranchName(id)))
        .toList();

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _AggregatorFormDialog(
        initial: config,
        branchOptions: branches,
        onSave: (next) => service.upsertConfig(next),
      ),
    );
  }
}
''')
