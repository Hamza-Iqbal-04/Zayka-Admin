import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../../../Widgets/BranchFilterService.dart';
import '../../../main.dart';
import '../../../services/staff/payroll_service.dart';
import '../../../services/staff/payroll_config_service.dart';
import '../../../services/staff/payroll_pdf_service.dart';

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

  void _showAddAdjustmentDialog(
      PayrollRun run, PayrollSummary staff, String cur) {
    String type = 'bonus';
    String label = '';
    double amount = 0;
    final formKey = GlobalKey<FormState>();
    bool isSaving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Add Adjustment: ${staff.staffName}'),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: type,
                  decoration: const InputDecoration(
                      labelText: 'Type', border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(
                        value: 'bonus', child: Text('Bonus / Addition')),
                    DropdownMenuItem(
                        value: 'deduction', child: Text('Deduction')),
                  ],
                  onChanged: (v) => type = v!,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  decoration: const InputDecoration(
                      labelText: 'Label (e.g., Eid Bonus)',
                      border: OutlineInputBorder()),
                  validator: (v) => v!.isEmpty ? 'Required' : null,
                  onSaved: (v) => label = v!,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  decoration: InputDecoration(
                      labelText: 'Amount ($cur)',
                      border: const OutlineInputBorder()),
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  validator: (v) => double.tryParse(v ?? '') == null
                      ? 'Invalid amount'
                      : null,
                  onSaved: (v) => amount = double.parse(v!),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            // EC-3: loading state + try/catch + 10s timeout
            isSaving
                ? const SizedBox(
                    width: 48,
                    height: 36,
                    child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2)))
                : ElevatedButton(
                    onPressed: () async {
                      if (formKey.currentState!.validate()) {
                        formKey.currentState!.save();
                        setDialogState(() => isSaving = true);
                        try {
                          final user =
                              context.read<UserScopeService>().userEmail;
                          await _payrollService!
                              .addAdjustment(
                            runId: run.id,
                            staffId: staff.staffId,
                            type: type,
                            label: label,
                            amount: amount,
                            addedBy: user,
                          )
                              .timeout(const Duration(seconds: 10),
                                  onTimeout: () {
                            throw Exception(
                                'Save timed out. Check your connection.');
                          });
                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          setDialogState(() => isSaving = false);
                          if (ctx.mounted) {
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(
                                  content: Text(
                                      'Failed: ${e.toString().replaceAll("Exception: ", "")}'),
                                  backgroundColor: Colors.red),
                            );
                          }
                        }
                      }
                    },
                    child: const Text('Save'),
                  ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final branchIds = context.watch<BranchFilterService>().getFilterBranchIds(
          context.watch<UserScopeService>().branchIds,
        );
    final config = context.watch<PayrollConfigService>();
    final branchId = context.watch<BranchFilterService>().selectedBranchId;
    final cur = config.getConfigForBranch(branchId).currency;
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
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Text('Error loading history:\n${snapshot.error}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.red)),
            ),
          );
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.history, size: 80, color: Colors.grey.shade300),
                const SizedBox(height: 16),
                Text('No payroll history found.',
                    style:
                        TextStyle(fontSize: 18, color: Colors.grey.shade500)),
              ],
            ),
          );
        }

        final runs = snapshot.data!.docs
            .map((d) => PayrollRun.fromFirestore(d))
            .toList();

        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: runs.length,
          itemBuilder: (context, index) {
            final run = runs[index];
            final periodStr =
                DateFormat('MMMM yyyy').format(DateTime(run.year, run.month));

            final visibleStaff = run.summaries.where((s) {
              if (branchId == null) return true;
              return s.branchIds.contains(branchId);
            }).toList();

            if (visibleStaff.isEmpty) return const SizedBox.shrink();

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

            return Card(
              margin: const EdgeInsets.only(bottom: 16),
              elevation: 2,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              child: ExpansionTile(
                key: PageStorageKey<String>('payroll_run_${run.id}'),
                title: Text('Payroll Run — $periodStr',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 16)),
                subtitle: Text(
                    'Saved: ${DateFormat('MMM dd, yyyy HH:mm').format(run.runAt)} by ${run.runBy}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(branchId == null ? 'Total Net' : 'Branch Net',
                            style: TextStyle(
                                fontSize: 10, color: Colors.grey.shade600)),
                        Text('$cur ${_numberFormat.format(visibleNetPay)}',
                            style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.deepPurple,
                                fontSize: 14)),
                      ],
                    ),
                    const SizedBox(width: 16),
                    if (run.summaries.isNotEmpty)
                      IconButton(
                        icon:
                            const Icon(Icons.picture_as_pdf, color: Colors.red),
                        tooltip: 'Download Run Report',
                        onPressed: () => PayrollPdfService.printPayrollRun(
                            run: run, config: config),
                      ),
                  ],
                ),
                children: [
                  const Divider(height: 1),
                  Container(
                    padding: const EdgeInsets.all(16),
                    color: Colors.grey.shade50,
                    child: Column(
                      children: visibleStaff.map((staff) {
                        final adjs = run.adjustmentsForStaff(staff.staffId);
                        double adjTotal = 0;
                        for (final a in adjs) {
                          final amt = (a['amount'] as num?)?.toDouble() ?? 0;
                          adjTotal += (a['type'] == 'bonus') ? amt : -amt;
                        }
                        final net = (staff.netPay + adjTotal)
                            .clamp(0.0, double.infinity)
                            .toDouble();

                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                              color: Colors.white,
                              border: Border.all(color: Colors.grey.shade200),
                              borderRadius: BorderRadius.circular(8)),
                          child: Row(
                            children: [
                              CircleAvatar(
                                backgroundColor: Colors.deepPurple.shade50,
                                child: Text(
                                    staff.staffName.isNotEmpty
                                        ? staff.staffName[0].toUpperCase()
                                        : '?',
                                    style: TextStyle(
                                        color: Colors.deepPurple.shade900)),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(staff.staffName,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.bold)),
                                    Text(
                                        'Role: ${staff.staffRole.isEmpty ? 'Staff' : staff.staffRole}',
                                        style: const TextStyle(
                                            fontSize: 12, color: Colors.grey)),
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 4,
                                      runSpacing: 4,
                                      children: [
                                        _InfoChip('Base', staff.grossBasePay,
                                            staff.currency),
                                        if (staff.housingAllowance > 0)
                                          _InfoChip(
                                              'Housing',
                                              staff.housingAllowance,
                                              staff.currency),
                                        if (staff.transportAllowance > 0)
                                          _InfoChip(
                                              'Transport',
                                              staff.transportAllowance,
                                              staff.currency),
                                        if (staff.overtimePay > 0)
                                          _InfoChip('OT', staff.overtimePay,
                                              staff.currency),
                                        if (staff.totalDeductions > 0)
                                          _InfoChip(
                                              'Deds',
                                              -staff.totalDeductions,
                                              staff.currency,
                                              isNegative: true),
                                      ],
                                    ),
                                    if (adjs.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Wrap(
                                          spacing: 4,
                                          children: adjs.map((a) {
                                            final isBonus =
                                                a['type'] == 'bonus';
                                            final key =
                                                '${run.id}_${staff.staffId}_${a['label']}_${a['amount']}';
                                            final isDeleting =
                                                _isDeletingAdj[key] == true;
                                            return Chip(
                                              label: Text(
                                                  '${a['label']}: ${isBonus ? '+' : '-'}$cur ${_numberFormat.format(a['amount'])}',
                                                  style: TextStyle(
                                                      fontSize: 10,
                                                      color: isBonus
                                                          ? Colors
                                                              .green.shade900
                                                          : Colors
                                                              .red.shade900)),
                                              backgroundColor: isBonus
                                                  ? Colors.green.shade50
                                                  : Colors.red.shade50,
                                              padding: EdgeInsets.zero,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              deleteIcon: isDeleting
                                                  ? const SizedBox(
                                                      width: 12,
                                                      height: 12,
                                                      child:
                                                          CircularProgressIndicator(
                                                              strokeWidth: 2))
                                                  : null,
                                              onDeleted: isDeleting
                                                  ? null
                                                  : () async {
                                                      setState(() =>
                                                          _isDeletingAdj[key] =
                                                              true);
                                                      try {
                                                        await PayrollService()
                                                            .removeAdjustment(
                                                          runId: run.id,
                                                          staffId:
                                                              staff.staffId,
                                                          adjustment: a,
                                                        );
                                                      } catch (e) {
                                                        if (context.mounted) {
                                                          ScaffoldMessenger.of(
                                                                  context)
                                                              .showSnackBar(
                                                            SnackBar(
                                                                content: Text(
                                                                    'Failed to remove adjustment: $e'),
                                                                backgroundColor:
                                                                    Colors.red),
                                                          );
                                                        }
                                                      } finally {
                                                        if (mounted)
                                                          setState(() =>
                                                              _isDeletingAdj
                                                                  .remove(key));
                                                      }
                                                    },
                                            );
                                          }).toList(),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              Text('$cur ${_numberFormat.format(net)}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16)),
                              const SizedBox(width: 8),
                              IconButton(
                                icon: const Icon(Icons.picture_as_pdf,
                                    color: Colors.red),
                                tooltip: 'Download Individual Payslip',
                                onPressed: () => PayrollPdfService.printPayslip(
                                    summary: staff,
                                    config: config,
                                    adjustments: adjs,
                                    runId: run.id),
                              ),
                              PopupMenuButton<String>(
                                tooltip: 'More Options',
                                onSelected: (val) {
                                  if (val == 'adj')
                                    _showAddAdjustmentDialog(run, staff, cur);
                                },
                                itemBuilder: (context) => [
                                  const PopupMenuItem(
                                      value: 'adj',
                                      child: Row(children: [
                                        Icon(Icons.edit,
                                            color: Colors.blue, size: 20),
                                        SizedBox(width: 8),
                                        Text('Add Adjustment')
                                      ])),
                                ],
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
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
