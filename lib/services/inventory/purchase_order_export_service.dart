import 'package:excel/excel.dart' as excel_lib;
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../export/csv_export_service.dart';
import '../../Models/inventory/purchase_order.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/spreadsheet_security.dart';

class PurchaseOrderExportService {
  static Future<void> exportOrders(
    BuildContext context, {
    required List<PurchaseOrder> orders,
    required String format,
  }) async {
    if (orders.isEmpty) {
      throw Exception('There are no purchase orders to export.');
    }

    if (format == 'csv') {
      await CsvExportService.exportPurchaseOrdersFromData(context, orders);
      return;
    }

    final progressLabel = format == 'pdf'
        ? 'Generating PDF export...'
        : 'Generating Excel export...';

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        content: Row(
          children: [
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: Color(0xFF8AB4F8),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(child: Text(progressLabel)),
          ],
        ),
      ),
    );

    try {
      if (format == 'excel') {
        final bytes = _buildExcel(orders);
        await FileSaver.instance.saveFile(
          name:
              'Purchase_Orders_${DateFormat('yyyyMMdd').format(TimeUtils.nowQatar())}',
          bytes: Uint8List.fromList(bytes),
          fileExtension: 'xlsx',
          mimeType: MimeType.microsoftExcel,
        );
      } else if (format == 'pdf') {
        final bytes = await _buildPdf(orders);
        await FileSaver.instance.saveFile(
          name:
              'Purchase_Orders_${DateFormat('yyyyMMdd').format(TimeUtils.nowQatar())}',
          bytes: Uint8List.fromList(bytes),
          fileExtension: 'pdf',
          mimeType: MimeType.pdf,
        );
      } else {
        throw Exception('Unsupported export format: $format');
      }

      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              format == 'pdf'
                  ? 'Purchase order PDF export is ready.'
                  : 'Purchase order Excel export is ready.',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to export purchase orders. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  static List<int> _buildExcel(List<PurchaseOrder> orders) {
    final excel = excel_lib.Excel.createExcel();
    final summarySheet = excel['Summary'];
    final ordersSheet = excel['Purchase Orders'];

    final totalAmount = orders.fold<double>(
      0,
      (runningTotal, order) => runningTotal + order.totalAmount,
    );
    final statusCounts = <String, int>{};
    for (final order in orders) {
      final status = order.status;
      statusCounts[status] = (statusCounts[status] ?? 0) + 1;
    }

    summarySheet.appendRow([
      excel_lib.TextCellValue('Purchase Order Export Summary'),
    ]);
    summarySheet.appendRow([
      excel_lib.TextCellValue('Generated At'),
      excel_lib.TextCellValue(
          DateFormat('yyyy-MM-dd HH:mm').format(TimeUtils.nowQatar())),
    ]);
    summarySheet.appendRow([
      excel_lib.TextCellValue('Total Orders'),
      excel_lib.IntCellValue(orders.length),
    ]);
    summarySheet.appendRow([
      excel_lib.TextCellValue('Total Value (QAR)'),
      excel_lib.DoubleCellValue(totalAmount),
    ]);
    for (final entry in statusCounts.entries) {
      summarySheet.appendRow([
        excel_lib.TextCellValue(
            SpreadsheetSecurity.sanitizeCell('Status: ${entry.key}')),
        excel_lib.IntCellValue(entry.value),
      ]);
    }

    ordersSheet.appendRow([
      excel_lib.TextCellValue('PO Number'),
      excel_lib.TextCellValue('Order Date'),
      excel_lib.TextCellValue('Supplier'),
      excel_lib.TextCellValue('Status'),
      excel_lib.TextCellValue('Items'),
      excel_lib.TextCellValue('Total Amount (QAR)'),
      excel_lib.TextCellValue('Expected Delivery'),
      excel_lib.TextCellValue('Received Date'),
      excel_lib.TextCellValue('Created By'),
      excel_lib.TextCellValue('Notes'),
    ]);

    for (final order in orders) {
      ordersSheet.appendRow([
        excel_lib.TextCellValue(
            SpreadsheetSecurity.sanitizeCell(order.poNumber)),
        excel_lib.TextCellValue(_formatDate(order.orderDate)),
        excel_lib.TextCellValue(
            SpreadsheetSecurity.sanitizeCell(order.supplierName)),
        excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(order.status)),
        excel_lib.IntCellValue(order.itemsCount),
        excel_lib.DoubleCellValue(order.totalAmount),
        excel_lib.TextCellValue(_formatDate(order.expectedDeliveryDate)),
        excel_lib.TextCellValue(_formatDate(order.receivedDate)),
        excel_lib.TextCellValue(
            SpreadsheetSecurity.sanitizeCell(order.createdBy)),
        excel_lib.TextCellValue(SpreadsheetSecurity.sanitizeCell(order.notes)),
      ]);
    }

    excel.delete('Sheet1');
    final bytes = excel.encode();
    if (bytes == null) {
      throw Exception('Failed to generate Excel export.');
    }
    return bytes;
  }

  static Future<List<int>> _buildPdf(List<PurchaseOrder> orders) async {
    Uint8List? logoBytes;
    try {
      final logoData = await rootBundle.load('assets/chowking.webp');
      logoBytes = logoData.buffer.asUint8List();
    } catch (_) {}

    final pdf = pw.Document();
    final totalAmount = orders.fold<double>(
      0,
      (runningTotal, order) => runningTotal + order.totalAmount,
    );

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(24),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('Powered by QORE ERP',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
            pw.Text('Page ${context.pageNumber} of ${context.pagesCount}',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
          ],
        ),
        build: (context) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  if (logoBytes != null) ...[
                    pw.Container(
                      width: 44,
                      height: 44,
                      child: pw.Image(
                        pw.MemoryImage(logoBytes),
                        fit: pw.BoxFit.contain,
                      ),
                    ),
                    pw.SizedBox(width: 12),
                  ],
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Purchase Orders Export',
                        style: pw.TextStyle(
                          fontSize: 20,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        'Chowking Restaurant Management',
                        style: const pw.TextStyle(
                          fontSize: 10,
                          color: PdfColors.deepPurple,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              pw.Text(
                'Generated ${DateFormat('yyyy-MM-dd HH:mm').format(TimeUtils.nowQatar())}',
                style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
              ),
            ],
          ),
          pw.SizedBox(height: 12),
          pw.Row(
            children: [
              _pdfSummaryCard('Orders', '${orders.length}'),
              pw.SizedBox(width: 10),
              _pdfSummaryCard(
                  'Total Value', 'QAR ${totalAmount.toStringAsFixed(2)}'),
            ],
          ),
          pw.SizedBox(height: 16),
          pw.TableHelper.fromTextArray(
            headers: const [
              'PO Number',
              'Order Date',
              'Supplier',
              'Status',
              'Items',
              'Total (QAR)',
              'Expected Delivery',
              'Received Date',
            ],
            headerStyle: pw.TextStyle(
              fontSize: 9,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
            ),
            headerDecoration: const pw.BoxDecoration(
              color: PdfColors.deepPurple,
            ),
            cellStyle: const pw.TextStyle(
              fontSize: 8,
              color: PdfColors.black,
            ),
            cellAlignments: const {
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
            },
            data: orders
                .map(
                  (order) => [
                    order.poNumber,
                    _formatDate(order.orderDate),
                    order.supplierName,
                    order.status,
                    '${order.itemsCount}',
                    order.totalAmount.toStringAsFixed(2),
                    _formatDate(order.expectedDeliveryDate),
                    _formatDate(order.receivedDate),
                  ],
                )
                .toList(),
            cellPadding: const pw.EdgeInsets.symmetric(
              horizontal: 6,
              vertical: 5,
            ),
            border: pw.TableBorder.all(
              color: PdfColors.grey300,
              width: 0.4,
            ),
            rowDecoration: const pw.BoxDecoration(color: PdfColors.white),
            oddRowDecoration: const pw.BoxDecoration(color: PdfColors.grey100),
          ),
        ],
      ),
    );

    return pdf.save();
  }

  static pw.Widget _pdfSummaryCard(String label, String value) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey300),
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            label,
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            value,
            style: pw.TextStyle(
              fontSize: 14,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  static String _formatDate(DateTime? date) {
    if (date == null) {
      return '-';
    }
    return DateFormat('yyyy-MM-dd').format(TimeUtils.getRestaurantTime(date));
  }
}
