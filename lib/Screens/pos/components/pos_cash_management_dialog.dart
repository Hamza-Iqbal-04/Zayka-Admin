// lib/Screens/pos/components/pos_cash_management_dialog.dart
// In-POS Cash Drawer & Register Hub:
// 1. No-Sale / Open Drawer   2. Cash Drop   3. Paid Out   4. Paid In
// 5. X-Report Snapshot       6. Shift History & Z-Report Reprint

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../Widgets/app_form_components.dart';
import '../../../Widgets/pos_touch_keyboard.dart';
import '../../../constants.dart';
import '../../../services/pos/pos_register_service.dart';
import '../../../services/pos/z_report_service.dart';
import '../../../services/print/printer_config_service.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../utils/currency_formatter.dart';

class PosCashManagementDialog extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String actorName;
  final PosRegisterSession? session;
  final PosRegisterService registerService;
  final bool canViewXReport;

  const PosCashManagementDialog({
    super.key,
    required this.branchId,
    required this.branchName,
    required this.actorName,
    required this.session,
    required this.registerService,
    this.canViewXReport = false,
  });

  @override
  State<PosCashManagementDialog> createState() =>
      _PosCashManagementDialogState();
}

class _PosCashManagementDialogState extends State<PosCashManagementDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  // Shared inputs
  final _amountController = TextEditingController();
  final _reasonController = TextEditingController();
  String _noSaleReason = 'Making Change';
  String _paidOutCategory = 'supplies';
  bool _isBusy = false;
  String? _statusMessage;
  bool _statusIsError = false;
  String? _pendingMovementOpId;
  String? _pendingMovementSignature;

  // X-Report state
  bool _isLoadingXReport = false;
  RegisterSessionMetrics? _xMetrics;
  String? _xReportError;

  // History state
  bool _isLoadingHistory = false;
  List<PosRegisterSession> _history = const [];
  String? _historyError;

  @override
  void initState() {
    super.initState();
    final tabCount = widget.session != null
        ? (widget.canViewXReport ? 6 : 5)
        : 2;
    _tabController = TabController(
      length: tabCount,
      vsync: this,
    );
    _tabController.addListener(_onTabChanged);
    _loadHistory();
  }

  void _onTabChanged() {
    if (_tabController.indexIsChanging) return;
    if (widget.session != null &&
        widget.canViewXReport &&
        _tabController.index == 4 &&
        _xMetrics == null) {
      _loadXReport();
    }
    final historyIdx = widget.session != null
        ? (widget.canViewXReport ? 5 : 4)
        : 1;
    if (_tabController.index == historyIdx) {
      if (_history.isEmpty && !_isLoadingHistory) _loadHistory();
    }
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _amountController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  void _setStatus(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = message;
      _statusIsError = isError;
    });
  }

  Future<void> _loadXReport() async {
    final session = widget.session;
    if (session == null || widget.branchId.isEmpty) return;
    setState(() {
      _isLoadingXReport = true;
      _xReportError = null;
    });
    try {
      final metrics = await widget.registerService.computeSessionMetrics(
        widget.branchId,
        session.openedAt,
        sessionId: session.id,
      );
      if (mounted) setState(() => _xMetrics = metrics);
    } catch (e) {
      if (mounted) {
        setState(() => _xReportError = PosRegisterService.displayError(e));
      }
    } finally {
      if (mounted) setState(() => _isLoadingXReport = false);
    }
  }

  Future<void> _loadHistory() async {
    if (widget.branchId.isEmpty) return;
    setState(() {
      _isLoadingHistory = true;
      _historyError = null;
    });
    try {
      final now = TimeUtils.nowQatar();
      final list = await widget.registerService.getSessionHistory(
        branchIds: [widget.branchId],
        startDate: now.subtract(const Duration(days: 30)),
        endDate: now,
        limit: 40,
      );
      if (mounted) {
        setState(() {
          _history = list.where((s) => !s.isOpen).toList();
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _historyError = PosRegisterService.displayError(e));
      }
    } finally {
      if (mounted) setState(() => _isLoadingHistory = false);
    }
  }

  Future<void> _kickDrawer(String trigger, String reason, {double? amount}) async {
    final config = PrinterConfigService.instance;
    final kickResult = await config.kickCashDrawerWithRetry();
    unawaited(
      widget.registerService.logCashDrawerEvent(
        branchId: widget.branchId,
        registerSessionId: widget.session?.id,
        openedBy: widget.actorName,
        trigger: trigger,
        reason: kickResult.success
            ? reason
            : '$reason (kick failed: ${kickResult.message})',
        amount: amount,
      ),
    );
    if (!kickResult.success && mounted) {
      _setStatus(
        'Saved, but drawer kick failed: ${kickResult.message}',
        isError: true,
      );
    }
  }

  Future<void> _submitMovement(String type) async {
    final session = widget.session;
    if (session == null || _isBusy) return;
    final amount = double.tryParse(_amountController.text.trim()) ?? 0.0;
    if (amount <= 0) {
      _setStatus('Enter an amount greater than 0.', isError: true);
      return;
    }
    final reason = _reasonController.text.trim();
    if (reason.isEmpty) {
      _setStatus('Please enter a short reason for the audit log.',
          isError: true);
      return;
    }

    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });

    final sig = '$type|${amount.toStringAsFixed(2)}|$reason|$_paidOutCategory';
    if (_pendingMovementOpId == null || _pendingMovementSignature != sig) {
      _pendingMovementOpId =
          '${type}_${session.id}_${DateTime.now().microsecondsSinceEpoch}';
      _pendingMovementSignature = sig;
    }
    final opId = _pendingMovementOpId!;

    try {
      if (type == 'cash_drop') {
        await widget.registerService.recordCashDrop(
          branchId: widget.branchId,
          sessionId: session.id,
          amount: amount,
          reason: reason,
          performedBy: widget.actorName,
          operationId: opId,
        );
      } else if (type == 'paid_out') {
        await widget.registerService.recordPaidOut(
          branchId: widget.branchId,
          sessionId: session.id,
          amount: amount,
          reason: reason,
          category: _paidOutCategory,
          performedBy: widget.actorName,
          operationId: opId,
        );
      } else {
        await widget.registerService.recordPaidIn(
          branchId: widget.branchId,
          sessionId: session.id,
          amount: amount,
          reason: reason,
          performedBy: widget.actorName,
          operationId: opId,
        );
      }

      if (PrinterConfigService.instance.autoKickDrawerOnRegister) {
        unawaited(_kickDrawer(type, reason, amount: amount));
      }

      _amountController.clear();
      _reasonController.clear();
      _pendingMovementOpId = null;
      _pendingMovementSignature = null;
      _xMetrics = null; // Invalidate cached X-report
      final label = type == 'cash_drop'
          ? 'Cash drop'
          : (type == 'paid_out' ? 'Paid out' : 'Paid in');
      _setStatus('$label of ${CurrencyFormatter.format(amount)} recorded.');
    } catch (e) {
      _setStatus(PosRegisterService.displayError(e), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _printXReport() async {
    final session = widget.session;
    if (session == null || _isBusy) return;
    if (_xMetrics == null) {
      await _loadXReport();
    }
    final m = _xMetrics;
    if (m == null || !mounted) return;
    final expectedCash = session.openingBalance +
        m.totalCashSales +
        m.totalPaidIns -
        m.totalCashDrops -
        m.totalPaidOuts -
        m.effectiveCashRefunds;

    setState(() => _isBusy = true);
    try {
      await ZReportService.printZReport(
        context: context,
        session: session,
        metrics: m,
        closingBalance: expectedCash,
        expectedCashBalance: expectedCash,
        variance: 0.0,
        closedBy: widget.actorName,
        isXReport: true,
        branchName: widget.branchName,
        cashMovements: m.cashMovements,
      );
      _setStatus('X-Report sent to printer.');
    } catch (_) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to print X-Report. Check printer settings.'),
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _reprintZReport(PosRegisterSession session) async {
    if (_isBusy) return;
    setState(() => _isBusy = true);
    try {
      final branchId = session.branchIds.isNotEmpty
          ? session.branchIds.first
          : widget.branchId;
      final rawMovements =
          await widget.registerService.getSessionMovements(branchId, session.id);
      // Exclude any stray movements written after closedAt so reprinted
      // Z-Reports stay consistent with frozen register totals.
      final closedAt = session.closedAt;
      final movements = closedAt == null
          ? rawMovements
          : rawMovements
              .where((mv) => !mv.timestamp.isAfter(closedAt))
              .toList(growable: false);
      if (!mounted) return;
      final expected = session.expectedBalance ?? session.calculatedExpectedCash;
      final closing = session.closingBalance ?? expected;
      await ZReportService.printZReport(
        context: context,
        session: session,
        metrics: session.toMetrics(),
        closingBalance: closing,
        expectedCashBalance: expected,
        variance: closing - expected,
        closedBy: session.closedBy ?? widget.actorName,
        zReportNumber: session.zReportNumber,
        branchName: widget.branchName,
        openingPackNo: session.openingPackNo,
        closingPackNo: session.closingPackNo,
        openingDenominations: session.openingDenominations,
        closingDenominations: session.closingDenominations,
        managerPinApprovedBy: session.modApprovedBy ?? session.overriddenBy,
        notes: session.notes,
        cashMovements: movements,
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to reprint Z-Report: ${PosRegisterService.displayError(e)}'),
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final hasSession = widget.session != null;
    final tabs = hasSession
        ? [
            const Tab(text: 'Open Drawer'),
            const Tab(text: 'Cash Drop'),
            const Tab(text: 'Paid Out'),
            const Tab(text: 'Paid In'),
            if (widget.canViewXReport) const Tab(text: 'X-Report'),
            const Tab(text: 'History'),
          ]
        : const [
            Tab(text: 'Open Drawer'),
            Tab(text: 'History'),
          ];

    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.border),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 760,
          maxHeight: (MediaQuery.sizeOf(context).height - 40).clamp(440.0, 680.0),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: TouchDialogKeyboardHost(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 18, 14, 10),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(Icons.point_of_sale_rounded,
                            color: colors.primary, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Cash Drawer & Register Hub',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                                color: colors.textPrimary,
                              ),
                            ),
                            Text(
                              hasSession
                                  ? '${widget.branchName} • Active Shift'
                                  : '${widget.branchName} • Register Closed',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed:
                            _isBusy ? null : () => Navigator.pop(context),
                        icon: Icon(Icons.close, color: colors.textMuted),
                      ),
                    ],
                  ),
                ),
                TabBar(
                  controller: _tabController,
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  labelColor: colors.primary,
                  unselectedLabelColor: colors.textSecondary,
                  indicatorColor: colors.primary,
                  labelStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                  tabs: tabs,
                ),
                Divider(height: 1, color: colors.border),
                if (_statusMessage != null)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: (_statusIsError ? colors.danger : colors.success)
                          .withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: (_statusIsError ? colors.danger : colors.success)
                            .withValues(alpha: 0.30),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _statusIsError
                              ? Icons.error_outline
                              : Icons.check_circle_outline,
                          size: 16,
                          color:
                              _statusIsError ? colors.danger : colors.success,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _statusMessage!,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: _statusIsError
                                  ? colors.danger
                                  : colors.success,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: hasSession
                        ? [
                            _buildNoSaleTab(colors),
                            _buildMovementTab(
                              colors,
                              type: 'cash_drop',
                              title: 'Safe Drop (Cash Drop)',
                              subtitle:
                                  'Move excess cash from the till to the back-office safe.',
                              buttonLabel: 'Record Cash Drop',
                              buttonColor: colors.warning,
                            ),
                            _buildMovementTab(
                              colors,
                              type: 'paid_out',
                              title: 'Paid Out (Petty Cash)',
                              subtitle:
                                  'Record cash paid out of the till for urgent store expenses.',
                              buttonLabel: 'Record Paid Out',
                              buttonColor: colors.danger,
                            ),
                            _buildMovementTab(
                              colors,
                              type: 'paid_in',
                              title: 'Paid In (Float Top-Up)',
                              subtitle:
                                  'Record extra change or float added into the till mid-shift.',
                              buttonLabel: 'Record Paid In',
                              buttonColor: colors.success,
                            ),
                            if (widget.canViewXReport) _buildXReportTab(colors),
                            _buildHistoryTab(colors),
                          ]
                        : [
                            _buildNoSaleTab(colors),
                            _buildHistoryTab(colors),
                          ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNoSaleTab(AppThemeColors colors) {
    final reasons = [
      'Making Change',
      'Till Inspection / Audit',
      'Safe Drop Prep',
      'Other',
    ];
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Manually kick open the cash drawer without a sale. Logged for loss-prevention audits.',
              style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              value: _noSaleReason,
              dropdownColor: colors.surfaceRaised,
              style: TextStyle(color: colors.textPrimary, fontSize: 14),
              decoration: AppFormStyles.inputDecoration(
                ctx,
                label: 'Reason',
              ),
              items: reasons
                  .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _noSaleReason = v);
              },
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _reasonController,
              maxLines: 2,
              style: TextStyle(color: colors.textPrimary),
              onTap: () => TouchKeyboardScope.openFor(
                ctx,
                _reasonController,
                label: 'Audit Notes',
              ),
              decoration: AppFormStyles.inputDecoration(
                ctx,
                label: 'Notes (optional)',
              ).copyWith(
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _reasonController,
                  label: 'Audit Notes',
                ),
              ),
            ),
            const SizedBox(height: 18),
            ElevatedButton.icon(
              onPressed: _isBusy
                  ? null
                  : () async {
                      setState(() => _isBusy = true);
                      final note = _reasonController.text.trim();
                      final finalReason =
                          note.isNotEmpty ? '$_noSaleReason - $note' : _noSaleReason;
                      try {
                        await _kickDrawer('manual_no_sale', finalReason);
                        _reasonController.clear();
                        _setStatus('Cash drawer opened and logged.');
                      } catch (e) {
                        _setStatus('Failed: $e', isError: true);
                      } finally {
                        if (mounted) setState(() => _isBusy = false);
                      }
                    },
              style: AppFormStyles.primaryButton(ctx),
              icon: const Icon(Icons.lock_open_rounded, size: 18),
              label: const Text('Open Drawer Now'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMovementTab(
    AppThemeColors colors, {
    required String type,
    required String title,
    required String subtitle,
    required String buttonLabel,
    required Color buttonColor,
  }) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Builder(
        builder: (ctx) => LayoutBuilder(
          builder: (_, constraints) {
            final formCol = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _amountController,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
                  ],
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                  decoration: AppFormStyles.inputDecoration(
                    ctx,
                    label: 'Amount',
                    prefixText: AppConstants.currencySymbol,
                  ),
                ),
                if (type == 'paid_out') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: _paidOutCategory,
                    dropdownColor: colors.surfaceRaised,
                    style: TextStyle(color: colors.textPrimary, fontSize: 14),
                    decoration: AppFormStyles.inputDecoration(
                      ctx,
                      label: 'Category',
                    ),
                    items: const [
                      DropdownMenuItem(
                          value: 'supplies', child: Text('Supplies / Groceries')),
                      DropdownMenuItem(
                          value: 'petty_cash', child: Text('Petty Cash')),
                      DropdownMenuItem(
                          value: 'tip_out', child: Text('Tip Out')),
                      DropdownMenuItem(
                          value: 'delivery_fuel', child: Text('Driver Fuel / Rider')),
                      DropdownMenuItem(value: 'other', child: Text('Other')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _paidOutCategory = v);
                    },
                  ),
                ],
                const SizedBox(height: 12),
                TextFormField(
                  controller: _reasonController,
                  maxLines: 2,
                  style: TextStyle(color: colors.textPrimary),
                  onTap: () => TouchKeyboardScope.openFor(
                    ctx,
                    _reasonController,
                    label: type == 'cash_drop'
                        ? 'Pack No / Reason'
                        : 'Reason',
                  ),
                  decoration: AppFormStyles.inputDecoration(
                    ctx,
                    label: type == 'cash_drop'
                        ? 'Pack No / Safe Drop Reference *'
                        : 'Reason *',
                    hint: type == 'cash_drop'
                        ? 'e.g. Pack #104 - Midday drop'
                        : 'e.g. Ice bags / change float',
                  ).copyWith(
                    suffixIcon: TouchKeyboardSuffixButton(
                      textController: _reasonController,
                      label: 'Reason',
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: _isBusy ? null : () => _submitMovement(type),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: buttonColor,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: _isBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.save_rounded, size: 18),
                  label: Text(
                    buttonLabel,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            );

            final pad = PosTouchNumpad(
              controller: _amountController,
              allowDecimal: true,
              presets: const ['50', '100', '200', '500'],
              presetPrefix: '${AppConstants.currencySymbol.trim()} ',
              compact: true,
            );

            if (constraints.maxWidth >= 560) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 11, child: formCol),
                  const SizedBox(width: 16),
                  Expanded(flex: 9, child: pad),
                ],
              );
            }
            return Column(
              children: [formCol, const SizedBox(height: 14), pad],
            );
          },
        ),
      ),
    );
  }

  Widget _buildXReportTab(AppThemeColors colors) {
    final session = widget.session!;
    if (_isLoadingXReport) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_xReportError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_xReportError!, style: TextStyle(color: colors.danger)),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _loadXReport,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final m = _xMetrics;
    if (m == null) {
      return Center(
        child: ElevatedButton.icon(
          onPressed: _loadXReport,
          icon: const Icon(Icons.analytics_outlined),
          label: const Text('Load Live X-Report'),
        ),
      );
    }

    final expected = session.openingBalance +
        m.totalCashSales +
        m.totalPaidIns -
        m.totalCashDrops -
        m.totalPaidOuts -
        m.effectiveCashRefunds;

    Widget line(String label, String val, {bool bold = false, Color? color}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
                  color: color ?? colors.textSecondary,
                ),
              ),
              Text(
                val,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                  color: color ?? colors.textPrimary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppFormInfoBanner(
            color: colors.info,
            message:
                'X-Report is a live mid-shift reading and does NOT close the register.',
          ),
          const SizedBox(height: 14),
          line('Completed Orders', '${m.totalOrders}', bold: true),
          if (m.metricsTruncated)
            AppFormInfoBanner(
              color: colors.danger,
              message:
                  'Warning: >5000 orders in shift — X-Report totals may be truncated.',
            ),
          if (m.metricsIncomplete)
            AppFormInfoBanner(
              color: colors.warning,
              message:
                  'Warning: Cross-shift payment lookup failed — refresh before closing.',
            ),
          line('Gross Sales (Items, Ex-Tax)', CurrencyFormatter.format(m.grossSales)),
          if (m.totalDiscounts > 0)
            line('Discounts', '-${CurrencyFormatter.format(m.totalDiscounts)}',
                color: colors.danger),
          line('Net Sales (Ex-Tax)', CurrencyFormatter.format(m.netSales), bold: true),
          if (m.totalTax > 0)
            line('Tax / VAT', CurrencyFormatter.format(m.totalTax)),
          if (m.totalInclusiveTax > 0)
            line('  (Incl. VAT in items)',
                CurrencyFormatter.format(m.totalInclusiveTax),
                color: colors.textMuted),
          if (m.totalServiceCharge > 0)
            line('+ Service Charge',
                CurrencyFormatter.format(m.totalServiceCharge)),
          if (m.totalDeliveryFees > 0)
            line('+ Delivery Fees',
                CurrencyFormatter.format(m.totalDeliveryFees)),
          if (m.totalTips > 0)
            line('Tips (Separate)', CurrencyFormatter.format(m.totalTips),
                color: colors.textMuted),
          line('Cash Sales', CurrencyFormatter.format(m.totalCashSales)),
          line('Card Sales', CurrencyFormatter.format(m.totalCardSales)),
          if (m.totalOnlineSales > 0)
            line('Online / Web', CurrencyFormatter.format(m.totalOnlineSales)),
          if (m.totalWalletSales > 0)
            line('Wallet / Points', CurrencyFormatter.format(m.totalWalletSales)),
          if (m.totalPartialDeposits > 0 || m.partialOrderCount > 0)
            line('Open Partial Deposits (${m.partialOrderCount})',
                CurrencyFormatter.format(m.totalPartialDeposits),
                color: colors.warning),
          if (m.totalNonCashRefunds > 0)
            line('Non-Cash Refunds',
                '-${CurrencyFormatter.format(m.totalNonCashRefunds)}',
                color: colors.danger),
          if (m.totalAggregatorSales > 0)
            line(
              'Aggregators (Not in Till)',
              CurrencyFormatter.format(m.totalAggregatorSales),
              color: colors.textMuted,
            ),
          Divider(height: 20, color: colors.border),
          line('Opening Float', CurrencyFormatter.format(session.openingBalance)),
          if (m.totalPaidIns > 0)
            line('+ Paid Ins', CurrencyFormatter.format(m.totalPaidIns)),
          if (m.totalCashDrops > 0)
            line('- Cash Drops', CurrencyFormatter.format(m.totalCashDrops),
                color: colors.danger),
          if (m.totalPaidOuts > 0)
            line('- Paid Outs', CurrencyFormatter.format(m.totalPaidOuts),
                color: colors.danger),
          if (m.effectiveCashRefunds > 0)
            line('- Cash Refunds',
                CurrencyFormatter.format(m.effectiveCashRefunds),
                color: colors.danger),
          Divider(height: 20, color: colors.border),
          line('Expected Cash in Till', CurrencyFormatter.format(expected),
              bold: true, color: colors.success),
          const SizedBox(height: 18),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _isLoadingXReport ? null : _loadXReport,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Refresh'),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _isBusy ? null : _printXReport,
                  style: AppFormStyles.primaryButton(context),
                  icon: const Icon(Icons.print, size: 18),
                  label: const Text('Print X-Report'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryTab(AppThemeColors colors) {
    if (_isLoadingHistory) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_historyError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_historyError!, style: TextStyle(color: colors.danger)),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _loadHistory,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    if (_history.isEmpty) {
      return Center(
        child: Text(
          'No closed shifts in the last 30 days.',
          style: TextStyle(color: colors.textMuted, fontSize: 13),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: _history.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final s = _history[i];
        final variance = s.variance;
        final isShort = variance < -0.05;
        final isOver = variance > 0.05;
        final vColor =
            isShort ? colors.danger : (isOver ? colors.warning : colors.success);
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceRaised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          s.zReportNumber ?? DateFormat('dd MMM yyyy').format(s.openedAt),
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: vColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            variance.abs() <= 0.05
                                ? 'BALANCED'
                                : '${isShort ? "SHORT" : "OVER"} ${CurrencyFormatter.format(variance.abs())}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: vColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${DateFormat('dd/MM HH:mm').format(s.openedAt)}'
                      ' → ${s.closedAt != null ? DateFormat('HH:mm').format(s.closedAt!) : "—"}'
                      ' • Cashier: ${s.closedBy ?? s.openedBy}'
                      '${(s.modApprovedBy ?? '').isNotEmpty ? " • MOD: ${s.modApprovedBy}" : ""}',
                      style: TextStyle(fontSize: 11.5, color: colors.textSecondary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Sales: ${CurrencyFormatter.format(s.totalSales)}'
                      ' • Expected: ${CurrencyFormatter.format(s.expectedBalance ?? s.calculatedExpectedCash)}'
                      ' • Counted: ${CurrencyFormatter.format(s.closingBalance ?? 0)}',
                      style: TextStyle(fontSize: 11.5, color: colors.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : () => _reprintZReport(s),
                icon: const Icon(Icons.print, size: 16),
                label: const Text('Z-Report'),
              ),
            ],
          ),
        );
      },
    );
  }
}
