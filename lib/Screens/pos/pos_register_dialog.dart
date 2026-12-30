// lib/Screens/pos/pos_register_dialog.dart
// Industry-standard Register Opening & Blind Closing Dialogs for POS
// Mirrors Chowking's physical CASHIER'S BREAKDOWN slip:
// - QAR denominations (500, 200, 100, 50, 10, 5, 1, 0.50, 0.25)
// - Pack No (default "Cash fund" on open; deposit pack ref on close)
// - Blind count at close (Expected Cash hidden until Verify Count)
// - Mandatory MOD Manager PIN on every close (physical signature lines on printed slip)
// - Combined Z-Report + Cashier's Breakdown slip auto-print on close

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../Models/pos/cash_denomination_breakdown.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/app_form_components.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import '../../constants.dart';
import '../../services/pos/pos_firestore_mutation_service.dart';
import '../../services/pos/pos_register_service.dart';
import '../../services/pos/z_report_service.dart';
import '../../services/print/printer_config_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/display_name_formatter.dart';
import 'components/cash_denomination_counter.dart';
import 'force_clear_pin_dialog.dart';

/// Dialog shown when POS starts for the day — cashier counts QAR notes + Pack No
class PosRegisterOpeningDialog extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String userEmail;
  final PosRegisterService registerService;
  final PosRegisterSession? staleSession;
  final String? staleCheckWarning;
  final bool requireManagerPinForForceClose;
  final bool autoPrintOnOpen;
  final String? companyName;

  const PosRegisterOpeningDialog({
    super.key,
    required this.branchId,
    required this.branchName,
    required this.userEmail,
    required this.registerService,
    this.staleSession,
    this.staleCheckWarning,
    this.requireManagerPinForForceClose = false,
    this.autoPrintOnOpen = true,
    this.companyName,
  });

  @override
  State<PosRegisterOpeningDialog> createState() =>
      _PosRegisterOpeningDialogState();
}

