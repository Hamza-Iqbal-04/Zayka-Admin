// lib/services/analytics/ledger_service.dart
// Unified Business Activity Log & Audit Ledger Service
// Aggregates real-time financial and operational transactions across:
// 1. Orders (Sales Revenue)
// 2. Waste Entries (Spoilage / Loss)
// 3. Operating Expenses (Expenses / Accruals)
// 4. Purchase Orders (Procurement Outflow)
// 5. Payroll Runs (Labour Cost)
// 6. Stock Transfers (Inter-branch movements)

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../../constants.dart';
import '../../Models/expense_model.dart';
import '../../Widgets/TimeUtils.dart';
import '../expenses/expense_service.dart';

enum LedgerEntryType {
  sales,
  waste,
  expense,
  purchase,
  payroll,
  transfer,
  unknown,
}

extension LedgerEntryTypeExtension on LedgerEntryType {
  String get displayName {
    switch (this) {
      case LedgerEntryType.sales:
        return 'Sales Revenue';
      case LedgerEntryType.waste:
        return 'Waste & Spoilage';
      case LedgerEntryType.expense:
        return 'Operating Expense';
      case LedgerEntryType.purchase:
        return 'Purchase Order';
      case LedgerEntryType.payroll:
        return 'Payroll & Labour';
      case LedgerEntryType.transfer:
        return 'Stock Transfer';
      case LedgerEntryType.unknown:
        return 'Activity Log';
    }
  }

  IconData get icon {
    switch (this) {
      case LedgerEntryType.sales:
        return Icons.payments_outlined;
      case LedgerEntryType.waste:
        return Icons.delete_outline;
      case LedgerEntryType.expense:
        return Icons.receipt_long_outlined;
      case LedgerEntryType.purchase:
        return Icons.inventory_2_outlined;
      case LedgerEntryType.payroll:
        return Icons.engineering_outlined;
      case LedgerEntryType.transfer:
        return Icons.swap_horiz_outlined;
      case LedgerEntryType.unknown:
        return Icons.assignment_outlined;
    }
  }
}

class LedgerEntry {
  final String id;
  final DateTime timestamp;
  final LedgerEntryType type;
  final String title;
  final String description;
  final double amount;
  final bool isDebit; // true for cost/loss/expense, false for revenue/credit
  final String? branchId;
  final String sourceCollection;
  final String sourceDocId;
  final String? status;
  final String? category;
  final Map<String, dynamic>? rawDetails;

  const LedgerEntry({
    required this.id,
    required this.timestamp,
    required this.type,
    required this.title,
    required this.description,
    required this.amount,
    required this.isDebit,
    this.branchId,
    required this.sourceCollection,
    required this.sourceDocId,
    this.status,
    this.category,
    this.rawDetails,
  });

  /// Effective signed impact: positive for revenue, negative for costs/losses.
  double get signedAmount => isDebit ? -amount.abs() : amount.abs();
}

class LedgerSummary {
  final double totalRevenue;
  final double totalWasteLoss;
  final double totalExpenses;
  final double totalPurchases;
  final double totalPayroll;
  final double netCashFlow;
  final int totalCount;

  const LedgerSummary({
    required this.totalRevenue,
    required this.totalWasteLoss,
    required this.totalExpenses,
    required this.totalPurchases,
    required this.totalPayroll,
    required this.netCashFlow,
    required this.totalCount,
  });

  factory LedgerSummary.fromEntries(List<LedgerEntry> entries) {
    double rev = 0;
    double waste = 0;
    double exp = 0;
    double po = 0;
    double pay = 0;

    for (final entry in entries) {
      switch (entry.type) {
        case LedgerEntryType.sales:
          // Full-refund audit rows are emitted as isDebit:true with no matching
          // credit row — never add them to revenue.
          if (!entry.isDebit) {
            rev += entry.amount;
          }
          break;
        case LedgerEntryType.waste:
          waste += entry.amount;
          break;
        case LedgerEntryType.expense:
          exp += entry.amount;
          break;
        case LedgerEntryType.purchase:
          po += entry.amount;
          break;
        case LedgerEntryType.payroll:
          pay += entry.amount;
          break;
        case LedgerEntryType.transfer:
        case LedgerEntryType.unknown:
          break;
      }
    }

    // Exclude non-cash waste from net cash flow calculation.
    final net = rev - (exp + po + pay);

    return LedgerSummary(
      totalRevenue: rev,
      totalWasteLoss: waste,
      totalExpenses: exp,
      totalPurchases: po,
      totalPayroll: pay,
      netCashFlow: net,
      totalCount: entries.length,
    );
  }
}

