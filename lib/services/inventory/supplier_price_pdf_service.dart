import 'package:file_saver/file_saver.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../Models/inventory/supplier.dart';
import '../../Models/inventory/supplier_item_price.dart';

class SupplierPricePdfService {
  static const _primary = PdfColor.fromInt(0xFF2563EB);
  static const _muted = PdfColor.fromInt(0xFF64748B);
  static const _border = PdfColor.fromInt(0xFFE2E8F0);
  static const _surface = PdfColor.fromInt(0xFFF8FAFC);

  static Future<void> downloadPriceListPdf({
    required Supplier supplier,
    required List<SupplierItemPrice> prices,
  }) async {
    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      ),
    );
    final now = DateTime.now();
    Uint8List? logoBytes;
    try {
      final logoData = await rootBundle.load('assets/chowking.webp');
      logoBytes = logoData.buffer.asUint8List();
    } catch (_) {}

    final activeCount = prices.where((price) => price.isActive).length;
    final avgCost = prices.isEmpty
        ? 0.0
        : prices.fold<double>(
              0,
              (total, price) => total + price.normalizedUnitCost,
            ) /
            prices.length;

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          _header(supplier, now, logoBytes),
          pw.SizedBox(height: 18),
          pw.Row(
            children: [
              _summaryCard('Rows', prices.length.toString()),
              pw.SizedBox(width: 10),
              _summaryCard('Active', activeCount.toString()),
              pw.SizedBox(width: 10),
              _summaryCard(
                  'Avg Normalized Cost', 'QAR ${avgCost.toStringAsFixed(2)}'),
            ],
          ),
          pw.SizedBox(height: 18),
          if (prices.isEmpty)
            pw.Container(
              padding: const pw.EdgeInsets.all(14),
              decoration: pw.BoxDecoration(
                color: _surface,
                border: pw.Border.all(color: _border),
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Text('No supplier price rows found.'),
            )
          else
            _priceTable(prices),
          pw.SizedBox(height: 16),
          pw.Text(
            'Note: Normalized cost is calculated using purchase-unit to stock-unit conversion and is used for vendor comparison.',
            style: const pw.TextStyle(fontSize: 9, color: _muted),
          ),
        ],
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Powered by QORE ERP',
              style: const pw.TextStyle(fontSize: 9, color: _muted),
            ),
            pw.Text(
              'Page ${context.pageNumber} of ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 9, color: _muted),
            ),
          ],
        ),
      ),
    );

    final bytes = await pdf.save();
    await FileSaver.instance.saveFile(
      name:
          'Supplier_Price_List_${_safeFileName(supplier.companyName)}_${DateFormat('yyyyMMdd').format(now)}',
      bytes: Uint8List.fromList(bytes),
      fileExtension: 'pdf',
      mimeType: MimeType.pdf,
    );
  }

  static pw.Widget _header(Supplier supplier, DateTime now, Uint8List? logoBytes) {
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (logoBytes != null) ...[
              pw.Container(
                width: 48,
                height: 48,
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
                  'SUPPLIER PRICE LIST',
                  style: pw.TextStyle(
                    fontSize: 24,
                    color: _primary,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
            pw.SizedBox(height: 6),
            pw.Text(
              supplier.companyName.isEmpty
                  ? 'Unnamed supplier'
                  : supplier.companyName,
              style: pw.TextStyle(
                fontSize: 14,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            pw.SizedBox(height: 3),
            pw.Text(
              [
                supplier.contactPerson,
                supplier.phone,
                supplier.email,
              ].where((value) => value.trim().isNotEmpty).join(' | '),
              style: const pw.TextStyle(fontSize: 10, color: _muted),
            ),
          ],
        ),
      ],
    ),
    pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: pw.BoxDecoration(
            color: _surface,
            border: pw.Border.all(color: _border),
            borderRadius: pw.BorderRadius.circular(6),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Text('Generated',
                  style: const pw.TextStyle(fontSize: 9, color: _muted)),
              pw.Text(DateFormat('dd MMM yyyy, HH:mm').format(now),
                  style: pw.TextStyle(
                      fontSize: 11, fontWeight: pw.FontWeight.bold)),
            ],
          ),
        ),
      ],
    );
  }

  static pw.Widget _summaryCard(String label, String value) {
    return pw.Expanded(
      child: pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(
          color: _surface,
          border: pw.Border.all(color: _border),
          borderRadius: pw.BorderRadius.circular(6),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(label,
                style: const pw.TextStyle(fontSize: 9, color: _muted)),
            pw.SizedBox(height: 4),
            pw.Text(value,
                style:
                    pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  static pw.Widget _priceTable(List<SupplierItemPrice> prices) {
    return pw.TableHelper.fromTextArray(
      headers: const [
        'Ingredient',
        'Vendor SKU',
        'Price',
        'Normalized',
        'MOQ',
        'Lead',
        'Valid',
        'Status',
      ],
      data: prices.map((price) {
        return [
          price.ingredientName,
          price.vendorSku,
          'QAR ${price.pricePerPurchaseUnit.toStringAsFixed(2)} / ${price.purchaseUnit}',
          'QAR ${price.normalizedUnitCost.toStringAsFixed(2)} / ${price.stockUnit}',
          price.minOrderQty > 0 ? _num(price.minOrderQty) : '-',
          price.leadTimeDays > 0 ? '${price.leadTimeDays} days' : '-',
          _validity(price),
          price.isActive ? 'Active' : 'Inactive',
        ];
      }).toList(),
      border: pw.TableBorder.all(color: _border, width: 0.5),
      headerDecoration: const pw.BoxDecoration(color: _primary),
      headerStyle: pw.TextStyle(
        color: PdfColors.white,
        fontSize: 9,
        fontWeight: pw.FontWeight.bold,
      ),
      cellStyle: const pw.TextStyle(fontSize: 8),
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      oddRowDecoration: const pw.BoxDecoration(color: _surface),
      columnWidths: {
        0: const pw.FlexColumnWidth(1.8),
        1: const pw.FlexColumnWidth(1),
        2: const pw.FlexColumnWidth(1.2),
        3: const pw.FlexColumnWidth(1.25),
        4: const pw.FlexColumnWidth(0.7),
        5: const pw.FlexColumnWidth(0.7),
        6: const pw.FlexColumnWidth(1.1),
        7: const pw.FlexColumnWidth(0.8),
      },
    );
  }

  static String _validity(SupplierItemPrice price) {
    final from = price.validFrom == null
        ? ''
        : DateFormat('dd MMM yy').format(price.validFrom!);
    final to = price.validTo == null
        ? ''
        : DateFormat('dd MMM yy').format(price.validTo!);
    if (from.isEmpty && to.isEmpty) return 'Always';
    if (from.isNotEmpty && to.isNotEmpty) return '$from - $to';
    if (from.isNotEmpty) return 'From $from';
    return 'Until $to';
  }

  static String _num(double value) => value.truncateToDouble() == value
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(3);

  static String _safeFileName(String value) {
    final safe = value
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    return safe.isEmpty ? 'supplier' : safe;
  }
}
