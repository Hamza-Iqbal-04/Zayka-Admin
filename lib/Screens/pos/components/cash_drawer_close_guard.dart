import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../Widgets/pos_touch_keyboard.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../main.dart';
import '../../../services/pos/pos_firestore_mutation_service.dart';
import '../../../services/pos/pos_register_service.dart';
import '../../../services/pos/pos_service.dart';
import '../../../services/print/printer_config_service.dart';

typedef CashDrawerStatusChecker = Future<CashDrawerStatusResult> Function();
typedef CashDrawerManagerOverrideVerifier = Future<bool> Function(
  BuildContext context, {
  required String branchId,
  required String pin,
});

/// Guards POS payment entry points so a cashier cannot start the next payment
/// while the cash drawer from the previous cash transaction is still open.
///
/// Supports two cooperating modes configured in [PrinterConfigService]:
/// - **Physical sensor (LAN/TCP:9100 or Serial/COM):** polls `QoreHardware`
///   every 500ms, auto-closes the dialog when shut, and allows only a logged
///   **Manager PIN override** while the sensor actively reports OPEN.
/// - **Software reminder fallback (USB / offline / older agent):** blocks until
///   the cashier taps **"Drawer Is Closed — Continue"**.
class CashDrawerCloseGuard {
  CashDrawerCloseGuard._();

  static const Duration _pollInterval = Duration(milliseconds: 500);
  static const Duration _autoCloseHold = Duration(milliseconds: 350);

  /// Returns `true` when it is safe to proceed to the payment dialog, or
  /// `false` if the cashier cancelled.
  static Future<bool> ensureClosedBeforePayment(
    BuildContext context, {
    String actionLabel = 'starting the next payment',
    String? branchId,
    String? registerSessionId,
    PrinterConfigService? configOverride,
    CashDrawerStatusChecker? statusChecker,
    CashDrawerManagerOverrideVerifier? managerPinVerifier,
  }) async {
    final config = configOverride ?? PrinterConfigService.instance;
    if (!config.requireDrawerCloseBeforePayment) {
      return true;
    }

    final checker = statusChecker ?? () => config.checkCashDrawerStatus();
    final mode = config.drawerCloseCheckMode;

    // 1. Software-only mode: zero hardware calls, instant pass if not flagged.
    if (mode == CashDrawerCloseCheckMode.software) {
      if (!config.drawerNeedsClose) return true;
      if (!context.mounted) return false;
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _CashDrawerCloseDialog(
          mode: _DialogMode.software,
          actionLabel: actionLabel,
          statusMessage:
              'Please push the cash drawer shut before $actionLabel.',
          badgeText: 'Software Reminder Mode',
          statusChecker: checker,
          branchId: branchId,
          registerSessionId: registerSessionId,
          config: config,
          managerPinVerifier: managerPinVerifier,
        ),
      );
      if (confirmed == true) {
        config.acknowledgeDrawerClosed();
        return true;
      }
      return false;
    }

    // 2. Auto or Physical mode: query hardware sensor first.
    final initialStatus = await checker();
    if (!context.mounted) return false;

    if (initialStatus.supported && initialStatus.isOpen == false) {
      // Physically confirmed closed -> clear any stale software flag & proceed silently!
      config.acknowledgeDrawerClosed();
      return true;
    }

    if (initialStatus.supported && initialStatus.isOpen == true) {
      // Physically confirmed open -> live-polling dialog (Manager PIN override only).
      final resolved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _CashDrawerCloseDialog(
          mode: _DialogMode.physicalLive,
          actionLabel: actionLabel,
          statusMessage:
              'The cash drawer sensor reports it is still OPEN. Close the drawer to continue.',
          badgeText: initialStatus.transport == 'serial_com'
              ? 'COM Sensor Active'
              : 'LAN Sensor Active',
          statusChecker: checker,
          branchId: branchId,
          registerSessionId: registerSessionId,
          config: config,
          managerPinVerifier: managerPinVerifier,
        ),
      );
      if (resolved == true) {
        config.acknowledgeDrawerClosed();
        return true;
      }
      return false;
    }

    // 3. Sensor unsupported / unreachable (e.g., USB one-way spooler, offline agent).
    // Only prompt if POS knows it opened the drawer and hasn't been cleared yet.
    if (!config.drawerNeedsClose) {
      return true;
    }

    final badge = switch (initialStatus.transport) {
      'winspool_usb' => 'USB Printer — Manual Confirm',
      'legacy_agent' => 'Update QoreHardware for Sensor',
      'offline' => 'Print Agent Offline — Manual Confirm',
      _ => mode == CashDrawerCloseCheckMode.physical
          ? 'Sensor Unavailable — Manual Fallback'
          : 'Manual Confirmation',
    };

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CashDrawerCloseDialog(
        mode: _DialogMode.softwareFallback,
        actionLabel: actionLabel,
        statusMessage: initialStatus.message,
        badgeText: badge,
        statusChecker: checker,
        branchId: branchId,
        registerSessionId: registerSessionId,
        config: config,
        managerPinVerifier: managerPinVerifier,
      ),
    );
    if (confirmed == true) {
      config.acknowledgeDrawerClosed();
      return true;
    }
    return false;
  }

  /// Friendly status label for the **Check Status** button in Printer Settings.
  static String describeStatus(CashDrawerStatusResult result) {
    if (result.supported) {
      final byteHex = result.rawByte != null
          ? '0x${result.rawByte!.toRadixString(16).toUpperCase().padLeft(2, '0')}'
          : 'n/a';
      final link = result.transport == 'serial_com' ? 'COM' : 'LAN';
      return result.isOpen == true
          ? 'Open ($link sensor OK · byte $byteHex)'
          : 'Closed ($link sensor OK · byte $byteHex)';
    }
    if (result.transport == 'winspool_usb') {
      return 'USB spooler (one-way) — will use Software Reminder fallback.';
    }
    return result.message;
  }
}

