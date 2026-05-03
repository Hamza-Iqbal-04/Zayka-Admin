import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../Models/expense_model.dart';
import '../../constants.dart';

class ExpenseService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ─── Budget Tracking ──────────────────────────────────────────────────────
  Map<String, double> _categoryBudgets = {};
  Map<String, double> get categoryBudgets => _categoryBudgets;

  Future<void> fetchBudgets() async {
    try {
      final doc = await _db.collection('settings').doc('expense_budgets').get();
      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        _categoryBudgets = data.map((key, value) => MapEntry(key, (value as num).toDouble()));
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error fetching budgets: $e');
    }
  }

  Future<void> setBudget(ExpenseCategory category, double amount) async {
    try {
      _categoryBudgets[category.name] = amount;
      await _db.collection('settings').doc('expense_budgets').set(
        {category.name: amount},
        SetOptions(merge: true),
      );
      notifyListeners();
    } catch (e) {
      debugPrint('Error setting budget: $e');
      rethrow;
    }
  }

  Future<void> setBudgets(Map<String, double> newBudgets) async {
    try {
      _categoryBudgets.addAll(newBudgets);
      await _db.collection('settings').doc('expense_budgets').set(
        newBudgets,
        SetOptions(merge: true),
      );
      notifyListeners();
    } catch (e) {
      debugPrint('Error setting budgets: $e');
      rethrow;
    }
  }

  // ─── CRUD Operations ────────────────────────────────────────────────────────
  Future<void> addExpense(ExpenseModel expense) async {
    try {
      String safeId = expense.title.replaceAll(RegExp(r'[/\\.]'), '-').trim();
      if (safeId.isEmpty) safeId = 'expense_${DateTime.now().millisecondsSinceEpoch}';
      
      final docRef = _db.collection(AppConstants.collectionExpenses).doc(safeId);
      final newExpense = expense.copyWith(id: docRef.id);
      await docRef.set(newExpense.toFirestore());
      notifyListeners();
    } catch (e) {
      debugPrint('Error adding expense: $e');
      rethrow;
    }
  }

  Future<void> updateExpense(String id, ExpenseModel expense) async {
    try {
      // Fetch old to subtract from summary if needed, but for simplicity assuming
      // summary represents active/paid values, typically we should recalculate summary exactly.
      await _db
          .collection(AppConstants.collectionExpenses)
          .doc(id)
          .update(expense.toFirestore());
      notifyListeners();
    } catch (e) {
      debugPrint('Error updating expense: $e');
      rethrow;
    }
  }

  Future<void> deleteExpense(String id) async {
    try {
      await _db.collection(AppConstants.collectionExpenses).doc(id).delete();
      notifyListeners();
    } catch (e) {
      debugPrint('Error deleting expense: $e');
      rethrow;
    }
  }

  // ─── Payment tracking ───────────────────────────────────────────────────────
  Future<void> recordPayment(String expenseId, ExpensePayment payment, {int cyclesPaid = 1}) async {
    if (payment.amount <= 0) {
      throw Exception('Payment amount must be greater than zero.');
    }

    try {
      final docRef =
          _db.collection(AppConstants.collectionExpenses).doc(expenseId);

      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(docRef);
        if (!doc.exists) throw Exception('Expense not found');

        final expense = ExpenseModel.fromFirestore(doc);
        if (expense.paymentHistory.any((p) => p.id == payment.id)) {
          return;
        }
        final summaryRefs = <String, DocumentReference<Map<String, dynamic>>>{};
        final summaryDocs = <String, DocumentSnapshot<Map<String, dynamic>>>{};

        for (final branchId in expense.branchIds.where((id) => id.isNotEmpty)) {
          final ref = _expenseSummaryRef(branchId, payment.paidAt);
          summaryRefs[branchId] = ref;
          summaryDocs[branchId] = await transaction.get(ref);
        }

        final updatedHistory = List<ExpensePayment>.from(expense.paymentHistory)
          ..add(payment);

        DateTime? nextDue = expense.nextDueDate;
        ExpenseStatus newStatus = expense.status;

        if (expense.frequency == ExpenseFrequency.oneTime) {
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
          lastPaidDate: payment.paidAt,
          nextDueDate: nextDue,
          status: newStatus,
          updatedAt: DateTime.now(),
        );

        transaction.update(docRef, updatedExpense.toFirestore());
        for (final entry in summaryRefs.entries) {
          _writeExpenseSummary(
            transaction: transaction,
            ref: entry.value,
            existingDoc: summaryDocs[entry.key],
            branchId: entry.key,
            date: payment.paidAt,
            incrementAmount: payment.amount,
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
    await _db
        .collection(AppConstants.collectionExpenses)
        .doc(expenseId)
        .update({
      'status': ExpenseStatus.paused.name,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> resumeExpense(String expenseId) async {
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
    if (branchIds.isEmpty) return Stream.value([]);

    return _db
        .collection(AppConstants.collectionExpenses)
        .where('branchIds', arrayContainsAny: branchIds.take(10).toList())
        .orderBy('createdAt', descending: true)
        .limit(500) // Safety net: cap expense document retrieval
        .snapshots()
        .map((snapshot) => snapshot.docs
            .map((doc) => ExpenseModel.fromFirestore(doc))
            .toList());
  }

  Future<List<ExpenseModel>> getExpensesByDateRange(
      List<String> branchIds, DateTime start, DateTime end) async {
    if (branchIds.isEmpty) return [];

    try {
      final snapshot = await _db
          .collection(AppConstants.collectionExpenses)
          .where('branchIds', arrayContainsAny: branchIds.take(10).toList())
          .get();

      final expenses =
          snapshot.docs.map((doc) => ExpenseModel.fromFirestore(doc)).toList();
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
    if (branchIds.isEmpty) return [];

    try {
      final now = DateTime.now();
      final targetDate = now.add(Duration(days: withinDays));

      final snapshot = await _db
          .collection(AppConstants.collectionExpenses)
          .where('branchIds', arrayContainsAny: branchIds.take(10).toList())
          .where('status', isEqualTo: ExpenseStatus.active.name)
          .where('nextDueDate', isGreaterThanOrEqualTo: Timestamp.fromDate(now))
          .where('nextDueDate',
              isLessThanOrEqualTo: Timestamp.fromDate(targetDate))
          .orderBy('nextDueDate', descending: false)
          .get();

      return snapshot.docs
          .map((doc) => ExpenseModel.fromFirestore(doc))
          .toList();
    } catch (e) {
      debugPrint('Error fetching due soon expenses: $e');
      return [];
    }
  }

  Future<List<ExpenseModel>> getOverdueExpenses(List<String> branchIds) async {
    if (branchIds.isEmpty) return [];

    try {
      final now = DateTime.now();

      final snapshot = await _db
          .collection(AppConstants.collectionExpenses)
          .where('branchIds', arrayContainsAny: branchIds.take(10).toList())
          .where('status', isEqualTo: ExpenseStatus.active.name)
          .where('nextDueDate', isLessThan: Timestamp.fromDate(now))
          .orderBy('nextDueDate', descending: false)
          .get();

      return snapshot.docs
          .map((doc) => ExpenseModel.fromFirestore(doc))
          .toList();
    } catch (e) {
      debugPrint('Error fetching overdue expenses: $e');
      return [];
    }
  }

  // ─── Analytics ────────────────────────────────────────────────────────────
  Future<Map<String, double>> getExpensesByCategory(
      List<String> branchIds, DateTime start, DateTime end) async {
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
      categorySums[catName] = (categorySums[catName] ?? 0) + paidInRange;
    }

    return categorySums;
  }

  Future<double> getTotalExpensesForMonth(
      List<String> branchIds, DateTime month) async {
    final start = DateTime(month.year, month.month, 1);
    final end = DateTime(month.year, month.month + 1, 0, 23, 59, 59);

    final expenses = await getExpensesByDateRange(branchIds, start, end);
    return expenses.fold<double>(0.0, (total, exp) {
      final paid = exp.paymentHistory
          .where((payment) => _isInRange(payment.paidAt, start, end))
          .fold<double>(
              0.0, (paymentSum, payment) => paymentSum + payment.amount);
      if (paid > 0) return total + paid;
      if (exp.paymentHistory.isEmpty && _isInRange(exp.startDate, start, end)) {
        return total + exp.amount;
      }
      return total;
    });
  }

  // ─── Internal Helpers ─────────────────────────────────────────────────────
  DateTime _calculateNextDueDate(
      DateTime baseDate, ExpenseFrequency frequency) {
    switch (frequency) {
      case ExpenseFrequency.daily:
        return baseDate.add(const Duration(days: 1));
      case ExpenseFrequency.weekly:
        return baseDate.add(const Duration(days: 7));
      case ExpenseFrequency.monthly:
        return DateTime(baseDate.year, baseDate.month + 1, baseDate.day);
      case ExpenseFrequency.quarterly:
        return DateTime(baseDate.year, baseDate.month + 3, baseDate.day);
      case ExpenseFrequency.yearly:
        return DateTime(baseDate.year + 1, baseDate.month, baseDate.day);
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
}
