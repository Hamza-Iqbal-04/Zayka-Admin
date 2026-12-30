import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../constants.dart';
import '../../Models/pos/cash_denomination_breakdown.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/display_name_formatter.dart';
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
    bool isOpeningReport = false,
    String? zReportNumber,
    String? companyName,
    String? branchName,
    String? taxId,
    Uint8List? logoBytes,
    String? openingPackNo,
    String? closingPackNo,
    CashDenominationBreakdown? openingDenominations,
    CashDenominationBreakdown? closingDenominations,
    double cashDrops = 0.0,
    double paidOuts = 0.0,
    double paidIns = 0.0,
    String? managerPinApprovedBy,
    double? initialBlindCount,
    int recountCount = 0,
    int voidedItemsCount = 0,
    double voidedItemsTotal = 0.0,
    String? notes,
    List<PosCashMovement>? cashMovements,
    PdfPageFormat? format,
    bool? allowMultiPage,
  }) async {
    await _loadFonts();
    final config = PrinterConfigService.instance;
    final pageFormat = format ?? config.pdfPageFormat;
    final is58 = pageFormat.width < 58.0 * PdfPageFormat.mm;

    Uint8List? effectiveLogoBytes = logoBytes;
    if (effectiveLogoBytes == null) {
      try {
        final logoData = await rootBundle.load('assets/Qore.JPG');
        effectiveLogoBytes = logoData.buffer.asUint8List();
      } catch (_) {}
    }

    final arabicFont = _cachedArabicFont;
    final regularFont = _cachedRegularFont ?? pw.Font.helvetica();
    final boldFont = _cachedBoldFont ?? pw.Font.helveticaBold();

    pw.TextStyle fontStyle({
      double size = 9.4,
      bool bold = true,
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

    // Big, bold, high-contrast thermal typography tuned so a full Z-Report
    // (including Open/Close denomination breakdown & signature block) stays
    // cleanly below Windows/thermal drivers' 297mm single-page cutoff.
    final fontTitle = fontStyle(size: is58 ? 9.8 : 11.2, bold: true);
    final fontSubtitle = fontStyle(size: is58 ? 7.4 : 8.4, bold: true);
    final fontBody = fontStyle(size: is58 ? 7.2 : 8.0, bold: true);
    final fontBold = fontStyle(size: is58 ? 7.4 : 8.2, bold: true);
    final fontSmall = fontStyle(size: is58 ? 6.6 : 7.3, bold: true);
    final fontSmallBold = fontStyle(size: is58 ? 6.8 : 7.5, bold: true);
    final double hMargin = is58 ? 4.0 : 6.0;
    final double innerWidth = pageFormat.width - (hMargin * 2);
    final currency = AppConstants.currencySymbol.trim();
    final dp = CurrencyFormatter.decimalPlaces;
    String money(double amount) => '$currency ${amount.toStringAsFixed(dp)}';

    pw.Widget row(
      String label,
      String value, {
      bool bold = false,
      PdfColor? color,
    }) {
      final style = bold ? fontBold : fontBody;
      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 0.25),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              child: pw.Text(label, style: style),
            ),
            pw.SizedBox(width: 5),
            pw.ConstrainedBox(
              constraints: pw.BoxConstraints(maxWidth: innerWidth * 0.56),
              child: pw.Text(
                value,
                textAlign: pw.TextAlign.right,
                style: style.copyWith(color: color ?? PdfColors.black),
              ),
            ),
          ],
        ),
      );
    }

    String numOnly(double amount) => amount.toStringAsFixed(dp);

    pw.Widget pairRow(
      String leftLabel,
      String leftVal,
      String rightLabel,
      String rightVal,
    ) {
      if (is58) {
        return pw.Column(
          children: [
            row(leftLabel, leftVal),
            if (rightLabel.isNotEmpty || rightVal.isNotEmpty)
              row(rightLabel, rightVal),
          ],
        );
      }
      pw.Widget halfCell(String label, String val) {
        return pw.Expanded(
          child: pw.Row(
            children: [
              pw.Expanded(
                child: pw.Text(label, style: fontSmall, maxLines: 1),
              ),
              if (val.isNotEmpty) ...[
                pw.SizedBox(width: 2),
                pw.FittedBox(
                  fit: pw.BoxFit.scaleDown,
                  alignment: pw.Alignment.centerRight,
                  child: pw.Text(val, style: fontSmallBold, maxLines: 1),
                ),
              ],
            ],
          ),
        );
      }

      return pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 0.25),
        child: pw.Row(
          children: [
            halfCell(leftLabel, leftVal),
            pw.SizedBox(width: 6),
            halfCell(rightLabel, rightVal),
          ],
        ),
      );
    }

    pw.Widget sectionHeader(String title) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 0.5, bottom: 0.4),
          child: pw.Text(title, style: fontBold),
        );

    pw.Widget divider({bool dashed = false}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.0),
          child: dashed
              ? pw.Divider(
                  thickness: 0.6,
                  height: 0.6,
                  color: PdfColors.black,
                  borderStyle: pw.BorderStyle.dashed,
                )
              : pw.Divider(
                  thickness: 0.9,
                  height: 0.9,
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
              padding: const pw.EdgeInsets.symmetric(vertical: 0.2),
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
                    child: pw.Align(
                      alignment: pw.Alignment.centerRight,
                      child: pw.FittedBox(
                        fit: pw.BoxFit.scaleDown,
                        alignment: pw.Alignment.centerRight,
                        child: pw.Text(
                          entry.value > 0
                              ? breakdown.lineTotal(entry.key).toStringAsFixed(dp)
                              : '-',
                          style: entry.value > 0 ? fontSmallBold : fontSmall,
                        ),
                      ),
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
                padding: const pw.EdgeInsets.symmetric(vertical: 0.2),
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
                      child: pw.Align(
                        alignment: pw.Alignment.centerRight,
                        child: pw.FittedBox(
                          fit: pw.BoxFit.scaleDown,
                          alignment: pw.Alignment.centerRight,
                          child: pw.Text(
                            closeQty > 0
                                ? closeBreakdown.lineTotal(key).toStringAsFixed(dp)
                                : '-',
                            style: closeQty > 0 ? fontSmallBold : fontSmall,
                          ),
                        ),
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
    final rawMod =
        managerPinApprovedBy ?? session.modApprovedBy ?? session.overriddenBy;
    final effectiveMod = (rawMod != null && rawMod.trim().isNotEmpty)
        ? DisplayNameFormatter.fromEmailOrName(rawMod)
        : null;
    final openedByDisplay = DisplayNameFormatter.fromEmailOrName(
      session.openedBy,
      fallback: 'Staff',
    );
    final closedByDisplay = DisplayNameFormatter.fromEmailOrName(
      closedBy,
      fallback: 'Staff',
    );
    final effectiveMovements = cashMovements ?? m.cashMovements;
    final effectiveCompany = (companyName?.trim().isNotEmpty == true)
        ? companyName!.trim()
        : (branchName?.trim().isNotEmpty == true
            ? branchName!.trim()
            : 'POS Register Report');
    final effectiveInitialBlind = initialBlindCount ?? session.initialBlindCount;
    final effectiveRecountCount =
        recountCount > 0 ? recountCount : session.recountCount;

    final totalCollectedPos = m.totalSales;
    final grossItems = m.grossSales > 0 ? m.grossSales : totalCollectedPos;
    final netSales = m.netSales;

    List<pw.Widget> buildOpeningContent() => <pw.Widget>[
          if (effectiveLogoBytes != null)
            pw.Center(
              child: pw.Container(
                height: 24,
                width: 24,
                margin: const pw.EdgeInsets.only(bottom: 2),
                child: pw.Image(pw.MemoryImage(effectiveLogoBytes),
                    fit: pw.BoxFit.contain),
              ),
            ),
          pw.Center(
            child: pw.Text(
              effectiveCompany,
              textAlign: pw.TextAlign.center,
              style: fontSmallBold,
            ),
          ),
          if (branchName != null &&
              branchName.trim().isNotEmpty &&
              branchName.trim() != effectiveCompany)
            pw.Center(
              child: pw.Text(
                branchName.trim(),
                textAlign: pw.TextAlign.center,
                style: fontSmall,
              ),
            ),
          if (taxId != null && taxId.trim().isNotEmpty)
            pw.Center(
              child: pw.Text(
                'TRN / Tax ID: ${taxId.trim()}',
                textAlign: pw.TextAlign.center,
                style: fontSmall,
              ),
            ),
          pw.SizedBox(height: 1),
          pw.Center(
            child: pw.FittedBox(
              fit: pw.BoxFit.scaleDown,
              child: pw.Text(
                'OPENING Z-RECEIPT',
                textAlign: pw.TextAlign.center,
                maxLines: 1,
                style: fontTitle,
              ),
            ),
          ),
          pw.Center(
            child: pw.Text(
              'إيصال افتتاح الصندوق',
              style: fontSmall,
            ),
          ),
          pw.SizedBox(height: 1),
          pw.Center(
            child: pw.Text(
              'Shift: ${session.id}  •  ${DateFormat('yyyy-MM-dd').format(openedAt)}',
              style: fontSubtitle,
              textAlign: pw.TextAlign.center,
            ),
          ),
          divider(),
          row('Opened By:', openedByDisplay),
          row('Opened At:', DateFormat('dd/MM/yyyy HH:mm').format(openedAt)),
          if (effectiveOpenPack.isNotEmpty)
            row('Pack No:', effectiveOpenPack, bold: true),
          row(
            'Count Mode:',
            (effectiveOpenDenoms != null && !effectiveOpenDenoms.isEmpty)
                ? 'QAR Notes / Coins'
                : 'Total Float Entry',
          ),
          if (effectiveOpenDenoms != null && !effectiveOpenDenoms.isEmpty) ...[
            divider(),
            buildDenomTable('OPENING FLOAT BREAKDOWN', effectiveOpenDenoms),
          ],
          divider(),
          row('TOTAL OPENING FLOAT:', money(session.openingBalance), bold: true),
          if (notes != null && notes.trim().isNotEmpty) ...[
            divider(dashed: true),
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 1),
              child: pw.Text(
                'Notes: ${notes.trim()}',
                style: fontSmall,
                maxLines: 3,
              ),
            ),
          ],
          divider(),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              pw.SizedBox(height: 28),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        pw.Container(height: 0.9, color: PdfColors.black),
                        pw.SizedBox(height: 2),
                        pw.Text('Cashier Signature', style: fontSmallBold),
                        pw.Text(
                          openedByDisplay,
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
                        pw.Container(height: 0.9, color: PdfColors.black),
                        pw.SizedBox(height: 2),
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
              pw.SizedBox(height: 4),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Date: ____ / ____ / ______', style: fontSmall),
                  pw.Text('Time: ____ : ____', style: fontSmall),
                ],
              ),
              pw.SizedBox(height: 4),
              pw.Center(
                child: pw.Text(
                  '*** END OF OPENING Z-RECEIPT ***',
                  style: fontSmallBold,
                ),
              ),
              pw.SizedBox(height: 1),
              pw.Center(
                child: pw.Text(
                  'Powered by QORE ERP',
                  style: fontSmall.copyWith(color: PdfColors.black),
                ),
              ),
            ],
          ),
        ];

    List<pw.Widget> buildContent() => isOpeningReport
        ? buildOpeningContent()
        : <pw.Widget>[
      if (effectiveLogoBytes != null)
        pw.Center(
          child: pw.Container(
            height: 22,
            width: 22,
            margin: const pw.EdgeInsets.only(bottom: 1.5),
            child: pw.Image(pw.MemoryImage(effectiveLogoBytes),
                fit: pw.BoxFit.contain),
          ),
        ),
      pw.Center(
        child: pw.Text(
          effectiveCompany,
          textAlign: pw.TextAlign.center,
          style: fontSmallBold,
        ),
      ),
      if (branchName != null &&
          branchName.trim().isNotEmpty &&
          branchName.trim() != effectiveCompany)
        pw.Center(
          child: pw.Text(
            branchName.trim(),
            textAlign: pw.TextAlign.center,
            style: fontSmall,
          ),
        ),
      if (taxId != null && taxId.trim().isNotEmpty)
        pw.Center(
          child: pw.Text(
            'TRN / Tax ID: ${taxId.trim()}',
            textAlign: pw.TextAlign.center,
            style: fontSmall,
          ),
        ),
      pw.Center(
        child: pw.FittedBox(
          fit: pw.BoxFit.scaleDown,
          child: pw.Text(
            isXReport
                ? 'X-REPORT (MID-SHIFT SNAPSHOT)'
                : "Z-REPORT & CASHIER'S BREAKDOWN",
            textAlign: pw.TextAlign.center,
            maxLines: 1,
            style: fontTitle,
          ),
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
      row('Opened By:', openedByDisplay),
      row('Opened At:', DateFormat('dd/MM/yyyy HH:mm').format(openedAt)),
      if (effectiveOpenPack.isNotEmpty)
        row('Open Pack No:', effectiveOpenPack),
      if (!isXReport) ...[
        row('Closed By:', closedByDisplay),
        row('Closed At:', DateFormat('dd/MM/yyyy HH:mm').format(reportTime)),
        if (effectiveClosePack.isNotEmpty)
          row('Close Pack No:', effectiveClosePack),
      ] else
        row('As Of:', DateFormat('dd/MM/yyyy HH:mm').format(reportTime)),
      row('Duration:', '${hours}h ${minutes}m'),
      if (effectiveMod != null && effectiveMod.trim().isNotEmpty)
        row('MOD Approved:', effectiveMod.trim(), bold: true),
      divider(),

      // 1. Industry-standard sales waterfall (all lines always shown for audit completeness)
      sectionHeader('SALES SUMMARY (POS)'),
      row('Gross Sales (Items):', money(grossItems)),
      row('- Discounts / Comps:', money(m.totalDiscounts),
          color: m.totalDiscounts > 0.009 ? PdfColors.red900 : PdfColors.black),
      row('= Net Sales:', money(netSales), bold: true),
      pairRow(
        '+ Tax / VAT:',
        numOnly((m.totalExclusiveTax > 0 || m.totalInclusiveTax > 0)
            ? m.totalExclusiveTax
            : m.totalTax),
        '+ Service:',
        numOnly(m.totalServiceCharge),
      ),
      if (m.totalInclusiveTax > 0.009)
        row('Includes VAT/Tax:', money(m.totalInclusiveTax)),
      pairRow('+ Delivery Fees:', numOnly(m.totalDeliveryFees), 'Tips (Sep.):',
          numOnly(m.totalTips)),
      divider(dashed: true),
      row('TOTAL COLLECTED (POS):', money(totalCollectedPos), bold: true),
      pairRow('Orders:', '${m.totalOrders}', 'Avg Ticket:',
          numOnly(m.averageTicket)),
      if (m.metricsTruncated)
        pw.Center(
          child: pw.Text(
            '*** WARNING: >5000 ORDERS (TRUNCATED) ***',
            style: fontSmallBold.copyWith(color: PdfColors.red900),
          ),
        ),
      if (m.metricsIncomplete)
        pw.Center(
          child: pw.Text(
            '*** WARNING: CROSS-SHIFT PAYMENT LOOKUP INCOMPLETE ***',
            style: fontSmallBold.copyWith(color: PdfColors.red900),
          ),
        ),
      pairRow('Cancelled:', '${m.totalCancelled}', 'Refunded:',
          '${m.totalRefundedOrders}'),
      if (m.totalPartialDeposits > 0.009 || m.partialOrderCount > 0)
        row(
          'Open Partial Deposits (${m.partialOrderCount}):',
          money(m.totalPartialDeposits),
        ),
      divider(),

      // 2. Tender breakdown (explicit 0.00 lines confirm audit check)
      sectionHeader('PAYMENT TENDERS (POS)'),
      pairRow('Cash:', numOnly(m.totalCashSales), 'Card:',
          numOnly(m.totalCardSales)),
      if (m.totalWalletSales > 0.009)
        pairRow('Online / Web:', numOnly(m.totalOnlineSales), 'Wallet / Pts:',
            numOnly(m.totalWalletSales))
      else
        pairRow('Online / Web:', numOnly(m.totalOnlineSales), '', ''),
      pairRow('Cash Refund:', '-${numOnly(effectiveCashRefunds)}',
          'Non-Cash Ref:', '-${numOnly(effectiveNonCashRefunds)}'),

      // 3. Sales by channel (always show core channels compactly)
      divider(),
      sectionHeader('SALES BY CHANNEL ($currency)'),
      pairRow(
        'Dine-In:',
        numOnly(m.channelBreakdown['dine_in'] ?? 0.0),
        'Takeaway:',
        numOnly(m.channelBreakdown['takeaway'] ?? 0.0),
      ),
      pairRow(
        'Delivery:',
        numOnly(m.channelBreakdown['delivery'] ?? 0.0),
        'Kiosk / Web:',
        numOnly((m.channelBreakdown['kiosk'] ?? 0.0) +
            (m.channelBreakdown['web'] ?? 0.0) +
            (m.channelBreakdown['whatsapp'] ?? 0.0)),
      ),
      for (final entry in m.channelBreakdown.entries)
        if (!const {'dine_in', 'takeaway', 'delivery', 'kiosk', 'web', 'whatsapp'}
                .contains(entry.key.toLowerCase()) &&
            entry.value > 0.009)
          row(prettyLabel(entry.key), money(entry.value)),

      // 4. Separate Aggregators section (always shown, excluded from Expected Cash)
      divider(),
      sectionHeader('AGGREGATORS — NOT IN TILL ($currency)'),
      pairRow(
        'Talabat:',
        numOnly(m.aggregatorSales['talabat'] ?? 0.0),
        'Snoonu:',
        numOnly(m.aggregatorSales['snoonu'] ?? 0.0),
      ),
      pairRow(
        'Keeta:',
        numOnly(m.aggregatorSales['keeta'] ?? 0.0),
        'Rafeeq:',
        numOnly(m.aggregatorSales['rafeeq'] ?? 0.0),
      ),
      for (final entry in m.aggregatorSales.entries)
        if (!const {'talabat', 'snoonu', 'keeta', 'rafeeq'}
                .contains(entry.key.toLowerCase()) &&
            entry.value > 0.009)
          row(prettyLabel(entry.key), money(entry.value)),
      divider(dashed: true),
      row('Aggregator Total:', money(m.totalAggregatorSales), bold: true),
      row('TOTAL BUSINESS (POS+AGG):',
          money(totalCollectedPos + m.totalAggregatorSales),
          bold: true),

      // 5. Cash drawer reconciliation (all audit lines always visible)
      divider(),
      sectionHeader('CASH TILL RECONCILIATION'),
      row('Opening Float:', money(session.openingBalance)),
      row('+ Cash Sales:', money(m.totalCashSales)),
      row('+ Paid Ins:', money(effectivePaidIns)),
      row('- Cash Drops (Safe):', money(effectiveDrops),
          color: effectiveDrops > 0.009 ? PdfColors.red900 : PdfColors.black),
      row('- Paid Outs (Petty):', money(effectivePaidOuts),
          color: effectivePaidOuts > 0.009 ? PdfColors.red900 : PdfColors.black),
      row('- Cash Refunds:', money(effectiveCashRefunds),
          color: effectiveCashRefunds > 0.009
              ? PdfColors.red900
              : PdfColors.black),
      divider(dashed: true),
      row('Expected Cash in Till:', money(expectedCashBalance), bold: true),
      if (!isXReport) ...[
        row('Counted Physical Cash:', money(closingBalance), bold: true),
        divider(dashed: true),
        row(
          variance.abs() <= 0.05
              ? 'BALANCED (Variance):'
              : (variance >= 0 ? 'OVER (Surplus):' : 'SHORT (Shortage):'),
          money(variance.abs()),
          bold: true,
          color: variance.abs() > 0.05
              ? (variance < 0 ? PdfColors.red900 : PdfColors.green900)
              : PdfColors.black,
        ),
        row(
          'Variance %:',
          expectedCashBalance != 0
              ? '${((variance / expectedCashBalance.abs()) * 100).toStringAsFixed(1)}%'
              : '0.0%',
          color: variance.abs() > 0.05
              ? (variance < 0 ? PdfColors.red900 : PdfColors.green900)
              : PdfColors.black,
        ),
      ],

      // 6. Mid-shift cash movements log
      if (effectiveMovements.isNotEmpty) ...[
        divider(),
        sectionHeader('CASH MOVEMENTS LOG (${effectiveMovements.length})'),
        for (final mv in effectiveMovements.take(6))
          row(
            '${DateFormat('HH:mm').format(mv.timestamp)} ${mv.type.replaceAll('_', ' ').toUpperCase()}${mv.reason.isNotEmpty ? " (${mv.reason})" : (mv.category.isNotEmpty ? " (${mv.category})" : "")}',
            mv.type == 'paid_in' ? '+${money(mv.amount)}' : '-${money(mv.amount)}',
          ),
        if (effectiveMovements.length > 6)
          (() {
            final omitted = effectiveMovements.skip(6);
            final omittedNet = omitted.fold<double>(
              0.0,
              (acc, mv) => acc + (mv.type == 'paid_in' ? mv.amount : -mv.amount),
            );
            return pw.Text(
              '+ ${effectiveMovements.length - 6} more movement(s), net ${omittedNet >= 0 ? "+" : ""}${money(omittedNet)} (full log in Shift History)',
              style: fontSmall,
            );
          })(),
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

      // 7b. Net Deposit Summary (super useful for daily bank bag reconciliation)
      if (!isXReport) ...[
        divider(dashed: true),
        row(
          'Cash to Deposit (Count - Float):',
          money((closingBalance - session.openingBalance)
              .clamp(0.0, double.infinity)),
          bold: true,
        ),
      ],

      if (!isXReport && effectiveRecountCount > 0)
        row(
          'Recounts ($effectiveRecountCount) / 1st Blind:',
          effectiveInitialBlind != null ? money(effectiveInitialBlind) : '-',
        ),
      divider(),
      pairRow(
        'Post-KOT Voids:',
        '$voidedItemsCount items',
        'Void Amt:',
        money(voidedItemsTotal),
      ),
      pw.Padding(
        padding: const pw.EdgeInsets.only(top: 1),
        child: pw.Text(
          'Notes: ${(notes != null && notes.trim().isNotEmpty) ? notes.trim() : "-"}',
          style: fontSmall,
          maxLines: 2,
        ),
      ),

      // 8. Generous physical signature block (kept together on page breaks)
      divider(),
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.SizedBox(height: 28),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Container(height: 0.9, color: PdfColors.black),
                    pw.SizedBox(height: 2),
                    pw.Text('Cashier Signature', style: fontSmallBold),
                    pw.Text(
                      isXReport ? openedByDisplay : closedByDisplay,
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
                    pw.Container(height: 0.9, color: PdfColors.black),
                    pw.SizedBox(height: 2),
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
          pw.SizedBox(height: 4),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Date: ____ / ____ / ______', style: fontSmall),
              pw.Text('Time: ____ : ____', style: fontSmall),
            ],
          ),
          pw.SizedBox(height: 4),
          pw.Center(
            child: pw.Text(
              isXReport ? '*** END OF X-REPORT ***' : '*** END OF Z-REPORT ***',
              style: fontSmallBold,
            ),
          ),
          pw.SizedBox(height: 1),
          pw.Center(
            child: pw.Text(
              'Powered by QORE ERP',
              style: fontSmall.copyWith(color: PdfColors.black),
            ),
          ),
        ],
      ),
    ];

    final pageMargin = pw.EdgeInsets.fromLTRB(hMargin, 4, hMargin, 4);

    Future<Uint8List> renderDocument({required bool paginate}) {
      final doc = pw.Document();
      final items = buildContent();
      if (!paginate && pageFormat.height.isInfinite) {
        doc.addPage(
          pw.Page(
            pageFormat: pageFormat,
            margin: pageMargin,
            build: (pw.Context ctx) => pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              mainAxisSize: pw.MainAxisSize.min,
              children: items,
            ),
          ),
        );
      } else {
        final targetFormat = pageFormat.height.isInfinite
            ? PdfPageFormat(
                pageFormat.width,
                250.0 * PdfPageFormat.mm,
                marginLeft: hMargin,
                marginRight: hMargin,
                marginTop: 4,
                marginBottom: 4,
              )
            : pageFormat;
        doc.addPage(
          pw.MultiPage(
            pageFormat: targetFormat,
            margin: pageMargin,
            build: (pw.Context ctx) => items,
          ),
        );
      }
      return doc.save();
    }

    if (pageFormat.height.isInfinite) {
      final singlePageBytes = await renderDocument(paginate: false);
      // Always keep thermal Z-Reports & X-Reports on ONE continuous sheet so
      // signatures never split awkwardly onto a second page. QoreHardware v2.3+
      // requests exact custom roll height and auto-slices only if a driver caps
      // page height. Callers may still opt in via allowMultiPage: true.
      if (allowMultiPage == true) {
        final heightMm = _extractFirstPageHeightMm(singlePageBytes);
        if (heightMm != null && heightMm > 250.0) {
          return renderDocument(paginate: true);
        }
      }
      return singlePageBytes;
    }

    return renderDocument(paginate: true);
  }

  static double? _extractFirstPageHeightMm(Uint8List pdfBytes) {
    final latin = String.fromCharCodes(pdfBytes);
    final match = RegExp(
      r'/MediaBox\s*\[\s*([\d.-]+)\s+([\d.-]+)\s+([\d.]+)\s+([\d.]+)\s*\]',
    ).firstMatch(latin);
    if (match == null) return null;
    final y0 = double.tryParse(match.group(2) ?? '') ?? 0.0;
    final y1 = double.tryParse(match.group(4) ?? '');
    if (y1 == null) return null;
    return (y1 - y0).abs() * 25.4 / 72.0;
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
    bool isOpeningReport = false,
    String? zReportNumber,
    String? companyName,
    String? branchName,
    String? taxId,
    Uint8List? logoBytes,
    String? openingPackNo,
    String? closingPackNo,
    CashDenominationBreakdown? openingDenominations,
    CashDenominationBreakdown? closingDenominations,
    double cashDrops = 0.0,
    double paidOuts = 0.0,
    double paidIns = 0.0,
    String? managerPinApprovedBy,
    double? initialBlindCount,
    int recountCount = 0,
    int voidedItemsCount = 0,
    double voidedItemsTotal = 0.0,
    String? notes,
    List<PosCashMovement>? cashMovements,
  }) async {
    final config = PrinterConfigService.instance;
    if (!config.isAgentConnected) {
      await config.checkAgentHealth();
    }

    final prefix = isOpeningReport
        ? 'OpeningZReceipt'
        : (isXReport ? 'XReport' : 'ZReport');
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
          isOpeningReport: isOpeningReport,
          zReportNumber: zReportNumber,
          companyName: companyName,
          branchName: branchName,
          taxId: taxId,
          logoBytes: logoBytes,
          openingPackNo: openingPackNo,
          closingPackNo: closingPackNo,
          openingDenominations: openingDenominations,
          closingDenominations: closingDenominations,
          cashDrops: cashDrops,
          paidOuts: paidOuts,
          paidIns: paidIns,
          managerPinApprovedBy: managerPinApprovedBy,
          initialBlindCount: initialBlindCount,
          recountCount: recountCount,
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
