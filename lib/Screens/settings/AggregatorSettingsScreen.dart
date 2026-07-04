import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/integrations/rafeeq_delivery_service.dart';
import '../../services/integrations/aggregator_order_integration_service.dart';
import '../../utils/currency_formatter.dart';
import '../../constants.dart';
import '../../services/core/app_feature_service.dart';

class AggregatorSettingsScreen extends StatefulWidget {
  const AggregatorSettingsScreen({super.key});

  @override
  State<AggregatorSettingsScreen> createState() =>
      _AggregatorSettingsScreenState();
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
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final userScope = context.watch<UserScopeService>();
    final hasSendit = context.watch<AppFeatureService>().isSubFeatureEnabled('delivery', 'sendit_integration');

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: StreamBuilder<List<AggregatorConfig>>(
        stream: _service.streamConfigs(),
        builder: (context, snapshot) {
          final allAggregators = snapshot.data ?? const <AggregatorConfig>[];
          final aggregators = allAggregators.where((a) {
            if (a.sourceKey == 'sendit') return hasSendit;
            return true;
          }).toList();
          final activeCount = aggregators.where((a) => a.isActive).length;
          final avgCommission = activeCount == 0
              ? 0.0
              : aggregators
                      .where((a) => a.isActive)
                      .fold<double>(0, (sum, a) => sum + a.commissionPercent) /
                  activeCount;
          final branchOverrideCount = aggregators.fold<int>(
            0,
            (sum, a) => sum + a.branchRates.length,
          );

          return Column(
            children: [
              _buildToolbar(
                primary: primary,
                isDark: isDark,
                activeCount: activeCount,
                avgCommission: avgCommission,
                branchOverrideCount: branchOverrideCount,
                canEdit: userScope.isSuperAdmin,
              ),
              Expanded(
                child: snapshot.connectionState == ConnectionState.waiting &&
                        !snapshot.hasData
                    ? Center(child: CircularProgressIndicator(color: primary))
                    : aggregators.isEmpty
                        ? _buildEmptyState(primary, userScope.isSuperAdmin)
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(28, 8, 28, 28),
                            itemCount: aggregators.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 12),
                            itemBuilder: (context, index) {
                              return _AggregatorCard(
                                config: aggregators[index],
                                canEdit: userScope.isSuperAdmin,
                                onEdit: () =>
                                    _openAggregatorDialog(aggregators[index]),
                                onToggle: (enabled) => _toggleAggregator(
                                  aggregators[index],
                                  enabled,
                                ),
                                onDelete: () =>
                                    _deleteAggregator(aggregators[index]),
                              );
                            },
                          ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildToolbar({
    required Color primary,
    required bool isDark,
    required int activeCount,
    required double avgCommission,
    required int branchOverrideCount,
    required bool canEdit,
  }) {
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final border = isDark
        ? const Color(0xFF3C4043).withOpacity(0.45)
        : Colors.black.withOpacity(0.06);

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
          _MetricPill(
            icon: Icons.hub_outlined,
            label: 'Active aggregators',
            value: activeCount.toString(),
            color: primary,
          ),
          _MetricPill(
            icon: Icons.percent_rounded,
            label: 'Avg commission',
            value: '${avgCommission.toStringAsFixed(1)}%',
            color: Colors.orange,
          ),
          _MetricPill(
            icon: Icons.delivery_dining_rounded,
            label: 'Rider costing',
            value: 'Per delivery',
            color: Colors.teal,
          ),
          _MetricPill(
            icon: Icons.account_tree_outlined,
            label: 'Branch overrides',
            value: branchOverrideCount.toString(),
            color: Colors.indigo,
          ),
          if (_seedingDefaults)
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: primary),
            ),
          if (canEdit)
            ElevatedButton.icon(
              onPressed: () => _openAggregatorDialog(null),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add Aggregator'),
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(Color primary, bool canEdit) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.hub_outlined, size: 56, color: primary.withOpacity(0.35)),
          const SizedBox(height: 16),
          Text(
            'No aggregators configured',
            style: TextStyle(
              color: Theme.of(context).textTheme.bodyLarge?.color,
              fontWeight: FontWeight.w800,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Add Rafeeq, Keeta, or your own source to track fees correctly.',
            style:
                TextStyle(color: Theme.of(context).textTheme.bodySmall?.color),
          ),
          if (canEdit) ...[
            const SizedBox(height: 18),
            ElevatedButton.icon(
              onPressed: _ensureDefaults,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Create Default Aggregators'),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _toggleAggregator(
    AggregatorConfig config,
    bool enabled,
  ) async {
    try {
      await _service.upsertConfig(config.copyWith(isActive: enabled));
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Could not update aggregator: $e'),
      );
    }
  }

  Future<void> _deleteAggregator(AggregatorConfig config) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title:
            Text(config.isBuiltIn ? 'Disable Aggregator' : 'Delete Aggregator'),
        content: Text(
          config.isBuiltIn
              ? '${config.name} is a built-in source. It will be disabled, not deleted.'
              : 'Delete ${config.name}? Existing orders keep their saved deductions.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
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
      await _service.deleteConfig(config);
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Could not remove aggregator: $e'),
      );
    }
  }

  Future<void> _openAggregatorDialog(AggregatorConfig? config) async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final branchIds = userScope.isSuperAdmin
        ? await _loadAllBranchIds()
        : (userScope.branchIds.toSet().toList()..sort());
    if (branchIds.isNotEmpty) {
      await branchFilter.loadBranchNames(branchIds);
    }
    if (!mounted) return;
    final branches = branchIds
        .map(
            (id) => _BranchOption(id: id, name: branchFilter.getBranchName(id)))
        .toList();

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _AggregatorFormDialog(
        initial: config,
        branchOptions: branches,
        onSave: (next) => _service.upsertConfig(next),
      ),
    );
  }

