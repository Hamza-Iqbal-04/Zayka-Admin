import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../Widgets/LargeScreenErrorState.dart';
import '../../../main.dart';
import '../../../services/staff/payroll_service.dart';
import '../../../services/staff/payroll_action_guard.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../services/staff/payroll_pdf_service.dart';
import '../../../theme/app_theme_tokens.dart';
import '../widgets/payroll_chips.dart';

class PayrollHistoryTab extends StatefulWidget {
  const PayrollHistoryTab({super.key});

  @override
  State<PayrollHistoryTab> createState() => _PayrollHistoryTabState();
}

class _PayrollHistoryTabState extends State<PayrollHistoryTab>
    with AutomaticKeepAliveClientMixin {
  final _numberFormat = NumberFormat('#,##0.00');
  // EC-15: cache stream to avoid creating a new Firestore listener on every build
  PayrollService? _payrollService;
  Stream<QuerySnapshot>? _runsStream;
  List<String>? _lastBranchIds;
  final Map<String, bool> _isDeletingAdj = {};
  String _searchQuery = '';
  String? _selectedRunId;

  String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    final meaningful = parts.where((p) => !RegExp(r'^(dr|mr|ms|mrs|engr|prof)\.?$', caseSensitive: false).hasMatch(p)).toList();
    final source = meaningful.isNotEmpty ? meaningful : parts;
    final inits = source.take(2).map((p) => p[0].toUpperCase()).join();
    return inits.isEmpty ? '?' : inits;
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _payrollService = PayrollService();
  }

  void _updateStreamIfNeeded(List<String> branchIds) {
    if (_lastBranchIds == null ||
        _lastBranchIds!.length != branchIds.length ||
        !_lastBranchIds!.every(branchIds.contains)) {
      _runsStream = _payrollService!.getPayrollRunsStream(branchIds: branchIds);
      _lastBranchIds = List.from(branchIds);
    }
  }

  Future<void> _showAddAdjustmentDialog(
      PayrollRun run, PayrollSummary staff, String cur, double net) async {
    final result = await showDialog<PayrollAdjustmentResult>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _PayrollAdjustmentDialog(
        run: run,
        staff: staff,
        currency: cur,
        currentNetPay: net,
        payrollService: _payrollService ?? PayrollService(),
      ),
    );
    if (!mounted || result == null) return;
    final colors = context.appColors;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: result.mode == PayrollAdjustmentMode.paidRecoveryReview
            ? colors.warning
            : colors.success,
      ),
    );
  }

  String _friendlyPayrollError(Object error) {
    return PayrollActionGuard.friendlyError(error);
  }

  Widget _buildHistoryStaffTile({
    required PayrollRun run,
    required PayrollSummary staff,
    required List<Map<String, dynamic>> adjustments,
    required List<Map<String, dynamic>> corrections,
    required double net,
    required String cur,
    required PayrollConfigService config,
    required String branchLabel,
    required String? branchId,
    required AppThemeColors colors,
  }) {
    final avatar = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Center(
        child: Text(
          _initials(staff.staffName),
          style: TextStyle(
            color: colors.primary,
            fontWeight: FontWeight.w900,
          ),
        ),
      ),
    );

    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          staff.staffName,
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          'Role: ${staff.staffRole.isEmpty ? 'Staff' : staff.staffRole}',
          style: TextStyle(fontSize: 12, color: colors.textMuted),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            PayrollInfoChip('Base', staff.grossBasePay, staff.currency),
            if (staff.housingAllowance > 0)
              PayrollInfoChip('Housing', staff.housingAllowance, staff.currency),
            if (staff.transportAllowance > 0)
              PayrollInfoChip('Transport', staff.transportAllowance, staff.currency),
            if (staff.overtimePay > 0)
              PayrollInfoChip('OT', staff.overtimePay, staff.currency),
            if (staff.totalDeductions > 0)
              PayrollInfoChip('Deds', -staff.totalDeductions, staff.currency,
                  isNegative: true),
          ],
        ),
        if (adjustments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              children: adjustments.map((a) {
                final isBonus = a['type'] == 'bonus';
                final key = a['id']?.toString().isNotEmpty == true
                    ? a['id'].toString()
                    : (a['operationId']?.toString().isNotEmpty == true
                        ? a['operationId'].toString()
                        : '${run.id}_${staff.staffId}_${a['label']}_${a['amount']}');
                final isDeleting = _isDeletingAdj[key] == true;
                return Chip(
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text(
                      '${a['label']}: ${isBonus ? '+' : '-'}$cur ${_numberFormat.format(a['amount'])}',
                      style: TextStyle(
                        fontSize: 10,
                        color: isBonus ? colors.success : colors.danger,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  backgroundColor: isBonus
                      ? colors.success.withValues(alpha: 0.10)
                      : colors.danger.withValues(alpha: 0.10),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  deleteIcon: isDeleting
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                  onDeleted: isDeleting
                      ? null
                      : () async {
                          setState(() => _isDeletingAdj[key] = true);
                          final messenger = ScaffoldMessenger.of(context);
                          final currentUser = context.read<UserScopeService>().userEmail;
                          try {
                            await (_payrollService ?? PayrollService()).removeAdjustment(
                              runId: run.id,
                              staffId: staff.staffId,
                              adjustment: a,
                              removedBy: currentUser,
                            );
                          } catch (e) {
                            debugPrint('Payroll adjustment removal failed: $e');
                            if (mounted) {
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(_friendlyPayrollError(e)),
                                  backgroundColor: colors.danger,
                                ),
                              );
                            }
                          } finally {
                            if (mounted) {
                              setState(() => _isDeletingAdj.remove(key));
                            }
                          }
                        },
                );
              }).toList(),
            ),
          ),
        if (corrections.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              children: corrections.map((correction) {
                final mode = correction['mode']?.toString() ?? '';
                final isPayable = mode == 'paid_correction_payable';
                final isBonus = correction['type'] == 'bonus';
                final amount = (correction['amount'] as num?)?.toDouble() ?? 0;
                final label = correction['label']?.toString() ?? 'Correction';
                final accent = isPayable ? colors.warning : colors.danger;
                final status =
                    isPayable ? 'Correction payable' : 'Recovery review';
                return Tooltip(
                  message: isPayable
                      ? 'A separate payroll correction payable was created. The original paid payroll was not changed.'
                      : 'A manager review record was created. No negative expense was posted.',
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 280),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: accent.withValues(alpha: 0.22)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isPayable
                              ? Icons.receipt_long_rounded
                              : Icons.manage_search_rounded,
                          size: 13,
                          color: accent,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '$status: ${isBonus ? '+' : '-'}$cur ${_numberFormat.format(amount)} - $label',
                            style: TextStyle(
                              fontSize: 10,
                              color: accent,
                              fontWeight: FontWeight.w800,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
      ],
    );

    final actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.primary.withValues(alpha: 0.20)),
          ),
          child: Text(
            '$cur ${_numberFormat.format(net)}',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),
        ),
        IconButton.filledTonal(
          icon: const Icon(Icons.picture_as_pdf_rounded),
          tooltip: 'Download Individual Payslip',
          onPressed: () => PayrollPdfService.printPayslip(
            summary: staff,
            config: config,
            adjustments: adjustments,
            runId: run.id,
            branchLabel: branchLabel,
            branchId: branchId ??
                (staff.branchIds.isNotEmpty ? staff.branchIds.first : null),
          ),
        ),
        PopupMenuButton<String>(
          tooltip: 'More Options',
          icon: const Icon(Icons.more_horiz_rounded),
          onSelected: (val) {
            if (val == 'adj') {
              _showAddAdjustmentDialog(run, staff, cur, net);
            }
          },
          itemBuilder: (context) => const [
            PopupMenuItem(
              value: 'adj',
              child: Row(
                children: [
                  Icon(Icons.edit, color: Colors.blue, size: 20),
                  SizedBox(width: 8),
                  Text('Add Adjustment'),
                ],
              ),
            ),
          ],
        ),
      ],
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 720;
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    avatar,
                    const SizedBox(width: 12),
                    Expanded(child: details),
                  ],
                ),
                const SizedBox(height: 12),
                actions,
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              avatar,
              const SizedBox(width: 12),
              Expanded(child: details),
              const SizedBox(width: 12),
              actions,
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(
      context.watch<UserScopeService>().branchIds,
    );
    final config = context.watch<PayrollConfigService>();
    final branchId = branchFilter.selectedBranchId;
    final branchLabel = branchId == null
        ? 'All Branches'
        : branchFilter.getBranchName(branchId);
    final cur = config.getConfigForBranch(branchId).currency;
    final colors = context.appColors;
    // EC-15: update stream only when branchIds actually change
    _updateStreamIfNeeded(branchIds);

    return StreamBuilder<QuerySnapshot>(
      stream: _runsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          debugPrint('🔥 Firestore Index Error (History): ${snapshot.error}');
          return LargeScreenErrorState(
            title: 'Payroll history could not load',
            message:
                'Refresh this tab. If payroll history still does not load, contact an admin.',
            source: 'PayrollHistoryTab.runsStream',
            error: snapshot.error,
            compact: true,
          );
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 500),
              curve: Curves.easeOutCubic,
              builder: (context, val, child) {
                return Opacity(
                  opacity: val,
                  child: Transform.scale(
                    scale: 0.85 + (0.15 * val),
                    child: child,
                  ),
                );
              },
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.history_rounded,
                      size: 80, color: colors.textMuted.withValues(alpha: 0.35)),
                  const SizedBox(height: 16),
                  Text('No payroll history found.',
                      style: TextStyle(fontSize: 18, color: colors.textMuted)),
                ],
              ),
            ),
          );
        }

        final parsedRuns = snapshot.data!.docs
            .map((d) => PayrollRun.tryFromFirestore(d))
            .toList();
        final malformedCount = parsedRuns.where((run) => run == null).length;
        final runs = parsedRuns.whereType<PayrollRun>().toList();

        if (runs.isEmpty) {
          return LargeScreenErrorState(
            title: 'Payroll history is unavailable',
            message:
                'Payroll history contains records that could not be read safely. Please contact an admin.',
            source: 'PayrollHistoryTab.parseRuns',
            compact: true,
          );
        }
        final query = _searchQuery.trim().toLowerCase();
        final filteredRuns = runs.where((run) {
          if (query.isEmpty) return true;
          final period = run.startDate != null && run.endDate != null
              ? '${DateFormat('MMMM yyyy dd').format(run.startDate!)} ${DateFormat('MMMM yyyy dd').format(run.endDate!)}'
              : DateFormat('MMMM yyyy').format(DateTime(run.year, run.month));
          final runBy = run.runBy.toLowerCase();
          final hasStaffMatch = run.summaries.any((s) =>
              s.staffName.toLowerCase().contains(query) ||
              s.staffRole.toLowerCase().contains(query));
          return period.toLowerCase().contains(query) ||
              runBy.contains(query) ||
              hasStaffMatch;
        }).toList();

        final searchBar = Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: TextField(
            onChanged: (val) => setState(() => _searchQuery = val),
            decoration: InputDecoration(
              hintText: 'Search history by period, staff name, or run by...',
              prefixIcon: Icon(Icons.search_rounded, color: colors.primary),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () => setState(() => _searchQuery = ''),
                    )
                  : null,
              filled: true,
              fillColor: colors.surface,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide(color: colors.border),
              ),
            ),
          ),
        );

        final isMasterDetail = MediaQuery.sizeOf(context).width >= 1200;

        if (isMasterDetail) {
          return _buildMasterDetailLayout(
            filteredRuns: filteredRuns,
            malformedCount: malformedCount,
            searchBar: searchBar,
            branchId: branchId,
            branchLabel: branchLabel,
            cur: cur,
            config: config,
            colors: colors,
          );
        }

        return _buildExpandableList(
          filteredRuns: filteredRuns,
          malformedCount: malformedCount,
          searchBar: searchBar,
          branchId: branchId,
          branchLabel: branchLabel,
          cur: cur,
          config: config,
          colors: colors,
        );
      },
    );
  }

  Widget _buildMasterDetailLayout({
    required List<PayrollRun> filteredRuns,
    required int malformedCount,
    required Widget searchBar,
    required String? branchId,
    required String branchLabel,
    required String cur,
    required PayrollConfigService config,
    required AppThemeColors colors,
  }) {
    final selectedRun = filteredRuns.any((r) => r.id == _selectedRunId)
        ? filteredRuns.firstWhere((r) => r.id == _selectedRunId)
        : (filteredRuns.isNotEmpty ? filteredRuns.first : null);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 410,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 12, 0),
                child: searchBar,
              ),
              if (malformedCount > 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 12, 12),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.warning.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: colors.warning.withValues(alpha: 0.24),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: colors.warning, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$malformedCount record(s) could not be read safely.',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: filteredRuns.isEmpty
                    ? Center(
                        child: Text(
                          'No matching payroll records.',
                          style: TextStyle(color: colors.textMuted),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(24, 4, 12, 24),
                        itemCount: filteredRuns.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 12),
                        itemBuilder: (context, index) {
                          final run = filteredRuns[index];
                          final isSelected = run.id == selectedRun?.id;
                          return _buildMasterRunCard(
                            run: run,
                            isSelected: isSelected,
                            branchId: branchId,
                            cur: cur,
                            colors: colors,
                            onTap: () => setState(() => _selectedRunId = run.id),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
        Container(width: 1, color: colors.border),
        Expanded(
          child: selectedRun != null
              ? _buildDetailPanel(
                  run: selectedRun,
                  branchId: branchId,
                  branchLabel: branchLabel,
                  cur: cur,
                  config: config,
                  colors: colors,
                )
              : Center(
                  child: Text(
                    'Select a payroll run to inspect details',
                    style: TextStyle(color: colors.textMuted, fontSize: 16),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildMasterRunCard({
    required PayrollRun run,
    required bool isSelected,
    required String? branchId,
    required String cur,
    required AppThemeColors colors,
    required VoidCallback onTap,
  }) {
    final String periodStr;
    if (run.startDate != null && run.endDate != null) {
      periodStr =
          '${DateFormat('dd MMM yyyy').format(run.startDate!)} - ${DateFormat('dd MMM yyyy').format(run.endDate!)}';
    } else {
      periodStr = DateFormat('MMMM yyyy').format(DateTime(run.year, run.month));
    }

    final visibleStaff = run.summaries.where((s) {
      if (branchId == null) return true;
      return s.branchIds.contains(branchId);
    }).toList();

    double visibleNetPay = 0;
    for (final s in visibleStaff) {
      final adjs = run.adjustmentsForStaff(s.staffId);
      double adjTotal = 0;
      for (final a in adjs) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0;
        adjTotal += (a['type'] == 'bonus') ? amt : -amt;
      }
      visibleNetPay +=
          (s.netPay + adjTotal).clamp(0.0, double.infinity).toDouble();
    }

    final normStatus = run.status.toLowerCase().trim();
    final isCancelled = normStatus == 'cancelled' || normStatus == 'voided';
    final isReview = normStatus == 'manager_review_required';
    final statusLabel = isCancelled
        ? (normStatus == 'voided' ? 'Voided' : 'Cancelled')
        : isReview
            ? 'Manager Review'
            : 'Approved';
    final statusColor = isCancelled
        ? colors.danger
        : isReview
            ? colors.warning
            : colors.success;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: isSelected
                ? colors.primary.withValues(alpha: 0.08)
                : colors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isSelected ? colors.primary : colors.border,
              width: isSelected ? 2 : 1,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: colors.primary.withValues(alpha: 0.12),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    )
                  ]
                : colors.panelShadow(blur: 10, y: 4),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      periodStr,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 15,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${visibleStaff.length} staff',
                    style: TextStyle(
                      color: colors.textMuted,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '$cur ${_numberFormat.format(visibleNetPay)}',
                    style: TextStyle(
                      color: colors.primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.person_outline_rounded,
                      size: 13, color: colors.textMuted),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'By ${run.runBy} • ${DateFormat('MMM dd, yyyy').format(run.runAt)}',
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 11,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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

  Widget _buildDetailPanel({
    required PayrollRun run,
    required String? branchId,
    required String branchLabel,
    required String cur,
    required PayrollConfigService config,
    required AppThemeColors colors,
  }) {
    final String periodStr;
    if (run.startDate != null && run.endDate != null) {
      periodStr =
          '${DateFormat('dd MMM yyyy').format(run.startDate!)} - ${DateFormat('dd MMM yyyy').format(run.endDate!)}';
    } else {
      periodStr = DateFormat('MMMM yyyy').format(DateTime(run.year, run.month));
    }

    final visibleStaff = run.summaries.where((s) {
      if (branchId == null) return true;
      return s.branchIds.contains(branchId);
    }).toList();

    double visibleNetPay = 0;
    double visibleGrossPay = 0;
    double visibleDeductions = 0;
    for (final s in visibleStaff) {
      final adjs = run.adjustmentsForStaff(s.staffId);
      double adjTotal = 0;
      for (final a in adjs) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0;
        adjTotal += (a['type'] == 'bonus') ? amt : -amt;
      }
      visibleGrossPay += s.totalGrossEarnings;
      visibleDeductions += s.totalDeductions;
      visibleNetPay +=
          (s.netPay + adjTotal).clamp(0.0, double.infinity).toDouble();
    }

    final normStatus = run.status.toLowerCase().trim();
    final isCancelled = normStatus == 'cancelled' || normStatus == 'voided';
    final isReview = normStatus == 'manager_review_required';
    final statusLabel = isCancelled
        ? (normStatus == 'voided' ? 'Voided' : 'Cancelled')
        : isReview
            ? 'Manager Review'
            : 'Approved';
    final statusColor = isCancelled
        ? colors.danger
        : isReview
            ? colors.warning
            : colors.success;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 18, 24, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: colors.border),
              boxShadow: colors.panelShadow(blur: 16, y: 6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Icon(Icons.receipt_long_rounded,
                          color: colors.primary, size: 28),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            periodStr,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w900,
                              fontSize: 20,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Processed on ${DateFormat('MMMM dd, yyyy HH:mm').format(run.runAt)} by ${run.runBy}',
                            style: TextStyle(
                              color: colors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (run.summaries.isNotEmpty)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.primary,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                        ),
                        icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                        label: const Text('Export PDF',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        onPressed: () => PayrollPdfService.printPayrollRun(
                          run: run,
                          config: config,
                          branchLabel: branchLabel,
                          branchId: branchId,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    PayrollHistoryPill(
                      icon: isCancelled
                          ? Icons.cancel_outlined
                          : isReview
                              ? Icons.manage_search_rounded
                              : Icons.lock_rounded,
                      label: statusLabel,
                      color: statusColor,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.groups_rounded,
                      label: '${visibleStaff.length} staff',
                      color: colors.info,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.account_balance_wallet_rounded,
                      label:
                          'Gross $cur ${_numberFormat.format(visibleGrossPay)}',
                      color: colors.info,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.remove_circle_outline_rounded,
                      label:
                          'Deductions $cur ${_numberFormat.format(visibleDeductions)}',
                      color: visibleDeductions > 0
                          ? colors.warning
                          : colors.success,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.payments_rounded,
                      label:
                          'Net $cur ${_numberFormat.format(visibleNetPay)}',
                      color: colors.primary,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Staff Breakdown (${visibleStaff.length})',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w900,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          if (visibleStaff.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(32.0),
                child: Text(
                    'No staff records found for this branch in this run.',
                    style: TextStyle(color: colors.textMuted)),
              ),
            )
          else
            ...visibleStaff.map((staff) {
              final adjs = run.adjustmentsForStaff(staff.staffId);
              final corrections = run.correctionsForStaff(staff.staffId);
              double adjTotal = 0;
              for (final a in adjs) {
                final amt = (a['amount'] as num?)?.toDouble() ?? 0;
                adjTotal += (a['type'] == 'bonus') ? amt : -amt;
              }
              final net = (staff.netPay + adjTotal)
                  .clamp(0.0, double.infinity)
                  .toDouble();

              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _buildHistoryStaffTile(
                  run: run,
                  staff: staff,
                  adjustments: adjs,
                  corrections: corrections,
                  net: net,
                  cur: cur,
                  config: config,
                  branchLabel: branchLabel,
                  branchId: branchId,
                  colors: colors,
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildExpandableList({
    required List<PayrollRun> filteredRuns,
    required int malformedCount,
    required Widget searchBar,
    required String? branchId,
    required String branchLabel,
    required String cur,
    required PayrollConfigService config,
    required AppThemeColors colors,
  }) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 32),
      itemCount: filteredRuns.length + 1 + (malformedCount > 0 ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == 0) {
          return searchBar;
        }
        final adjustedIndex = index - 1;
        if (malformedCount > 0 && adjustedIndex == 0) {
          return Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.warning.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: colors.warning.withValues(alpha: 0.24),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: colors.warning),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '$malformedCount payroll record${malformedCount == 1 ? '' : 's'} could not be shown safely.',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        final runIndex = adjustedIndex - (malformedCount > 0 ? 1 : 0);
        if (runIndex < 0 || runIndex >= filteredRuns.length) {
          return const SizedBox.shrink();
        }
        final run = filteredRuns[runIndex];
        final String periodStr;
        if (run.startDate != null && run.endDate != null) {
          periodStr =
              '${DateFormat('dd MMM yyyy').format(run.startDate!)} - ${DateFormat('dd MMM yyyy').format(run.endDate!)}';
        } else {
          periodStr =
              DateFormat('MMMM yyyy').format(DateTime(run.year, run.month));
        }

        final visibleStaff = run.summaries.where((s) {
          if (branchId == null) return true;
          return s.branchIds.contains(branchId);
        }).toList();

        if (visibleStaff.isEmpty) return const SizedBox.shrink();

        double visibleNetPay = 0;
        double visibleGrossPay = 0;
        double visibleDeductions = 0;
        for (final s in visibleStaff) {
          final adjs = run.adjustmentsForStaff(s.staffId);
          double adjTotal = 0;
          for (final a in adjs) {
            final amt = (a['amount'] as num?)?.toDouble() ?? 0;
            adjTotal += (a['type'] == 'bonus') ? amt : -amt;
          }
          visibleGrossPay += s.totalGrossEarnings;
          visibleDeductions += s.totalDeductions;
          visibleNetPay +=
              (s.netPay + adjTotal).clamp(0.0, double.infinity).toDouble();
        }
        final isCompact = MediaQuery.sizeOf(context).width < 760;
        final netLabel = branchId == null ? 'Total Net' : 'Branch Net';

        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: colors.border),
            boxShadow: colors.panelShadow(blur: 18, y: 8),
          ),
          child: Theme(
            data: Theme.of(context).copyWith(
              dividerColor: Colors.transparent,
              splashColor: colors.primary.withValues(alpha: 0.06),
              highlightColor: colors.primary.withValues(alpha: 0.04),
            ),
            child: ExpansionTile(
              key: PageStorageKey<String>('payroll_run_${run.id}'),
              tilePadding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              childrenPadding: EdgeInsets.zero,
              leading: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Icon(Icons.receipt_long_rounded, color: colors.primary),
              ),
              title: Text(
                periodStr,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w900,
                  fontSize: 17,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    () {
                      final normStatus = run.status.toLowerCase().trim();
                      final isCancelled =
                          normStatus == 'cancelled' || normStatus == 'voided';
                      final isReview = normStatus == 'manager_review_required';
                      final statusLabel = isCancelled
                          ? (normStatus == 'voided' ? 'Voided' : 'Cancelled')
                          : isReview
                              ? 'Manager Review'
                              : 'Approved';
                      final statusColor = isCancelled
                          ? colors.danger
                          : isReview
                              ? colors.warning
                              : colors.success;
                      final statusIcon = isCancelled
                          ? Icons.cancel_outlined
                          : isReview
                              ? Icons.manage_search_rounded
                              : Icons.lock_rounded;
                      return PayrollHistoryPill(
                        icon: statusIcon,
                        label: statusLabel,
                        color: statusColor,
                      );
                    }(),
                    PayrollHistoryPill(
                      icon: Icons.groups_rounded,
                      label: '${visibleStaff.length} staff',
                      color: colors.info,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.account_balance_wallet_rounded,
                      label:
                          'Gross $cur ${_numberFormat.format(visibleGrossPay)}',
                      color: colors.info,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.remove_circle_outline_rounded,
                      label:
                          'Deductions $cur ${_numberFormat.format(visibleDeductions)}',
                      color: visibleDeductions > 0
                          ? colors.warning
                          : colors.success,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.person_rounded,
                      label: 'By ${run.runBy}',
                      color: colors.primary,
                    ),
                    PayrollHistoryPill(
                      icon: Icons.schedule_rounded,
                      label: DateFormat('MMM dd, yyyy HH:mm').format(run.runAt),
                      color: colors.textMuted,
                    ),
                    if (isCompact)
                      PayrollHistoryPill(
                        icon: Icons.payments_rounded,
                        label:
                            '$netLabel $cur ${_numberFormat.format(visibleNetPay)}',
                        color: colors.primary,
                      ),
                  ],
                ),
              ),
              trailing: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!isCompact)
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                netLabel.toUpperCase(),
                                style: TextStyle(
                                  fontSize: 9,
                                  color: colors.textMuted,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              Text(
                                '$cur ${_numberFormat.format(visibleNetPay)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: colors.primary,
                                  fontSize: 13,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (!isCompact) const SizedBox(width: 10),
                    if (run.summaries.isNotEmpty)
                      IconButton.filledTonal(
                        icon: const Icon(Icons.picture_as_pdf_rounded),
                        tooltip: 'Download Run Report',
                        onPressed: () => PayrollPdfService.printPayrollRun(
                          run: run,
                          config: config,
                          branchLabel: branchLabel,
                          branchId: branchId,
                        ),
                      ),
                  ],
                ),
              ),
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    border: Border(top: BorderSide(color: colors.border)),
                    borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(22),
                    ),
                  ),
                  child: Column(
                    children: visibleStaff.map((staff) {
                      final adjs = run.adjustmentsForStaff(staff.staffId);
                      final corrections = run.correctionsForStaff(staff.staffId);
                      double adjTotal = 0;
                      for (final a in adjs) {
                        final amt = (a['amount'] as num?)?.toDouble() ?? 0;
                        adjTotal += (a['type'] == 'bonus') ? amt : -amt;
                      }
                      final net = (staff.netPay + adjTotal)
                          .clamp(0.0, double.infinity)
                          .toDouble();

                      return _buildHistoryStaffTile(
                        run: run,
                        staff: staff,
                        adjustments: adjs,
                        corrections: corrections,
                        net: net,
                        cur: cur,
                        config: config,
                        branchLabel: branchLabel,
                        branchId: branchId,
                        colors: colors,
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _PayrollAdjustmentDialog extends StatefulWidget {
  const _PayrollAdjustmentDialog({
    required this.run,
    required this.staff,
    required this.currency,
    required this.currentNetPay,
    required this.payrollService,
  });

  final PayrollRun run;
  final PayrollSummary staff;
  final String currency;
  final double currentNetPay;
  final PayrollService payrollService;

  @override
  State<_PayrollAdjustmentDialog> createState() =>
      _PayrollAdjustmentDialogState();
}

class _PayrollAdjustmentDialogState extends State<_PayrollAdjustmentDialog> {
  final _formKey = GlobalKey<FormState>();
  final _numberFormat = NumberFormat('#,##0.00');
  late final String _operationId;
  late Future<PayrollAdjustmentPolicy> _policyFuture;

  String _type = 'bonus';
  String _label = '';
  double _amount = 0;
  bool _isSaving = false;
  bool _confirmedCorrection = false;

  @override
  void initState() {
    super.initState();
    _operationId =
        'adj_${widget.run.id}_${widget.staff.staffId}_${const Uuid().v4()}';
    _policyFuture = widget.payrollService.getAdjustmentPolicy(
      runId: widget.run.id,
      staffId: widget.staff.staffId,
    );
  }

  double? _parseAmount(String? value) {
    final cleaned = (value ?? '').replaceAll(',', '').trim();
    if (cleaned.isEmpty) return null;
    final parsed = double.tryParse(cleaned);
    if (parsed == null || !parsed.isFinite) return null;
    return parsed;
  }

  String _modeTitle(PayrollAdjustmentMode mode) {
    switch (mode) {
      case PayrollAdjustmentMode.directUnpaid:
        return 'Editable payroll';
      case PayrollAdjustmentMode.paidCorrectionPayable:
        return 'Paid payroll correction';
      case PayrollAdjustmentMode.paidRecoveryReview:
        return 'Manager recovery review';
    }
  }

  String _modeMessage(PayrollAdjustmentMode mode) {
    switch (mode) {
      case PayrollAdjustmentMode.directUnpaid:
        return 'This will update the payroll run and unpaid payroll expense directly.';
      case PayrollAdjustmentMode.paidCorrectionPayable:
        return 'This will create a separate payroll correction payable. The original paid payroll remains locked.';
      case PayrollAdjustmentMode.paidRecoveryReview:
        return 'This records a recovery review for a manager. No negative expense will be created.';
    }
  }

  Color _modeColor(AppThemeColors colors, PayrollAdjustmentMode mode) {
    switch (mode) {
      case PayrollAdjustmentMode.directUnpaid:
        return colors.success;
      case PayrollAdjustmentMode.paidCorrectionPayable:
        return colors.warning;
      case PayrollAdjustmentMode.paidRecoveryReview:
        return colors.danger;
    }
  }

  Future<void> _save(PayrollAdjustmentPolicy policy) async {
    if (_isSaving || !policy.isAllowed) return;
    final mode = policy.modeFor(_type);
    final needsConfirmation = mode != PayrollAdjustmentMode.directUnpaid;
    if (!_formKey.currentState!.validate()) return;
    if (needsConfirmation && !_confirmedCorrection) {
      setState(() => _confirmedCorrection = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Confirm the paid-payroll correction before saving.'),
        ),
      );
      return;
    }
    _formKey.currentState!.save();
    setState(() => _isSaving = true);
    try {
      final user = context.read<UserScopeService>().userEmail;
      final result = await widget.payrollService
          .addAdjustment(
        runId: widget.run.id,
        staffId: widget.staff.staffId,
        type: _type,
        label: _label,
        amount: _amount,
        addedBy: user,
        operationId: _operationId,
      )
          .timeout(const Duration(seconds: 15), onTimeout: () {
        throw Exception('Save timed out. Check your connection.');
      });
      if (mounted) Navigator.pop(context, result);
    } catch (e, stack) {
      debugPrint('Payroll adjustment save failed: $e\n$stack');
      if (mounted) {
        setState(() => _isSaving = false);
        showAppErrorDialog(
          context,
          Exception(PayrollActionGuard.friendlyError(e)),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
      actionsPadding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      title: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(Icons.tune_rounded, color: colors.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Payroll Adjustment',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(
                  widget.staff.staffName,
                  style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: FutureBuilder<PayrollAdjustmentPolicy>(
          future: _policyFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData) {
              return const SizedBox(
                height: 180,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final policy = snapshot.data ??
                const PayrollAdjustmentPolicy(
                  isAllowed: false,
                  isPaymentLocked: false,
                  message: 'Could not check payroll state. Please retry.',
                  runStatus: 'unknown',
                  expenseStatus: 'unknown',
                  payableStatus: 'unknown',
                  paidAmount: 0,
                  balanceDue: 0,
                );
            final mode = policy.modeFor(_type);
            final modeColor = _modeColor(colors, mode);
            final projected = _type == 'bonus'
                ? widget.currentNetPay + _amount
                : (widget.currentNetPay - _amount)
                    .clamp(0.0, double.infinity)
                    .toDouble();

            return SingleChildScrollView(
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        PayrollAdjustmentInfoPill(
                          label: 'Current net',
                          value:
                              '${widget.currency} ${_numberFormat.format(widget.currentNetPay)}',
                          color: colors.primary,
                        ),
                        PayrollAdjustmentInfoPill(
                          label: 'Expense',
                          value: policy.payableStatus,
                          color: policy.isPaymentLocked
                              ? colors.warning
                              : colors.success,
                        ),
                        if (policy.paidAmount > 0)
                          PayrollAdjustmentInfoPill(
                            label: 'Paid',
                            value:
                                '${widget.currency} ${_numberFormat.format(policy.paidAmount)}',
                            color: colors.warning,
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: modeColor.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                            color: modeColor.withValues(alpha: 0.24)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            mode == PayrollAdjustmentMode.directUnpaid
                                ? Icons.edit_note_rounded
                                : mode ==
                                        PayrollAdjustmentMode
                                            .paidCorrectionPayable
                                    ? Icons.receipt_long_rounded
                                    : Icons.manage_search_rounded,
                            color: modeColor,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _modeTitle(mode),
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  policy.isAllowed
                                      ? _modeMessage(mode)
                                      : policy.message,
                                  style: TextStyle(
                                    color: colors.textMuted,
                                    fontSize: 12,
                                    height: 1.35,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      value: _type,
                      decoration: const InputDecoration(
                        labelText: 'Adjustment type',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'bonus',
                          child: Text('Bonus / Addition'),
                        ),
                        DropdownMenuItem(
                          value: 'deduction',
                          child: Text('Deduction'),
                        ),
                      ],
                      onChanged: _isSaving
                          ? null
                          : (v) {
                              setState(() {
                                _type = v ?? 'bonus';
                                _confirmedCorrection = false;
                              });
                            },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      enabled: !_isSaving && policy.isAllowed,
                      decoration: const InputDecoration(
                        labelText: 'Reason',
                        hintText: 'Example: Eid bonus, attendance correction',
                        border: OutlineInputBorder(),
                      ),
                      maxLength: 80,
                      validator: (v) => (v ?? '').trim().isEmpty
                          ? 'Reason is required'
                          : null,
                      onSaved: (v) => _label = (v ?? '').trim(),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      enabled: !_isSaving && policy.isAllowed,
                      decoration: InputDecoration(
                        labelText: 'Amount (${widget.currency})',
                        border: const OutlineInputBorder(),
                        helperText:
                            'Projected net: ${widget.currency} ${_numberFormat.format(projected)}',
                      ),
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (value) {
                        final parsed = _parseAmount(value);
                        setState(() => _amount = parsed ?? 0);
                      },
                      validator: (v) {
                        final parsed = _parseAmount(v);
                        if (parsed == null) return 'Enter a valid amount';
                        if (parsed <= 0) {
                          return 'Amount must be greater than zero';
                        }
                        if (parsed > 1000000) return 'Amount is too large';
                        return null;
                      },
                      onSaved: (v) => _amount = _parseAmount(v) ?? 0,
                    ),
                    if (mode != PayrollAdjustmentMode.directUnpaid) ...[
                      const SizedBox(height: 10),
                      CheckboxListTile(
                        value: _confirmedCorrection,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        onChanged: _isSaving || !policy.isAllowed
                            ? null
                            : (v) => setState(
                                  () => _confirmedCorrection = v ?? false,
                                ),
                        title: Text(
                          'I understand this will not edit the original paid payroll.',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                        subtitle: Text(
                          mode == PayrollAdjustmentMode.paidCorrectionPayable
                              ? 'A separate payable will appear for finance.'
                              : 'A recovery review item will be recorded for manager action.',
                          style: TextStyle(
                            color: colors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FutureBuilder<PayrollAdjustmentPolicy>(
          future: _policyFuture,
          builder: (context, snapshot) {
            final policy = snapshot.data;
            final enabled = policy?.isAllowed == true && !_isSaving;
            return ElevatedButton.icon(
              onPressed: enabled ? () => _save(policy!) : null,
              icon: _isSaving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.check_rounded),
              label: Text(_isSaving ? 'Saving...' : 'Save'),
            );
          },
        ),
      ],
    );
  }
}
