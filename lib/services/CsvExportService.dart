import 'dart:io';
import 'dart:convert' show utf8;
import 'package:csv/csv.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../Models/IngredientModel.dart';
import '../Models/inventory/purchase_order.dart';
import 'core/branch_query_snapshot_helper.dart';
import '../utils/web_download_stub.dart'
    if (dart.library.js_interop) '../utils/web_download_web.dart';

class CsvExportService {
  /// Neutralize spreadsheet formula injection (CWE-1236) on string cells
  /// while preserving numeric values as-is.
  static dynamic _sanitizeCsvCell(dynamic value) {
    if (value is num || value is bool || value == null) return value;
    final text = value.toString();
    if (text.isEmpty) return text;
    final first = text[0];
    if (first == '=' ||
        first == '+' ||
        first == '-' ||
        first == '@' ||
        first == '\t' ||
        first == '\r') {
      return "'$text";
    }
    return text;
  }

  /// General wrapper to generate CSV, save it, and trigger a share dialog or mailto
  static Future<void> _exportAndShare(BuildContext context, String fileName,
      List<List<dynamic>> csvData) async {
    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => const Center(
          child: CircularProgressIndicator(color: Colors.deepPurple),
        ),
      );

      final sanitized = csvData
          .map((row) => row.map(_sanitizeCsvCell).toList())
          .toList();
      final String csvString = const ListToCsvConverter().convert(sanitized);

      // Web download using BLOBs
      if (kIsWeb) {
        downloadCsvBytes(utf8.encode(csvString), fileName);
        if (context.mounted) Navigator.pop(context); // close dialog
        return;
      }

      final directory = await getApplicationDocumentsDirectory();
      final path = '${directory.path}/$fileName';
      final file = File(path);
      await file.writeAsString(csvString);

      if (context.mounted) Navigator.pop(context); // close dialog

