// lib/Screens/pos/pos_register_dialog.dart
// Odoo-style Register Opening / Closing Dialog for POS

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../services/pos/pos_register_service.dart';
import '../../services/pos/z_report_service.dart';
import '../../services/print/printer_config_service.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/app_form_components.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import '../../utils/currency_formatter.dart';
import '../../constants.dart';
import '../../Widgets/TimeUtils.dart';
import '../../theme/app_theme_tokens.dart';

/// Dialog shown when POS starts for the day — cashier enters opening balance
class PosRegisterOpeningDialog extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String userEmail;
  final PosRegisterService registerService;
  final PosRegisterSession? staleSession;

  const PosRegisterOpeningDialog({
    super.key,
    required this.branchId,
    required this.branchName,
    required this.userEmail,
    required this.registerService,
    this.staleSession,
  });

  @override
  State<PosRegisterOpeningDialog> createState() =>
      _PosRegisterOpeningDialogState();
}

class _PosRegisterOpeningDialogState extends State<PosRegisterOpeningDialog>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _balanceController = TextEditingController(text: '0.00');
  final _notesController = TextEditingController();
  bool _isOpening = false;
  bool _succeeded = false;
  PosRegisterSession? _resultSession;
  late final AnimationController _successAnim;

  PosRegisterSession? _staleSession;
  bool _isForceClosingStale = false;

  @override
  void initState() {
    super.initState();
    _staleSession = widget.staleSession;
    _successAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
  }

  @override
  void dispose() {
    _successAnim.dispose();
    _balanceController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    // ── Success state: show brief checkmark then auto-dismiss ──
    if (_succeeded) {
      return PopScope(
        canPop: false,
        child: Dialog(
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(color: colors.border)),
          child: Container(
            width: 400,
            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ScaleTransition(
                  scale: CurvedAnimation(
                    parent: _successAnim,
                    curve: Curves.elasticOut,
                  ),
                  child: Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Colors.green.shade400, Colors.green.shade700],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.check_rounded,
                        color: Colors.white, size: 48),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  'Register Opened!',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      color: colors.textPrimary),
                ),
                const SizedBox(height: 8),
                Text(
                  'POS is ready for business.',
                  style: TextStyle(fontSize: 14, color: colors.textSecondary),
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
        subtitle: widget.branchName,
        icon: Icons.point_of_sale,
        maxWidth: 780,
        maxHeight: 680,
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
          const SizedBox(width: 12),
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
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Builder(
                builder: (formContext) {
                  final balanceFieldSection = Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Info banner (or Stale Session banner)
                      if (_staleSession != null)
                        AppFormInfoBanner(
                          icon: Icons.warning_amber_rounded,
                          color: colors.danger,
                          message:
                              'A register from ${DateFormat('yyyy-MM-dd').format(TimeUtils.getRestaurantTime(_staleSession!.openedAt))} was never closed. Force-close it now to ensure session analytics remain accurate.',
                          action: SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              onPressed:
                                  _isForceClosingStale ? null : _forceCloseStale,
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
                          ),
                        )
                      else
                        AppFormInfoBanner(
                          color: colors.info,
                          message:
                              'Count the cash in your register and enter the opening balance to start the day.',
                        ),
                      const SizedBox(height: 16),
                      // Cashier
                      AppFormReadonlyTile(
                        label: 'Cashier',
                        value: widget.userEmail,
                        icon: Icons.person_outline,
                      ),
                      const SizedBox(height: 14),
                      // Opening Balance
                      Text(
                        'OPENING CASH BALANCE',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            color: colors.textMuted,
                            letterSpacing: 1),
                      ),
                      const SizedBox(height: 8),
                      TextFormField(
                        controller: _balanceController,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                              RegExp(r'^\d+\.?\d{0,2}')),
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
                            return 'Amount exceeds maximum till capacity (500,000 ${AppConstants.currencySymbol})';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 14),
                      // Notes
                      TextFormField(
                        controller: _notesController,
                        maxLines: 2,
                        maxLength: 500,
                        style: TextStyle(color: colors.textPrimary),
                        onTap: () {
                          TouchKeyboardScope.openFor(
                            formContext,
                            _notesController,
                            label: 'Register Notes',
                          );
                        },
                        decoration: AppFormStyles.inputDecoration(
                          context,
                          label: 'Notes (optional)',
                          hint: 'Any observations about the register...',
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
                    presetPrefix: '${AppConstants.currencySymbol.trim()} ',
                    compact: true,
                  );

                  return LayoutBuilder(
                    builder: (context, constraints) {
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
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _forceCloseStale() async {
    if (_staleSession == null) return;
    setState(() => _isForceClosingStale = true);

    try {
      await widget.registerService.forceCloseStaleSession(_staleSession!);
      if (mounted) {
        setState(() {
          _staleSession = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Previous register session was successfully force-closed.'),
            backgroundColor: Colors.green,
            duration: Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        final errorMessage = PosRegisterService.displayError(e);
        showAppErrorDialog(
          context,
          Exception('Failed to force close: $errorMessage'),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isForceClosingStale = false);
      }
    }
  }

  Future<void> _openRegister() async {
    if (_isOpening || _isForceClosingStale) return;
    if (!_formKey.currentState!.validate()) return;

    final balance = double.tryParse(_balanceController.text.trim()) ?? 0.0;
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
              'Are you sure the starting cash balance is exactly ${AppConstants.currencySymbol}0.00?\n\n'
              'Usually a register has a starting float for making change.',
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
      if (confirm != true) return;
    }

    if (_isOpening || _isForceClosingStale) return;
    setState(() => _isOpening = true);
    try {
      final session = await widget.registerService.openRegister(
        branchId: widget.branchId,
        openedBy: widget.userEmail,
        openingBalance: balance,
        notes: _notesController.text.trim(),
      );
      if (mounted) {
        // Kick cash drawer for opening float count
        final config = PrinterConfigService.instance;
        if (config.autoKickDrawerOnRegister) {
          unawaited(config.kickCashDrawer());
          unawaited(
            widget.registerService.logCashDrawerEvent(
              branchId: widget.branchId,
              registerSessionId: session.id,
              openedBy: widget.userEmail,
              trigger: 'register_open',
              amount: balance,
              reason: 'Opening float cash count',
            ),
          );
        }

        // Show success animation, then dismiss after a short delay
        _resultSession = session;
        setState(() => _succeeded = true);
        _successAnim.forward();
        await Future.delayed(const Duration(milliseconds: 900));
        if (mounted && Navigator.canPop(context)) {
          Navigator.pop(context, _resultSession);
        }
      }
    } catch (e) {
      if (mounted) {
        final errorMessage = PosRegisterService.displayError(e);
        showAppErrorDialog(context, Exception(errorMessage));
      }
    } finally {
      if (mounted && !_succeeded) setState(() => _isOpening = false);
    }
  }
}

/// Closing dialog — summarize the day and enter closing balance
class PosRegisterClosingDialog extends StatefulWidget {
  final PosRegisterSession session;
  final String userEmail;
  final PosRegisterService registerService;
  final double totalSales;
  final RegisterSessionMetrics? metrics;
  final bool isForceClosed;
  final int activeOrderCount;
  final bool isSuperAdmin;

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
  });

  @override
  State<PosRegisterClosingDialog> createState() =>
      _PosRegisterClosingDialogState();
}

class _PosRegisterClosingDialogState extends State<PosRegisterClosingDialog>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _closingBalanceController = TextEditingController();
  final _notesController = TextEditingController();
  bool _isClosing = false;
  bool _isPrintingZReport = false;
  bool _succeeded = false;
  late final AnimationController _successAnim;


  /// INDUSTRY GRADE: Expected amount of cash physically in the register drawer.
  /// Card and online payments never enter the till, so only cash sales are added.
  /// Cash refunds paid out of the till are deducted to prevent false shortages.
  double get _expectedCashBalance {
    final cashSales = widget.metrics?.totalCashSales ?? 0.0;
    final totalRefunds = widget.metrics?.totalRefunds ?? 0.0;
    return widget.session.openingBalance + cashSales - totalRefunds;
  }

  double get _variance {
    final closing =
        double.tryParse(_closingBalanceController.text) ?? _expectedCashBalance;
    return closing - _expectedCashBalance;
  }

  bool get _hasLargeVariance {
    final absVariance = _variance.abs();
    final absExpected = _expectedCashBalance.abs();
    if (absExpected > 0 && (absVariance / absExpected) > 0.05) {
      return true;
    }
    if (absVariance > 50) return true;
    return false;
  }

  @override
  void initState() {
    super.initState();
    _closingBalanceController.text = _expectedCashBalance.toStringAsFixed(2);
    _closingBalanceController.addListener(() {
      if (mounted) setState(() {});
    });
    _successAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    // Auto-kick drawer so cashier can physically count cash for reconciliation
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final config = PrinterConfigService.instance;
      if (config.autoKickDrawerOnRegister) {
        unawaited(config.kickCashDrawer());
        final branchId = widget.session.branchIds.isNotEmpty
            ? widget.session.branchIds.first
            : '';
        if (branchId.isNotEmpty) {
          unawaited(
            widget.registerService.logCashDrawerEvent(
              branchId: branchId,
              registerSessionId: widget.session.id,
              openedBy: widget.userEmail,
              trigger: 'register_close',
              reason: 'Closing register cash reconciliation count',
            ),
          );
        }
      }
    });
  }

  @override
  void dispose() {
    _successAnim.dispose();
    _closingBalanceController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    // ── Success state: show brief confirmation then auto-dismiss ──
    if (_succeeded) {
      return PopScope(
        canPop: false,
        child: Dialog(
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(color: colors.border)),
          child: Container(
            width: 400,
            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ScaleTransition(
                  scale: CurvedAnimation(
                    parent: _successAnim,
                    curve: Curves.elasticOut,
                  ),
                  child: Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: widget.isForceClosed
                            ? [Colors.orange.shade400, Colors.orange.shade700]
                            : [Colors.red.shade400, Colors.red.shade700],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      widget.isForceClosed
                          ? Icons.warning_amber_rounded
                          : Icons.lock_rounded,
                      color: Colors.white,
                      size: 48,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  widget.isForceClosed
                      ? 'Register Force-Closed'
                      : 'Register Closed',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      color: colors.textPrimary),
                ),
                const SizedBox(height: 8),
                Text(
                  'Session ended. Have a good day!',
                  style: TextStyle(fontSize: 14, color: colors.textSecondary),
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
    final m = widget.metrics ?? RegisterSessionMetrics.empty();

    return PopScope(
      canPop: !_isClosing && !_isPrintingZReport,
      child: Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: colors.border)),
      child: Container(
        width: 820,
        constraints: BoxConstraints(
          maxHeight: (MediaQuery.sizeOf(context).height - 40).clamp(440.0, 700.0),
        ),
        padding: const EdgeInsets.all(24),
        child: TouchDialogKeyboardHost(
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                // Header
                Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: widget.isForceClosed
                              ? [Colors.orange.shade400, Colors.orange.shade700]
                              : [Colors.red.shade400, Colors.red.shade700],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        widget.isForceClosed
                            ? Icons.warning_amber_rounded
                            : Icons.lock,
                        color: Colors.white,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.isForceClosed
                                ? 'Force Close Register'
                                : 'Close Register',
                            style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w900,
                                color: colors.textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text('End of day cash reconciliation',
                              style: TextStyle(
                                  fontSize: 12, color: colors.textSecondary)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // Force close warning
                if (widget.isForceClosed) ...[
                  AppFormInfoBanner(
                    icon: Icons.warning_amber_rounded,
                    color: colors.warning,
                    message:
                        '${widget.activeOrderCount} active order(s) found. Force closing will NOT cancel them - they will carry over to the next session.',
                  ),
                  const SizedBox(height: 16),
                ],

                // Summary row 1: Opening, Sales, Duration
                Row(
                  children: [
                    _buildSummaryCard(
                        'Opening Balance',
                        CurrencyFormatter.format(widget.session.openingBalance),
                        const Color(0xFF8AB4F8)),
                    const SizedBox(width: 10),
                    _buildSummaryCard(
                        'Total Sales',
                        CurrencyFormatter.format(widget.totalSales),
                        Colors.green),
                    const SizedBox(width: 10),
                    _buildSummaryCard('Duration', hoursOpen, Colors.orange),
                  ],
                ),
                const SizedBox(height: 10),

                // Summary row 2: Payment breakdown
                if (m.totalOrders > 0) ...[
                  Row(
                    children: [
                      _buildSummaryCard(
                          'Orders', '${m.totalOrders}', Colors.blue),
                      const SizedBox(width: 10),
                      _buildSummaryCard(
                          'Cash Sales',
                          CurrencyFormatter.format(m.totalCashSales),
                          Colors.teal),
                      const SizedBox(width: 10),
                      _buildSummaryCard(
                          'Card Sales',
                          CurrencyFormatter.format(m.totalCardSales),
                          Colors.indigo),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (m.totalOnlineSales > 0 || m.totalCancelled > 0)
                    Row(
                      children: [
                        if (m.totalOnlineSales > 0) ...[
                          _buildSummaryCard(
                              'Online Sales',
                              CurrencyFormatter.format(m.totalOnlineSales),
                              Colors.cyan),
                          const SizedBox(width: 10),
                        ],
                        if (m.totalCancelled > 0) ...[
                          _buildSummaryCard(
                              'Cancelled', '${m.totalCancelled}', Colors.red),
                          const SizedBox(width: 10),
                        ],
                        const Expanded(child: SizedBox()),
                      ],
                    ),
                  const SizedBox(height: 6),
                ],

                // Expected balance — INDUSTRY GRADE: Show cash-only total
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.success.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: colors.success.withValues(alpha: 0.24)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.calculate,
                              size: 18, color: colors.success),
                          const SizedBox(width: 10),
                          Text('Expected Cash in Drawer: ',
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: colors.textSecondary)),
                          Text(CurrencyFormatter.format(_expectedCashBalance),
                              style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                  color: colors.success)),
                        ],
                      ),
                      if ((widget.metrics?.totalCardSales ?? 0) > 0 ||
                          (widget.metrics?.totalOnlineSales ?? 0) > 0) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Card: ${CurrencyFormatter.format(widget.metrics?.totalCardSales ?? 0)}'
                          '${(widget.metrics?.totalOnlineSales ?? 0) > 0 ? " • Online: ${CurrencyFormatter.format(widget.metrics?.totalOnlineSales ?? 0)}" : ""}'
                          ' (not included — these don\'t enter the till)',
                          style: TextStyle(
                              fontSize: 11,
                              color: colors.textMuted,
                              fontStyle: FontStyle.italic),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // Closing balance + Embedded Touch Numpad
                Builder(
                  builder: (closingCtx) {
                    final expectedStr = _expectedCashBalance.toStringAsFixed(2);
                    final balanceAndNotes = Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ACTUAL CLOSING BALANCE',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: colors.textMuted,
                              letterSpacing: 1),
                        ),
                        const SizedBox(height: 8),
                        TextFormField(
                          controller: _closingBalanceController,
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                                RegExp(r'^\d+\.?\d{0,2}')),
                          ],
                          style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: colors.textPrimary),
                          decoration: AppFormStyles.inputDecoration(
                            context,
                            label: 'Actual Closing Balance',
                            prefixText: AppConstants.currencySymbol,
                          ),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) {
                              return 'Enter closing balance';
                            }
                            final amount = double.tryParse(v.trim());
                            if (amount == null) return 'Invalid amount';
                            if (amount < 0) return 'Amount cannot be negative';
                            if (amount > 500000) {
                              return 'Amount exceeds maximum till capacity (500,000 ${AppConstants.currencySymbol})';
                            }
                            return null;
                          },
                        ),
                        if (_hasLargeVariance) ...[
                          const SizedBox(height: 12),
                          AppFormInfoBanner(
                            icon: _variance < 0
                                ? Icons.trending_down
                                : Icons.trending_up,
                            color: _variance < 0
                                ? colors.danger
                                : colors.warning,
                            message: _variance < 0
                                ? 'Cash short by ${CurrencyFormatter.format(_variance.abs())}. Please verify your count.'
                                : 'Cash over by ${CurrencyFormatter.format(_variance.abs())}. Please verify your count.',
                          ),
                        ],
                        const SizedBox(height: 14),
                        TextFormField(
                          controller: _notesController,
                          maxLines: 2,
                          maxLength: 500,
                          style: TextStyle(color: colors.textPrimary),
                          onTap: () {
                            TouchKeyboardScope.openFor(
                              closingCtx,
                              _notesController,
                              label: 'Closing Notes',
                            );
                          },
                          decoration: AppFormStyles.inputDecoration(
                            context,
                            label: 'Notes (optional)',
                          ).copyWith(
                            suffixIcon: TouchKeyboardSuffixButton(
                              textController: _notesController,
                              label: 'Closing Notes',
                            ),
                          ),
                        ),
                      ],
                    );

                    final closingNumpad = PosTouchNumpad(
                      controller: _closingBalanceController,
                      allowDecimal: true,
                      presets: [expectedStr, '0.00'],
                      presetPrefix: '${AppConstants.currencySymbol.trim()} ',
                      compact: true,
                    );

                    return LayoutBuilder(
                      builder: (context, constraints) {
                        if (constraints.maxWidth >= 560) {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 11, child: balanceAndNotes),
                              const SizedBox(width: 16),
                              Expanded(flex: 9, child: closingNumpad),
                            ],
                          );
                        }
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            balanceAndNotes,
                            const SizedBox(height: 14),
                            closingNumpad,
                          ],
                        );
                      },
                    );
                  },
                ),
                const SizedBox(height: 24),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isCompact = constraints.maxWidth < 440;
                    final cancelButton = TextButton(
                      onPressed: (_isClosing || _isPrintingZReport)
                          ? null
                          : () {
                              if (mounted && Navigator.canPop(context)) {
                                Navigator.pop(context, false);
                              }
                            },
                      style: TextButton.styleFrom(
                        foregroundColor: colors.textSecondary,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: const Text('Cancel'),
                    );

                    final printButton = OutlinedButton.icon(
                      onPressed: (_isClosing || _isPrintingZReport)
                          ? null
                          : _handlePrintZReport,
                      icon: _isPrintingZReport
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.print, size: 16),
                      label: Text(
                        _isPrintingZReport ? 'PRINTING...' : 'Z-REPORT',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    );

                    final closeButton = ElevatedButton.icon(
                      onPressed: (_isClosing || _isPrintingZReport) ? null : _closeRegister,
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
                            : widget.isForceClosed
                                ? 'FORCE CLOSE'
                                : 'CLOSE REGISTER',
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, letterSpacing: 1),
                      ),
                    );

                    if (isCompact) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          closeButton,
                          const SizedBox(height: 8),
                          printButton,
                          const SizedBox(height: 4),
                          cancelButton,
                        ],
                      );
                    }

                    return Row(
                      children: [
                        Expanded(child: cancelButton),
                        const SizedBox(width: 8),
                        Expanded(flex: 2, child: printButton),
                        const SizedBox(width: 8),
                        Expanded(flex: 2, child: closeButton),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        ),
      ),
    ),
  );
  }

  Widget _buildSummaryCard(String label, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.15)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label.toUpperCase(),
                style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    color: color.withValues(alpha: 0.7),
                    letterSpacing: 0.5)),
            const SizedBox(height: 4),
            Text(value,
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w800, color: color)),
          ],
        ),
      ),
    );
  }

  Future<void> _handlePrintZReport() async {
    if (_isPrintingZReport || _isClosing) return;
    setState(() => _isPrintingZReport = true);
    final closing = double.tryParse(_closingBalanceController.text.trim()) ?? _expectedCashBalance;
    try {
      await ZReportService.printZReport(
        context: context,
        session: widget.session,
        metrics: widget.metrics,
        closingBalance: closing,
        expectedCashBalance: _expectedCashBalance,
        variance: closing - _expectedCashBalance,
        closedBy: widget.userEmail,
        notes: _notesController.text.trim(),
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Failed to print Z-Report: $e'));
      }
    } finally {
      if (mounted) {
        setState(() => _isPrintingZReport = false);
      }
    }
  }

  Future<void> _closeRegister() async {
    if (_isClosing || _isPrintingZReport) return;
    if (!_formKey.currentState!.validate()) return;

    if (_hasLargeVariance) {
      if (_notesController.text.trim().isEmpty) {
        showAppErrorDialog(
          context,
          Exception('Please add a note explaining the large cash variance.'),
        );
        return;
      }

      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final dialogColors = ctx.appColors;
          return AlertDialog(
            backgroundColor: dialogColors.surface,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: dialogColors.warning),
                const SizedBox(width: 10),
                Text('Large Variance Detected',
                    style: TextStyle(color: dialogColors.textPrimary)),
              ],
            ),
            content: Text(
              'The variance is ${CurrencyFormatter.format(_variance.abs())} (${_variance < 0 ? "short" : "over"}). Are you sure you want to close the register?',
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
                child: const Text('Close Anyway'),
              ),
            ],
          );
        },
      );
      if (proceed != true) return;
    }

    if (_isClosing || _isPrintingZReport) return;
    setState(() => _isClosing = true);
    final durationMinutes =
        TimeUtils.nowQatar().difference(widget.session.openedAt).inMinutes;

    try {
      await widget.registerService.closeRegister(
        sessionId: widget.session.id,
        closingBalance: double.tryParse(_closingBalanceController.text.trim()) ?? _expectedCashBalance,
        expectedBalance: _expectedCashBalance,
        closedBy: widget.userEmail,
        notes: _notesController.text.trim(),
        metrics: widget.metrics,
        isForceClosed: widget.isForceClosed,
        overriddenBy: widget.isForceClosed ? widget.userEmail : null,
        activeOrdersAtClose: widget.activeOrderCount,
        sessionDurationMinutes: durationMinutes,
      );
      if (mounted) {
        // Show success animation, then dismiss after a short delay
        setState(() => _succeeded = true);
        _successAnim.forward();
        await Future.delayed(const Duration(milliseconds: 900));
        if (mounted && Navigator.canPop(context)) {
          Navigator.pop(context, true);
        }
      }
    } catch (e) {
      if (mounted) {
        final errorMessage = PosRegisterService.displayError(e);
        showAppErrorDialog(context, Exception(errorMessage));
      }
    } finally {
      if (mounted && !_succeeded) setState(() => _isClosing = false);
    }
  }
}
