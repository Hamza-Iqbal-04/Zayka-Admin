import 'dart:convert';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'payroll_service.dart';

/// Qatar Wage Protection System (WPS) & Salary Information File (SIF) Service
///
/// Implements statutory electronic salary file generation mandated by the
/// State of Qatar Ministry of Administrative Development, Labour and Social Affairs (MADLSA)
/// and the Qatar Central Bank (QCB) under Qatar Labor Law Article 66 (Law No. 1 of 2015).
class PayrollWpsService {
  /// Default Qatar Bank BIC codes
  static const Map<String, String> qatarBanks = {
    'QNB (Qatar National Bank)': 'QNBAQAQA',
    'CBQ (Commercial Bank of Qatar)': 'CBQAQAQA',
    'Doha Bank': 'DOHBQAQA',
    'QIB (Qatar Islamic Bank)': 'QISBQAQA',
    'Masraf Al Rayan': 'MARKQAQA',
    'Ahlibank': 'AHLBQAQA',
    'Dukhan Bank': 'BARQQAQA',
    'Qatar International Islamic Bank (QIIB)': 'QIIBQAQA',
    'Arab Bank Qatar': 'ARABQAQA',
    'HSBC Qatar': 'BBMEQAQA',
    'Standard Chartered Qatar': 'SCBLQAQA',
  };

  /// Generates the official MADLSA/QCB SIF (Salary Information File) format string.
  ///
  /// Format:
  /// Header (EDR): `EDR,<EstID>,<PayerBIC>,<PayerIBAN>,<YearMonth>,<TotalSalary>,<StaffCount>,<Timestamp>`
  /// Detail (SDR): `SDR,<QID>,<StaffName>,<StaffBIC>,<StaffIBAN>,<Freq>,<Days>,<NetPay>,<BasicPay>,<OTPay>,<Deductions>,<Status>`
  static String generateWpsSifContent({
    required PayrollRun run,
    required String employerEstId,
    required String payerBankBic,
    required String payerIban,
    String? payerName,
  }) {
    final cleanEstId = employerEstId.trim().replaceAll(',', '');
    final cleanBic = payerBankBic.trim().toUpperCase().replaceAll(',', '');
    final cleanIban = payerIban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', '');

    final periodDate = run.startDate ?? DateTime(run.year, run.month, 1);
    final yearMonth = DateFormat('yyyy-MM').format(periodDate);
    final timestamp = DateFormat('yyyy-MM-ddTHH:mm:ss').format(DateTime.now());

    final validation = validateWpsReadiness(run);
    if (!validation.isValid) {
      throw FormatException(
        'Cannot generate Qatar WPS SIF file. Statutory validation errors detected:\n${validation.errors.join("\n")}',
      );
    }

    final summaries = run.summaries;
    final totalSalaries = summaries.fold<double>(0.0, (sum, s) => sum + s.netPay);
    final totalStaff = summaries.length;

    final buffer = StringBuffer();

    // 1. Employer Detail Record (EDR) Header
    buffer.write('EDR,');
    buffer.write('$cleanEstId,');
    buffer.write('$cleanBic,');
    buffer.write('$cleanIban,');
    buffer.write('$yearMonth,');
    buffer.write('${totalSalaries.toStringAsFixed(2)},');
    buffer.write('$totalStaff,');
    buffer.writeln(timestamp);

    // 2. Salary Detail Records (SDR)
    for (final s in summaries) {
      final qid = s.qid.trim().replaceAll(',', '');
      final name = _sanitizeWpsName(s.staffName);
      final staffBic = s.bankName.trim().isNotEmpty
          ? s.bankName.trim().toUpperCase().replaceAll(',', '')
          : cleanBic;
      final staffIban = s.iban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', '');
      final workingDays = s.presentDays > 0 ? s.presentDays : 26;
      final status = (run.status.toLowerCase().trim() == 'paid' || run.status.toLowerCase().trim() == 'approved') ? 'PAID' : 'PENDING';

      buffer.write('SDR,');
      buffer.write('$qid,');
      buffer.write('$name,');
      buffer.write('$staffBic,');
      buffer.write('$staffIban,');
      buffer.write('M,'); // Monthly salary frequency
      buffer.write('$workingDays,');
      buffer.write('${s.netPay.toStringAsFixed(2)},');
      buffer.write('${s.grossBasePay.toStringAsFixed(2)},');
      buffer.write('${s.overtimePay.toStringAsFixed(2)},');
      buffer.write('${s.totalDeductions.toStringAsFixed(2)},');
      buffer.writeln(status);
    }

    return buffer.toString();
  }

