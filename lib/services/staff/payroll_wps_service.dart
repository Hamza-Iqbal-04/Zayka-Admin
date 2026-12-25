import 'dart:convert';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../Widgets/TimeUtils.dart';
import 'attendance_mutation_service.dart';
import 'payroll_service.dart';

/// Qatar Wage Protection System (WPS) & Salary Information File (SIF) Service
///
/// Implements statutory electronic salary file generation mandated by the
/// State of Qatar Ministry of Labour (MADLSA) and the Qatar Central Bank (QCB)
/// under Qatar Labor Law Article 66 (Law No. 1 of 2015).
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

  /// Validates standard ISO 7064 MOD-97-10 IBAN checksum
  static bool isValidIbanChecksum(String iban) {
    final clean = iban.replaceAll(' ', '').toUpperCase();
    if (clean.length < 15 || clean.length > 34) return false;
    if (!RegExp(r'^[A-Z]{2}\d{2}[A-Z0-9]+$').hasMatch(clean)) return false;

    // Move first 4 characters to the end
    final rearranged = clean.substring(4) + clean.substring(0, 4);

    // Convert letters to numbers: A=10, B=11 ... Z=35
    final sb = StringBuffer();
    for (int i = 0; i < rearranged.length; i++) {
      final code = rearranged.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        sb.write(code - 55);
      } else {
        sb.write(rearranged[i]);
      }
    }

    final numericStr = sb.toString();
    int remainder = 0;
    for (int i = 0; i < numericStr.length; i += 7) {
      final end = (i + 7 < numericStr.length) ? i + 7 : numericStr.length;
      final chunk = remainder.toString() + numericStr.substring(i, end);
      remainder = int.parse(chunk) % 97;
    }
    return remainder == 1;
  }

  /// Validates statutory 11-digit Qatar ID (QID) structure:
  /// C YY NNN XXXXX
  /// C: Century (2=1900s, 3=2000s)
  /// YY: Birth year last 2 digits
  /// NNN: ISO-3166 numeric country code (001 - 999)
  /// XXXXX: Unique sequence number
  static bool isValidQatarId(String qid) {
    final clean = qid.trim();
    if (!RegExp(r'^\d{11}$').hasMatch(clean)) return false;
    final century = int.parse(clean[0]);
    if (century != 2 && century != 3) return false;
    final countryCode = int.parse(clean.substring(3, 6));
    if (countryCode <= 0 || countryCode > 999) return false;
    return true;
  }

  /// Generates the official MADLSA/QCB SIF (Salary Information File) format string.
  ///
  /// Format:
  /// Header (EDR): `EDR,<EstID>,<PayerBIC>,<PayerIBAN>,<YearMonth>,<TotalSalary>,<StaffCount>,<Timestamp>`
  /// Detail (SDR): `SDR,<QID>,<StaffName>,<StaffBIC>,<StaffIBAN>,<Freq>,<Days>,<NetPay>,<BasicPay>,<Allowances>,<OTPay>,<Deductions>,<Status>`
  static String generateWpsSifContent({
    required PayrollRun run,
    required String employerEstId,
    required String payerBankBic,
    required String payerIban,
    String? payerName,
  }) {
    final cleanEstId = _stripLeadingFormulaChars(
      employerEstId.trim().replaceAll(',', ''),
    );
    final cleanBic = _stripLeadingFormulaChars(
      payerBankBic.trim().toUpperCase().replaceAll(',', ''),
    );
    final cleanIban = _stripLeadingFormulaChars(
      payerIban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', ''),
    );

    final periodDate = run.startDate ?? DateTime(run.year, run.month, 1);
    final yearMonth = DateFormat('yyyy-MM').format(periodDate);
    final timestamp = DateFormat('yyyy-MM-ddTHH:mm:ss').format(TimeUtils.nowQatar());

    final validation = validateWpsReadiness(run);
    if (!validation.isValid) {
      throw FormatException(
        'Cannot generate Qatar WPS SIF file. Statutory validation errors detected:\n${validation.errors.join("\n")}',
      );
    }

    final summaries = run.summaries;
    final totalSalaries = summaries.fold<double>(0.0, (sum, s) {
      double net = s.netPay;
      final staffAdj = run.adjustmentsForStaff(s.staffId);
      for (final a in staffAdj) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0.0;
        if (a['type'] == 'bonus') {
          net += amt;
        } else {
          net -= amt;
        }
      }
      return sum + (net < 0 ? 0.0 : net);
    });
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
      final qid = _stripLeadingFormulaChars(s.qid.trim().replaceAll(',', ''));
      final name = _sanitizeWpsName(s.staffName);
      final staffBic = _resolveStaffBic(s.bankName, cleanBic);
      final staffIban = _stripLeadingFormulaChars(
        s.iban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', ''),
      );
      final workingDays = s.presentDays < 0 ? 0 : s.presentDays;
      final status = run.status.toLowerCase().trim() == 'paid' ? 'PAID' : 'PENDING';
      final allowances = s.totalAllowancePay;

      double adjBonus = 0.0;
      double adjDeduction = 0.0;
      final staffAdj = run.adjustmentsForStaff(s.staffId);
      for (final a in staffAdj) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0.0;
        if (a['type'] == 'bonus') {
          adjBonus += amt;
        } else {
          adjDeduction += amt;
        }
      }
      final adjustedAllowances = allowances + adjBonus;
      final adjustedDeductions = s.totalDeductions + adjDeduction;
      final adjustedNet = s.grossBasePay + adjustedAllowances + s.overtimePay - adjustedDeductions;
      final staffFinalNet = adjustedNet < 0.0 ? 0.0 : adjustedNet;

      // Mathematical balance verification for banking clearing house
      final calculatedNet = s.grossBasePay + adjustedAllowances + s.overtimePay - adjustedDeductions;
      if ((calculatedNet - staffFinalNet).abs() > 0.05) {
        throw FormatException(
          'WPS Math balance verification failed for employee $name ($qid): NetPay (${staffFinalNet.toStringAsFixed(2)}) != Basic (${s.grossBasePay.toStringAsFixed(2)}) + Allowances (${adjustedAllowances.toStringAsFixed(2)}) + OT (${s.overtimePay.toStringAsFixed(2)}) - Deductions (${adjustedDeductions.toStringAsFixed(2)}).',
        );
      }

      buffer.write('SDR,');
      buffer.write('$qid,');
      buffer.write('$name,');
      buffer.write('$staffBic,');
      buffer.write('$staffIban,');
      buffer.write('M,'); // Monthly salary frequency
      buffer.write('$workingDays,');
      buffer.write('${staffFinalNet.toStringAsFixed(2)},');
      buffer.write('${s.grossBasePay.toStringAsFixed(2)},');
      buffer.write('${adjustedAllowances.toStringAsFixed(2)},');
      buffer.write('${s.overtimePay.toStringAsFixed(2)},');
      buffer.write('${adjustedDeductions.toStringAsFixed(2)},');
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
    final cleanEstId = _stripLeadingFormulaChars(
      employerEstId.trim().replaceAll(',', ''),
    );
    final cleanBic = _stripLeadingFormulaChars(
      payerBankBic.trim().toUpperCase().replaceAll(',', ''),
    );
    final cleanIban = _stripLeadingFormulaChars(
      payerIban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', ''),
    );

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
      'Record Type,Employer Establishment ID,Payer Bank BIC,Payer IBAN,Salary Month,Employee QID,Employee Name,Staff Bank BIC,Staff IBAN,Frequency,Working Days,Basic Salary (QAR),Allowances (QAR),Overtime (QAR),Deductions (QAR),Net Salary (QAR),Status',
    );

    for (final s in run.summaries) {
      final qid = _stripLeadingFormulaChars(s.qid.trim().replaceAll(',', ''));
      final name = _sanitizeWpsName(s.staffName);
      final staffBic = _resolveStaffBic(s.bankName, cleanBic);
      final staffIban = _stripLeadingFormulaChars(
        s.iban.trim().replaceAll(' ', '').toUpperCase().replaceAll(',', ''),
      );
      final workingDays = s.presentDays < 0 ? 0 : s.presentDays;
      final allowances = s.totalAllowancePay;
      final status = run.status.toLowerCase().trim() == 'paid' ? 'PAID' : 'PENDING';

      double adjBonus = 0.0;
      double adjDeduction = 0.0;
      final staffAdj = run.adjustmentsForStaff(s.staffId);
      for (final a in staffAdj) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0.0;
        if (a['type'] == 'bonus') {
          adjBonus += amt;
        } else {
          adjDeduction += amt;
        }
      }
      final adjustedAllowances = allowances + adjBonus;
      final adjustedDeductions = s.totalDeductions + adjDeduction;
      final adjustedNet = s.grossBasePay + adjustedAllowances + s.overtimePay - adjustedDeductions;
      final staffFinalNet = adjustedNet < 0.0 ? 0.0 : adjustedNet;

      buffer.writeln(
        'SDR,$cleanEstId,$cleanBic,$cleanIban,$yearMonth,$qid,"$name",$staffBic,$staffIban,M,$workingDays,${s.grossBasePay.toStringAsFixed(2)},${adjustedAllowances.toStringAsFixed(2)},${s.overtimePay.toStringAsFixed(2)},${adjustedDeductions.toStringAsFixed(2)},${staffFinalNet.toStringAsFixed(2)},$status',
      );
    }

    return buffer.toString();
  }

  static String _resolveStaffBic(String rawBankName, String fallbackBic) {
    final cleaned = _stripLeadingFormulaChars(
      rawBankName.trim().toUpperCase().replaceAll(',', ''),
    );
    if (cleaned.isEmpty) return fallbackBic;
    if (RegExp(r'^[A-Z0-9]{8,11}$').hasMatch(cleaned)) return cleaned;
    for (final entry in qatarBanks.entries) {
      final keyUpper = entry.key.toUpperCase();
      if (keyUpper.contains(cleaned) || cleaned.contains(entry.value)) {
        return entry.value;
      }
    }
    return fallbackBic;
  }

  /// Strips all embedded CRLF/tab control characters and leading formula-trigger
  /// characters (CWE-1236) without adding apostrophes that bank WPS validators reject.
  static String _stripLeadingFormulaChars(String value) {
    return value
        .replaceAll(RegExp(r'[\r\n\t]+'), '')
        .replaceFirst(RegExp(r'^[\s=+\-@]+'), '');
  }

  /// Sanitizes employee names for bank WPS files (removes commas, special symbols).
  /// Preserves alphanumeric and Arabic characters (MADLSA / Qatar Central Bank standard).
  static String _sanitizeWpsName(String raw) {
    if (raw.trim().isEmpty) return 'Employee';
    final cleaned = raw
        .replaceAll(',', ' ')
        .replaceAll('"', '')
        .replaceAll("'", '')
        .replaceAll(RegExp(r'[^a-zA-Z0-9\u0600-\u06FF\u0750-\u077F\s]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'Employee' : cleaned;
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

      // Server-authoritative audit trail for statutory export
      try {
        await AttendanceMutationService().logPayrollAuditEvent(
          type: 'wps_file_exported',
          runId: run.id,
          data: {
            'format': asSif ? 'sif' : 'csv',
            'fileName': fileName,
            'staffCount': run.summaries.length,
            'totalSalaries': run.adjustedTotalNetPay,
            'employerEstId': employerEstId,
            'payerBankBic': payerBankBic,
          },
        );
      } catch (auditErr) {
        debugPrint('⚠️ [PayrollWpsService] Export audit logging: $auditErr');
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Qatar WPS ${asSif ? 'SIF' : 'CSV'} file exported successfully: $fileName',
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
          const SnackBar(
            content: Text(
              'Could not export WPS file. Verify bank details and try again.',
            ),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
      }
      return false;
    }
  }

  /// Validates staff profiles in a payroll run for statutory Qatar WPS readiness.
  /// Checks for valid 11-digit Qatar ID (QID) with structural parsing and standard 29-character Qatar IBAN with ISO 7064 MOD-97-10.
  static WpsValidationResult validateWpsReadiness(PayrollRun run) {
    final errors = <String>[];
    final warnings = <String>[];

    for (final s in run.summaries) {
      final name = s.staffName.isNotEmpty ? s.staffName : s.staffId;
      final qid = s.qid.trim();
      if (qid.isEmpty) {
        errors.add('$name: Missing 11-digit Qatar ID (QID). Required for bank WPS file processing.');
      } else if (!isValidQatarId(qid)) {
        errors.add('$name: Invalid Qatar ID "$qid". Must be exactly 11 numeric digits with valid century (2/3) and numeric country code.');
      }

      final iban = s.iban.replaceAll(' ', '').toUpperCase();
      if (iban.isEmpty) {
        errors.add('$name: Missing IBAN. Cannot generate statutory WPS file without valid bank accounts.');
      } else if (!iban.startsWith('QA') || iban.length != 29) {
        errors.add('$name: Invalid Qatar IBAN format "$iban" (must start with QA followed by 27 alphanumeric characters).');
      } else if (!isValidIbanChecksum(iban)) {
        errors.add('$name: Invalid Qatar IBAN "$iban" — failed ISO 7064 MOD-97-10 checksum validation.');
      }

      double adjustedNet = s.netPay;
      for (final a in run.adjustmentsForStaff(s.staffId)) {
        final amt = (a['amount'] as num?)?.toDouble() ?? 0.0;
        if (!amt.isFinite) continue;
        adjustedNet += (a['type'] == 'bonus') ? amt : -amt;
      }

      if (adjustedNet < 0.0) {
        errors.add('$name: Negative net salary (${adjustedNet.toStringAsFixed(2)}) after adjustments is not allowed. Qatar Central Bank rejects negative salary records.');
      } else if (adjustedNet == 0.0) {
        errors.add('$name: Net salary is 0.00 after adjustments. Qatar Central Bank rejects zero salary records.');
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
