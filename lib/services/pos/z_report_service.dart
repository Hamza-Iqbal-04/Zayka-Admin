import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../constants.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/TimeUtils.dart';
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

  static Future<Uint8List> buildZReportPdfBytes({
    required PosRegisterSession session,
    required RegisterSessionMetrics? metrics,
    required double closingBalance,
    required double expectedCashBalance,
    required double variance,
    required String closedBy,
    double cashDrops = 0.0,
    double paidOuts = 0.0,
    double paidIns = 0.0,
    String? managerPinApprovedBy,
    int voidedItemsCount = 0,
    double voidedItemsTotal = 0.0,
    String? notes,
    PdfPageFormat? format,
  }) async {
    await _loadFonts();
    final config = PrinterConfigService.instance;
    final is58 = config.paperSize == ThermalPaperSize.roll58;
    final rollWidth = (is58 ? 48.0 : 72.0) * PdfPageFormat.mm;
    final pageFormat = format ?? PdfPageFormat(rollWidth, double.infinity);

    Uint8List? logoBytes;
    try {
      final logoData = await rootBundle.load('assets/chowking.webp');
      logoBytes = logoData.buffer.asUint8List();
    } catch (_) {}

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
    final dp = CurrencyFormatter.decimalPlaces;
    String money(double amount) => '$currency${amount.toStringAsFixed(dp)}';

    pw.Widget row(String label, String value, {bool bold = false, PdfColor? color}) {
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              flex: 6,
              child: pw.Text(label, style: bold ? fontBold : fontBody),
            ),
            pw.SizedBox(width: 4),
            pw.Flexible(
              flex: 5,
              child: pw.Text(
                value,
                textAlign: pw.TextAlign.right,
                style: (bold ? fontBold : fontBody).copyWith(color: color ?? PdfColors.black),
              ),
            ),
          ],
        ),
      );
    }

    pw.Widget divider() => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 3),
          child: pw.Divider(thickness: 0.8, color: PdfColors.black),
        );

    final reportTime = session.closedAt ?? TimeUtils.nowQatar();
    final openedAt = session.openedAt;
    final duration = reportTime.difference(openedAt);
    final hours = duration.inHours.clamp(0, 9999);
    final minutes = duration.inMinutes.abs() % 60;

    final totalOrders = metrics?.totalOrders ?? 0;
    final totalCancelled = metrics?.totalCancelled ?? 0;
    final cashSales = metrics?.totalCashSales ?? 0.0;
    final cardSales = metrics?.totalCardSales ?? 0.0;
    final onlineSales = metrics?.totalOnlineSales ?? 0.0;
    final totalRefunds = metrics?.totalRefunds ?? 0.0;
    final effectiveDrops = cashDrops > 0.01 ? cashDrops : (metrics?.totalCashDrops ?? session.totalCashDrops);
    final effectivePaidOuts = paidOuts > 0.01 ? paidOuts : (metrics?.totalPaidOuts ?? session.totalPaidOuts);
    final effectivePaidIns = paidIns > 0.01 ? paidIns : (metrics?.totalPaidIns ?? session.totalPaidIns);
    final effectiveManagerOverride = managerPinApprovedBy ?? session.overriddenBy;
    final totalGross = metrics?.totalSales ?? 0.0;
    final walletSales = metrics?.totalWalletSales ??
        (totalGross - (cashSales + cardSales + onlineSales)).clamp(0.0, double.infinity);

    final content = <pw.Widget>[
            if (logoBytes != null)
              pw.Center(
                child: pw.Container(
                  height: 38,
                  width: 38,
                  margin: const pw.EdgeInsets.only(bottom: 4),
                  child: pw.Image(pw.MemoryImage(logoBytes), fit: pw.BoxFit.contain),
                ),
              ),
            pw.Center(child: pw.Text('=== CHOWKING Z-REPORT / تقرير الإغلاق ===', style: fontSubtitle)),
            pw.SizedBox(height: 2),
            pw.Center(child: pw.Text('REGISTER SHIFT SUMMARY', style: fontTitle)),
            pw.SizedBox(height: 2),
            pw.Center(child: pw.Text('Session: ${session.id}', style: fontSmall)),
            pw.Center(child: pw.Text('Date: ${DateFormat('yyyy-MM-dd').format(session.openedAt)}', style: fontSmall)),
            divider(),
            row('Opened By:', session.openedBy),
            row('Opened At:', DateFormat('dd/MM/yyyy HH:mm').format(openedAt)),
            row('Closed By:', closedBy),
            row('Closed At:', DateFormat('dd/MM/yyyy HH:mm').format(reportTime)),
            row('Duration:', '${hours}h ${minutes}m'),
            divider(),
            pw.Align(
              alignment: pw.Alignment.centerLeft,
              child: pw.Text('SALES REVENUE BY PAYMENT METHOD', style: fontBold),
            ),
            pw.SizedBox(height: 2),
            row('Cash Sales:', money(cashSales)),
            row('Card Sales:', money(cardSales)),
            row('Online / Delivery:', money(onlineSales)),
            if (walletSales > 0.01)
              row('Wallet Sales / Points Redeemed:', money(walletSales)),
            if (totalRefunds > 0.01)
              row('Total Refunds Paid:', money(totalRefunds), color: PdfColors.red900),
            divider(),
            row('TOTAL GROSS SALES:', money(totalGross), bold: true),
            row('Total Completed Orders:', '$totalOrders'),
            if (totalCancelled > 0)
              row('Cancelled / Voided Orders:', '$totalCancelled', bold: true),
            divider(),
            pw.Align(
              alignment: pw.Alignment.centerLeft,
              child: pw.Text('CASH TILL RECONCILIATION', style: fontBold),
            ),
            pw.SizedBox(height: 2),
            row('Opening Cash Float:', money(session.openingBalance)),
            row('+ Cash Inflow from Sales:', money(cashSales)),
            if (effectivePaidIns > 0.01)
              row('+ Cash Injections (Paid In):', money(effectivePaidIns)),
            if (effectiveDrops > 0.01)
              row('- Safe Drops (Cash Drops):', money(effectiveDrops), color: PdfColors.red900),
            if (effectivePaidOuts > 0.01)
              row('- Petty Cash (Paid Outs):', money(effectivePaidOuts), color: PdfColors.red900),
            if (totalRefunds > 0.01)
              row('- Cash Outflow (Refunds):', money(totalRefunds), color: PdfColors.red900),
            divider(),
            row('Expected Cash in Till:', money(expectedCashBalance), bold: true),
            row('Counted Physical Cash:', money(closingBalance), bold: true),
            divider(),
            row(
              variance >= 0 ? 'Cash Surplus (Over):' : 'Cash Shortage (Short):',
              money(variance.abs()),
              bold: true,
              color: variance.abs() > 0.05
                  ? (variance < 0 ? PdfColors.red900 : PdfColors.green900)
                  : PdfColors.black,
            ),
            if (effectiveManagerOverride != null && effectiveManagerOverride.trim().isNotEmpty)
              row('Manager PIN Override:', effectiveManagerOverride, bold: true, color: PdfColors.red900),
            if (voidedItemsCount > 0) ...[
              divider(),
              row('Post-KOT Voids (Item Count):', '$voidedItemsCount items', bold: true, color: PdfColors.red900),
              row('Post-KOT Voided Revenue:', money(voidedItemsTotal), bold: true, color: PdfColors.red900),
            ],
            if (notes != null && notes.trim().isNotEmpty) ...[
              divider(),
              pw.Align(
                alignment: pw.Alignment.centerLeft,
                child: pw.Text('Cashier Notes: ${notes.trim()}', style: fontSmall),
              ),
            ],
            divider(),
            pw.SizedBox(height: 14),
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
            pw.Center(child: pw.Text('*** END OF SHIFT REPORT ***', style: fontSmall)),
            pw.SizedBox(height: 4),
            pw.Center(
              child: pw.Text(
                'Powered by QORE ERP',
                style: fontSmall.copyWith(color: PdfColors.grey700),
              ),
            ),
    ];

    if (pageFormat.height.isInfinite) {
      pdf.addPage(
        pw.Page(
          pageFormat: pageFormat,
          margin: const pw.EdgeInsets.all(5),
          build: (pw.Context ctx) => pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            mainAxisSize: pw.MainAxisSize.min,
            children: content,
          ),
        ),
      );
    } else {
      pdf.addPage(
        pw.MultiPage(
          pageFormat: pageFormat,
          margin: const pw.EdgeInsets.all(5),
          build: (pw.Context ctx) => content,
        ),
      );
    }

    return pdf.save();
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
    double cashDrops = 0.0,
    double paidOuts = 0.0,
    double paidIns = 0.0,
    String? managerPinApprovedBy,
    int voidedItemsCount = 0,
    double voidedItemsTotal = 0.0,
    String? notes,
  }) async {
    final config = PrinterConfigService.instance;
    final is58 = config.paperSize == ThermalPaperSize.roll58;
    final rollWidth = (is58 ? 48.0 : 72.0) * PdfPageFormat.mm;
    final pageFormat = PdfPageFormat(rollWidth, double.infinity);

    final jobName = 'ZReport_${session.id.substring(0, session.id.length > 8 ? 8 : session.id.length)}.pdf';

    Future<Uint8List> layoutBuilder(PdfPageFormat format) => buildZReportPdfBytes(
          session: session,
          metrics: metrics,
          closingBalance: closingBalance,
          expectedCashBalance: expectedCashBalance,
          variance: variance,
          closedBy: closedBy,
          cashDrops: cashDrops,
          paidOuts: paidOuts,
          paidIns: paidIns,
          managerPinApprovedBy: managerPinApprovedBy,
          voidedItemsCount: voidedItemsCount,
          voidedItemsTotal: voidedItemsTotal,
          notes: notes,
          format: format,
        );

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