  Future<List<String>> _loadAllBranchIds() async {
    final snap = await FirebaseFirestore.instance
        .collection(AppConstants.collectionBranch)
        .get();
    return snap.docs.map((doc) => doc.id).toList()..sort();
  }
}

class _BranchOption {
  final String id;
  final String name;

  const _BranchOption({required this.id, required this.name});
}

class _MetricPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _MetricPill({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: Theme.of(context).textTheme.bodySmall?.color,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AggregatorCard extends StatelessWidget {
  final AggregatorConfig config;
  final bool canEdit;
  final VoidCallback onEdit;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;

  const _AggregatorCard({
    required this.config,
    required this.canEdit,
    required this.onEdit,
    required this.onToggle,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final commissionText = [
      if (config.commissionPercent > 0)
        '${config.commissionPercent.toStringAsFixed(2)}%',
      if (config.commissionPerOrder > 0)
        CurrencyFormatter.format(config.commissionPerOrder),
    ].join(' + ');
    final riderLabel = config.riderMode == AggregatorService.riderModeAggregator
        ? 'Aggregator rider - no assignment'
        : 'Own rider - auto/manual';

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF303134) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: config.isActive
              ? primary.withOpacity(0.24)
              : theme.dividerColor.withOpacity(0.7),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: primary.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.delivery_dining_rounded, color: primary),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        config.name,
                        style: TextStyle(
                          color: theme.textTheme.bodyLarge?.color,
                          fontWeight: FontWeight.w900,
                          fontSize: 16,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _Tag(
                      text: config.sourceKey,
                      color: Colors.blueGrey,
                    ),
                    if (config.isBuiltIn) ...[
                      const SizedBox(width: 8),
                      const _Tag(text: 'Built-in', color: Colors.teal),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _InfoChip(
                      icon: Icons.percent_rounded,
                      text: commissionText.isEmpty
                          ? 'No commission set'
                          : commissionText,
                      color: Colors.orange,
                    ),
                    _InfoChip(
                      icon: Icons.delivery_dining_rounded,
                      text:
                          '$riderLabel - ${CurrencyFormatter.format(config.riderRatePerDelivery)}',
                      color: config.riderMode == AggregatorService.riderModeOwn
                          ? Colors.indigo
                          : Colors.green,
                    ),
                    if (config.branchRates.isNotEmpty)
                      _InfoChip(
                        icon: Icons.account_tree_outlined,
                        text:
                            '${config.branchRates.length} branch override${config.branchRates.length == 1 ? '' : 's'}',
                        color: Colors.indigo,
                      ),
                    if (config.sourceKey == 'rafeeq')
                      _InfoChip(
                        icon: Icons.route_outlined,
                        text: config.apiIntegration?.enabled == true
                            ? 'Rafeeq API ${config.apiIntegration?.dispatchMode == 'on_prepared' ? 'auto' : 'manual'}'
                            : 'Rafeeq API off',
                        color: config.apiIntegration?.enabled == true
                            ? Colors.teal
                            : Colors.blueGrey,
                      ),
                    if (config.sourceKey == 'sendit')
                      _InfoChip(
                        icon: Icons.alt_route_rounded,
                        text: config.senditIntegration?.autoDispatch == true
                            ? 'Sendit Auto-Dispatch'
                            : config.senditIntegration?.fallback == true
                                ? 'Sendit Fallback'
                                : 'Sendit Dispatch Off',
                        color: config.senditIntegration?.autoDispatch == true ||
                                config.senditIntegration?.fallback == true
                            ? Colors.indigo
                            : Colors.blueGrey,
                      ),
                    if (config.orderApiConfig != null && config.orderApiConfig!.enabled)
                      _InfoChip(
                        icon: config.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusConnected
                            ? Icons.cloud_done_outlined
                            : config.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusError
                                ? Icons.cloud_off_outlined
                                : Icons.cloud_queue_outlined,
                        text: config.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusConnected
                            ? 'Orders Connected'
                            : config.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusError
                                ? 'Connection Error'
                                : config.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusPolling
                                    ? 'Polling Orders'
                                    : 'Orders Off',
                        color: config.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusConnected
                            ? Colors.green
                            : config.orderApiConfig!.connectionStatus == AggregatorApiConfig.statusError
                                ? Colors.red
                                : Colors.blueGrey,
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          Switch(
            value: config.isActive,
            onChanged: canEdit ? onToggle : null,
            activeColor: primary,
          ),
          if (canEdit) ...[
            IconButton(
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined),
              tooltip: 'Edit aggregator',
            ),
            IconButton(
              onPressed: onDelete,
              icon: Icon(
                config.isBuiltIn
                    ? Icons.block_rounded
                    : Icons.delete_outline_rounded,
              ),
              tooltip: config.isBuiltIn ? 'Disable aggregator' : 'Delete',
            ),
          ],
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;

  const _InfoChip({
    required this.icon,
    required this.text,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  final String text;
  final Color color;

  const _Tag({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }
}

class _AggregatorFormDialog extends StatefulWidget {
  final AggregatorConfig? initial;
  final List<_BranchOption> branchOptions;
  final Future<void> Function(AggregatorConfig config) onSave;

  const _AggregatorFormDialog({
    required this.initial,
    required this.branchOptions,
    required this.onSave,
  });

  @override
  State<_AggregatorFormDialog> createState() => _AggregatorFormDialogState();
}

class _AggregatorFormDialogState extends State<_AggregatorFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _sourceController;
  late final TextEditingController _logoUrlController;
  late final TextEditingController _percentController;
  late final TextEditingController _fixedController;
  late final TextEditingController _riderRateController;
  late final TextEditingController _rafeeqBaseUrlController;
  late final TextEditingController _rafeeqDefaultLocationController;
  late final TextEditingController _rafeeqVehicleChoiceController;
  late final Map<String, _BranchRateEditState> _branchRateStates;
  late final Map<String, TextEditingController>
      _rafeeqBranchLocationControllers;
  late bool _isActive;
  late String _riderMode;
  late bool _rafeeqApiEnabled;
  late String _rafeeqEnvironment;
  late String _rafeeqDispatchMode;
  late bool _senditAutoDispatch;
  late bool _senditFallback;
  late Map<String, bool> _senditBranchAutoDispatch;
  late Map<String, bool> _senditBranchFallback;
  // ── Order API Integration fields ──
  late final TextEditingController _orderApiKeyController;
  late final TextEditingController _orderApiSecretController;
  late final TextEditingController _orderStoreIdController;
  late final TextEditingController _orderBaseUrlController;
  late final Map<String, TextEditingController> _orderBranchStoreIdControllers;
  late bool _orderApiEnabled;
  late String _orderApiEnvironment;
  late bool _orderAutoAccept;
  late int _orderPollingInterval;
  bool _showApiKey = false;
  bool _showApiSecret = false;
  bool _isTestingOrderApi = false;
  bool _isSaving = false;
  bool _isTestingRafeeq = false;
  bool _sourceManuallyEdited = false;

  bool get _isRafeeqSource =>
      AggregatorService.normalizeSource(_sourceController.text) == 'rafeeq';

  bool get _isSenditSource =>
      AggregatorService.normalizeSource(_sourceController.text) == 'sendit';

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _nameController = TextEditingController(text: initial?.name ?? '');
    _sourceController = TextEditingController(text: initial?.sourceKey ?? '');
    _logoUrlController = TextEditingController(text: initial?.logoUrl ?? '');
    _percentController = TextEditingController(
      text: initial == null || initial.commissionPercent == 0
          ? ''
          : initial.commissionPercent.toStringAsFixed(2),
    );
    _fixedController = TextEditingController(
      text: initial == null || initial.commissionPerOrder == 0
          ? ''
          : initial.commissionPerOrder.toStringAsFixed(2),
    );
    _riderRateController = TextEditingController(
      text: initial == null || initial.riderRatePerDelivery == 0
          ? ''
          : initial.riderRatePerDelivery.toStringAsFixed(2),
    );
    final rafeqApi = initial?.apiIntegration ??
        (AggregatorService.normalizeSource(initial?.sourceKey) == 'rafeeq'
            ? RafeeqApiIntegrationConfig.disabled()
            : RafeeqApiIntegrationConfig.disabled());
    _rafeeqApiEnabled = rafeqApi.enabled;
    _rafeeqEnvironment = rafeqApi.environment;
    _rafeeqDispatchMode = rafeqApi.dispatchMode;
    _rafeeqBaseUrlController = TextEditingController(text: rafeqApi.baseUrl);
    _rafeeqDefaultLocationController =
        TextEditingController(text: rafeqApi.defaultLocationId);
    _rafeeqVehicleChoiceController =
        TextEditingController(text: rafeqApi.vehicleChoice.toString());
    _isActive = initial?.isActive ?? true;
    _riderMode = initial?.riderMode ?? AggregatorService.riderModeAggregator;
    final senditApi = initial?.senditIntegration ?? SenditIntegrationConfig.disabled();
    _senditAutoDispatch = senditApi.autoDispatch;
    _senditFallback = senditApi.fallback;
    _senditBranchAutoDispatch = Map.from(senditApi.branchAutoDispatch);
    _senditBranchFallback = Map.from(senditApi.branchFallback);
    // ── Order API Integration init ──
    final orderApi = initial?.orderApiConfig ?? AggregatorApiConfig.disabled();
    _orderApiEnabled = orderApi.enabled;
    _orderApiEnvironment = orderApi.environment;
    _orderAutoAccept = orderApi.autoAcceptOrders;
    _orderPollingInterval = orderApi.pollingIntervalMinutes;
    _orderApiKeyController = TextEditingController(text: orderApi.apiKey);
    _orderApiSecretController = TextEditingController(text: orderApi.apiSecret);
    _orderStoreIdController = TextEditingController(text: orderApi.storeId);
    _orderBaseUrlController = TextEditingController(text: orderApi.baseUrl);
    _branchRateStates = {
      for (final branch in widget.branchOptions)
        branch.id: _BranchRateEditState(
          branchId: branch.id,
          initial: initial?.branchRates[branch.id],
        )
    };
    _rafeeqBranchLocationControllers = {
      for (final branch in widget.branchOptions)
        branch.id: TextEditingController(
          text: rafeqApi.branchLocationIds[branch.id] ?? '',
        ),
    };
    _orderBranchStoreIdControllers = {
      for (final branch in widget.branchOptions)
        branch.id: TextEditingController(
          text: orderApi.branchStoreIds[branch.id] ?? '',
        ),
    };

    if (initial == null) {
      _nameController.addListener(_syncSourceFromName);
    }
    _sourceController.addListener(_handleSourceChanged);
  }

  @override
  void dispose() {
    _nameController.removeListener(_syncSourceFromName);
    _sourceController.removeListener(_handleSourceChanged);
    _nameController.dispose();
    _sourceController.dispose();
    _logoUrlController.dispose();
    _percentController.dispose();
    _fixedController.dispose();
    _riderRateController.dispose();
    _rafeeqBaseUrlController.dispose();
    _rafeeqDefaultLocationController.dispose();
    _rafeeqVehicleChoiceController.dispose();
    for (final state in _branchRateStates.values) {
      state.dispose();
    }
    for (final controller in _rafeeqBranchLocationControllers.values) {
      controller.dispose();
    }
    _orderApiKeyController.dispose();
    _orderApiSecretController.dispose();
    _orderStoreIdController.dispose();
    _orderBaseUrlController.dispose();
    for (final controller in _orderBranchStoreIdControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _syncSourceFromName() {
    if (_sourceManuallyEdited) return;
    _sourceController.text =
        AggregatorService.normalizeSource(_nameController.text);
  }

  void _handleSourceChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isEditing = widget.initial != null;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: EdgeInsets.zero,
      contentPadding: EdgeInsets.zero,
      title: Container(
        padding: const EdgeInsets.fromLTRB(22, 20, 18, 14),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Row(
          children: [
            Icon(Icons.hub_outlined, color: primary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                isEditing ? 'Edit Aggregator' : 'Add Aggregator',
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
            ),
            IconButton(
              onPressed: _isSaving ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Aggregator name',
                    hintText: 'Rafeeq, Keeta, Custom Delivery Partner',
                    prefixIcon: Icon(Icons.business_rounded),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'Aggregator name is required';
                    }
                    if (value.trim().length > 60) {
                      return 'Name must be 60 characters or less';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _sourceController,
                  enabled: widget.initial?.isBuiltIn != true,
                  onChanged: (_) =>
                      setState(() => _sourceManuallyEdited = true),
                  decoration: const InputDecoration(
                    labelText: 'Order source key',
                    hintText: 'keeta',
                    prefixIcon: Icon(Icons.tag_rounded),
                  ),
                  validator: (value) {
                    final key = AggregatorService.normalizeSource(value);
                    if (key.isEmpty) return 'Source key is required';
                    if (const {
                      'pos',
                      'app',
                      'website',
                      'qr_table',
                      'whatsapp',
                    }.contains(key)) {
                      return 'This source is reserved';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _logoUrlController,
                  decoration: const InputDecoration(
                    labelText: 'Receipt logo URL',
                    hintText: 'https://example.com/talabat-logo.png',
                    helperText:
                        'Optional. Used only on customer receipts; text badge is used if empty.',
                    prefixIcon: Icon(Icons.image_outlined),
                  ),
                  validator: (value) {
                    final text = value?.trim() ?? '';
                    if (text.isEmpty) return null;
                    final uri = Uri.tryParse(text);
                    if (uri == null ||
                        uri.host.trim().isEmpty ||
                        !(uri.scheme == 'https' || uri.scheme == 'http')) {
                      return 'Enter a valid http or https image URL';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 18),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: primary.withOpacity(0.18)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline_rounded,
                          color: primary, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Aggregator rider disables internal rider assignment. Own rider uses your normal auto/manual rider flow. These rates feed order labels, analytics, export reports, profit/loss, and cashflow.',
                          style: TextStyle(
                            color: theme.textTheme.bodyMedium?.color,
                            fontSize: 12.5,
                            height: 1.35,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: _numberField(
                        controller: _percentController,
                        label: 'Percentage per order',
                        suffix: '%',
                        max: 100,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _numberField(
                        controller: _fixedController,
                        label: 'Commission per order',
                        suffix: 'QAR',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _riderMode,
                        decoration: const InputDecoration(
                          labelText: 'Rider assignment mode',
                          helperText:
                              'Aggregator = third party handles rider. Own = auto/manual assignment.',
                          prefixIcon: Icon(Icons.delivery_dining_rounded),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: AggregatorService.riderModeAggregator,
                            child: Text('Aggregator rider'),
                          ),
                          DropdownMenuItem(
                            value: AggregatorService.riderModeOwn,
                            child: Text('Own rider'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value != null) setState(() => _riderMode = value);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _numberField(
                        controller: _riderRateController,
                        label: 'Rider rate per delivery',
                        suffix: 'QAR',
                      ),
                    ),
                  ],
                ),
                if (widget.branchOptions.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _buildBranchOverridesSection(theme),
                ],
                if (_isRafeeqSource) ...[
                  const SizedBox(height: 16),
                  _buildRafeeqIntegrationSection(theme),
                ],
                if (_isSenditSource) ...[
                  const SizedBox(height: 16),
                  _buildSenditIntegrationSection(theme),
                ],
                const SizedBox(height: 16),
                _buildOrderIntegrationSection(theme),
                const SizedBox(height: 14),
                SwitchListTile(
                  value: _isActive,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Active'),
                  subtitle: Text(
                    _isActive
                        ? 'Orders from this source count as aggregator orders.'
                        : 'Existing orders remain unchanged; new calculations ignore this source.',
                  ),
                  onChanged: (value) => setState(() => _isActive = value),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton.icon(
          onPressed: _isSaving ? null : _save,
          icon: _isSaving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.save_rounded, size: 18),
          label: Text(_isSaving ? 'Saving...' : 'Save Aggregator'),
          style: ElevatedButton.styleFrom(
            backgroundColor: primary,
            foregroundColor: Colors.white,
          ),
        ),
      ],
    );
  }

  Widget _numberField({
    required TextEditingController controller,
    required String label,
    required String suffix,
    double? max,
    bool enabled = true,
  }) {
    return TextFormField(
      controller: controller,
      enabled: enabled,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
      ),
      validator: (value) {
        if (!enabled) return null;
        final text = value?.trim() ?? '';
        if (text.isEmpty) return null;
        final parsed = double.tryParse(text.replaceAll(',', ''));
        if (parsed == null) return 'Enter a valid number';
        if (parsed < 0) return 'Cannot be negative';
        if (max != null && parsed > max) return 'Max ${max.toStringAsFixed(0)}';
        return null;
      },
    );
  }

  Widget _buildBranchOverridesSection(ThemeData theme) {
    final enabledCount =
        _branchRateStates.values.where((state) => state.isEnabled).length;

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ExpansionTile(
        initiallyExpanded: enabledCount > 0,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading:
            Icon(Icons.account_tree_outlined, color: theme.colorScheme.primary),
        title: const Text(
          'Branch-specific commission & rider rules',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: Text(
          enabledCount == 0
              ? 'All branches use the global rates above'
              : '$enabledCount branch override${enabledCount == 1 ? '' : 's'} active',
        ),
        children: [
          for (final branch in widget.branchOptions)
            _buildBranchRateRow(branch, _branchRateStates[branch.id]!, theme),
        ],
      ),
    );
  }

  Widget _buildBranchRateRow(
    _BranchOption branch,
    _BranchRateEditState state,
    ThemeData theme,
  ) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withOpacity(0.55),
        border: Border.all(color: theme.dividerColor.withOpacity(0.7)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Switch(
                value: state.isEnabled,
                onChanged: (value) => setState(() => state.isEnabled = value),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      branch.name,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      state.isEnabled
                          ? 'Overrides commission, rider rate, and rider assignment mode'
                          : 'Uses global aggregator settlement and rider mode',
                      style: TextStyle(
                        color: theme.textTheme.bodySmall?.color,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (state.isEnabled) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _numberField(
                    controller: state.percentController,
                    label: 'Branch percentage',
                    suffix: '%',
                    max: 100,
                    enabled: state.isEnabled,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _numberField(
                    controller: state.fixedController,
                    label: 'Branch commission',
                    suffix: 'QAR',
                    enabled: state.isEnabled,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: state.riderMode,
                    decoration: const InputDecoration(
                      labelText: 'Branch rider mode',
                      helperText:
                          'Aggregator disables assignment; own uses your riders.',
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: AggregatorService.riderModeAggregator,
                        child: Text('Aggregator rider'),
                      ),
                      DropdownMenuItem(
                        value: AggregatorService.riderModeOwn,
                        child: Text('Own rider'),
                      ),
                    ],
                    onChanged: state.isEnabled
                        ? (value) {
                            if (value != null) {
                              setState(() => state.riderMode = value);
                            }
                          }
                        : null,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _numberField(
                    controller: state.riderRateController,
                    label: 'Branch rider rate',
                    suffix: 'QAR',
                    enabled: state.isEnabled,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRafeeqIntegrationSection(ThemeData theme) {
    final primary = theme.colorScheme.primary;
    final isQa = _rafeeqEnvironment == RafeeqApiIntegrationConfig.qaEnvironment;
    if (isQa &&
        _rafeeqBaseUrlController.text != RafeeqApiIntegrationConfig.qaBaseUrl) {
      _rafeeqBaseUrlController.text = RafeeqApiIntegrationConfig.qaBaseUrl;
    }

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ExpansionTile(
        initiallyExpanded: _rafeeqApiEnabled,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: Icon(Icons.route_outlined, color: primary),
        title: const Text(
          'Rafeeq Last Mile API',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: Text(
          _rafeeqApiEnabled
              ? 'Server-side dispatch is enabled. Credentials stay in Firebase Functions.'
              : 'Enable only after branch location IDs are correct.',
        ),
        children: [
          SwitchListTile(
            value: _rafeeqApiEnabled,
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable Rafeeq dispatch'),
            subtitle: const Text(
              'Manual mode creates delivery from order screens; auto mode creates it when KDS marks the order prepared.',
            ),
            onChanged: (value) => setState(() => _rafeeqApiEnabled = value),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: primary.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: primary.withOpacity(0.18)),
            ),
            child: Text(
              'QA is pinned to ${RafeeqApiIntegrationConfig.qaBaseUrl}. Production calls remain blocked by the backend unless explicitly enabled in Functions.',
              style: TextStyle(
                color: theme.textTheme.bodyMedium?.color,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _rafeeqEnvironment,
                  decoration: const InputDecoration(
                    labelText: 'Environment',
                    prefixIcon: Icon(Icons.cloud_queue_rounded),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: RafeeqApiIntegrationConfig.qaEnvironment,
                      child: Text('QA'),
                    ),
                    DropdownMenuItem(
                      value: RafeeqApiIntegrationConfig.productionEnvironment,
                      child: Text('Production'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    setState(() {
                      _rafeeqEnvironment = value;
                      if (value == RafeeqApiIntegrationConfig.qaEnvironment) {
                        _rafeeqBaseUrlController.text =
                            RafeeqApiIntegrationConfig.qaBaseUrl;
                      }
                    });
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _rafeeqDispatchMode,
                  decoration: const InputDecoration(
                    labelText: 'Dispatch mode',
                    prefixIcon: Icon(Icons.send_time_extension_outlined),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: 'manual',
                      child: Text('Manual'),
                    ),
                    DropdownMenuItem(
                      value: 'on_prepared',
                      child: Text('Auto on prepared'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _rafeeqDispatchMode = value);
                    }
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _rafeeqBaseUrlController,
            enabled: !isQa,
            decoration: const InputDecoration(
              labelText: 'Base URL',
              prefixIcon: Icon(Icons.link_rounded),
            ),
            validator: (value) {
              if (!_isRafeeqSource || !_rafeeqApiEnabled) return null;
              final text = value?.trim() ?? '';
              if (text.isEmpty) return 'Rafeeq base URL is required';
              final parsed = Uri.tryParse(text);
              if (parsed == null || parsed.scheme != 'https') {
                return 'Use a valid HTTPS URL';
              }
              if (_rafeeqEnvironment ==
                      RafeeqApiIntegrationConfig.qaEnvironment &&
                  text != RafeeqApiIntegrationConfig.qaBaseUrl) {
                return 'QA must use the Rafeeq QA base URL';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _rafeeqDefaultLocationController,
                  enabled: _rafeeqApiEnabled,
                  decoration: const InputDecoration(
                    labelText: 'Default location ID',
                    prefixIcon: Icon(Icons.store_mall_directory_outlined),
                  ),
                  validator: (value) {
                    if (!_isRafeeqSource || !_rafeeqApiEnabled) return null;
                    if ((value ?? '').trim().isEmpty) {
                      return 'Location ID is required';
                    }
                    return null;
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: _rafeeqVehicleChoiceController,
                  enabled: _rafeeqApiEnabled,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Vehicle choice',
                    prefixIcon: Icon(Icons.two_wheeler_rounded),
                  ),
                  validator: (value) {
                    if (!_isRafeeqSource || !_rafeeqApiEnabled) return null;
                    final parsed = int.tryParse((value ?? '').trim());
                    if (parsed == null || parsed <= 0) {
                      return 'Enter a valid vehicle choice';
                    }
                    return null;
                  },
                ),
              ),
            ],
          ),
          if (widget.branchOptions.isNotEmpty) ...[
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Branch location IDs',
                style: TextStyle(
                  color: theme.textTheme.titleSmall?.color,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            const SizedBox(height: 8),
            for (final branch in widget.branchOptions)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: TextFormField(
                  controller: _rafeeqBranchLocationControllers[branch.id],
                  enabled: _rafeeqApiEnabled,
                  decoration: InputDecoration(
                    labelText: branch.name,
                    hintText:
                        'Blank uses default ${_rafeeqDefaultLocationController.text.trim().isEmpty ? RafeeqApiIntegrationConfig.qaLocationId : _rafeeqDefaultLocationController.text.trim()}',
                    prefixIcon: const Icon(Icons.location_on_outlined),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: _isTestingRafeeq ? null : _testRafeeqConnection,
              icon: _isTestingRafeeq
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.wifi_tethering_rounded),
              label: Text(_isTestingRafeeq ? 'Testing...' : 'Test Saved Setup'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final percent = _parseMoney(_percentController);
    final fixed = _parseMoney(_fixedController);
    final riderRate = _parseMoney(_riderRateController);
    final branchRates = <String, AggregatorBranchRate>{};
    for (final entry in _branchRateStates.entries) {
      final rate = entry.value.toRate();
      if (rate != null) branchRates[entry.key] = rate;
    }
    final hasBranchRate = branchRates.values.any((rate) => rate.hasAnyRate);

    if (percent == 0 && fixed == 0 && riderRate == 0 && !hasBranchRate) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save with zero deductions?'),
          content: const Text(
            'This aggregator will be counted in orders, but it will not deduct commission or rider cost until rates are added.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Review'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save Anyway'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    setState(() => _isSaving = true);
    try {
      final initial = widget.initial;
      final rafeqBranchLocationIds = <String, String>{};
      for (final entry in _rafeeqBranchLocationControllers.entries) {
        final value = entry.value.text.trim();
        if (value.isNotEmpty) rafeqBranchLocationIds[entry.key] = value;
      }
      final apiIntegration = _isRafeeqSource
          ? RafeeqApiIntegrationConfig(
              enabled: _rafeeqApiEnabled,
              provider: RafeeqApiIntegrationConfig.providerKey,
              environment: _rafeeqEnvironment,
              baseUrl: _rafeeqBaseUrlController.text.trim().isNotEmpty
                  ? _rafeeqBaseUrlController.text.trim()
                  : RafeeqApiIntegrationConfig.qaBaseUrl,
              defaultLocationId:
                  _rafeeqDefaultLocationController.text.trim().isNotEmpty
                      ? _rafeeqDefaultLocationController.text.trim()
                      : RafeeqApiIntegrationConfig.qaLocationId,
              branchLocationIds: rafeqBranchLocationIds,
              dispatchMode: _rafeeqDispatchMode,
              vehicleChoice: int.tryParse(
                    _rafeeqVehicleChoiceController.text.trim(),
                  ) ??
                  1,
            )
          : null;
      final senditIntegration = _isSenditSource
          ? SenditIntegrationConfig(
              autoDispatch: _senditAutoDispatch,
              fallback: _senditFallback,
              branchAutoDispatch: _senditBranchAutoDispatch,
              branchFallback: _senditBranchFallback,
            )
          : null;
      final orderBranchStoreIds = <String, String>{};
      for (final entry in _orderBranchStoreIdControllers.entries) {
        final value = entry.value.text.trim();
        if (value.isNotEmpty) orderBranchStoreIds[entry.key] = value;
      }
      final orderApiConfig = _orderApiEnabled || _orderApiKeyController.text.trim().isNotEmpty
          ? AggregatorApiConfig(
              enabled: _orderApiEnabled,
              apiKey: _orderApiKeyController.text.trim(),
              apiSecret: _orderApiSecretController.text.trim(),
              storeId: _orderStoreIdController.text.trim(),
              baseUrl: _orderBaseUrlController.text.trim(),
              environment: _orderApiEnvironment,
              pollingIntervalMinutes: _orderPollingInterval,
              autoAcceptOrders: _orderAutoAccept,
              connectionStatus: initial?.orderApiConfig?.connectionStatus ??
                  AggregatorApiConfig.statusNotConfigured,
              branchStoreIds: orderBranchStoreIds,
            )
          : null;
      final config = AggregatorConfig(
        id: initial?.id ?? '',
        name: _nameController.text.trim(),
        sourceKey: AggregatorService.normalizeSource(_sourceController.text),
        isActive: _isActive,
        isBuiltIn: initial?.isBuiltIn ?? false,
        logoUrl: _logoUrlController.text.trim(),
        commissionPercent: percent.clamp(0, 100).toDouble(),
        commissionPerOrder: fixed < 0 ? 0 : fixed,
        riderRatePerDelivery: riderRate < 0 ? 0 : riderRate,
        riderMode: AggregatorService.normalizeRiderMode(_riderMode),
        branchRates: branchRates,
        apiIntegration: apiIntegration,
        senditIntegration: senditIntegration,
        orderApiConfig: orderApiConfig,
        createdAt: initial?.createdAt,
        updatedAt: initial?.updatedAt,
      );
      await widget.onSave(config);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Could not save aggregator: $e'),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  double _parseMoney(TextEditingController controller) {
    return double.tryParse(controller.text.replaceAll(',', '').trim()) ?? 0.0;
  }

  Future<void> _testRafeeqConnection() async {
    setState(() => _isTestingRafeeq = true);
    try {
      final result = await RafeeqDeliveryService().healthCheck(pingApi: true);
      if (!mounted) return;
      final ping = result['ping'] is Map
          ? Map<String, dynamic>.from(result['ping'] as Map)
          : const <String, dynamic>{};
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Rafeeq connection OK${ping['latencyMs'] == null ? '' : ' · ${ping['latencyMs']} ms'}',
          ),
          backgroundColor: Colors.green.shade700,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Rafeeq test failed: $e'));
    } finally {
      if (mounted) setState(() => _isTestingRafeeq = false);
    }
  }

  Widget _buildSenditIntegrationSection(ThemeData theme) {
    final primary = theme.colorScheme.primary;

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ExpansionTile(
        initiallyExpanded: _senditAutoDispatch || _senditFallback,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: Icon(Icons.alt_route_rounded, color: primary),
        title: const Text(
          'Sendit Fleet Integration',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: const Text(
          'Configure automatic dispatch and fallback settings for the Sendit driver aggregator.',
        ),
        children: [
          SwitchListTile(
            value: _senditAutoDispatch,
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable Auto-Dispatch'),
            subtitle: const Text(
              'Automatically route accepted orders from website or bot directly to Sendit drivers.',
            ),
            onChanged: (value) => setState(() => _senditAutoDispatch = value),
          ),
          SwitchListTile(
            value: _senditFallback,
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable Fallback Dispatch'),
            subtitle: const Text(
              'Route orders to Sendit if own fleet drivers are offline or busy.',
            ),
            onChanged: (value) => setState(() => _senditFallback = value),
          ),
          if (widget.branchOptions.isNotEmpty) ...[
            const Divider(),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Branch-specific Dispatch rules',
                style: TextStyle(
                  color: theme.textTheme.titleSmall?.color,
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                ),
              ),
            ),
            const SizedBox(height: 10),
            for (final branch in widget.branchOptions)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface.withOpacity(0.4),
                  border: Border.all(color: theme.dividerColor.withOpacity(0.5)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      branch.name,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Auto-Dispatch', style: TextStyle(fontSize: 12)),
                            value: _senditBranchAutoDispatch[branch.id] ?? false,
                            onChanged: (val) {
                              setState(() {
                                _senditBranchAutoDispatch[branch.id] = val == true;
                              });
                            },
                          ),
                        ),
                        Expanded(
                          child: CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Fallback', style: TextStyle(fontSize: 12)),
                            value: _senditBranchFallback[branch.id] ?? false,
                            onChanged: (val) {
                              setState(() {
                                _senditBranchFallback[branch.id] = val == true;
                              });
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildOrderIntegrationSection(ThemeData theme) {
    final primary = theme.colorScheme.primary;
    final config = widget.initial?.orderApiConfig;
    final hasStatus = config != null && config.enabled;

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(12),
      ),
      child: ExpansionTile(
        initiallyExpanded: _orderApiEnabled,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        leading: Icon(Icons.sync_alt_rounded, color: primary),
        title: const Text(
          'Order API Integration',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: Text(
          _orderApiEnabled
              ? 'Receive orders directly from aggregator API.'
              : 'Automatically fetch incoming orders from this aggregator.',
        ),
        children: [
          SwitchListTile(
            value: _orderApiEnabled,
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable Order Integration'),
            subtitle: const Text(
              'Backend service will poll aggregator API or listen to webhooks for new orders.',
            ),
            onChanged: (value) => setState(() => _orderApiEnabled = value),
          ),
          if (_orderApiEnabled) ...[
            const Divider(),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    value: _orderApiEnvironment,
                    decoration: const InputDecoration(
                      labelText: 'Environment',
                      prefixIcon: Icon(Icons.cloud_queue_rounded),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: AggregatorApiConfig.envSandbox,
                        child: Text('Sandbox / QA'),
                      ),
                      DropdownMenuItem(
                        value: AggregatorApiConfig.envProduction,
                        child: Text('Production'),
                      ),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() {
                        _orderApiEnvironment = value;
                      });
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField<int>(
                    value: _orderPollingInterval,
                    decoration: const InputDecoration(
                      labelText: 'Polling Interval',
                      prefixIcon: Icon(Icons.timer_outlined),
                    ),
                    items: const [
                      DropdownMenuItem(value: 1, child: Text('1 min')),
                      DropdownMenuItem(value: 2, child: Text('2 min')),
                      DropdownMenuItem(value: 5, child: Text('5 min')),
                      DropdownMenuItem(value: 10, child: Text('10 min')),
                      DropdownMenuItem(value: 15, child: Text('15 min')),
                    ],
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() {
                        _orderPollingInterval = value;
                      });
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _orderApiKeyController,
              enabled: _orderApiEnabled,
              obscureText: !_showApiKey,
              decoration: InputDecoration(
                labelText: 'API Key',
                prefixIcon: const Icon(Icons.vpn_key_outlined),
                suffixIcon: IconButton(
                  icon: Icon(
                    _showApiKey ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _showApiKey = !_showApiKey),
                ),
              ),
              validator: (value) {
                if (_orderApiEnabled && (value ?? '').trim().isEmpty) {
                  return 'API Key is required when integration is enabled';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _orderApiSecretController,
              enabled: _orderApiEnabled,
              obscureText: !_showApiSecret,
              decoration: InputDecoration(
                labelText: 'API Secret (Optional)',
                prefixIcon: const Icon(Icons.security_outlined),
                suffixIcon: IconButton(
                  icon: Icon(
                    _showApiSecret ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () => setState(() => _showApiSecret = !_showApiSecret),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _orderStoreIdController,
                    enabled: _orderApiEnabled,
                    decoration: const InputDecoration(
                      labelText: 'Store / Merchant ID',
                      prefixIcon: Icon(Icons.storefront_outlined),
                    ),
                    validator: (value) {
                      if (_orderApiEnabled && (value ?? '').trim().isEmpty) {
                        return 'Store/Merchant ID is required';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextFormField(
                    controller: _orderBaseUrlController,
                    enabled: _orderApiEnabled,
                    decoration: const InputDecoration(
                      labelText: 'API URL Override (Optional)',
                      prefixIcon: Icon(Icons.link_rounded),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              value: _orderAutoAccept,
              contentPadding: EdgeInsets.zero,
              title: const Text('Auto-Accept Orders'),
              subtitle: const Text(
                'Automatically mark orders as Accepted and push to KDS without manual approval.',
              ),
              onChanged: (value) => setState(() => _orderAutoAccept = value),
            ),
            if (widget.branchOptions.isNotEmpty) ...[
              const Divider(),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Branch-specific Store IDs',
                  style: TextStyle(
                    color: theme.textTheme.titleSmall?.color,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              for (final branch in widget.branchOptions)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: TextFormField(
                    controller: _orderBranchStoreIdControllers[branch.id],
                    enabled: _orderApiEnabled,
                    decoration: InputDecoration(
                      labelText: branch.name,
                      hintText: 'Uses default ${_orderStoreIdController.text.trim().isEmpty ? 'Store ID' : _orderStoreIdController.text.trim()}',
                      prefixIcon: const Icon(Icons.location_on_outlined),
                    ),
                  ),
                ),
            ],
            if (hasStatus) ...[
              const Divider(),
              const SizedBox(height: 8),
              _buildStatusIndicator(theme, config),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: _isTestingOrderApi ? null : _testOrderApiConnection,
                icon: _isTestingOrderApi
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.wifi_tethering_rounded),
                label: Text(_isTestingOrderApi ? 'Testing...' : 'Test Saved Setup'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _formatLastSync(DateTime? dt) {
    if (dt == null) return 'Never';
    final diff = DateTime.now().difference(dt.toLocal());
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${dt.toLocal().day}/${dt.toLocal().month} ${dt.toLocal().hour}:${dt.toLocal().minute.toString().padLeft(2, '0')}';
  }

  Widget _buildStatusIndicator(ThemeData theme, AggregatorApiConfig config) {
    Color statusColor = Colors.grey;
    String statusText = 'Not Configured';
    IconData statusIcon = Icons.info_outline;

    switch (config.connectionStatus) {
      case AggregatorApiConfig.statusConnected:
        statusColor = Colors.green;
        statusText = 'Connected';
        statusIcon = Icons.check_circle_outline;
        break;
      case AggregatorApiConfig.statusError:
        statusColor = Colors.red;
        statusText = 'Connection Error';
        statusIcon = Icons.error_outline;
        break;
      case AggregatorApiConfig.statusPolling:
        statusColor = Colors.blue;
        statusText = 'Polling Active';
        statusIcon = Icons.sync;
        break;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(statusIcon, color: statusColor, size: 16),
            const SizedBox(width: 6),
            Text(
              'Status: $statusText',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: statusColor,
              ),
            ),
          ],
        ),
        if (config.lastPolledAt != null) ...[
          const SizedBox(height: 4),
          Text(
            'Last Sync: ${_formatLastSync(config.lastPolledAt)}',
            style: TextStyle(
              fontSize: 12,
              color: theme.textTheme.bodySmall?.color,
            ),
          ),
        ],
        if (config.lastError != null && config.lastError!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.red.withOpacity(0.08),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.red.withOpacity(0.18)),
            ),
            child: Text(
              config.lastError!,
              style: const TextStyle(
                color: Colors.red,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _testOrderApiConnection() async {
    final id = widget.initial?.id;
    if (id == null || id.isEmpty) {
      showAppErrorDialog(
        context,
        Exception('Please save the aggregator config first before testing the connection.'),
      );
      return;
    }
    setState(() => _isTestingOrderApi = true);
    try {
      final result = await AggregatorOrderIntegrationService().testConnection(id);
      if (!mounted) return;
      
      final success = result['success'] == true;
      final message = result['message']?.toString() ?? (success ? 'Connection test succeeded!' : 'Connection test failed.');
      
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Colors.green.shade700,
          ),
        );
      } else {
        showAppErrorDialog(
          context,
          Exception(message),
        );
      }
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Connection test failed: $e'));
    } finally {
      if (mounted) setState(() => _isTestingOrderApi = false);
    }
  }
}

class _BranchRateEditState {
  final String branchId;
  final TextEditingController percentController;
  final TextEditingController fixedController;
  final TextEditingController riderRateController;
  bool isEnabled;
  String riderMode;

  _BranchRateEditState({
    required this.branchId,
    AggregatorBranchRate? initial,
  })  : isEnabled = initial?.isEnabled ?? false,
        riderMode = initial?.riderMode ?? AggregatorService.riderModeAggregator,
        percentController = TextEditingController(
          text: initial == null || initial.commissionPercent == 0
              ? ''
              : initial.commissionPercent.toStringAsFixed(2),
        ),
        fixedController = TextEditingController(
          text: initial == null || initial.commissionPerOrder == 0
              ? ''
              : initial.commissionPerOrder.toStringAsFixed(2),
        ),
        riderRateController = TextEditingController(
          text: initial == null || initial.riderRatePerDelivery == 0
              ? ''
              : initial.riderRatePerDelivery.toStringAsFixed(2),
        );

  AggregatorBranchRate? toRate() {
    if (!isEnabled) return null;
    return AggregatorBranchRate(
      branchId: branchId,
      isEnabled: true,
      commissionPercent:
          _parseController(percentController).clamp(0, 100).toDouble(),
      commissionPerOrder: _parseController(fixedController),
      riderRatePerDelivery: _parseController(riderRateController),
      riderMode: AggregatorService.normalizeRiderMode(riderMode),
    );
  }

  void dispose() {
    percentController.dispose();
    fixedController.dispose();
    riderRateController.dispose();
  }

  static double _parseController(TextEditingController controller) {
    final parsed =
        double.tryParse(controller.text.replaceAll(',', '').trim()) ?? 0.0;
    return parsed < 0 ? 0 : parsed;
  }
}