  /// Generates a human-readable CSV formatted version of the Qatar WPS payroll data.
  static String generateWpsCsvContent({
    required PayrollRun run,
    required String employerEstId,
    required String payerBankBic,
    required String payerIban,
  }) {
    final cleanEstId = employerEstId.trim().replaceAll(',', '');
    final cleanBic = payerBankBic.trim().toUpperCase().replaceAll(',', '');
    final cleanIban = payerIban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', '');

    final periodDate = run.startDate ?? DateTime(run.year, run.month, 1);
    final yearMonth = DateFormat('yyyy-MM').format(periodDate);

    final validation = validateWpsReadiness(run);
    if (!validation.isValid) {
      throw FormatException(
        'Cannot generate Qatar WPS CSV file. Statutory validation errors detected:\n${validation.errors.join("\n")}',
      );
    }

    final buffer = StringBuffer();
    buffer.writeln(
      'Record Type,Employer Establishment ID,Payer Bank BIC,Payer IBAN,Salary Month,Employee QID,Employee Name,Staff Bank BIC,Staff IBAN,Frequency,Working Days,Basic Salary (QAR),Overtime (QAR),Allowances (QAR),Deductions (QAR),Net Salary (QAR),Status',
    );

    for (final s in run.summaries) {
      final qid = s.qid.trim().replaceAll(',', '');
      final name = _sanitizeWpsName(s.staffName);
      final staffBic = s.bankName.trim().isNotEmpty
          ? s.bankName.trim().toUpperCase().replaceAll(',', '')
          : cleanBic;
      final staffIban = s.iban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', '');
      final workingDays = s.presentDays > 0 ? s.presentDays : 26;
      final allowances = s.totalAllowancePay;
      final status = (run.status.toLowerCase().trim() == 'paid' || run.status.toLowerCase().trim() == 'approved') ? 'PAID' : 'PENDING';

      buffer.writeln(
        'SDR,$cleanEstId,$cleanBic,$cleanIban,$yearMonth,$qid,"$name",$staffBic,$staffIban,M,$workingDays,${s.grossBasePay.toStringAsFixed(2)},${s.overtimePay.toStringAsFixed(2)},${allowances.toStringAsFixed(2)},${s.totalDeductions.toStringAsFixed(2)},${s.netPay.toStringAsFixed(2)},$status',
      );
    }

    return buffer.toString();
  }

  /// Sanitizes employee names for bank WPS files (removes commas, special symbols).
  static String _sanitizeWpsName(String raw) {
    if (raw.trim().isEmpty) return 'Employee';
    return raw
        .replaceAll(',', ' ')
        .replaceAll('"', '')
        .replaceAll("'", '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Exports and triggers a browser / device file download for the Qatar WPS SIF or CSV.
  static Future<bool> exportWpsFile({
    required BuildContext context,
    required PayrollRun run,
    required String employerEstId,
    required String payerBankBic,
    required String payerIban,
    bool asSif = true,
  }) async {
    try {
      final periodDate = run.startDate ?? DateTime(run.year, run.month, 1);
      final monthStr = DateFormat('yyyyMM').format(periodDate);
      final estPrefix = employerEstId.trim().isNotEmpty
          ? employerEstId.trim()
          : 'EST';
      final extension = asSif ? 'sif' : 'csv';
      final fileName = 'WPS_${estPrefix}_$monthStr.$extension';

      final content = asSif
          ? generateWpsSifContent(
              run: run,
              employerEstId: employerEstId,
              payerBankBic: payerBankBic,
              payerIban: payerIban,
            )
          : generateWpsCsvContent(
              run: run,
              employerEstId: employerEstId,
              payerBankBic: payerBankBic,
              payerIban: payerIban,
            );

      final bytes = Uint8List.fromList(utf8.encode(content));

      await FileSaver.instance.saveFile(
        name: fileName,
        bytes: bytes,
        mimeType: asSif ? MimeType.other : MimeType.csv,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Qatar WPS SIF file exported successfully: $fileName',
            ),
            backgroundColor: const Color(0xFF22C55E),
          ),
        );
      }
      return true;
    } catch (e) {
      debugPrint('⚠️ [PayrollWpsService] Export failed: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to export WPS file: $e'),
            backgroundColor: const Color(0xFFEF4444),
          ),
        );
      }
      return false;
    }
  }

  /// Validates staff profiles in a payroll run for statutory Qatar WPS readiness.
  /// Checks for valid 11-digit Qatar ID (QID) and standard 29-character Qatar IBAN.
  static WpsValidationResult validateWpsReadiness(PayrollRun run) {
    final errors = <String>[];
    final warnings = <String>[];
    final qidRegex = RegExp(r'^\d{11}$');

    for (final s in run.summaries) {
      final name = s.staffName.isNotEmpty ? s.staffName : s.staffId;
      final qid = s.qid.trim();
      if (qid.isEmpty) {
        errors.add('$name: Missing 11-digit Qatar ID (QID). Required for bank WPS file processing.');
      } else if (!qidRegex.hasMatch(qid)) {
        errors.add('$name: Invalid Qatar ID "$qid". Must be exactly 11 numeric digits.');
      }

      final iban = s.iban.replaceAll(' ', '').toUpperCase();
      if (iban.isEmpty) {
        warnings.add('$name: Missing IBAN. File will use placeholder, which local clearing banks may reject.');
      } else if (!iban.startsWith('QA') || iban.length != 29) {
        warnings.add('$name: Non-standard Qatar IBAN format "$iban" (standard format: QA followed by 27 alphanumeric characters).');
      }

      if (s.netPay < 0.0) {
        errors.add('$name: Negative net salary (${s.netPay.toStringAsFixed(2)}). Deductions cannot exceed gross salary for WPS processing.');
      } else if (s.netPay == 0.0) {
        warnings.add('$name: Net salary is 0.00. Qatar Central Bank clearing may reject zero-value payment records.');
      }
    }

    return WpsValidationResult(
      isValid: errors.isEmpty,
      errors: errors,
      warnings: warnings,
    );
  }
}

/// Result of statutory Qatar WPS data quality verification
class WpsValidationResult {
  final bool isValid;
  final List<String> errors;
  final List<String> warnings;

  const WpsValidationResult({
    required this.isValid,
    required this.errors,
    required this.warnings,
  });
}

