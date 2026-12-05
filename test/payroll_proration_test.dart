import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/staff/payroll_config_service.dart';
import 'package:mdd/services/staff/payroll_service.dart';
import 'package:mdd/Screens/core/ConnectionUtils.dart';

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
      if (field == 'branchIds') {
        final branches = List<String>.from(d['branchIds'] ?? []);
        if (arrayContainsAny != null) {
          return branches.any(arrayContainsAny.contains);
        }
      }
      if (field == 'staffId') {
        if (isEqualTo != null) {
          return d['staffId'] == isEqualTo;
        }
        if (whereIn != null) {
          return whereIn.contains(d['staffId']);
        }
      }
      if (field == 'month' && isEqualTo != null) {
        return d['month'] == isEqualTo;
      }
      if (field == 'year' && isEqualTo != null) {
        return d['year'] == isEqualTo;
      }
      return true;
    }).toList();
    return FakeQuery(filtered);
  }

  @override
  Query<Map<String, dynamic>> limit(int limit) => this;

  @override
  Query<Map<String, dynamic>> orderBy(Object field, {bool descending = false}) =>
      this;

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

class FakeDocumentReference
    implements DocumentReference<Map<String, dynamic>> {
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
  Future<DocumentSnapshot<Map<String, dynamic>>> get(
      [GetOptions? options]) async {
    if (_data.isEmpty) {
      return FakeDocumentSnapshot(_id, null, _parentList);
    }
    return FakeDocumentSnapshot(_id, _data, _parentList);
  }

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async {
    updateData(data);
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

class FakePayrollConfigService implements PayrollConfigService {
  final PayrollConfigData _configData;
  FakePayrollConfigService(this._configData);

  @override
  bool get isLoaded => true;

  @override
  PayrollConfigData getConfigForBranch(String? branchId) => _configData;

  @override
  bool hasBranchOverride(String branchId) => false;

  @override
  Map<String, dynamic> toConfigSnapshot([String? branchId]) => _configData.toMap();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}


void main() {
  group('Payroll Service Proration & Validation', () {
    const config = PayrollConfigData(
      workingDaysPerMonth: 26,
      absentDeductionEnabled: true,
      housingAllowance: 1000.0,
      transportAllowance: 500.0,
      enableMinimumWage: true,
      minimumWageFloor: 1000.0,
      currency: 'QAR',
    );

    test('hired after payroll period end calculates 0.0 net pay', () {
      final payrollService = PayrollService(firestore: DummyFirestore());
      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'test_staff',
        staffName: 'Test Staff',
        staffEmail: 'test@example.com',
        staffRole: 'server',
        salary: 3000.0,
        records: [], // No attendance records
        startDate: DateTime(2026, 5, 1), // May
        endDate: DateTime(2026, 5, 31),
        config: config,
        joiningDate: DateTime(2026, 6, 1), // Hired in June
      );

      expect(summary.netPay, 0.0);
      expect(summary.hasSalaryWarning, isTrue);
      expect(summary.grossBasePay, 0.0);
      expect(summary.housingAllowance, 0.0);
      expect(summary.transportAllowance, 0.0);
    });

    test('hired mid-month calculates prorated pay and allowances', () {
      final payrollService = PayrollService(firestore: DummyFirestore());
      // June has 30 days. Hired on June 16th. Employed for 15 days (exactly 50%).
      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'test_staff',
        staffName: 'Test Staff',
        staffEmail: 'test@example.com',
        staffRole: 'server',
        salary: 3000.0,
        records: [
          // Clocked in present for some days in the second half of the month
          {
            'date': '2026-06-16',
            'status': 'present',
            'totalHoursWorked': 8.0,
          },
          {
            'date': '2026-06-17',
            'status': 'present',
            'totalHoursWorked': 8.0,
          },
        ],
        startDate: DateTime(2026, 6, 1), // June
        endDate: DateTime(2026, 6, 30),
        config: config,
        joiningDate: DateTime(2026, 6, 16),
      );

      // Prorated salary should be 50% = 1500.0 (15 active days / 30 total)
      expect(summary.grossBasePay, 1500.0);

      // [BUG-3 FIX] Allowances must only be scaled by ONE proration factor.
      // Since prorationRatio = 0.5 (< 1.0, mid-month joiner), the joining-date
      // ratio is used as the effective factor. The attendance-based factor
      // (2/26 ≈ 0.077) must NOT be applied on top — that would double-penalise.
      const expectedAllowanceProration = 0.5; // joining-date ratio only
      expect(
          summary.allowanceProrationFactor, closeTo(expectedAllowanceProration, 0.001));
      // housing: 1000 * 0.5 = 500, transport: 500 * 0.5 = 250
      expect(summary.housingAllowance, closeTo(500.0, 0.01));
      expect(summary.transportAllowance, closeTo(250.0, 0.01));
    });

    test('full-month employee: allowances scale with attendance (not joining date)',
        () {
      final payrollService = PayrollService(firestore: DummyFirestore());
      // Employee joined before this month, so prorationRatio == 1.0.
      // With only 13 days of attendance out of 26, allowanceProrationFactor = 13/26 = 0.5.
      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'existing_staff',
        staffName: 'Existing Staff',
        staffEmail: 'existing@example.com',
        staffRole: 'chef',
        salary: 3000.0,
        records: [
          for (int i = 1; i <= 13; i++)
            {
              'date': '2026-06-${i.toString().padLeft(2, '0')}',
              'status': 'present',
              'totalHoursWorked': 8.0,
            }
        ],
        startDate: DateTime(2026, 6, 1), // June
        endDate: DateTime(2026, 6, 30),
        config: config,
        joiningDate: DateTime(2026, 1, 1), // joined long before this period
      );

      // prorationRatio == 1.0, so effectiveAllowanceProration = attendanceFactor = 13/26 = 0.5
      expect(summary.allowanceProrationFactor, closeTo(0.5, 0.001));
      expect(summary.housingAllowance, closeTo(500.0, 0.01)); // 1000 * 0.5
      expect(summary.transportAllowance, closeTo(250.0, 0.01)); // 500 * 0.5
    });

    test('hired on or before start of period calculates full pay', () {
      final payrollService = PayrollService(firestore: DummyFirestore());
      final summary = payrollService.computePnlPayrollProjection(
        staffId: 'test_staff',
        staffName: 'Test Staff',
        staffEmail: 'test@example.com',
        staffRole: 'server',
        salary: 3000.0,
        records: [
          // 26 days of presence (full attendance)
          for (int i = 1; i <= 26; i++)
            {
              'date': '2026-06-${i.toString().padLeft(2, '0')}',
              'status': 'present',
              'totalHoursWorked': 8.0,
            }
        ],
        startDate: DateTime(2026, 6, 1), // June
        endDate: DateTime(2026, 6, 30),
        config: config,
        joiningDate: DateTime(2026, 6, 1),
      );

      expect(summary.grossBasePay, 3000.0);
      expect(summary.netPay,
          3000.0 + 1000.0 + 500.0); // salary + housing + transport
      expect(summary.hasSalaryWarning, isFalse);
    });
  });

  group('Multi-Branch Payroll Handling', () {
    const config = PayrollConfigData(
      workingDaysPerMonth: 26,
      absentDeductionEnabled: true,
      housingAllowance: 1000.0,
      transportAllowance: 500.0,
      enableMinimumWage: true,
      minimumWageFloor: 1000.0,
      currency: 'QAR',
    );

    test('merges attendance from all assigned branches of staff members', () async {
      // 1. Setup multi-branch staff member
      final staffRecord = {
        'id': 'staff_multi',
        'name': 'Multi Branch Employee',
        'email': 'multi@example.com',
        'role': 'server',
        'salary': 3000.0,
        'isActive': true,
        'branchIds': ['branch_a', 'branch_b'],
      };

      // 2. Setup attendance records clocked in at different branches
      final attendanceRecords = [
        {
          '__docId': 'att_1',
          'staffId': 'staff_multi',
          'date': '2026-06-01',
          'status': 'present',
          'totalHoursWorked': 8.0,
          'branchIds': ['branch_a'],
        },
        {
          '__docId': 'att_2',
          'staffId': 'staff_multi',
          'date': '2026-06-02',
          'status': 'present',
          'totalHoursWorked': 8.0,
          'branchIds': ['branch_b'],
        }
      ];

      final db = FakeFirestore({
        'staff': [staffRecord],
        'attendance': attendanceRecords,
        'shifts': [],
        'payroll_runs': [],
      });

      final service = PayrollService(firestore: db);
      final configService = FakePayrollConfigService(config);

      // Run payroll for both assigned branches
      final res = await service.computeForBranch(
        startDate: DateTime(2026, 6, 1),
        endDate: DateTime(2026, 6, 30),
        config: configService,
        branchIds: const ['branch_a', 'branch_b'],
      );

      expect(res.summaries, hasLength(1));
      final summary = res.summaries.first;
      expect(summary.staffId, 'staff_multi');
      
      // Both attendance records (one from branch_a and one from branch_b) should be present
      expect(summary.presentDays, 2);
      expect(summary.attendanceSnapshot, hasLength(2));
    });

    test('skips staff already processed in another branch payroll run', () async {
      // 1. Setup multi-branch staff member
      final staffRecord = {
        'id': 'staff_multi',
        'name': 'Multi Branch Employee',
        'email': 'multi@example.com',
        'role': 'server',
        'salary': 3000.0,
        'isActive': true,
        'branchIds': ['branch_a', 'branch_b'],
      };

      // 2. Setup an existing approved payroll run for branch_a
      final existingRun = {
        'id': 'run_branch_a_202606',
        'month': 6,
        'year': 2026,
        'branchIds': ['branch_a'],
        'scopeKey': 'branch_a',
        'status': 'approved',
        'summaries': [
          {
            'staffId': 'staff_multi',
            'staffName': 'Multi Branch Employee',
            'staffEmail': 'multi@example.com',
            'monthlySalary': 3000.0,
            'netPay': 3000.0,
            'branchIds': ['branch_a', 'branch_b'],
          }
        ],
      };

      final db = FakeFirestore({
        'staff': [staffRecord],
        'attendance': [],
        'shifts': [],
        'payroll_runs': [existingRun],
      });

      final service = PayrollService(firestore: db);
      final configService = FakePayrollConfigService(config);

      // Run payroll for branch_b
      final res = await service.computeForBranch(
        startDate: DateTime(2026, 6, 1),
        endDate: DateTime(2026, 6, 30),
        config: configService,
        branchIds: const ['branch_b'],
      );

      // The staff member should be skipped since they are already processed in branch_a's run
      expect(res.summaries, isEmpty);
    });

    test('does not include attendance records locked by another run', () async {
      final staffRecord = {
        'id': 'staff_1',
        'name': 'Staff 1',
        'email': 'staff1@example.com',
        'role': 'server',
        'salary': 3000.0,
        'isActive': true,
        'branchIds': ['branch_a'],
      };

      final attendanceRecords = [
        {
          '__docId': 'att_unlocked',
          'staffId': 'staff_1',
          'date': '2026-06-01',
          'status': 'present',
          'totalHoursWorked': 8.0,
          'branchIds': ['branch_a'],
          'payrollLocked': false,
        },
        {
          '__docId': 'att_locked_other',
          'staffId': 'staff_1',
          'date': '2026-06-02',
          'status': 'present',
          'totalHoursWorked': 8.0,
          'branchIds': ['branch_a'],
          'payrollLocked': true,
          'payrollRunId': 'run_other',
        }
      ];

      final db = FakeFirestore({
        'staff': [staffRecord],
        'attendance': attendanceRecords,
        'shifts': [],
        'payroll_runs': [],
      });

      final service = PayrollService(firestore: db);
      final configService = FakePayrollConfigService(config);

      final res = await service.computeForBranch(
        startDate: DateTime(2026, 6, 1),
        endDate: DateTime(2026, 6, 30),
        config: configService,
        branchIds: const ['branch_a'],
      );

      expect(res.summaries, hasLength(1));
      final summary = res.summaries.first;
      expect(summary.presentDays, 1);
      expect(summary.attendanceSnapshot, hasLength(1));
      expect(summary.attendanceSnapshot.first['attendanceDocId'], 'att_unlocked');
    });

    test('unlocks attendance records when payroll run is cancelled', () async {
      ConnectionUtils.isMockOnline = true;

      final featuresConfig = {
        'id': 'app_features',
        'human_resources': {
          'enabled': true,
          'attendance': true,
        },
        'finance': {
          'enabled': true,
          'payroll': true,
        },
      };

      final payrollRunId = 'run_cancel_test';
      final payrollRun = {
        'id': payrollRunId,
        'month': 6,
        'year': 2026,
        'startDate': Timestamp.fromDate(DateTime(2026, 6, 1)),
        'endDate': Timestamp.fromDate(DateTime(2026, 6, 30)),
        'branchIds': ['branch_a'],
        'scopeKey': 'branch_a',
        'status': 'draft',
        'summaries': [
          {
            'staffId': 'staff_1',
            'staffName': 'Staff 1',
            'staffEmail': 'staff1@example.com',
            'monthlySalary': 3000.0,
            'netPay': 3000.0,
            'branchIds': ['branch_a'],
            'attendanceSnapshot': [
              {
                'attendanceDocId': 'att_locked_run',
                'status': 'present',
              }
            ],
          }
        ],
      };

      final attendanceRecord = {
        'id': 'att_locked_run',
        '__docId': 'att_locked_run',
        'staffId': 'staff_1',
        'date': '2026-06-01',
        'status': 'present',
        'totalHoursWorked': 8.0,
        'branchIds': ['branch_a'],
        'payrollLocked': true,
        'payrollRunId': payrollRunId,
      };

      final db = FakeFirestore({
        'config': [featuresConfig],
        'payroll_runs': [payrollRun],
        'attendance': [attendanceRecord],
        'expenses': [],
      });

      final service = PayrollService(firestore: db);

      await service.cancelPayrollRun(
        runId: payrollRunId,
        cancelledBy: 'test_manager',
        reason: 'Cancelling run for correction',
      );

      final runDoc = await db.collection('payroll_runs').doc(payrollRunId).get();
      expect(runDoc.data()?['status'], 'cancelled');

      final attDoc = await db.collection('attendance').doc('att_locked_run').get();
      expect(attDoc.data()?['payrollLocked'], isFalse);
      expect(attDoc.data()?['payrollRunId'], isNull);
    });

    test('in-transaction double-payment prevention throws exception', () async {
      final staffRecord = {
        'id': 'staff_multi',
        'name': 'Multi Branch Employee',
        'email': 'multi@example.com',
        'role': 'server',
        'salary': 3000.0,
        'isActive': true,
        'branchIds': ['branch_a', 'branch_b'],
      };

      final existingRun = {
        'id': 'run_branch_a_202606',
        'month': 6,
        'year': 2026,
        'branchIds': ['branch_a'],
        'scopeKey': 'branch_a',
        'status': 'approved',
        'summaries': [
          {
            'staffId': 'staff_multi',
            'staffName': 'Multi Branch Employee',
            'staffEmail': 'multi@example.com',
            'monthlySalary': 3000.0,
            'netPay': 3000.0,
            'branchIds': ['branch_a', 'branch_b'],
          }
        ],
      };

      final db = FakeFirestore({
        'config': [{
          'id': 'app_features',
          'human_resources': {'enabled': true, 'attendance': true},
          'finance': {'enabled': true, 'payroll': true},
        }],
        'staff': [staffRecord],
        'payroll_runs': [existingRun],
        'expenses': [],
        'attendance': [],
      });

      final service = PayrollService(firestore: db);
      final configService = FakePayrollConfigService(config);

      final summary = PayrollSummary(
        staffId: 'staff_multi',
        staffName: 'Multi Branch Employee',
        staffEmail: 'multi@example.com',
        monthlySalary: 3000.0,
        presentDays: 20,
        absentDays: 6,
        lateDays: 0,
        overtimeDays: 0,
        partialDays: 0,
        rejectedDays: 0,
        regularizedDays: 0,
        totalHoursWorked: 160.0,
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
        month: 6,
        year: 2026,
        computedAt: DateTime(2026, 6, 30),
      );

      expect(
        () => service.savePayrollRun(
          startDate: DateTime(2026, 6, 1),
          endDate: DateTime(2026, 6, 30),
          runBy: 'test_manager',
          summaries: [summary],
          branchIds: const ['branch_b'],
          config: configService,
        ),
        throwsA(isA<Exception>().having((e) => e.toString(), 'message',
            contains('has already been processed in another payroll run'))),
      );
    });

    test('in-transaction overlapping period check throws exception', () async {
      final existingRun = {
        'id': 'run_branch_a_202606',
        'month': 6,
        'year': 2026,
        'startDate': Timestamp.fromDate(DateTime(2026, 6, 1)),
        'endDate': Timestamp.fromDate(DateTime(2026, 6, 30)),
        'branchIds': ['branch_a'],
        'scopeKey': 'branch_a',
        'status': 'approved',
        'summaries': [],
      };

      final db = FakeFirestore({
        'config': [{
          'id': 'app_features',
          'human_resources': {'enabled': true, 'attendance': true},
          'finance': {'enabled': true, 'payroll': true},
        }],
        'payroll_runs': [existingRun],
        'expenses': [],
        'staff': [],
        'attendance': [],
      });

      final service = PayrollService(firestore: db);
      final configService = FakePayrollConfigService(config);

      expect(
        () => service.savePayrollRun(
          startDate: DateTime(2026, 6, 15),
          endDate: DateTime(2026, 7, 15),
          runBy: 'test_manager',
          summaries: [],
          branchIds: const ['branch_a'],
          config: configService,
        ),
        throwsA(isA<Exception>().having((e) => e.toString(), 'message',
            contains('overlaps with an existing payroll run'))),
      );
    });

    test('dynamic unlocking of attendance for cancelled runs', () async {
      final staffRecord = {
        'id': 'staff_1',
        'name': 'Staff 1',
        'email': 'staff1@example.com',
        'role': 'server',
        'salary': 3000.0,
        'isActive': true,
        'branchIds': ['branch_a'],
      };

      final cancelledRun = {
        'id': 'run_cancelled_id',
        'month': 6,
        'year': 2026,
        'branchIds': ['branch_a'],
        'scopeKey': 'branch_a',
        'status': 'cancelled',
        'summaries': [],
      };

      final attendanceRecord = {
        '__docId': 'att_cancelled_run',
        'staffId': 'staff_1',
        'date': '2026-06-01',
        'status': 'present',
        'totalHoursWorked': 8.0,
        'branchIds': ['branch_a'],
        'payrollLocked': true,
        'payrollRunId': 'run_cancelled_id',
      };

      final db = FakeFirestore({
        'staff': [staffRecord],
        'payroll_runs': [cancelledRun],
        'attendance': [attendanceRecord],
        'shifts': [],
      });

      final service = PayrollService(firestore: db);
      final configService = FakePayrollConfigService(config);

      final res = await service.computeForBranch(
        startDate: DateTime(2026, 6, 1),
        endDate: DateTime(2026, 6, 30),
        config: configService,
        branchIds: const ['branch_a'],
      );

      expect(res.summaries, hasLength(1));
      final summary = res.summaries.first;
      expect(summary.presentDays, 1);
      expect(summary.attendanceSnapshot, hasLength(1));
      expect(summary.attendanceSnapshot.first['attendanceDocId'], 'att_cancelled_run');
    });
  });
}
