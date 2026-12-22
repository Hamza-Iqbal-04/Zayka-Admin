import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../constants.dart';
import '../../Models/pos/cash_denomination_breakdown.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/PrintingService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/print/printer_config_service.dart';
import 'pos_register_service.dart';

/// Enterprise Z-Report / X-Report & Cashier's Breakdown Service
/// Produces industry-standard 58mm / 80mm thermal PDF slips with full
/// sales waterfall, tender reconciliation, aggregator isolation,
/// QAR note/coin denomination breakdown, and physical signature lines.
class ZReportService {
  static pw.Font? _cachedArabicFont;
  static pw.Font? _cachedRegularFont;
  static pw.Font? _cachedBoldFont;

  static Future<void> _loadFonts() async {
    if (_cachedRegularFont == null) {
      try {
        _cachedRegularFont = pw.Font.helvetica();
      } catch (_) {}
    }
    if (_cachedBoldFont == null) {
      try {
        _cachedBoldFont = pw.Font.helveticaBold();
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
    bool isXReport = false,
    String? zReportNumber,
    String? openingPackNo,
    String? closingPackNo,
    CashDenominationBreakdown? openingDenominations,
    CashDenominationBreakdown? closingDenominations,
    double cashDrops = 0.0,
    double paidOuts = 0.0,
    double paidIns = 0.0,
    String? managerPinApprovedBy,
    int voidedItemsCount = 0,
    double voidedItemsTotal = 0.0,
    String? notes,
    List<PosCashMovement>? cashMovements,
    PdfPageFormat? format,
  }) async {
    await _loadFonts();
    final config = PrinterConfigService.instance;
    final pageFormat = format ?? config.pdfPageFormat;

    Uint8List? logoBytes;
    try {
      final logoData = await rootBundle.load('assets/chowking.webp');
      logoBytes = logoData.buffer.asUint8List();
    } catch (_) {}

    final pdf = pw.Document();
    final arabicFont = _cachedArabicFont;
    final regularFont = _cachedRegularFont ?? pw.Font.helvetica();
    final boldFont = _cachedBoldFont ?? pw.Font.helveticaBold();

    pw.TextStyle fontStyle({
      double size = 8.5,
      bool bold = false,
      PdfColor color = PdfColors.black,
    }) {
      return pw.TextStyle(
        font: bold ? boldFont : regularFont,
        fontFallback: [if (arabicFont != null) arabicFont],
        fontSize: size,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        color: color,
      );
    }

    final fontTitle = fontStyle(size: 10.0, bold: true);
    final fontSubtitle = fontStyle(size: 7.8, bold: true);
    final fontBody = fontStyle(size: 7.0, bold: false);
    final fontBold = fontStyle(size: 7.0, bold: true);
    final fontSmall = fontStyle(size: 6.4, bold: false);
    final fontSmallBold = fontStyle(size: 6.4, bold: true);
    final currency = AppConstants.currencySymbol.trim();
    final dp = CurrencyFormatter.decimalPlaces;
    String money(double amount) => '$currency ${amount.toStringAsFixed(dp)}';

    pw.Widget row(
      String label,
      String value, {
      bool bold = false,
      PdfColor? color,
    }) {
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 0.45),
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
                style: (bold ? fontBold : fontBody)
                    .copyWith(color: color ?? PdfColors.black),
              ),
            ),
          ],
        ),
      );
    }

    pw.Widget sectionHeader(String title) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 0.8, bottom: 0.8),
          child: pw.Text(title, style: fontBold),
        );

    pw.Widget divider({bool dashed = false}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: dashed
              ? pw.Divider(
                  thickness: 0.5,
                  height: 0.5,
                  color: PdfColors.grey700,
                  borderStyle: pw.BorderStyle.dashed,
                )
              : pw.Divider(
                  thickness: 0.8,
                  height: 0.8,
                  color: PdfColors.black,
                ),
        );

    pw.Widget buildDenomTable(
      String title,
      CashDenominationBreakdown breakdown,
    ) {
      final entries = breakdown.orderedEntries;
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          sectionHeader(title),
          pw.Row(
            children: [
              pw.Expanded(flex: 3, child: pw.Text('Denom', style: fontSmallBold)),
              pw.Expanded(
                flex: 2,
                child: pw.Text('Qty',
                    textAlign: pw.TextAlign.center, style: fontSmallBold),
              ),
              pw.Expanded(
                flex: 4,
                child: pw.Text('Amount',
                    textAlign: pw.TextAlign.right, style: fontSmallBold),
              ),
            ],
          ),
          divider(dashed: true),
          for (final entry in entries)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 0.4),
              child: pw.Row(
                children: [
                  pw.Expanded(
                    flex: 3,
                    child: pw.Text(
                      CashDenominationBreakdown.labelFor(entry.key),
                      style: fontSmall,
                    ),
                  ),
                  pw.Expanded(
                    flex: 2,
                    child: pw.Text(
                      entry.value > 0 ? '${entry.value}' : '-',
                      textAlign: pw.TextAlign.center,
                      style: entry.value > 0 ? fontSmallBold : fontSmall,
                    ),
                  ),
                  pw.Expanded(
                    flex: 4,
                    child: pw.Text(
                      entry.value > 0
                          ? breakdown.lineTotal(entry.key).toStringAsFixed(dp)
                          : '-',
                      textAlign: pw.TextAlign.right,
                      style: entry.value > 0 ? fontSmallBold : fontSmall,
                    ),
                  ),
                ],
              ),
            ),
          divider(dashed: true),
          row(
            'Total (${breakdown.totalPieces} pcs):',
            money(breakdown.grandTotal),
            bold: true,
          ),
        ],
      );
    }

    // Combined side-by-side Opening vs. Closing breakdown cuts vertical height
    // roughly in half so the full Z-Report + signatures fit comfortably below
    // Windows/thermal drivers' 297mm single-page height limit.
    pw.Widget buildCombinedDenomTable(
      CashDenominationBreakdown openBreakdown,
      CashDenominationBreakdown closeBreakdown,
    ) {
      final keys = closeBreakdown.orderedEntries.map((e) => e.key).toList();
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          sectionHeader("CASHIER'S BREAKDOWN (OPEN / CLOSE)"),
          pw.Row(
            children: [
              pw.Expanded(flex: 3, child: pw.Text('Denom', style: fontSmallBold)),
              pw.Expanded(
                flex: 2,
                child: pw.Text('Open',
                    textAlign: pw.TextAlign.center, style: fontSmallBold),
              ),
              pw.Expanded(
                flex: 2,
                child: pw.Text('Close',
                    textAlign: pw.TextAlign.center, style: fontSmallBold),
              ),
              pw.Expanded(
                flex: 4,
                child: pw.Text('Close Amt',
                    textAlign: pw.TextAlign.right, style: fontSmallBold),
              ),
            ],
          ),
          divider(dashed: true),
          for (final key in keys) ...[
            (() {
              final openQty = openBreakdown.countFor(key);
              final closeQty = closeBreakdown.countFor(key);
              return pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 0.4),
                child: pw.Row(
                  children: [
                    pw.Expanded(
                      flex: 3,
                      child: pw.Text(
                        CashDenominationBreakdown.labelFor(key),
                        style: fontSmall,
                      ),
                    ),
                    pw.Expanded(
                      flex: 2,
                      child: pw.Text(
                        openQty > 0 ? '$openQty' : '-',
                        textAlign: pw.TextAlign.center,
                        style: openQty > 0 ? fontSmallBold : fontSmall,
                      ),
                    ),
                    pw.Expanded(
                      flex: 2,
                      child: pw.Text(
                        closeQty > 0 ? '$closeQty' : '-',
                        textAlign: pw.TextAlign.center,
                        style: closeQty > 0 ? fontSmallBold : fontSmall,
                      ),
                    ),
                    pw.Expanded(
                      flex: 4,
                      child: pw.Text(
                        closeQty > 0
                            ? closeBreakdown.lineTotal(key).toStringAsFixed(dp)
                            : '-',
                        textAlign: pw.TextAlign.right,
                        style: closeQty > 0 ? fontSmallBold : fontSmall,
                      ),
                    ),
                  ],
                ),
              );
            })(),
          ],
          divider(dashed: true),
          row(
            'Open Float (${openBreakdown.totalPieces} pcs):',
            money(openBreakdown.grandTotal),
          ),
          row(
            'Close Count (${closeBreakdown.totalPieces} pcs):',
            money(closeBreakdown.grandTotal),
            bold: true,
          ),
        ],
      );
    }

    String prettyLabel(String key) {
      switch (key.toLowerCase()) {
        case 'dine_in':
          return 'Dine-In';
        case 'takeaway':
          return 'Takeaway';
        case 'delivery':
          return 'Delivery (In-House)';
        case 'kiosk':
          return 'Kiosk';
        case 'web':
          return 'Web / QR';
        case 'whatsapp':
          return 'WhatsApp';
        case 'talabat':
          return 'Talabat';
        case 'snoonu':
          return 'Snoonu';
        case 'keeta':
          return 'Keeta';
        case 'rafeeq':
          return 'Rafeeq';
        default:
          return key.isEmpty
              ? 'Other'
              : '${key[0].toUpperCase()}${key.substring(1)}';
      }
    }

    final m = metrics ?? session.toMetrics();
    final reportTime = isXReport
        ? TimeUtils.nowQatar()
        : (session.closedAt ?? TimeUtils.nowQatar());
    final openedAt = session.openedAt;
    final duration = reportTime.difference(openedAt);
    final hours = duration.inHours.clamp(0, 9999);
    final minutes = duration.inMinutes.abs() % 60;

    final effectiveZNo = zReportNumber ?? session.zReportNumber ?? session.id;
    final effectiveOpenPack = openingPackNo ?? session.openingPackNo ?? '';
    final effectiveClosePack = closingPackNo ?? session.closingPackNo ?? '';
    final effectiveOpenDenoms =
        openingDenominations ?? session.openingDenominations;
    final effectiveCloseDenoms =
        closingDenominations ?? session.closingDenominations;
    final effectiveDrops =
        cashDrops > 0.009 ? cashDrops : (m.totalCashDrops > 0 ? m.totalCashDrops : session.totalCashDrops);
    final effectivePaidOuts =
        paidOuts > 0.009 ? paidOuts : (m.totalPaidOuts > 0 ? m.totalPaidOuts : session.totalPaidOuts);
    final effectivePaidIns =
        paidIns > 0.009 ? paidIns : (m.totalPaidIns > 0 ? m.totalPaidIns : session.totalPaidIns);
    final effectiveCashRefunds = m.effectiveCashRefunds;
    final effectiveNonCashRefunds = m.totalNonCashRefunds;
    final effectiveMod =
        managerPinApprovedBy ?? session.modApprovedBy ?? session.overriddenBy;
    final effectiveMovements = cashMovements ?? m.cashMovements;

    final totalCollectedPos = m.totalSales;
    final grossItems = m.grossSales > 0 ? m.grossSales : totalCollectedPos;
    final netSales = m.netSales;

    final content = <pw.Widget>[
      if (logoBytes != null)
        pw.Center(
          child: pw.Container(
            height: 26,
            width: 26,
            margin: const pw.EdgeInsets.only(bottom: 2),
            child: pw.Image(pw.MemoryImage(logoBytes), fit: pw.BoxFit.contain),
          ),
        ),
      pw.Center(
        child: pw.Text(
          'Ahmed Hassan Bilal Trading & Cont. Co. WLL',
          textAlign: pw.TextAlign.center,
          style: fontSmall,
        ),
      ),
      pw.Center(
        child: pw.Text(
          isXReport
              ? 'X-REPORT (MID-SHIFT SNAPSHOT)'
              : "Z-REPORT & CASHIER'S BREAKDOWN",
          textAlign: pw.TextAlign.center,
          style: fontTitle,
        ),
      ),
      pw.Center(
        child: pw.Text(
          isXReport ? 'تقرير الجرد المرحلي' : 'تقرير الإغلاق وتفصيل الصندوق',
          style: fontSmall,
        ),
      ),
      pw.SizedBox(height: 1),
      pw.Center(
        child: pw.Text(
          isXReport
              ? 'Shift: ${session.id}  •  ${DateFormat('yyyy-MM-dd').format(openedAt)}'
              : 'Z-No: $effectiveZNo  •  ${DateFormat('yyyy-MM-dd').format(openedAt)}',
          style: fontSubtitle,
          textAlign: pw.TextAlign.center,
        ),
      ),
      if (isXReport)
        pw.Center(
          child: pw.Text(
            '*** DOES NOT CLOSE REGISTER ***',
            style: fontSmallBold.copyWith(color: PdfColors.red900),
          ),
        ),
      divider(),
      row('Opened By:', session.openedBy),
      row('Opened At:', DateFormat('dd/MM/yyyy HH:mm').format(openedAt)),
      if (effectiveOpenPack.isNotEmpty)
        row('Open Pack No:', effectiveOpenPack),
      if (!isXReport) ...[
        row('Closed By:', closedBy),
        row('Closed At:', DateFormat('dd/MM/yyyy HH:mm').format(reportTime)),
        if (effectiveClosePack.isNotEmpty)
          row('Close Pack No:', effectiveClosePack),
      ] else
        row('As Of:', DateFormat('dd/MM/yyyy HH:mm').format(reportTime)),
      row('Duration:', '${hours}h ${minutes}m'),
      if (effectiveMod != null && effectiveMod.trim().isNotEmpty)
        row('MOD Approved:', effectiveMod.trim(), bold: true),
      divider(),

      // 1. Industry-standard sales waterfall
      sectionHeader('SALES SUMMARY (POS)'),
      row('Gross Sales (Items):', money(grossItems)),
      if (m.totalDiscounts > 0.009)
        row('- Discounts / Comps:', money(m.totalDiscounts),
            color: PdfColors.red900),
      row('= Net Sales:', money(netSales), bold: true),
      if (m.totalTax > 0.009) row('+ Tax / VAT:', money(m.totalTax)),
      if (m.totalServiceCharge > 0.009)
        row('+ Service Charge:', money(m.totalServiceCharge)),
      if (m.totalDeliveryFees > 0.009)
        row('+ Delivery Fees:', money(m.totalDeliveryFees)),
      divider(dashed: true),
      row('TOTAL COLLECTED (POS):', money(totalCollectedPos), bold: true),
      if (m.totalTips > 0.009) row('Tips (Separate):', money(m.totalTips)),
      row('Completed Orders:', '${m.totalOrders}'),
      if (m.totalOrders > 0)
        row('Average Ticket:', money(m.averageTicket)),
      if (m.totalCancelled > 0)
        row('Cancelled / Voided:', '${m.totalCancelled}', bold: true),
      if (m.totalRefundedOrders > 0)
        row('Refunded Orders:', '${m.totalRefundedOrders}', bold: true),
      divider(),

      // 2. Tender breakdown
      sectionHeader('PAYMENT TENDERS (POS)'),
      row('Cash Sales:', money(m.totalCashSales)),
      row('Card Sales:', money(m.totalCardSales)),
      if (m.totalOnlineSales > 0.009)
        row('Online / Web:', money(m.totalOnlineSales)),
      if (m.totalWalletSales > 0.009)
        row('Wallet / Points:', money(m.totalWalletSales)),
      if (effectiveCashRefunds > 0.009)
        row('Cash Refunds:', '-${money(effectiveCashRefunds)}',
            color: PdfColors.red900),
      if (effectiveNonCashRefunds > 0.009)
        row('Non-Cash Refunds:', '-${money(effectiveNonCashRefunds)}',
            color: PdfColors.red900),

      // 3. Channel breakdown (POS channels)
      if (m.channelBreakdown.isNotEmpty) ...[
        divider(),
        sectionHeader('SALES BY CHANNEL'),
        for (final entry in m.channelBreakdown.entries)
          if (entry.value > 0.009)
            row(prettyLabel(entry.key), money(entry.value)),
      ],

      // 4. Separate Aggregators section (excluded from Expected Cash)
      if (m.aggregatorSales.isNotEmpty) ...[
        divider(),
        sectionHeader('AGGREGATORS (NOT IN TILL)'),
        for (final entry in m.aggregatorSales.entries)
          if (entry.value > 0.009)
            row(prettyLabel(entry.key), money(entry.value)),
        divider(dashed: true),
        row('Aggregator Total:', money(m.totalAggregatorSales), bold: true),
      ],

      // 5. Cash drawer reconciliation
      divider(),
      sectionHeader('CASH TILL RECONCILIATION'),
      row('Opening Float:', money(session.openingBalance)),
      row('+ Cash Sales:', money(m.totalCashSales)),
      if (effectivePaidIns > 0.009)
        row('+ Paid Ins:', money(effectivePaidIns)),
      if (effectiveDrops > 0.009)
        row('- Cash Drops (Safe):', money(effectiveDrops),
            color: PdfColors.red900),
      if (effectivePaidOuts > 0.009)
        row('- Paid Outs (Petty):', money(effectivePaidOuts),
            color: PdfColors.red900),
      if (effectiveCashRefunds > 0.009)
        row('- Cash Refunds:', money(effectiveCashRefunds),
            color: PdfColors.red900),
      divider(dashed: true),
      row('Expected Cash in Till:', money(expectedCashBalance), bold: true),
      if (!isXReport) ...[
        row('Counted Physical Cash:', money(closingBalance), bold: true),
        divider(dashed: true),
        row(
          variance >= 0 ? 'OVER (Surplus):' : 'SHORT (Shortage):',
          money(variance.abs()),
          bold: true,
          color: variance.abs() > 0.05
              ? (variance < 0 ? PdfColors.red900 : PdfColors.green900)
              : PdfColors.black,
        ),
        if (expectedCashBalance > 0 && variance.abs() > 0.05)
          row(
            'Variance %:',
            '${((variance / expectedCashBalance) * 100).toStringAsFixed(1)}%',
            color: variance < 0 ? PdfColors.red900 : PdfColors.green900,
          ),
      ],

      // 6. Mid-shift cash movements log
      if (effectiveMovements.isNotEmpty) ...[
        divider(),
        sectionHeader('CASH MOVEMENTS LOG'),
        for (final mv in effectiveMovements)
          row(
            '${DateFormat('HH:mm').format(mv.timestamp)} ${mv.type.replaceAll('_', ' ').toUpperCase()} (${mv.reason.isNotEmpty ? mv.reason : mv.category})',
            mv.type == 'paid_in' ? '+${money(mv.amount)}' : '-${money(mv.amount)}',
          ),
      ],

      // 7. Denomination breakdowns (compact side-by-side Open / Close table)
      if (!isXReport &&
          effectiveCloseDenoms != null &&
          effectiveOpenDenoms != null &&
          !effectiveOpenDenoms.isEmpty) ...[
        divider(),
        buildCombinedDenomTable(effectiveOpenDenoms, effectiveCloseDenoms),
      ] else ...[
        if (!isXReport && effectiveCloseDenoms != null) ...[
          divider(),
          buildDenomTable("CLOSING CASHIER'S BREAKDOWN", effectiveCloseDenoms),
        ],
        if (effectiveOpenDenoms != null && !effectiveOpenDenoms.isEmpty) ...[
          divider(),
          buildDenomTable('OPENING FLOAT BREAKDOWN', effectiveOpenDenoms),
        ],
      ],

      if (voidedItemsCount > 0) ...[
        divider(),
        row('Post-KOT Voids:', '$voidedItemsCount items',
            bold: true, color: PdfColors.red900),
        row('Voided Revenue:', money(voidedItemsTotal),
            bold: true, color: PdfColors.red900),
      ],
      if (notes != null && notes.trim().isNotEmpty) ...[
        divider(),
        pw.Text('Notes: ${notes.trim()}', style: fontSmall),
      ],

      // 8. Spacious physical signature block (no digital drawn signature)
      divider(),
      pw.SizedBox(height: 12),
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Container(height: 1, color: PdfColors.black),
                pw.SizedBox(height: 3),
                pw.Text('Cashier Signature', style: fontSmallBold),
                pw.Text(
                  isXReport ? session.openedBy : closedBy,
                  style: fontSmall,
                  textAlign: pw.TextAlign.center,
                ),
              ],
            ),
          ),
          pw.SizedBox(width: 14),
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Container(height: 1, color: PdfColors.black),
                pw.SizedBox(height: 3),
                pw.Text('MOD Signature', style: fontSmallBold),
                pw.Text(
                  (effectiveMod != null && effectiveMod.trim().isNotEmpty)
                      ? effectiveMod.trim()
                      : 'Manager on Duty',
                  style: fontSmall,
                  textAlign: pw.TextAlign.center,
                ),
              ],
            ),
          ),
        ],
      ),
      pw.SizedBox(height: 6),
      pw.Center(
        child: pw.Text(
          isXReport ? '*** END OF X-REPORT ***' : '*** END OF Z-REPORT ***',
          style: fontSmallBold,
        ),
      ),
      pw.SizedBox(height: 1.5),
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

  /// Print or preview the combined Z-Report / X-Report + Cashier's Breakdown.
  /// Routes through [PrintingService.printReceiptDocument] so QoreHardware Agent
  /// silent thermal printing on Web, desktop direct print, FIFO queueing, and
  /// offline printer fallback behave identically to order receipts.
  ///
  /// Returns `true` when the print job completed successfully.
  static Future<bool> printZReport({
    required BuildContext context,
    required PosRegisterSession session,
    required RegisterSessionMetrics? metrics,
    required double closingBalance,
    required double expectedCashBalance,
    required double variance,
    required String closedBy,
    bool isXReport = false,
    String? zReportNumber,
    String? openingPackNo,
    String? closingPackNo,
    CashDenominationBreakdown? openingDenominations,
    CashDenominationBreakdown? closingDenominations,
    double cashDrops = 0.0,
    double paidOuts = 0.0,
    double paidIns = 0.0,
    String? managerPinApprovedBy,
    int voidedItemsCount = 0,
    double voidedItemsTotal = 0.0,
    String? notes,
    List<PosCashMovement>? cashMovements,
  }) async {
    final config = PrinterConfigService.instance;
    if (!config.isAgentConnected) {
      await config.checkAgentHealth();
    }

    final prefix = isXReport ? 'XReport' : 'ZReport';
    final idTag = (zReportNumber ?? session.id)
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final jobName = '${prefix}_$idTag.pdf';

    Future<Uint8List> layoutBuilder(PdfPageFormat format) =>
        buildZReportPdfBytes(
          session: session,
          metrics: metrics,
          closingBalance: closingBalance,
          expectedCashBalance: expectedCashBalance,
          variance: variance,
          closedBy: closedBy,
          isXReport: isXReport,
          zReportNumber: zReportNumber,
          openingPackNo: openingPackNo,
          closingPackNo: closingPackNo,
          openingDenominations: openingDenominations,
          closingDenominations: closingDenominations,
          cashDrops: cashDrops,
          paidOuts: paidOuts,
          paidIns: paidIns,
          managerPinApprovedBy: managerPinApprovedBy,
          voidedItemsCount: voidedItemsCount,
          voidedItemsTotal: voidedItemsTotal,
          notes: notes,
          cashMovements: cashMovements,
          format: format,
        );

    return PrintingService.printReceiptDocument(
      context: context.mounted ? context : null,
      jobName: jobName,
      slot: PrinterSlot.receipt,
      onLayout: layoutBuilder,
    );
  }
}