enum _DialogMode {
  software,
  softwareFallback,
  physicalLive,
}

class _CashDrawerCloseDialog extends StatefulWidget {
  final _DialogMode mode;
  final String actionLabel;
  final String statusMessage;
  final String badgeText;
  final CashDrawerStatusChecker statusChecker;
  final String? branchId;
  final String? registerSessionId;
  final PrinterConfigService config;
  final CashDrawerManagerOverrideVerifier? managerPinVerifier;

  const _CashDrawerCloseDialog({
    required this.mode,
    required this.actionLabel,
    required this.statusMessage,
    required this.badgeText,
    required this.statusChecker,
    required this.config,
    this.branchId,
    this.registerSessionId,
    this.managerPinVerifier,
  });

  @override
  State<_CashDrawerCloseDialog> createState() => _CashDrawerCloseDialogState();
}

class _CashDrawerCloseDialogState extends State<_CashDrawerCloseDialog> {
  Timer? _pollTimer;
  bool _pollInFlight = false;
  bool _autoClosed = false;
  bool _sensorLostFallback = false;
  bool _overriding = false;
  String? _errorMessage;
  late String _statusText;
  late String _badgeText;

  bool get _isPhysicalMode =>
      widget.mode == _DialogMode.physicalLive && !_sensorLostFallback;

