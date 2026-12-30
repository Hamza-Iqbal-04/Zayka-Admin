// lib/Screens/settings/PosOrderSettingsScreen.dart
// POS order workflow settings (global & per-branch override):
// - Auto-accept timer (POS-only)
// - Dine-In service mode (table_service | counter_service | hybrid)
// - Optional Buzzer / Table-Tent # field for counter-service dine-in

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/pos/pos_order_settings_service.dart';
import '../../theme/app_theme_tokens.dart';

class PosOrderSettingsScreen extends StatefulWidget {
  final bool embedded;

  const PosOrderSettingsScreen({
    super.key,
    this.embedded = true,
  });

  @override
  State<PosOrderSettingsScreen> createState() => _PosOrderSettingsScreenState();
}

class _PosOrderSettingsScreenState extends State<PosOrderSettingsScreen> {
  static const List<int> _presetSeconds = [10, 15, 20, 30, 45, 60, 120, 300];

  final PosOrderSettingsService _service = PosOrderSettingsService.instance;
  final TextEditingController _customSecondsCtrl = TextEditingController();

  String _selectedBranchId = ''; // '' = Global default
  bool _autoAcceptEnabled = PosAutoAcceptConfig.defaultEnabled;
  int _autoAcceptSeconds = PosAutoAcceptConfig.defaultSeconds;
  DineInServiceMode _dineInServiceMode =
      PosAutoAcceptConfig.defaultDineInServiceMode;
  bool _showPagerFieldInCounterMode =
      PosAutoAcceptConfig.defaultShowPagerFieldInCounterMode;
  bool _dirty = false;
  bool _isSaving = false;
  bool _isRefreshing = false;
  String? _statusMessage;
  bool _isSuperAdmin = false;
  List<String> _assignedBranchIds = const [];
  bool _didInitScope = false;

