import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../Widgets/TimeUtils.dart';
import 'payroll_service.dart';
import 'payroll_config_service.dart';

// ═══════════════════════════════════════════════════════════════════════════
// PAYROLL PDF SERVICE — Individual Payslips & Bulk Run Reports
// ═══════════════════════════════════════════════════════════════════════════

class PayrollPdfService {
  static final _qar = NumberFormat('#,##0.00');
  static final _intFmt = NumberFormat('#,##0');

  // EC-8: Static caches for fallback assets and branch identities
  static Uint8List? _fallbackLogoCache;
  static final Map<String, _PayrollBranchIdentity> _branchIdentityCache = {};

  // ─── Individual Payslip ─────────────────────────────────────────────────

  static Future<void> printPayslip({
    required PayrollSummary summary,
    required PayrollConfigService config,
    Map<String, dynamic>? configSnapshot,
    List<Map<String, dynamic>> adjustments = const [],
    String? runId,
    String branchLabel = 'All Branches',
    String? branchId,
  }) async {
    final housingAllow = summary.housingAllowance;
    final transportAllow = summary.transportAllowance;
    final pdf = pw.Document();
    pw.Font? regular, bold;
    final fontFallback = <pw.Font>[];
    try {
      regular = await PdfGoogleFonts.robotoRegular();
      bold = await PdfGoogleFonts.robotoBold();
      try {
        final cairo = await PdfGoogleFonts.cairoRegular();
        fontFallback.add(cairo);
      } catch (_) {}
    } catch (_) {
      regular = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
    }

    final branchIdentity =
        await _loadBranchIdentity(branchId, fallbackName: branchLabel);
    Uint8List? logoBytes = branchIdentity.logoBytes;
    logoBytes ??= await _loadFallbackLogo();

    final theme = pw.ThemeData.withFont(
      base: regular,
      bold: bold,
      fontFallback: fontFallback,
    );
    final String period;
    if (summary.startDate != null && summary.endDate != null) {
      period = '${DateFormat('dd MMM yyyy').format(summary.startDate!)} - ${DateFormat('dd MMM yyyy').format(summary.endDate!)}';
    } else {
      period = DateFormat('MMMM yyyy').format(DateTime(summary.year, summary.month));
    }
    final cur = summary.currency;

    // Calculate adjustment totals
    double bonusTotal = 0, deductionTotal = 0;
    for (final adj in adjustments) {
      final amt = (adj['amount'] as num?)?.toDouble() ?? 0;
      if (adj['type'] == 'bonus') {
        bonusTotal += amt;
      } else {
        deductionTotal += amt;
      }
    }
    final adjustedNet = (summary.netPay + bonusTotal - deductionTotal)
        .clamp(0.0, double.infinity)
        .toDouble();
    final configuredWorkingDays =
        (configSnapshot?['working_days_per_month'] as num?)?.toInt();
    final workingDays = (configuredWorkingDays != null && configuredWorkingDays > 0)
        ? configuredWorkingDays
        : (summary.dailyRate > 0 && summary.monthlySalary > 0
            ? (summary.monthlySalary / summary.dailyRate).round()
            : 26);

    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      margin: const pw.EdgeInsets.all(36),
      build: (ctx) => [
        // ── Header ──
        pw.Container(
          padding: const pw.EdgeInsets.all(16),
          decoration: pw.BoxDecoration(
            gradient: const pw.LinearGradient(
                colors: [PdfColors.deepPurple800, PdfColors.deepPurple400]),
            borderRadius: pw.BorderRadius.circular(8),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (logoBytes != null)
                      pw.Image(pw.MemoryImage(logoBytes),
                          width: 50, height: 50),
                    pw.SizedBox(height: 8),
                    pw.Text('PAYSLIP',
                        style: pw.TextStyle(
                            fontSize: 22,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.white)),
                    pw.Text('Pay Period: $period',
                        style:
                            pw.TextStyle(fontSize: 12, color: PdfColors.white)),
                    pw.Text('Branch: $branchLabel',
                        style:
                            pw.TextStyle(fontSize: 10, color: PdfColors.white)),
                  ]),
              pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(branchIdentity.name,
                        style: pw.TextStyle(
                            fontSize: 14,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.white)),
                    pw.Text('Payroll',
                        style: pw.TextStyle(
                            fontSize: 14,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.white)),
                    pw.SizedBox(height: 8),
                    if (runId != null)
                      pw.Text(
                          'Ref: ${runId.length > 12 ? runId.substring(0, 12) : runId}...',
                          style: pw.TextStyle(
                              fontSize: 9, color: PdfColors.white)),
                  ]),
            ],
          ),
        ),
        pw.SizedBox(height: 16),

        // ── Employee Info ──
        pw.Container(
          padding: const pw.EdgeInsets.all(12),
          decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Row(
            children: [
              pw.Expanded(
                  child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                    _label('Employee Name'),
                    _value(summary.staffName, bold: true),
                    pw.SizedBox(height: 6),
                    _label('Email'),
                    _value(summary.staffEmail),
                  ])),
              pw.Expanded(
                  child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                    _label('Role'),
                    _value(_formatRole(summary.staffRole)),
                    pw.SizedBox(height: 6),
                    _label('Base Salary'),
                    _value('$cur ${_qar.format(summary.monthlySalary)}/mo'),
                  ])),
            ],
          ),
        ),
        pw.SizedBox(height: 16),

        // ── Attendance + Earnings side-by-side ──
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            // Attendance
            pw.Expanded(
                child: pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey300),
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('ATTENDANCE',
                        style: pw.TextStyle(
                            fontSize: 11,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.deepPurple)),
                    pw.Divider(color: PdfColors.deepPurple200, thickness: 1),
                    pw.SizedBox(height: 4),
                    _attRow('Present Days', '${summary.presentDays}'),
                    _attRow('Absent Days', '${summary.absentDays}'),
                    _attRow('Late Days', '${summary.lateDays}'),
                    _attRow('Overtime Days', '${summary.overtimeDays}'),
                    _attRow('Partial Shifts', '${summary.partialDays}'),
                    _attRow('Hours Worked',
                        '${summary.totalHoursWorked.toStringAsFixed(1)} hrs'),
                    _attRow('OT Hours',
                        '${(summary.totalOvertimeMinutes / 60).toStringAsFixed(1)} hrs'),
                    _attRow('Late Minutes', '${summary.totalLateMinutes} min'),
                  ]),
            )),
            pw.SizedBox(width: 12),
            // Earnings & Deductions
            pw.Expanded(
                child: pw.Column(children: [
              pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.green200),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('EARNINGS',
                          style: pw.TextStyle(
                              fontSize: 11,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.green800)),
                      pw.Divider(color: PdfColors.green200, thickness: 1),
                      pw.SizedBox(height: 4),
                      _payRow('Base Pay', summary.grossBasePay, cur),
                      if (housingAllow > 0)
                        _payRow('Housing Allowance', housingAllow, cur),
                      if (transportAllow > 0)
                        _payRow('Transport Allowance', transportAllow, cur),
                      if (summary.overtimePay > 0)
                        _payRow('Overtime Pay', summary.overtimePay, cur),
                      pw.Divider(color: PdfColors.green200),
                      _payRow('GROSS TOTAL', summary.totalGrossEarnings, cur,
                          bold: true),
                    ]),
              ),
              pw.SizedBox(height: 8),
              pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.red200),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('DEDUCTIONS',
                          style: pw.TextStyle(
                              fontSize: 11,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.red800)),
                      pw.Divider(color: PdfColors.red200, thickness: 1),
                      pw.SizedBox(height: 4),
                      if (summary.absentDeduction > 0)
                        _deductRow(
                            'Absent Deduction', summary.absentDeduction, cur),
                      if (summary.lateDeduction > 0)
                        _deductRow(
                            'Late Deduction', summary.lateDeduction, cur),
                      if (summary.partialDeduction > 0)
                        _deductRow('Partial Shift Ded.',
                            summary.partialDeduction, cur),
                      if (summary.earlyLeaveDeduction > 0)
                        _deductRow('Early Leave Ded.',
                            summary.earlyLeaveDeduction, cur),
                      pw.Divider(color: PdfColors.red200),
                      _deductRow(
                          'TOTAL DEDUCTIONS', summary.totalDeductions, cur,
                          bold: true),
                    ]),
              ),
            ])),
          ],
        ),
        pw.SizedBox(height: 12),

        // ── Manual Adjustments ──
        if (adjustments.isNotEmpty) ...[
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              color: PdfColors.amber50,
              border: pw.Border.all(color: PdfColors.amber300),
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('MANUAL ADJUSTMENTS',
                      style: pw.TextStyle(
                          fontSize: 11,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.amber900)),
                  pw.Divider(color: PdfColors.amber300, thickness: 1),
                  ...adjustments.map((adj) {
                    final isBonus = adj['type'] == 'bonus';
                    final amt = (adj['amount'] as num?)?.toDouble() ?? 0;
                    return pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text(adj['label'] as String? ?? '-',
                              style: const pw.TextStyle(fontSize: 10)),
                          pw.Text(
                              '${isBonus ? '+' : '-'} $cur ${_qar.format(amt)}',
                              style: pw.TextStyle(
                                  fontSize: 10,
                                  color: isBonus
                                      ? PdfColors.green
                                      : PdfColors.red)),
                        ]);
                  }),
                ]),
          ),
          pw.SizedBox(height: 12),
        ],

        // ── Net Pay Box ──
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 18),
          decoration: pw.BoxDecoration(
            gradient: const pw.LinearGradient(
                colors: [PdfColors.deepPurple900, PdfColors.deepPurple600]),
            borderRadius: pw.BorderRadius.circular(10),
          ),
          child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('NET PAY',
                    style: pw.TextStyle(
                        fontSize: 16,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.white)),
                pw.Text('$cur ${_qar.format(adjustedNet)}',
                    style: pw.TextStyle(
                        fontSize: 22,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.white)),
              ]),
        ),
        pw.SizedBox(height: 12),

        // ── Formula Reference ──
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(
              color: PdfColors.grey50,
              borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('Payroll Formula',
                    style: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.grey600)),
                pw.SizedBox(height: 4),
                pw.Text(
                  'Daily Rate = Monthly Salary ÷ $workingDays working days   |   '
                  'Daily Rate = $cur ${_qar.format(summary.dailyRate)}   |   '
                  'Hourly Rate = $cur ${_qar.format(summary.hourlyRate)}',
                  style:
                      const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
                ),
              ]),
        ),
        pw.SizedBox(height: 8),

        // ── Footer ──
        pw.Divider(),
        pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text('Powered by QORE ERP',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
          pw.Text(
              'Generated: ${DateFormat('MMM dd, yyyy HH:mm').format(TimeUtils.nowQatar())} AST',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey)),
        ]),
      ],
    ));

    await Printing.layoutPdf(
      onLayout: (_) async => pdf.save(),
      name: 'Payslip_${summary.staffName.replaceAll(' ', '_')}_$period.pdf',
    );
  }

  // ─── Bulk Run PDF ────────────────────────────────────────────────────────

  static Future<void> printPayrollRun({
    required PayrollRun run,
    required PayrollConfigService config,
    String branchLabel = 'All Branches',
    String? branchId,
    void Function(double progress, String status)? onProgress,
  }) async {
    if (run.summaries.isEmpty) {
      throw StateError('Cannot generate a payroll run PDF with no staff summaries.');
    }
    onProgress?.call(0.1, 'Loading fonts and branch identity...');
    final pdf = pw.Document();
    pw.Font? regular, bold;
    final fontFallback = <pw.Font>[];
    try {
      regular = await PdfGoogleFonts.robotoRegular();
      bold = await PdfGoogleFonts.robotoBold();
      try {
        final cairo = await PdfGoogleFonts.cairoRegular();
        fontFallback.add(cairo);
      } catch (_) {}
    } catch (_) {
      regular = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
    }

    final branchIdentity =
        await _loadBranchIdentity(branchId, fallbackName: branchLabel);
    Uint8List? logoBytes = branchIdentity.logoBytes;
    logoBytes ??= await _loadFallbackLogo();

    final theme = pw.ThemeData.withFont(
      base: regular,
      bold: bold,
      fontFallback: fontFallback,
    );
    final String period;
    if (run.startDate != null && run.endDate != null) {
      period = '${DateFormat('dd MMM yyyy').format(run.startDate!)} - ${DateFormat('dd MMM yyyy').format(run.endDate!)}';
    } else {
      period = DateFormat('MMMM yyyy').format(DateTime(run.year, run.month));
    }
    // Fallback currency if summaries are empty
    final globalCur = config.getConfigForBranch(null).currency;
    double adjBonusTotal = 0;
    double adjDeductionTotal = 0;
    for (final s in run.summaries) {
      for (final a in run.adjustmentsForStaff(s.staffId)) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0;
        if (a['type'] == 'bonus') {
          adjBonusTotal += amt;
        } else {
          adjDeductionTotal += amt;
        }
      }
    }
    final totalGrossAdjusted = run.totalGrossPay + adjBonusTotal;
    final totalDeductionsAdjusted = run.totalDeductions + adjDeductionTotal;
    final totalAdj = run.adjustedTotalNetPay;
    final fmt = DateFormat('MMM dd, yyyy');

    pw.Widget header(pw.Context ctx) => pw.Column(children: [
          pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                if (logoBytes != null)
                  pw.Image(pw.MemoryImage(logoBytes), width: 50, height: 50)
                else
                  pw.Container(width: 50),
                pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text('Payroll Run — $period',
                          style: pw.TextStyle(
                              fontSize: 16,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.deepPurple)),
                      pw.Text('Branch: $branchLabel',
                          style: const pw.TextStyle(
                              fontSize: 10, color: PdfColors.grey600)),
                      pw.Text('Generated: ${fmt.format(TimeUtils.nowQatar())} AST',
                          style: const pw.TextStyle(
                              fontSize: 9, color: PdfColors.grey)),
                    ]),
              ]),
          pw.Divider(color: PdfColors.deepPurple, thickness: 1.5),
        ]);

    pw.Widget footer(pw.Context ctx) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 8),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Powered by QORE ERP',
                  style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
              pw.Text('Page ${ctx.pageNumber}/${ctx.pagesCount}',
                  style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey)),
            ],
          ),
        );

    // EC-7: Chunked formatting with cooperative yields for large runs
    final tableData = <List<String>>[];
    final totalSummaries = run.summaries.length;
    for (var i = 0; i < totalSummaries; i++) {
      final s = run.summaries[i];
      final cur = s.currency.isNotEmpty ? s.currency : globalCur;
      final adjs = run.adjustmentsForStaff(s.staffId);
      double adjTotal = 0;
      for (final a in adjs) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0;
        adjTotal += (a['type'] == 'bonus') ? amt : -amt;
      }
      final net =
          (s.netPay + adjTotal).clamp(0.0, double.infinity).toDouble();
      tableData.add([
        s.staffName,
        _formatRole(s.staffRole),
        '${s.presentDays}',
        '${s.absentDays}',
        '${s.lateDays}',
        (s.totalOvertimeMinutes / 60).toStringAsFixed(1),
        '$cur ${_qar.format(s.totalGrossEarnings)}',
        '-$cur ${_qar.format(s.totalDeductions)}',
        adjTotal != 0
            ? '${adjTotal > 0 ? '+' : ''}$cur ${_qar.format(adjTotal.abs())}'
            : '-',
        '$cur ${_qar.format(net)}',
      ]);

      if (totalSummaries > 40 && i % 20 == 0) {
        onProgress?.call(
          0.2 + 0.6 * (i / totalSummaries),
          'Formatting staff ${i + 1} of $totalSummaries...',
        );
        await Future.delayed(Duration.zero);
      }
    }

    onProgress?.call(0.85, 'Rendering PDF pages...');

    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      margin: const pw.EdgeInsets.all(36),
      header: header,
      footer: footer,
      build: (ctx) => [
        // KPI Row
        pw.Container(
          padding: const pw.EdgeInsets.all(16),
          decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              borderRadius: pw.BorderRadius.circular(8)),
          child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
              children: [
                _kpi('Staff', '${run.summaries.length}', PdfColors.blue),
                _kpi(
                    'Gross Pay',
                    '$globalCur ${_intFmt.format(totalGrossAdjusted)}',
                    PdfColors.green),
                _kpi(
                    'Deductions',
                    '$globalCur ${_intFmt.format(totalDeductionsAdjusted)}',
                    PdfColors.orange),
                _kpi('Net Pay', '$globalCur ${_intFmt.format(totalAdj)}',
                    PdfColors.deepPurple),
              ]),
        ),
        pw.SizedBox(height: 16),

        // Summary Table
        pw.TableHelper.fromTextArray(
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
              fontSize: 9),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
          cellPadding:
              const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          cellStyle: const pw.TextStyle(fontSize: 8),
          cellAlignment: pw.Alignment.center,
          headers: [
            'Name',
            'Role',
            'Present',
            'Absent',
            'Late',
            'OT Hrs',
            'Gross',
            'Deductions',
            'Adjustments',
            'Net Pay'
          ],
          data: tableData,
        ),
        pw.SizedBox(height: 16),

        // Totals row
        pw.Container(
          padding: const pw.EdgeInsets.all(12),
          decoration: pw.BoxDecoration(
            color: PdfColors.deepPurple50,
            borderRadius: pw.BorderRadius.circular(6),
            border: pw.Border.all(color: PdfColors.deepPurple200),
          ),
          child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.end, children: [
            pw.Text('TOTAL NET PAYROLL: ',
                style: pw.TextStyle(
                    fontSize: 13,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.deepPurple)),
            pw.Text('$globalCur ${_qar.format(totalAdj)}',
                style: pw.TextStyle(
                    fontSize: 16,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.deepPurple900)),
          ]),
        ),
      ],
    ));

    onProgress?.call(0.95, 'Opening print preview...');

    await Printing.layoutPdf(
      onLayout: (_) async => pdf.save(),
      name: 'Payroll_Run_$period.pdf',
    );
    onProgress?.call(1.0, 'Complete');
  }

  // ─── Helpers ─────────────────────────────────────────────────────────────

  static pw.Widget _label(String text) => pw.Text(text,
      style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600));
  static pw.Widget _value(String text, {bool bold = false}) => pw.Text(text,
      style: pw.TextStyle(
          fontSize: 10,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal));

  static pw.Widget _attRow(String label, String value) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(label,
                  style: const pw.TextStyle(
                      fontSize: 9, color: PdfColors.grey700)),
              pw.Text(value,
                  style: pw.TextStyle(
                      fontSize: 9, fontWeight: pw.FontWeight.bold)),
            ]),
      );

  static pw.Widget _payRow(String label, double amount, String cur,
          {bool bold = false}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(label,
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight:
                          bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
              pw.Text('$cur ${_qar.format(amount)}',
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight:
                          bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                      color: PdfColors.green800)),
            ]),
      );

  static pw.Widget _deductRow(String label, double amount, String cur,
          {bool bold = false}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(label,
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight:
                          bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
              pw.Text('-$cur ${_qar.format(amount)}',
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight:
                          bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                      color: PdfColors.red800)),
            ]),
      );

  static pw.Widget _kpi(String label, String value, PdfColor color) =>
      pw.Column(children: [
        pw.Text(value,
            style: pw.TextStyle(
                fontSize: 16, fontWeight: pw.FontWeight.bold, color: color)),
        pw.Text(label,
            style: pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
      ]);

  static Future<Uint8List?> _loadFallbackLogo() async {
    if (_fallbackLogoCache != null) return _fallbackLogoCache;
    for (final path in const ['assets/Qore.JPG', 'assets/placeholder_avatar.png']) {
      try {
        final data = await rootBundle.load(path);
        _fallbackLogoCache = data.buffer.asUint8List();
        return _fallbackLogoCache;
      } catch (_) {}
    }
    return null;
  }

  static Future<_PayrollBranchIdentity> _loadBranchIdentity(
    String? branchId, {
    required String fallbackName,
  }) async {
    final key = (branchId ?? '').trim();
    if (key.isEmpty) {
      return _PayrollBranchIdentity(name: fallbackName);
    }
    if (_branchIdentityCache.containsKey(key)) {
      return _branchIdentityCache[key]!;
    }
    try {
      final snap = await FirebaseFirestore.instance
          .collection('Branch')
          .doc(key)
          .get();
      if (!snap.exists) {
        final identity = _PayrollBranchIdentity(name: fallbackName);
        _branchIdentityCache[key] = identity;
        return identity;
      }
      final data = snap.data() ?? {};
      Uint8List? logoBytes;
      final logoUrl = (data['logoUrl'] ?? '').toString().trim();
      if (logoUrl.startsWith('http')) {
        try {
          final response = await http
              .get(Uri.parse(logoUrl))
              .timeout(const Duration(seconds: 6));
          final contentType = response.headers['content-type'] ?? '';
          if (response.statusCode >= 200 &&
              response.statusCode < 300 &&
              (contentType.contains('png') ||
                  contentType.contains('jpeg') ||
                  contentType.contains('jpg'))) {
            logoBytes = response.bodyBytes;
          }
        } catch (_) {}
      }
      final identity = _PayrollBranchIdentity(
        name: (data['name'] ?? fallbackName).toString(),
        logoBytes: logoBytes,
      );
      _branchIdentityCache[key] = identity;
      return identity;
    } catch (_) {
      final identity = _PayrollBranchIdentity(name: fallbackName);
      _branchIdentityCache[key] = identity;
      return identity;
    }
  }

  static String _formatRole(String role) {
    switch (role.toLowerCase().replaceAll('_', '').replaceAll(' ', '')) {
      case 'superadmin':
        return 'Super Admin';
      case 'branchadmin':
        return 'Branch Admin';
      case 'manager':
        return 'Manager';
      case 'driver':
        return 'Driver';
      case 'server':
        return 'Server';
      default:
        return role.isEmpty ? 'Staff' : role;
    }
  }
}

class _PayrollBranchIdentity {
  final String name;
  final Uint8List? logoBytes;

  const _PayrollBranchIdentity({
    required this.name,
    this.logoBytes,
  });
}
