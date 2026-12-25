// lib/Screens/settings/PosOrderSettingsScreen.dart
// POS-only auto-accept order workflow settings (global & per-branch override).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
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
  bool _dirty = false;
  bool _isSaving = false;
  String? _statusMessage;
  bool _isSuperAdmin = false;
  List<String> _assignedBranchIds = const [];

  @override
  void initState() {
    super.initState();
    try {
      final scope = context.read<UserScopeService>();
      _isSuperAdmin = scope.isSuperAdmin || scope.isDevAdmin;
      _assignedBranchIds = scope.branchIds
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      if (!_isSuperAdmin && _assignedBranchIds.isNotEmpty) {
        _selectedBranchId = _assignedBranchIds.first;
      }
      if (_assignedBranchIds.isNotEmpty) {
        context.read<BranchFilterService>().loadBranchNames(_assignedBranchIds);
      }
    } catch (_) {}

    _service.addListener(_onServiceUpdated);
    _syncFormFromService(force: true);
    _service.ensureLoaded();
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
      final scope = context.read<UserScopeService>();
      final actor = scope.userEmail.isNotEmpty
          ? scope.userEmail
          : (scope.userIdentifier.isNotEmpty ? scope.userIdentifier : 'admin');
      await _service.saveConfig(
        branchId: _selectedBranchId.isEmpty ? null : _selectedBranchId,
        autoAcceptEnabled: _autoAcceptEnabled,
        autoAcceptSeconds: effectiveSeconds,
        updatedBy: actor,
      );
      if (!mounted) return;
      setState(() {
        _autoAcceptSeconds = effectiveSeconds;
        _customSecondsCtrl.text = effectiveSeconds.toString();
        _dirty = false;
        _statusMessage = _selectedBranchId.isEmpty
            ? 'Global POS order setting saved.'
            : 'Branch override saved.';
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
    final hasOverride = _selectedBranchId.isNotEmpty &&
        _service.hasBranchOverride(_selectedBranchId);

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
                  DropdownButtonFormField<String>(
                    value: (_selectedBranchId.isEmpty && _isSuperAdmin) ||
                            _assignedBranchIds.contains(_selectedBranchId)
                        ? _selectedBranchId
                        : (_isSuperAdmin
                            ? ''
                            : (_assignedBranchIds.isNotEmpty
                                ? _assignedBranchIds.first
                                : '')),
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
                      if (_isSuperAdmin)
                        const DropdownMenuItem<String>(
                          value: '',
                          child: Text('Global Default (All Branches)'),
                        ),
                      ..._assignedBranchIds.map(
                        (id) => DropdownMenuItem<String>(
                          value: id,
                          child: Text(branchFilter.getBranchName(id)),
                        ),
                      ),
                    ],
                    onChanged: (value) {
                      if (value == null || value == _selectedBranchId) return;
                      _selectedBranchId = value;
                      _syncFormFromService(force: true);
                    },
                  ),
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
                        activeColor: primary,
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
                        label: Text(_isSaving ? 'Saving...' : 'Save Setting'),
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