class LedgerService {
  final FirebaseFirestore _db;

  LedgerService({FirebaseFirestore? firestore})
      : _db = firestore ?? FirebaseFirestore.instance;

  /// Fetches an aggregated, chronological business activity ledger
  /// combining Sales, Waste, Expenses, Purchases, Payroll, and Transfers.
  Future<List<LedgerEntry>> getLedgerEntries(
    List<String> branchIds,
    DateTime start,
    DateTime end, {
    LedgerEntryType? filterType,
    String? searchQuery,
  }) async {
    try {
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      final startOfDay = TimeUtils.startOfRestaurantDay(start);
      final endOfDay = TimeUtils.endOfRestaurantDay(end);

      // Fetch all sources in parallel for optimal speed
      final results = await Future.wait([
        _fetchSalesEntries(normalizedBranchIds, startOfDay, endOfDay),
        _fetchWasteEntries(normalizedBranchIds, startOfDay, endOfDay),
        _fetchExpenseEntries(normalizedBranchIds, startOfDay, endOfDay),
        _fetchPurchaseEntries(normalizedBranchIds, startOfDay, endOfDay),
        _fetchPayrollEntries(normalizedBranchIds, startOfDay, endOfDay),
        _fetchTransferEntries(normalizedBranchIds, startOfDay, endOfDay),
      ]);

      final allEntries = <LedgerEntry>[];
      for (final list in results) {
        allEntries.addAll(list);
      }

      // Filter by type if requested
      Iterable<LedgerEntry> filtered = allEntries;
      if (filterType != null) {
        filtered = filtered.where((e) => e.type == filterType);
      }

      // Filter by search query if provided
      if (searchQuery != null && searchQuery.trim().isNotEmpty) {
        final query = searchQuery.trim().toLowerCase();
        filtered = filtered.where((e) {
          return e.title.toLowerCase().contains(query) ||
              e.description.toLowerCase().contains(query) ||
              e.sourceDocId.toLowerCase().contains(query) ||
              (e.category != null && e.category!.toLowerCase().contains(query));
        });
      }

      // Sort descending by timestamp (newest transactions first)
      final sortedList = filtered.toList()
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

      return sortedList;
    } catch (e, st) {
      debugPrint('⚠️ [LedgerService] Error fetching ledger: $e\n$st');
      return [];
    }
  }

  // ── 1. Sales / Orders ──────────────────────────────────────────────────────
  Future<List<LedgerEntry>> _fetchSalesEntries(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      final base = _db
          .collection(AppConstants.collectionOrders)
          .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
          .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(end));