      // We use share_plus as it natively triggers the OS share sheet which supports email attachments
      // much better than a raw mailto URI which often drops attachments on iOS/Android.
      await Share.shareXFiles(
        [XFile(path)],
        text: 'Attached is the requested CSV export: $fileName',
        subject: 'Chowking Analytics Export',
      );
    } catch (e) {
      if (context.mounted) Navigator.pop(context);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to export CSV. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  static Future<void> exportWasteHistory(BuildContext context,
      List<String> branchIds, DateTimeRange dateRange) async {
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: FirebaseFirestore.instance
          .collectionGroup('waste_entries')
          .where('wasteDate',
              isGreaterThanOrEqualTo: Timestamp.fromDate(dateRange.start))
          .where('wasteDate',
              isLessThanOrEqualTo: Timestamp.fromDate(dateRange.end))
          .orderBy('wasteDate', descending: true),
      branchIds: branchIds,
      operation: 'waste history CSV export',
      sort: (a, b) => _timestampMillis(b.data()['wasteDate'])
          .compareTo(_timestampMillis(a.data()['wasteDate'])),
    );

    final List<List<dynamic>> rows = [
      [
        'Date',
        'Item Name',
        'Item Type',
        'Quantity',
        'Unit',
        'Estimated Loss (QAR)',
        'Reason',
        'Recorded By',
        'Notes'
      ]
    ];

    for (var doc in docs) {
      final data = doc.data();
      final date = (data['wasteDate'] as Timestamp?)?.toDate();
      rows.add([
        date != null ? DateFormat('yyyy-MM-dd HH:mm').format(date) : '-',
        data['itemName'] ?? '-',
        data['itemType'] ?? '-',
        data['quantity'] ?? 0,
        data['unit'] ?? '-',
        (data['estimatedLoss'] ?? 0).toDouble(),
        data['reason'] ?? '-',
        data['recordedBy'] ?? '-',
        data['notes'] ?? ''
      ]);
    }

    final filename =
        'Waste_History_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv';
    if (!context.mounted) return;
    await _exportAndShare(context, filename, rows);
  }

  static Future<void> exportPurchaseOrders(BuildContext context,
      List<String> branchIds, DateTimeRange dateRange) async {
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: FirebaseFirestore.instance
          .collection('purchase_orders')
          .where('orderDate',
              isGreaterThanOrEqualTo: Timestamp.fromDate(dateRange.start))
          .where('orderDate',
              isLessThanOrEqualTo: Timestamp.fromDate(dateRange.end))
          .orderBy('orderDate', descending: true),
      branchIds: branchIds,
      operation: 'purchase order CSV export',
      sort: (a, b) => _timestampMillis(b.data()['orderDate'])
          .compareTo(_timestampMillis(a.data()['orderDate'])),
    );

    final List<List<dynamic>> rows = [
      [
        'PO Number',
        'Order Date',
        'Supplier',
        'Status',
        'Total Amount (QAR)',
        'Expected Delivery',
        'Received Date'
      ]
    ];

    for (var doc in docs) {
      final data = doc.data();
      final orderDate = (data['orderDate'] as Timestamp?)?.toDate();
      final expDelDate = (data['expectedDeliveryDate'] as Timestamp?)?.toDate();
      final recDate = (data['receivedDate'] as Timestamp?)?.toDate();

      rows.add([
        data['poNumber'] ?? '-',
        orderDate != null ? DateFormat('yyyy-MM-dd').format(orderDate) : '-',
        data['supplierName'] ?? '-',
        data['status'] ?? '-',
        (data['totalAmount'] ?? 0).toDouble(),
        expDelDate != null ? DateFormat('yyyy-MM-dd').format(expDelDate) : '-',
        recDate != null ? DateFormat('yyyy-MM-dd').format(recDate) : '-',
      ]);
    }

    final filename =
        'Purchase_Orders_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv';
    if (!context.mounted) return;
    await _exportAndShare(context, filename, rows);
  }

  static Future<void> exportPurchaseOrdersFromData(
    BuildContext context,
    List<PurchaseOrder> orders,
  ) async {
    final List<List<dynamic>> rows = [
      [
        'PO Number',
        'Order Date',
        'Supplier',
        'Status',
        'Total Amount (QAR)',
        'Expected Delivery',
        'Received Date'
      ]
    ];

    for (final order in orders) {
      final orderDate = order.orderDate;
      final expDelDate = order.expectedDeliveryDate;
      final recDate = order.receivedDate;

      rows.add([
        order.poNumber,
        DateFormat('yyyy-MM-dd').format(orderDate),
        order.supplierName,
        order.status,
        order.totalAmount,
        expDelDate != null ? DateFormat('yyyy-MM-dd').format(expDelDate) : '-',
        recDate != null ? DateFormat('yyyy-MM-dd').format(recDate) : '-',
      ]);
    }

    final filename =
        'Purchase_Orders_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv';
    await _exportAndShare(context, filename, rows);
  }

  static Future<void> exportInventoryStockFromData(
    BuildContext context,
    List<IngredientModel> ingredients, {
    required String branchId,
  }) async {
    final rows = <List<dynamic>>[
      [
        'Ingredient',
        'Category',
        'Unit',
        'Current Stock',
        'Min Threshold',
        'Unit Cost (QAR)',
        'Inventory Value (QAR)',
        'SKU',
        'Barcode',
        'Status',
      ]
    ];

    for (final ingredient in ingredients) {
      final stock = ingredient.getStock(branchId);
      final minThreshold = ingredient.getMinThreshold(branchId);
      final status = ingredient.isOutOfStock(branchId)
          ? 'Out of Stock'
          : ingredient.isLowStock(branchId)
              ? 'Low Stock'
              : ingredient.isExpired
                  ? 'Expired'
                  : ingredient.isExpiringSoon
                      ? 'Expiring Soon'
                      : 'In Stock';

      rows.add([
        ingredient.name,
        IngredientModel.categoryLabel(ingredient.category),
        ingredient.unit,
        stock,
        minThreshold,
        ingredient.costPerUnit,
        stock * ingredient.costPerUnit,
        ingredient.sku ?? '',
        ingredient.barcode ?? '',
        status,
      ]);
    }

    final filename =
        'Inventory_Stock_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv';
    await _exportAndShare(context, filename, rows);
  }

  static Future<void> exportStockMovements(BuildContext context,
      List<String> branchIds, DateTimeRange dateRange) async {
    final docs = await BranchQuerySnapshotHelper.getByBranches(
      baseQuery: FirebaseFirestore.instance
          .collectionGroup('stock_movements')
          .where('createdAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(dateRange.start))
          .where('createdAt',
              isLessThanOrEqualTo: Timestamp.fromDate(dateRange.end))
          .orderBy('createdAt', descending: true),
      branchIds: branchIds,
      operation: 'stock movement CSV export',
      sort: (a, b) => _timestampMillis(b.data()['createdAt'])
          .compareTo(_timestampMillis(a.data()['createdAt'])),
    );

    final List<List<dynamic>> rows = [
      [
        'Date',
        'Movement Type',
        'Item Name',
        'Quantity Change',
        'Balance Before',
        'Balance After',
        'Reason',
        'Recorded By'
      ]
    ];

    for (var doc in docs) {
      final data = doc.data();
      final date = (data['createdAt'] as Timestamp?)?.toDate();

      rows.add([
        date != null ? DateFormat('yyyy-MM-dd HH:mm').format(date) : '-',
        data['movementType'] ?? '-',
        data['ingredientName'] ?? '-',
        (data['quantity'] ?? 0).toDouble(),
        (data['balanceBefore'] ?? 0).toDouble(),
        (data['balanceAfter'] ?? 0).toDouble(),
        data['reason'] ?? data['warning'] ?? '-',
        data['recordedBy'] ?? '-',
      ]);
    }

    final filename =
        'Stock_Movements_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv';
    if (!context.mounted) return;
    await _exportAndShare(context, filename, rows);
  }

  /// Export pre-built stocktake rows (with actual counts, variances, etc.)
  static Future<void> exportStocktakeFromRows(
      BuildContext context, List<List<dynamic>> rows) async {
    final filename =
        'Stocktake_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.csv';
    await _exportAndShare(context, filename, rows);
  }

  static int _timestampMillis(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num) return value.toInt();
    return 0;
  }
}