  @override
  void initState() {
    super.initState();
    _service.addListener(_onServiceUpdated);
    _syncFormFromService(force: true);
    _service.ensureLoaded();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      final scope = context.read<UserScopeService>();
      final nextIsSuper = scope.isSuperAdmin || scope.isDevAdmin;
      final nextAssigned = scope.branchIds
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      final changed = nextIsSuper != _isSuperAdmin ||
          nextAssigned.join('|') != _assignedBranchIds.join('|');
      _isSuperAdmin = nextIsSuper;
      _assignedBranchIds = nextAssigned;
      if (!_didInitScope || changed) {
        _didInitScope = true;
        if (!_isSuperAdmin &&
            _selectedBranchId.isEmpty &&
            _assignedBranchIds.isNotEmpty) {
          _selectedBranchId = _assignedBranchIds.first;
          _syncFormFromService(force: true);
        }
        if (_assignedBranchIds.isNotEmpty) {
          context.read<BranchFilterService>().loadBranchNames(_assignedBranchIds);
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceUpdated);
    _customSecondsCtrl.dispose();
    super.dispose();
  }

  void _onServiceUpdated() {
    if (!mounted) return;
    if (!_dirty) {
      _syncFormFromService(force: false);
    } else {
      setState(() {});
    }
  }

  void _syncFormFromService({required bool force}) {
    final cfg = _service.resolveForBranch(
      _selectedBranchId.isEmpty ? null : _selectedBranchId,
    );
    if (!mounted) return;
    setState(() {
      _autoAcceptEnabled = cfg.autoAcceptEnabled;
      _autoAcceptSeconds = cfg.autoAcceptSeconds;
      _dineInServiceMode = cfg.dineInServiceMode;
      _showPagerFieldInCounterMode = cfg.showPagerFieldInCounterMode;
      _customSecondsCtrl.text = cfg.autoAcceptSeconds.toString();
      if (force) {
        _dirty = false;
        _statusMessage = null;
      }
    });
  }

  String _formatDelay(int seconds) {
    final s = PosAutoAcceptConfig.clampSeconds(seconds);
    if (s % 60 == 0) {
      final m = s ~/ 60;
      return m == 1 ? '1 min' : '$m mins';
    }
    return '${s}s';
  }

  int? _validatedCustomSeconds() {
    final raw = _customSecondsCtrl.text.trim();
    final parsed = int.tryParse(raw);
    if (parsed == null) return null;
    if (parsed < PosAutoAcceptConfig.minSeconds ||
        parsed > PosAutoAcceptConfig.maxSeconds) {
      return null;
    }
    return parsed;
  }

  String _resolveActor() {
    final scope = context.read<UserScopeService>();
    return scope.userEmail.isNotEmpty
        ? scope.userEmail
        : (scope.userIdentifier.isNotEmpty ? scope.userIdentifier : 'admin');
  }

  Future<void> _refreshFromServer() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    try {
      await _service.refreshFromServer();
      if (!mounted) return;
      _syncFormFromService(force: true);
      setState(() {
        _statusMessage = 'Synced latest settings from Firebase.';
      });
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, e, title: 'Sync Failed');
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  Future<void> _applyGlobalToAllBranches() async {
    int effectiveSeconds = _autoAcceptSeconds;
    if (_autoAcceptEnabled) {
      final custom = _validatedCustomSeconds();
      if (custom == null) {
        showAppErrorDialog(
          context,
          Exception(
            'Enter a valid auto-accept delay between '
            '${PosAutoAcceptConfig.minSeconds} and '
            '${PosAutoAcceptConfig.maxSeconds} seconds.',
          ),
          title: 'Invalid Delay',
        );
        return;
      }
      effectiveSeconds = custom;
    }

    final overrides = _service.overriddenBranchIds;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apply to All Branches?'),
        content: Text(
          overrides.isEmpty
              ? 'Save these settings as the Global Default for every branch?'
              : 'This will save these settings as Global Default and clear custom overrides on ${overrides.length} branch(es) (${overrides.join(', ')}) so every branch uses them immediately.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Apply to All'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isSaving = true;
      _statusMessage = null;
    });
    try {
      await _service.saveGlobalAndApplyToAllBranches(
        autoAcceptEnabled: _autoAcceptEnabled,
        autoAcceptSeconds: effectiveSeconds,
        dineInServiceMode: _dineInServiceMode,
        showPagerFieldInCounterMode: _showPagerFieldInCounterMode,
        updatedBy: _resolveActor(),
      );
      if (!mounted) return;
      setState(() {
        _autoAcceptSeconds = effectiveSeconds;
        _customSecondsCtrl.text = effectiveSeconds.toString();
        _dirty = false;
        _statusMessage = 'Saved to Firebase and applied to ALL branches.';
      });
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, e, title: 'Save Failed');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _save() async {
    int effectiveSeconds = _autoAcceptSeconds;
    if (_autoAcceptEnabled) {
      final custom = _validatedCustomSeconds();
      if (custom == null) {
        showAppErrorDialog(
          context,
          Exception(
            'Enter a valid auto-accept delay between '
            '${PosAutoAcceptConfig.minSeconds} and '
            '${PosAutoAcceptConfig.maxSeconds} seconds.',
          ),
          title: 'Invalid Delay',
        );
        return;
      }
      effectiveSeconds = custom;
    }

    setState(() {
      _isSaving = true;
      _statusMessage = null;
    });
    try {
      await _service.saveConfig(
        branchId: _selectedBranchId.isEmpty ? null : _selectedBranchId,
        autoAcceptEnabled: _autoAcceptEnabled,
        autoAcceptSeconds: effectiveSeconds,
        dineInServiceMode: _dineInServiceMode,
        showPagerFieldInCounterMode: _showPagerFieldInCounterMode,
        updatedBy: _resolveActor(),
      );
      if (!mounted) return;
      setState(() {
        _autoAcceptSeconds = effectiveSeconds;
        _customSecondsCtrl.text = effectiveSeconds.toString();
        _dirty = false;
        _statusMessage = _selectedBranchId.isEmpty
            ? 'Global POS order setting saved to Firebase.'
            : 'Branch override saved to Firebase.';
      });
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        e,
        title: 'Save Failed',
      );
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _resetToGlobal() async {
    if (_selectedBranchId.isEmpty) return;
    setState(() {
      _isSaving = true;
      _statusMessage = null;
    });
    try {
      final scope = context.read<UserScopeService>();
      final actor = scope.userEmail.isNotEmpty
          ? scope.userEmail
          : (scope.userIdentifier.isNotEmpty ? scope.userIdentifier : 'admin');
      await _service.clearBranchOverride(
        branchId: _selectedBranchId,
        updatedBy: actor,
      );
      if (!mounted) return;
      _syncFormFromService(force: true);
      setState(() {
        _statusMessage = 'Branch now inherits Global Default.';
      });
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        e,
        title: 'Reset Failed',
      );
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final branchFilter = context.watch<BranchFilterService>();
    // Reactively stay in sync with UserScopeService branch updates
    try {
      final scope = context.watch<UserScopeService>();
      final nextSuper = scope.isSuperAdmin || scope.isDevAdmin;
      final nextAssigned = scope.branchIds
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      _isSuperAdmin = nextSuper;
      _assignedBranchIds = nextAssigned;
      if (!_isSuperAdmin &&
          _selectedBranchId.isEmpty &&
          _assignedBranchIds.isNotEmpty) {
        _selectedBranchId = _assignedBranchIds.first;
      }
    } catch (_) {}
    final hasOverride = _selectedBranchId.isNotEmpty &&
        _service.hasBranchOverride(_selectedBranchId);
    final overriddenBranches = _service.overriddenBranchIds;
    final syncError = _service.lastSyncError;
    final isSynced = _service.isSynced;

    final body = SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Scope selector
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.storefront_rounded, size: 18, color: primary),
                      const SizedBox(width: 8),
                      Text(
                        'Scope',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      InkWell(
                        onTap: _isRefreshing ? null : _refreshFromServer,
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: (syncError != null
                                    ? const Color(0xFFEF4444)
                                    : (isSynced
                                        ? const Color(0xFF10B981)
                                        : const Color(0xFFF59E0B)))
                                .withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                syncError != null
                                    ? Icons.cloud_off_rounded
                                    : (isSynced
                                        ? Icons.cloud_done_rounded
                                        : Icons.sync_rounded),
                                size: 13,
                                color: syncError != null
                                    ? const Color(0xFFDC2626)
                                    : (isSynced
                                        ? const Color(0xFF059669)
                                        : const Color(0xFFD97706)),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _isRefreshing
                                    ? 'Syncing...'
                                    : (syncError != null
                                        ? 'Sync error (tap to retry)'
                                        : (isSynced
                                            ? 'Synced with Firebase'
                                            : 'Connecting...')),
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: syncError != null
                                      ? const Color(0xFFDC2626)
                                      : (isSynced
                                          ? const Color(0xFF059669)
                                          : const Color(0xFFD97706)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (_selectedBranchId.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: (hasOverride ? primary : colors.textMuted)
                                .withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            hasOverride
                                ? 'Branch Override'
                                : 'Using Global Default',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: hasOverride ? primary : colors.textMuted,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_isSuperAdmin)
                    StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: FirebaseFirestore.instance
                          .collection(AppConstants.collectionBranch)
                          .snapshots(),
                      builder: (context, snap) {
                        final branchMap = <String, String>{
                          for (final id in _assignedBranchIds)
                            id: branchFilter.getBranchName(id),
                        };
                        for (final doc in snap.data?.docs ?? const []) {
                          final data = doc.data();
                          final name = data['name']?.toString().trim();
                          branchMap[doc.id] =
                              (name != null && name.isNotEmpty) ? name : doc.id;
                        }
                        final sortedIds = branchMap.keys.toList()..sort();
                        final validSelected = (_selectedBranchId.isEmpty ||
                                sortedIds.contains(_selectedBranchId))
                            ? _selectedBranchId
                            : '';
                        return DropdownButtonFormField<String>(
                          value: validSelected,
                          decoration: InputDecoration(
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                          ),
                          items: [
                            const DropdownMenuItem<String>(
                              value: '',
                              child: Text('Global Default (All Branches)'),
                            ),
                            ...sortedIds.map(
                              (id) => DropdownMenuItem<String>(
                                value: id,
                                child: Text(
                                  overriddenBranches.contains(id)
                                      ? '${branchMap[id]} (Override)'
                                      : branchMap[id]!,
                                ),
                              ),
                            ),
                          ],
                          onChanged: (value) {
                            if (value == null || value == _selectedBranchId) {
                              return;
                            }
                            _selectedBranchId = value;
                            _syncFormFromService(force: true);
                          },
                        );
                      },
                    )
                  else
                    DropdownButtonFormField<String>(
                      value: _assignedBranchIds.contains(_selectedBranchId)
                          ? _selectedBranchId
                          : (_assignedBranchIds.isNotEmpty
                              ? _assignedBranchIds.first
                              : null),
                      decoration: InputDecoration(
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                      ),
                      items: _assignedBranchIds
                          .map(
                            (id) => DropdownMenuItem<String>(
                              value: id,
                              child: Text(branchFilter.getBranchName(id)),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null || value == _selectedBranchId) return;
                        _selectedBranchId = value;
                        _syncFormFromService(force: true);
                      },
                    ),
                  if (_selectedBranchId.isEmpty &&
                      _isSuperAdmin &&
                      overriddenBranches.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color:
                              const Color(0xFFF59E0B).withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.warning_amber_rounded,
                            size: 18,
                            color: Color(0xFFD97706),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${overriddenBranches.length} branch(es) have custom overrides (${overriddenBranches.map(branchFilter.getBranchName).join(', ')}) and will ignore Global edits unless cleared.',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed:
                                _isSaving ? null : _applyGlobalToAllBranches,
                            child: const Text('Apply to All'),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (hasOverride) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _isSaving ? null : _resetToGlobal,
                        icon: const Icon(Icons.restore_rounded, size: 16),
                        label: const Text('Reset to Global Default'),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Main auto-accept card
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.timer_outlined,
                          color: primary,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Auto Order Accept Timer (POS Only)',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _autoAcceptEnabled
                                  ? 'New POS orders start in Pending and automatically move to Preparing after ${_formatDelay(_autoAcceptSeconds)}.'
                                  : 'Turned OFF: new POS orders skip Pending, go directly to Preparing, and print KOT immediately.',
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Switch(
                        value: _autoAcceptEnabled,
                        onChanged: (val) {
                          setState(() {
                            _autoAcceptEnabled = val;
                            _dirty = true;
                            _statusMessage = null;
                          });
                        },
                      ),
                    ],
                  ),

                  const SizedBox(height: 18),

                  // Flow preview banner
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.04)
                          : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: (_autoAcceptEnabled
                                ? const Color(0xFFF59E0B)
                                : const Color(0xFF10B981))
                            .withValues(alpha: 0.35),
                      ),
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _flowChip('POS Order Created', primary),
                        Icon(
                          Icons.arrow_forward_rounded,
                          size: 16,
                          color: colors.textMuted,
                        ),
                        if (_autoAcceptEnabled) ...[
                          _flowChip(
                            'Pending (${_formatDelay(_autoAcceptSeconds)})',
                            const Color(0xFFF59E0B),
                          ),
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 16,
                            color: colors.textMuted,
                          ),
                        ],
                        _flowChip(
                          _autoAcceptEnabled
                              ? 'Preparing (Auto)'
                              : 'Preparing (Instant)',
                          const Color(0xFF10B981),
                        ),
                      ],
                    ),
                  ),

                  if (_autoAcceptEnabled) ...[
                    const SizedBox(height: 20),
                    Text(
                      'Select Auto-Accept Time',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _presetSeconds.map((sec) {
                        final selected = _autoAcceptSeconds == sec;
                        return ChoiceChip(
                          label: Text(_formatDelay(sec)),
                          selected: selected,
                          selectedColor: primary.withValues(alpha: 0.16),
                          labelStyle: TextStyle(
                            fontWeight:
                                selected ? FontWeight.w800 : FontWeight.w600,
                            color: selected ? primary : colors.textPrimary,
                          ),
                          onSelected: (_) {
                            setState(() {
                              _autoAcceptSeconds = sec;
                              _customSecondsCtrl.text = sec.toString();
                              _dirty = true;
                              _statusMessage = null;
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        SizedBox(
                          width: 180,
                          child: TextField(
                            controller: _customSecondsCtrl,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            decoration: InputDecoration(
                              labelText: 'Custom (seconds)',
                              hintText: 'e.g. 30',
                              helperText:
                                  '${PosAutoAcceptConfig.minSeconds}–${PosAutoAcceptConfig.maxSeconds} sec',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 12,
                              ),
                            ),
                            onChanged: (val) {
                              final parsed = int.tryParse(val.trim());
                              setState(() {
                                if (parsed != null &&
                                    parsed >= PosAutoAcceptConfig.minSeconds &&
                                    parsed <= PosAutoAcceptConfig.maxSeconds) {
                                  _autoAcceptSeconds = parsed;
                                }
                                _dirty = true;
                                _statusMessage = null;
                              });
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Kitchen staff can still manually accept or reject any Pending order before the timer finishes.',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],

                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3B82F6).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFF3B82F6).withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.info_outline_rounded,
                          size: 18,
                          color: Color(0xFF3B82F6),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Applies strictly to POS orders (Dine-in, Takeaway, Delivery created at POS). '
                            'Kiosk orders (paid at cashier), QR table orders, Aggregator orders, and Website/App orders are NOT affected.',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textPrimary,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  if (_statusMessage != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFF10B981).withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.check_circle_rounded,
                            color: Color(0xFF10B981),
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _statusMessage!,
                              style: const TextStyle(
                                color: Color(0xFF047857),
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (_dirty)
                        TextButton(
                          onPressed: _isSaving
                              ? null
                              : () => _syncFormFromService(force: true),
                          child: const Text('Discard'),
                        ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        onPressed: _isSaving ? null : _save,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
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
                        label: Text(_isSaving ? 'Saving...' : 'Save Settings'),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Dine-In Service Mode card (Food Court / Counter vs Fixed Tables vs Hybrid)
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: colors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.table_restaurant_rounded,
                          color: primary,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Dine-In Service Mode',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Choose whether Dine-In orders require fixed tables or run in mall food-court / counter mode using daily Token #.',
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  ...DineInServiceMode.values.map((mode) {
                    final selected = _dineInServiceMode == mode;
                    final IconData icon;
                    switch (mode) {
                      case DineInServiceMode.tableService:
                        icon = Icons.table_bar_rounded;
                        break;
                      case DineInServiceMode.counterService:
                        icon = Icons.confirmation_number_rounded;
                        break;
                      case DineInServiceMode.hybrid:
                        icon = Icons.merge_type_rounded;
                        break;
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          setState(() {
                            _dineInServiceMode = mode;
                            _dirty = true;
                            _statusMessage = null;
                          });
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: selected
                                ? primary.withValues(alpha: isDark ? 0.16 : 0.08)
                                : (isDark
                                    ? Colors.white.withValues(alpha: 0.02)
                                    : const Color(0xFFF8FAFC)),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected ? primary : colors.border,
                              width: selected ? 1.8 : 1.0,
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                selected
                                    ? Icons.radio_button_checked_rounded
                                    : Icons.radio_button_off_rounded,
                                color: selected ? primary : colors.textMuted,
                                size: 20,
                              ),
                              const SizedBox(width: 10),
                              Icon(
                                icon,
                                color: selected ? primary : colors.textMuted,
                                size: 20,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            mode.label,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                              color: colors.textPrimary,
                                            ),
                                          ),
                                        ),
                                        if (mode ==
                                            DineInServiceMode.tableService) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: colors.textMuted
                                                  .withValues(alpha: 0.14),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              'Default',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w700,
                                                color: colors.textMuted,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      mode.description,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.textMuted,
                                        height: 1.35,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                  if (_dineInServiceMode !=
                      DineInServiceMode.tableService) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.04)
                            : const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.border),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.vibration_rounded,
                            size: 20,
                            color: primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Show optional Buzzer / Table-Tent # field',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: colors.textPrimary,
                                  ),
                                ),
                                Text(
                                  'Lets cashiers and kiosk guests optionally enter a pager or acrylic tent number. Daily Token # is always shown.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Switch(
                            value: _showPagerFieldInCounterMode,
                            onChanged: (val) {
                              setState(() {
                                _showPagerFieldInCounterMode = val;
                                _dirty = true;
                                _statusMessage = null;
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  // Live workflow preview banner for selected dine-in mode
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.04)
                          : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: (_dineInServiceMode ==
                                    DineInServiceMode.counterService
                                ? const Color(0xFF0EA5E9)
                                : const Color(0xFF10B981))
                            .withValues(alpha: 0.35),
                      ),
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: _dineInServiceMode ==
                              DineInServiceMode.tableService
                          ? [
                              _flowChip('Dine-In', primary),
                              Icon(Icons.arrow_forward_rounded,
                                  size: 16, color: colors.textMuted),
                              _flowChip('Pick Table', const Color(0xFFF59E0B)),
                              Icon(Icons.arrow_forward_rounded,
                                  size: 16, color: colors.textMuted),
                              _flowChip('KDS (Table)', const Color(0xFF0EA5E9)),
                              Icon(Icons.arrow_forward_rounded,
                                  size: 16, color: colors.textMuted),
                              _flowChip('Dirty → Clean',
                                  const Color(0xFF10B981)),
                            ]
                          : _dineInServiceMode ==
                                  DineInServiceMode.counterService
                              ? [
                                  _flowChip('Dine-In', primary),
                                  Icon(Icons.arrow_forward_rounded,
                                      size: 16, color: colors.textMuted),
                                  _flowChip(
                                    _showPagerFieldInCounterMode
                                        ? 'Token # + Optional Pager'
                                        : 'Token #042',
                                    const Color(0xFF0EA5E9),
                                  ),
                                  Icon(Icons.arrow_forward_rounded,
                                      size: 16, color: colors.textMuted),
                                  _flowChip('KDS (Tray)',
                                      const Color(0xFF8B5CF6)),
                                  Icon(Icons.arrow_forward_rounded,
                                      size: 16, color: colors.textMuted),
                                  _flowChip('Ready → Collected',
                                      const Color(0xFF10B981)),
                                ]
                              : [
                                  _flowChip('Dine-In', primary),
                                  Icon(Icons.arrow_forward_rounded,
                                      size: 16, color: colors.textMuted),
                                  _flowChip('Table Optional',
                                      const Color(0xFFF59E0B)),
                                  Icon(Icons.arrow_forward_rounded,
                                      size: 16, color: colors.textMuted),
                                  _flowChip('Table or Counter Flow',
                                      const Color(0xFF10B981)),
                                ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3B82F6).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFF3B82F6).withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.info_outline_rounded,
                          size: 18,
                          color: Color(0xFF3B82F6),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Order type stays "dine_in" for accurate analytics, taxes, and tray prep. '
                            'QR table ordering always requires fixed tables. Switching mode mid-shift does not disturb existing open table orders.',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textPrimary,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (_dirty)
                        TextButton(
                          onPressed: _isSaving
                              ? null
                              : () => _syncFormFromService(force: true),
                          child: const Text('Discard'),
                        ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        onPressed: _isSaving ? null : _save,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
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
                        label: Text(_isSaving ? 'Saving...' : 'Save Settings'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (widget.embedded) return body;

    return Scaffold(
      appBar: AppBar(
        title: const Text('POS Order Settings'),
      ),
      body: body,
    );
  }

  Widget _flowChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