      if (branchIds.isEmpty) {
        final snap = await base.get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk =
              branchIds.sublist(i, (i + 10).clamp(0, branchIds.length));
          final snap =
              await base.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      final entries = <LedgerEntry>[];

      for (final doc in docsById.values) {
        final data = doc.data();
        final docBranches = ExpenseService.normalizeBranchIds([
          ...(data['branchIds'] as List? ?? []).map((e) => e.toString()),
          if (data['branchId'] != null) data['branchId'].toString(),
        ]);

        if (branchIds.isNotEmpty &&
            !docBranches.any((b) => branchIds.contains(b))) {
          continue;
        }

        if (!AppConstants.isRevenueOrder(data)) continue;

        final status = (data['status'] ?? data['orderStatus'] ?? '')
            .toString()
            .toLowerCase();
        final rawAmount = _doubleFromValue(data['totalAmount'] ??
            data['grandTotal'] ??
            data['amount']);
        final refunded = _doubleFromValue(
          data['refundAmount'] ?? data['refundedAmount'],
        ).clamp(0.0, rawAmount);
        final amount = (rawAmount - refunded).clamp(0.0, double.infinity);
        final timestamp = _timestampToDate(data['timestamp']) ?? start;
        final orderNum = data['orderNumber'] ?? data['orderId'] ?? doc.id;
        final customerName = data['customerName'] ?? 'Walk-in Customer';
        final itemsCount = (data['items'] as List? ?? []).length;
        final payMethod = data['paymentMethod'] ?? 'Cash/Card';

        if (amount <= 0) {
          // Keep full refunds visible as zero-net audit debit records instead of dropping them.
          if (refunded > 0) {
            entries.add(LedgerEntry(
              id: 'refund_${doc.id}',
              timestamp: timestamp,
              type: LedgerEntryType.sales,
              title: 'Refund — Order #$orderNum',
              description: '$customerName · Full refund · $payMethod',
              amount: refunded,
              isDebit: true,
              branchId: docBranches.isNotEmpty ? docBranches.first : null,
              sourceCollection: AppConstants.collectionOrders,
              sourceDocId: doc.id,
              status: 'refunded',
              category: 'Refund',
              rawDetails: data,
            ));
          }
          continue;
        }

        entries.add(LedgerEntry(
          id: 'sales_${doc.id}',
          timestamp: timestamp,
          type: LedgerEntryType.sales,
          title: 'Order #$orderNum',
          description: '$customerName · $itemsCount items · $payMethod',
          amount: amount,
          isDebit: false, // Credit / Revenue
          branchId: docBranches.isNotEmpty ? docBranches.first : null,
          sourceCollection: AppConstants.collectionOrders,
          sourceDocId: doc.id,
          status: status,
          category: payMethod.toString(),
          rawDetails: data,
        ));
      }
      return entries;
    } catch (e) {
      debugPrint('⚠️ [LedgerService] Fetch sales failed: $e');
      return [];
    }
  }

  // ── 2. Waste Entries ────────────────────────────────────────────────────────
  Future<List<LedgerEntry>> _fetchWasteEntries(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      final base = _db
          .collection(AppConstants.collectionWasteEntries)
          .where('wasteDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
          .where('wasteDate', isLessThanOrEqualTo: Timestamp.fromDate(end));

      if (branchIds.isEmpty) {
        final snap = await base.get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk =
              branchIds.sublist(i, (i + 10).clamp(0, branchIds.length));
          final snap =
              await base.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      final entries = <LedgerEntry>[];
      for (final doc in docsById.values) {
        final data = doc.data();
        final status = (data['status'] ?? '').toString().toLowerCase().trim();
        if (status == 'cancelled' ||
            status == 'canceled' ||
            status == 'void' ||
            status == 'voided' ||
            status == 'deleted' ||
            status == 'reversed') {
          continue;
        }
        final docBranches = ExpenseService.normalizeBranchIds([
          ...(data['branchIds'] as List? ?? []).map((e) => e.toString()),
          if (data['branchId'] != null) data['branchId'].toString(),
        ]);

        if (branchIds.isNotEmpty &&
            !docBranches.any((b) => branchIds.contains(b))) {
          continue;
        }

        final lossAmount = _doubleFromValue(
            data['estimatedLoss'] ?? data['lossAmount'] ?? data['cost']);
        final timestamp = _timestampToDate(data['wasteDate']) ?? start;
        final itemName = data['ingredientName'] ??
            data['dishName'] ??
            data['name'] ??
            'Wasted Dish/Item';
        final qty = data['quantity'] ?? data['qty'] ?? 1;
        final unit = data['unit'] ?? 'pcs';
        final reason = data['reason'] ?? 'Spoilage / Expired';
        final reporter = data['reportedBy'] ?? data['createdByName'] ?? 'Staff';

        entries.add(LedgerEntry(
          id: 'waste_${doc.id}',
          timestamp: timestamp,
          type: LedgerEntryType.waste,
          title: 'Discarded: $itemName',
          description: '$qty $unit · Reason: $reason · By: $reporter',
          amount: lossAmount,
          isDebit: true, // Debit / Loss
          branchId: docBranches.isNotEmpty ? docBranches.first : null,
          sourceCollection: AppConstants.collectionWasteEntries,
          sourceDocId: doc.id,
          status: 'discarded',
          category: reason.toString(),
          rawDetails: data,
        ));
      }
      return entries;
    } catch (e) {
      debugPrint('⚠️ [LedgerService] Fetch waste entries failed: $e');
      return [];
    }
  }

  // ── 3. Operating Expenses ──────────────────────────────────────────────────
  Future<List<LedgerEntry>> _fetchExpenseEntries(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      if (branchIds.isEmpty) {
        final snap = await _db.collection(AppConstants.collectionExpenses).get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk =
              branchIds.sublist(i, (i + 10).clamp(0, branchIds.length));
          final snap = await _db
              .collection(AppConstants.collectionExpenses)
              .where('branchIds', arrayContainsAny: chunk)
              .get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      final entries = <LedgerEntry>[];
      for (final doc in docsById.values) {
        final expense = ExpenseModel.fromFirestore(doc);
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
        final sourceType =
            expense.extraFields['sourceType']?.toString().toLowerCase() ?? '';
        final payableSource =
            expense.extraFields['payableSource']?.toString().toLowerCase() ?? '';
        final isProcurement = sourceType == 'purchase_order' ||
            sourceType == 'direct_receive' ||
            sourceType == 'supplier_direct_receive' ||
            payableSource == 'procurement' ||
            expense.id.startsWith('po_');
        if (isProcurement) continue; // Handled in _fetchPurchaseEntries (prevent double-count)
        final isPayroll = (sourceType == 'payroll' ||
                expense.category == ExpenseCategory.salaries ||
                expense.tags.any((t) => t.toLowerCase() == 'payroll') ||
                expense.id.startsWith('payroll_')) &&
            sourceType != 'payroll_correction';
        if (isPayroll) continue; // Handled in payroll (keep post-payment payroll_correction!)

        final proration = branchIds.isEmpty
            ? 1.0
            : ExpenseService.prorationFactorForBranches(
                expense.branchIds,
                branchIds,
              );
        if (proration <= 0) continue;

        final data = doc.data();
        if (expense.paymentHistory.isNotEmpty) {
          for (final payment in expense.paymentHistory) {
            if (payment.paidAt.isBefore(start) || payment.paidAt.isAfter(end)) {
              continue;
            }
            final amt = payment.amount * proration;
            if (amt <= 0) continue;
            entries.add(LedgerEntry(
              id: 'exp_${doc.id}_${payment.id}',
              timestamp: payment.paidAt,
              type: LedgerEntryType.expense,
              title: expense.title,
              description:
                  expense.description ?? 'Category: ${expense.category.name}',
              amount: amt,
              isDebit: true,
              branchId: expense.branchIds.isNotEmpty
                  ? expense.branchIds.first
                  : null,
              sourceCollection: AppConstants.collectionExpenses,
              sourceDocId: doc.id,
              status: expense.status.name,
              category: expense.category.name,
              rawDetails: data,
            ));
          }
          continue;
        }

        if (expense.startDate.isBefore(start) ||
            expense.startDate.isAfter(end)) {
          continue;
        }
        final amount = expense.amount * proration;
        if (amount <= 0) continue;

        entries.add(LedgerEntry(
          id: 'exp_${doc.id}',
          timestamp: expense.startDate,
          type: LedgerEntryType.expense,
          title: expense.title,
          description:
              expense.description ?? 'Category: ${expense.category.name}',
          amount: amount,
          isDebit: true,
          branchId:
              expense.branchIds.isNotEmpty ? expense.branchIds.first : null,
          sourceCollection: AppConstants.collectionExpenses,
          sourceDocId: doc.id,
          status: expense.status.name,
          category: expense.category.name,
          rawDetails: data,
        ));
      }
      return entries;
    } catch (e) {
      debugPrint('⚠️ [LedgerService] Fetch expenses failed: $e');
      return [];
    }
  }

  // ── 4. Purchase Orders ──────────────────────────────────────────────────────
  Future<List<LedgerEntry>> _fetchPurchaseEntries(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      final base = _db
          .collection(AppConstants.collectionPurchaseOrders)
          .where('orderDate', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
          .where('orderDate', isLessThanOrEqualTo: Timestamp.fromDate(end));

      if (branchIds.isEmpty) {
        final snap = await base.get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk =
              branchIds.sublist(i, (i + 10).clamp(0, branchIds.length));
          final snap =
              await base.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      final entries = <LedgerEntry>[];
      for (final doc in docsById.values) {
        final data = doc.data();
        final status = (data['status'] ?? '').toString().toLowerCase().trim();
        if (status == 'draft' ||
            status == 'cancelled' ||
            status == 'canceled' ||
            status == 'deleted' ||
            status == 'rejected' ||
            status == 'request_pending' ||
            status == 'request_rejected') {
          continue;
        }
        final docBranches = ExpenseService.normalizeBranchIds([
          ...(data['branchIds'] as List? ?? []).map((e) => e.toString()),
          if (data['branchId'] != null) data['branchId'].toString(),
        ]);

        if (branchIds.isNotEmpty &&
            !docBranches.any((b) => branchIds.contains(b))) {
          continue;
        }

        final proration = branchIds.isEmpty
            ? 1.0
            : ExpenseService.prorationFactorForBranches(
                docBranches,
                branchIds,
              );
        final amount = _doubleFromValue(data['totalAmount'] ?? data['amount']) *
            proration;
        if (amount <= 0) continue;

        final timestamp = _timestampToDate(data['orderDate']) ?? start;
        final poNum = data['poNumber'] ?? data['orderNumber'] ?? doc.id;
        final supplierName = data['supplierName'] ?? 'Supplier Procurement';

        entries.add(LedgerEntry(
          id: 'po_${doc.id}',
          timestamp: timestamp,
          type: LedgerEntryType.purchase,
          title: 'PO #$poNum — $supplierName',
          description: 'Inventory procurement order · Status: $status',
          amount: amount,
          isDebit: true, // Debit / Outflow
          branchId: docBranches.isNotEmpty ? docBranches.first : null,
          sourceCollection: AppConstants.collectionPurchaseOrders,
          sourceDocId: doc.id,
          status: status,
          category: 'Procurement',
          rawDetails: data,
        ));
      }
      return entries;
    } catch (e) {
      debugPrint('⚠️ [LedgerService] Fetch purchase orders failed: $e');
      return [];
    }
  }

  // ── 5. Payroll Runs ────────────────────────────────────────────────────────
  Future<List<LedgerEntry>> _fetchPayrollEntries(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      final payrollBase = _db.collection('payroll_runs');
      if (branchIds.isEmpty) {
        final snap = await payrollBase.limit(500).get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk = branchIds.sublist(
            i,
            (i + 10).clamp(0, branchIds.length),
          );
          final snap = await payrollBase
              .where('branchIds', arrayContainsAny: chunk)
              .limit(500)
              .get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }
      final entries = <LedgerEntry>[];

      for (final doc in docsById.values) {
        final data = doc.data();

        // Status filter: Only approved or paid payroll runs belong on the activity ledger
        final status = (data['status'] ?? '').toString().toLowerCase().trim();
        if (status == 'cancelled' ||
            status == 'canceled' ||
            status == 'void' ||
            status == 'voided' ||
            status == 'deleted' ||
            status == 'rejected' ||
            status == 'draft' ||
            status == 'reopened') {
          continue;
        }

        // Branch scope filter (deduplicated so scalar branchId never skews proration)
        final docBranches = ExpenseService.normalizeBranchIds([
          ...(data['branchIds'] as List? ?? []).map((e) => e.toString()),
          if (data['branchId'] != null) data['branchId'].toString(),
        ]);

        if (branchIds.isNotEmpty &&
            !docBranches.any((b) => branchIds.contains(b))) {
          continue;
        }

        final runDate = _timestampToDate(
          data['runAt'] ?? data['startDate'] ?? data['periodStart'] ?? data['createdAt'],
        );
        if (runDate == null) continue;
        if (runDate.isBefore(start) || runDate.isAfter(end)) continue;

        final rawAmount = _doubleFromValue(
          data['adjustedTotalNetPay'] ?? data['totalNetPay'] ?? data['totalCost'],
        );
        if (rawAmount <= 0) continue;

        // Prorate multi-branch payroll runs evenly across assigned branches
        // (matching ProfitLossService & FinancialStatementService) when scoped.
        double proration = 1.0;
        if (branchIds.isNotEmpty && docBranches.isNotEmpty) {
          final overlap = docBranches.where(branchIds.contains).length;
          proration = overlap / docBranches.length;
        }
        final amount = rawAmount * proration;
        if (amount <= 0) continue;

        final title = data['title'] ?? 'Monthly Staff Payroll';
        final staffCount = (data['summaries'] as List?)?.length ?? data['staffCount'] ?? 0;
        final monthName = data['monthName'] ?? '${runDate.month}/${runDate.year}';

        entries.add(LedgerEntry(
          id: 'payroll_${doc.id}',
          timestamp: runDate,
          type: LedgerEntryType.payroll,
          title: '$title ($monthName)',
          description: 'Disbursed labour payout for $staffCount staff members',
          amount: amount,
          isDebit: true, // Debit / Labour Cost
          branchId: docBranches.isNotEmpty ? docBranches.first : (branchIds.isNotEmpty ? branchIds.first : null),
          sourceCollection: 'payroll_runs',
          sourceDocId: doc.id,
          status: status.isNotEmpty ? status : 'approved',
          category: 'Labour',
          rawDetails: data,
        ));
      }
      return entries;
    } catch (e) {
      debugPrint('⚠️ [LedgerService] Fetch payroll runs failed: $e');
      return [];
    }
  }

  // ── 6. Stock Transfers ─────────────────────────────────────────────────────
  Future<List<LedgerEntry>> _fetchTransferEntries(
    List<String> branchIds,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      final base = _db
          .collection(AppConstants.collectionStockTransfers)
          .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
          .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(end));

      if (branchIds.isEmpty) {
        final snap = await base.get();
        for (final doc in snap.docs) {
          docsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk =
              branchIds.sublist(i, (i + 10).clamp(0, branchIds.length));
          final snap =
              await base.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      }

      final entries = <LedgerEntry>[];
      for (final doc in docsById.values) {
        final data = doc.data();
        final createdAt = _timestampToDate(data['createdAt'] ?? data['transferDate']);
        if (createdAt == null) continue;

        if (createdAt.isBefore(start) || createdAt.isAfter(end)) continue;

        final fromBranch =
            (data['sourceBranchId'] ?? data['fromBranchId'] ?? '').toString();
        final toBranch =
            (data['destinationBranchId'] ?? data['toBranchId'] ?? '')
                .toString();

        if (branchIds.isNotEmpty &&
            !branchIds.contains(fromBranch) &&
            !branchIds.contains(toBranch)) {
          continue;
        }

        double itemsTotal = 0;
        final rawItems = data['items'];
        if (rawItems is List) {
          for (final raw in rawItems) {
            if (raw is! Map) continue;
            final qty = _doubleFromValue(raw['quantity']);
            final unitCost = _doubleFromValue(
              raw['costPerUnit'] ?? raw['unitCost'] ?? raw['cost'],
            );
            itemsTotal += qty * unitCost;
          }
        }
        final amount = _doubleFromValue(
                data['totalCost'] ?? data['totalValue'] ?? data['cost']) >
            0
            ? _doubleFromValue(
                data['totalCost'] ?? data['totalValue'] ?? data['cost'])
            : itemsTotal;
        final transferNum = data['transferNumber'] ?? doc.id;
        final itemName = data['itemName'] ??
            data['ingredientName'] ??
            (rawItems is List && rawItems.isNotEmpty
                ? '${rawItems.length} item(s)'
                : 'Stock Items');

        entries.add(LedgerEntry(
          id: 'transfer_${doc.id}',
          timestamp: createdAt,
          type: LedgerEntryType.transfer,
          title: 'Stock Transfer #$transferNum',
          description: '$itemName ($fromBranch → $toBranch)',
          amount: amount,
          isDebit: false, // Neutral / Inter-branch movement
          branchId: fromBranch.isNotEmpty ? fromBranch : toBranch,
          sourceCollection: AppConstants.collectionStockTransfers,
          sourceDocId: doc.id,
          status: data['status']?.toString() ?? 'completed',
          category: 'Inter-branch',
          rawDetails: data,
        ));
      }
      return entries;
    } catch (e) {
      debugPrint('⚠️ [LedgerService] Fetch stock transfers failed: $e');
      return [];
    }
  }

  // ── Helper Converters ──────────────────────────────────────────────────────
  double _doubleFromValue(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? 0.0;
    return 0.0;
  }

  DateTime? _timestampToDate(dynamic val) {
    if (val is Timestamp) return val.toDate();
    if (val is DateTime) return val;
    if (val is String) return DateTime.tryParse(val);
    if (val is num) return DateTime.fromMillisecondsSinceEpoch(val.toInt());
    return null;
  }
}
