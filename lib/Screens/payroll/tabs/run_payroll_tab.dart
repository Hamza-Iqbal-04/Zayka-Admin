import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../main.dart';
import '../../../services/staff/payroll_service.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../utils/responsive_helper.dart';

class RunPayrollTab extends StatefulWidget {
  const RunPayrollTab({super.key});

  @override
  State<RunPayrollTab> createState() => _RunPayrollTabState();
}

class _RunPayrollTabState extends State<RunPayrollTab>
    with AutomaticKeepAliveClientMixin {
  DateTime _selectedDate = DateTime.now();
  bool _isLoading = false;
  List<PayrollSummary>? _previewData;
  String? _lastSavedRunId;
  DateTime? _dataComputedAt;
  List<String>? _lastComputedBranchIds;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _isLoading = false; // EC-11: guarantee clean state on tab re-entry
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkIfAlreadySaved();
    });
  }

  Future<void> _checkIfAlreadySaved() async {
    // EC-9: guard against unmounted context and Provider not yet ready
    if (!mounted) return;
    try {
      final branchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );
      final runId = await PayrollService().findExistingPayrollRunId(
        month: _selectedDate.month,
        year: _selectedDate.year,
        branchIds: branchIds,
      );
      if (mounted) setState(() => _lastSavedRunId = runId);
    } catch (e) {
      debugPrint('⚠️ [RunPayrollTab] _checkIfAlreadySaved error: $e');
    }
  }

  Future<void> _runGeneration() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final config = context.read<PayrollConfigService>();
      final branchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );

      final data = await PayrollService().computeForBranch(
        month: _selectedDate.month,
        year: _selectedDate.year,
        config: config,
        branchIds: branchIds,
      );

      await _checkIfAlreadySaved();

      if (mounted) {
        setState(() {
          _previewData = data;
          _dataComputedAt = DateTime.now();
          _lastComputedBranchIds = List.from(branchIds);
        });
      }
    } catch (e) {
      debugPrint('🔥 Firestore Index Error (Run Payroll): $e');
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _savePayroll() async {
    if (_isLoading) return;
    if (_previewData == null || _previewData!.isEmpty) return;
    if (_lastSavedRunId != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'This payroll period is already approved and locked. Use adjustments for corrections.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    setState(() => _isLoading = true);
    try {
      final config = context.read<PayrollConfigService>();
      final user = context.read<UserScopeService>().userEmail;
      final branchIds = context.read<BranchFilterService>().getFilterBranchIds(
            context.read<UserScopeService>().branchIds,
          );

      final newRunId = await PayrollService().savePayrollRun(
        month: _selectedDate.month,
        year: _selectedDate.year,
        runBy: user,
        summaries: _previewData!,
        branchIds: branchIds,
        config: config,
      );

      if (mounted) {
        setState(() => _lastSavedRunId = newRunId);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Payroll saved successfully! Ref: $newRunId'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Failed to save: $e'), backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  bool get _isStalePreview {
    // EC-10: guard against empty list crash (.first throws on empty)
    if (_previewData == null ||
        _previewData!.isEmpty ||
        _dataComputedAt == null) return false;
    final pd = _previewData!.first;
    if (pd.month != _selectedDate.month || pd.year != _selectedDate.year)
      return true;

    // Check if the selected branches have changed since we last computed
    try {
      final currentBranchIds =
          context.read<BranchFilterService>().getFilterBranchIds(
                context.read<UserScopeService>().branchIds,
              );
      if (_lastComputedBranchIds != null) {
        if (_lastComputedBranchIds!.length != currentBranchIds.length ||
            !_lastComputedBranchIds!.every(currentBranchIds.contains)) {
          return true;
        }
      }
    } catch (_) {}

    return false;
  }

  bool get _isPartialMonth {
    final now = DateTime.now();
    return _selectedDate.month == now.month && _selectedDate.year == now.year;
  }

  bool get _hasZeroSalary {
    if (_previewData == null) return false;
    return _previewData!.any((s) => s.hasSalaryWarning);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isDesktop = ResponsiveHelper.isDesktop(context);
    final config = context.watch<PayrollConfigService>();
    final branchId = context.watch<BranchFilterService>().selectedBranchId;
    final cur = config.getConfigForBranch(branchId).currency;
    final totalNet = _previewData?.fold<double>(0, (p, c) => p + c.netPay) ?? 0;
    final numberFormat = NumberFormat('#,##0.00');

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          color: Colors.white,
          child: Wrap(
            spacing: 16,
            runSpacing: 16,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Period Selector
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left),
                    onPressed: () {
                      setState(() {
                        _selectedDate = DateTime(
                            _selectedDate.year, _selectedDate.month - 1);
                        _lastSavedRunId = null;
                      });
                      // Safe: call async after setState completes
                      WidgetsBinding.instance
                          .addPostFrameCallback((_) => _checkIfAlreadySaved());
                    },
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                        color: Colors.deepPurple.shade50,
                        borderRadius: BorderRadius.circular(12)),
                    child: Text(
                      DateFormat('MMMM yyyy').format(_selectedDate),
                      style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: Colors.deepPurple),
                    ),
                  ),
                  // EC-12: disable navigation to future months
                  Builder(builder: (ctx) {
                    final now = DateTime.now();
                    final isFutureOrNow = _selectedDate.year > now.year ||
                        (_selectedDate.year == now.year &&
                            _selectedDate.month >= now.month);
                    return IconButton(
                      icon: Icon(Icons.chevron_right,
                          color: isFutureOrNow ? Colors.grey.shade300 : null),
                      onPressed: isFutureOrNow
                          ? null
                          : () {
                              setState(() {
                                _selectedDate = DateTime(_selectedDate.year,
                                    _selectedDate.month + 1);
                                _lastSavedRunId = null;
                              });
                              WidgetsBinding.instance.addPostFrameCallback(
                                  (_) => _checkIfAlreadySaved());
                            },
                    );
                  }),
                ],
              ),
              if (_lastSavedRunId != null)
                Chip(
                  avatar: const Icon(Icons.check_circle,
                      color: Colors.green, size: 18),
                  label: const Text('Approved'),
                  backgroundColor: Colors.green.shade50,
                  labelStyle: const TextStyle(
                      color: Colors.green, fontWeight: FontWeight.bold),
                ),

              ElevatedButton.icon(
                onPressed: _isLoading ? null : _runGeneration,
                icon: _isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.play_arrow),
                label:
                    Text(_previewData == null ? 'Run Payroll' : 'Re-compute'),
                style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepPurple,
                    foregroundColor: Colors.white),
              ),

              if (_previewData != null && !_isStalePreview)
                ElevatedButton.icon(
                  onPressed: _isLoading || _lastSavedRunId != null
                      ? null
                      : _savePayroll,
                  icon: Icon(_lastSavedRunId == null
                      ? Icons.save
                      : Icons.lock_outline),
                  label: Text(_lastSavedRunId == null
                      ? 'Approve & Lock'
                      : 'Locked Snapshot'),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white),
                ),
            ],
          ),
        ),

        // Status Banners
        if (_isStalePreview)
          Container(
            padding: const EdgeInsets.all(12),
            color: Colors.orange.shade100,
            width: double.infinity,
            child: const Row(
              children: [
                Icon(Icons.warning, color: Colors.orange),
                SizedBox(width: 8),
                Expanded(
                    child: Text(
                        'Preview is stale! You changed the month or branch. Please click Re-compute.',
                        style: TextStyle(
                            color: Colors.orange,
                            fontWeight: FontWeight.bold))),
              ],
            ),
          ),
        if (_isPartialMonth && !_isStalePreview)
          Container(
            padding: const EdgeInsets.all(12),
            color: Colors.blue.shade50,
            width: double.infinity,
            child: Row(
              children: [
                Icon(Icons.info, color: Colors.blue.shade700),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(
                        'Payroll for the current month is in progress. Only days up to today are counted.',
                        style: TextStyle(color: Colors.blue.shade900))),
              ],
            ),
          ),
        if (_hasZeroSalary && !_isStalePreview)
          Container(
            padding: const EdgeInsets.all(12),
            color: Colors.red.shade50,
            width: double.infinity,
            child: Row(
              children: [
                const Icon(Icons.error, color: Colors.red),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(
                        'Warning: Some staff have 0 salary set. Net pay will be 0.',
                        style: const TextStyle(
                            color: Colors.red, fontWeight: FontWeight.bold))),
              ],
            ),
          ),

        // Data Table
        Expanded(
          child: _previewData == null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.receipt_long,
                          size: 80, color: Colors.grey.shade300),
                      const SizedBox(height: 16),
                      Text('Select a period and click "Run Payroll"',
                          style: TextStyle(
                              fontSize: 18, color: Colors.grey.shade500)),
                    ],
                  ),
                )
              : _previewData!.isEmpty
                  ? Center(
                      child: Text(
                          'No attendance records found for this period.',
                          style: TextStyle(
                              fontSize: 16, color: Colors.grey.shade600)))
                  : isDesktop
                      ? SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: Card(
                            elevation: 2,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: DataTable(
                                headingRowColor: WidgetStateProperty.all(
                                    Colors.grey.shade100),
                                dataRowMinHeight: 64,
                                dataRowMaxHeight: 72,
                                columns: const [
                                  DataColumn(
                                      label: Text('Staff',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold))),
                                  DataColumn(
                                      label: Text('Role',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold))),
                                  DataColumn(
                                      label: Text('Present',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Late / OT',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Gross',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Deductions',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                  DataColumn(
                                      label: Text('Net Pay',
                                          style: TextStyle(
                                              fontWeight: FontWeight.bold)),
                                      numeric: true),
                                ],
                                rows: _previewData!.map((s) {
                                  final lateStr = s.totalLateMinutes > 0
                                      ? '${s.totalLateMinutes}m late'
                                      : '—';
                                  final otStr = s.totalOvertimeMinutes > 0
                                      ? '+${s.totalOvertimeMinutes}m OT'
                                      : '';
                                  final lateOtLabel = [lateStr, otStr]
                                      .where((e) => e.isNotEmpty && e != '—')
                                      .join(' / ');
                                  return DataRow(cells: [
                                    DataCell(Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(s.staffName,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.bold)),
                                        if (s.hasSalaryWarning)
                                          Text('No salary set',
                                              style: TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.red)),
                                      ],
                                    )),
                                    DataCell(Text(s.staffRole.isEmpty
                                        ? 'Staff'
                                        : s.staffRole)),
                                    DataCell(Text('${s.presentDays}d')),
                                    DataCell(Text(
                                      lateOtLabel.isEmpty ? '—' : lateOtLabel,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: s.totalLateMinutes > 0
                                            ? Colors.orange.shade700
                                            : Colors.grey,
                                      ),
                                    )),
                                    DataCell(Text(
                                        '$cur ${numberFormat.format(s.totalGrossEarnings)}')),
                                    DataCell(s.totalDeductions > 0
                                        ? Text(
                                            '-$cur ${numberFormat.format(s.totalDeductions)}',
                                            style: const TextStyle(
                                                color: Colors.red,
                                                fontWeight: FontWeight.w600),
                                          )
                                        : const Text('—',
                                            style:
                                                TextStyle(color: Colors.grey))),
                                    DataCell(AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 300),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: s.netPay > 0
                                            ? Colors.green.shade50
                                            : Colors.orange.shade50,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        '$cur ${numberFormat.format(s.netPay)}',
                                        style: TextStyle(
                                          color: s.netPay > 0
                                              ? Colors.green.shade700
                                              : Colors.orange.shade800,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    )),
                                  ]);
                                }).toList(),
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
                          itemCount: _previewData!.length,
                          itemBuilder: (context, index) {
                            final s = _previewData![index];
                            // Initials (up to 2 chars)
                            final initials = s.staffName
                                .split(' ')
                                .where((p) => p.isNotEmpty)
                                .take(2)
                                .map((p) => p[0].toUpperCase())
                                .join();
                            return TweenAnimationBuilder<double>(
                              tween: Tween(begin: 0.0, end: 1.0),
                              duration:
                                  Duration(milliseconds: 300 + index * 60),
                              curve: Curves.easeOutCubic,
                              builder: (ctx, val, child) => Opacity(
                                opacity: val,
                                child: Transform.translate(
                                  offset: Offset(0, 20 * (1 - val)),
                                  child: child,
                                ),
                              ),
                              child: Card(
                                margin: const EdgeInsets.only(bottom: 10),
                                elevation: 1,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14)),
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Row(
                                    children: [
                                      // Initials avatar
                                      Container(
                                        width: 46,
                                        height: 46,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [
                                              Colors.deepPurple.shade300,
                                              Colors.deepPurple.shade700
                                            ],
                                            begin: Alignment.topLeft,
                                            end: Alignment.bottomRight,
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Center(
                                          child: Text(initials,
                                              style: const TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 16)),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(s.staffName,
                                                style: const TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 15)),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${s.staffRole.isEmpty ? 'Staff' : s.staffRole}  •  ${s.presentDays}d present',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: Colors.grey.shade600),
                                            ),
                                            if (s.hasSalaryWarning)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 2),
                                                child: Text('⚠ No salary set',
                                                    style: TextStyle(
                                                        fontSize: 11,
                                                        color: Colors
                                                            .red.shade700)),
                                              ),
                                            const SizedBox(height: 6),
                                            Wrap(
                                              spacing: 4,
                                              runSpacing: 4,
                                              children: [
                                                _InfoChip('Base',
                                                    s.grossBasePay, s.currency),
                                                if (s.housingAllowance > 0)
                                                  _InfoChip(
                                                      'Housing',
                                                      s.housingAllowance,
                                                      s.currency),
                                                if (s.transportAllowance > 0)
                                                  _InfoChip(
                                                      'Transport',
                                                      s.transportAllowance,
                                                      s.currency),
                                                if (s.overtimePay > 0)
                                                  _InfoChip('OT', s.overtimePay,
                                                      s.currency),
                                                if (s.totalDeductions > 0)
                                                  _InfoChip(
                                                      'Deds',
                                                      -s.totalDeductions,
                                                      s.currency,
                                                      isNegative: true),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      // Net pay badge
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          Text('Net Pay',
                                              style: TextStyle(
                                                  fontSize: 10,
                                                  color: Colors.grey.shade600,
                                                  fontWeight: FontWeight.w600)),
                                          const SizedBox(height: 2),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: s.netPay > 0
                                                  ? Colors.green.shade50
                                                  : Colors.orange.shade50,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              '${s.currency} ${numberFormat.format(s.netPay)}',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13,
                                                color: s.netPay > 0
                                                    ? Colors.green.shade700
                                                    : Colors.orange.shade800,
                                              ),
                                            ),
                                          ),
                                          if (s.totalDeductions > 0)
                                            Padding(
                                              padding:
                                                  const EdgeInsets.only(top: 2),
                                              child: Text(
                                                '-${s.currency} ${numberFormat.format(s.totalDeductions)}',
                                                style: TextStyle(
                                                    fontSize: 10,
                                                    color: Colors.red.shade400),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
        ),

        // Bottom Summary Bar
        if (_previewData != null && !_isStalePreview)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 10,
                    offset: const Offset(0, -5))
              ],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Total Net Payroll',
                        style: TextStyle(
                            color: Colors.grey, fontWeight: FontWeight.bold)),
                    Text('$cur ${numberFormat.format(totalNet)}',
                        style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                            color: Colors.deepPurple)),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                      color: Colors.deepPurple.shade50,
                      borderRadius: BorderRadius.circular(12)),
                  child: Text('${_previewData!.length} Staff',
                      style: const TextStyle(
                          color: Colors.deepPurple,
                          fontWeight: FontWeight.bold)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _InfoChip extends StatelessWidget {
  final String label;
  final double amount;
  final String cur;
  final bool isNegative;

  const _InfoChip(this.label, this.amount, this.cur, {this.isNegative = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isNegative ? Colors.red.shade50 : Colors.blue.shade50,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
            color: isNegative ? Colors.red.shade100 : Colors.blue.shade100),
      ),
      child: Text(
        '$label: ${isNegative ? '-' : '+'}$cur ${NumberFormat('#,##0.00').format(amount.abs())}',
        style: TextStyle(
            fontSize: 10,
            color: isNegative ? Colors.red.shade700 : Colors.blue.shade700,
            fontWeight: FontWeight.w500),
      ),
    );
  }
}
