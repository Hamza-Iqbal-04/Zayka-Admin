import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';

import '../../Widgets/BranchFilterService.dart';
import '../../main.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../utils/currency_formatter.dart';
import '../../constants.dart';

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

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: StreamBuilder<List<AggregatorConfig>>(
        stream: _service.streamConfigs(),
        builder: (context, snapshot) {
          final aggregators = snapshot.data ?? const <AggregatorConfig>[];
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update aggregator: $e')),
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not remove aggregator: $e')),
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
        ? 'Aggregator rider'
        : 'Own rider';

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
  late final TextEditingController _percentController;
  late final TextEditingController _fixedController;
  late final TextEditingController _riderRateController;
  late final Map<String, _BranchRateEditState> _branchRateStates;
  late bool _isActive;
  late String _riderMode;
  bool _isSaving = false;
  bool _sourceManuallyEdited = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _nameController = TextEditingController(text: initial?.name ?? '');
    _sourceController = TextEditingController(text: initial?.sourceKey ?? '');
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
    _isActive = initial?.isActive ?? true;
    _riderMode = initial?.riderMode ?? AggregatorService.riderModeAggregator;
    _branchRateStates = {
      for (final branch in widget.branchOptions)
        branch.id: _BranchRateEditState(
          branchId: branch.id,
          initial: initial?.branchRates[branch.id],
        )
    };

    if (initial == null) {
      _nameController.addListener(_syncSourceFromName);
    }
  }

  @override
  void dispose() {
    _nameController.removeListener(_syncSourceFromName);
    _nameController.dispose();
    _sourceController.dispose();
    _percentController.dispose();
    _fixedController.dispose();
    _riderRateController.dispose();
    for (final state in _branchRateStates.values) {
      state.dispose();
    }
    super.dispose();
  }

  void _syncSourceFromName() {
    if (_sourceManuallyEdited) return;
    _sourceController.text =
        AggregatorService.normalizeSource(_nameController.text);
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
                  onChanged: (_) => _sourceManuallyEdited = true,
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
                          labelText: 'Delivery rider handled by',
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
          'Branch-specific commission',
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
                          ? 'Uses custom aggregator settlement for this branch'
                          : 'Uses global aggregator settlement',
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
                      labelText: 'Branch rider handled by',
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
      final config = AggregatorConfig(
        id: initial?.id ?? '',
        name: _nameController.text.trim(),
        sourceKey: AggregatorService.normalizeSource(_sourceController.text),
        isActive: _isActive,
        isBuiltIn: initial?.isBuiltIn ?? false,
        commissionPercent: percent.clamp(0, 100).toDouble(),
        commissionPerOrder: fixed < 0 ? 0 : fixed,
        riderRatePerDelivery: riderRate < 0 ? 0 : riderRate,
        riderMode: AggregatorService.normalizeRiderMode(_riderMode),
        branchRates: branchRates,
        createdAt: initial?.createdAt,
        updatedAt: initial?.updatedAt,
      );
      await widget.onSave(config);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not save aggregator: $e')),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  double _parseMoney(TextEditingController controller) {
    return double.tryParse(controller.text.replaceAll(',', '').trim()) ?? 0.0;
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
