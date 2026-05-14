import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../Models/expense_model.dart';
import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';

class ExpenseService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ─── Budget Tracking ──────────────────────────────────────────────────────
  Map<String, double> _categoryBudgets = {};
  Map<String, double> get categoryBudgets => _categoryBudgets;

  Future<void> fetchBudgets(String budgetBranchScope) async {
    if (budgetBranchScope.isEmpty) {
      _categoryBudgets = {};
      notifyListeners();
      return;
    }
    try {
      final doc = await _db
          .collection('settings')
          .doc('expense_budgets_$budgetBranchScope')
          .get();
      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        _categoryBudgets = data.map(
            (key, value) => MapEntry(key, _safeMoney(value, fallback: 0.0)));
        notifyListeners();
      } else {
        _categoryBudgets = {};
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error fetching budgets: $e');
    }
  }

  Future<void> setBudget(ExpenseCategory category, double amount,
      {required String budgetBranchScope}) async {
    if (budgetBranchScope.isEmpty) return;
    await ConnectionUtils.requireOnline(action: 'save expense budgets');
    try {
      final safeAmount = _sanitizeMoney(amount);
      await _db
          .collection('settings')
          .doc('expense_budgets_$budgetBranchScope')
          .set(
        {category.name: safeAmount},
        SetOptions(merge: true),
      );
      _categoryBudgets[category.name] = safeAmount;
      notifyListeners();
    } catch (e) {
      debugPrint('Error setting budget: $e');
      rethrow;
    }
  }

  Future<void> setBudgets(Map<String, double> newBudgets,
      {required String budgetBranchScope}) async {
    if (budgetBranchScope.isEmpty) return;
    await ConnectionUtils.requireOnline(action: 'save expense budgets');
    try {
      final sanitized = <String, double>{};
      for (final entry in newBudgets.entries) {
        sanitized[entry.key] = _sanitizeMoney(entry.value);
      }
      await _db
          .collection('settings')
          .doc('expense_budgets_$budgetBranchScope')
          .set(
            sanitized,
            SetOptions(merge: true),
          );
      _categoryBudgets.addAll(sanitized);
      notifyListeners();
    } catch (e) {
      debugPrint('Error setting budgets: $e');
      rethrow;
    }
  }

  // ─── CRUD Operations ────────────────────────────────────────────────────────
  Future<void> addExpense(ExpenseModel expense) async {
    await ConnectionUtils.requireOnline(action: 'add expenses');
    try {
      final normalizedBranchIds = normalizeBranchIds(expense.branchIds);
      if (normalizedBranchIds.isEmpty) {
        throw Exception('Expense must be assigned to at least one branch.');
      }
      final docRef = expense.id.trim().isNotEmpty
          ? _db.collection(AppConstants.collectionExpenses).doc(expense.id)
          : _db.collection(AppConstants.collectionExpenses).doc();
      final newExpense =
          expense.copyWith(id: docRef.id, branchIds: normalizedBranchIds);
      await docRef.set(newExpense.toFirestore());
      notifyListeners();
    } catch (e) {
      debugPrint('Error adding expense: $e');
      rethrow;
    }
  }

  Future<void> updateExpense(String id, ExpenseModel expense) async {
    await ConnectionUtils.requireOnline(action: 'update expenses');
    try {
      final normalizedBranchIds = normalizeBranchIds(expense.branchIds);
      if (id.trim().isEmpty) throw Exception('Expense id is required.');
      if (normalizedBranchIds.isEmpty) {
        throw Exception('Expense must be assigned to at least one branch.');
      }
      // Fetch old to subtract from summary if needed, but for simplicity assuming
      // summary represents active/paid values, typically we should recalculate summary exactly.
      await _db
          .collection(AppConstants.collectionExpenses)
          .doc(id)
          .update(expense
              .copyWith(
                branchIds: normalizedBranchIds,
                updatedAt: DateTime.now(),
              )
              .toFirestore());
      notifyListeners();
    } catch (e) {
      debugPrint('Error updating expense: $e');
      rethrow;
    }
  }

  Future<void> deleteExpense(String id) async {
    await ConnectionUtils.requireOnline(action: 'delete expenses');
    try {
      await _db.collection(AppConstants.collectionExpenses).doc(id).delete();
      notifyListeners();
    } catch (e) {
      debugPrint('Error deleting expense: $e');
      rethrow;
    }
  }

  // ─── Payment tracking ───────────────────────────────────────────────────────
  Future<void> recordPayment(String expenseId, ExpensePayment payment,
      {int cyclesPaid = 1}) async {
    await ConnectionUtils.requireOnline(action: 'record expense payments');
    if (expenseId.trim().isEmpty) throw Exception('Expense id is required.');
    if (payment.amount <= 0) {
      throw Exception('Payment amount must be greater than zero.');
    }
    if (cyclesPaid < 1) {
      throw Exception('Cycles paid must be at least 1.');
    }
    final safePayment = payment.id.trim().isEmpty
        ? payment.copyWith(
            id: '${payment.paidAt.millisecondsSinceEpoch}_${payment.amount.toStringAsFixed(2)}',
          )
        : payment;

    try {
      final docRef =
          _db.collection(AppConstants.collectionExpenses).doc(expenseId);

      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(docRef);
        if (!doc.exists) throw Exception('Expense not found');

        final expense = ExpenseModel.fromFirestore(doc);
        if (expense.paymentHistory.any((p) => p.id == safePayment.id)) {
          return;
        }
        final summaryRefs = <String, DocumentReference<Map<String, dynamic>>>{};
        final summaryDocs = <String, DocumentSnapshot<Map<String, dynamic>>>{};

        final normalizedExpenseBranchIds =
            normalizeBranchIds(expense.branchIds);
        if (normalizedExpenseBranchIds.isEmpty) {
          throw Exception('Expense is missing branchIds and cannot be paid.');
        }
        for (final branchId in normalizedExpenseBranchIds) {
          final ref = _expenseSummaryRef(branchId, safePayment.paidAt);
          summaryRefs[branchId] = ref;
          summaryDocs[branchId] = await transaction.get(ref);
        }

        final updatedHistory = List<ExpensePayment>.from(expense.paymentHistory)
          ..add(safePayment);

        final isPayable = _isPayableExpense(expense);
        final paidBefore = expense.paymentHistory
            .fold<double>(0.0, (sum, existing) => sum + existing.amount);
        final paidAfter = _sanitizeMoney(paidBefore + safePayment.amount);
        final remainingBefore = _sanitizeMoney((expense.amount - paidBefore)
            .clamp(0.0, double.infinity)
            .toDouble());

        if (isPayable && safePayment.amount > remainingBefore + 0.01) {
          throw Exception(
              'Payment exceeds the remaining payable balance of QAR ${remainingBefore.toStringAsFixed(2)}.');
        }

        DateTime? nextDue = expense.nextDueDate;
        ExpenseStatus newStatus = expense.status;

        if (isPayable) {
          newStatus = paidAfter + 0.01 >= expense.amount
              ? ExpenseStatus.completed
              : ExpenseStatus.active;
          nextDue = newStatus == ExpenseStatus.completed
              ? null
              : (expense.nextDueDate ?? expense.startDate);
        } else if (expense.frequency == ExpenseFrequency.oneTime) {
          newStatus = ExpenseStatus.completed;
          nextDue = null;
        } else {
          // Calculate next due date anchored to the original schedule
          nextDue = expense.nextDueDate ?? expense.startDate;
          for (int i = 0; i < cyclesPaid; i++) {
            nextDue = _calculateNextDueDate(nextDue!, expense.frequency);
          }
        }

        final updatedExpense = expense.copyWith(
          paymentHistory: updatedHistory,
          lastPaidDate: safePayment.paidAt,
          nextDueDate: nextDue,
          status: newStatus,
          updatedAt: DateTime.now(),
        );

        final updatePayload = updatedExpense.toFirestore();
        if (isPayable) {
          final balanceDue = _sanitizeMoney((expense.amount - paidAfter)
              .clamp(0.0, double.infinity)
              .toDouble());
          updatePayload.addAll({
            'paidAmount': paidAfter,
            'balanceDue': balanceDue,
            'payableStatus': balanceDue <= 0.01
                ? 'paid'
                : (paidAfter > 0 ? 'partial' : 'payable'),
            'paidAt': balanceDue <= 0.01
                ? Timestamp.fromDate(safePayment.paidAt)
                : null,
          });
        }

        transaction.update(docRef, updatePayload);
        final int branchCount = normalizedExpenseBranchIds.length;
        final double proratedAmount = branchCount > 0
            ? safePayment.amount / branchCount
            : safePayment.amount;

        for (final entry in summaryRefs.entries) {
          _writeExpenseSummary(
            transaction: transaction,
            ref: entry.value,
            existingDoc: summaryDocs[entry.key],
            branchId: entry.key,
            date: safePayment.paidAt,
            incrementAmount: proratedAmount,
          );
        }
      });
      notifyListeners();
    } catch (e) {
      debugPrint('Error recording payment: $e');
      rethrow;
    }
  }

  Future<void> pauseExpense(String expenseId) async {
    await ConnectionUtils.requireOnline(action: 'pause expenses');
    await _db
        .collection(AppConstants.collectionExpenses)
        .doc(expenseId)
        .update({
      'status': ExpenseStatus.paused.name,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> resumeExpense(String expenseId) async {
    await ConnectionUtils.requireOnline(action: 'resume expenses');
    await _db
        .collection(AppConstants.collectionExpenses)
        .doc(expenseId)
        .update({
      'status': ExpenseStatus.active.name,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  // ─── Queries ──────────────────────────────────────────────────────────────
  Stream<List<ExpenseModel>> getExpensesStream(List<String> branchIds) {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return Stream.value([]);

    return _db
        .collection(AppConstants.collectionExpenses)
        .limit(5000)
        .snapshots()
        .map((snapshot) {
      final expenses = snapshot.docs
          .map((doc) => ExpenseModel.fromFirestore(doc))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return expenses
          .where((expense) =>
              branchMatches(expense.branchIds, normalizedBranchIds))
          .toList();
    });
  }

  Future<List<ExpenseModel>> getExpensesByDateRange(
      List<String> branchIds, DateTime start, DateTime end) async {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return [];

    try {
      final docs = await _fetchExpenseDocsForBranches(normalizedBranchIds);

      final expenses =
          docs.map((doc) => ExpenseModel.fromFirestore(doc)).toList();
      return expenses.where((expense) {
        final hasPaymentInRange = expense.paymentHistory
            .any((payment) => _isInRange(payment.paidAt, start, end));
        if (hasPaymentInRange) return true;

        final isScheduledInRange = _isInRange(expense.startDate, start, end);
        return expense.paymentHistory.isEmpty &&
            expense.status != ExpenseStatus.cancelled &&
            isScheduledInRange;
      }).toList();
    } catch (e) {
      debugPrint('Error fetching expenses by date range: $e');
      return [];
    }
  }

  Future<List<ExpenseModel>> getDueSoonExpenses(List<String> branchIds,
      {int withinDays = 7}) async {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return [];

    try {
      final now = DateTime.now();
      final targetDate = now.add(Duration(days: withinDays));

      Query<Map<String, dynamic>> query = _db
          .collection(AppConstants.collectionExpenses)
          .where('status', isEqualTo: ExpenseStatus.active.name)
          .where('nextDueDate', isGreaterThanOrEqualTo: Timestamp.fromDate(now))
          .where('nextDueDate',
              isLessThanOrEqualTo: Timestamp.fromDate(targetDate))
          .orderBy('nextDueDate', descending: false);
      if (normalizedBranchIds.length <= 10) {
        query = query.where('branchIds', arrayContainsAny: normalizedBranchIds);
      }
      final snapshot = await query.get();

      return snapshot.docs
          .map((doc) => ExpenseModel.fromFirestore(doc))
          .where((expense) =>
              branchMatches(expense.branchIds, normalizedBranchIds))
          .toList();
    } catch (e) {
      debugPrint('Error fetching due soon expenses: $e');
      return [];
    }
  }

  Future<List<ExpenseModel>> getOverdueExpenses(List<String> branchIds) async {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return [];

    try {
      final now = DateTime.now();

      Query<Map<String, dynamic>> query = _db
          .collection(AppConstants.collectionExpenses)
          .where('status', isEqualTo: ExpenseStatus.active.name)
          .where('nextDueDate', isLessThan: Timestamp.fromDate(now))
          .orderBy('nextDueDate', descending: false);
      if (normalizedBranchIds.length <= 10) {
        query = query.where('branchIds', arrayContainsAny: normalizedBranchIds);
      }
      final snapshot = await query.get();

      return snapshot.docs
          .map((doc) => ExpenseModel.fromFirestore(doc))
          .where((expense) =>
              branchMatches(expense.branchIds, normalizedBranchIds))
          .toList();
    } catch (e) {
      debugPrint('Error fetching overdue expenses: $e');
      return [];
    }
  }

  // ─── Analytics ────────────────────────────────────────────────────────────
  Future<Map<String, double>> getExpensesByCategory(
      List<String> branchIds, DateTime start, DateTime end) async {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    final expenses = await getExpensesByDateRange(branchIds, start, end);
    final Map<String, double> categorySums = {};

    for (final exp in expenses) {
      final catName = exp.category.name;
      double paidInRange = 0;
      for (final payment in exp.paymentHistory) {
        if (_isInRange(payment.paidAt, start, end)) {
          paidInRange += payment.amount;
        }
      }
      if (paidInRange == 0 &&
          exp.paymentHistory.isEmpty &&
          _isInRange(exp.startDate, start, end)) {
        paidInRange = exp.amount;
      }
      final prorationFactor =
          prorationFactorForBranches(exp.branchIds, normalizedBranchIds);

      categorySums[catName] =
          (categorySums[catName] ?? 0) + (paidInRange * prorationFactor);
    }

    return categorySums;
  }

  Future<double> getTotalExpensesForMonth(
      List<String> branchIds, DateTime month) async {
    final start = DateTime(month.year, month.month, 1);
    final end = DateTime(month.year, month.month + 1, 0, 23, 59, 59);
    final normalizedBranchIds = normalizeBranchIds(branchIds);

    final expenses = await getExpensesByDateRange(branchIds, start, end);
    return expenses.fold<double>(0.0, (total, exp) {
      final paid = exp.paymentHistory
          .where((payment) => _isInRange(payment.paidAt, start, end))
          .fold<double>(
              0.0, (paymentSum, payment) => paymentSum + payment.amount);
      final prorationFactor =
          prorationFactorForBranches(exp.branchIds, normalizedBranchIds);

      if (paid > 0) return total + (paid * prorationFactor);
      if (exp.paymentHistory.isEmpty && _isInRange(exp.startDate, start, end)) {
        return total + (exp.amount * prorationFactor);
      }
      return total;
    });
  }

  Future<List<Map<String, dynamic>>> getExpensePaymentRowsByDateRange(
    List<String> branchIds,
    DateTime start,
    DateTime end, {
    bool excludeSalaryCategory = false,
  }) async {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return [];

    final expenses =
        await getExpensesByDateRange(normalizedBranchIds, start, end);
    final rows = <Map<String, dynamic>>[];

    for (final expense in expenses) {
      if (excludeSalaryCategory &&
          expense.category == ExpenseCategory.salaries) {
        continue;
      }
      final proration =
          prorationFactorForBranches(expense.branchIds, normalizedBranchIds);
      if (proration <= 0) continue;

      for (final payment in expense.paymentHistory) {
        if (!_isInRange(payment.paidAt, start, end)) continue;
        rows.add({
          'expenseId': expense.id,
          'title': expense.title,
          'category': expense.category.name,
          'amount': payment.amount * proration,
          'rawAmount': payment.amount,
          'date': payment.paidAt,
          'vendor': expense.vendorName ?? '-',
          'branchIds': expense.branchIds,
          'paymentId': payment.id,
        });
      }
    }

    rows.sort(
        (a, b) => (b['date'] as DateTime).compareTo(a['date'] as DateTime));
    return rows;
  }

  // ─── Internal Helpers ─────────────────────────────────────────────────────
  static DateTime _calculateNextDueDate(
      DateTime baseDate, ExpenseFrequency frequency) {
    switch (frequency) {
      case ExpenseFrequency.daily:
        return baseDate.add(const Duration(days: 1));
      case ExpenseFrequency.weekly:
        return baseDate.add(const Duration(days: 7));
      case ExpenseFrequency.monthly:
        return _addMonthsClamped(baseDate, 1);
      case ExpenseFrequency.quarterly:
        return _addMonthsClamped(baseDate, 3);
      case ExpenseFrequency.yearly:
        return _addMonthsClamped(baseDate, 12);
      case ExpenseFrequency.oneTime:
        return baseDate;
    }
  }

  DocumentReference<Map<String, dynamic>> _expenseSummaryRef(
      String branchId, DateTime date) {
    final monthStr = '${date.year}-${date.month.toString().padLeft(2, '0')}';
    final docId = '${branchId}_$monthStr';
    return _db.collection(AppConstants.collectionExpenseSummaries).doc(docId);
  }

  void _writeExpenseSummary({
    required Transaction transaction,
    required DocumentReference<Map<String, dynamic>> ref,
    required DocumentSnapshot<Map<String, dynamic>>? existingDoc,
    required String branchId,
    required DateTime date,
    required double incrementAmount,
  }) {
    final monthStr = '${date.year}-${date.month.toString().padLeft(2, '0')}';
    if (existingDoc?.exists ?? false) {
      transaction.update(ref, {
        'totalExpenses': FieldValue.increment(incrementAmount),
        'totalPaidExpenses': FieldValue.increment(incrementAmount),
        'expenseCount': FieldValue.increment(1),
        'lastPaymentAt': Timestamp.fromDate(date),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      transaction.set(ref, {
        'branchIds': [branchId],
        'yearMonth': monthStr,
        'totalExpenses': incrementAmount,
        'totalPaidExpenses': incrementAmount,
        'expenseCount': 1,
        'lastPaymentAt': Timestamp.fromDate(date),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
  }

  bool _isInRange(DateTime value, DateTime start, DateTime end) {
    return !value.isBefore(start) && !value.isAfter(end);
  }

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _fetchExpenseDocsForBranches(List<String> branchIds) async {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return [];

    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    if (normalizedBranchIds.length <= 10) {
      await _addExpenseDocsForChunk(docsById, normalizedBranchIds);
      return docsById.values.toList();
    }

    for (var i = 0; i < normalizedBranchIds.length; i += 10) {
      final chunk = normalizedBranchIds.sublist(
        i,
        (i + 10).clamp(0, normalizedBranchIds.length),
      );
      await _addExpenseDocsForChunk(docsById, chunk);
    }
    return docsById.values.toList();
  }

  Future<void> _addExpenseDocsForChunk(
    Map<String, QueryDocumentSnapshot<Map<String, dynamic>>> docsById,
    List<String> chunk,
  ) async {
    final collection = _db.collection(AppConstants.collectionExpenses);
    final queries = <Future<QuerySnapshot<Map<String, dynamic>>>>[
      collection.where('branchIds', arrayContainsAny: chunk).get(),
    ];

    final snapshots = await Future.wait(queries.map((future) async {
      try {
        return await future;
      } catch (_) {
        return null;
      }
    }));

    for (final snapshot
        in snapshots.whereType<QuerySnapshot<Map<String, dynamic>>>()) {
      for (final doc in snapshot.docs) {
        docsById[doc.id] = doc;
      }
    }
  }

  static List<String> normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static bool branchMatches(
    Iterable<String> expenseBranchIds,
    Iterable<String> filterBranchIds,
  ) {
    final filter = normalizeBranchIds(filterBranchIds);
    if (filter.isEmpty) return false;
    final expenseBranches = normalizeBranchIds(expenseBranchIds);
    if (expenseBranches.isEmpty) return false;
    return expenseBranches.any(filter.contains);
  }

  static double prorationFactorForBranches(
    Iterable<String> expenseBranchIds,
    Iterable<String> filterBranchIds,
  ) {
    final filter = normalizeBranchIds(filterBranchIds);
    if (filter.isEmpty) return 0.0;
    final expenseBranches = normalizeBranchIds(expenseBranchIds);
    if (expenseBranches.isEmpty) return 0.0;
    final overlap = expenseBranches.where(filter.contains).length;
    return overlap == 0 ? 0.0 : overlap / expenseBranches.length;
  }

  static DateTime nextDueDateForFrequency(
      DateTime baseDate, ExpenseFrequency frequency) {
    return _calculateNextDueDate(baseDate, frequency);
  }

  static bool _isPayableExpense(ExpenseModel expense) {
    final payableStatus =
        expense.extraFields['payableStatus']?.toString().trim().toLowerCase() ??
            '';
    final sourceType =
        expense.extraFields['sourceType']?.toString().trim().toLowerCase() ??
            '';
    final payableSource =
        expense.extraFields['payableSource']?.toString().trim().toLowerCase() ??
            '';
    return payableStatus.isNotEmpty ||
        payableSource.isNotEmpty ||
        sourceType == 'payroll' ||
        sourceType == 'purchase_order' ||
        sourceType == 'direct_receive' ||
        sourceType == 'supplier_direct_receive' ||
        (expense.extraFields['linkedPayrollRunId']?.toString().isNotEmpty ??
            false) ||
        (expense.extraFields['linkedPurchaseOrderId']?.toString().isNotEmpty ??
            false);
  }

  static DateTime _addMonthsClamped(DateTime baseDate, int monthsToAdd) {
    final targetMonthIndex = baseDate.month + monthsToAdd;
    final targetYear = baseDate.year + ((targetMonthIndex - 1) ~/ 12);
    final targetMonth = ((targetMonthIndex - 1) % 12) + 1;
    final lastDay = DateTime(targetYear, targetMonth + 1, 0).day;
    final day = baseDate.day > lastDay ? lastDay : baseDate.day;
    return DateTime(
      targetYear,
      targetMonth,
      day,
      baseDate.hour,
      baseDate.minute,
      baseDate.second,
      baseDate.millisecond,
      baseDate.microsecond,
    );
  }

  static double _safeMoney(dynamic value, {double fallback = 0.0}) {
    if (value is num) return _sanitizeMoney(value.toDouble());
    if (value is String) {
      return _sanitizeMoney(
        double.tryParse(value.replaceAll(',', '').trim()) ?? fallback,
      );
    }
    return fallback;
  }

  static double _sanitizeMoney(double value) {
    if (value.isNaN || value.isInfinite || value < 0) return 0.0;
    return double.parse(value.toStringAsFixed(2));
  }
}
