import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../constants.dart';
import '../../services/print/printer_config_service.dart';
import 'pos_register_service.dart';

/// Enterprise Z-Report Service for Shift Closing & End of Day Auditing
class ZReportService {
  static pw.Font? _cachedArabicFont;
  static pw.Font? _cachedRegularFont;

  static Future<void> _loadFonts() async {
    if (_cachedRegularFont == null) {
      try {
        _cachedRegularFont = pw.Font.helveticaBold();
      } catch (_) {}
    }
    if (_cachedArabicFont == null) {
      try {
        final fontData =
            await rootBundle.load("assets/fonts/NotoSansArabic-Regular.ttf");
        _cachedArabicFont = pw.Font.ttf(fontData);
      } catch (_) {}
    }
  }

  /// Print or preview the Z-Report for a closed or closing register session
  static Future<void> printZReport({
    required BuildContext context,
    required PosRegisterSession session,
    required RegisterSessionMetrics? metrics,
    required double closingBalance,
    required double expectedCashBalance,
    required double variance,
    required String closedBy,
    String? notes,
  }) async {
    await _loadFonts();

    final config = PrinterConfigService.instance;
    final is58 = config.paperSize == ThermalPaperSize.roll58;
    final rollWidth = (is58 ? 48.0 : 72.0) * PdfPageFormat.mm;
    final rollHeight = (is58 ? 200.0 : 260.0) * PdfPageFormat.mm;
    final pageFormat = PdfPageFormat(rollWidth, rollHeight);

    final jobName = 'ZReport_${session.id.substring(0, session.id.length > 8 ? 8 : session.id.length)}.pdf';

    Future<Uint8List> layoutBuilder(PdfPageFormat format) async {
      final pdf = pw.Document();
      final arabicFont = _cachedArabicFont;
      final regularFont = _cachedRegularFont;

      pw.TextStyle fontStyle({
        double size = 9,
        bool bold = true,
        PdfColor color = PdfColors.black,
      }) {
        return pw.TextStyle(
          font: regularFont,
          fontFallback: [if (arabicFont != null) arabicFont],
          fontSize: size,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          color: color,
        );
      }

      final fontTitle = fontStyle(size: 13, bold: true);
      final fontSubtitle = fontStyle(size: 9.5, bold: true);
      final fontBody = fontStyle(size: 8.5, bold: false);
      final fontBold = fontStyle(size: 8.5, bold: true);
      final fontSmall = fontStyle(size: 7.5, bold: false);

      final currency = AppConstants.currencySymbol;
      String money(double amount) => '$currency${amount.toStringAsFixed(2)}';

      pw.Widget row(String label, String value, {bool bold = false, PdfColor? color}) {
        return pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(label, style: bold ? fontBold : fontBody),
              pw.Text(
                value,
                style: (bold ? fontBold : fontBody).copyWith(color: color ?? PdfColors.black),
              ),
            ],
          ),
        );
      }

      pw.Widget divider() => pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 3),
            child: pw.Divider(thickness: 0.8, color: PdfColors.black),
          );

      final now = DateTime.now();
      final openedAt = session.openedAt;
      final duration = now.difference(openedAt);
      final hours = duration.inHours;
      final minutes = duration.inMinutes % 60;

      final totalOrders = metrics?.totalOrders ?? 0;
      final totalCancelled = metrics?.totalCancelled ?? 0;
      final cashSales = metrics?.totalCashSales ?? 0.0;
      final cardSales = metrics?.totalCardSales ?? 0.0;
      final onlineSales = metrics?.totalOnlineSales ?? 0.0;
      final totalGross = metrics?.totalSales ?? 0.0;

      pdf.addPage(
        pw.Page(
          pageFormat: pageFormat,
          margin: const pw.EdgeInsets.all(5),
          build: (pw.Context ctx) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                // Header
                pw.Text('=== Z-REPORT / تقرير الإغلاق ===', style: fontSubtitle),
                pw.SizedBox(height: 2),
                pw.Text('REGISTER SHIFT SUMMARY', style: fontTitle),
                pw.SizedBox(height: 2),
                pw.Text('Session: ${session.id}', style: fontSmall),
                pw.Text('Date: ${DateFormat('yyyy-MM-dd').format(session.openedAt)}', style: fontSmall),
                divider(),

                // Shift Details
                row('Opened By:', session.openedBy),
                row('Opened At:', DateFormat('dd/MM/yyyy HH:mm').format(openedAt)),
                row('Closed By:', closedBy),
                row('Closed At:', DateFormat('dd/MM/yyyy HH:mm').format(now)),
                row('Duration:', '${hours}h ${minutes}m'),
                divider(),

                // Sales Breakdown by Tender
                pw.Align(
                  alignment: pw.Alignment.centerLeft,
                  child: pw.Text('SALES REVENUE BY PAYMENT METHOD', style: fontBold),
                ),
                pw.SizedBox(height: 2),
                row('Cash Sales:', money(cashSales)),
                row('Card Sales:', money(cardSales)),
                row('Online / Delivery:', money(onlineSales)),
                divider(),
                row('TOTAL GROSS SALES:', money(totalGross), bold: true),
                row('Total Completed Orders:', '$totalOrders'),
                if (totalCancelled > 0)
                  row('Cancelled / Voided Orders:', '$totalCancelled', bold: true),
                divider(),

                // Cash Till Balancing
                pw.Align(
                  alignment: pw.Alignment.centerLeft,
                  child: pw.Text('CASH TILL RECONCILIATION', style: fontBold),
                ),
                pw.SizedBox(height: 2),
                row('Opening Cash Float:', money(session.openingBalance)),
                row('+ Cash Inflow from Sales:', money(cashSales)),
                divider(),
                row('Expected Cash in Till:', money(expectedCashBalance), bold: true),
                row('Counted Physical Cash:', money(closingBalance), bold: true),
                divider(),

                // Variance / Shortage / Surplus
                row(
                  variance >= 0 ? 'Cash Surplus (Over):' : 'Cash Shortage (Short):',
                  money(variance.abs()),
                  bold: true,
                  color: variance.abs() > 0.05
                      ? (variance < 0 ? PdfColors.red900 : PdfColors.green900)
                      : PdfColors.black,
                ),

                if (notes != null && notes.trim().isNotEmpty) ...[
                  divider(),
                  pw.Align(
                    alignment: pw.Alignment.centerLeft,
                    child: pw.Text('Cashier Notes: ${notes.trim()}', style: fontSmall),
                  ),
                ],

                divider(),
                pw.SizedBox(height: 14),

                // Signature lines
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Column(
                      children: [
                        pw.Container(width: 75, height: 1, color: PdfColors.black),
                        pw.SizedBox(height: 2),
                        pw.Text('Cashier Sign', style: fontSmall),
                      ],
                    ),
                    pw.Column(
                      children: [
                        pw.Container(width: 75, height: 1, color: PdfColors.black),
                        pw.SizedBox(height: 2),
                        pw.Text('Manager Sign', style: fontSmall),
                      ],
                    ),
                  ],
                ),
                pw.SizedBox(height: 8),
                pw.Text('*** END OF SHIFT REPORT ***', style: fontSmall),
              ],
            );
          },
        ),
      );

      return pdf.save();
    }

    final targetPrinter = await config.resolvePrinter(PrinterSlot.receipt);
    if (config.silentPrintReceipt && targetPrinter != null) {
      await Printing.directPrintPdf(
        printer: targetPrinter,
        onLayout: layoutBuilder,
        name: jobName,
      );
    } else {
      await Printing.layoutPdf(
        name: jobName,
        onLayout: layoutBuilder,
        format: pageFormat,
      );
    }
  }
}
