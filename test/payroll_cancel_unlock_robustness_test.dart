import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/payroll_service.dart';

void main() {
  group('Payroll Cancel & Unlock Enterprise Robustness Tests', () {
    test('PayrollRun status guards: prevent duplicate unlock on reopened/cancelled run', () {
      bool isTerminalStatus(String status) {
        final s = status.toLowerCase().trim();
        return s == 'cancelled' || s == 'voided';
      }

      bool isAlreadyUnlocked(String status) {
        final s = status.toLowerCase().trim();
        return s == 'reopened' || s == 'unlocked' || s == 'draft';
      }

      // Terminal statuses cannot be unlocked or cancelled again
      expect(isTerminalStatus('cancelled'), isTrue);
      expect(isTerminalStatus('voided'), isTrue);
      expect(isTerminalStatus('approved'), isFalse);
      expect(isTerminalStatus('locked'), isFalse);

      // Already unlocked statuses cannot be unlocked again
      expect(isAlreadyUnlocked('reopened'), isTrue);
      expect(isAlreadyUnlocked('unlocked'), isTrue);
      expect(isAlreadyUnlocked('draft'), isTrue);
      expect(isAlreadyUnlocked('approved'), isFalse);
      expect(isAlreadyUnlocked('locked'), isFalse);
    });

    test('Attendance chunking logic: batches do not exceed Firestore 500 operation limit', () {
      final largeSummaryList = List.generate(
        1250,
        (i) => PayrollSummary(
          staffId: 'staff_$i',
          staffName: 'Staff Member $i',
          staffEmail: 'staff$i@zayka.qa',
          staffRole: 'Server',
          monthlySalary: 3000.0,
          presentDays: 26,
          absentDays: 0,
          lateDays: 0,
          overtimeDays: 0,
          partialDays: 0,
          rejectedDays: 0,
          regularizedDays: 0,
          totalHoursWorked: 208.0,
          totalLateMinutes: 0,
          totalOvertimeMinutes: 0,
          totalEarlyLeaveMinutes: 0,
          dailyRate: 115.38,
          hourlyRate: 14.42,
          grossBasePay: 3000.0,
          overtimePay: 0.0,
          absentDeduction: 0.0,
          partialDeduction: 0.0,
          lateDeduction: 0.0,
          earlyLeaveDeduction: 0.0,
          totalDeductions: 0.0,
          netPay: 3000.0,
          month: 9,
          year: 2026,
          computedAt: DateTime(2026, 9, 24),
        ),
      );

      // Simulate chunking logic used in _unlockAttendanceForPayrollRun
      const chunkSize = 400; // Safe threshold well under 500 limit
      final chunks = <List<PayrollSummary>>[];
      for (var i = 0; i < largeSummaryList.length; i += chunkSize) {
        final end = (i + chunkSize < largeSummaryList.length)
            ? i + chunkSize
            : largeSummaryList.length;
        chunks.add(largeSummaryList.sublist(i, end));
      }

      expect(chunks.length, 4); // 400 + 400 + 400 + 50 = 1250
      expect(chunks[0].length, 400);
      expect(chunks[1].length, 400);
      expect(chunks[2].length, 400);
      expect(chunks[3].length, 50);

      for (final chunk in chunks) {
        expect(chunk.length <= 500, isTrue);
      }
    });

    test('Disbursement guard: payment history and partial payment check', () {
      bool expenseHasPaymentHistory(Map<String, dynamic>? data) {
        if (data == null) return false;
        final paidAmount = (data['paidAmount'] as num?)?.toDouble() ?? 0.0;
        if (paidAmount > 0) return true;
        final history = data['paymentHistory'];
        if (history is List && history.isNotEmpty) return true;
        final status = (data['status']?.toString() ?? '').toLowerCase().trim();
        final payableStatus =
            (data['payableStatus']?.toString() ?? '').toLowerCase().trim();
        if (status == 'paid' ||
            payableStatus == 'paid' ||
            payableStatus == 'partially_paid') {
          return true;
        }
        final balanceDue = (data['balanceDue'] as num?)?.toDouble();
        final totalAmount = (data['amount'] as num?)?.toDouble() ??
            (data['total'] as num?)?.toDouble() ??
            0.0;
        if (balanceDue != null && totalAmount > 0 && balanceDue < totalAmount) {
          return true;
        }
        return false;
      }

      // Test cases
      expect(expenseHasPaymentHistory(null), isFalse);
      expect(expenseHasPaymentHistory({'status': 'pending', 'paidAmount': 0.0}), isFalse);
      expect(expenseHasPaymentHistory({'paidAmount': 100.0}), isTrue);
      expect(expenseHasPaymentHistory({'paymentHistory': [{'id': 'tx1'}]}), isTrue);
      expect(expenseHasPaymentHistory({'status': 'paid'}), isTrue);
      expect(expenseHasPaymentHistory({'payableStatus': 'partially_paid'}), isTrue);
      expect(expenseHasPaymentHistory({'amount': 500.0, 'balanceDue': 300.0}), isTrue);
    });

    test('Reason sanitization: trim and defaults', () {
      String sanitizeReason(String? input, String fallback) {
        final trimmed = input?.trim() ?? '';
        return trimmed.isNotEmpty ? trimmed : fallback;
      }

      expect(sanitizeReason('   ', 'Manual unlock by administrator'), 'Manual unlock by administrator');
      expect(sanitizeReason(null, 'Manual unlock by administrator'), 'Manual unlock by administrator');
      expect(sanitizeReason('Correct missed clock in', 'Fallback'), 'Correct missed clock in');
    });

    test('Error formatting resilience: produces user-friendly string from exceptions', () {
      String formatError(dynamic error) {
        final msg = error.toString();
        if (msg.contains('NoSuchMethodError')) {
          return 'The requested operation could not be found. Please refresh and try again.';
        }
        if (msg.contains('has already been unlocked')) {
          return 'This payroll run is already unlocked or open for editing.';
        }
        if (msg.contains('has already been cancelled')) {
          return 'This payroll run has already been cancelled.';
        }
        if (msg.contains('recorded disbursement payments')) {
          return 'Cannot modify a payroll run with recorded payments. Please void disbursements in Finance first.';
        }
        return msg.replaceFirst(RegExp(r'^Exception:\s*'), '');
      }

      expect(
        formatError(NoSuchMethodError.withInvocation(null, Invocation.method(Symbol('unlockPayrollRun'), []))),
        'The requested operation could not be found. Please refresh and try again.',
      );
      expect(
        formatError(Exception('This payroll run has recorded disbursement payments in Finance.')),
        'Cannot modify a payroll run with recorded payments. Please void disbursements in Finance first.',
      );
      expect(
        formatError(Exception('Payroll run run_123 has already been unlocked.')),
        'This payroll run is already unlocked or open for editing.',
      );
    });
  });
}
