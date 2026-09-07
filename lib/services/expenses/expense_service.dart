import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../Models/expense_model.dart';
import '../../constants.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../ingredients/ingredient_service.dart';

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
        final amount = _sanitizeMoney(entry.value);
        if (amount > 0) {
          sanitized[entry.key] = amount;
        }
      }
      await _db
          .collection('settings')
          .doc('expense_budgets_$budgetBranchScope')
          .set(sanitized);
      _categoryBudgets = Map<String, double>.from(sanitized);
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

  Future<void> addExpenseWithStockUpdate(
    ExpenseModel expense, {
    required IngredientService ingredientService,
    required String recordedBy,
    String? recordedByName,
    String? recordedByEmail,
    String? recordedByUid,
  }) async {
    await ConnectionUtils.requireOnline(action: 'add expenses');
    try {
      final normalizedBranchIds = normalizeBranchIds(expense.branchIds);
      if (normalizedBranchIds.isEmpty) {
        throw Exception('Expense must be assigned to at least one branch.');
      }
      if (expense.purchasedIngredients.isNotEmpty &&
          normalizedBranchIds.length > 1) {
        throw Exception(
            'Ingredient stock update requires a single branch. Select one branch to process stock updates.');
      }

      final docRef = expense.id.trim().isNotEmpty
          ? _db.collection(AppConstants.collectionExpenses).doc(expense.id)
          : _db.collection(AppConstants.collectionExpenses).doc();
      final newExpense =
          expense.copyWith(id: docRef.id, branchIds: normalizedBranchIds);
      await docRef.set(newExpense.toFirestore());

      if (newExpense.purchasedIngredients.isNotEmpty) {
        final targetBranch = normalizedBranchIds.first;
        final errors = <String>[];
        await Future.wait(
          newExpense.purchasedIngredients.map((item) async {
            try {
              await ingredientService.adjustStock(
                ingredientId: item.ingredientId,
                branchIds: [targetBranch],
                delta: item.quantity,
                movementType: 'expense_purchase',
                reason:
                    'Direct purchase recorded via Expense: ${newExpense.title}',
                recordedBy: recordedBy,
                recordedByName: recordedByName,
                recordedByEmail: recordedByEmail,
                recordedByUid: recordedByUid,
                referenceId: newExpense.id,
                expiryDate: item.expiryDate,
              );
            } catch (e) {
              errors.add('${item.ingredientName}: $e');
            }
          }),
        );
        if (errors.isNotEmpty) {
          debugPrint('Some ingredient stock updates failed: ${errors.join(', ')}');
        }
      }

      notifyListeners();
    } catch (e) {
      debugPrint('Error adding expense with stock update: $e');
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

      final docRef = _db.collection(AppConstants.collectionExpenses).doc(id);
      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(docRef);
        if (!doc.exists) throw Exception('Expense not found');
        final oldExpense = ExpenseModel.fromFirestore(doc);
        final oldPolicy = ExpenseMutationPolicy.fromExpense(oldExpense);
        if (oldPolicy.isCancelledOrVoided) {
          throw Exception(
              'This expense is cancelled or voided and can no longer be edited.');
        }
        
        final safeExpense = oldPolicy.isSourceLinked
            ? _sourceSafeExpenseUpdate(oldExpense, expense)
            : expense;
        final safeBranchIds = oldPolicy.isSourceLinked
            ? normalizeBranchIds(oldExpense.branchIds)
            : normalizedBranchIds;
        final oldBranchIds = normalizeBranchIds(oldExpense.branchIds);
        final newBranchIds = safeBranchIds;
        
        final branchListChanged = oldBranchIds.length != newBranchIds.length ||
            !oldBranchIds.every(newBranchIds.contains);
        
        if (branchListChanged) {
          // 1. Decrement old branches summaries
          final int oldBranchCount = oldBranchIds.length;
          for (final payment in oldExpense.paymentHistory) {
            final double oldProrated = oldBranchCount > 0 
                ? _sanitizeMoney(payment.amount / oldBranchCount)
                : payment.amount;
            for (final branchId in oldBranchIds) {
              final ref = _expenseSummaryRef(branchId, payment.paidAt);
              final summaryDoc = await transaction.get(ref);
              if (summaryDoc.exists) {
                transaction.update(ref, {
                  'totalExpenses': FieldValue.increment(-oldProrated),
                  'totalPaidExpenses': FieldValue.increment(-oldProrated),
                  'expenseCount': FieldValue.increment(-1),
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }
            }
          }
          
          // 2. Increment new branches summaries
          final int newBranchCount = newBranchIds.length;
          for (final payment in oldExpense.paymentHistory) {
            final double newProrated = newBranchCount > 0
                ? _sanitizeMoney(payment.amount / newBranchCount)
                : payment.amount;
            for (final branchId in newBranchIds) {
              final ref = _expenseSummaryRef(branchId, payment.paidAt);
              final summaryDoc = await transaction.get(ref);
              _writeExpenseSummary(
                transaction: transaction,
                ref: ref,
                existingDoc: summaryDoc,
                branchId: branchId,
                date: payment.paidAt,
                incrementAmount: newProrated,
              );
            }
          }
        }
        
        transaction.update(docRef, safeExpense.copyWith(
          branchIds: safeBranchIds,
          updatedAt: DateTime.now(),
        ).toFirestore());
        _writeAuditEvent(
          transaction,
          action: oldPolicy.isSourceLinked
              ? 'expense_notes_updated'
              : 'expense_updated',
          expenseId: id,
          expense: oldExpense,
          status: 'success',
          actorId: '',
          actorName: '',
          metadata: {
            if (oldPolicy.isSourceLinked) 'lockedCoreFields': true,
          },
        );
      });
      notifyListeners();
    } catch (e) {
      debugPrint('Error updating expense: $e');
      rethrow;
    }
  }

  Future<void> deleteExpense(String id, {
    String? deletedBy,
    String? deletedByName,
  }) async {
    await ConnectionUtils.requireOnline(action: 'delete expenses');
    try {
      final docRef = _db.collection(AppConstants.collectionExpenses).doc(id);
      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(docRef);
        if (!doc.exists) return;
        final expense = ExpenseModel.fromFirestore(doc);
        final policy = ExpenseMutationPolicy.fromExpense(expense);
        if (!policy.canHardDelete) {
          _writeAuditEvent(
            transaction,
            action: 'expense_delete_blocked',
            expenseId: id,
            expense: expense,
            status: 'blocked',
            actorId: deletedBy ?? '',
            actorName: deletedByName ?? '',
            metadata: {
              'sourceType': policy.sourceType.name,
              'hasPayments': policy.hasPayments,
              'isCancelledOrVoided': policy.isCancelledOrVoided,
            },
          );
          throw Exception(_deleteBlockedMessage(policy));
        }
        
        await _reversePaymentSummaries(transaction, expense);
        _writeAuditEvent(
          transaction,
          action: 'expense_deleted',
          expenseId: id,
          expense: expense,
          status: 'success',
          actorId: deletedBy ?? '',
          actorName: deletedByName ?? '',
        );
        transaction.delete(docRef);
      });
      notifyListeners();
    } catch (e) {
      debugPrint('Error deleting expense: $e');
      rethrow;
    }
  }

  Future<void> voidExpense(
    String id, {
    required String reason,
    required String voidedBy,
    required String voidedByName,
    bool allowSourceLinked = false,
  }) async {
    await ConnectionUtils.requireOnline(action: 'void expenses');
    final cleanReason = reason.trim().isEmpty ? 'No reason provided' : reason.trim();
    try {
      final docRef = _db.collection(AppConstants.collectionExpenses).doc(id);
      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(docRef);
        if (!doc.exists) throw Exception('Expense not found');
        final expense = ExpenseModel.fromFirestore(doc);
        final policy = ExpenseMutationPolicy.fromExpense(expense);
        if (policy.isCancelledOrVoided) return;
        if (policy.isSourceLinked && !allowSourceLinked) {
          _writeAuditEvent(
            transaction,
            action: 'expense_void_blocked',
            expenseId: id,
            expense: expense,
            status: 'blocked',
            actorId: voidedBy,
            actorName: voidedByName,
            metadata: {
              'sourceType': policy.sourceType.name,
              'reason': cleanReason,
            },
          );
          throw Exception(
              '${policy.sourceLabel} must be reversed from its source module.');
        }

        final paidTotal = _paidAmount(expense);
        final sourceLinkedWithPayments = policy.isSourceLinked && paidTotal > 0.01;
        if (sourceLinkedWithPayments) {
          transaction.set(docRef, {
            'payableStatus': 'manager_review_required',
            'sourceCancellationStatus': 'manager_review_required',
            'sourceCancellationReason': cleanReason,
            'sourceCancelledAt': FieldValue.serverTimestamp(),
            'sourceCancelledBy': voidedBy,
            'sourceCancelledByName': voidedByName,
            'paidAmount': paidTotal,
            'balanceDue': (expense.amount - paidTotal)
                .clamp(0.0, double.infinity)
                .toDouble(),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
          _writeAuditEvent(
            transaction,
            action: 'expense_source_cancel_review_required',
            expenseId: id,
            expense: expense,
            status: 'manager_review_required',
            actorId: voidedBy,
            actorName: voidedByName,
            metadata: {
              'reason': cleanReason,
              'paidAmount': paidTotal,
            },
          );
          return;
        }

        await _reversePaymentSummaries(transaction, expense);
        transaction.set(docRef, {
          'status': ExpenseStatus.cancelled.name,
          'payableStatus': policy.isSourceLinked ? 'cancelled' : 'voided',
          'voidedAt': FieldValue.serverTimestamp(),
          'voidedBy': voidedBy,
          'voidedByName': voidedByName,
          'voidReason': cleanReason,
          'cancelledAt': FieldValue.serverTimestamp(),
          'cancelledBy': voidedBy,
          'cancelledByName': voidedByName,
          'paidAmount': paidTotal,
          'balanceDue': 0.0,
          'nextDueDate': null,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        _writeAuditEvent(
          transaction,
          action: policy.isSourceLinked ? 'expense_source_cancelled' : 'expense_voided',
          expenseId: id,
          expense: expense,
          status: 'success',
          actorId: voidedBy,
          actorName: voidedByName,
          metadata: {
            'reason': cleanReason,
            'sourceType': policy.sourceType.name,
            'reversedSummaryPayments': expense.paymentHistory.length,
          },
        );
      });
      notifyListeners();
    } catch (e) {
      debugPrint('Error voiding expense: $e');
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
        final policy = ExpenseMutationPolicy.fromExpense(expense);
        if (!policy.canRecordPaymentFor(expense)) {
          throw Exception(_paymentBlockedMessage(policy, expense));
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
        final isBalanceTracked = isPayable || expense.frequency == ExpenseFrequency.oneTime;
        final paidBefore = expense.paymentHistory
            .fold<double>(0.0, (runningSum, existing) => runningSum + existing.amount);
        final paidAfter = _sanitizeMoney(paidBefore + safePayment.amount);
        final remainingBefore = _sanitizeMoney((expense.amount - paidBefore)
            .clamp(0.0, double.infinity)
            .toDouble());

        if (isBalanceTracked && safePayment.amount > remainingBefore + 0.01) {
          throw Exception(
              'Payment exceeds the remaining payable balance of QAR ${remainingBefore.toStringAsFixed(2)}.');
        }
        if (isBalanceTracked && remainingBefore <= 0.01) {
          throw Exception('This expense has already been fully paid.');
        }

        DateTime? nextDue = expense.nextDueDate;
        ExpenseStatus newStatus = expense.status;

        if (isPayable || expense.frequency == ExpenseFrequency.oneTime) {
          final isCompleted = paidAfter + 0.01 >= expense.amount;
          newStatus = isCompleted ? ExpenseStatus.completed : ExpenseStatus.active;
          nextDue = isCompleted
              ? null
              : (expense.nextDueDate ?? expense.startDate);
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
        if (isBalanceTracked) {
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
            ? _sanitizeMoney(safePayment.amount / branchCount)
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
        _writeAuditEvent(
          transaction,
          action: 'expense_payment_recorded',
          expenseId: expenseId,
          expense: expense,
          status: 'success',
          actorId: safePayment.paidBy,
          actorName: safePayment.paidByName,
          metadata: {
            'paymentId': safePayment.id,
            'amount': safePayment.amount,
            'paidAt': Timestamp.fromDate(safePayment.paidAt),
          },
        );
      });
      notifyListeners();
    } catch (e) {
      debugPrint('Error recording payment: $e');
      rethrow;
    }
  }

  Future<void> pauseExpense(String expenseId) async {
    await ConnectionUtils.requireOnline(action: 'pause expenses');
    final docRef = _db.collection(AppConstants.collectionExpenses).doc(expenseId);
    await _db.runTransaction((transaction) async {
      final doc = await transaction.get(docRef);
      if (!doc.exists) return;
      final expense = ExpenseModel.fromFirestore(doc);
      final policy = ExpenseMutationPolicy.fromExpense(expense);
      if (!policy.canEditCoreFields) {
        throw Exception('This expense cannot be paused from Expenses.');
      }
      transaction.update(docRef, {
        'status': ExpenseStatus.paused.name,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  Future<void> resumeExpense(String expenseId) async {
    await ConnectionUtils.requireOnline(action: 'resume expenses');
    final docRef = _db.collection(AppConstants.collectionExpenses).doc(expenseId);
    await _db.runTransaction((transaction) async {
      final doc = await transaction.get(docRef);
      if (!doc.exists) return;
      final expense = ExpenseModel.fromFirestore(doc);
      final policy = ExpenseMutationPolicy.fromExpense(expense);
      if (!policy.canEditCoreFields) {
        throw Exception('This expense cannot be resumed from Expenses.');
      }
      transaction.update(docRef, {
        'status': ExpenseStatus.active.name,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  // ─── Queries ──────────────────────────────────────────────────────────────
  Future<List<ExpenseModel>> fetchExpenses(List<String> branchIds) async {
    final normalizedBranchIds = normalizeBranchIds(branchIds);
    if (normalizedBranchIds.isEmpty) return [];

    try {
      final docs = await _fetchExpenseDocsForBranches(normalizedBranchIds);
      final expenses = docs
          .map((doc) => ExpenseModel.fromFirestore(doc))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return expenses
          .where((expense) =>
              branchMatches(expense.branchIds, normalizedBranchIds))
          .toList();
    } catch (e) {
      debugPrint('Error fetching expenses for branches: $e');
      return [];
    }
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
        if (isCancelledOrVoided(expense)) return false;
        // 1. Any actual payments in the range
        final hasPaymentInRange = expense.paymentHistory
            .any((payment) => _isInRange(payment.paidAt, start, end));
        if (hasPaymentInRange) return true;

        // 2. Active recurring expenses that started before or during the range
        if (expense.isRecurring &&
            expense.status != ExpenseStatus.cancelled &&
            !expense.startDate.isAfter(end)) {
          if (expense.endDate != null && expense.endDate!.isBefore(start)) {
            return false;
          }
          return true;
        }

        // 3. One-time expenses with startDate falling in the range
        if (!expense.isRecurring &&
            expense.status != ExpenseStatus.cancelled &&
            _isInRange(expense.startDate, start, end)) {
          return true;
        }

        return false;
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
      final amount = calculateSpentOrDue(exp, start, end, normalizedBranchIds);
      if (amount > 0) {
        categorySums[catName] = (categorySums[catName] ?? 0.0) + amount;
      }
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
      return total + calculateSpentOrDue(exp, start, end, normalizedBranchIds);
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
      if (isCancelledOrVoided(expense)) continue;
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
        return baseDate.isUtc
            ? DateTime.utc(baseDate.year, baseDate.month, baseDate.day + 1,
                baseDate.hour, baseDate.minute, baseDate.second)
            : DateTime(baseDate.year, baseDate.month, baseDate.day + 1,
                baseDate.hour, baseDate.minute, baseDate.second);
      case ExpenseFrequency.weekly:
        return baseDate.isUtc
            ? DateTime.utc(baseDate.year, baseDate.month, baseDate.day + 7,
                baseDate.hour, baseDate.minute, baseDate.second)
            : DateTime(baseDate.year, baseDate.month, baseDate.day + 7,
                baseDate.hour, baseDate.minute, baseDate.second);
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

  static double calculateSpentOrDue(ExpenseModel e, DateTime start, DateTime end, List<String> branchIds) {
    if (isCancelledOrVoided(e)) return 0.0;
    final proration = prorationFactorForBranches(e.branchIds, branchIds);
    if (proration <= 0) return 0.0;

    // 1. Sum all actual payments in the range
    double paidInRange = 0.0;
    for (var p in e.paymentHistory) {
      if (!p.paidAt.isBefore(start) && !p.paidAt.isAfter(end)) {
        paidInRange += p.amount;
      }
    }

    // 2. Identify unpaid cycles falling in the range
    double unpaidDueInRange = 0.0;
    if (e.status != ExpenseStatus.cancelled && e.status != ExpenseStatus.paused) {
      if (e.frequency == ExpenseFrequency.oneTime) {
        // One-time: if startDate is in range, and total paid < amount
        if (!e.startDate.isBefore(start) && !e.startDate.isAfter(end)) {
          final totalPaid = e.paymentHistory.fold<double>(0.0, (acc, p) => acc + p.amount);
          if (totalPaid < e.amount) {
            unpaidDueInRange += (e.amount - totalPaid);
          }
        }
      } else {
        // Recurring: generate cycle dates from startDate until the end date or now
        DateTime cycleDate = e.startDate;
        final limitDate = e.endDate != null && e.endDate!.isBefore(end) ? e.endDate! : end;
        
        int cycleIndex = 0;
        while (!cycleDate.isAfter(limitDate)) {
          if (!cycleDate.isBefore(start) && !cycleDate.isAfter(end)) {
            // Check if this cycle is unpaid.
            final totalPaidInHistory = e.paymentHistory.fold<double>(0.0, (acc, p) => acc + p.amount);
            final totalDueUpToCycle = (cycleIndex + 1) * e.amount;
            
            if (totalPaidInHistory < totalDueUpToCycle) {
              // This cycle is at least partially unpaid
              final unpaidForThisCycle = (totalDueUpToCycle - totalPaidInHistory).clamp(0.0, e.amount);
              unpaidDueInRange += unpaidForThisCycle;
            }
          }
          cycleDate = _calculateNextDueDate(cycleDate, e.frequency);
          cycleIndex++;
          if (cycleIndex > 1000) break; // safety break
        }
      }
    }

    return (paidInRange + unpaidDueInRange) * proration;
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

  static bool isCancelledOrVoided(ExpenseModel expense) =>
      ExpenseMutationPolicy.fromExpense(expense).isCancelledOrVoided;

  static bool canRecordPayment(ExpenseModel expense) =>
      ExpenseMutationPolicy.fromExpense(expense).canRecordPaymentFor(expense);

  static ExpenseModel _sourceSafeExpenseUpdate(
    ExpenseModel oldExpense,
    ExpenseModel requested,
  ) {
    return oldExpense.copyWith(
      description: requested.description,
      receiptUrl: requested.receiptUrl,
      attachments: requested.attachments,
      updatedAt: DateTime.now(),
    );
  }

  Future<void> _reversePaymentSummaries(
    Transaction transaction,
    ExpenseModel expense,
  ) async {
    final normalizedBranchIds = normalizeBranchIds(expense.branchIds);
    final int branchCount = normalizedBranchIds.length;
    if (branchCount == 0 || expense.paymentHistory.isEmpty) return;

    for (final payment in expense.paymentHistory) {
      final double proratedAmount = _sanitizeMoney(payment.amount / branchCount);
      for (final branchId in normalizedBranchIds) {
        final summaryRef = _expenseSummaryRef(branchId, payment.paidAt);
        final summaryDoc = await transaction.get(summaryRef);
        if (summaryDoc.exists) {
          transaction.update(summaryRef, {
            'totalExpenses': FieldValue.increment(-proratedAmount),
            'totalPaidExpenses': FieldValue.increment(-proratedAmount),
            'expenseCount': FieldValue.increment(-1),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      }
    }
  }

  void _writeAuditEvent(
    Transaction transaction, {
    required String action,
    required String expenseId,
    required ExpenseModel expense,
    required String status,
    required String actorId,
    required String actorName,
    Map<String, dynamic> metadata = const {},
  }) {
    if (action == 'expense_deleted') return;
    final policy = ExpenseMutationPolicy.fromExpense(expense);
    final event = {
      'action': action,
      'expenseId': expenseId,
      'expenseTitle': expense.title,
      'branchIds': normalizeBranchIds(expense.branchIds),
      'sourceType': policy.sourceType.name,
      'status': status,
      'actorId': actorId,
      'actorName': actorName,
      'expenseStatus': expense.status.name,
      'paymentCount': expense.paymentHistory.length,
      'paidAmount': _paidAmount(expense),
      'amount': expense.amount,
      'createdAt': Timestamp.fromDate(DateTime.now()),
      if (metadata.isNotEmpty) 'metadata': metadata,
    };
    transaction.set(
      _db.collection(AppConstants.collectionExpenses).doc(expenseId),
      {
        'lastAuditEvent': event,
        'lastAuditAt': FieldValue.serverTimestamp(),
        'auditTrail': FieldValue.arrayUnion([event]),
      },
      SetOptions(merge: true),
    );
  }

  static double _paidAmount(ExpenseModel expense) {
    final historyTotal = expense.paymentHistory.fold<double>(
      0.0,
      (runningTotal, payment) => runningTotal + payment.amount,
    );
    final explicitPaid = _safeMoney(expense.extraFields['paidAmount']);
    return historyTotal > explicitPaid ? historyTotal : explicitPaid;
  }

  static String _deleteBlockedMessage(ExpenseMutationPolicy policy) {
    if (policy.isCancelledOrVoided) {
      return 'This expense is already cancelled or voided and is kept for audit history.';
    }
    if (policy.isSourceLinked) {
      return '${policy.sourceLabel} cannot be deleted from Expenses. ${policy.protectedActionLabel}';
    }
    if (policy.hasPayments) {
      return 'This expense has payment history. Void it instead of deleting it.';
    }
    return 'This expense cannot be deleted.';
  }

  static String _paymentBlockedMessage(
    ExpenseMutationPolicy policy,
    ExpenseModel expense,
  ) {
    if (policy.isCancelledOrVoided) {
      return 'This expense is cancelled or voided and cannot receive payments.';
    }
    if (policy.isManagerReviewRequired) {
      return 'This payable needs manager review before another payment can be recorded.';
    }
    if (expense.status == ExpenseStatus.completed ||
        (policy.balanceDue <= 0.01 && _isPayableExpense(expense))) {
      return 'This payable has already been fully paid.';
    }
    if (expense.status == ExpenseStatus.paused) {
      return 'Resume this expense before recording a payment.';
    }
    return 'Payment cannot be recorded for this expense.';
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
    return baseDate.isUtc
        ? DateTime.utc(
            targetYear,
            targetMonth,
            day,
            baseDate.hour,
            baseDate.minute,
            baseDate.second,
            baseDate.millisecond,
            baseDate.microsecond,
          )
        : DateTime(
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