class _PosRegisterOpeningDialogState extends State<PosRegisterOpeningDialog>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _balanceController = TextEditingController(text: '0.00');
  final _packNoController = TextEditingController(text: 'Cash fund');
  final _notesController = TextEditingController();
  final _denomCountController = TextEditingController();

  bool _useDenominationMode = true;
  CashDenominationBreakdown _breakdown = CashDenominationBreakdown.empty();
  double _selectedDenom = CashDenominationBreakdown.defaultQarDenominations[2]; // 100 QAR

  bool _isOpening = false;
  bool _succeeded = false;
  PosRegisterSession? _resultSession;
  late final AnimationController _successAnim;

  PosRegisterSession? _staleSession;
  bool _isForceClosingStale = false;
  bool _hasAttemptedSubmit = false;
  bool _drawerOpenedForSession = false;
  bool _isKickingDrawer = false;
  bool _isPrintingOpeningSlip = false;
  bool? _printSucceeded;
  String? _printStatusMessage;
  String? _forceCloseError;

  @override
  void initState() {
    super.initState();
    _staleSession = widget.staleSession;
    _successAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _syncSelectedDenomController();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _staleSession != null) return;
      final config = PrinterConfigService.instance;
      if (!config.isLoaded) {
        await config.initialize();
      }
      if (!mounted || _staleSession != null) return;
      if (config.autoKickDrawerOnRegister) {
        unawaited(_kickDrawerForOpening(silentOnSuccess: true));
      }
    });
  }

  void _syncSelectedDenomController() {
    final qty = _breakdown.countFor(_selectedDenom);
    _denomCountController.text = qty > 0 ? '$qty' : '';
  }

  int get _dp => CurrencyFormatter.decimalPlaces.clamp(0, 3);

  String _fmtFixed(double value) => value.toStringAsFixed(_dp);

  void _applyDenomCount(String raw) {
    final parsed = int.tryParse(raw.trim()) ?? 0;
    final next = _breakdown.copyWithCount(_selectedDenom, parsed);
    setState(() {
      _breakdown = next;
      _balanceController.text = _fmtFixed(next.grandTotal);
    });
    if (_hasAttemptedSubmit) _formKey.currentState?.validate();
  }

  Future<void> _kickDrawerForOpening({bool silentOnSuccess = false}) async {
    if (_isKickingDrawer) return;
    if (mounted) setState(() => _isKickingDrawer = true);
    try {
      final config = PrinterConfigService.instance;
      final result = await config.kickCashDrawerWithRetry();
      if (result.success) {
        _drawerOpenedForSession = true;
      } else if (mounted) {
        /* snackbar suppressed in POS */
      }
    } finally {
      if (mounted) setState(() => _isKickingDrawer = false);
    }
  }

  @override
  void dispose() {
    _successAnim.dispose();
    _balanceController.dispose();
    _packNoController.dispose();
    _notesController.dispose();
    _denomCountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    if (_succeeded) {
      final openedSession = _resultSession;
      final openFloat = openedSession?.openingBalance ??
          (double.tryParse(_balanceController.text.trim()) ?? 0);
      final openPack = openedSession?.openingPackNo ??
          (_packNoController.text.trim().isNotEmpty
              ? _packNoController.text.trim()
              : 'Cash fund');
      return PopScope(
        canPop: false,
        child: Dialog(
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(color: colors.border)),
          child: Container(
            width: 430,
            padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ScaleTransition(
                  scale: CurvedAnimation(
                    parent: _successAnim,
                    curve: Curves.elasticOut,
                  ),
                  child: Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Colors.green.shade400, Colors.green.shade700],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.check_rounded,
                        color: Colors.white, size: 44),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Register Opened!',
                  style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w900,
                      color: colors.textPrimary),
                ),
                const SizedBox(height: 6),
                Text(
                  'Opening float: ${CurrencyFormatter.format(openFloat)} • $openPack',
                  style: TextStyle(fontSize: 13.5, color: colors.textSecondary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                if (_isPrintingOpeningSlip || _printStatusMessage != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: _isPrintingOpeningSlip
                          ? colors.surfaceSubtle
                          : (_printSucceeded == true
                              ? Colors.green.withValues(alpha: 0.12)
                              : Colors.orange.withValues(alpha: 0.14)),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _isPrintingOpeningSlip
                            ? colors.border
                            : (_printSucceeded == true
                                ? Colors.green.withValues(alpha: 0.45)
                                : Colors.orange.withValues(alpha: 0.5)),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_isPrintingOpeningSlip)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Icon(
                            _printSucceeded == true
                                ? Icons.check_circle_outline_rounded
                                : Icons.print_disabled_rounded,
                            size: 16,
                            color: _printSucceeded == true
                                ? Colors.green.shade700
                                : Colors.orange.shade800,
                          ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _isPrintingOpeningSlip
                                ? 'Sending Opening Z-Receipt to printer...'
                                : (_printStatusMessage ?? ''),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: _isPrintingOpeningSlip
                                  ? colors.textSecondary
                                  : (_printSucceeded == true
                                      ? Colors.green.shade800
                                      : Colors.orange.shade900),
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ] else
                  const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed:
                            (_isPrintingOpeningSlip || openedSession == null)
                                ? null
                                : () => _printOpeningZReceipt(
                                      session: openedSession,
                                      isManual: true,
                                    ),
                        icon: const Icon(Icons.print, size: 16),
                        label: Text(
                          _isPrintingOpeningSlip
                              ? 'Printing...'
                              : (_printSucceeded == true
                                  ? 'Reprint Opening Z'
                                  : 'Print Opening Z'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () {
                          if (mounted && Navigator.canPop(context)) {
                            Navigator.pop(context, _resultSession);
                          }
                        },
                        style: AppFormStyles.primaryButton(context),
                        child: const Text('Done'),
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

    return PopScope(
      canPop: !_isOpening && !_isForceClosingStale,
      child: AppFormDialogScaffold(
        title: 'Open Register',
        subtitle: '${widget.branchName} • Cashier Breakdown',
        icon: Icons.point_of_sale,
        maxWidth: 880,
        maxHeight: 720,
        onClose: (_isOpening || _isForceClosingStale)
            ? null
            : () => Navigator.pop(context, 'cancel'),
        actions: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: (_isOpening || _isForceClosingStale)
                  ? null
                  : () => Navigator.pop(context, 'cancel'),
              style: AppFormStyles.outlineButton(context),
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('Cancel',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton.icon(
            onPressed: (_isOpening || _isForceClosingStale || _isKickingDrawer)
                ? null
                : () => _kickDrawerForOpening(silentOnSuccess: false),
            style: AppFormStyles.outlineButton(context),
            icon: _isKickingDrawer
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.point_of_sale_outlined, size: 18),
            label: const Text('Open Drawer',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ElevatedButton.icon(
              onPressed:
                  (_isOpening || _isForceClosingStale || _staleSession != null)
                      ? null
                      : _openRegister,
              style: AppFormStyles.primaryButton(context),
              icon: _isOpening
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.lock_open, size: 18),
              label: Text(
                _isOpening ? 'Opening...' : 'Open Register',
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ),
        ],
        child: TouchDialogKeyboardHost(
          child: Form(
            key: _formKey,
            child: Builder(
              builder: (formContext) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_staleSession != null)
                      AppFormInfoBanner(
                        icon: Icons.warning_amber_rounded,
                        color: colors.danger,
                        message:
                            'A register from ${DateFormat('yyyy-MM-dd').format(TimeUtils.getRestaurantTime(_staleSession!.openedAt))} was never closed. Force-close it now to ensure session analytics remain accurate.',
                        action: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ElevatedButton.icon(
                              onPressed: _isForceClosingStale
                                  ? null
                                  : _forceCloseStale,
                              style: AppFormStyles.dangerButton(context),
                              icon: _isForceClosingStale
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.close, size: 16),
                              label: Text(
                                _isForceClosingStale
                                    ? 'Force Closing...'
                                    : 'Force Close Previous Register',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                            if (_forceCloseError != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                _forceCloseError!,
                                style: TextStyle(
                                  color: colors.danger,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                      )
                    else if (widget.staleCheckWarning != null)
                      AppFormInfoBanner(
                        icon: Icons.info_outline,
                        color: colors.warning,
                        message: widget.staleCheckWarning!,
                      ),
                    if (_staleSession != null || widget.staleCheckWarning != null)
                      const SizedBox(height: 12),

                    // Cashier + Pack No + Mode toggle
                    Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: AppFormReadonlyTile(
                            label: 'Cashier',
                            value: DisplayNameFormatter.fromEmailOrName(
            widget.userEmail,
            fallback: 'Staff',
          ),
                            icon: Icons.person_outline,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 4,
                          child: TextFormField(
                            controller: _packNoController,
                            maxLength: 60,
                            style: TextStyle(
                                color: colors.textPrimary, fontSize: 13.5),
                            onTap: () => TouchKeyboardScope.openFor(
                              formContext,
                              _packNoController,
                              label: 'Pack No',
                            ),
                            decoration: AppFormStyles.inputDecoration(
                              context,
                              label: 'Pack No',
                              hint: 'Cash fund',
                            ).copyWith(
                              counterText: '',
                              suffixIcon: TouchKeyboardSuffixButton(
                                textController: _packNoController,
                                label: 'Pack No',
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(
                              value: true,
                              label: Text('Notes', style: TextStyle(fontSize: 11.5)),
                              icon: Icon(Icons.payments_outlined, size: 15),
                            ),
                            ButtonSegment(
                              value: false,
                              label: Text('Total', style: TextStyle(fontSize: 11.5)),
                              icon: Icon(Icons.dialpad, size: 15),
                            ),
                          ],
                          selected: {_useDenominationMode},
                          onSelectionChanged: (s) {
                            setState(() => _useDenominationMode = s.first);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    if (_useDenominationMode)
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final counter = CashDenominationCounter(
                            breakdown: _breakdown,
                            selectedDenomination: _selectedDenom,
                            onSelectDenomination: (d) {
                              setState(() {
                                _selectedDenom = d;
                                _syncSelectedDenomController();
                              });
                            },
                            onChanged: (next) {
                              setState(() {
                                _breakdown = next;
                                _balanceController.text =
                                    _fmtFixed(next.grandTotal);
                                _syncSelectedDenomController();
                              });
                            },
                            compact: true,
                          );

                          final padSection = Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  color: colors.primary.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: colors.primary
                                          .withValues(alpha: 0.25)),
                                ),
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Qty of ${CashDenominationBreakdown.labelFor(_selectedDenom)} ${AppConstants.currencySymbol.trim()}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                        color: colors.primary,
                                      ),
                                    ),
                                    Text(
                                      _denomCountController.text.isEmpty
                                          ? '0'
                                          : _denomCountController.text,
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w900,
                                        color: colors.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 8),
                              PosTouchNumpad(
                                controller: _denomCountController,
                                allowDecimal: false,
                                maxLength: 5,
                                replaceDefaultZero: false,
                                hideDotInIntMode: true,
                                compact: true,
                                onChanged: _applyDenomCount,
                              ),
                              const SizedBox(height: 10),
                              TextFormField(
                                controller: _notesController,
                                maxLines: 1,
                                maxLength: 500,
                                style: TextStyle(color: colors.textPrimary),
                                onTap: () => TouchKeyboardScope.openFor(
                                  formContext,
                                  _notesController,
                                  label: 'Opening Notes',
                                ),
                                decoration: AppFormStyles.inputDecoration(
                                  context,
                                  label: 'Notes (optional)',
                                ).copyWith(
                                  counterText: '',
                                  suffixIcon: TouchKeyboardSuffixButton(
                                    textController: _notesController,
                                    label: 'Opening Notes',
                                  ),
                                ),
                              ),
                            ],
                          );

                          if (constraints.maxWidth >= 600) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 12, child: counter),
                                const SizedBox(width: 14),
                                Expanded(flex: 8, child: padSection),
                              ],
                            );
                          }
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              counter,
                              const SizedBox(height: 12),
                              padSection,
                            ],
                          );
                        },
                      )
                    else
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final balanceFieldSection = Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextFormField(
                                controller: _balanceController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                inputFormatters: [
                                  FilteringTextInputFormatter.allow(
                                      RegExp(_dp == 0
                                          ? r'^\d+$'
                                          : r'^\d+\.?\d{0,' '$_dp' r'}')),
                                ],
                                style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.bold,
                                    color: colors.textPrimary),
                                decoration: AppFormStyles.inputDecoration(
                                  context,
                                  label: 'Opening Cash Balance',
                                  prefixText: AppConstants.currencySymbol,
                                ),
                                validator: (v) {
                                  if (v == null || v.trim().isEmpty) {
                                    return 'Enter opening balance';
                                  }
                                  final amount = double.tryParse(v.trim());
                                  if (amount == null) return 'Invalid amount';
                                  if (amount < 0) {
                                    return 'Amount cannot be negative';
                                  }
                                  if (amount > 500000) {
                                    return 'Amount exceeds max till capacity';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _notesController,
                                maxLines: 2,
                                maxLength: 500,
                                style: TextStyle(color: colors.textPrimary),
                                onTap: () => TouchKeyboardScope.openFor(
                                  formContext,
                                  _notesController,
                                  label: 'Register Notes',
                                ),
                                decoration: AppFormStyles.inputDecoration(
                                  context,
                                  label: 'Notes (optional)',
                                ).copyWith(
                                  suffixIcon: TouchKeyboardSuffixButton(
                                    textController: _notesController,
                                    label: 'Register Notes',
                                  ),
                                ),
                              ),
                            ],
                          );
                          final numpadSection = PosTouchNumpad(
                            controller: _balanceController,
                            allowDecimal: true,
                            presets: const ['0.00', '100', '200', '500', '1000'],
                            presetPrefix:
                                '${AppConstants.currencySymbol.trim()} ',
                            compact: true,
                          );
                          if (constraints.maxWidth >= 560) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 11, child: balanceFieldSection),
                                const SizedBox(width: 16),
                                Expanded(flex: 9, child: numpadSection),
                              ],
                            );
                          }
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              balanceFieldSection,
                              const SizedBox(height: 14),
                              numpadSection,
                            ],
                          );
                        },
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _forceCloseStale() async {
    if (_staleSession == null || _isForceClosingStale) return;
    final staleSession = _staleSession!;

    if (widget.requireManagerPinForForceClose) {
      final pin = await showForceClearPinDialog(
        context,
        tableName: 'Previous Register (${widget.branchName})',
        message:
            'A previous shift is still open. Enter the Manager PIN to force-close the stale register session.',
      );
      if (!mounted || pin == null || pin.trim().isEmpty) return;
      try {
        await runWithPosLoadingOverlay(
          context,
          message: 'Verifying Manager PIN...',
          task: () => PosFirestoreMutationService.instance.verifyManagerPin(
            branchId: widget.branchId,
            tableId: 'stale_register_${staleSession.id}',
            managerPin: pin,
            actor: PosMutationActor(
              id: widget.userEmail,
              name: widget.userEmail,
              role: 'cashier',
              branchIds: [widget.branchId],
            ),
          ),
        );
      } catch (e) {
        if (mounted) {
          setState(() => _forceCloseError = PosRegisterService.displayError(e));
        }
        return;
      }
      if (!mounted) return;
    }

    setState(() {
      _isForceClosingStale = true;
      _forceCloseError = null;
    });

    try {
      await runWithPosLoadingOverlay(
        context,
        message: 'Force closing stale register...',
        subtitle: 'Reconciling previous shift',
        task: () => widget.registerService
            .forceCloseStaleSession(staleSession)
            .timeout(const Duration(seconds: 45)),
      );
      if (mounted) {
        setState(() => _staleSession = null);
      }
    } catch (e) {
      if (mounted) {
        final errorMessage = PosRegisterService.displayError(e);
        setState(() => _forceCloseError = 'Force close failed: $errorMessage');
        /* snackbar suppressed in POS */
      }
    } finally {
      if (mounted) setState(() => _isForceClosingStale = false);
    }
  }

  Future<void> _openRegister() async {
    if (_isOpening || _isForceClosingStale) return;
    _hasAttemptedSubmit = true;
    if (!_useDenominationMode && !_formKey.currentState!.validate()) return;

    final balance = _useDenominationMode
        ? _breakdown.grandTotal
        : (double.tryParse(_balanceController.text.trim()) ?? 0.0);

    if (balance == 0.0 && _staleSession == null) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final dialogColors = ctx.appColors;
          return AlertDialog(
            backgroundColor: dialogColors.surface,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: dialogColors.warning),
                const SizedBox(width: 8),
                Text('Confirm Zero Balance',
                    style: TextStyle(color: dialogColors.textPrimary)),
              ],
            ),
            content: Text(
              'Are you sure the starting cash balance is exactly ${AppConstants.currencySymbol}0.00?',
              style: TextStyle(color: dialogColors.textSecondary),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Go Back'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: AppFormStyles.warningButton(ctx),
                child: const Text('Yes, start with 0.00'),
              ),
            ],
          );
        },
      );
      if (!mounted || confirm != true) return;
    }

    setState(() => _isOpening = true);
    try {
      final packNo = _packNoController.text.trim();
      final session = await runWithPosLoadingOverlay(
        context,
        message: 'Opening register...',
        subtitle: 'Starting cash drawer session for ${widget.branchName}',
        task: () => widget.registerService.openRegister(
          branchId: widget.branchId,
          openedBy: widget.userEmail,
          openingBalance: balance,
          notes: _notesController.text.trim(),
          openingPackNo: packNo.isNotEmpty ? packNo : 'Cash fund',
          openingDenominations: _useDenominationMode ? _breakdown : null,
        ),
      );
      if (mounted) {
        final config = PrinterConfigService.instance;
        if (config.autoKickDrawerOnRegister) {
          if (!_drawerOpenedForSession) {
            unawaited(_kickDrawerForOpening(silentOnSuccess: true));
          }
          unawaited(
            widget.registerService.logCashDrawerEvent(
              branchId: widget.branchId,
              registerSessionId: session.id,
              openedBy: widget.userEmail,
              trigger: 'register_open',
              amount: balance,
              reason: 'Opening float count (${packNo.isNotEmpty ? packNo : "Cash fund"})',
            ),
          );
        }

        _resultSession = session;
        setState(() {
          _isOpening = false;
          _succeeded = true;
        });
        _successAnim.forward();

        if (widget.autoPrintOnOpen) {
          unawaited(
            _printOpeningZReceipt(
              session: session,
              isManual: false,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
            context, Exception(PosRegisterService.displayError(e)));
      }
    } finally {
      if (mounted && !_succeeded) setState(() => _isOpening = false);
    }
  }

  Future<void> _printOpeningZReceipt({
    required PosRegisterSession session,
    bool isManual = false,
  }) async {
    if (_isPrintingOpeningSlip) return;
    setState(() {
      _isPrintingOpeningSlip = true;
      _printSucceeded = null;
      _printStatusMessage = 'Sending Opening Z-Receipt to printer...';
    });
    try {
      final ok = await ZReportService.printZReport(
        context: context,
        session: session,
        metrics: null,
        closingBalance: session.openingBalance,
        expectedCashBalance: session.openingBalance,
        variance: 0.0,
        closedBy: widget.userEmail,
        isOpeningReport: true,
        companyName: widget.companyName,
        branchName: widget.branchName,
        openingPackNo: session.openingPackNo,
        openingDenominations: session.openingDenominations,
        notes: session.notes,
      );
      if (mounted) {
        setState(() {
          _printSucceeded = ok;
          _printStatusMessage = ok
              ? 'Opening Z-Receipt sent to printer'
              : 'Auto-print did not finish — tap Print Opening Z';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _printSucceeded = false;
          _printStatusMessage =
              'Print failed — tap Print Opening Z to retry';
        });
        if (isManual) {
          showAppErrorDialog(
            context,
            Exception(
              'Failed to print Opening Z-Receipt. Please check printer settings.',
            ),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _isPrintingOpeningSlip = false);
    }
  }
}

/// Blind Closing dialog — Step 1 counts QAR notes blindly (Expected Cash hidden).
/// Step 2 reveals reconciliation, requires Manager PIN (MOD), saves Z-Report & auto-prints.
class PosRegisterClosingDialog extends StatefulWidget {
  final PosRegisterSession session;
  final String userEmail;
  final PosRegisterService registerService;
  final double totalSales;
  final RegisterSessionMetrics? metrics;
  final bool isForceClosed;
  final int activeOrderCount;
  final bool isSuperAdmin;
  final bool autoPrintOnClose;
  final String? branchName;
  final String? companyName;

  const PosRegisterClosingDialog({
    super.key,
    required this.session,
    required this.userEmail,
    required this.registerService,
    required this.totalSales,
    this.metrics,
    this.isForceClosed = false,
    this.activeOrderCount = 0,
    this.isSuperAdmin = false,
    this.autoPrintOnClose = true,
    this.branchName,
    this.companyName,
  });

  @override
  State<PosRegisterClosingDialog> createState() =>
      _PosRegisterClosingDialogState();
}

class _PosRegisterClosingDialogState extends State<PosRegisterClosingDialog>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _closingBalanceController = TextEditingController(text: '0.00');
  final _packNoController = TextEditingController();
  final _notesController = TextEditingController();
  final _denomCountController = TextEditingController();

  bool _useDenominationMode = true;
  CashDenominationBreakdown _breakdown = CashDenominationBreakdown.empty();
  double _selectedDenom = CashDenominationBreakdown.defaultQarDenominations[2]; // 100 QAR

  /// Live metrics snapshot (refreshed right before closing to avoid stale totals).
  RegisterSessionMetrics? _liveMetrics;

  /// Blind-count audit trail (locks 1st count & logs any recount after seeing variance).
  double? _initialBlindCount;
  int _recountCount = 0;
  final List<Map<String, dynamic>> _recountHistory = [];

  /// Step 0 = Blind Count (Expected Cash & sales HIDDEN)
  /// Step 1 = Reconciliation Review & MOD Manager PIN Close
  int _step = 0;

  bool _isClosing = false;
  bool _isPrintingZReport = false;
  bool? _printSucceeded;
  String? _printStatusMessage;
  bool _succeeded = false;
  String? _closeErrorMessage;
  String? _assignedZNo;
  String? _modLabel;
  late final AnimationController _successAnim;

  int get _dp => CurrencyFormatter.decimalPlaces.clamp(0, 3);

  String _fmtFixed(double value) => value.toStringAsFixed(_dp);

  RegisterSessionMetrics? get _effectiveMetrics => _liveMetrics ?? widget.metrics;

  /// Cash-only Expected Cash in Drawer (non-cash refunds & aggregators NEVER included).
  double get _expectedCashBalance {
    final m = _effectiveMetrics;
    final cashSales = m?.totalCashSales ?? widget.session.totalCashSales;
    final paidIns = m?.totalPaidIns ?? widget.session.totalPaidIns;
    final cashDrops = m?.totalCashDrops ?? widget.session.totalCashDrops;
    final paidOuts = m?.totalPaidOuts ?? widget.session.totalPaidOuts;
    final cashRefunds = m?.effectiveCashRefunds ?? widget.session.effectiveCashRefunds;
    return double.parse(
      _fmtFixed(
        widget.session.openingBalance +
            cashSales +
            paidIns -
            cashDrops -
            paidOuts -
            cashRefunds,
      ),
    );
  }

  double get _countedCash => _useDenominationMode
      ? _breakdown.grandTotal
      : (double.tryParse(_closingBalanceController.text.trim()) ?? 0.0).clamp(0.0, 999999.99);

  double get _variance => _countedCash - _expectedCashBalance;

  bool get _hasLargeVariance {
    final absVariance = _variance.abs();
    final absExpected = _expectedCashBalance.abs();
    if (absExpected > 0 && (absVariance / absExpected) > 0.05) return true;
    if (absVariance > 50) return true;
    return false;
  }

  @override
  void initState() {
    super.initState();
    _closingBalanceController.text = _fmtFixed(0);
    _syncSelectedDenomController();
    _successAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final config = PrinterConfigService.instance;
      if (config.autoKickDrawerOnRegister) {
        final branchId = widget.session.branchIds.isNotEmpty
            ? widget.session.branchIds.first
            : '';
        unawaited(
          config
              .kickCashDrawerWithRetry(
                markNeedsClose: false,
                reason: 'register_close',
              )
              .then((kickResult) {
            if (branchId.isEmpty) return;
            unawaited(
              widget.registerService.logCashDrawerEvent(
                branchId: branchId,
                registerSessionId: widget.session.id,
                openedBy: widget.userEmail,
                trigger: 'register_close',
                reason: kickResult.success
                    ? 'Closing register blind cash count'
                    : 'Closing register blind cash count (kick failed: ${kickResult.message})',
              ),
            );
          }),
        );
      }
    });
  }

  void _syncSelectedDenomController() {
    final qty = _breakdown.countFor(_selectedDenom);
    _denomCountController.text = qty > 0 ? '$qty' : '';
  }

  void _applyDenomCount(String raw) {
    final parsed = int.tryParse(raw.trim()) ?? 0;
    final next = _breakdown.copyWithCount(_selectedDenom, parsed);
    setState(() {
      _breakdown = next;
      _closingBalanceController.text = _fmtFixed(next.grandTotal);
    });
  }

  @override
  void dispose() {
    _successAnim.dispose();
    _closingBalanceController.dispose();
    _packNoController.dispose();
    _notesController.dispose();
    _denomCountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    if (_succeeded) {
      return PopScope(
        canPop: false,
        child: Dialog(
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(color: colors.border)),
          child: Container(
            width: 440,
            padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ScaleTransition(
                  scale: CurvedAnimation(
                    parent: _successAnim,
                    curve: Curves.elasticOut,
                  ),
                  child: Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: widget.isForceClosed
                            ? [Colors.orange.shade400, Colors.orange.shade700]
                            : [Colors.red.shade400, Colors.red.shade700],
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      widget.isForceClosed
                          ? Icons.warning_amber_rounded
                          : Icons.lock_rounded,
                      color: Colors.white,
                      size: 40,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  widget.isForceClosed
                      ? 'Register Force-Closed'
                      : 'Register Closed',
                  style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w900,
                      color: colors.textPrimary),
                ),
                const SizedBox(height: 6),
                if (_assignedZNo != null)
                  Text(
                    'Z-Report: $_assignedZNo',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: colors.primary,
                    ),
                  ),
                const SizedBox(height: 4),
                Text(
                  'Counted: ${CurrencyFormatter.format(_countedCash)}'
                  '${_modLabel != null ? " • MOD: $_modLabel" : ""}',
                  style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                if (_isPrintingZReport || _printStatusMessage != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: _isPrintingZReport
                          ? colors.surfaceSubtle
                          : (_printSucceeded == true
                              ? Colors.green.withValues(alpha: 0.12)
                              : Colors.orange.withValues(alpha: 0.14)),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _isPrintingZReport
                            ? colors.border
                            : (_printSucceeded == true
                                ? Colors.green.withValues(alpha: 0.45)
                                : Colors.orange.withValues(alpha: 0.5)),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_isPrintingZReport)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          Icon(
                            _printSucceeded == true
                                ? Icons.check_circle_outline_rounded
                                : Icons.print_disabled_rounded,
                            size: 16,
                            color: _printSucceeded == true
                                ? Colors.green.shade700
                                : Colors.orange.shade800,
                          ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _isPrintingZReport
                                ? 'Sending Z-Report to printer...'
                                : (_printStatusMessage ?? ''),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: _isPrintingZReport
                                  ? colors.textSecondary
                                  : (_printSucceeded == true
                                      ? Colors.green.shade800
                                      : Colors.orange.shade900),
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ] else
                  const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _isPrintingZReport
                            ? null
                            : () => _printCombinedZReport(
                                  zNo: _assignedZNo,
                                  modLabel: _modLabel,
                                  isManual: true,
                                ),
                        icon: const Icon(Icons.print, size: 16),
                        label: Text(
                          _isPrintingZReport
                              ? 'Printing...'
                              : (_printSucceeded == true
                                  ? 'Reprint Z-Report'
                                  : 'Print Z-Report'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () {
                          if (mounted && Navigator.canPop(context)) {
                            Navigator.pop(context, true);
                          }
                        },
                        style: AppFormStyles.primaryButton(context),
                        child: const Text('Done'),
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

    final openedAt = widget.session.openedAt;
    final duration = TimeUtils.nowQatar().difference(openedAt);
    final hoursOpen =
        '${duration.inHours}h ${duration.inMinutes.remainder(60)}m';
    final m = _effectiveMetrics ?? RegisterSessionMetrics.empty();

    return PopScope(
      canPop: !_isClosing && !_isPrintingZReport,
      child: Dialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(color: colors.border)),
        child: Container(
          width: 880,
          constraints: BoxConstraints(
            maxHeight:
                (MediaQuery.sizeOf(context).height - 32).clamp(460.0, 720.0),
          ),
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
          child: TouchDialogKeyboardHost(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Pinned Header
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: widget.isForceClosed
                                ? [
                                    Colors.orange.shade400,
                                    Colors.orange.shade700
                                  ]
                                : [Colors.red.shade400, Colors.red.shade700],
                          ),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: Icon(
                          widget.isForceClosed
                              ? Icons.warning_amber_rounded
                              : Icons.lock,
                          color: Colors.white,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.isForceClosed
                                  ? 'Force Close Register'
                                  : (_step == 0
                                      ? 'Close Register — Step 1: Blind Count'
                                      : 'Close Register — Step 2: Verify & MOD PIN'),
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: colors.textPrimary,
                              ),
                            ),
                            Text(
                              _step == 0
                                  ? 'Count every note and coin in the drawer. Expected cash is hidden until verified.'
                                  : 'Review variance, then enter Manager PIN (MOD) to lock & print Z-Report.',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Step ${_step + 1} of 2',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: colors.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Scrollable body
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (widget.isForceClosed) ...[
                            AppFormInfoBanner(
                              icon: Icons.warning_amber_rounded,
                              color: colors.warning,
                              message:
                                  '${widget.activeOrderCount} active order(s) found. Force closing will NOT cancel them — they carry over to the next session.',
                            ),
                            const SizedBox(height: 12),
                          ],
                          if (_step == 0)
                            _buildBlindCountStep(colors)
                          else
                            _buildVerifyAndModStep(colors, m, hoursOpen),
                          if (_closeErrorMessage != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                color: colors.danger.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                    color:
                                        colors.danger.withValues(alpha: 0.3)),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.error_outline,
                                      size: 17, color: colors.danger),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _closeErrorMessage!,
                                      style: TextStyle(
                                        color: colors.danger,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Divider(height: 1, color: colors.border),
                  const SizedBox(height: 12),

                  // Pinned Action Row (always visible at 1024x768)
                  Row(
                    children: [
                      if (_step == 0)
                        Expanded(
                          child: TextButton(
                            onPressed: (_isClosing || _isPrintingZReport)
                                ? null
                                : () => Navigator.pop(context, false),
                            child: const Text('Cancel'),
                          ),
                        )
                      else
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: (_isClosing || _isPrintingZReport)
                                ? null
                                : () => setState(() {
                                      _recountCount++;
                                      _recountHistory.add({
                                        'counted': _countedCash,
                                        'expected': _expectedCashBalance,
                                        'at': TimeUtils.nowQatar()
                                            .toIso8601String(),
                                      });
                                      _step = 0;
                                      _closeErrorMessage = null;
                                    }),
                            icon: const Icon(Icons.arrow_back, size: 16),
                            label: const Text('Recount'),
                          ),
                        ),
                      const SizedBox(width: 10),
                      if (_step == 1 && widget.isSuperAdmin) ...[
                        Expanded(
                          flex: 2,
                          child: OutlinedButton.icon(
                            onPressed: (_isClosing || _isPrintingZReport)
                                ? null
                                : () =>
                                    _printCombinedZReport(isXReport: true),
                            icon: const Icon(Icons.print, size: 16),
                            label: const Text('PREVIEW X-REPORT'),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        flex: 2,
                        child: _step == 0
                            ? ElevatedButton.icon(
                                onPressed: _proceedFromBlindCount,
                                style: AppFormStyles.primaryButton(context),
                                icon: const Icon(Icons.fact_check_outlined,
                                    size: 18),
                                label: const Text(
                                  'VERIFY COUNT',
                                  style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.6),
                                ),
                              )
                            : ElevatedButton.icon(
                                onPressed: (_isClosing || _isPrintingZReport)
                                    ? null
                                    : _closeRegister,
                                style: widget.isForceClosed
                                    ? AppFormStyles.warningButton(context)
                                    : AppFormStyles.dangerButton(context),
                                icon: _isClosing
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(Icons.lock, size: 18),
                                label: Text(
                                  _isClosing
                                      ? 'Closing...'
                                      : 'MOD PIN & CLOSE',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.6),
                                ),
                              ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBlindCountStep(AppThemeColors colors) {
    return Builder(
      builder: (stepCtx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppFormInfoBanner(
            icon: Icons.visibility_off_outlined,
            color: colors.info,
            message:
                'Blind Count Active: Expected cash is hidden until you submit your physical count.',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: AppFormReadonlyTile(
                  label: 'Cashier',
                  value: DisplayNameFormatter.fromEmailOrName(
            widget.userEmail,
            fallback: 'Staff',
          ),
                  icon: Icons.person_outline,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: _packNoController,
                  maxLength: 60,
                  style: TextStyle(color: colors.textPrimary, fontSize: 13.5),
                  onTap: () => TouchKeyboardScope.openFor(
                    stepCtx,
                    _packNoController,
                    label: 'Deposit Pack No',
                  ),
                  decoration: AppFormStyles.inputDecoration(
                    context,
                    label: 'Pack No (Deposit Bag)',
                    hint: 'e.g. Pack #104',
                  ).copyWith(
                    counterText: '',
                    suffixIcon: TouchKeyboardSuffixButton(
                      textController: _packNoController,
                      label: 'Deposit Pack No',
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                    value: true,
                    label: Text('Notes', style: TextStyle(fontSize: 11.5)),
                    icon: Icon(Icons.payments_outlined, size: 15),
                  ),
                  ButtonSegment(
                    value: false,
                    label: Text('Total', style: TextStyle(fontSize: 11.5)),
                    icon: Icon(Icons.dialpad, size: 15),
                  ),
                ],
                selected: {_useDenominationMode},
                onSelectionChanged: (s) {
                  setState(() => _useDenominationMode = s.first);
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (!_useDenominationMode)
            LayoutBuilder(
              builder: (context, constraints) {
                final totalCol = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFormField(
                      controller: _closingBalanceController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                            RegExp(_dp == 0
                                ? r'^\d*$'
                                : r'^\d*\.?\d{0,' '$_dp' r'}')),
                      ],
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                      decoration: AppFormStyles.inputDecoration(
                        context,
                        label: 'Counted Physical Cash Total',
                        prefixText: AppConstants.currencySymbol,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _notesController,
                      maxLines: 2,
                      maxLength: 500,
                      style: TextStyle(color: colors.textPrimary),
                      onTap: () => TouchKeyboardScope.openFor(
                        stepCtx,
                        _notesController,
                        label: 'Closing Notes',
                      ),
                      decoration: AppFormStyles.inputDecoration(
                        context,
                        label: 'Notes (optional)',
                      ).copyWith(
                        counterText: '',
                        suffixIcon: TouchKeyboardSuffixButton(
                          textController: _notesController,
                          label: 'Closing Notes',
                        ),
                      ),
                    ),
                  ],
                );
                final pad = PosTouchNumpad(
                  controller: _closingBalanceController,
                  allowDecimal: true,
                  compact: true,
                );
                if (constraints.maxWidth >= 560) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 11, child: totalCol),
                      const SizedBox(width: 14),
                      Expanded(flex: 9, child: pad),
                    ],
                  );
                }
                return Column(children: [totalCol, const SizedBox(height: 12), pad]);
              },
            )
          else
          LayoutBuilder(
            builder: (context, constraints) {
              final counter = CashDenominationCounter(
                breakdown: _breakdown,
                selectedDenomination: _selectedDenom,
                onSelectDenomination: (d) {
                  setState(() {
                    _selectedDenom = d;
                    _syncSelectedDenomController();
                  });
                },
                onChanged: (next) {
                  setState(() {
                    _breakdown = next;
                    _closingBalanceController.text =
                        _fmtFixed(next.grandTotal);
                    _syncSelectedDenomController();
                  });
                },
                compact: true,
              );

              final padSection = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: colors.primary.withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Qty of ${CashDenominationBreakdown.labelFor(_selectedDenom)} ${AppConstants.currencySymbol.trim()}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: colors.primary,
                          ),
                        ),
                        Text(
                          _denomCountController.text.isEmpty
                              ? '0'
                              : _denomCountController.text,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                            color: colors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  PosTouchNumpad(
                    controller: _denomCountController,
                    allowDecimal: false,
                    maxLength: 5,
                    replaceDefaultZero: false,
                    hideDotInIntMode: true,
                    compact: true,
                    onChanged: _applyDenomCount,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _notesController,
                    maxLines: 2,
                    maxLength: 500,
                    style: TextStyle(color: colors.textPrimary),
                    onTap: () => TouchKeyboardScope.openFor(
                      stepCtx,
                      _notesController,
                      label: 'Closing Notes',
                    ),
                    decoration: AppFormStyles.inputDecoration(
                      context,
                      label: 'Notes (optional)',
                    ).copyWith(
                      counterText: '',
                      suffixIcon: TouchKeyboardSuffixButton(
                        textController: _notesController,
                        label: 'Closing Notes',
                      ),
                    ),
                  ),
                ],
              );

              if (constraints.maxWidth >= 600) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 12, child: counter),
                    const SizedBox(width: 14),
                    Expanded(flex: 8, child: padSection),
                  ],
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  counter,
                  const SizedBox(height: 12),
                  padSection,
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildVerifyAndModStep(
    AppThemeColors colors,
    RegisterSessionMetrics m,
    String hoursOpen,
  ) {
    final varianceColor = _variance.abs() <= 0.05
        ? colors.success
        : (_variance < 0 ? colors.danger : colors.warning);
    final metricsWarningBanner = (m.metricsTruncated || m.metricsIncomplete)
        ? Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: AppFormInfoBanner(
              color: colors.danger,
              message: m.metricsTruncated
                  ? 'Warning: Shift exceeded 5,000 orders — totals may be truncated. Verify before closing.'
                  : 'Warning: Cross-shift payment lookup failed — refresh before closing.',
            ),
          )
        : const SizedBox.shrink();

    return Builder(
      builder: (stepCtx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          metricsWarningBanner,
          Row(
            children: [
              _buildSummaryCard(
                'Expected Cash',
                CurrencyFormatter.format(_expectedCashBalance),
                colors.info,
              ),
              const SizedBox(width: 10),
              _buildSummaryCard(
                'Counted Cash',
                CurrencyFormatter.format(_countedCash),
                colors.primary,
              ),
              const SizedBox(width: 10),
              _buildSummaryCard(
                _variance.abs() <= 0.05
                    ? 'Balanced'
                    : (_variance < 0 ? 'Short' : 'Over'),
                CurrencyFormatter.format(_variance.abs()),
                varianceColor,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _buildSummaryCard(
                'Completed Orders',
                '${m.totalOrders}',
                Colors.blue,
              ),
              const SizedBox(width: 10),
              _buildSummaryCard(
                'Cash Sales',
                CurrencyFormatter.format(m.totalCashSales),
                Colors.teal,
              ),
              const SizedBox(width: 10),
              _buildSummaryCard(
                'Card / Online',
                CurrencyFormatter.format(
                    m.totalCardSales + m.totalOnlineSales + m.totalWalletSales),
                Colors.indigo,
              ),
              const SizedBox(width: 10),
              _buildSummaryCard('Duration', hoursOpen, Colors.orange),
            ],
          ),
          if (m.totalAggregatorSales > 0 || m.totalNonCashRefunds > 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.border),
              ),
              child: Text(
                'Excluded from Till Cash: '
                '${m.totalAggregatorSales > 0 ? "Aggregators ${CurrencyFormatter.format(m.totalAggregatorSales)}" : ""}'
                '${m.totalAggregatorSales > 0 && m.totalNonCashRefunds > 0 ? " • " : ""}'
                '${m.totalNonCashRefunds > 0 ? "Non-Cash Refunds ${CurrencyFormatter.format(m.totalNonCashRefunds)}" : ""}',
                style: TextStyle(fontSize: 11.5, color: colors.textSecondary),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'TILL RECONCILIATION',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: colors.textMuted,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 6),
                _reconcileLine('Opening Float (${widget.session.openingPackNo ?? "Cash fund"})',
                    CurrencyFormatter.format(widget.session.openingBalance), colors),
                _reconcileLine('+ Cash Sales',
                    CurrencyFormatter.format(m.totalCashSales), colors),
                if (m.totalPaidIns > 0)
                  _reconcileLine('+ Paid Ins',
                      CurrencyFormatter.format(m.totalPaidIns), colors),
                if (m.totalCashDrops > 0)
                  _reconcileLine('- Safe Drops',
                      CurrencyFormatter.format(m.totalCashDrops), colors,
                      color: colors.danger),
                if (m.totalPaidOuts > 0)
                  _reconcileLine('- Paid Outs',
                      CurrencyFormatter.format(m.totalPaidOuts), colors,
                      color: colors.danger),
                if (m.effectiveCashRefunds > 0)
                  _reconcileLine('- Cash Refunds',
                      CurrencyFormatter.format(m.effectiveCashRefunds), colors,
                      color: colors.danger),
                Divider(height: 14, color: colors.border),
                _reconcileLine(
                    'Closing Count (${_packNoController.text.trim().isNotEmpty ? _packNoController.text.trim() : "—"}) • ${_breakdown.totalPieces} pcs',
                    CurrencyFormatter.format(_countedCash),
                    colors,
                    bold: true),
              ],
            ),
          ),
          if (_hasLargeVariance) ...[
            const SizedBox(height: 10),
            AppFormInfoBanner(
              icon: _variance < 0 ? Icons.trending_down : Icons.trending_up,
              color: _variance < 0 ? colors.danger : colors.warning,
              message:
                  'Cash ${_variance < 0 ? "short" : "over"} by ${CurrencyFormatter.format(_variance.abs())}. Enter an explanation note below before closing.',
            ),
          ],
          const SizedBox(height: 10),
          TextFormField(
            controller: _notesController,
            maxLines: 2,
            maxLength: 500,
            style: TextStyle(color: colors.textPrimary),
            onTap: () => TouchKeyboardScope.openFor(
              stepCtx,
              _notesController,
              label: 'Variance / Closing Notes',
            ),
            decoration: AppFormStyles.inputDecoration(
              context,
              label: _hasLargeVariance
                  ? 'Explanation Note (Required for Large Variance) *'
                  : 'Closing Notes (optional)',
            ).copyWith(
              suffixIcon: TouchKeyboardSuffixButton(
                textController: _notesController,
                label: 'Closing Notes',
              ),
            ),
          ),
          const SizedBox(height: 8),
          AppFormInfoBanner(
            icon: Icons.verified_user_outlined,
            color: colors.primary,
            message:
                'Manager on Duty (MOD) PIN is required to finalize closing. Printout includes physical signature lines for both Cashier and MOD.',
          ),
        ],
      ),
    );
  }

  Widget _reconcileLine(
    String label,
    String value,
    AppThemeColors colors, {
    bool bold = false,
    Color? color,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                color: color ?? colors.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
              color: color ?? colors.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCard(String label, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w900,
                color: color.withValues(alpha: 0.8),
                letterSpacing: 0.4,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _proceedFromBlindCount() async {
    final counted = _countedCash;
    if (counted <= 0.0001) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Confirm Empty Drawer (0.00)?'),
          content: const Text(
            'You have not counted any cash yet. Expected cash will be revealed after confirming.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep Counting'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Yes, Drawer Is 0.00'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }

    // Lock the very first blind count for loss-prevention audit trail.
    _initialBlindCount ??= counted;

    // Refresh live metrics before revealing reconciliation so sales or drops
    // made while counting are included accurately.
    String? metricsWarning;
    final branchId = widget.session.branchIds.isNotEmpty
        ? widget.session.branchIds.first
        : '';
    if (branchId.isNotEmpty) {
      try {
        final fresh = await widget.registerService.computeSessionMetrics(
          branchId,
          widget.session.openedAt,
          sessionId: widget.session.id,
        );
        if (mounted) _liveMetrics = fresh;
      } catch (e) {
        metricsWarning =
            'Unable to refresh live sales totals (${PosRegisterService.displayError(e)}). Verify expected cash before closing.';
      }
    }

    if (!mounted) return;
    setState(() {
      _closeErrorMessage = metricsWarning;
      _step = 1;
    });
  }

  Future<void> _printCombinedZReport({
    bool isXReport = false,
    String? zNo,
    String? modLabel,
    bool isManual = false,
  }) async {
    if (_isPrintingZReport) return;
    setState(() {
      _isPrintingZReport = true;
      if (!isXReport) {
        _printSucceeded = null;
        _printStatusMessage = 'Sending Z-Report to printer...';
      }
    });
    try {
      final m = _effectiveMetrics;
      final ok = await ZReportService.printZReport(
        context: context,
        session: widget.session,
        metrics: m,
        closingBalance: _countedCash,
        expectedCashBalance: _expectedCashBalance,
        variance: _variance,
        closedBy: widget.userEmail,
        isXReport: isXReport,
        zReportNumber: zNo ?? widget.session.zReportNumber,
        companyName: widget.companyName,
        branchName: widget.branchName,
        openingPackNo: widget.session.openingPackNo,
        closingPackNo: _packNoController.text.trim(),
        openingDenominations: widget.session.openingDenominations,
        closingDenominations: _useDenominationMode ? _breakdown : null,
        managerPinApprovedBy: modLabel,
        initialBlindCount: _initialBlindCount,
        recountCount: _recountCount,
        notes: _notesController.text.trim(),
        cashMovements: m?.cashMovements,
      );
      if (mounted && !isXReport) {
        setState(() {
          _printSucceeded = ok;
          _printStatusMessage = ok
              ? 'Z-Report sent to printer'
              : 'Auto-print did not finish — tap Print Z-Report';
        });
      }
    } catch (_) {
      if (mounted) {
        if (!isXReport) {
          setState(() {
            _printSucceeded = false;
            _printStatusMessage = 'Print failed — tap Print Z-Report to retry';
          });
        }
        if (isManual || isXReport) {
          showAppErrorDialog(
            context,
            Exception(
              'Failed to print ${isXReport ? "X-Report" : "Z-Report"}. Please check printer settings.',
            ),
          );
        }
      }
    } finally {
      if (mounted) setState(() => _isPrintingZReport = false);
    }
  }

  Future<void> _closeRegister() async {
    if (_isClosing || _isPrintingZReport) return;

    if (_hasLargeVariance && _notesController.text.trim().isEmpty) {
      setState(() => _closeErrorMessage =
          'Add an explanation note for the large cash variance before closing.');
      return;
    }

    // Mandatory MOD Manager PIN sign-off on EVERY close (no drawn digital signature)
    final branchId = widget.session.branchIds.isNotEmpty
        ? widget.session.branchIds.first
        : '';
    final pin = await showForceClearPinDialog(
      context,
      tableName: 'Close Register (MOD Sign-Off)',
      message:
          'Any authorized branch manager can enter their personal login PIN to approve closing. '
          'Variance: ${CurrencyFormatter.format(_variance.abs())} '
          '(${_variance.abs() <= 0.05 ? "Balanced" : (_variance < 0 ? "Short" : "Over")}).',
    );
    if (!mounted || pin == null || pin.trim().isEmpty) return;

    ManagerPinApproval approval;
    try {
      approval = await runWithPosLoadingOverlay(
        context,
        message: 'Verifying MOD PIN...',
        task: () => PosFirestoreMutationService.instance.verifyManagerPin(
          branchId: branchId,
          tableId: 'register_close_${widget.session.id}',
          managerPin: pin,
          actor: PosMutationActor(
            id: widget.userEmail,
            name: widget.userEmail,
            role: 'cashier',
            branchIds: widget.session.branchIds,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _closeErrorMessage = PosRegisterService.displayError(e));
      }
      return;
    }
    if (!mounted) return;

    final modLabel = approval.displayLabel;
    setState(() {
      _isClosing = true;
      _closeErrorMessage = null;
    });

    final durationMinutes =
        TimeUtils.nowQatar().difference(widget.session.openedAt).inMinutes;

    try {
      // Refresh metrics right before closing so mid-count sales, drops, or
      // paid-outs are NEVER silently dropped from the saved Z-Report.
      final prevExpected = _expectedCashBalance;
      try {
        final freshMetrics = await widget.registerService.computeSessionMetrics(
          branchId,
          widget.session.openedAt,
          sessionId: widget.session.id,
        );
        _liveMetrics = freshMetrics;
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _isClosing = false;
          _closeErrorMessage =
              'Could not verify live session metrics before closing (${PosRegisterService.displayError(e)}). Check connection and retry.';
        });
        return;
      }
      if (!mounted) return;
      final epsilon = _dp == 3 ? 0.001 : 0.01;
      if ((_expectedCashBalance - prevExpected).abs() > epsilon) {
        setState(() {
          _isClosing = false;
          _closeErrorMessage =
              'Expected cash updated to ${CurrencyFormatter.format(_expectedCashBalance)} due to new sales/cash movements while counting. Review the updated variance and close again.';
        });
        return;
      }

      // Atomic sequential Z-Report number is allocated inside closeRegister's
      // Firestore transaction (pass null to avoid client-side collisions).
      final assignedZNo = await runWithPosLoadingOverlay<String?>(
        context,
        message: widget.isForceClosed
            ? 'Force closing register...'
            : 'Closing register...',
        subtitle: 'Assigning Z-Report number & locking shift',
        task: () => widget.registerService.closeRegisterWithAudit(
          sessionId: widget.session.id,
          closingBalance: _countedCash,
          expectedBalance: _expectedCashBalance,
          closedBy: widget.userEmail,
          modApprovedBy: modLabel,
          modApprovedUid: approval.uid,
          closingPackNo: _packNoController.text.trim(),
          closingDenominations: _useDenominationMode ? _breakdown : null,
          notes: _notesController.text.trim(),
          metrics: _effectiveMetrics,
          initialBlindCount: _initialBlindCount,
          recountCount: _recountCount,
          recountHistory: _recountHistory,
          isForceClosed: widget.isForceClosed,
          activeOrdersAtClose: widget.activeOrderCount,
          sessionDurationMinutes: durationMinutes,
        ),
      );

      if (!mounted) return;
      _assignedZNo = assignedZNo ?? widget.session.id;
      _modLabel = modLabel;
      setState(() {
        _isClosing = false;
        _succeeded = true;
      });
      _successAnim.forward();

      if (widget.autoPrintOnClose) {
        unawaited(
          _printCombinedZReport(
            zNo: _assignedZNo,
            modLabel: modLabel,
            isManual: false,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _closeErrorMessage = PosRegisterService.displayError(e));
      }
    } finally {
      if (mounted && !_succeeded) setState(() => _isClosing = false);
    }
  }
}
