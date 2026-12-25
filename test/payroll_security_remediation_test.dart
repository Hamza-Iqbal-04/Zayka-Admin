// ignore_for_file: subtype_of_sealed_class, unused_field, unnecessary_cast, unnecessary_no_such_method
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/ConnectionUtils.dart';
import 'package:mdd/services/core/app_feature_service.dart';
import 'package:mdd/services/staff/payroll_config_service.dart';
import 'package:mdd/services/staff/payroll_service.dart';
import 'package:mdd/services/staff/payroll_wps_service.dart';

// =============================================================================
// Lightweight In-Memory Firestore Mocks
// =============================================================================

class DummyFirestore implements FirebaseFirestore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeDocumentSnapshot implements DocumentSnapshot<Map<String, dynamic>> {
  final String _id;
  final Map<String, dynamic>? _data;
  final List<Map<String, dynamic>> _parentList;
  FakeDocumentSnapshot(this._id, this._data, [List<Map<String, dynamic>>? parentList])
      : _parentList = parentList ?? [];

  @override
  String get id => _id;

  @override
  Map<String, dynamic>? data() => _data;

  @override
  bool get exists => _data != null;

  @override
  DocumentReference<Map<String, dynamic>> get reference =>
      FakeDocumentReference(_id, _data, _parentList);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeQuerySnapshot implements QuerySnapshot<Map<String, dynamic>> {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _docs;
  FakeQuerySnapshot(this._docs);

  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => _docs;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeQueryDocumentSnapshot extends FakeDocumentSnapshot
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  FakeQueryDocumentSnapshot(super.id, super.data, [super.parentList]);

  @override
  Map<String, dynamic> data() => _data ?? <String, dynamic>{};
}

class FakeQuery implements Query<Map<String, dynamic>> {
  final List<Map<String, dynamic>> _dataList;
  FakeQuery(this._dataList);

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    return FakeQuerySnapshot(
      _dataList
          .map((d) => FakeQueryDocumentSnapshot(d['id'] ?? d['__docId'] ?? '', d, _dataList))
          .toList(),
    );
  }

