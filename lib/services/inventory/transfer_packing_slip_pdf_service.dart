import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../utils/safe_firestore_value.dart';

/// Generates and exports/prints an A4 Packing Slip / Delivery Note PDF for a
/// Central Kitchen stock transfer.
class TransferPackingSlipPdfService {
  static const _primaryColor = PdfColor.fromInt(0xFF1F2937);
  static const _accentColor = PdfColor.fromInt(0xFF2563EB);
  static const _borderColor = PdfColor.fromInt(0xFFE5E7EB);
  static const _bgLight = PdfColor.fromInt(0xFFF9FAFB);
  static const _textMuted = PdfColor.fromInt(0xFF6B7280);

  static Future<Uint8List> generateBytes(Map<String, dynamic> transfer) async {
    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      ),
    );

    final transferNumber =
        (transfer['transferNumber'] ?? transfer['id'] ?? 'TRANSFER').toString();
    final status = (transfer['status'] ?? 'pending')
        .toString()
        .replaceAll('_', ' ')
        .toUpperCase();
    final sourceName =
        (transfer['sourceBranchName'] ?? transfer['sourceBranchId'] ?? 'Source')
            .toString();
    final destName = (transfer['destinationBranchName'] ??
            transfer['destinationBranchId'] ??
            'Destination')
        .toString();
    final notes = (transfer['notes'] ?? '').toString().trim();
    final createdAt = SafeFirestoreValue.timestamp(transfer['createdAt']);
    final dispatchedAt = SafeFirestoreValue.timestamp(transfer['dispatchedAt']);
    final receivedAt = SafeFirestoreValue.timestamp(transfer['receivedAt']);
    final fmt = DateFormat('dd MMM yyyy, HH:mm');

    final rawItems = transfer['items'] is Iterable
        ? List<Map<String, dynamic>>.from(
            (transfer['items'] as Iterable)
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e)),
          )
        : <Map<String, dynamic>>[];

    final totalCost = (transfer['totalCost'] as num?)?.toDouble() ?? 0.0;

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        footer: (ctx) => pw.Container(
          padding: const pw.EdgeInsets.only(top: 10),
          decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: _borderColor)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Transfer Packing Slip • $transferNumber',
                style: const pw.TextStyle(fontSize: 9, color: _textMuted),
              ),
              pw.Text(
                'Page ${ctx.pageNumber} of ${ctx.pagesCount}',
                style: const pw.TextStyle(fontSize: 9, color: _textMuted),
              ),
            ],
          ),
        ),
        build: (_) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'PACKING SLIP / DELIVERY NOTE',
                    style: pw.TextStyle(
                      fontSize: 18,
                      fontWeight: pw.FontWeight.bold,
                      color: _primaryColor,
                    ),
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    transferNumber,
                    style: pw.TextStyle(
                      fontSize: 13,
                      fontWeight: pw.FontWeight.bold,
                      color: _accentColor,
                    ),
                  ),
                ],
              ),
              pw.Container(
                padding:
                    const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: pw.BoxDecoration(
                  color: _bgLight,
                  border: pw.Border.all(color: _borderColor),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Text(
                  status,
                  style: pw.TextStyle(
                    fontSize: 10,
                    fontWeight: pw.FontWeight.bold,
                    color: _primaryColor,
                  ),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 18),
          pw.Container(
            padding: const pw.EdgeInsets.all(14),
            decoration: pw.BoxDecoration(
              color: _bgLight,
              border: pw.Border.all(color: _borderColor),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('FROM (SOURCE)',
                          style: pw.TextStyle(
                              fontSize: 8,
                              fontWeight: pw.FontWeight.bold,
                              color: _textMuted)),
                      pw.SizedBox(height: 3),
                      pw.Text(sourceName,
                          style: pw.TextStyle(
                              fontSize: 11, fontWeight: pw.FontWeight.bold)),
                      if (createdAt != null) ...[
                        pw.SizedBox(height: 6),
                        pw.Text('Created: ${fmt.format(createdAt)}',
                            style: const pw.TextStyle(
                                fontSize: 9, color: _textMuted)),
                      ],
                      if (dispatchedAt != null)
                        pw.Text('Dispatched: ${fmt.format(dispatchedAt)}',
                            style: const pw.TextStyle(
                                fontSize: 9, color: _textMuted)),
                    ],
                  ),
                ),
                pw.SizedBox(width: 20),
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('TO (DESTINATION)',
                          style: pw.TextStyle(
                              fontSize: 8,
                              fontWeight: pw.FontWeight.bold,
                              color: _textMuted)),
                      pw.SizedBox(height: 3),
                      pw.Text(destName,
                          style: pw.TextStyle(
                              fontSize: 11, fontWeight: pw.FontWeight.bold)),
                      if (receivedAt != null) ...[
                        pw.SizedBox(height: 6),
                        pw.Text('Received: ${fmt.format(receivedAt)}',
                            style: const pw.TextStyle(
                                fontSize: 9, color: _textMuted)),
                      ],
                      pw.SizedBox(height: 6),
                      pw.Text(
                        'Total Value: QAR ${totalCost.toStringAsFixed(2)}',
                        style: pw.TextStyle(
                            fontSize: 10, fontWeight: pw.FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 18),
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: _borderColor, width: 0.5),
            headerDecoration: const pw.BoxDecoration(color: _primaryColor),
            headerStyle: pw.TextStyle(
              color: PdfColors.white,
              fontSize: 9,
              fontWeight: pw.FontWeight.bold,
            ),
            cellStyle: const pw.TextStyle(fontSize: 9),
            cellPadding: const pw.EdgeInsets.all(7),
            headers: const [
              '#',
              'Type',
              'Item',
              'Dispatched',
              'Received',
              'Notes / Batch',
            ],
            data: [
              for (int i = 0; i < rawItems.length; i++)
                _rowForItem(i, rawItems[i]),
            ],
          ),
          if (notes.isNotEmpty) ...[
            pw.SizedBox(height: 16),
            pw.Text('Notes',
                style: pw.TextStyle(
                    fontSize: 10,
                    fontWeight: pw.FontWeight.bold,
                    color: _primaryColor)),
            pw.SizedBox(height: 4),
            pw.Text(notes,
                style: const pw.TextStyle(fontSize: 9, color: _textMuted)),
          ],
          pw.SizedBox(height: 36),
          pw.Row(
            children: [
              _signatureBlock('Dispatched By (Name & Sign)'),
              pw.SizedBox(width: 24),
              _signatureBlock('Driver / Courier'),
              pw.SizedBox(width: 24),
              _signatureBlock('Received By (Name & Sign)'),
            ],
          ),
        ],
      ),
    );

    return pdf.save();
  }

  static List<String> _rowForItem(int index, Map<String, dynamic> item) {
    final type = (item['itemType'] ?? 'ingredient').toString();
    final name = type == 'dish'
        ? (item['itemName'] ?? item['menuItemName'] ?? 'Dish').toString()
        : (item['ingredientName'] ?? item['name'] ?? 'Ingredient').toString();
    final unit = (item['unit'] ?? '').toString();
    final qty = (item['quantity'] as num?)?.toDouble() ?? 0.0;
    final rec = item['receivedQuantity'] != null
        ? (item['receivedQuantity'] as num).toDouble()
        : null;
    final reason = (item['discrepancyReason'] ?? '').toString().trim();
    final bulkId = (item['bulkOrderId'] ?? '').toString().trim();
    final details = <String>[
      if (bulkId.isNotEmpty) 'Bulk: $bulkId',
      if (reason.isNotEmpty) 'Var: $reason',
    ].join(' | ');
    return [
      '${index + 1}',
      type == 'dish' ? 'Dish' : 'Ingredient',
      name,
      '${_fmtQty(qty)} $unit'.trim(),
      rec == null ? '____' : '${_fmtQty(rec)} $unit'.trim(),
      details.isEmpty ? '-' : details,
    ];
  }

  static String _fmtQty(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  static pw.Widget _signatureBlock(String label) {
    return pw.Expanded(
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(height: 22),
          pw.Container(height: 0.75, color: _primaryColor),
          pw.SizedBox(height: 4),
          pw.Text(label,
              style: const pw.TextStyle(fontSize: 8, color: _textMuted)),
        ],
      ),
    );
  }

  static Future<void> printOrDownload(Map<String, dynamic> transfer) async {
    final bytes = await generateBytes(transfer);
    final transferNumber = (transfer['transferNumber'] ?? transfer['id'] ?? 'transfer')
        .toString()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    try {
      await Printing.layoutPdf(
        name: 'PackingSlip_$transferNumber.pdf',
        onLayout: (_) async => bytes,
      );
    } catch (_) {
      await FileSaver.instance.saveFile(
        name: 'PackingSlip_$transferNumber',
        bytes: bytes,
        fileExtension: 'pdf',
        mimeType: MimeType.pdf,
      );
    }
  }
}
