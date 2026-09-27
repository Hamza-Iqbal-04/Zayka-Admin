import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../services/settings/rider_assignment_config_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/AppErrorDialog.dart';

class RiderAssignmentSettingsScreen extends StatefulWidget {
  const RiderAssignmentSettingsScreen({super.key});

  @override
  State<RiderAssignmentSettingsScreen> createState() =>
      _RiderAssignmentSettingsScreenState();
}

class _RiderAssignmentSettingsScreenState
    extends State<RiderAssignmentSettingsScreen> {
  final RiderAssignmentConfigService _configService =
      RiderAssignmentConfigService();

  // ── Local editing state ────────────────────────────────────────────────────
  bool _isSaving = false;
  bool _isResetting = false;

  // These are initialised once the first config fetch completes and then
  // owned entirely by the user's edits (the stream does NOT overwrite them).
  bool? _autoAssignEnabled;
  String? _triggerPoint;
  bool? _fallbackToManual;
  int? _maxTriedRiders;
  int? _assignmentTimeoutSeconds;
  bool? _useRafeeqPrimary;

  // ── Branch selector ────────────────────────────────────────────────────────
  String? _selectedBranchId; // null = Global Default
  bool _hasCustomOverride = false;
  List<Map<String, String>> _branches = [];

  // ── Reload trigger ────────────────────────────────────────────────────────
  // _configFuture is replaced on branch change or save, which causes
  // FutureBuilder to re-run automatically.
  late Future<RiderAssignmentConfig> _configFuture;

  @override
  void initState() {
    super.initState();
    _configFuture = _loadConfig();
    _fetchBranches();
  }

  Future<void> _fetchBranches() async {
    try {
      final snap = await FirebaseFirestore.instance.collection('Branch').get();
      if (mounted) {
        setState(() {
          _branches = snap.docs.map((doc) {
            final data = doc.data();
            return {
              'id': doc.id,
              'name': (data['name'] ?? data['branchName'] ?? doc.id).toString(),
            };
          }).toList();
        });
      }
    } catch (e) {
      debugPrint('Error fetching branch list for settings: $e');
    }
  }

  Future<RiderAssignmentConfig> _loadConfig() =>
      _configService.getConfig(branchId: _selectedBranchId);

  void _applyConfig(RiderAssignmentConfig config) {
    _autoAssignEnabled = config.autoAssignEnabled;
    _triggerPoint = config.triggerPoint;
    _fallbackToManual = config.fallbackToManual;
    _maxTriedRiders = config.maxTriedRiders;
    _assignmentTimeoutSeconds = config.assignmentTimeoutSeconds;
    _useRafeeqPrimary = config.useRafeeqPrimary;
  }

  Future<void> _selectBranch(String? branchId) async {
    final hasOverride = branchId != null
        ? await _configService.hasBranchOverride(branchId)
        : false;
    if (!mounted) return;
    setState(() {
      _selectedBranchId = branchId;
      _hasCustomOverride = hasOverride;
      // Replacing _configFuture triggers FutureBuilder to re-run
      _configFuture = _loadConfig();
      // Reset local edits so they're overwritten by the fresh fetch
      _autoAssignEnabled = null;
    });
  }

  Future<void> _resetBranchToGlobal() async {
    if (_selectedBranchId == null) return;
    setState(() => _isResetting = true);
    try {
      await _configService.deleteBranchOverride(_selectedBranchId!);
      // Force reload so we see the inherited global values
      final hasOverride = await _configService.hasBranchOverride(_selectedBranchId!);
      if (!mounted) return;
      setState(() {
        _hasCustomOverride = hasOverride;
        _configFuture = _loadConfig();
        _autoAssignEnabled = null; // triggers FutureBuilder to re-apply
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Row(
              children: [
                Icon(Icons.refresh_rounded, color: Colors.white),
                SizedBox(width: 8),
                Text('Branch settings reset to global defaults!'),
              ],
            ),
            backgroundColor: context.appColors.info,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to reset branch override: $e'),
        );
      }
    } finally {
      if (mounted) setState(() => _isResetting = false);
    }
  }

  Future<void> _saveSettings() async {
    // Guard: ensure local state is initialised before reading it
    if (_autoAssignEnabled == null) return;
    setState(() => _isSaving = true);
    try {
      final newConfig = RiderAssignmentConfig(
        maxTriedRiders: _maxTriedRiders!,
        assignmentTimeoutSeconds: _assignmentTimeoutSeconds!,
        useRafeeqPrimary: _useRafeeqPrimary!,
        autoAssignEnabled: _autoAssignEnabled!,
        triggerPoint: _triggerPoint!,
        fallbackToManual: _fallbackToManual!,
      );

      await _configService.saveConfig(newConfig, branchId: _selectedBranchId);

      if (_selectedBranchId != null) {
        _hasCustomOverride = true;
      }

      // Force a fresh Firestore read so subsequent re-opens see the saved value
      if (mounted) {
        setState(() {
          _configFuture = _loadConfig();
        });
      }

      if (mounted) {
        final targetLabel = _selectedBranchId == null
            ? 'Global defaults'
            : _getBranchName(_selectedBranchId!);

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle_rounded, color: Colors.white),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Rider assignment settings saved for $targetLabel!'),
                ),
              ],
            ),
            backgroundColor: context.appColors.success,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to save rider assignment settings: $e'),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  String _getBranchName(String id) {
    final match = _branches.firstWhere(
      (b) => b['id'] == id,
      orElse: () => {'name': id},
    );
    return match['name'] ?? id;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return FutureBuilder<RiderAssignmentConfig>(
      future: _configFuture,
      builder: (context, snapshot) {
        // Show spinner only on the very first load (no local state yet)
        if (_autoAssignEnabled == null) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(
              child: Text(
                'Failed to load settings. Please retry.',
                style: TextStyle(color: colors.danger),
              ),
            );
          }
          // Apply config from Firestore into local editing state
          if (snapshot.hasData) {
            // Schedule post-frame to avoid setState-in-build
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _autoAssignEnabled == null) {
                setState(() => _applyConfig(snapshot.data!));
              }
            });
          }
          return const Center(child: CircularProgressIndicator());
        }

        final totalSearchMinutes =
            ((_maxTriedRiders! * _assignmentTimeoutSeconds!) / 60)
                .toStringAsFixed(1);

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Top Bar: Multi-Branch Selector
                    _buildBranchSelectorCard(colors),
                    const SizedBox(height: 20),

                    // Section 1: Activation & Timing
                    _buildActivationCard(colors),
                    const SizedBox(height: 20),

                    // Section 2: Dispatch Broadcast & Limits
                    _buildDispatchLimitsCard(colors, totalSearchMinutes),
                    const SizedBox(height: 20),

                    // Section 3: Integration & Strategy
                    _buildStrategyCard(colors),
                    const SizedBox(height: 32),

                    // Floating/Bottom Save Bar
                    _buildSaveBar(colors),
                    const SizedBox(height: 40),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBranchSelectorCard(AppThemeColors colors) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 12, y: 4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.storefront_rounded,
                    color: colors.primary, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Target Store / Branch Scope',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Select a branch to configure custom per-branch dispatch rules, or edit Global Defaults.',
                      style: TextStyle(color: colors.textMuted, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.border),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String?>(
                      value: _selectedBranchId,
                      isExpanded: true,
                      icon: Icon(Icons.keyboard_arrow_down_rounded,
                          color: colors.primary),
                      dropdownColor: colors.surface,
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Row(
                            children: [
                              Icon(Icons.public_rounded,
                                  size: 18, color: colors.primary),
                              const SizedBox(width: 10),
                              Text(
                                'Global Default Rules (All Branches)',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: colors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        ..._branches.map((b) => DropdownMenuItem<String?>(
                              value: b['id'],
                              child: Row(
                                children: [
                                  Icon(Icons.store_rounded,
                                      size: 18, color: colors.textSecondary),
                                  const SizedBox(width: 10),
                                  Text(
                                    b['name'] ?? b['id']!,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            )),
                      ],
                      onChanged: (val) => _selectBranch(val),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              if (_selectedBranchId != null) ...[
                if (_hasCustomOverride) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: colors.success.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: colors.success.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle,
                            size: 14, color: colors.success),
                        const SizedBox(width: 6),
                        Text(
                          'Custom Branch Override',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: colors.success,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: _isResetting ? null : _resetBranchToGlobal,
                    icon: _isResetting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.undo_rounded, size: 16),
                    label: const Text('Reset to Global'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.danger,
                      side: BorderSide(
                          color: colors.danger.withValues(alpha: 0.4)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                    ),
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: colors.info.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: colors.info.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.link_rounded, size: 14, color: colors.info),
                        const SizedBox(width: 6),
                        Text(
                          'Inheriting Global Defaults',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: colors.info,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActivationCard(AppThemeColors colors) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 12, y: 4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Icon(Icons.power_settings_new_rounded,
                    color: colors.primary, size: 22),
                const SizedBox(width: 10),
                Text(
                  'Auto-Assignment & Timing Setup',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: _autoAssignEnabled!,
            onChanged: (val) => setState(() => _autoAssignEnabled = val),
            title: Text(
              'Enable Automatic Rider Assignment',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'When enabled, delivery orders automatically initiate nearby rider searching upon reaching the trigger stage.',
              style: TextStyle(color: colors.textMuted, fontSize: 13),
            ),
            activeColor: colors.primary,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          ),
          if (_autoAssignEnabled!) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Trigger Assignment Stage',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Choose when the dispatch engine starts searching for available riders.',
                    style: TextStyle(color: colors.textMuted, fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _buildTriggerOptionCard(
                          colors: colors,
                          value: 'on_accept',
                          title: 'On Order Accept (Preparing)',
                          description:
                              'Recommended for minimum customer wait time. Search starts immediately when store accepts order.',
                          icon: Icons.flash_on_rounded,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildTriggerOptionCard(
                          colors: colors,
                          value: 'on_prepared',
                          title: 'On Order Prepared (Kitchen Ready)',
                          description:
                              'Rider search starts only after kitchen marks food as fully prepared. Avoids rider waiting at store.',
                          icon: Icons.restaurant_rounded,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const Divider(height: 1),
          SwitchListTile(
            value: _fallbackToManual!,
            onChanged: (val) => setState(() => _fallbackToManual = val),
            title: Text(
              'Fallback to Manual Assignment on Timeout',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'If auto-assignment exhausts max rider attempts or fails to find a rider, mark order status as "Needs Rider Assignment" for manual dispatch.',
              style: TextStyle(color: colors.textMuted, fontSize: 13),
            ),
            activeColor: colors.primary,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          ),
        ],
      ),
    );
  }

  Widget _buildTriggerOptionCard({
    required AppThemeColors colors,
    required String value,
    required String title,
    required String description,
    required IconData icon,
  }) {
    final isSelected = _triggerPoint == value;

    return InkWell(
      onTap: () => setState(() => _triggerPoint = value),
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isSelected
              ? colors.primary.withValues(alpha: 0.08)
              : colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? colors.primary : colors.border,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: isSelected ? colors.primary : colors.textMuted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: isSelected ? colors.primary : colors.textPrimary,
                    ),
                  ),
                ),
                Radio<String>(
                  value: value,
                  groupValue: _triggerPoint,
                  onChanged: (val) {
                    if (val != null) setState(() => _triggerPoint = val);
                  },
                  activeColor: colors.primary,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: TextStyle(
                fontSize: 12,
                color: colors.textSecondary,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDispatchLimitsCard(
      AppThemeColors colors, String totalSearchMinutes) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 12, y: 4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Icon(Icons.timer_outlined, color: colors.primary, size: 22),
                const SizedBox(width: 10),
                Text(
                  'Dispatch Timeout & Rider Retry Limits',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: colors.info.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'Max Cycle: ~$totalSearchMinutes mins',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: colors.info,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                // Max Tried Riders
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Maximum Rider Contact Attempts',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'How many nearest available riders to notify sequentially before timing out.',
                            style: TextStyle(
                                color: colors.textMuted, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: colors.surfaceSubtle,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.border),
                      ),
                      child: Text(
                        '$_maxTriedRiders riders',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: colors.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: _maxTriedRiders!.toDouble(),
                  min: 1,
                  max: 10,
                  divisions: 9,
                  label: '$_maxTriedRiders riders',
                  activeColor: colors.primary,
                  onChanged: (val) =>
                      setState(() => _maxTriedRiders = val.round()),
                ),
                const SizedBox(height: 16),
                const Divider(),
                const SizedBox(height: 16),

                // Assignment Timeout Seconds
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Per-Rider Acceptance Timeout',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Time allowed for each rider to accept FCM order dispatch before passing to next nearest rider.',
                            style: TextStyle(
                                color: colors.textMuted, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: colors.surfaceSubtle,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.border),
                      ),
                      child: Text(
                        '$_assignmentTimeoutSeconds sec',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: colors.primary,
                        ),
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: _assignmentTimeoutSeconds!.toDouble(),
                  min: 15,
                  max: 120,
                  divisions: 7,
                  label: '$_assignmentTimeoutSeconds sec',
                  activeColor: colors.primary,
                  onChanged: (val) =>
                      setState(() => _assignmentTimeoutSeconds = val.round()),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStrategyCard(AppThemeColors colors) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 12, y: 4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Icon(Icons.alt_route_rounded, color: colors.primary, size: 22),
                const SizedBox(width: 10),
                Text(
                  'Third-Party & Aggregator Dispatch Strategy',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            value: _useRafeeqPrimary!,
            onChanged: (val) => setState(() => _useRafeeqPrimary = val),
            title: Text(
              'Use Qore / Rafeeq Delivery as Primary Fleet',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Prioritize external 3PL rider dispatch API over in-house rider pool for delivery orders.',
              style: TextStyle(color: colors.textMuted, fontSize: 13),
            ),
            activeColor: colors.primary,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          ),
        ],
      ),
    );
  }

  Widget _buildSaveBar(AppThemeColors colors) {
    final targetLabel = _selectedBranchId == null
        ? 'Global Defaults'
        : _getBranchName(_selectedBranchId!);

    return Row(
      children: [
        Icon(
          _selectedBranchId == null ? Icons.public_rounded : Icons.store_rounded,
          size: 18,
          color: colors.textMuted,
        ),
        const SizedBox(width: 8),
        Text(
          'Targeting: $targetLabel',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: colors.textMuted,
          ),
        ),
        const Spacer(),
        ElevatedButton.icon(
          onPressed: (_isSaving || _autoAssignEnabled == null) ? null : _saveSettings,
          icon: _isSaving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.save_rounded, size: 20),
          label: Text(
            _isSaving ? 'Saving Changes...' : 'Save Configuration',
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            elevation: 2,
          ),
        ),
      ],
    );
  }
}