  @override
  Query<Map<String, dynamic>> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) {
    final filtered = _dataList.where((d) {
      if (field == 'payrollRunId' && isEqualTo != null) {
        return d['payrollRunId'] == isEqualTo;
      }
      if (field == 'branchIds') {
        final branches = List<String>.from(d['branchIds'] ?? []);
        if (arrayContainsAny != null) {
          return branches.any(arrayContainsAny.contains);
        }
      }
      if (field == 'staffId' && isEqualTo != null) {
        return d['staffId'] == isEqualTo;
      }
      return true;
    }).toList();
    return FakeQuery(filtered);
  }

  @override
  Query<Map<String, dynamic>> limit(int limit) => this;

  @override
  Query<Map<String, dynamic>> orderBy(Object field, {bool descending = false}) => this;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeCollectionReference extends FakeQuery
    implements CollectionReference<Map<String, dynamic>> {
  FakeCollectionReference(super.dataList);

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) {
    final docId = path ?? '';
    final existing = _dataList.firstWhere(
      (d) => (d['id'] ?? d['__docId']) == docId,
      orElse: () => <String, dynamic>{},
    );
    return FakeDocumentReference(docId, existing.isEmpty ? null : existing, _dataList);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeDocumentReference implements DocumentReference<Map<String, dynamic>> {
  final String _id;
  final Map<String, dynamic> _data;
  final List<Map<String, dynamic>> _parentList;

  FakeDocumentReference(this._id, Map<String, dynamic>? initialData, this._parentList)
      : _data = initialData != null ? Map<String, dynamic>.from(initialData) : <String, dynamic>{} {
    if (initialData != null) {
      final idx = _parentList.indexWhere((d) => (d['id'] ?? d['__docId']) == _id);
      if (idx != -1) {
        _parentList[idx] = _data;
      }
    }
  }

  @override
  String get id => _id;

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    if (_data.isEmpty) {
      return FakeDocumentSnapshot(_id, null, _parentList);
    }
    return FakeDocumentSnapshot(_id, _data, _parentList);
  }

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async {
    updateData(data);
  }

  @override
  Future<void> update(Map<Object, Object?> data) async {
    updateData(Map<String, dynamic>.from(data));
  }

  void updateData(Map<String, dynamic> newData) {
    if (_data.isEmpty) {
      _data['id'] = _id;
      _data['__docId'] = _id;
      _parentList.add(_data);
    }
    newData.forEach((k, v) {
      _data[k] = v;
    });
    final idx = _parentList.indexWhere((d) => (d['id'] ?? d['__docId']) == _id);
    if (idx != -1) {
      _parentList[idx] = _data;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeTransaction implements Transaction {
  final FakeFirestore _db;
  FakeTransaction(this._db);

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(DocumentReference<T> documentReference) async {
    final snap = await documentReference.get();
    return snap as DocumentSnapshot<T>;
  }

  @override
  Transaction set<T>(DocumentReference<T> documentReference, T data, [SetOptions? options]) {
    final ref = documentReference as FakeDocumentReference;
    ref.updateData(data as Map<String, dynamic>);
    return this;
  }

  @override
  Transaction update(DocumentReference documentReference, Map<String, dynamic> data) {
    final ref = documentReference as FakeDocumentReference;
    ref.updateData(data);
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeWriteBatch implements WriteBatch {
  final FakeFirestore _db;
  FakeWriteBatch(this._db);

  @override
  void set<T>(DocumentReference<T> documentReference, T data, [SetOptions? options]) {
    final ref = documentReference as FakeDocumentReference;
    ref.updateData(data as Map<String, dynamic>);
  }

  @override
  void update(DocumentReference documentReference, Map<String, dynamic> data) {
    final ref = documentReference as FakeDocumentReference;
    ref.updateData(data);
  }

  @override
  Future<void> commit() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeFirestore implements FirebaseFirestore {
  final Map<String, List<Map<String, dynamic>>> dbData;
  FakeFirestore(this.dbData);

  @override
  CollectionReference<Map<String, dynamic>> collection(String collectionPath) {
    return FakeCollectionReference(dbData[collectionPath] ??= []);
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final transaction = FakeTransaction(this);
    return await transactionHandler(transaction);
  }

  @override
  WriteBatch batch() => FakeWriteBatch(this);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// =============================================================================
// Test Suite
// =============================================================================

void main() {
  setUp(() {
    ConnectionUtils.isMockOnline = true;
  });

  group('Payroll Remediation: Critical Security & Accounting Audit Tests', () {
    test('AUDIT BLOCKER 1: Cancelling a paid run sets manager_review_required and NEVER unlocks attendance', () async {
      final mockData = <String, List<Map<String, dynamic>>>{
        'payroll_runs': [
          {
            'id': 'run_paid_001',
            'month': 9,
            'year': 2026,
            'branchIds': ['branch_1'],
            'status': 'approved',
            'isLocked': true,
            'totalNetPay': 5000.0,
            'linkedExpenseId': 'expense_paid_001',
            'summaries': [
              {
                'staffId': 'staff_1',
                'staffName': 'Ali Ahmed',
                'netPay': 5000.0,
                'attendanceSnapshot': [
                  {'attendanceDocId': 'att_doc_1'}
                ],
              }
            ],
          }
        ],
        'expenses': [
          {
            'id': 'expense_paid_001',
            'amount': 5000.0,
            'payableStatus': 'partial',
            'paidAmount': 2500.0,
            'paymentHistory': [
              {'amount': 2500.0, 'method': 'bank_transfer', 'date': '2026-09-20'}
            ],
          }
        ],
        'attendance': [
          {
            'id': 'att_doc_1',
            'staffId': 'staff_1',
            'payrollLocked': true,
            'payrollRunId': 'run_paid_001',
            'date': '2026-09-05',
          }
        ],
        'config': [
          {
            'id': 'app_features',
            ...AppFeatureService.defaultFeatureMap,
          }
        ],
      };

      final db = FakeFirestore(mockData);
      final payrollService = PayrollService(firestore: db);

      await payrollService.cancelPayrollRun(
        runId: 'run_paid_001',
        cancelledBy: 'finance_manager@zayka.qa',
        reason: 'Attempted cancellation of partially paid run',
      );

      final runDoc = mockData['payroll_runs']!.firstWhere((r) => r['id'] == 'run_paid_001');
      expect(runDoc['status'], 'manager_review_required');
      expect(runDoc['cancellationStatus'], 'manager_review_required');

      final expenseDoc = mockData['expenses']!.firstWhere((e) => e['id'] == 'expense_paid_001');
      expect(expenseDoc['payableStatus'], 'manager_review_required');

      // CRUCIAL: Historical attendance must remain locked!
      final attDoc = mockData['attendance']!.firstWhere((a) => a['id'] == 'att_doc_1');
      expect(attDoc['payrollLocked'], true, reason: 'Attendance record must NEVER be unlocked when payments were made!');
      expect(attDoc['payrollRunId'], 'run_paid_001');
    });

    test('Un-disbursed run cancellation safely unlocks attendance', () async {
      final mockData = <String, List<Map<String, dynamic>>>{
        'payroll_runs': [
          {
            'id': 'run_unpaid_002',
            'month': 9,
            'year': 2026,
            'branchIds': ['branch_1'],
            'status': 'approved',
            'isLocked': true,
            'totalNetPay': 4000.0,
            'linkedExpenseId': 'expense_unpaid_002',
            'summaries': [
              {
                'staffId': 'staff_2',
                'staffName': 'Bilal Tariq',
                'netPay': 4000.0,
                'attendanceSnapshot': [
                  {'attendanceDocId': 'att_doc_2'}
                ],
              }
            ],
          }
        ],
        'expenses': [
          {
            'id': 'expense_unpaid_002',
            'amount': 4000.0,
            'payableStatus': 'payable',
            'paidAmount': 0.0,
            'paymentHistory': [],
          }
        ],
        'attendance': [
          {
            'id': 'att_doc_2',
            'staffId': 'staff_2',
            'payrollLocked': true,
            'payrollRunId': 'run_unpaid_002',
            'date': '2026-09-08',
          }
        ],
        'config': [
          {
            'id': 'app_features',
            ...AppFeatureService.defaultFeatureMap,
          }
        ],
      };

      final db = FakeFirestore(mockData);
      final payrollService = PayrollService(firestore: db);

      await payrollService.cancelPayrollRun(
        runId: 'run_unpaid_002',
        cancelledBy: 'admin@zayka.qa',
        reason: 'Cancelling un-disbursed payroll run',
      );

      final runDoc = mockData['payroll_runs']!.firstWhere((r) => r['id'] == 'run_unpaid_002');
      expect(runDoc['status'], 'cancelled');

      final attDoc = mockData['attendance']!.firstWhere((a) => a['id'] == 'att_doc_2');
      expect(attDoc['payrollLocked'], false);
      expect(attDoc['payrollRunId'], isNull);
    });

    test('AUDIT BLOCKER 2: Disbursed payroll run cannot be unlocked', () async {
      final mockData = <String, List<Map<String, dynamic>>>{
        'payroll_runs': [
          {
            'id': 'run_paid_003',
            'status': 'approved',
            'isLocked': true,
            'linkedExpenseId': 'expense_paid_003',
          }
        ],
        'expenses': [
          {
            'id': 'expense_paid_003',
            'amount': 3000.0,
            'payableStatus': 'paid',
            'paidAmount': 3000.0,
            'paymentHistory': [
              {'amount': 3000.0, 'method': 'bank_transfer'}
            ],
          }
        ],
      };

      final db = FakeFirestore(mockData);
      final payrollService = PayrollService(firestore: db);

      expect(
        () async => await payrollService.unlockPayrollRun(
          runId: 'run_paid_003',
          unlockedBy: 'admin',
          reason: 'Attempting to unlock paid run',
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('AUDIT BLOCKER 3: Adjustments reject ghost staff not in the run', () async {
      final mockData = <String, List<Map<String, dynamic>>>{
        'payroll_runs': [
          {
            'id': 'run_adj_004',
            'status': 'approved',
            'isLocked': true,
            'totalNetPay': 5000.0,
            'adjustedTotalNetPay': 5000.0,
            'branchIds': ['branch_1'],
            'summaries': [
              {
                'staffId': 'valid_staff_1',
                'staffName': 'Valid Staff',
                'netPay': 5000.0,
              }
            ],
          }
        ],
        'expenses': [
          {
            'id': 'payroll_run_adj_004',
            'amount': 5000.0,
            'paymentHistory': [],
          }
        ],
        'config': [
          {
            'id': 'app_features',
            ...AppFeatureService.defaultFeatureMap,
          }
        ],
      };

      final db = FakeFirestore(mockData);
      final payrollService = PayrollService(firestore: db);

      expect(
        () async => await payrollService.addAdjustment(
          runId: 'run_adj_004',
          staffId: 'ghost_employee_999', // NOT in summaries!
          type: 'deduction',
          label: 'Ghost deduction',
          amount: 500.0,
          addedBy: 'manager',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('AUDIT BLOCKER 4: Deduction exceeding staff net pay throws StateError', () async {
      final mockData = <String, List<Map<String, dynamic>>>{
        'payroll_runs': [
          {
            'id': 'run_adj_005',
            'status': 'approved',
            'isLocked': true,
            'totalNetPay': 2000.0,
            'adjustedTotalNetPay': 2000.0,
            'branchIds': ['branch_1'],
            'summaries': [
              {
                'staffId': 'staff_modest',
                'staffName': 'Modest Earner',
                'netPay': 1500.0,
              }
            ],
          }
        ],
        'expenses': [
          {
            'id': 'payroll_run_adj_005',
            'amount': 2000.0,
            'paymentHistory': [],
          }
        ],
        'config': [
          {
            'id': 'app_features',
            ...AppFeatureService.defaultFeatureMap,
          }
        ],
      };

      final db = FakeFirestore(mockData);
      final payrollService = PayrollService(firestore: db);

      expect(
        () async => await payrollService.addAdjustment(
          runId: 'run_adj_005',
          staffId: 'staff_modest',
          type: 'deduction',
          label: 'Excessive deduction',
          amount: 1600.0, // Exceeds staff member's 1500 net pay!
          addedBy: 'manager',
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('AUDIT BLOCKER 5: WPS export strictly refuses missing/invalid QID and does NOT emit placeholder zeros', () {
      final summaryInvalidQid = PayrollSummary(
        staffId: 'staff_bad_qid',
        staffName: 'No QID Worker',
        staffEmail: 'noqid@zayka.qa',
        staffRole: 'Helper',
        monthlySalary: 2000.0,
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
        dailyRate: 76.92,
        hourlyRate: 9.61,
        grossBasePay: 2000.0,
        overtimePay: 0.0,
        absentDeduction: 0.0,
        partialDeduction: 0.0,
        lateDeduction: 0.0,
        earlyLeaveDeduction: 0.0,
        totalDeductions: 0.0,
        netPay: 2000.0,
        month: 9,
        year: 2026,
        computedAt: DateTime(2026, 9, 21),
        qid: '', // MISSING QID!
        bankName: 'QNBAQAQA',
        iban: 'QA12QNBA000000001234567890123',
      );

      final run = PayrollRun(
        id: 'run_bad_qid',
        month: 9,
        year: 2026,
        branchIds: ['branch_1'],
        scopeKey: 'branch_1',
        runBy: 'admin',
        runAt: DateTime.now(),
        summaries: [summaryInvalidQid],
        status: 'approved',
      );

      expect(
        () => PayrollWpsService.generateWpsSifContent(
          run: run,
          employerEstId: '12345678',
          payerBankBic: 'QNBAQAQA',
          payerIban: 'QA00QNBA000000009876543210123',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('AUDIT BLOCKER 6: WPS export strictly refuses invalid IBAN and does NOT substitute payer IBAN', () {
      final summaryInvalidIban = PayrollSummary(
        staffId: 'staff_bad_iban',
        staffName: 'No IBAN Worker',
        staffEmail: 'noiban@zayka.qa',
        staffRole: 'Cook',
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
        computedAt: DateTime(2026, 9, 21),
        qid: '29263401234', // Valid QID
        bankName: 'QNBAQAQA',
        iban: '12345678', // INVALID non-standard IBAN!
      );

      final run = PayrollRun(
        id: 'run_bad_iban',
        month: 9,
        year: 2026,
        branchIds: ['branch_1'],
        scopeKey: 'branch_1',
        runBy: 'admin',
        runAt: DateTime.now(),
        summaries: [summaryInvalidIban],
        status: 'approved',
      );

      final validation = PayrollWpsService.validateWpsReadiness(run);
      expect(validation.isValid, false);
      expect(validation.errors.any((e) => e.contains('Invalid Qatar IBAN format')), true);
    });

    test('AUDIT BLOCKER 7: Unapproved suspicious attendance is NOT paid as present', () {
      final payrollService = PayrollService(firestore: DummyFirestore());
      final clockIn = DateTime(2026, 9, 5, 9, 0);
      final clockOut = DateTime(2026, 9, 5, 17, 0);

      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'staff_suspicious',
        staffName: 'Suspicious Worker',
        staffEmail: 'suspicious@example.com',
        staffRole: 'Cleaner',
        salary: 2600.0,
        records: [
          {
            'date': '2026-09-05',
            'status': 'suspicious',
            'isApproved': false, // UNAPPROVED!
            'clockIn': clockIn.toIso8601String(),
            'clockOut': clockOut.toIso8601String(),
            'totalHoursWorked': 8.0,
          }
        ],
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        config: const PayrollConfigData(
          workingDaysPerMonth: 26,
          absentDeductionEnabled: true,
        ),
      );

      expect(summary.suspiciousDays, 1);
      expect(summary.presentDays, 0, reason: 'Unapproved suspicious attendance must not be counted as present');
      expect(summary.absentDays, 1, reason: 'Unapproved suspicious attendance should be treated as absent until reviewed');
    });

    test('Approved suspicious attendance is paid as present', () {
      final payrollService = PayrollService(firestore: DummyFirestore());
      final clockIn = DateTime(2026, 9, 5, 9, 0);
      final clockOut = DateTime(2026, 9, 5, 17, 0);

      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'staff_cleared',
        staffName: 'Cleared Worker',
        staffEmail: 'cleared@example.com',
        staffRole: 'Cleaner',
        salary: 2600.0,
        records: [
          {
            'date': '2026-09-05',
            'status': 'suspicious',
            'isApproved': true, // EXPLICITLY APPROVED!
            'clockIn': clockIn.toIso8601String(),
            'clockOut': clockOut.toIso8601String(),
            'totalHoursWorked': 8.0,
          }
        ],
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        config: const PayrollConfigData(
          workingDaysPerMonth: 26,
          absentDeductionEnabled: true,
        ),
      );

      expect(summary.suspiciousDays, 1);
      expect(summary.presentDays, 1, reason: 'Explicitly approved suspicious attendance can be paid as present');
    });
  });
}