  @override
  void initState() {
    super.initState();
    _statusText = widget.statusMessage;
    _badgeText = widget.badgeText;
    if (widget.mode == _DialogMode.physicalLive) {
      _pollTimer = Timer.periodic(
        CashDrawerCloseGuard._pollInterval,
        (_) => unawaited(_pollOnce()),
      );
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _pollOnce() async {
    if (_pollInFlight || _autoClosed || _overriding || !mounted) return;
    _pollInFlight = true;
    try {
      final result = await widget.statusChecker();
      if (!mounted || _autoClosed) return;
      if (result.supported && result.isOpen == false) {
        _autoClosed = true;
        _pollTimer?.cancel();
        setState(() {
          _statusText = 'Cash drawer closed! Continuing…';
          _errorMessage = null;
        });
        await Future<void>.delayed(CashDrawerCloseGuard._autoCloseHold);
        if (mounted) {
          Navigator.of(context).pop(true);
        }
        return;
      }
      if (!result.supported) {
        _pollTimer?.cancel();
        setState(() {
          _sensorLostFallback = true;
          _badgeText = 'Sensor Disconnected — Manual Fallback';
          _statusText = result.message;
        });
      }
    } finally {
      _pollInFlight = false;
    }
  }

  Future<void> _handleManagerOverride() async {
    if (_overriding) return;
    final resolvedBranchId = _resolveBranchId(context);
    if (resolvedBranchId.isEmpty && widget.managerPinVerifier == null) {
      setState(() {
        _errorMessage =
            'Active branch not found. Close the drawer physically to continue.';
      });
      return;
    }

    final pin = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _ManagerDrawerOverridePinDialog(),
    );
    if (pin == null || pin.trim().isEmpty || !mounted) return;

    setState(() {
      _overriding = true;
      _errorMessage = null;
    });

    try {
      bool approved = false;
      String actorLabel = 'POS Manager Override';

      if (widget.managerPinVerifier != null) {
        approved = await widget.managerPinVerifier!(
          context,
          branchId: resolvedBranchId,
          pin: pin.trim(),
        );
      } else {
        final userScope = context.read<UserScopeService>();
        actorLabel = userScope.userEmail.isNotEmpty
            ? userScope.userEmail
            : (userScope.displayName.isNotEmpty
                ? userScope.displayName
                : 'POS Manager Override');
        await PosFirestoreMutationService().verifyManagerPin(
          branchId: resolvedBranchId,
          tableId: 'pos_drawer_override',
          managerPin: pin.trim(),
          actor: PosService.actorFromScope(userScope),
        );
        approved = true;
      }

      if (!mounted) return;
      if (!approved) {
        setState(() => _errorMessage = 'Invalid Manager PIN.');
        return;
      }

      if (resolvedBranchId.isNotEmpty) {
        unawaited(
          PosRegisterService().logCashDrawerEvent(
            branchId: resolvedBranchId,
            registerSessionId: widget.registerSessionId,
            openedBy: actorLabel,
            trigger: 'drawer_sensor_override',
            reason:
                'Manager PIN override while cash drawer sensor reported open',
          ),
        );
      }

      _pollTimer?.cancel();
      Navigator.of(context).pop(true);
    } on PosTableActionException catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e.message);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = 'Could not verify Manager PIN.');
      }
    } finally {
      if (mounted) {
        setState(() => _overriding = false);
      }
    }
  }

  String _resolveBranchId(BuildContext context) {
    final explicit = widget.branchId?.trim() ?? '';
    if (explicit.isNotEmpty) return explicit;
    try {
      final posBranch = context.read<PosService>().activeBranchId?.trim() ?? '';
      if (posBranch.isNotEmpty) return posBranch;
    } catch (_) {}
    try {
      final scopeBranches = context.read<UserScopeService>().branchIds;
      if (scopeBranches.isNotEmpty) return scopeBranches.first.trim();
    } catch (_) {}
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final accentColor = _autoClosed
        ? Colors.green.shade600
        : (_isPhysicalMode ? Colors.red.shade600 : Colors.amber.shade700);
    final iconData = _autoClosed
        ? Icons.check_circle_rounded
        : (_isPhysicalMode
            ? Icons.point_of_sale_rounded
            : Icons.warning_amber_rounded);

    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(iconData, size: 34, color: accentColor),
              ),
              const SizedBox(height: 14),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: accentColor.withValues(alpha: 0.3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_isPhysicalMode && !_autoClosed) ...[
                      SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: accentColor,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      _badgeText,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: accentColor,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _autoClosed
                    ? 'Drawer Closed'
                    : 'Close Cash Drawer First',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _statusText,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: colors.textSecondary,
                  height: 1.35,
                ),
              ),
              if (widget.mode != _DialogMode.software && !_autoClosed) ...[
                const SizedBox(height: 8),
                Text(
                  'Close the cash drawer before ${widget.actionLabel}.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.textMuted,
                  ),
                ),
              ],
              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border:
                        Border.all(color: Colors.red.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    _errorMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.red,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 22),
              if (!_autoClosed)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!_isPhysicalMode)
                      SizedBox(
                        height: 50,
                        child: ElevatedButton.icon(
                          onPressed: () => Navigator.of(context).pop(true),
                          icon: const Icon(Icons.check_circle_outline_rounded),
                          label: const Text(
                            'Drawer Is Closed — Continue',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.green.shade600,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      )
                    else
                      SizedBox(
                        height: 50,
                        child: OutlinedButton.icon(
                          onPressed: _overriding ? null : _handleManagerOverride,
                          icon: _overriding
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.admin_panel_settings_rounded),
                          label: Text(
                            _overriding
                                ? 'Verifying…'
                                : 'Manager Override (PIN)',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: colors.textPrimary,
                            side: BorderSide(color: colors.border),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 48,
                      child: TextButton(
                        onPressed: _overriding
                            ? null
                            : () => Navigator.of(context).pop(false),
                        child: Text(
                          'Cancel',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ManagerDrawerOverridePinDialog extends StatefulWidget {
  const _ManagerDrawerOverridePinDialog();

  @override
  State<_ManagerDrawerOverridePinDialog> createState() =>
      _ManagerDrawerOverridePinDialogState();
}

class _ManagerDrawerOverridePinDialogState
    extends State<_ManagerDrawerOverridePinDialog> {
  final TextEditingController _pinController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  void _submit() {
    final pin = _pinController.text.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      setState(() => _error = 'Enter a 4–8 digit Manager PIN.');
      return;
    }
    Navigator.of(context).pop(pin);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Manager Override PIN',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Enter the branch Manager PIN to bypass the open-drawer sensor check. This override is audit-logged.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _pinController,
                readOnly: true,
                obscureText: true,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 6,
                  color: colors.textPrimary,
                ),
                decoration: InputDecoration(
                  hintText: '••••',
                  filled: true,
                  fillColor: colors.surfaceRaised,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.red,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              PosTouchNumpad(
                controller: _pinController,
                allowDecimal: false,
                hideDotInIntMode: true,
                replaceDefaultZero: false,
                maxLength: 8,
                submitLabel: 'Override',
                onSubmit: _submit,
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(null),
                  child: const Text('Cancel'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
