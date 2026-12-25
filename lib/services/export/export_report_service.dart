// lib/services/ExportReportService.dart
// Generates PDF and Excel reports with multi-section support

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:excel/excel.dart' as xl;
import 'package:flutter/services.dart';
import 'package:file_saver/file_saver.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/analytics/profit_loss_service.dart';
import '../../services/analytics/financial_statement_service.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/expenses/expense_service.dart';
import '../../services/inventory/central_kitchen_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/promotions/discount_engine.dart';
import '../../utils/spreadsheet_security.dart';
import '../../Models/IngredientModel.dart';
import '../../Models/expense_model.dart';

class ExportReportArtifact {
  final String fileName;
  final String format;
  final Uint8List bytes;
  final MimeType mimeType;
  final DateTime generatedAt;

  const ExportReportArtifact({
    required this.fileName,
    required this.format,
    required this.bytes,
    required this.mimeType,
    required this.generatedAt,
  });

  Future<void> save() {
    final ext = format.trim().toLowerCase() == 'excel' ? 'xlsx' : 'pdf';
    final baseName = fileName.toLowerCase().endsWith('.$ext')
        ? fileName.substring(0, fileName.length - ext.length - 1)
        : fileName;
    return FileSaver.instance.saveFile(
      name: baseName,
      bytes: bytes,
      fileExtension: ext,
      mimeType: mimeType,
    );
  }
}

class ExportReportService {
  static const Set<String> _validFormats = {'pdf', 'excel'};
  static const Set<String> _validSections = {
    'sales_summary',
    'order_details',
    'revenue_by_source',
    'aggregator_summary',
    'aggregator_commission',
    'aggregator_sales_history',
    'revenue_by_branch',
    'item_wise_sales',
    'profit_margin',
    'inventory_stock',
    'staff_summary',
    'promotions_performance',
    'customer_summary',
    'expense_summary',
    'supplier_summary',
    'payroll_summary',
    'ck_transfers',
    'cash_flow',
    'balance_sheet',
  };

  static Future<void> generateReport({
    required BuildContext context,
    required DateTimeRange dateRange,
    required String format,
    required Set<String> selectedSections,
    required List<String> branchIds,
    required BranchFilterService branchFilter,
    required UserScopeService userScope,
    String orderTypeFilter = 'All',
    String statusFilter = 'All',
  }) async {
    final artifact = await generateArtifact(
      dateRange: dateRange,
      format: format,
      selectedSections: selectedSections,
      branchIds: branchIds,
      branchFilter: branchFilter,
      userScope: userScope,
      orderTypeFilter: orderTypeFilter,
      statusFilter: statusFilter,
    );
    await artifact.save();
  }

  static Future<ExportReportArtifact> generateArtifact({
    required DateTimeRange dateRange,
    required String format,
    required Set<String> selectedSections,
    required List<String> branchIds,
    required BranchFilterService branchFilter,
    required UserScopeService userScope,
    String orderTypeFilter = 'All',
    String statusFilter = 'All',
  }) async {
    final safeFormat = format.trim().toLowerCase();
    if (!_validFormats.contains(safeFormat)) {
      throw ArgumentError('Unsupported export format: $format');
    }

    final normalizedSections =
        selectedSections.where(_validSections.contains).toSet();
    if (normalizedSections.isEmpty) {
      throw ArgumentError('Select at least one valid report section.');
    }

    final safeRange = _normalizeReportRange(dateRange);
    if (safeRange.end.isBefore(safeRange.start)) {
      throw ArgumentError('Report end date cannot be before start date.');
    }
    if (_calendarDaysInclusive(safeRange) > 366) {
      throw ArgumentError('Report date range cannot exceed 366 days.');
    }

    final effectiveBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    if (!userScope.isSuperAdmin && effectiveBranchIds.isEmpty) {
      throw StateError('No branch is available for this report.');
    }
    final selectedBranch = branchFilter.selectedBranchId;
    if (selectedBranch != null &&
        !userScope.isSuperAdmin &&
        !userScope.branchIds.contains(selectedBranch)) {
      throw StateError('Selected branch is outside your branch access.');
    }

    // Fetch orders (needed for most sections)
    final orders = await _fetchOrders(
      safeRange,
      effectiveBranchIds,
      userScope,
      orderTypeFilter: orderTypeFilter,
      statusFilter: statusFilter,
    );
    final aggregatorConfigs = await AggregatorService().getConfigsOnce();
    final stats = _computeStats(
      orders,
      effectiveBranchIds,
      aggregatorConfigs: aggregatorConfigs,
    );

    // Fetch additional data based on selected sections
    List<Map<String, dynamic>> marginData = [];
    List<Map<String, dynamic>> inventoryData = [];
    List<Map<String, dynamic>> staffData = [];
    List<Map<String, dynamic>> expenseData = [];
    List<Map<String, dynamic>> supplierData = [];
    List<Map<String, dynamic>> payrollData = [];
    List<Map<String, dynamic>> customerData = [];
    Map<String, dynamic> promoData = {};
    ProfitLossSnapshot? pnlSnapshot;
    FinancialStatementSnapshot? financialSnapshot;

    if (normalizedSections.contains('profit_margin')) {
      marginData = await _fetchMenuItemsWithMargin(effectiveBranchIds);
    }
    if (normalizedSections.contains('inventory_stock')) {
      inventoryData = await _fetchInventoryData(effectiveBranchIds);
    }
    if (normalizedSections.contains('staff_summary')) {
      staffData = await _fetchStaffData(effectiveBranchIds);
    }
    List<Map<String, dynamic>> leaveData = [];
    if (normalizedSections.contains('payroll_summary')) {
      payrollData = await _fetchPayrollData(safeRange, effectiveBranchIds);
      leaveData = await _fetchLeaveData(safeRange, effectiveBranchIds);
    }
    if (normalizedSections.contains('promotions_performance')) {
      promoData = await _fetchPromotionsData(effectiveBranchIds);
    }
    if (normalizedSections.contains('customer_summary')) {
      customerData = _buildCustomerReportRows(orders);
    }
    if (normalizedSections.contains('expense_summary')) {
      expenseData = await _fetchExpenseData(safeRange, effectiveBranchIds);
    }
    final exportWarnings = <String>[];
    if (normalizedSections.contains('supplier_summary')) {
      supplierData = await _fetchSupplierPurchaseData(
        safeRange,
        effectiveBranchIds,
        warnings: exportWarnings,
      );
    }
    // Fetch formal financial statements for income statement, cash flow, and
    // balance sheet. Also compute P&L snapshot when only profit_margin is selected.
    if (normalizedSections.contains('cash_flow') ||
        normalizedSections.contains('balance_sheet')) {
      financialSnapshot =
          await FinancialStatementService().getStatementSnapshot(
        effectiveBranchIds,
        safeRange.start,
        safeRange.end,
      );
      pnlSnapshot = financialSnapshot.incomeStatement;
      if (financialSnapshot.hasError) {
        exportWarnings.add(
          financialSnapshot.errorMessage ?? 'Financial statements could not be loaded.',
        );
      }
      exportWarnings.addAll(pnlSnapshot.warnings);
    } else if (normalizedSections.contains('profit_margin')) {
      pnlSnapshot = await ProfitLossService().getPnLSnapshot(
        effectiveBranchIds,
        safeRange.start,
        safeRange.end,
      );
      if (pnlSnapshot.hasError) {
        exportWarnings.add(
          pnlSnapshot.errorMessage ?? 'Profit & Loss snapshot could not be loaded.',
        );
      }
      exportWarnings.addAll(pnlSnapshot.warnings);
    }
    if (normalizedSections.contains('order_details') &&
        safeFormat == 'pdf' &&
        orders.length > 100) {
      exportWarnings.add(
        'PDF Order Details shows the first 100 of ${orders.length} orders. Export as Excel for the full list.',
      );
    }
    List<Map<String, dynamic>> transferData = [];
    if (normalizedSections.contains('ck_transfers')) {
      transferData =
          await _fetchTransferData(safeRange, effectiveBranchIds, userScope);
    }

    if (safeFormat == 'pdf') {
      final bytes = await _generatePdf(
          orders,
          safeRange,
          normalizedSections,
          branchFilter,
          effectiveBranchIds,
          stats,
          marginData,
          inventoryData,
          staffData,
          payrollData,
          leaveData,
          promoData,
          customerData,
          expenseData,
          supplierData,
          transferData,
          pnlSnapshot,
          financialSnapshot,
          aggregatorConfigs,
          userScope,
          exportWarnings);
      return ExportReportArtifact(
        fileName:
            'Business_Report_${DateFormat('yyyyMMdd').format(TimeUtils.nowQatar())}.pdf',
        format: 'pdf',
        bytes: bytes,
        mimeType: MimeType.pdf,
        generatedAt: TimeUtils.nowQatar(),
      );
    } else {
      final bytes = await _generateExcel(
          orders,
          safeRange,
          normalizedSections,
          branchFilter,
          effectiveBranchIds,
          stats,
          marginData,
          inventoryData,
          staffData,
          payrollData,
          leaveData,
          promoData,
          customerData,
          expenseData,
          supplierData,
          transferData,
          pnlSnapshot,
          financialSnapshot,
          aggregatorConfigs,
          exportWarnings,
          userScope);
      return ExportReportArtifact(
        fileName:
            'Business_Report_${DateFormat('yyyyMMdd').format(TimeUtils.nowQatar())}.xlsx',
        format: 'excel',
        bytes: bytes,
        mimeType: MimeType.microsoftExcel,
        generatedAt: TimeUtils.nowQatar(),
      );
    }
  }

  static DateTime _startOfDay(DateTime date) =>
      TimeUtils.startOfRestaurantDay(date);

  static DateTime _endExclusive(DateTimeRange range) =>
      _startOfDay(range.end).add(const Duration(days: 1));

  static DateTimeRange _normalizeReportRange(DateTimeRange range) {
    final start = _startOfDay(range.start);
    final end = TimeUtils.endOfRestaurantDay(range.end);
    return DateTimeRange(start: start, end: end);
  }

  static int _calendarDaysInclusive(DateTimeRange range) =>
      _startOfDay(range.end).difference(_startOfDay(range.start)).inDays + 1;

  static String _dateStr(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  // ─── Data Fetching ──────────────────────────────────────────
  static Future<List<Map<String, dynamic>>> _fetchOrders(
    DateTimeRange dateRange,
    List<String> branchIds,
    UserScopeService userScope, {
    String orderTypeFilter = 'All',
    String statusFilter = 'All',
  }) async {
    final safeRange = _normalizeReportRange(dateRange);
    final endExclusive = _endExclusive(safeRange);
    Query<Map<String, dynamic>> baseQuery = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(safeRange.start))
        .where('timestamp', isLessThan: Timestamp.fromDate(endExclusive));

    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    if (!userScope.isSuperAdmin && normalizedBranchIds.isEmpty) {
      return [];
    }
    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

    if (normalizedBranchIds.isEmpty) {
      final snapshot = await baseQuery.get();
      for (final doc in snapshot.docs) {
        docsById[doc.id] = doc;
      }
    } else {
      for (var i = 0; i < normalizedBranchIds.length; i += 10) {
        final chunk = normalizedBranchIds.sublist(
          i,
          (i + 10).clamp(0, normalizedBranchIds.length),
        );
        final snapshot =
            await baseQuery.where('branchIds', arrayContainsAny: chunk).get();
        for (final doc in snapshot.docs) {
          docsById[doc.id] = doc;
        }
      }
    }

    final docs = docsById.values.toList()
      ..sort((a, b) {
        final at =
            (a.data()['timestamp'] as Timestamp?)?.toDate() ?? DateTime(0);
        final bt =
            (b.data()['timestamp'] as Timestamp?)?.toDate() ?? DateTime(0);
        return bt.compareTo(at);
      });

    return docs
        .map((d) {
          final data = d.data();
          data['docId'] = d.id;
          return data;
        })
        .where((data) => _matchesOrderTypeFilter(data, orderTypeFilter))
        .where((data) => _matchesStatusFilter(data, statusFilter))
        .toList();
  }

  static Future<List<Map<String, dynamic>>> _fetchTransferData(
    DateTimeRange dateRange,
    List<String> branchIds,
    UserScopeService userScope,
  ) async {
    try {
      final safeRange = _normalizeReportRange(dateRange);
      final endExclusive = _endExclusive(safeRange);
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      final ckService = CentralKitchenService();
      final data = await ckService.getAnalyticsData(
        normalizedBranchIds,
        start: safeRange.start,
        end: endExclusive,
        isSuperAdmin: userScope.isSuperAdmin,
      );

      // Fetch raw transfer docs for the detail table
      final transferDocsById =
          <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      final transferBase = FirebaseFirestore.instance
          .collection(AppConstants.collectionStockTransfers);
      if (normalizedBranchIds.isEmpty) {
        final snap = await transferBase.get();
        for (final doc in snap.docs) {
          transferDocsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < normalizedBranchIds.length; i += 10) {
          final chunk = normalizedBranchIds.sublist(
              i, (i + 10).clamp(0, normalizedBranchIds.length));
          final snap = await transferBase
              .where('branchIds', arrayContainsAny: chunk)
              .get();
          for (final doc in snap.docs) {
            transferDocsById[doc.id] = doc;
          }
        }
      }
      final transfers = transferDocsById.values
          .map((d) => {'id': d.id, ...d.data()})
          .toList();

      // Filter by date
      final filtered = transfers.where((t) {
        final createdAt = (t['createdAt'] as Timestamp?)?.toDate();
        if (createdAt == null) return false;
        return !createdAt.isBefore(safeRange.start) &&
            createdAt.isBefore(endExclusive);
      }).toList()
        ..sort((a, b) {
          final da = (a['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
          final db = (b['createdAt'] as Timestamp?)?.toDate() ?? DateTime(0);
          return db.compareTo(da);
        });

      return [
        // First element = aggregated summary
        {'__summary__': true, ...data},
        // Remaining = individual transfers
        ...filtered,
      ];
    } catch (e) {
      debugPrint('Error fetching transfer data: $e');
      return [];
    }
  }

  /// ✅ FIX: Use inclusive start date (>= not >)
  static Future<List<Map<String, dynamic>>> _fetchExpenseData(
      DateTimeRange dateRange, List<String> branchIds) async {
    try {
      final safeRange = _normalizeReportRange(dateRange);
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      if (normalizedBranchIds.isNotEmpty) {
        return ExpenseService().getExpensePaymentRowsByDateRange(
          normalizedBranchIds,
          safeRange.start,
          safeRange.end,
          excludeSalaryCategory: true,
        );
      }

      final snapshot = await FirebaseFirestore.instance
          .collection(AppConstants.collectionExpenses)
          .get();
      final rows = <Map<String, dynamic>>[];
      for (final doc in snapshot.docs) {
        final expense = ExpenseModel.fromFirestore(doc);
        if (ExpenseService.isCancelledOrVoided(expense)) continue;
        if (expense.category == ExpenseCategory.salaries) continue;
        for (final payment in expense.paymentHistory) {
          if (payment.paidAt.isBefore(safeRange.start) ||
              payment.paidAt.isAfter(safeRange.end)) {
            continue;
          }
          rows.add({
            'expenseId': expense.id,
            'title': expense.title,
            'category': expense.category.name,
            'amount': payment.amount,
            'rawAmount': payment.amount,
            'date': payment.paidAt,
            'vendor': expense.vendorName ?? '-',
            'branchIds': expense.branchIds,
            'paymentId': payment.id,
          });
        }
      }
      rows.sort((a, b) => (_safeDate(b['date']) ?? DateTime(0))
          .compareTo(_safeDate(a['date']) ?? DateTime(0)));
      return rows;
    } catch (e) {
      debugPrint('Error fetching expenses: $e');
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>> _fetchSupplierPurchaseData(
      DateTimeRange dateRange, List<String> branchIds,
      {List<String>? warnings}) async {
    try {
      final safeRange = _normalizeReportRange(dateRange);
      final endExclusive = _endExclusive(safeRange);
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      final supplierLookup = await _fetchSupplierLookup(warnings: warnings);
      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      var poQueryHitLimit = false;

      Future<void> addDocsForDateField(String field) async {
        final snapshot = await FirebaseFirestore.instance
            .collection(AppConstants.collectionPurchaseOrders)
            .where(field,
                isGreaterThanOrEqualTo: Timestamp.fromDate(safeRange.start))
            .where(field, isLessThan: Timestamp.fromDate(endExclusive))
            .limit(5000)
            .get();
        if (snapshot.docs.length >= 5000) {
          poQueryHitLimit = true;
        }
        for (final doc in snapshot.docs) {
          docsById[doc.id] = doc;
        }
      }

      await addDocsForDateField('orderDate');
      await addDocsForDateField('receivedDate');
      if (warnings != null && (poQueryHitLimit || docsById.length >= 5000)) {
        warnings.add(
          'Purchase orders reached the 5,000-document query limit; narrow the date range for complete data.',
        );
      }

      final rows = <Map<String, dynamic>>[];
      for (final doc in docsById.values) {
        final data = doc.data();
        if (!_mapMatchesBranchScope(data, normalizedBranchIds)) continue;
        final status = (data['status'] ?? '').toString().toLowerCase();
        if (status == 'deleted') continue;
        final orderDate = _safeDate(data['orderDate']) ??
            _safeDate(data['createdAt']) ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final receivedDate = _safeDate(data['receivedDate']);
        final inOrderRange = _dateInRange(orderDate, safeRange, endExclusive);
        final inReceivedRange = receivedDate != null &&
            _dateInRange(receivedDate, safeRange, endExclusive);
        if (!inOrderRange && !inReceivedRange) continue;

        final supplierId = (data['supplierId'] ?? '').toString();
        final supplier = supplierLookup[supplierId] ?? <String, dynamic>{};
        final supplierName = (data['supplierName'] ??
                supplier['companyName'] ??
                'Unknown Supplier')
            .toString();
        final branchList = _branchIdsFromData(data);
        final lineItems = (data['lineItems'] as List? ?? const [])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
        final effectiveItems = lineItems.isEmpty
            ? [
                <String, dynamic>{
                  'ingredientName': '-',
                  'orderedQty': 0,
                  'receivedQty': 0,
                  'unitCost': 0,
                  'unit': '',
                }
              ]
            : lineItems;

        for (final item in effectiveItems) {
          final orderedQty = _safeDouble(item['orderedQty']);
          final receivedQty = _safeDouble(item['receivedQty']);
          final unitCost = _safeDouble(item['unitCost']);
          rows.add({
            'poId': doc.id,
            'poNumber': (data['poNumber'] ?? doc.id).toString(),
            'supplierId': supplierId,
            'supplierName': supplierName,
            'contactPerson': (supplier['contactPerson'] ?? '').toString(),
            'phone': (supplier['phone'] ?? '').toString(),
            'email':
                (supplier['email'] ?? data['supplierEmail'] ?? '').toString(),
            'paymentTerms': (supplier['paymentTerms'] ?? '').toString(),
            'status': status,
            'orderDate': orderDate,
            'expectedDeliveryDate': _safeDate(data['expectedDeliveryDate']),
            'receivedDate': receivedDate,
            'branchIds': branchList,
            'ingredientId': (item['ingredientId'] ?? '').toString(),
            'ingredientName': (item['ingredientName'] ?? '-').toString(),
            'orderedQty': orderedQty,
            'receivedQty': receivedQty,
            'unit': (item['unit'] ?? '').toString(),
            'unitCost': unitCost,
            'orderedTotal': _safeDouble(item['lineTotal']) > 0
                ? _safeDouble(item['lineTotal'])
                : orderedQty * unitCost,
            'receivedTotal': (status == 'ordered' || status == 'pending')
                ? (_safeDouble(item['lineTotal']) > 0
                    ? _safeDouble(item['lineTotal'])
                    : orderedQty * unitCost)
                : receivedQty * unitCost,
            'discrepancyFlags': (item['discrepancyFlags'] as List? ?? const [])
                .map((e) => e.toString())
                .join(', '),
            'discrepancyNote': (item['discrepancyNote'] ?? '').toString(),
          });
        }
      }

      rows.sort((a, b) {
        final supplierCmp = a['supplierName']
            .toString()
            .toLowerCase()
            .compareTo(b['supplierName'].toString().toLowerCase());
        if (supplierCmp != 0) return supplierCmp;
        return (_safeDate(b['orderDate']) ?? DateTime(0))
            .compareTo(_safeDate(a['orderDate']) ?? DateTime(0));
      });
      return rows;
    } catch (e) {
      debugPrint('Error fetching supplier purchase data: $e');
      return [];
    }
  }

  static Future<Map<String, Map<String, dynamic>>> _fetchSupplierLookup(
      {List<String>? warnings}) async {
    final snapshot = await FirebaseFirestore.instance
        .collection(AppConstants.collectionSuppliers)
        .limit(5000)
        .get();
    if (warnings != null && snapshot.docs.length >= 5000) {
      warnings.add(
        'Suppliers lookup reached the 5,000-document query limit; some supplier details may be incomplete.',
      );
    }
    final result = <String, Map<String, dynamic>>{};
    for (final doc in snapshot.docs) {
      final data = doc.data();
      result[doc.id] = {'id': doc.id, ...data};
    }
    return result;
  }

  static bool _dateInRange(
      DateTime value, DateTimeRange range, DateTime endExclusive) {
    return !value.isBefore(range.start) && value.isBefore(endExclusive);
  }

  // ✅ Component 7 FIX: Query by month/year instead of runAt timestamp
  // A payroll run belongs to a calendar month; querying by runAt timestamp misses
  // runs that were saved in a different month than the reporting period.
  static Future<List<Map<String, dynamic>>> _fetchPayrollData(
      DateTimeRange dateRange, List<String> branchIds) async {
    try {
      // Collect all (month, year) tuples covered by the date range
      final Set<String> monthKeys = {};
      DateTime cursor = DateTime(dateRange.start.year, dateRange.start.month);
      final end = DateTime(dateRange.end.year, dateRange.end.month);
      while (!cursor.isAfter(end)) {
        monthKeys.add('${cursor.month}_${cursor.year}');
        cursor = DateTime(cursor.year, cursor.month + 1);
      }

      // Fetch runs in the covered years and filter client-side by month/branch.
      // This keeps branch scopes exact and avoids Firestore's 10-branch
      // arrayContainsAny limit silently dropping payroll runs.
      final years = monthKeys.map((k) => int.parse(k.split('_')[1])).toSet();
      final List<Map<String, dynamic>> result = [];

      for (final year in years) {
        Query query = FirebaseFirestore.instance
            .collection('payroll_runs')
            .where('year', isEqualTo: year);
        final snap = await query.get();
        for (var doc in snap.docs) {
          final data = doc.data() as Map<String, dynamic>;
          final month = (data['month'] as num?)?.toInt();
          final docYear = (data['year'] as num?)?.toInt();
          if (month == null || docYear == null) continue;
          if (!monthKeys.contains('${month}_$docYear')) continue;
          final normalized = _normalizePayrollRunForReport(
            id: doc.id,
            data: data,
            branchIds: branchIds,
          );
          if (normalized != null) result.add(normalized);
        }
      }
      return _dedupePayrollRunsForReport(result, branchIds);
    } catch (e) {
      debugPrint('Error fetching payroll data: $e');
      return [];
    }
  }

  static List<Map<String, dynamic>> _dedupePayrollRunsForReport(
    List<Map<String, dynamic>> runs,
    List<String> branchIds,
  ) {
    final filterBranches = ExpenseService.normalizeBranchIds(branchIds);
    if (runs.length <= 1 || filterBranches.length != 1) return runs;

    final selectedBranch = filterBranches.first;
    final byPeriod = <String, List<Map<String, dynamic>>>{};
    for (final run in runs) {
      final month = (run['month'] as num?)?.toInt() ?? 0;
      final year = (run['year'] as num?)?.toInt() ?? 0;
      byPeriod.putIfAbsent('$year-$month', () => []).add(run);
    }

    final deduped = <Map<String, dynamic>>[];
    for (final periodRuns in byPeriod.values) {
      if (periodRuns.length == 1) {
        deduped.add(periodRuns.first);
        continue;
      }

      final exactBranchRuns = periodRuns.where((run) {
        final runBranches = _branchIdsFromData(run);
        return runBranches.length == 1 && runBranches.first == selectedBranch;
      }).toList();
      final candidates =
          exactBranchRuns.isNotEmpty ? exactBranchRuns : periodRuns;
      candidates.sort(
          (a, b) => _payrollRunSortDate(b).compareTo(_payrollRunSortDate(a)));
      deduped.add(candidates.first);
    }

    deduped.sort(
        (a, b) => _payrollRunSortDate(b).compareTo(_payrollRunSortDate(a)));
    return deduped;
  }

  static DateTime _payrollRunSortDate(Map<String, dynamic> run) {
    return _safeDate(run['runAt']) ??
        _safeDate(run['createdAt']) ??
        _safeDate(run['updatedAt']) ??
        DateTime(0);
  }

  static Map<String, dynamic>? _normalizePayrollRunForReport({
    required String id,
    required Map<String, dynamic> data,
    required List<String> branchIds,
  }) {
    final filterBranches = ExpenseService.normalizeBranchIds(branchIds);
    final rawSummaries = data['summaries'] as List? ?? [];
    final rawAdjustments = data['adjustments'] as Map? ?? {};

    final visibleSummaries = <Map<String, dynamic>>[];
    for (final rawSummary in rawSummaries) {
      if (rawSummary is! Map) continue;
      final summary = Map<String, dynamic>.from(rawSummary);
      final staffBranches = ExpenseService.normalizeBranchIds(
          (summary['branchIds'] as List? ?? []).map((id) => id.toString()));
      final visible = filterBranches.isEmpty ||
          (staffBranches.isNotEmpty &&
              staffBranches.any(filterBranches.contains));
      if (visible) visibleSummaries.add(summary);
    }

    if (filterBranches.isNotEmpty && visibleSummaries.isEmpty) {
      final runBranches = _branchIdsFromData(data);
      if (runBranches.isEmpty || !runBranches.any(filterBranches.contains)) {
        return null;
      }
    }

    double totalGross = 0.0;
    double totalDeductions = 0.0;
    double totalNet = 0.0;
    double totalBasePay = 0.0;
    double totalAllowancePay = 0.0;
    double totalOvertimePay = 0.0;
    for (final summary in visibleSummaries) {
      final staffId = summary['staffId']?.toString() ?? '';
      totalGross += _safeDouble(summary['totalGrossEarnings']);
      if (_safeDouble(summary['totalGrossEarnings']) <= 0) {
        totalGross += _safeDouble(summary['grossBasePay']);
        totalGross += _safeDouble(summary['overtimePay']);
        totalGross += _safeDouble(summary['housingAllowance']);
        totalGross += _safeDouble(summary['transportAllowance']);
      }
      totalBasePay += _safeDouble(summary['grossBasePay']);
      totalAllowancePay += _safeDouble(summary['housingAllowance']);
      totalAllowancePay += _safeDouble(summary['transportAllowance']);
      totalOvertimePay += _safeDouble(summary['overtimePay']);
      totalDeductions += _safeDouble(summary['totalDeductions']);
      totalNet += _safeDouble(summary['netPay']);

      final staffAdjustments = rawAdjustments[staffId];
      if (staffAdjustments is List) {
        for (final rawAdjustment in staffAdjustments) {
          if (rawAdjustment is! Map) continue;
          final amount = _safeDouble(rawAdjustment['amount']);
          totalNet += rawAdjustment['type'] == 'bonus' ? amount : -amount;
        }
      }
    }

    if (visibleSummaries.isEmpty) {
      totalGross = _safeDouble(data['totalGrossPay']);
      totalDeductions = _safeDouble(data['totalDeductions']);
      totalBasePay = _safeDouble(data['totalBasePay']);
      totalAllowancePay = _safeDouble(data['totalAllowancePay']);
      totalOvertimePay = _safeDouble(data['totalOvertimePay']);
      final adjustedTotal = data['adjustedTotalNetPay'];
      totalNet = adjustedTotal == null
          ? _adjustPayrollTotalFromMap(data)
          : _safeDouble(adjustedTotal);
    }

    if (totalNet < 0) totalNet = 0.0;

    return {
      'id': id,
      ...data,
      'staffCount': visibleSummaries.isNotEmpty
          ? visibleSummaries.length
          : (data['staffCount'] as num?)?.toInt() ?? 0,
      'totalGrossPay': totalGross,
      'totalDeductions': totalDeductions,
      'totalBasePay': totalBasePay,
      'totalAllowancePay': totalAllowancePay,
      'totalOvertimePay': totalOvertimePay,
      'totalNetPay': totalNet,
      'adjustedTotalNetPay': totalNet,
      'summaries':
          visibleSummaries.isNotEmpty ? visibleSummaries : data['summaries'],
    };
  }

  static double _adjustPayrollTotalFromMap(Map<String, dynamic> data) {
    double total = _safeDouble(data['totalNetPay']);
    final adjustments = data['adjustments'];
    if (adjustments is Map) {
      for (final value in adjustments.values) {
        if (value is! List) continue;
        for (final raw in value) {
          if (raw is! Map) continue;
          final amount = _safeDouble(raw['amount']);
          total += raw['type'] == 'bonus' ? amount : -amount;
        }
      }
    }
    return total < 0 ? 0.0 : total;
  }

  static double _safeDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }

  static double _firstPositiveDouble(List<dynamic> values) {
    for (final value in values) {
      final parsed = _safeDouble(value);
      if (parsed > 0) return parsed;
    }
    return 0.0;
  }

  static String get _currency => AppConstants.currencySymbol.trim();

  /// Canonical single source of truth for resolving total billable order revenue across all schemas.
  static double resolveOrderAmount(Map<String, dynamic> order) {
    final rawAmt = _firstPositiveDouble([
      order['totalAmount'],
      order['grandTotal'],
      order['finalTotal'],
      order['netTotal'],
      order['amount'],
      order['total'],
    ]);
    final refunded = _firstPositiveDouble([
      order['refundAmount'],
      order['refundedAmount'],
    ]).clamp(0.0, rawAmt);
    return (rawAmt - refunded).clamp(0.0, double.infinity);
  }

  /// Canonical single source of truth for resolving customer name/contact across all order schemas.
  static String resolveCustomerName(Map<String, dynamic> order) {
    var name = _firstNonEmptyString(order, const [
      'customerName',
      'customer_name',
      'name',
      'clientName',
      'userName',
      'displayName',
    ]);
    if (name.isEmpty || name.toLowerCase() == 'guest') {
      final customerObj = order['customer'];
      if (customerObj is Map) {
        final nested = Map<String, dynamic>.from(customerObj);
        final nestedName = _firstNonEmptyString(nested, const [
          'name',
          'customerName',
          'customer_name',
          'displayName',
        ]);
        if (nestedName.isNotEmpty && nestedName.toLowerCase() != 'guest') {
          name = nestedName;
        }
      } else if (customerObj is String &&
          customerObj.trim().isNotEmpty &&
          customerObj.trim().toLowerCase() != 'guest') {
        name = customerObj.trim();
      }
    }
    if (name.isNotEmpty && name.toLowerCase() != 'guest') {
      return _cleanCustomerName(name);
    }
    var phone = _firstNonEmptyString(order, const [
      'customerPhone',
      'phone',
      'mobile',
      'contactNumber',
      'customerMobile',
    ]);
    if (phone.isEmpty && order['customer'] is Map) {
      phone = _firstNonEmptyString(
          Map<String, dynamic>.from(order['customer'] as Map), const [
        'phone',
        'customerPhone',
        'mobile',
        'contactNumber',
      ]);
    }
    if (phone.isNotEmpty) return phone;
    return 'Guest';
  }

  static int _safeInt(dynamic value, {int fallback = 0}) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((id) => id.toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static String _transferItemSummary(dynamic rawItems) {
    final items = rawItems is List ? rawItems : const [];
    final parts = <String>[];
    for (final raw in items.take(6)) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      final type = (item['itemType'] ?? AppConstants.transferItemTypeIngredient)
          .toString();
      final name = type == AppConstants.transferItemTypeDish
          ? (item['itemName'] ?? 'Dish').toString()
          : (item['ingredientName'] ?? 'Ingredient').toString();
      final qty = _safeDouble(item['quantity']);
      final unit = (item['unit'] ?? '').toString();
      parts.add(
          '${qty.toStringAsFixed(qty.truncateToDouble() == qty ? 0 : 1)} $unit $name'
              .trim());
    }
    if (items.length > 6) parts.add('+${items.length - 6} more');
    return parts.isEmpty ? '${items.length} items' : parts.join(', ');
  }

  static List<String> _branchIdsFromData(Map<String, dynamic> data) {
    final ids = <String>{};
    for (final key in const ['branchIds']) {
      ids.addAll(_stringList(data[key]));
    }
    return ExpenseService.normalizeBranchIds(ids);
  }

  static DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static String _dateKey(dynamic value) {
    final date = _safeDate(value);
    if (date == null) return '';
    return _dateStr(DateTime(date.year, date.month, date.day));
  }

  static bool _mapMatchesBranchScope(
    Map<String, dynamic> data,
    List<String> filterBranchIds,
  ) {
    if (filterBranchIds.isEmpty) return true;
    final docBranches = _branchIdsFromData(data);
    return docBranches.isNotEmpty && docBranches.any(filterBranchIds.contains);
  }

  static String _normalizedStatus(Map<String, dynamic> order) {
    return AggregatorService.normalizedOrderStatus(order);
  }

  static bool _isBillableOrder(Map<String, dynamic> order) {
    return AppConstants.isRevenueOrder(order);
  }

  static bool _isProblemOrder(Map<String, dynamic> order) {
    const problemStatuses = {
      'cancelled',
      'canceled',
      'refunded',
      'failed',
      'void',
      'rejected',
    };
    return problemStatuses.contains(_normalizedStatus(order));
  }

  static bool _hasAggregatorSections(Set<String> selectedSections) {
    return selectedSections.contains('aggregator_summary') ||
        selectedSections.contains('aggregator_commission') ||
        selectedSections.contains('aggregator_sales_history');
  }

  static String _sourceLabel(
    Map<String, dynamic> order,
    List<AggregatorConfig> aggregatorConfigs,
  ) {
    final source = AggregatorService.sourceFromOrder(order);
    final label = AggregatorService.displayNameForSource(
      source,
      configs: aggregatorConfigs,
      orderData: order,
    );
    return label.trim().isEmpty ? 'App' : label;
  }

  static bool _matchesOrderTypeFilter(
    Map<String, dynamic> order,
    String rawFilter,
  ) {
    final filter = rawFilter.trim();
    if (filter.isEmpty || filter.toLowerCase() == 'all') return true;
    final orderType = AppConstants.normalizeOrderType(
      (order['Order_type'] ??
              order['orderType'] ??
              order['type'] ??
              order['fulfillmentType'])
          ?.toString(),
    );
    final wanted = AppConstants.normalizeOrderType(filter);
    return orderType == wanted;
  }

  static bool _matchesStatusFilter(
    Map<String, dynamic> order,
    String rawFilter,
  ) {
    final filter = rawFilter.trim();
    if (filter.isEmpty || filter.toLowerCase() == 'all') return true;
    if (filter.toLowerCase() == 'completed') {
      return AggregatorService.isBillableOrder(order);
    }
    final wanted =
        filter.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
    return _normalizedStatus(order) == wanted;
  }

  static List<String> _visibleOrderBranches(
    Map<String, dynamic> order,
    List<String> filterBranchIds,
  ) {
    final orderBranches = _branchIdsFromData(order);
    if (filterBranchIds.isEmpty) {
      return orderBranches.isEmpty ? const ['Unassigned'] : orderBranches;
    }
    return orderBranches.where(filterBranchIds.contains).toList();
  }

  static Future<List<Map<String, dynamic>>> _fetchMenuItemsWithMargin(
      List<String> branchIds) async {
    try {
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      // ✅ FIX: Fetch menu items — dishCost is the source of truth (written by RecipeService)
      final menuQuery = FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuItems);
      final menuDocs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: menuQuery,
        branchIds: normalizedBranchIds,
        isSuperAdmin: normalizedBranchIds.isEmpty,
        operation: 'Export report menu margin items',
      );

      // Fetch recipes as fallback for items that don't yet have dishCost
      // ✅ FIX: Use correct field name 'linkedMenuItemId' and 'totalCost'
      final recipeSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionRecipes)
          .where('isActive', isEqualTo: true)
          .get();

      // recipe.linkedMenuItemId -> recipe.totalCost (fallback only)
      final Map<String, double> recipeFallbackCost = {};
      for (final doc in recipeSnap.docs) {
        final data = doc.data();
        final linkedMenuItemId =
            (data['linkedMenuItemId'] ?? data['menuItemId'] ?? '').toString();
        final cost = _safeDouble(data['totalCost']);
        if (linkedMenuItemId.isNotEmpty && cost > 0) {
          recipeFallbackCost[linkedMenuItemId] = cost;
        }
      }

      // Fetch categories for name mapping
      final catSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuCategories)
          .get();
      final Map<String, String> catMap = {};
      for (final doc in catSnap.docs) {
        catMap[doc.id] = doc.data()['name']?.toString() ?? 'Unknown';
      }

      final List<Map<String, dynamic>> withCost = [];
      final List<Map<String, dynamic>> withoutCost = [];

      for (final doc in menuDocs) {
        final data = doc.data();
        if (normalizedBranchIds.isNotEmpty) {
          final itemBranches = _branchIdsFromData(data);
          if (itemBranches.isEmpty ||
              !itemBranches.any(normalizedBranchIds.contains)) {
            continue;
          }
        }
        final price = _safeDouble(data['price']);

        // ✅ FIX: Primary source = dishCost on menu_item; fallback = recipe totalCost
        double cost = _safeDouble(data['dishCost']);
        if (cost <= 0) cost = recipeFallbackCost[doc.id] ?? 0;

        final margin =
            (price > 0 && cost > 0) ? ((price - cost) / price * 100) : 0.0;
        final profit = price - cost;
        final catId = data['categoryId']?.toString() ?? '';
        final categoryName =
            catMap[catId] ?? data['category']?.toString() ?? '-';
        final hasCost = cost > 0;

        final row = {
          'name': data['name'] ?? 'Unknown',
          'price': price,
          'cost': cost,
          'margin': margin,
          'profit': profit,
          'category': categoryName,
          'hasCost': hasCost,
        };

        if (hasCost) {
          withCost.add(row);
        } else {
          withoutCost.add(row);
        }
      }

      // Sort: items WITH cost by margin ascending (worst first); items WITHOUT cost appended at end
      withCost.sort(
          (a, b) => (a['margin'] as double).compareTo(b['margin'] as double));
      withoutCost
          .sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

      return [...withCost, ...withoutCost];
    } catch (e) {
      debugPrint('Error fetching margin data: $e');
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>> _fetchInventoryData(
      List<String> branchIds) async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionIngredients)
          .get();
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);

      final List<Map<String, dynamic>> result = [];
      for (final doc in snap.docs) {
        final ingredient = IngredientModel.fromFirestore(
            doc as DocumentSnapshot<Map<String, dynamic>>);
        if (!ingredient.isActive) continue;

        final stockBranchKeys = ExpenseService.normalizeBranchIds(
            ingredient.branchStocks.keys.map((id) => id.toString()));
        final rawIngredientBranches =
            ExpenseService.normalizeBranchIds(ingredient.branchIds);
        final ingredientBranches = rawIngredientBranches.isNotEmpty
            ? rawIngredientBranches
            : stockBranchKeys;
        final stockBranches = normalizedBranchIds.isEmpty
            ? (ingredientBranches.isNotEmpty
                ? ingredientBranches
                : stockBranchKeys)
            : ingredientBranches
                .where((id) => normalizedBranchIds.contains(id))
                .toList();

        if (normalizedBranchIds.isNotEmpty && stockBranches.isEmpty) {
          continue;
        }

        final effectiveBranchIds = stockBranches.isNotEmpty
            ? stockBranches
            : const <String>['default'];

        final stock = ingredient.getStockForBranches(effectiveBranchIds);
        final minThreshold =
            ingredient.getMinThresholdForBranches(effectiveBranchIds);
        final value = stock * ingredient.costPerUnit;

        final bool isOut =
            ingredient.isOutOfStockForBranches(effectiveBranchIds);
        final bool isLow = ingredient.isLowStockForBranches(effectiveBranchIds);

        result.add({
          'name': ingredient.name,
          'stock': stock,
          'unit': ingredient.unit,
          'costPerUnit': ingredient.costPerUnit,
          'value': value,
          'minThreshold': minThreshold,
          'isLow': isLow,
          'isOut': isOut,
          'status': isOut ? 'Out of Stock' : (isLow ? 'Low Stock' : 'In Stock'),
        });
      }

      result.sort(
          (a, b) => (a['stock'] as double).compareTo(b['stock'] as double));
      return result;
    } catch (e) {
      debugPrint('Error fetching inventory data: $e');
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>> _fetchStaffData(
      List<String> branchIds) async {
    try {
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      final query =
          FirebaseFirestore.instance.collection(AppConstants.collectionStaff);
      final docs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: query,
        branchIds: normalizedBranchIds,
        isSuperAdmin: normalizedBranchIds.isEmpty,
        operation: 'Export report staff data',
      );

      return docs.where((doc) {
        final data = doc.data();
        final staffBranches = _branchIdsFromData(data);
        return normalizedBranchIds.isEmpty ||
            (staffBranches.isNotEmpty &&
                staffBranches.any(normalizedBranchIds.contains));
      }).map((doc) {
        final data = doc.data();
        final staffBranches = _branchIdsFromData(data);
        return {
          'name': data['name'] ?? 'Unknown',
          'email': data['email'] ?? '-',
          'role': data['role'] ?? 'Staff',
          'salary': double.tryParse(data['salary']?.toString() ?? '0') ?? 0.0,
          'isActive': data['isActive'] ?? true,
          'branches': staffBranches.isEmpty ? '-' : staffBranches.join(', '),
        };
      }).toList();
    } catch (e) {
      debugPrint('Error fetching staff data: $e');
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>> _fetchLeaveData(
      DateTimeRange dateRange, List<String> branchIds) async {
    try {
      final safeRange = _normalizeReportRange(dateRange);
      final startStr = _dateStr(safeRange.start);
      final endStr = _dateStr(safeRange.end);
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
      final leaveDocsById = <String, QueryDocumentSnapshot>{};
      final baseQuery = FirebaseFirestore.instance.collection('leave_requests');
      if (normalizedBranchIds.isEmpty) {
        final snap = await baseQuery.get();
        for (final doc in snap.docs) {
          leaveDocsById[doc.id] = doc;
        }
      } else {
        for (var i = 0; i < normalizedBranchIds.length; i += 10) {
          final chunk = normalizedBranchIds.sublist(
              i, (i + 10).clamp(0, normalizedBranchIds.length));
          final snap =
              await baseQuery.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            leaveDocsById[doc.id] = doc;
          }
        }
      }
      final List<Map<String, dynamic>> result = [];
      for (var doc in leaveDocsById.values) {
        final data = doc.data() as Map<String, dynamic>;
        final sd = _dateKey(data['startDate']);
        final ed = _dateKey(data['endDate']);
        if (sd.isEmpty || ed.isEmpty) continue;
        if (sd.compareTo(endStr) > 0 || ed.compareTo(startStr) < 0) continue;
        result.add({
          'id': doc.id,
          ...data,
          'startDate': sd,
          'endDate': ed,
        });
      }
      return result;
    } catch (e) {
      debugPrint('Error fetching leave data: $e');
      return [];
    }
  }

  static Future<Map<String, dynamic>> _fetchPromotionsData(
    List<String> branchIds, {
    String? currency,
  }) async {
    final effectiveCurrency = (currency != null && currency.trim().isNotEmpty)
        ? currency.trim()
        : (AppConstants.currencySymbol.trim().isNotEmpty
            ? AppConstants.currencySymbol.trim()
            : 'QAR');
    try {
      final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);

      Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> fetchScoped(
        String collection, {
        String activeField = 'isActive',
      }) async {
        final col = FirebaseFirestore.instance.collection(collection);
        if (normalizedBranchIds.isEmpty) {
          final snap = await col.where(activeField, isEqualTo: true).get();
          return snap.docs;
        }
        final docsById =
            <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
        for (int i = 0; i < normalizedBranchIds.length; i += 10) {
          final chunk = normalizedBranchIds.sublist(
            i,
            i + 10 > normalizedBranchIds.length
                ? normalizedBranchIds.length
                : i + 10,
          );
          final snap = await col
              .where('branchIds', arrayContainsAny: chunk)
              .where(activeField, isEqualTo: true)
              .get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
        return docsById.values.toList();
      }

      final results = await Future.wait([
        fetchScoped('combos', activeField: 'isActive'),
        fetchScoped('promoSales', activeField: 'isActive'),
        fetchScoped(AppConstants.collectionCoupons, activeField: 'active'),
      ]);
      final comboDocs = results[0];
      final saleDocs = results[1];
      final couponDocs = results[2];

      final combos = comboDocs.where((d) {
        return _mapMatchesBranchScope(d.data(), normalizedBranchIds);
      }).map((d) {
        final data = d.data();
        return {
          'type': 'Combo',
          'name': data['name'] ?? '-',
          'price': _safeDouble(data['comboPrice']),
          'orders': _safeInt(data['orderCount']),
          'active': data['isActive'] ?? false,
        };
      }).toList();

      final sales = saleDocs.where((d) {
        return _mapMatchesBranchScope(d.data(), normalizedBranchIds);
      }).map((d) {
        final data = d.data();
        final isPct =
            data['discountType']?.toString().toLowerCase() == 'percentage';
        return {
          'type': 'Sale',
          'name': data['name'] ?? '-',
          'discount':
              '${data['discountValue'] ?? 0}${isPct ? '%' : ' $effectiveCurrency'}',
          'active': data['isActive'] ?? false,
        };
      }).toList();

      final coupons = couponDocs.where((d) {
        return _mapMatchesBranchScope(d.data(), normalizedBranchIds);
      }).map((d) {
        final data = d.data();
        final isPct = data['type']?.toString().toLowerCase() == 'percentage';
        return {
          'type': 'Coupon',
          'code': data['code'] ?? '-',
          'value': '${data['value'] ?? 0}${isPct ? '%' : ' $effectiveCurrency'}',
          'uses': _safeInt(data['usageCount']),
          'active': data['active'] ?? false,
        };
      }).toList();

      return {
        'activeCombos': combos.length,
        'activeSales': sales.length,
        'activeCoupons': coupons.length,
        'totalActive': combos.length + sales.length + coupons.length,
        'combos': combos,
        'sales': sales,
        'coupons': coupons,
        'currency': effectiveCurrency,
      };
    } catch (e) {
      debugPrint('Error fetching promotions data: $e');
      return {
        'activeCombos': 0,
        'activeSales': 0,
        'activeCoupons': 0,
        'totalActive': 0,
        'combos': [],
        'sales': [],
        'coupons': [],
        'error': e.toString(),
      };
    }
  }

  static List<Map<String, dynamic>> _buildCustomerReportRows(
    List<Map<String, dynamic>> orders,
  ) {
    final byKey = <String, Map<String, dynamic>>{};
    for (final order in orders) {
      final name = _cleanCustomerName(_firstNonEmptyString(order, const [
        'customerName',
        'customer_name',
        'name',
        'customer',
      ]));
      final phone = _cleanPhone(_firstNonEmptyString(order, const [
        'customerPhone',
        'phone',
        'mobile',
        'phoneNumber',
      ]));
      final email = _cleanEmail(_firstNonEmptyString(order, const [
        'customerEmail',
        'email',
        'userEmail',
      ]));
      final nameLower = name.toLowerCase();
      if ((nameLower == 'guest' ||
              nameLower == 'walk-in customer' ||
              nameLower.contains('walk-in')) &&
          phone.isEmpty &&
          email.isEmpty) {
        continue;
      }
      final key = phone.isNotEmpty
          ? 'phone:$phone'
          : (email.isNotEmpty
              ? 'email:$email'
              : 'guest:${name.toLowerCase()}:${order['docId'] ?? ''}');
      final row = byKey.putIfAbsent(
        key,
        () => {
          'name': name,
          'phone': phone,
          'email': email,
          'orders': 0,
          'revenue': 0.0,
          'discount': 0.0,
          'lastOrderAt': null,
          'couponCodes': <String>{},
          'branchIds': <String>{},
        },
      );

      if ((row['name'] as String) == 'Guest' && name != 'Guest') {
        row['name'] = name;
      }
      if ((row['phone'] as String).isEmpty && phone.isNotEmpty) {
        row['phone'] = phone;
      }
      if ((row['email'] as String).isEmpty && email.isNotEmpty) {
        row['email'] = email;
      }
      row['orders'] = _safeInt(row['orders']) + 1;
      if (_isBillableOrder(order)) {
        row['revenue'] = _safeDouble(row['revenue']) + resolveOrderAmount(order);
        row['discount'] = _safeDouble(row['discount']) +
            DiscountEngine.resolveOrderDiscount(order);
      }
      final ts = _safeDate(order['timestamp']);
      if (ts != null &&
          (row['lastOrderAt'] == null ||
              ts.isAfter(row['lastOrderAt'] as DateTime))) {
        row['lastOrderAt'] = ts;
      }
      final coupon =
          (order['couponCode'] ?? order['coupon_code'] ?? '').toString().trim();
      if (coupon.isNotEmpty) {
        (row['couponCodes'] as Set<String>).add(coupon.toUpperCase());
      }
      (row['branchIds'] as Set<String>).addAll(_branchIdsFromData(order));
    }

    final rows = byKey.values.map((row) {
      return {
        ...row,
        'couponCodes': (row['couponCodes'] as Set<String>).toList()..sort(),
        'branchIds': (row['branchIds'] as Set<String>).toList()..sort(),
      };
    }).toList()
      ..sort((a, b) =>
          _safeDouble(b['revenue']).compareTo(_safeDouble(a['revenue'])));
    return rows;
  }

  static String _firstNonEmptyString(
    Map<String, dynamic> data,
    List<String> keys,
  ) {
    for (final key in keys) {
      final value = data[key];
      if (value == null) continue;
      if (value is Map) {
        for (final nestedKey in const ['name', 'phone', 'email']) {
          final nested = value[nestedKey]?.toString().trim() ?? '';
          if (nested.isNotEmpty) return nested;
        }
      }
      final text = value.toString().trim();
      if (text.isNotEmpty && text.toLowerCase() != 'null') return text;
    }
    return '';
  }

  static String _cleanCustomerName(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'guest') return 'Guest';
    if (trimmed.contains('@')) return trimmed.split('@').first;
    return trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed;
  }

  static String _cleanPhone(String value) {
    final cleaned = value.replaceAll(RegExp(r'[^0-9+]'), '');
    return cleaned.length < 7 ? '' : cleaned;
  }

  static String _cleanEmail(String value) {
    final email = value.trim().toLowerCase();
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email) ? email : '';
  }

  static int _parseGuestCount(Map<String, dynamic> data) {
    final raw = data['guestCount'] ?? data['numberOfGuests'];
    if (raw == null) return 0;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      return int.tryParse(raw) ?? 0;
    }
    return 0;
  }

  // ─── Report Computation ─────────────────────────────────────
  static Map<String, dynamic> _computeStats(
    List<Map<String, dynamic>> orders,
    List<String> branchIds, {
    List<AggregatorConfig> aggregatorConfigs = const [],
  }) {
    double totalRevenue = 0;
    int completedOrders = 0;
    int cancelledOrders = 0;
    int dineInGuests = 0;
    double dineInRevenue = 0.0;
    final Map<String, double> revenueBySource = {};
    final Map<String, double> revenueByBranch = {};
    final Map<String, int> countBySource = {};
    final Map<String, int> countByBranch = {};
    final Map<String, Map<String, dynamic>> itemSales = {};
    final Map<int, double> revenueByHour = {};
    final Map<int, int> ordersByHour = {};
    final Map<String, int> ordersByType = {};
    double totalDiscount = 0;
    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);

    for (final order in orders) {
      final amount = resolveOrderAmount(order);
      final isBillable = _isBillableOrder(order);
      final isProblem = _isProblemOrder(order);
      final source = _sourceLabel(order, aggregatorConfigs);
      final orderType =
          AppConstants.normalizeOrderType(order['Order_type']?.toString());
      final ts = _safeDate(order['timestamp']);

      if (isBillable) {
        totalRevenue += amount;
        completedOrders++;

        final cleanType = orderType.toLowerCase();
        if (cleanType == AppConstants.orderTypeDineIn.toLowerCase() ||
            cleanType == 'dine-in' ||
            cleanType == 'dinein') {
          final count = _parseGuestCount(order);
          final gCount = count > 0 ? count : 1;
          dineInGuests += gCount;
          dineInRevenue += amount;
        }
      } else if (isProblem) {
        cancelledOrders++;
      }

      // Hourly breakdown
      if (ts != null) {
        final hour = ts.hour;
        if (isBillable) {
          revenueByHour[hour] = (revenueByHour[hour] ?? 0) + amount;
        }
        ordersByHour[hour] = (ordersByHour[hour] ?? 0) + 1;
      }

      // Order type breakdown
      ordersByType[orderType] = (ordersByType[orderType] ?? 0) + 1;

      if (!isBillable) continue;

      final aggregatorCharge = AggregatorService.calculateOrderCharge(
        order,
        configs: aggregatorConfigs,
      );
      final sourceLabel =
          aggregatorCharge.isAggregator ? aggregatorCharge.displayName : source;

      // Discount (canonical stacked resolver, no double-counting)
      totalDiscount += DiscountEngine.resolveOrderDiscount(order);

      revenueBySource[sourceLabel] =
          (revenueBySource[sourceLabel] ?? 0) + amount;
      countBySource[sourceLabel] = (countBySource[sourceLabel] ?? 0) + 1;

      final visibleBranches = _visibleOrderBranches(order, normalizedBranchIds);
      if (visibleBranches.isNotEmpty) {
        final branchShare = amount / visibleBranches.length;
        for (final branch in visibleBranches) {
          revenueByBranch[branch] =
              (revenueByBranch[branch] ?? 0) + branchShare;
          countByBranch[branch] = (countByBranch[branch] ?? 0) + 1;
        }
      }

      // Item-level aggregation for billable orders only.
      final rawItems = order['items'] ?? order['orderItems'] ?? [];
      final items = rawItems is List ? rawItems : const [];
      for (final item in items) {
        if (item is! Map) continue;
        final itemData =
            item.map((key, value) => MapEntry(key.toString(), value));
        final itemName = _firstNonEmptyString(itemData, const [
          'name',
          'itemName',
          'menuItemName',
          'productName',
          'title',
        ]);
        final name = itemName.isNotEmpty ? itemName : 'Unknown';
        final qty = _safeDouble(item['quantity'] ?? item['qty']);
        final safeQty = qty > 0 ? qty : 1.0;
        final lineTotal = _firstPositiveDouble([
          item['lineTotal'],
          item['totalPrice'],
          item['total'],
          item['subtotal'],
          item['amount'],
        ]);
        final unitPrice = _firstPositiveDouble([
          item['discountedPrice'],
          item['finalPrice'],
          item['unitPrice'],
          item['price'],
        ]);
        final itemRevenue = lineTotal > 0 ? lineTotal : unitPrice * safeQty;
        if (!itemSales.containsKey(name)) {
          itemSales[name] = {
            'name': name,
            'quantity': 0.0,
            'revenue': 0.0,
            'menuItemId': item['menuItemId'] ?? item['itemId'] ?? ''
          };
        }
        itemSales[name]!['quantity'] =
            _safeDouble(itemSales[name]!['quantity']) + safeQty;
        itemSales[name]!['revenue'] =
            (itemSales[name]!['revenue'] as double) + itemRevenue;
      }
    }

    final avgOrderValue =
        completedOrders > 0 ? totalRevenue / completedOrders : 0.0;

    // Peak hour
    int peakHour = 0;
    int peakOrders = 0;
    ordersByHour.forEach((hour, count) {
      if (count > peakOrders) {
        peakHour = hour;
        peakOrders = count;
      }
    });

    // Items per order
    double totalItems = 0.0;
    for (final item in itemSales.values) {
      totalItems += _safeDouble(item['quantity']);
    }
    final avgItemsPerOrder =
        completedOrders > 0 ? totalItems / completedOrders : 0.0;
    final aggregatorSummary = AggregatorService.summarizeOrders(
      orders,
      configs: aggregatorConfigs,
    );

    return {
      'totalOrders': orders.length,
      'completedOrders': completedOrders,
      'cancelledOrders': cancelledOrders,
      'cancellationRate':
          orders.isNotEmpty ? (cancelledOrders / orders.length * 100) : 0.0,
      'totalRevenue': totalRevenue,
      'avgOrderValue': avgOrderValue,
      'totalDiscount': totalDiscount,
      'aggregatorOrders': aggregatorSummary.orderCount,
      'aggregatorGrossSales': aggregatorSummary.grossSales,
      'aggregatorDeductions': aggregatorSummary.aggregatorDeductions,
      'aggregatorOwnRiderCost': aggregatorSummary.ownRiderCost,
      'aggregatorOrdersBySource': aggregatorSummary.countBySource,
      'aggregatorGrossBySource': aggregatorSummary.grossBySource,
      'aggregatorDeductionsBySource': aggregatorSummary.deductionsBySource,
      'aggregatorOwnRiderCostBySource': aggregatorSummary.ownRiderCostBySource,
      'aggregatorNetReceivable': aggregatorSummary.netReceivable,
      'aggregatorNetAfterOwnRiderCost': aggregatorSummary.netAfterOwnRiderCost,
      'revenueBySource': revenueBySource,
      'revenueByBranch': revenueByBranch,
      'countBySource': countBySource,
      'countByBranch': countByBranch,
      'ordersByType': ordersByType,
      'peakHour': peakHour,
      'peakHourOrders': peakOrders,
      'avgItemsPerOrder': avgItemsPerOrder,
      'dineInGuests': dineInGuests,
      'avgSpendPerGuest': dineInGuests > 0 ? dineInRevenue / dineInGuests : 0.0,
      'itemSales': itemSales.values.toList()
        ..sort((a, b) =>
            _safeDouble(b['quantity']).compareTo(_safeDouble(a['quantity']))),
    };
  }

  // ─── PDF Generation ─────────────────────────────────────────
  static Future<Uint8List> _generatePdf(
    List<Map<String, dynamic>> orders,
    DateTimeRange dateRange,
    Set<String> selectedSections,
    BranchFilterService branchFilter,
    List<String> branchIds,
    Map<String, dynamic> stats,
    List<Map<String, dynamic>> marginData,
    List<Map<String, dynamic>> inventoryData,
    List<Map<String, dynamic>> staffData,
    List<Map<String, dynamic>> payrollData,
    List<Map<String, dynamic>> leaveData,
    Map<String, dynamic> promoData,
    List<Map<String, dynamic>> customerData,
    List<Map<String, dynamic>> expenseData,
    List<Map<String, dynamic>> supplierData,
    List<Map<String, dynamic>> transferData,
    ProfitLossSnapshot? pnlSnapshot,
    FinancialStatementSnapshot? financialSnapshot,
    List<AggregatorConfig> aggregatorConfigs,
    UserScopeService userScope, [
    List<String> exportWarnings = const [],
  ]) async {
    final pdf = pw.Document();
    final dateFmt = DateFormat('MMM dd, yyyy');
    final dateStr =
        '${dateFmt.format(dateRange.start)} – ${dateFmt.format(dateRange.end)}';
    final branchLabel = branchFilter.selectedBranchId == null
        ? (userScope.isSuperAdmin
            ? 'All Branches'
            : 'Your Branches (${branchIds.length})')
        : branchFilter.getBranchName(branchFilter.selectedBranchId!);

    // Load fonts for universal support
    pw.Font? regular;
    pw.Font? bold;
    pw.Font? arabic;

    try {
      regular = await PdfGoogleFonts.robotoRegular();
      bold = await PdfGoogleFonts.robotoBold();
      arabic = await PdfGoogleFonts.notoSansArabicRegular();
    } catch (_) {
      regular = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
    }

    // Load logo
    Uint8List? logoBytes;
    try {
      final data = await rootBundle.load('assets/chowking.webp');
      logoBytes = data.buffer.asUint8List();
    } catch (_) {}

    final theme = pw.ThemeData.withFont(
      base: regular,
      bold: bold,
    ).copyWith(
      defaultTextStyle: pw.TextStyle(
        fontFallback: arabic != null ? [arabic] : [],
      ),
    );

    pw.Widget buildHeader(pw.Context ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                if (logoBytes != null)
                  pw.Image(pw.MemoryImage(logoBytes), width: 70, height: 70)
                else
                  pw.Container(width: 70),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('Chowking',
                        style: pw.TextStyle(
                            fontSize: 18,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.deepPurple)),
                    pw.SizedBox(height: 4),
                    pw.Text('Business Performance Report',
                        style: const pw.TextStyle(
                            fontSize: 12, color: PdfColors.grey800)),
                    pw.Text(dateStr,
                        style: const pw.TextStyle(
                            fontSize: 10, color: PdfColors.grey700)),
                    pw.Text('Branch: $branchLabel',
                        style: const pw.TextStyle(
                            fontSize: 9, color: PdfColors.grey600)),
                  ],
                ),
              ],
            ),
            pw.Divider(color: PdfColors.deepPurple, thickness: 1.5),
            pw.SizedBox(height: 8),
          ],
        );

    pw.Widget buildFooter(pw.Context ctx) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 10),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Powered by QORE ERP',
                style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
              ),
              pw.Text(
                'Page ${ctx.pageNumber}/${ctx.pagesCount} | Generated: ${DateFormat('MMM dd, yyyy HH:mm').format(TimeUtils.nowQatar())}',
                style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey),
              ),
            ],
          ),
        );

    final sections = _buildPdfContent(
        selectedSections,
        stats,
        orders,
        branchFilter,
        marginData,
        inventoryData,
        staffData,
        payrollData,
        leaveData,
        promoData,
        customerData,
        expenseData,
        supplierData,
        transferData,
        pnlSnapshot,
        financialSnapshot,
        aggregatorConfigs,
        exportWarnings);

    for (final sectionWidgets in sections) {
      if (sectionWidgets.isEmpty) continue;
      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(40),
          theme: theme,
          header: buildHeader,
          footer: buildFooter,
          build: (ctx) => sectionWidgets,
        ),
      );
    }

    return Uint8List.fromList(await pdf.save());
  }

  static List<List<pw.Widget>> _buildPdfContent(
    Set<String> selectedSections,
    Map<String, dynamic> stats,
    List<Map<String, dynamic>> orders,
    BranchFilterService branchFilter,
    List<Map<String, dynamic>> marginData,
    List<Map<String, dynamic>> inventoryData,
    List<Map<String, dynamic>> staffData,
    List<Map<String, dynamic>> payrollData,
    List<Map<String, dynamic>> leaveData,
    Map<String, dynamic> promoData,
    List<Map<String, dynamic>> customerData,
    List<Map<String, dynamic>> expenseData,
    List<Map<String, dynamic>> supplierData,
    List<Map<String, dynamic>> transferData,
    ProfitLossSnapshot? pnlSnapshot,
    FinancialStatementSnapshot? financialSnapshot,
    List<AggregatorConfig> aggregatorConfigs, [
    List<String> exportWarnings = const [],
  ]) {
    final sections = <List<pw.Widget>>[];

    if (exportWarnings.isNotEmpty) {
      sections.add([
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(
            color: PdfColors.amber50,
            borderRadius: pw.BorderRadius.circular(6),
            border: pw.Border.all(color: PdfColors.amber400, width: 0.6),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text('Report Warnings / Notes',
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.amber900)),
              pw.SizedBox(height: 3),
              ...exportWarnings.map((w) => pw.Text('• $w',
                  style: const pw.TextStyle(
                      fontSize: 8, color: PdfColors.grey800))),
            ],
          ),
        ),
      ]);
    }

    // Always show summary KPIs
    sections.add([
      pw.Container(
        padding: const pw.EdgeInsets.all(16),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(8)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Total Orders', '${stats['totalOrders']}', PdfColors.blue),
            _pdfKpi(
                'Revenue',
                '$_currency ${(stats['totalRevenue'] as double).toStringAsFixed(0)}',
                PdfColors.green),
            _pdfKpi(
                'Avg Order',
                '$_currency ${(stats['avgOrderValue'] as double).toStringAsFixed(0)}',
                PdfColors.orange),
            _pdfKpi(
                'Cancel Rate',
                '${(stats['cancellationRate'] as double).toStringAsFixed(1)}%',
                PdfColors.red),
            _pdfKpi('Aggregator Orders', '${stats['aggregatorOrders'] ?? 0}',
                PdfColors.teal),
          ],
        ),
      ),
    ]);

    // Formal statements: income statement + direct-method cash flow.
    if (selectedSections.contains('cash_flow') && financialSnapshot != null) {
      sections
          .add(_buildPnlStatementSection(financialSnapshot.incomeStatement));
      sections.add(_buildCashFlowSection(financialSnapshot.cashFlow));
    } else if (selectedSections.contains('profit_margin') &&
        pnlSnapshot != null) {
      sections.add(_buildPnlStatementSection(pnlSnapshot));
    }

    if (selectedSections.contains('balance_sheet') &&
        financialSnapshot != null) {
      sections.add(_buildBalanceSheetSection(financialSnapshot.balanceSheet));
    }

    // Build sections based on selection
    if (selectedSections.contains('sales_summary')) {
      sections.add(_buildSalesSummarySection(stats));
    }

    if (selectedSections.contains('order_details')) {
      sections.add(_buildOrderDetailsTable(orders, aggregatorConfigs));
    }

    if (selectedSections.contains('revenue_by_source')) {
      sections.add(_buildRevenueBySource(stats));
    }

    if (_hasAggregatorSections(selectedSections)) {
      sections.add(_buildAggregatorSummarySection(
        stats,
        orders,
        aggregatorConfigs,
        includeOverview: selectedSections.contains('aggregator_summary'),
        includeCommission: selectedSections.contains('aggregator_commission'),
        includeHistory: selectedSections.contains('aggregator_sales_history'),
      ));
    }

    if (selectedSections.contains('revenue_by_branch')) {
      sections.add(_buildRevenueByBranch(stats, branchFilter));
    }

    if (selectedSections.contains('item_wise_sales')) {
      sections.add(_buildItemWiseSales(stats));
    }

    if (selectedSections.contains('profit_margin')) {
      sections.add(_buildProfitMarginSection(marginData));
    }

    if (selectedSections.contains('inventory_stock')) {
      sections.add(_buildInventorySection(inventoryData));
    }

    if (selectedSections.contains('staff_summary')) {
      sections.add(_buildStaffSection(staffData));
    }

    if (selectedSections.contains('promotions_performance')) {
      sections.add(_buildPromotionsSection(promoData));
    }

    if (selectedSections.contains('customer_summary')) {
      sections.add(_buildCustomerSummarySection(customerData));
    }

    if (selectedSections.contains('expense_summary')) {
      sections.add(_buildExpenseSection(expenseData));
    }

    if (selectedSections.contains('supplier_summary')) {
      sections.add(_buildSupplierSection(supplierData));
    }

    if (selectedSections.contains('payroll_summary')) {
      sections.add(_buildPayrollSection(payrollData, leaveData));
    }

    if (selectedSections.contains('ck_transfers')) {
      sections.add(_buildTransferSection(transferData));
    }

    // Combine the top-level KPI into the first section if there is one to prevent a mostly empty first page
    if (sections.length > 1) {
      final firstSection = sections[1];
      sections[0] = [...sections[0], pw.SizedBox(height: 20), ...firstSection];
      sections.removeAt(1);
    }

    return sections;
  }

  // ─── PDF Section Builders ───────────────────────────────────

  static List<pw.Widget> _buildSalesSummarySection(Map<String, dynamic> stats) {
    final ordersByType = stats['ordersByType'] as Map<String, int>;
    return [
      _pdfSection('Sales Summary'),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(8),
        cellAlignment: pw.Alignment.center,
        headers: ['Metric', 'Value'],
        data: [
          ['Total Orders', '${stats['totalOrders']}'],
          ['Completed Orders', '${stats['completedOrders']}'],
          ['Cancelled Orders', '${stats['cancelledOrders']}'],
          [
            'Cancellation Rate',
            '${(stats['cancellationRate'] as double).toStringAsFixed(3)}%'
          ],
          [
            'Total Revenue',
            'QAR ${(stats['totalRevenue'] as double).toStringAsFixed(2)}'
          ],
          [
            'Avg Order Value',
            'QAR ${(stats['avgOrderValue'] as double).toStringAsFixed(2)}'
          ],
          [
            'Total Discounts',
            'QAR ${(stats['totalDiscount'] as double).toStringAsFixed(2)}'
          ],
          ['Aggregator Orders', '${stats['aggregatorOrders'] ?? 0}'],
          [
            'Aggregator Gross Sales',
            'QAR ${((stats['aggregatorGrossSales'] as double?) ?? 0).toStringAsFixed(2)}'
          ],
          [
            'Aggregator Deductions',
            'QAR ${((stats['aggregatorDeductions'] as double?) ?? 0).toStringAsFixed(2)}'
          ],
          [
            'Peak Hour',
            '${stats['peakHour']}:00 (${stats['peakHourOrders']} orders)'
          ],
          [
            'Avg Items/Order',
            ((stats['avgItemsPerOrder'] as double).toStringAsFixed(3))
          ],
          ['Dine-in Guests Served', '${stats['dineInGuests'] ?? 0}'],
          [
            'Avg Spend/Dine-in Guest',
            'QAR ${((stats['avgSpendPerGuest'] as double?) ?? 0.0).toStringAsFixed(2)}'
          ],
          ...ordersByType.entries
              .map((e) => ['Orders: ${_formatOrderType(e.key)}', '${e.value}']),
        ],
      ),
    ];
  }

  static List<pw.Widget> _buildOrderDetailsTable(
    List<Map<String, dynamic>> orders,
    List<AggregatorConfig> aggregatorConfigs,
  ) {
    final dateFmt = DateFormat('dd/MM HH:mm');
    return [
      _pdfSection('Order Details'),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(6),
        cellStyle: const pw.TextStyle(fontSize: 8.5),
        cellAlignments: const {
          0: pw.Alignment.center,
          1: pw.Alignment.center,
          2: pw.Alignment.centerLeft,
          3: pw.Alignment.center,
          4: pw.Alignment.center,
          5: pw.Alignment.centerRight,
          6: pw.Alignment.centerRight,
          7: pw.Alignment.center,
        },
        columnWidths: const {
          0: pw.FixedColumnWidth(22),
          1: pw.FixedColumnWidth(64),
          2: pw.FlexColumnWidth(2.0),
          3: pw.FlexColumnWidth(1.2),
          4: pw.FixedColumnWidth(32),
          5: pw.FlexColumnWidth(1.4),
          6: pw.FlexColumnWidth(1.4),
          7: pw.FlexColumnWidth(1.2),
        },
        headers: [
          '#',
          'Date',
          'Customer',
          'Source',
          'Items',
          'Total',
          'Agg. Fees',
          'Status'
        ],
        data: orders.take(100).toList().asMap().entries.map((e) {
          final o = e.value;
          final ts = _safeDate(o['timestamp']);
          final date = ts != null ? dateFmt.format(ts) : '-';
          final rawItems = o['items'] ?? o['orderItems'] ?? [];
          final items = rawItems is List ? rawItems.length : 0;
          final amount = resolveOrderAmount(o);
          final aggregatorCharge = AggregatorService.calculateOrderCharge(
            o,
            configs: aggregatorConfigs,
          );
          final customer = resolveCustomerName(o);
          return [
            '${e.key + 1}',
            date,
            customer,
            aggregatorCharge.isAggregator
                ? aggregatorCharge.displayName.toUpperCase()
                : (o['source'] ?? o['Order_source'] ?? 'App')
                    .toString()
                    .toUpperCase(),
            '$items',
            '$_currency ${amount.toStringAsFixed(2)}',
            aggregatorCharge.isAggregator
                ? '$_currency ${aggregatorCharge.totalAggregatorDeduction.toStringAsFixed(2)}'
                : '-',
            (o['status'] ?? '-').toString(),
          ];
        }).toList(),
      ),
      if (orders.length > 100) ...[
        pw.SizedBox(height: 6),
        pw.Text(
          'Showing 100 of ${orders.length} orders. For full data, please export as Excel.',
          style: pw.TextStyle(
            fontSize: 8,
            fontStyle: pw.FontStyle.italic,
            color: PdfColors.grey700,
          ),
        ),
      ],
    ];
  }

  static List<pw.Widget> _buildRevenueBySource(Map<String, dynamic> stats) {
    final revenueBySource = stats['revenueBySource'] as Map<String, double>;
    final countBySource = stats['countBySource'] as Map<String, int>;
    final aggregatorDeductions =
        (stats['aggregatorDeductionsBySource'] as Map<String, double>?) ?? {};
    if (revenueBySource.isEmpty) return [];
    return [
      _pdfSection('Revenue by Source'),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(8),
        cellAlignment: pw.Alignment.center,
        headers: ['Source', 'Orders', 'Revenue', 'Aggregator Fees', 'Net', '%'],
        data: revenueBySource.entries.map((e) {
          final total = stats['totalRevenue'] as double;
          final pct =
              total > 0 ? (e.value / total * 100).toStringAsFixed(3) : '0';
          final fees = aggregatorDeductions[e.key] ?? 0;
          return [
            e.key,
            '${countBySource[e.key] ?? 0}',
            'QAR ${e.value.toStringAsFixed(2)}',
            fees > 0 ? 'QAR ${fees.toStringAsFixed(2)}' : '-',
            'QAR ${(e.value - fees).toStringAsFixed(2)}',
            '$pct%'
          ];
        }).toList(),
      ),
    ];
  }

  static List<pw.Widget> _buildAggregatorSummarySection(
    Map<String, dynamic> stats,
    List<Map<String, dynamic>> orders,
    List<AggregatorConfig> aggregatorConfigs, {
    required bool includeOverview,
    required bool includeCommission,
    required bool includeHistory,
  }) {
    final aggregatorOrderCount = (stats['aggregatorOrders'] as int?) ?? 0;
    final grossSales = (stats['aggregatorGrossSales'] as double?) ?? 0.0;
    final deductions = (stats['aggregatorDeductions'] as double?) ?? 0.0;
    final ownRiderCost = (stats['aggregatorOwnRiderCost'] as double?) ?? 0.0;
    final netReceivable = (stats['aggregatorNetReceivable'] as double?) ?? 0.0;
    final netAfterRider =
        (stats['aggregatorNetAfterOwnRiderCost'] as double?) ?? 0.0;
    final ordersBySource = Map<String, int>.from(
        (stats['aggregatorOrdersBySource'] as Map?) ?? const {});
    final grossBySource = Map<String, double>.from(
        (stats['aggregatorGrossBySource'] as Map?) ?? const {});
    final deductionsBySource = Map<String, double>.from(
        (stats['aggregatorDeductionsBySource'] as Map?) ?? const {});
    final ownRiderBySource = Map<String, double>.from(
        (stats['aggregatorOwnRiderCostBySource'] as Map?) ?? const {});
    final dateFmt = DateFormat('dd/MM HH:mm');

    final aggregatorRows = orders
        .where(_isBillableOrder)
        .map((order) => MapEntry(
              order,
              AggregatorService.calculateOrderCharge(
                order,
                configs: aggregatorConfigs,
              ),
            ))
        .where((entry) => entry.value.isAggregator)
        .map((entry) {
      final order = entry.key;
      final charge = entry.value;
      final ts = _safeDate(order['timestamp']);
      final riderLabel = charge.riderMode == AggregatorService.riderModeOwn
          ? 'Own rider'
          : 'Aggregator rider';
      return [
        ts != null ? dateFmt.format(ts) : '-',
        (order['docId'] ?? order['orderId'] ?? order['id'] ?? '-').toString(),
        charge.displayName.toUpperCase(),
        'QAR ${charge.grossOrderAmount.toStringAsFixed(2)}',
        'QAR ${charge.totalAggregatorDeduction.toStringAsFixed(2)}',
        charge.ownRiderCost > 0
            ? 'QAR ${charge.ownRiderCost.toStringAsFixed(2)}'
            : '-',
        'QAR ${charge.netAfterOwnRiderCost.toStringAsFixed(2)}',
        riderLabel,
      ];
    }).toList();

    if (!includeOverview && !includeCommission && !includeHistory) return [];

    return [
      _pdfSection('Aggregator Reports'),
      pw.SizedBox(height: 8),
      if (includeOverview)
        pw.Table.fromTextArray(
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold, color: PdfColors.white),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.teal),
          cellPadding: const pw.EdgeInsets.all(8),
          cellAlignment: pw.Alignment.center,
          headers: ['Metric', 'Value'],
          data: [
            ['Total Aggregator Orders', '$aggregatorOrderCount'],
            ['Total Aggregator Sales', 'QAR ${grossSales.toStringAsFixed(2)}'],
            [
              'Total Aggregator Commission / Fees',
              'QAR ${deductions.toStringAsFixed(2)}'
            ],
            ['Own Rider Cost', 'QAR ${ownRiderCost.toStringAsFixed(2)}'],
            [
              'Net Receivable From Aggregators',
              'QAR ${netReceivable.toStringAsFixed(2)}'
            ],
            [
              'Net After Aggregator & Rider',
              'QAR ${netAfterRider.toStringAsFixed(2)}'
            ],
          ],
        ),
      if (includeCommission && ordersBySource.isNotEmpty) ...[
        pw.SizedBox(height: 12),
        pw.Text('Sales & Commission by Aggregator',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 6),
        pw.Table.fromTextArray(
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold, color: PdfColors.white),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
          cellPadding: const pw.EdgeInsets.all(7),
          cellAlignment: pw.Alignment.center,
          headers: [
            'Aggregator',
            'Orders',
            'Sales',
            'Fees',
            'Own Rider',
            'Net'
          ],
          data: ordersBySource.entries.map((entry) {
            final source = entry.key;
            final gross = grossBySource[source] ?? 0.0;
            final fees = deductionsBySource[source] ?? 0.0;
            final rider = ownRiderBySource[source] ?? 0.0;
            return [
              source,
              '${entry.value}',
              'QAR ${gross.toStringAsFixed(2)}',
              'QAR ${fees.toStringAsFixed(2)}',
              rider > 0 ? 'QAR ${rider.toStringAsFixed(2)}' : '-',
              'QAR ${(gross - fees - rider).toStringAsFixed(2)}',
            ];
          }).toList(),
        ),
      ],
      if (includeHistory && aggregatorRows.isNotEmpty) ...[
        pw.SizedBox(height: 12),
        pw.Text('Aggregator Sales History',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 6),
        pw.Table.fromTextArray(
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
              fontSize: 8),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey),
          cellPadding: const pw.EdgeInsets.all(5),
          cellStyle: const pw.TextStyle(fontSize: 8),
          cellAlignment: pw.Alignment.center,
          headers: [
            'Date',
            'Order',
            'Aggregator',
            'Sales',
            'Fees',
            'Own Rider',
            'Net',
            'Rider'
          ],
          data: aggregatorRows,
        ),
      ] else if (includeHistory)
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 10),
          child: pw.Text('No aggregator orders found in this date range.'),
        ),
    ];
  }

  static List<pw.Widget> _buildRevenueByBranch(
      Map<String, dynamic> stats, BranchFilterService branchFilter) {
    final revenueByBranch = stats['revenueByBranch'] as Map<String, double>;
    final countByBranch = stats['countByBranch'] as Map<String, int>;
    if (revenueByBranch.isEmpty) return [];
    return [
      _pdfSection('Revenue by Branch'),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(8),
        cellAlignment: pw.Alignment.center,
        headers: ['Branch', 'Orders', 'Revenue', '% of Total'],
        data: revenueByBranch.entries.map((e) {
          final total = stats['totalRevenue'] as double;
          final pct =
              total > 0 ? (e.value / total * 100).toStringAsFixed(3) : '0';
          final name = branchFilter.getBranchName(e.key);
          return [
            name,
            '${countByBranch[e.key] ?? 0}',
            'QAR ${e.value.toStringAsFixed(2)}',
            '$pct%'
          ];
        }).toList(),
      ),
    ];
  }

  static List<pw.Widget> _buildItemWiseSales(Map<String, dynamic> stats) {
    final items = stats['itemSales'] as List<Map<String, dynamic>>;
    if (items.isEmpty) return [];
    return [
      _pdfSection('Item-wise Sales (Top 30)'),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 10),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(6),
        cellAlignment: pw.Alignment.center,
        headers: ['#', 'Item', 'Qty Sold', 'Revenue'],
        data: items.take(30).toList().asMap().entries.map((e) {
          final item = e.value;
          final qty = _safeDouble(item['quantity']);
          final qtyText =
              qty % 1 == 0 ? qty.toInt().toString() : qty.toStringAsFixed(2);
          return [
            '${e.key + 1}',
            item['name'],
            qtyText,
            '$_currency ${(item['revenue'] as double).toStringAsFixed(2)}',
          ];
        }).toList(),
      ),
      if (items.length > 30) ...[
        pw.SizedBox(height: 6),
        pw.Text(
          'Showing top 30 of ${items.length} items. For full data, please export as Excel.',
          style: pw.TextStyle(
            fontSize: 8,
            fontStyle: pw.FontStyle.italic,
            color: PdfColors.grey700,
          ),
        ),
      ],
    ];
  }

  static List<pw.Widget> _buildProfitMarginSection(
      List<Map<String, dynamic>> marginData) {
    if (marginData.isEmpty) {
      return [
        _pdfSection('Profit & Margin Analysis'),
        pw.SizedBox(height: 8),
        pw.Text(
          'No recipe/cost data available. Assign recipes to menu items to enable margin analysis.',
          style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600),
        ),
      ];
    }

    final withCost =
        marginData.where((m) => (m['hasCost'] as bool?) == true).toList();
    final noCost =
        marginData.where((m) => (m['hasCost'] as bool?) != true).toList();

    // ✅ NEW: P&L summary row
    double totalRevenue = 0, totalCost = 0;
    for (final m in withCost) {
      totalRevenue += _safeDouble(m['price']);
      totalCost += _safeDouble(m['cost']);
    }
    final avgMargin = withCost.isNotEmpty
        ? withCost.fold<double>(0, (s, m) => s + _safeDouble(m['margin'])) /
            withCost.length
        : 0.0;

    final widgets = <pw.Widget>[
      _pdfSection('Profit & Margin Analysis'),
      pw.SizedBox(height: 8),
    ];

    if (withCost.isNotEmpty) {
      widgets.add(pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Items with Cost', '${withCost.length}', PdfColors.blue),
            _pdfKpi(
                'Avg Selling Price',
                'QAR ${withCost.isNotEmpty ? (totalRevenue / withCost.length).toStringAsFixed(2) : "0.00"}',
                PdfColors.green),
            _pdfKpi(
                'Avg Food Cost',
                'QAR ${withCost.isNotEmpty ? (totalCost / withCost.length).toStringAsFixed(2) : "0.00"}',
                PdfColors.orange),
            _pdfKpi('Avg Margin', '${avgMargin.toStringAsFixed(3)}%',
                avgMargin >= 50 ? PdfColors.green : PdfColors.orange),
          ],
        ),
      ));
      widgets.add(pw.SizedBox(height: 8));
      widgets.add(pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(6),
        cellStyle: const pw.TextStyle(fontSize: 9),
        cellAlignment: pw.Alignment.center,
        headers: [
          'Item',
          'Category',
          'Selling Price',
          'Dish Cost',
          'Gross Profit',
          'Margin %'
        ],
        data: withCost.take(50).map((m) {
          final margin = _safeDouble(m['margin']);
          return [
            m['name'],
            m['category'],
            'QAR ${_safeDouble(m['price']).toStringAsFixed(2)}',
            'QAR ${_safeDouble(m['cost']).toStringAsFixed(2)}',
            'QAR ${_safeDouble(m['profit']).toStringAsFixed(2)}',
            '${margin.toStringAsFixed(3)}%',
          ];
        }).toList(),
      ));
    }

    if (noCost.isNotEmpty) {
      widgets.add(pw.SizedBox(height: 12));
      widgets.add(pw.Text(
        'Items Without Recipe Cost (${noCost.length} items — assign recipes to calculate margin)',
        style: pw.TextStyle(
            fontSize: 10,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.grey700),
      ));
      widgets.add(pw.SizedBox(height: 4));
      widgets.add(pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey500),
        cellPadding: const pw.EdgeInsets.all(5),
        cellStyle: const pw.TextStyle(fontSize: 9),
        headers: ['Item', 'Category', 'Selling Price', 'Dish Cost', 'Margin %'],
        data: noCost
            .take(30)
            .map((m) => [
                  m['name'],
                  m['category'],
                  'QAR ${_safeDouble(m['price']).toStringAsFixed(2)}',
                  'Not set',
                  'N/A',
                ])
            .toList(),
      ));
    }

    return widgets;
  }

  static List<pw.Widget> _buildInventorySection(
      List<Map<String, dynamic>> inventoryData) {
    if (inventoryData.isEmpty) {
      return [
        _pdfSection('Inventory & Stock Status'),
        pw.SizedBox(height: 8),
        pw.Text('No inventory data available.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    double totalValue = 0;
    int lowStockCount = 0;
    int outOfStockCount = 0;
    for (final item in inventoryData) {
      totalValue += _safeDouble(item['value']);
      if (item['isOut'] == true) {
        outOfStockCount++;
      } else if (item['isLow'] == true) lowStockCount++;
    }

    return [
      _pdfSection('Inventory & Stock Status'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Total Items', '${inventoryData.length}', PdfColors.blue),
            _pdfKpi('Total Value', 'QAR ${totalValue.toStringAsFixed(0)}',
                PdfColors.green),
            _pdfKpi('Low Stock', '$lowStockCount', PdfColors.orange),
            _pdfKpi('Out of Stock', '$outOfStockCount', PdfColors.red),
          ],
        ),
      ),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(5),
        cellStyle: const pw.TextStyle(fontSize: 9),
        cellAlignment: pw.Alignment.center,
        headers: ['Ingredient', 'Stock', 'Unit', 'Value', 'Status'],
        data: inventoryData.take(50).map((i) {
          return [
            i['name'],
            _safeDouble(i['stock']).toStringAsFixed(3),
            i['unit'],
            'QAR ${_safeDouble(i['value']).toStringAsFixed(2)}',
            i['status'],
          ];
        }).toList(),
      ),
      if (inventoryData.length > 50) ...[
        pw.SizedBox(height: 6),
        pw.Text(
          'Showing top 50 of ${inventoryData.length} inventory items. For full data, please export as Excel.',
          style: pw.TextStyle(
            fontSize: 8,
            fontStyle: pw.FontStyle.italic,
            color: PdfColors.grey700,
          ),
        ),
      ],
    ];
  }

  static List<pw.Widget> _buildStaffSection(
      List<Map<String, dynamic>> staffData) {
    if (staffData.isEmpty) {
      return [
        _pdfSection('Staff Summary'),
        pw.SizedBox(height: 8),
        pw.Text('No staff data available.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    final activeCount = staffData.where((s) => s['isActive'] == true).length;
    // Group by role
    final Map<String, int> roleCount = {};
    for (final s in staffData) {
      final role = s['role']?.toString() ?? 'Staff';
      roleCount[role] = (roleCount[role] ?? 0) + 1;
    }

    return [
      _pdfSection('Staff Summary'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Total Staff', '${staffData.length}', PdfColors.blue),
            _pdfKpi('Active', '$activeCount', PdfColors.green),
            _pdfKpi('Roles', '${roleCount.length}', PdfColors.orange),
          ],
        ),
      ),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 10),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(6),
        headers: ['Name', 'Role', 'Email', 'Salary', 'Status'],
        data: staffData.map((s) {
          return [
            s['name'],
            s['role'],
            s['email'],
            'QAR ${_safeDouble(s['salary']).toStringAsFixed(0)}',
            s['isActive'] == true ? 'Active' : 'Inactive',
          ];
        }).toList(),
      ),
    ];
  }

  static List<pw.Widget> _buildPromotionsSection(
      Map<String, dynamic> promoData) {
    final totalActive = promoData['totalActive'] ?? 0;
    final fetchError = promoData['error']?.toString().trim() ?? '';
    if (fetchError.isNotEmpty) {
      return [
        _pdfSection('Promotions Performance'),
        pw.SizedBox(height: 8),
        pw.Text(
          'Unable to load promotions data: $fetchError',
          style: const pw.TextStyle(fontSize: 10, color: PdfColors.red700),
        ),
      ];
    }
    if (totalActive == 0) {
      return [
        _pdfSection('Promotions Performance'),
        pw.SizedBox(height: 8),
        pw.Text('No active promotions found.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    final widgets = <pw.Widget>[
      _pdfSection('Promotions Performance'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Active Combos', '${promoData['activeCombos'] ?? 0}',
                PdfColors.blue),
            _pdfKpi('Active Sales', '${promoData['activeSales'] ?? 0}',
                PdfColors.green),
            _pdfKpi('Active Coupons', '${promoData['activeCoupons'] ?? 0}',
                PdfColors.orange),
          ],
        ),
      ),
    ];

    // Combos table
    final combos = promoData['combos'] as List? ?? [];
    if (combos.isNotEmpty) {
      widgets.add(pw.SizedBox(height: 8));
      widgets.add(pw.Text('Active Combos',
          style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)));
      widgets.add(pw.SizedBox(height: 4));
      widgets.add(pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(5),
        cellStyle: const pw.TextStyle(fontSize: 9),
        headers: ['Name', 'Price', 'Orders'],
        data: combos
            .map((c) => [
                  c['name'],
                  'QAR ${(c['price'] as double).toStringAsFixed(2)}',
                  '${c['orders']}'
                ])
            .toList(),
      ));
    }

    // Coupons table
    final coupons = promoData['coupons'] as List? ?? [];
    if (coupons.isNotEmpty) {
      widgets.add(pw.SizedBox(height: 8));
      widgets.add(pw.Text('Active Coupons',
          style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)));
      widgets.add(pw.SizedBox(height: 4));
      widgets.add(pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(5),
        cellStyle: const pw.TextStyle(fontSize: 9),
        headers: ['Code', 'Discount', 'Uses'],
        data: coupons
            .map((c) => [c['code'], c['value'], '${c['uses']}'])
            .toList(),
      ));
    }

    return widgets;
  }

  static List<pw.Widget> _buildCustomerSummarySection(
      List<Map<String, dynamic>> customerData) {
    final totalCustomers = customerData.length;
    final reachable = customerData.where((c) {
      return (c['phone'] ?? '').toString().isNotEmpty ||
          (c['email'] ?? '').toString().isNotEmpty;
    }).length;
    final totalOrders = customerData.fold<int>(
        0, (runningSum, c) => runningSum + _safeInt(c['orders']));
    final totalRevenue = customerData.fold<double>(
        0, (runningSum, c) => runningSum + _safeDouble(c['revenue']));

    if (customerData.isEmpty) {
      return [
        _pdfSection('Customer Orders & Outreach'),
        pw.SizedBox(height: 8),
        pw.Text('No customer order data found for this report range.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    return [
      _pdfSection('Customer Orders & Outreach'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
          color: PdfColors.grey100,
          borderRadius: pw.BorderRadius.circular(6),
        ),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Customers', '$totalCustomers', PdfColors.blue),
            _pdfKpi('Reachable', '$reachable', PdfColors.green),
            _pdfKpi('Orders', '$totalOrders', PdfColors.orange),
            _pdfKpi('Revenue', 'QAR ${totalRevenue.toStringAsFixed(0)}',
                PdfColors.deepPurple),
          ],
        ),
      ),
      pw.SizedBox(height: 10),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 8),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(4),
        cellStyle: const pw.TextStyle(fontSize: 8),
        headers: [
          'Customer',
          'Phone',
          'Email',
          'Orders',
          'Spend',
          'Last Order',
          'Coupons'
        ],
        data: customerData.take(60).map((c) {
          final last = _safeDate(c['lastOrderAt']);
          final coupons = c['couponCodes'] is List
              ? (c['couponCodes'] as List).join(', ')
              : '';
          return [
            c['name']?.toString() ?? 'Guest',
            c['phone']?.toString() ?? '',
            c['email']?.toString() ?? '',
            _safeInt(c['orders']).toString(),
            'QAR ${_safeDouble(c['revenue']).toStringAsFixed(2)}',
            last == null ? '' : DateFormat('yyyy-MM-dd').format(last),
            coupons,
          ];
        }).toList(),
      ),
      if (customerData.length > 60)
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 6),
          child: pw.Text('Showing top 60 customers by spend.',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
        ),
    ];
  }

  // ─── Cash Flow Statement Section ─────────────────────────────────────────
  static List<pw.Widget> _buildCashFlowSection(CashFlowStatement cashFlow) {
    String _qar(double v) => '$_currency ${v.toStringAsFixed(2)}';

    return [
      _pdfSection('Cash Flow Statement'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Beginning Cash', _qar(cashFlow.beginningCashBalance),
                PdfColors.blue800),
            _pdfKpi('Cash In', _qar(cashFlow.totalOperatingCashInflow),
                PdfColors.green900),
            _pdfKpi('Cash Out', _qar(cashFlow.totalOperatingCashOutflow),
                PdfColors.red900),
          ],
        ),
      ),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(6),
        cellStyle: const pw.TextStyle(fontSize: 9),
        headers: ['Cash Flow Line', 'Amount'],
        data: [
          ['Cash collections', _qar(cashFlow.cashCollections)],
          ['Card collections', _qar(cashFlow.cardCollections)],
          ['Online / bank collections', _qar(cashFlow.onlineCollections)],
          ['Loyalty / points redemptions (non-cash)', _qar(cashFlow.walletCollections)],
          [
            'Aggregator remittances received',
            _qar(cashFlow.aggregatorCollections)
          ],
          ['Other collections', _qar(cashFlow.otherCollections)],
          [
            'Total operating cash inflow',
            _qar(cashFlow.totalOperatingCashInflow)
          ],
          [
            'Paid operating expenses',
            '(${_qar(cashFlow.paidOperatingExpenses)})'
          ],
          [
            'Supplier purchase payments',
            '(${_qar(cashFlow.paidSupplierPurchases)})'
          ],
          ['Payroll paid', '(${_qar(cashFlow.paidPayroll)})'],
          [
            'Net cash from operating activities',
            _qar(cashFlow.netCashFromOperations)
          ],
          [
            'Net cash from investing activities',
            _qar(cashFlow.netCashFromInvesting)
          ],
          [
            'Financing activities',
            _qar(cashFlow.netCashFromFinancing)
          ],
          ['Net change in cash', _qar(cashFlow.netChangeInCash)],
          ['Ending cash and equivalents', _qar(cashFlow.endingCashBalance)],
        ],
      ),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(
          color: PdfColors.amber50,
          borderRadius: pw.BorderRadius.circular(4),
        ),
        child: pw.Text(
          'Aggregator deductions withheld: ${_qar(cashFlow.aggregatorDeductionsWithheld)}. '
          'Aggregator receivable created but not yet settled: ${_qar(cashFlow.aggregatorReceivableCreated)}. '
          'Register cash balance: ${_qar(cashFlow.registerCashBalance)}. '
          'Closed-register cash variance in this period: ${_qar(cashFlow.registerVariance)}.'
          '${cashFlow.reconciliationDiscrepancy.abs() >= 0.01 ? ' Reconciliation discrepancy: ${_qar(cashFlow.reconciliationDiscrepancy)}.' : ''}',
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800),
        ),
      ),
    ];
  }

  // ─── Balance Sheet Statement Section ─────────────────────────────────────
  static List<pw.Widget> _buildBalanceSheetSection(
    BalanceSheetStatement balance,
  ) {
    String _qar(double v) => '$_currency ${v.toStringAsFixed(2)}';

    pw.Widget _table(String title, List<List<String>> rows, PdfColor color) {
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(title,
              style: pw.TextStyle(
                  fontSize: 12, fontWeight: pw.FontWeight.bold, color: color)),
          pw.SizedBox(height: 4),
          pw.Table.fromTextArray(
            headerStyle: pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.white,
                fontSize: 9),
            headerDecoration: pw.BoxDecoration(color: color),
            cellPadding: const pw.EdgeInsets.all(6),
            cellStyle: const pw.TextStyle(fontSize: 9),
            headers: ['Line', 'Amount'],
            data: rows,
          ),
        ],
      );
    }

    return [
      _pdfSection('Balance Sheet'),
      pw.SizedBox(height: 6),
      pw.Text(
        'As of ${DateFormat('MMM dd, yyyy').format(balance.asOf)}',
        style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
      ),
      pw.SizedBox(height: 10),
      _table(
          'Assets',
          [
            ['Cash and cash equivalents', _qar(balance.cashAndCashEquivalents)],
            ['Accounts receivable', _qar(balance.accountsReceivable)],
            ['Aggregator receivable', _qar(balance.aggregatorReceivable)],
            ['Inventory value', _qar(balance.inventoryValue)],
            ['Other current assets', _qar(balance.otherCurrentAssets)],
            ['TOTAL ASSETS', _qar(balance.totalAssets)],
          ],
          PdfColors.blue800),
      pw.SizedBox(height: 12),
      _table(
          'Liabilities',
          [
            ['Accounts payable', _qar(balance.accountsPayable)],
            ['Supplier payable', _qar(balance.supplierPayable)],
            ['Payroll payable / accrued wages', _qar(balance.payrollPayable)],
            ['Accrued expenses', _qar(balance.accruedExpenses)],
            ['TOTAL LIABILITIES', _qar(balance.totalLiabilities)],
          ],
          PdfColors.red800),
      pw.SizedBox(height: 12),
      _table(
          'Equity',
          [
            [
              'Retained earnings / owner equity estimate',
              _qar(balance.retainedEarningsEstimate)
            ],
            ['Current period net income', _qar(balance.currentPeriodNetIncome)],
            ['TOTAL EQUITY', _qar(balance.totalEquity)],
          ],
          PdfColors.green800),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(
          color: balance.isBalanced ? PdfColors.green50 : PdfColors.red50,
          borderRadius: pw.BorderRadius.circular(4),
        ),
        child: pw.Text(
          'Balance check: Assets - Liabilities - Equity = ${_qar(balance.balanceCheck)}. '
          'Open receivable documents: ${balance.openCustomerInvoiceCount}. '
          'Open supplier documents: ${balance.openSupplierDocumentCount}.',
          style: pw.TextStyle(
            fontSize: 9,
            color: balance.isBalanced ? PdfColors.green900 : PdfColors.red900,
          ),
        ),
      ),
    ];
  }

  // ─── P&L Statement Section ────────────────────────────────────────────────
  static List<pw.Widget> _buildPnlStatementSection(ProfitLossSnapshot pnl) {
    String _qar(double v) => '$_currency ${v.toStringAsFixed(2)}';
    String _pct(double v) => '${v.toStringAsFixed(1)}%';
    final rev = pnl.totalRevenue;

    // Row builder: [label, amount, pct of revenue]
    pw.Widget _row(
      String label,
      double amount, {
      bool bold = false,
      bool deduction = false,
      PdfColor color = PdfColors.grey900,
      PdfColor? bg,
      int indent = 0,
    }) {
      final prefix = deduction ? '− ' : '  ';
      return pw.Container(
        color: bg,
        padding: pw.EdgeInsets.symmetric(
            vertical: 5, horizontal: 8 + (indent * 16.0)),
        child: pw.Row(
          children: [
            pw.Expanded(
                child: pw.Text(label,
                    style: pw.TextStyle(
                        fontSize: 10,
                        fontWeight: bold ? pw.FontWeight.bold : null,
                        color: color))),
            pw.Text('$prefix${_qar(amount)}',
                style: pw.TextStyle(
                    fontSize: 10,
                    fontWeight: bold ? pw.FontWeight.bold : null,
                    color: color)),
            pw.SizedBox(width: 16),
            pw.SizedBox(
              width: 56,
              child: pw.Text(rev > 0 ? _pct((amount / rev) * 100) : '-',
                  textAlign: pw.TextAlign.right,
                  style: pw.TextStyle(fontSize: 9, color: PdfColors.grey600)),
            ),
          ],
        ),
      );
    }

    pw.Widget _dividerRow() =>
        pw.Divider(color: PdfColors.grey400, thickness: 0.5);

    final widgets = <pw.Widget>[
      _pdfSection('Profit & Loss Statement'),
      pw.SizedBox(height: 4),
      // Column headers
      pw.Container(
        color: PdfColors.deepPurple50,
        padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        child: pw.Row(children: [
          pw.Expanded(
              child: pw.Text('Description',
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.deepPurple))),
          pw.Text('Amount',
              style: pw.TextStyle(
                  fontSize: 9,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.deepPurple)),
          pw.SizedBox(width: 16),
          pw.SizedBox(
              width: 56,
              child: pw.Text('% Revenue',
                  textAlign: pw.TextAlign.right,
                  style: pw.TextStyle(
                      fontSize: 9,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.deepPurple))),
        ]),
      ),

      // Revenue
      _row('Revenue (Completed Orders)', pnl.totalRevenue,
          bold: true, color: PdfColors.blue800),
      if (pnl.totalDiscounts > 0)
        _row('Discounts & Promos Given', pnl.totalDiscounts,
            indent: 1, color: PdfColors.grey700),
      if (pnl.totalRefunds > 0)
        _row('Partial Refunds Deducted', pnl.totalRefunds,
            indent: 1, color: PdfColors.red700),
      if (pnl.totalTax > 0)
        _row('Tax / VAT Recorded in Orders', pnl.totalTax,
            indent: 1, color: PdfColors.indigo700),
      if (pnl.pointsRevenue > 0) ...[
        _row('Real Money Revenue', pnl.realMoneyRevenue,
            indent: 1, color: PdfColors.blue700),
        _row('Loyalty / Points Revenue', pnl.pointsRevenue,
            indent: 1, color: PdfColors.amber800),
      ],
      _dividerRow(),

      // COGS
      _row('(−) Cost of Goods Sold (COGS)', pnl.totalCogs,
          deduction: true, indent: 1, color: PdfColors.orange900),
      if (pnl.wasteLoss > 0)
        _row('Includes Waste & Spoilage Loss', pnl.wasteLoss,
            indent: 2, color: PdfColors.grey700),
      if (pnl.interBranchTransferCredit > 0)
        _row('Less: Inter-branch Transfer-out Credit',
            pnl.interBranchTransferCredit,
            indent: 2, color: PdfColors.teal700),
      pw.Padding(
        padding: const pw.EdgeInsets.only(left: 40, bottom: 4),
        child: pw.Text(
          'Food Cost %: ${_pct(pnl.foodCostPct)}',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
        ),
      ),
      _dividerRow(),

      // Gross Profit
      _row('GROSS PROFIT', pnl.grossProfit,
          bold: true,
          color: pnl.grossProfit >= 0 ? PdfColors.green900 : PdfColors.red900,
          bg: pnl.grossProfit >= 0 ? PdfColors.green50 : PdfColors.red50),
      pw.SizedBox(height: 8),
    ];

    // Operating Expenses
    if (pnl.totalOperatingExpenses > 0) {
      widgets.add(pw.Text('Operating Expenses',
          style: pw.TextStyle(
              fontSize: 10,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.grey800)));
      widgets.add(pw.SizedBox(height: 2));
      if (pnl.aggregatorDeductions > 0) {
        widgets.add(_row(
          '(−) Aggregator deductions — ${pnl.aggregatorOrderCount} orders',
          pnl.aggregatorDeductions,
          deduction: true,
          indent: 1,
          color: PdfColors.pink900,
        ));
      }
      if (pnl.aggregatorOwnRiderCost > 0) {
        widgets.add(_row(
          '(−) Own rider cost for aggregator orders',
          pnl.aggregatorOwnRiderCost,
          deduction: true,
          indent: 1,
          color: PdfColors.purple900,
        ));
      }
      for (final entry in pnl.expensesByCategory.entries) {
        if (entry.value > 0 &&
            entry.key != 'aggregator_commission' &&
            entry.key != 'aggregator_own_rider') {
          widgets.add(_row(
            '(−) ${ProfitLossService.categoryLabel(entry.key)}',
            entry.value,
            deduction: true,
            indent: 1,
            color: PdfColors.red900,
          ));
        }
      }
      widgets.add(_row('Total Operating Expenses', pnl.totalOperatingExpenses,
          bold: true, deduction: true, color: PdfColors.red900));
      widgets.add(_dividerRow());
    }

    // Labour
    if (pnl.totalLabourCost > 0) {
      widgets.add(_row(
        '(−) Labour Cost — ${pnl.staffCount} staff, prorated ${pnl.rangeDays} days',
        pnl.totalLabourCost,
        deduction: true,
        color: PdfColors.purple900,
      ));
      widgets.add(pw.Padding(
        padding: const pw.EdgeInsets.only(left: 24, bottom: 4),
        child: pw.Text(
            pnl.labourCostFromSavedRun
                ? '(Locked saved payroll run, prorated for ${pnl.rangeDays} days)'
                : '(Projected from attendance/config for ${pnl.rangeDays} days)',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      ));
      widgets.add(_dividerRow());
    }

    // Net Profit
    final netColor = pnl.netProfit >= 0 ? PdfColors.green900 : PdfColors.red900;
    final netBg = pnl.netProfit >= 0 ? PdfColors.green50 : PdfColors.red50;
    widgets.addAll([
      _row('NET PROFIT', pnl.netProfit, bold: true, color: netColor, bg: netBg),
      pw.SizedBox(height: 8),
      // Summary insight
      pw.Container(
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(4)),
        child: pw.Text(
          pnl.netProfit >= 0
              ? 'Net margin: ${_pct(pnl.netMarginPct)}  |  COGS: ${_pct(pnl.foodCostPct)}  |  '
                  'Operating expenses: ${rev > 0 ? _pct((pnl.totalOperatingExpenses / rev) * 100) : "0%"}  |  '
                  'Labour: ${rev > 0 ? _pct((pnl.totalLabourCost / rev) * 100) : "0%"}'
              : 'Operating at a loss. Total costs (QAR ${(pnl.totalCogs + pnl.totalOperatingExpenses + pnl.totalLabourCost).toStringAsFixed(0)}) '
                  'exceed revenue (QAR ${pnl.totalRevenue.toStringAsFixed(0)}).',
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
        ),
      ),
    ]);

    return widgets;
  }

  static pw.Widget _pdfKpi(String title, String value, PdfColor color) {
    return pw.Column(children: [
      pw.Text(value,
          style: pw.TextStyle(
              fontSize: 16, fontWeight: pw.FontWeight.bold, color: color)),
      pw.SizedBox(height: 4),
      pw.Text(title,
          style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
    ]);
  }

  static pw.Widget _pdfSection(String title) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      decoration: const pw.BoxDecoration(
        color: PdfColors.deepPurple50,
        border: pw.Border(
            left: pw.BorderSide(color: PdfColors.deepPurple, width: 4)),
      ),
      child: pw.Text(title,
          style: pw.TextStyle(
              fontSize: 15,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.deepPurple)),
    );
  }

  static String _formatOrderType(String type) {
    return type
        .replaceAll('_', ' ')
        .split(' ')
        .map(
            (w) => w.isNotEmpty ? '${w[0].toUpperCase()}${w.substring(1)}' : '')
        .join(' ');
  }

  static List<pw.Widget> _buildExpenseSection(
      List<Map<String, dynamic>> expenseData) {
    if (expenseData.isEmpty) {
      return [
        _pdfSection('Expense Summary'),
        pw.SizedBox(height: 8),
        pw.Text('No expenses recorded for this period.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    double totalExpenses = 0.0;
    for (final e in expenseData) {
      totalExpenses += _safeDouble(e['amount']);
    }

    return [
      _pdfSection('Expense Summary'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Total Paid', 'QAR ${totalExpenses.toStringAsFixed(2)}',
                PdfColors.red),
            _pdfKpi('Total Entries', '${expenseData.length}', PdfColors.purple),
          ],
        ),
      ),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(5),
        cellStyle: const pw.TextStyle(fontSize: 9),
        headers: ['Date', 'Title', 'Category', 'Vendor', 'Amount'],
        data: expenseData.map((e) {
          final date = _safeDate(e['date']);
          return [
            date != null ? DateFormat('MMM dd').format(date) : '-',
            e['title']?.toString() ?? '-',
            e['category']?.toString() ?? '-',
            e['vendor']?.toString() ?? '-',
            'QAR ${_safeDouble(e['amount']).toStringAsFixed(2)}',
          ];
        }).toList(),
      ),
    ];
  }

  static List<pw.Widget> _buildSupplierSection(
      List<Map<String, dynamic>> supplierData) {
    if (supplierData.isEmpty) {
      return [
        _pdfSection('Supplier Purchase Detail'),
        pw.SizedBox(height: 8),
        pw.Text('No supplier purchase activity found for this period.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    final summary = <String, Map<String, dynamic>>{};
    for (final row in supplierData) {
      final supplierName = row['supplierName']?.toString() ?? 'Unknown';
      final bucket = summary.putIfAbsent(
        supplierName,
        () => {
          'orders': <String>{},
          'orderedTotal': 0.0,
          'receivedTotal': 0.0,
          'receivedLines': 0,
          'lastReceived': null,
        },
      );
      (bucket['orders'] as Set<String>).add(row['poId']?.toString() ?? '');
      bucket['orderedTotal'] = _safeDouble(bucket['orderedTotal']) +
          _safeDouble(row['orderedTotal']);
      bucket['receivedTotal'] = _safeDouble(bucket['receivedTotal']) +
          _safeDouble(row['receivedTotal']);
      if (_safeDouble(row['receivedQty']) > 0) {
        bucket['receivedLines'] = _safeInt(bucket['receivedLines']) + 1;
      }
      final receivedDate = _safeDate(row['receivedDate']);
      final currentLast = bucket['lastReceived'] as DateTime?;
      if (receivedDate != null &&
          (currentLast == null || receivedDate.isAfter(currentLast))) {
        bucket['lastReceived'] = receivedDate;
      }
    }

    final dateFmt = DateFormat('dd/MM/yy');
    final summaryRows = summary.entries.map((entry) {
      final bucket = entry.value;
      final lastReceived = bucket['lastReceived'] as DateTime?;
      return [
        entry.key,
        '${(bucket['orders'] as Set<String>).where((id) => id.isNotEmpty).length}',
        'QAR ${_safeDouble(bucket['orderedTotal']).toStringAsFixed(2)}',
        'QAR ${_safeDouble(bucket['receivedTotal']).toStringAsFixed(2)}',
        '${bucket['receivedLines']}',
        lastReceived != null ? dateFmt.format(lastReceived) : '-',
      ];
    }).toList()
      ..sort((a, b) => b[3].compareTo(a[3]));

    return [
      _pdfSection('Supplier Purchase Detail'),
      pw.SizedBox(height: 8),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(7),
        cellAlignment: pw.Alignment.center,
        headers: [
          'Supplier',
          'POs',
          'Ordered',
          'Received Value',
          'Received Lines',
          'Last Receipt'
        ],
        data: summaryRows.take(40).toList(),
      ),
      pw.SizedBox(height: 12),
      pw.Text('Line Item Detail',
          style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 6),
      pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 8),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey),
        cellPadding: const pw.EdgeInsets.all(4),
        cellStyle: const pw.TextStyle(fontSize: 8),
        headers: [
          'PO',
          'Date',
          'Supplier',
          'Ingredient',
          'Ordered',
          'Received',
          'Unit Cost',
          'Received QAR',
          'Status'
        ],
        data: supplierData.take(120).map((row) {
          final orderDate = _safeDate(row['orderDate']);
          return [
            row['poNumber']?.toString() ?? '-',
            orderDate != null ? dateFmt.format(orderDate) : '-',
            row['supplierName']?.toString() ?? '-',
            row['ingredientName']?.toString() ?? '-',
            '${_safeDouble(row['orderedQty']).toStringAsFixed(2)} ${row['unit'] ?? ''}',
            '${_safeDouble(row['receivedQty']).toStringAsFixed(2)} ${row['unit'] ?? ''}',
            'QAR ${_safeDouble(row['unitCost']).toStringAsFixed(2)}',
            'QAR ${_safeDouble(row['receivedTotal']).toStringAsFixed(2)}',
            row['status']?.toString().toUpperCase() ?? '-',
          ];
        }).toList(),
      ),
    ];
  }

  // ✅ Component 7 UPGRADE: Richer PDF payroll section with KPI summary + per-run breakdown + leave summary
  static List<pw.Widget> _buildPayrollSection(
      List<Map<String, dynamic>> payrollData,
      List<Map<String, dynamic>> leaveData) {
    if (payrollData.isEmpty && leaveData.isEmpty) {
      return [
        _pdfSection('Payroll & Salaries Breakdown'),
        pw.SizedBox(height: 8),
        pw.Text('No payroll runs found for this period.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    double totalNet = 0;
    double totalGross = 0;
    double totalDeductions = 0;
    int totalStaff = 0;
    for (final run in payrollData) {
      totalNet += _safeDouble(run['totalNetPay']);
      totalGross += _safeDouble(run['totalGrossPay']);
      totalDeductions += _safeDouble(run['totalDeductions']);
      totalStaff = _safeInt(run['staffCount']) > totalStaff
          ? _safeInt(run['staffCount'])
          : totalStaff;
    }

    // Aggregate leave stats
    int approvedPaidDays = 0, approvedUnpaidDays = 0, pendingCount = 0;
    for (final req in leaveData) {
      final status = req['status'] as String? ?? '';
      final days = _safeInt(req['totalDays'], fallback: 1);
      final isPaid = req['isPaid'] as bool? ?? true;
      if (status == 'approved') {
        if (isPaid) {
          approvedPaidDays += days;
        } else {
          approvedUnpaidDays += days;
        }
      } else if (status == 'pending') {
        pendingCount++;
      }
    }

    final widgets = <pw.Widget>[
      _pdfSection('Payroll & Salaries Breakdown'),
      pw.SizedBox(height: 8),
    ];

    if (payrollData.isNotEmpty) {
      widgets.addAll([
        // KPI Summary row
        pw.Container(
          padding: const pw.EdgeInsets.all(12),
          decoration: pw.BoxDecoration(
              color: PdfColors.deepPurple50,
              borderRadius: pw.BorderRadius.circular(6),
              border:
                  pw.Border.all(color: PdfColors.deepPurple200, width: 0.5)),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
            children: [
              _pdfKpi('Total Runs', '${payrollData.length}', PdfColors.blue800),
              _pdfKpi('Total Staff', '$totalStaff', PdfColors.indigo),
              _pdfKpi('Gross Pay', 'QAR ${totalGross.toStringAsFixed(2)}',
                  PdfColors.orange800),
              _pdfKpi('Deductions', 'QAR ${totalDeductions.toStringAsFixed(2)}',
                  PdfColors.red700),
              _pdfKpi('Net Pay', 'QAR ${totalNet.toStringAsFixed(2)}',
                  PdfColors.green800),
            ],
          ),
        ),
        pw.SizedBox(height: 10),
        // Per-run breakdown table
        pw.Table.fromTextArray(
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
              fontSize: 9),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
          cellPadding: const pw.EdgeInsets.all(6),
          cellStyle: const pw.TextStyle(fontSize: 9),
          cellAlignments: {
            0: pw.Alignment.centerLeft,
            1: pw.Alignment.center,
            2: pw.Alignment.center,
            3: pw.Alignment.centerRight,
            4: pw.Alignment.centerRight,
            5: pw.Alignment.centerRight,
            6: pw.Alignment.centerLeft,
          },
          headers: [
            'Period',
            'Run Date',
            'Staff',
            'Gross Pay',
            'Deductions',
            'Net Pay',
            'Run By'
          ],
          data: payrollData.map((run) {
            final runAt = (run['runAt'] as Timestamp?)?.toDate();
            final gross = _safeDouble(run['totalGrossPay']);
            final deductions = _safeDouble(run['totalDeductions']);
            final net = _safeDouble(run['totalNetPay']);
            return [
              '${run['month']}/${run['year']}',
              runAt != null ? DateFormat('dd/MM/yy').format(runAt) : '-',
              '${run['staffCount'] ?? 0}',
              'QAR ${gross.toStringAsFixed(2)}',
              deductions > 0 ? '-QAR ${deductions.toStringAsFixed(2)}' : '-',
              'QAR ${net.toStringAsFixed(2)}',
              run['runBy']?.toString() ?? 'System',
            ];
          }).toList(),
        ),
      ]);
    }

    // Leave Summary subsection
    widgets.addAll([
      pw.SizedBox(height: 16),
      pw.Text('Leave Management Summary',
          style: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              fontSize: 11,
              color: PdfColors.teal800)),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.teal50,
            borderRadius: pw.BorderRadius.circular(6),
            border: pw.Border.all(color: PdfColors.teal200, width: 0.5)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Total Requests', '${leaveData.length}', PdfColors.teal800),
            _pdfKpi('Approved (Paid)', '$approvedPaidDays days',
                PdfColors.green800),
            _pdfKpi('Approved (Unpaid)', '$approvedUnpaidDays days',
                PdfColors.red700),
            _pdfKpi('Pending', '$pendingCount requests', PdfColors.orange800),
          ],
        ),
      ),
    ]);

    if (leaveData.isNotEmpty) {
      widgets.add(pw.SizedBox(height: 10));
      widgets.add(pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.teal),
        cellPadding: const pw.EdgeInsets.all(6),
        cellStyle: const pw.TextStyle(fontSize: 9),
        cellAlignments: {
          0: pw.Alignment.centerLeft,
          1: pw.Alignment.centerLeft,
          2: pw.Alignment.center,
          3: pw.Alignment.center,
          4: pw.Alignment.center,
          5: pw.Alignment.centerLeft,
        },
        headers: ['Staff', 'Leave Type', 'From', 'To', 'Days', 'Status'],
        data: leaveData.map((req) {
          return [
            req['staffName']?.toString() ?? '-',
            (req['leaveType'] as String? ?? 'other')
                .replaceAll('_', ' ')
                .toUpperCase(),
            req['startDate']?.toString() ?? '-',
            req['endDate']?.toString() ?? '-',
            '${req['totalDays'] ?? 1}${(req['isPaid'] == false) ? ' (Unpaid)' : ''}',
            (req['status'] as String? ?? '').toUpperCase(),
          ];
        }).toList(),
      ));
    }

    return widgets;
  }

  static List<pw.Widget> _buildTransferSection(
      List<Map<String, dynamic>> transferData) {
    if (transferData.isEmpty) {
      return [
        _pdfSection('Central Kitchen Transfers'),
        pw.SizedBox(height: 8),
        pw.Text('No transfers recorded for this period.',
            style: const pw.TextStyle(fontSize: 11, color: PdfColors.grey600)),
      ];
    }

    // Extract summary (first element)
    final summaryRaw = transferData.firstWhere((t) => t['__summary__'] == true,
        orElse: () => {});
    final totalCount = summaryRaw['totalCount'] ?? 0;
    final receivedCount = summaryRaw['receivedCount'] ?? 0;
    final pendingCount = summaryRaw['pendingCount'] ?? 0;
    final totalValue = _safeDouble(summaryRaw['totalValue']);
    final receivedValue = _safeDouble(summaryRaw['receivedValue']);

    final details =
        transferData.where((t) => t['__summary__'] != true).toList();

    final widgets = <pw.Widget>[
      _pdfSection('Central Kitchen Transfers'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
          children: [
            _pdfKpi('Total Transfers', '$totalCount', PdfColors.blue),
            _pdfKpi('Received', '$receivedCount', PdfColors.green),
            _pdfKpi('Pending', '$pendingCount', PdfColors.orange),
            _pdfKpi('Total Value', 'QAR ${totalValue.toStringAsFixed(0)}',
                PdfColors.purple),
            _pdfKpi('Received Value', 'QAR ${receivedValue.toStringAsFixed(0)}',
                PdfColors.teal),
          ],
        ),
      ),
      pw.SizedBox(height: 8),
    ];

    if (details.isNotEmpty) {
      final dateFmt = DateFormat('dd/MM HH:mm');
      widgets.add(pw.Table.fromTextArray(
        headerStyle: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
            fontSize: 9),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
        cellPadding: const pw.EdgeInsets.all(5),
        cellStyle: const pw.TextStyle(fontSize: 9),
        cellAlignment: pw.Alignment.center,
        headers: [
          'Transfer #',
          'Date',
          'From',
          'To',
          'Items',
          'Value',
          'Status'
        ],
        data: details.take(50).map((t) {
          final createdAt = (t['createdAt'] as Timestamp?)?.toDate();
          final itemSummary = _transferItemSummary(t['items']);
          return [
            t['transferNumber'] ?? '-',
            createdAt != null ? dateFmt.format(createdAt) : '-',
            t['sourceBranchName'] ?? '-',
            t['destinationBranchName'] ?? '-',
            itemSummary,
            'QAR ${_safeDouble(t['totalCost']).toStringAsFixed(2)}',
            (t['status'] ?? '-').toString().toUpperCase(),
          ];
        }).toList(),
      ));
    }

    // Top items transferred
    final topItems = (summaryRaw['topItems'] as List? ?? [])
        .whereType<Map>()
        .map((i) => Map<String, dynamic>.from(i))
        .toList();
    if (topItems.isNotEmpty) {
      widgets.addAll([
        pw.SizedBox(height: 8),
        pw.Text('Top Transferred Items',
            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Table.fromTextArray(
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
              fontSize: 9),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.deepPurple),
          cellPadding: const pw.EdgeInsets.all(5),
          cellStyle: const pw.TextStyle(fontSize: 9),
          headers: ['Item', 'Type', 'Total Qty'],
          data: topItems
              .map((i) => [
                    i['name']?.toString() ?? '-',
                    (i['itemType'] ?? AppConstants.transferItemTypeIngredient)
                                .toString() ==
                            AppConstants.transferItemTypeDish
                        ? 'Dish'
                        : 'Ingredient',
                    _safeDouble(i['quantity']).toStringAsFixed(3),
                  ])
              .toList(),
        ),
      ]);
    }

    return widgets;
  }

  static void _applyColumnWidths(xl.Sheet sheet, List<double> widths) {
    for (var i = 0; i < widths.length; i++) {
      sheet.setColumnWidth(i, widths[i]);
    }
  }

  // ─── Excel Generation ───────────────────────────────────────
  static Future<Uint8List> _generateExcel(
    List<Map<String, dynamic>> orders,
    DateTimeRange dateRange,
    Set<String> selectedSections,
    BranchFilterService branchFilter,
    List<String> branchIds,
    Map<String, dynamic> stats,
    List<Map<String, dynamic>> marginData,
    List<Map<String, dynamic>> inventoryData,
    List<Map<String, dynamic>> staffData,
    List<Map<String, dynamic>> payrollData,
    List<Map<String, dynamic>> leaveData,
    Map<String, dynamic> promoData,
    List<Map<String, dynamic>> customerData,
    List<Map<String, dynamic>> expenseData,
    List<Map<String, dynamic>> supplierData,
    List<Map<String, dynamic>> transferData,
    ProfitLossSnapshot? pnlSnapshot,
    FinancialStatementSnapshot? financialSnapshot,
    List<AggregatorConfig> aggregatorConfigs, [
    List<String> exportWarnings = const [],
    UserScopeService? userScope,
  ]) async {
    final excel = xl.Excel.createExcel();
    final dateFmt = DateFormat('MMM dd, yyyy');
    final dateStr =
        '${dateFmt.format(dateRange.start)} – ${dateFmt.format(dateRange.end)}';
    final branchLabel = branchFilter.selectedBranchId == null
        ? ((userScope?.isSuperAdmin ?? false)
            ? 'All Branches'
            : 'Your Branches (${branchIds.length})')
        : branchFilter.getBranchName(branchFilter.selectedBranchId!);
    final generatedAtStr =
        DateFormat('MMM dd, yyyy HH:mm').format(TimeUtils.nowQatar());

    // ─── Summary Sheet (always) ─────────────────────────────
    final summarySheet = excel['Summary'];
    _applyColumnWidths(summarySheet, [38.0, 26.0]);
    summarySheet.appendRow([xl.TextCellValue('Business Report')]);
    summarySheet.appendRow([
      xl.TextCellValue('Disclaimer'),
      xl.TextCellValue('Unaudited Management Report'),
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Branch'),
      xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(branchLabel)),
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Period'),
      xl.TextCellValue(dateStr),
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Timezone'),
      xl.TextCellValue(TimeUtils.timeZoneLocation),
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Generated At'),
      xl.TextCellValue(generatedAtStr),
    ]);
    summarySheet.appendRow([xl.TextCellValue('')]);
    summarySheet
        .appendRow([xl.TextCellValue('Metric'), xl.TextCellValue('Value')]);
    summarySheet.appendRow([
      xl.TextCellValue('Total Orders'),
      xl.IntCellValue(stats['totalOrders'] as int)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Completed Orders'),
      xl.IntCellValue(stats['completedOrders'] as int)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Cancelled Orders'),
      xl.IntCellValue(stats['cancelledOrders'] as int)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Cancellation Rate'),
      xl.TextCellValue(
          '${(stats['cancellationRate'] as double).toStringAsFixed(1)}%')
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Total Revenue ($_currency)'),
      xl.DoubleCellValue(stats['totalRevenue'] as double)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Avg Order Value ($_currency)'),
      xl.DoubleCellValue(stats['avgOrderValue'] as double)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Total Discounts ($_currency)'),
      xl.DoubleCellValue(stats['totalDiscount'] as double)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Aggregator Orders'),
      xl.IntCellValue((stats['aggregatorOrders'] as int?) ?? 0)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Aggregator Gross Sales ($_currency)'),
      xl.DoubleCellValue((stats['aggregatorGrossSales'] as double?) ?? 0)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Aggregator Deductions ($_currency)'),
      xl.DoubleCellValue((stats['aggregatorDeductions'] as double?) ?? 0)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Own Rider Cost for Aggregators ($_currency)'),
      xl.DoubleCellValue((stats['aggregatorOwnRiderCost'] as double?) ?? 0)
    ]);
    summarySheet.appendRow([
      xl.TextCellValue('Peak Hour'),
      xl.TextCellValue(
          '${stats['peakHour']}:00 (${stats['peakHourOrders']} orders)')
    ]);
    if (exportWarnings.isNotEmpty) {
      summarySheet.appendRow([xl.TextCellValue('')]);
      summarySheet.appendRow([
        xl.TextCellValue('WARNINGS / NOTES'),
        xl.TextCellValue('Details'),
      ]);
      for (final warning in exportWarnings) {
        summarySheet.appendRow([
          xl.TextCellValue('Warning'),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(warning)),
        ]);
      }
    }

    // ─── Income Statement + Cash Flow Statement ──────────────────────
    final exportPnl = financialSnapshot?.incomeStatement ?? pnlSnapshot;
    if ((selectedSections.contains('cash_flow') ||
            selectedSections.contains('profit_margin')) &&
        exportPnl != null) {
      final pnl = exportPnl;
      final pnlSheet = excel['Income Statement'];
      final rev = pnl.totalRevenue;

      void _addPnlRow(String desc, double amount, [String type = '']) {
        pnlSheet.appendRow([
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(desc)),
          xl.TextCellValue(type),
          xl.DoubleCellValue(amount),
          xl.TextCellValue(
              rev > 0 ? '${((amount / rev) * 100).toStringAsFixed(1)}%' : '-'),
        ]);
      }

      pnlSheet.appendRow([
        xl.TextCellValue('Description'),
        xl.TextCellValue('Type'),
        xl.TextCellValue('Amount ($_currency)'),
        xl.TextCellValue('% Revenue')
      ]);

      // Revenue
      _addPnlRow('Revenue (Completed Orders)', pnl.totalRevenue, 'Income');
      if (pnl.totalDiscounts > 0) {
        _addPnlRow('  Discounts & Promos Given', pnl.totalDiscounts, 'Memo');
      }
      if (pnl.totalRefunds > 0) {
        _addPnlRow('  Partial Refunds Deducted', pnl.totalRefunds, 'Memo');
      }
      if (pnl.totalTax > 0) {
        _addPnlRow('  Tax / VAT Recorded in Orders', pnl.totalTax, 'Memo');
      }
      if (pnl.pointsRevenue > 0) {
        _addPnlRow('  Real Money Revenue', pnl.realMoneyRevenue, 'Memo');
        _addPnlRow('  Loyalty / Points Revenue', pnl.pointsRevenue, 'Memo');
      }
      pnlSheet.appendRow([xl.TextCellValue('')]);

      // COGS
      _addPnlRow('Cost of Goods Sold (COGS)', pnl.totalCogs, 'Deduction');
      if (pnl.wasteLoss > 0) {
        _addPnlRow('  Includes Waste & Spoilage', pnl.wasteLoss, 'Memo');
      }
      if (pnl.interBranchTransferCredit > 0) {
        _addPnlRow('  Less: Transfer-out Credit',
            pnl.interBranchTransferCredit, 'Credit');
      }

      // Gross
      pnlSheet.appendRow([xl.TextCellValue('')]);
      _addPnlRow('GROSS PROFIT', pnl.grossProfit, 'Subtotal');
      pnlSheet.appendRow([xl.TextCellValue('')]);

      // Operating Expenses
      if (pnl.totalOperatingExpenses > 0) {
        pnlSheet.appendRow([
          xl.TextCellValue('OPERATING EXPENSES'),
          xl.TextCellValue('Group'),
          xl.TextCellValue(''),
          xl.TextCellValue('')
        ]);
        if (pnl.aggregatorDeductions > 0) {
          _addPnlRow(
              '  Aggregator deductions (${pnl.aggregatorOrderCount} orders)',
              pnl.aggregatorDeductions,
              'Deduction');
        }
        if (pnl.aggregatorOwnRiderCost > 0) {
          _addPnlRow('  Own rider cost for aggregator orders',
              pnl.aggregatorOwnRiderCost, 'Deduction');
        }
        for (final entry in pnl.expensesByCategory.entries) {
          if (entry.value > 0 &&
              entry.key != 'aggregator_commission' &&
              entry.key != 'aggregator_own_rider') {
            _addPnlRow('  ${ProfitLossService.categoryLabel(entry.key)}',
                entry.value, 'Deduction');
          }
        }
        _addPnlRow(
            'Total Operating Expenses', pnl.totalOperatingExpenses, 'Subtotal');
        pnlSheet.appendRow([xl.TextCellValue('')]);
      }

      // Labour
      if (pnl.totalLabourCost > 0) {
        final basis = pnl.labourCostFromSavedRun
            ? 'locked payroll'
            : 'projected';
        _addPnlRow(
            'Labour Cost (${pnl.staffCount} staff, ${pnl.rangeDays}d, $basis)',
            pnl.totalLabourCost,
            'Deduction');
        pnlSheet.appendRow([xl.TextCellValue('')]);
      }

      // Net
      _addPnlRow('NET PROFIT', pnl.netProfit, 'Total');
      _applyColumnWidths(pnlSheet, const [44.0, 16.0, 18.0, 16.0]);
    }

    if (selectedSections.contains('cash_flow') && financialSnapshot != null) {
      final cf = financialSnapshot.cashFlow;
      final cfSheet = excel['Cash Flow Statement'];
      cfSheet.appendRow(
          [xl.TextCellValue('Line'), xl.TextCellValue('Amount ($_currency)')]);
      void addCf(String label, double amount) {
        cfSheet
            .appendRow([xl.TextCellValue(label), xl.DoubleCellValue(amount)]);
      }

      addCf('Beginning cash and equivalents', cf.beginningCashBalance);
      addCf('Cash collections', cf.cashCollections);
      addCf('Card collections', cf.cardCollections);
      addCf('Online / bank collections', cf.onlineCollections);
      addCf('Loyalty / points redemptions (non-cash)', cf.walletCollections);
      addCf('Aggregator remittances received', cf.aggregatorCollections);
      addCf('Other collections', cf.otherCollections);
      addCf('Total operating cash inflow', cf.totalOperatingCashInflow);
      addCf('Paid operating expenses', -cf.paidOperatingExpenses);
      addCf('Supplier purchase payments', -cf.paidSupplierPurchases);
      addCf('Payroll paid', -cf.paidPayroll);
      addCf('Net cash from operating activities', cf.netCashFromOperations);
      addCf('Net cash from investing activities', cf.netCashFromInvesting);
      addCf('Financing activities', cf.netCashFromFinancing);
      addCf('Net change in cash', cf.netChangeInCash);
      addCf('Ending cash and equivalents', cf.endingCashBalance);
      addCf('Reconciliation discrepancy', cf.reconciliationDiscrepancy);
      addCf('Register cash balance', cf.registerCashBalance);
      addCf('Closed-register cash variance', cf.registerVariance);
      addCf('Aggregator deductions withheld', cf.aggregatorDeductionsWithheld);
      addCf('Aggregator receivable created', cf.aggregatorReceivableCreated);
      _applyColumnWidths(cfSheet, const [44.0, 18.0]);
    }

    // ─── Balance Sheet Sheet ──────────────────────
    if (selectedSections.contains('balance_sheet') &&
        financialSnapshot != null) {
      final bs = financialSnapshot.balanceSheet;
      final sheet = excel['Balance Sheet'];
      sheet.appendRow([
        xl.TextCellValue('As of'),
        xl.TextCellValue(DateFormat('yyyy-MM-dd').format(bs.asOf)),
      ]);
      sheet.appendRow([xl.TextCellValue('')]);
      sheet.appendRow([
        xl.TextCellValue('Section'),
        xl.TextCellValue('Line'),
        xl.TextCellValue('Amount ($_currency)')
      ]);

      void addBs(String section, String line, double amount) {
        sheet.appendRow([
          xl.TextCellValue(section),
          xl.TextCellValue(line),
          xl.DoubleCellValue(amount),
        ]);
      }

      addBs('Assets', 'Cash and cash equivalents', bs.cashAndCashEquivalents);
      addBs('Assets', 'Accounts receivable', bs.accountsReceivable);
      addBs('Assets', 'Aggregator receivable', bs.aggregatorReceivable);
      addBs('Assets', 'Inventory value', bs.inventoryValue);
      addBs('Assets', 'Other current assets', bs.otherCurrentAssets);
      addBs('Assets', 'TOTAL ASSETS', bs.totalAssets);
      sheet.appendRow([xl.TextCellValue('')]);
      addBs('Liabilities', 'Accounts payable', bs.accountsPayable);
      addBs('Liabilities', 'Supplier payable', bs.supplierPayable);
      addBs(
          'Liabilities', 'Payroll payable / accrued wages', bs.payrollPayable);
      addBs('Liabilities', 'Accrued expenses', bs.accruedExpenses);
      addBs('Liabilities', 'TOTAL LIABILITIES', bs.totalLiabilities);
      sheet.appendRow([xl.TextCellValue('')]);
      addBs('Equity', 'Retained earnings / owner equity estimate',
          bs.retainedEarningsEstimate);
      addBs('Equity', 'Current period net income', bs.currentPeriodNetIncome);
      addBs('Equity', 'TOTAL EQUITY', bs.totalEquity);
      sheet.appendRow([xl.TextCellValue('')]);
      addBs('Check', 'Assets - Liabilities - Equity', bs.balanceCheck);
      sheet.appendRow([
        xl.TextCellValue('Open customer receivable documents'),
        xl.IntCellValue(bs.openCustomerInvoiceCount),
      ]);
      sheet.appendRow([
        xl.TextCellValue('Open supplier documents'),
        xl.IntCellValue(bs.openSupplierDocumentCount),
      ]);
      _applyColumnWidths(sheet, const [22.0, 42.0, 18.0]);
    }

    // ─── Aggregator Reports ──────────────────────
    if (_hasAggregatorSections(selectedSections)) {
      final ordersBySource = Map<String, int>.from(
          (stats['aggregatorOrdersBySource'] as Map?) ?? const {});
      final grossBySource = Map<String, double>.from(
          (stats['aggregatorGrossBySource'] as Map?) ?? const {});
      final deductionsBySource = Map<String, double>.from(
          (stats['aggregatorDeductionsBySource'] as Map?) ?? const {});
      final ownRiderBySource = Map<String, double>.from(
          (stats['aggregatorOwnRiderCostBySource'] as Map?) ?? const {});
      final netReceivable =
          (stats['aggregatorNetReceivable'] as double?) ?? 0.0;
      final netAfterRider =
          (stats['aggregatorNetAfterOwnRiderCost'] as double?) ?? 0.0;

      if (selectedSections.contains('aggregator_summary')) {
        final sheet = excel['Aggregator Overview'];
        sheet.appendRow([
          xl.TextCellValue('Metric'),
          xl.TextCellValue('Value'),
        ]);
        sheet.appendRow([
          xl.TextCellValue('Total Aggregator Orders'),
          xl.IntCellValue((stats['aggregatorOrders'] as int?) ?? 0),
        ]);
        sheet.appendRow([
          xl.TextCellValue('Total Aggregator Sales ($_currency)'),
          xl.DoubleCellValue((stats['aggregatorGrossSales'] as double?) ?? 0),
        ]);
        sheet.appendRow([
          xl.TextCellValue('Total Aggregator Commission / Fees ($_currency)'),
          xl.DoubleCellValue((stats['aggregatorDeductions'] as double?) ?? 0),
        ]);
        sheet.appendRow([
          xl.TextCellValue('Own Rider Cost ($_currency)'),
          xl.DoubleCellValue((stats['aggregatorOwnRiderCost'] as double?) ?? 0),
        ]);
        sheet.appendRow([
          xl.TextCellValue('Net Receivable From Aggregators ($_currency)'),
          xl.DoubleCellValue(netReceivable),
        ]);
        sheet.appendRow([
          xl.TextCellValue('Net After Aggregator & Rider ($_currency)'),
          xl.DoubleCellValue(netAfterRider),
        ]);
        _applyColumnWidths(sheet, const [44.0, 22.0]);
      }

      if (selectedSections.contains('aggregator_commission')) {
        final sheet = excel['Aggregator Commission'];
        sheet.appendRow([
          xl.TextCellValue('Aggregator'),
          xl.TextCellValue('Orders'),
          xl.TextCellValue('Gross Sales ($_currency)'),
          xl.TextCellValue('Commission / Fees ($_currency)'),
          xl.TextCellValue('Own Rider Cost ($_currency)'),
          xl.TextCellValue('Net Receivable ($_currency)'),
          xl.TextCellValue('Net After Aggregator & Rider ($_currency)'),
        ]);
        for (final entry in ordersBySource.entries) {
          final source = entry.key;
          final gross = grossBySource[source] ?? 0.0;
          final fees = deductionsBySource[source] ?? 0.0;
          final rider = ownRiderBySource[source] ?? 0.0;
          sheet.appendRow([
            xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(source)),
            xl.IntCellValue(entry.value),
            xl.DoubleCellValue(gross),
            xl.DoubleCellValue(fees),
            xl.DoubleCellValue(rider),
            xl.DoubleCellValue(gross - fees),
            xl.DoubleCellValue(gross - fees - rider),
          ]);
        }
        _applyColumnWidths(
            sheet, const [20.0, 12.0, 18.0, 22.0, 18.0, 20.0, 24.0]);
      }

      if (selectedSections.contains('aggregator_sales_history')) {
        final sheet = excel['Aggregator Sales History'];
        sheet.appendRow([
          xl.TextCellValue('Date'),
          xl.TextCellValue('Order ID'),
          xl.TextCellValue('Aggregator'),
          xl.TextCellValue('Gross Sales ($_currency)'),
          xl.TextCellValue('Commission %'),
          xl.TextCellValue('Commission % Amount ($_currency)'),
          xl.TextCellValue('Commission Per Order ($_currency)'),
          xl.TextCellValue('Aggregator Rider Fee ($_currency)'),
          xl.TextCellValue('Own Rider Cost ($_currency)'),
          xl.TextCellValue('Total Aggregator Deduction ($_currency)'),
          xl.TextCellValue('Net Receivable ($_currency)'),
          xl.TextCellValue('Net After Own Rider ($_currency)'),
          xl.TextCellValue('Rider Mode'),
          xl.TextCellValue('Status'),
          xl.TextCellValue('Branch IDs'),
        ]);
        final orderDateFmt = DateFormat('yyyy-MM-dd HH:mm');
        for (final order in orders) {
          if (!_isBillableOrder(order)) continue;
          final charge = AggregatorService.calculateOrderCharge(
            order,
            configs: aggregatorConfigs,
          );
          if (!charge.isAggregator) continue;
          final ts = _safeDate(order['timestamp']);
          sheet.appendRow([
            xl.TextCellValue(ts != null ? orderDateFmt.format(ts) : ''),
            xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
                (order['docId'] ?? order['orderId'] ?? order['id'] ?? '')
                    .toString())),
            xl.TextCellValue(
                SpreadsheetSecurity.sanitizeCell(charge.displayName)),
            xl.DoubleCellValue(charge.grossOrderAmount),
            xl.DoubleCellValue(charge.commissionPercent),
            xl.DoubleCellValue(charge.commissionPercentAmount),
            xl.DoubleCellValue(charge.commissionPerOrderAmount),
            xl.DoubleCellValue(charge.aggregatorRiderFee),
            xl.DoubleCellValue(charge.ownRiderCost),
            xl.DoubleCellValue(charge.totalAggregatorDeduction),
            xl.DoubleCellValue(charge.netReceivableFromAggregator),
            xl.DoubleCellValue(charge.netAfterOwnRiderCost),
            xl.TextCellValue(charge.riderMode == AggregatorService.riderModeOwn
                ? 'Own Rider'
                : 'Aggregator Rider'),
            xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
                order['status']?.toString() ?? '')),
            xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
                _branchIdsFromData(order).join(', '))),
          ]);
        }
        _applyColumnWidths(sheet, const [
          18.0,
          24.0,
          18.0,
          18.0,
          14.0,
          20.0,
          20.0,
          20.0,
          18.0,
          24.0,
          20.0,
          20.0,
          16.0,
          14.0,
          22.0
        ]);
      }
    }

    // ─── Orders Sheet ─────────────────────────────────────────
    if (selectedSections.contains('order_details') ||
        selectedSections.contains('sales_summary')) {
      final ordersSheet = excel['Orders'];
      ordersSheet.appendRow([
        xl.TextCellValue('Date'),
        xl.TextCellValue('Customer'),
        xl.TextCellValue('Source'),
        xl.TextCellValue('Type'),
        xl.TextCellValue('Items'),
        xl.TextCellValue('Total ($_currency)'),
        xl.TextCellValue('Aggregator Deduction ($_currency)'),
        xl.TextCellValue('Own Rider Cost ($_currency)'),
        xl.TextCellValue('Net Receivable ($_currency)'),
        xl.TextCellValue('Net After Own Rider ($_currency)'),
        xl.TextCellValue('Status'),
        xl.TextCellValue('Branch'),
      ]);
      final orderDateFmt = DateFormat('yyyy-MM-dd HH:mm');
      for (final order in orders) {
        final ts = _safeDate(order['timestamp']);
        final date = ts != null ? orderDateFmt.format(ts) : '';
        final branchList = order['branchIds'] as List<dynamic>? ?? [];
        final branch = branchList.map((id) => id.toString()).join(', ');
        final rawItems = order['items'] ?? order['orderItems'] ?? [];
        final aggregatorCharge = AggregatorService.calculateOrderCharge(
          order,
          configs: aggregatorConfigs,
        );
        final total = resolveOrderAmount(order);
        final customer = resolveCustomerName(order);
        final netReceivable = aggregatorCharge.isAggregator
            ? aggregatorCharge.netReceivableFromAggregator
            : total;
        final netAfterRider = aggregatorCharge.isAggregator
            ? aggregatorCharge.netAfterOwnRiderCost
            : total;

        ordersSheet.appendRow([
          xl.TextCellValue(date),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(customer)),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              aggregatorCharge.isAggregator
                  ? aggregatorCharge.displayName
                  : (order['source'] ?? order['Order_source'] ?? 'App')
                      .toString())),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              order['Order_type']?.toString() ?? 'delivery')),
          xl.IntCellValue(rawItems is List ? rawItems.length : 0),
          xl.DoubleCellValue(total),
          xl.DoubleCellValue(aggregatorCharge.totalAggregatorDeduction),
          xl.DoubleCellValue(aggregatorCharge.ownRiderCost),
          xl.DoubleCellValue(netReceivable),
          xl.DoubleCellValue(netAfterRider),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              order['status']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(branch)),
        ]);
      }
      _applyColumnWidths(ordersSheet, const [
        18.0,
        24.0,
        18.0,
        14.0,
        10.0,
        16.0,
        22.0,
        18.0,
        20.0,
        22.0,
        14.0,
        20.0
      ]);
    }

    // Revenue by Source
    if (selectedSections.contains('revenue_by_source') ||
        selectedSections.contains('sales_summary')) {
      final sourceSheet = excel['By Source'];
      sourceSheet.appendRow([
        xl.TextCellValue('Source'),
        xl.TextCellValue('Orders'),
        xl.TextCellValue('Revenue ($_currency)'),
        xl.TextCellValue('Aggregator Deductions ($_currency)'),
        xl.TextCellValue('Net After Deductions ($_currency)')
      ]);
      final revBySource = stats['revenueBySource'] as Map<String, double>;
      final countBySource = stats['countBySource'] as Map<String, int>;
      final deductionsBySource =
          (stats['aggregatorDeductionsBySource'] as Map<String, double>?) ?? {};
      for (final entry in revBySource.entries) {
        final deductions = deductionsBySource[entry.key] ?? 0.0;
        sourceSheet.appendRow([
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(entry.key)),
          xl.IntCellValue(countBySource[entry.key] ?? 0),
          xl.DoubleCellValue(entry.value),
          xl.DoubleCellValue(deductions),
          xl.DoubleCellValue(entry.value - deductions)
        ]);
      }
      _applyColumnWidths(sourceSheet, const [20.0, 12.0, 18.0, 22.0, 20.0]);
    }

    // Revenue by Branch
    if (selectedSections.contains('revenue_by_branch') ||
        selectedSections.contains('sales_summary')) {
      final branchSheet = excel['By Branch'];
      branchSheet.appendRow([
        xl.TextCellValue('Branch'),
        xl.TextCellValue('Orders'),
        xl.TextCellValue('Revenue ($_currency)')
      ]);
      final revByBranch = stats['revenueByBranch'] as Map<String, double>;
      final countByBranch = stats['countByBranch'] as Map<String, int>;
      for (final entry in revByBranch.entries) {
        branchSheet.appendRow([
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              branchFilter.getBranchName(entry.key))),
          xl.IntCellValue(countByBranch[entry.key] ?? 0),
          xl.DoubleCellValue(entry.value)
        ]);
      }
      _applyColumnWidths(branchSheet, const [28.0, 12.0, 18.0]);
    }

    // Item Sales
    if (selectedSections.contains('item_wise_sales') ||
        selectedSections.contains('sales_summary')) {
      final itemSheet = excel['Item Sales'];
      itemSheet.appendRow([
        xl.TextCellValue('Item'),
        xl.TextCellValue('Qty Sold'),
        xl.TextCellValue('Revenue ($_currency)')
      ]);
      final items = stats['itemSales'] as List<Map<String, dynamic>>;
      for (final item in items) {
        itemSheet.appendRow([
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(item['name']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(item['quantity'])),
          xl.DoubleCellValue(_safeDouble(item['revenue']))
        ]);
      }
      _applyColumnWidths(itemSheet, const [30.0, 12.0, 18.0]);
    }

    // Profit & Margin — ✅ FIX: split into with-cost / without-cost, use correct headers
    if (selectedSections.contains('profit_margin') && marginData.isNotEmpty) {
      final marginSheet = excel['Profit Margin'];
      marginSheet.appendRow([
        xl.TextCellValue('Item'),
        xl.TextCellValue('Category'),
        xl.TextCellValue('Selling Price ($_currency)'),
        xl.TextCellValue('Dish Cost ($_currency)'),
        xl.TextCellValue('Gross Profit ($_currency)'),
        xl.TextCellValue('Margin %'),
        xl.TextCellValue('Has Recipe Cost'),
      ]);
      for (final m in marginData) {
        final hasCost = (m['hasCost'] as bool?) == true;
        marginSheet.appendRow([
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(m['name']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              m['category']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(m['price'])),
          hasCost
              ? xl.DoubleCellValue(_safeDouble(m['cost']))
              : xl.TextCellValue('Not set'),
          hasCost
              ? xl.DoubleCellValue(_safeDouble(m['profit']))
              : xl.TextCellValue('N/A'),
          hasCost
              ? xl.DoubleCellValue(_safeDouble(m['margin']))
              : xl.TextCellValue('N/A'),
          xl.TextCellValue(hasCost ? 'Yes' : 'No — assign recipe'),
        ]);
      }
      _applyColumnWidths(
          marginSheet, const [30.0, 20.0, 18.0, 16.0, 18.0, 14.0, 20.0]);
    }

    // Inventory
    if (selectedSections.contains('inventory_stock') &&
        inventoryData.isNotEmpty) {
      final invSheet = excel['Inventory'];
      invSheet.appendRow([
        xl.TextCellValue('Ingredient'),
        xl.TextCellValue('Stock'),
        xl.TextCellValue('Unit'),
        xl.TextCellValue('Cost/Unit ($_currency)'),
        xl.TextCellValue('Value ($_currency)'),
        xl.TextCellValue('Status')
      ]);
      for (final i in inventoryData) {
        invSheet.appendRow([
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(i['name']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(i['stock'])),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(i['unit']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(i['costPerUnit'])),
          xl.DoubleCellValue(_safeDouble(i['value'])),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(i['status']?.toString() ?? '')),
        ]);
      }
      _applyColumnWidths(
          invSheet, const [28.0, 12.0, 12.0, 16.0, 16.0, 16.0]);
    }

    // Staff
    if (selectedSections.contains('staff_summary') && staffData.isNotEmpty) {
      final staffSheet = excel['Staff'];
      staffSheet.appendRow([
        xl.TextCellValue('Name'),
        xl.TextCellValue('Role'),
        xl.TextCellValue('Email'),
        xl.TextCellValue('Salary ($_currency)'),
        xl.TextCellValue('Status')
      ]);
      for (final s in staffData) {
        staffSheet.appendRow([
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(s['name']?.toString() ?? '')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(s['role']?.toString() ?? '')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(s['email']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(s['salary'])),
          xl.TextCellValue(s['isActive'] == true ? 'Active' : 'Inactive'),
        ]);
      }
      _applyColumnWidths(staffSheet, const [24.0, 18.0, 28.0, 16.0, 14.0]);
    }

    // Promotions
    if (selectedSections.contains('promotions_performance')) {
      final promoSheet = excel['Promotions'];
      promoSheet.appendRow([
        xl.TextCellValue('Type'),
        xl.TextCellValue('Name/Code'),
        xl.TextCellValue('Details')
      ]);
      for (final c in (promoData['combos'] as List? ?? [])) {
        promoSheet.appendRow([
          xl.TextCellValue('Combo'),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(c['name']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              '$_currency ${c['price']}, ${c['orders']} orders'))
        ]);
      }
      for (final s in (promoData['sales'] as List? ?? [])) {
        promoSheet.appendRow([
          xl.TextCellValue('Sale'),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(s['name']?.toString() ?? '')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell('${s['discount']} OFF'))
        ]);
      }
      for (final c in (promoData['coupons'] as List? ?? [])) {
        promoSheet.appendRow([
          xl.TextCellValue('Coupon'),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(c['code']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              '${c['value']} OFF, ${c['uses']} uses'))
        ]);
      }
      _applyColumnWidths(promoSheet, const [14.0, 26.0, 32.0]);
    }

    if (selectedSections.contains('customer_summary')) {
      final customerSheet = excel['Customers'];
      customerSheet.appendRow([
        xl.TextCellValue('Name'),
        xl.TextCellValue('Phone'),
        xl.TextCellValue('Email'),
        xl.TextCellValue('Orders'),
        xl.TextCellValue('Total Spend ($_currency)'),
        xl.TextCellValue('Discounts Used ($_currency)'),
        xl.TextCellValue('Last Order'),
        xl.TextCellValue('Coupons Used'),
        xl.TextCellValue('Branches'),
        xl.TextCellValue('Reachable'),
      ]);
      final fmt = DateFormat('yyyy-MM-dd HH:mm');
      for (final c in customerData) {
        final last = _safeDate(c['lastOrderAt']);
        final coupons = c['couponCodes'] is List
            ? (c['couponCodes'] as List).join(', ')
            : '';
        final branches =
            c['branchIds'] is List ? (c['branchIds'] as List).join(', ') : '';
        final hasContact = (c['phone'] ?? '').toString().isNotEmpty ||
            (c['email'] ?? '').toString().isNotEmpty;
        customerSheet.appendRow([
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(c['name']?.toString() ?? 'Guest')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(c['phone']?.toString() ?? '')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(c['email']?.toString() ?? '')),
          xl.IntCellValue(_safeInt(c['orders'])),
          xl.DoubleCellValue(_safeDouble(c['revenue'])),
          xl.DoubleCellValue(_safeDouble(c['discount'])),
          xl.TextCellValue(last == null ? '' : fmt.format(last)),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(coupons)),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(branches)),
          xl.TextCellValue(hasContact ? 'Yes' : 'No'),
        ]);
      }
      _applyColumnWidths(customerSheet,
          const [24.0, 18.0, 28.0, 10.0, 18.0, 18.0, 18.0, 24.0, 20.0, 12.0]);
    }

    // Expenses
    if (selectedSections.contains('expense_summary') &&
        expenseData.isNotEmpty) {
      final expSheet = excel['Expenses'];
      expSheet.appendRow([
        xl.TextCellValue('Date'),
        xl.TextCellValue('Title'),
        xl.TextCellValue('Category'),
        xl.TextCellValue('Vendor'),
        xl.TextCellValue('Amount ($_currency)')
      ]);
      for (final e in expenseData) {
        final date = _safeDate(e['date']);
        expSheet.appendRow([
          xl.TextCellValue(
              date != null ? DateFormat('yyyy-MM-dd').format(date) : ''),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(e['title']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              e['category']?.toString() ?? '')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(e['vendor']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(e['amount'])),
        ]);
      }
      _applyColumnWidths(expSheet, const [14.0, 30.0, 22.0, 22.0, 18.0]);
    }

    if (selectedSections.contains('supplier_summary') &&
        supplierData.isNotEmpty) {
      final supplierSheet = excel['Supplier Purchases'];
      supplierSheet.appendRow([
        xl.TextCellValue('PO Number'),
        xl.TextCellValue('Order Date'),
        xl.TextCellValue('Expected Date'),
        xl.TextCellValue('Received Date'),
        xl.TextCellValue('Supplier'),
        xl.TextCellValue('Contact'),
        xl.TextCellValue('Phone'),
        xl.TextCellValue('Email'),
        xl.TextCellValue('Payment Terms'),
        xl.TextCellValue('Ingredient'),
        xl.TextCellValue('Ordered Qty'),
        xl.TextCellValue('Received Qty'),
        xl.TextCellValue('Unit'),
        xl.TextCellValue('Unit Cost ($_currency)'),
        xl.TextCellValue('Ordered Total ($_currency)'),
        xl.TextCellValue('Received Total ($_currency)'),
        xl.TextCellValue('Status'),
        xl.TextCellValue('Branches'),
        xl.TextCellValue('Discrepancy Flags'),
        xl.TextCellValue('Discrepancy Note'),
      ]);
      final dateFmt = DateFormat('yyyy-MM-dd');
      for (final row in supplierData) {
        final orderDate = _safeDate(row['orderDate']);
        final expectedDate = _safeDate(row['expectedDeliveryDate']);
        final receivedDate = _safeDate(row['receivedDate']);
        supplierSheet.appendRow([
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['poNumber']?.toString() ?? '')),
          xl.TextCellValue(orderDate != null ? dateFmt.format(orderDate) : ''),
          xl.TextCellValue(
              expectedDate != null ? dateFmt.format(expectedDate) : ''),
          xl.TextCellValue(
              receivedDate != null ? dateFmt.format(receivedDate) : ''),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['supplierName']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['contactPerson']?.toString() ?? '')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(row['phone']?.toString() ?? '')),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(row['email']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['paymentTerms']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['ingredientName']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(row['orderedQty'])),
          xl.DoubleCellValue(_safeDouble(row['receivedQty'])),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(row['unit']?.toString() ?? '')),
          xl.DoubleCellValue(_safeDouble(row['unitCost'])),
          xl.DoubleCellValue(_safeDouble(row['orderedTotal'])),
          xl.DoubleCellValue(_safeDouble(row['receivedTotal'])),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['status']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              _stringList(row['branchIds']).join(', '))),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['discrepancyFlags']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              row['discrepancyNote']?.toString() ?? '')),
        ]);
      }
      _applyColumnWidths(supplierSheet, const [
        16.0,
        14.0,
        14.0,
        14.0,
        24.0,
        20.0,
        16.0,
        24.0,
        16.0,
        24.0,
        14.0,
        14.0,
        10.0,
        16.0,
        18.0,
        18.0,
        14.0,
        18.0,
        20.0,
        26.0
      ]);
    }

    // CK Transfers
    if (selectedSections.contains('ck_transfers') && transferData.isNotEmpty) {
      final tSheet = excel['CK Transfers'];
      tSheet.appendRow([
        xl.TextCellValue('Transfer #'),
        xl.TextCellValue('Date'),
        xl.TextCellValue('From Branch'),
        xl.TextCellValue('To Branch'),
        xl.TextCellValue('Items'),
        xl.TextCellValue('Value ($_currency)'),
        xl.TextCellValue('Status'),
      ]);
      final dateFmt = DateFormat('yyyy-MM-dd HH:mm');
      for (final t in transferData) {
        if (t['__summary__'] == true) continue;
        final createdAt = (t['createdAt'] as Timestamp?)?.toDate();
        final itemSummary = _transferItemSummary(t['items']);
        tSheet.appendRow([
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              t['transferNumber']?.toString() ?? '')),
          xl.TextCellValue(createdAt != null ? dateFmt.format(createdAt) : ''),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              t['sourceBranchName']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              t['destinationBranchName']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(itemSummary)),
          xl.DoubleCellValue((t['totalCost'] as num?)?.toDouble() ?? 0),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(t['status']?.toString() ?? '')),
        ]);
      }
      _applyColumnWidths(
          tSheet, const [16.0, 18.0, 22.0, 22.0, 36.0, 16.0, 14.0]);
    }

    // ✅ Component 7 UPGRADE: Payroll Excel sheet with gross/deductions breakdown
    if (selectedSections.contains('payroll_summary') &&
        payrollData.isNotEmpty) {
      final pSheet = excel['Payroll'];
      double xlTotalGross = 0,
          xlTotalAllowances = 0,
          xlTotalOvertime = 0,
          xlTotalDed = 0,
          xlTotalNet = 0;
      pSheet.appendRow([
        xl.TextCellValue('Period'),
        xl.TextCellValue('Run Date'),
        xl.TextCellValue('Staff Count'),
        xl.TextCellValue('Total Gross ($_currency)'),
        xl.TextCellValue('Allowances ($_currency)'),
        xl.TextCellValue('Overtime ($_currency)'),
        xl.TextCellValue('Total Deductions ($_currency)'),
        xl.TextCellValue('Total Net ($_currency)'),
        xl.TextCellValue('Run By'),
      ]);
      for (final run in payrollData) {
        final runAt = (run['runAt'] as Timestamp?)?.toDate();
        final gross = _safeDouble(run['totalGrossPay']);
        final allowances = _safeDouble(run['totalAllowancePay']);
        final overtime = _safeDouble(run['totalOvertimePay']);
        final ded = _safeDouble(run['totalDeductions']);
        final net = _safeDouble(run['totalNetPay']);
        xlTotalGross += gross;
        xlTotalAllowances += allowances;
        xlTotalOvertime += overtime;
        xlTotalDed += ded;
        xlTotalNet += net;
        pSheet.appendRow([
          xl.TextCellValue('${run['month']}/${run['year']}'),
          xl.TextCellValue(
              runAt != null ? DateFormat('yyyy-MM-dd').format(runAt) : ''),
          xl.IntCellValue(_safeInt(run['staffCount'])),
          xl.DoubleCellValue(gross),
          xl.DoubleCellValue(allowances),
          xl.DoubleCellValue(overtime),
          xl.DoubleCellValue(ded),
          xl.DoubleCellValue(net),
          xl.TextCellValue(
              SpreadsheetSecurity.sanitizeCell(run['runBy']?.toString() ?? '')),
        ]);
      }
      // Totals row
      pSheet.appendRow([
        xl.TextCellValue('TOTAL'),
        xl.TextCellValue(''),
        xl.TextCellValue(''),
        xl.DoubleCellValue(xlTotalGross),
        xl.DoubleCellValue(xlTotalAllowances),
        xl.DoubleCellValue(xlTotalOvertime),
        xl.DoubleCellValue(xlTotalDed),
        xl.DoubleCellValue(xlTotalNet),
        xl.TextCellValue(''),
      ]);
      _applyColumnWidths(pSheet,
          const [14.0, 14.0, 12.0, 18.0, 18.0, 16.0, 20.0, 18.0, 20.0]);
    }

    if (selectedSections.contains('payroll_summary') && leaveData.isNotEmpty) {
      final lSheet = excel['Leave'];
      lSheet.appendRow([
        xl.TextCellValue('Staff Name'),
        xl.TextCellValue('Leave Type'),
        xl.TextCellValue('Start Date'),
        xl.TextCellValue('End Date'),
        xl.TextCellValue('Total Days'),
        xl.TextCellValue('Paid/Unpaid'),
        xl.TextCellValue('Status'),
      ]);
      for (final req in leaveData) {
        lSheet.appendRow([
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              req['staffName']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              (req['leaveType'] as String? ?? '')
                  .replaceAll('_', ' ')
                  .toUpperCase())),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              req['startDate']?.toString() ?? '')),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              req['endDate']?.toString() ?? '')),
          xl.IntCellValue(_safeInt(req['totalDays'], fallback: 1)),
          xl.TextCellValue((req['isPaid'] == false) ? 'Unpaid' : 'Paid'),
          xl.TextCellValue(SpreadsheetSecurity.sanitizeCell(
              (req['status'] as String? ?? '').toUpperCase())),
        ]);
      }
      _applyColumnWidths(
          lSheet, const [24.0, 18.0, 14.0, 14.0, 12.0, 14.0, 14.0]);
    }

    // Remove default sheet
    excel.delete('Sheet1');

    final bytes = excel.encode();
    if (bytes == null) {
      throw StateError('Failed to generate Excel export.');
    }
    return Uint8List.fromList(bytes);
  }
}
