import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../Models/expense_model.dart';
import 'expense_service.dart';

class ExpenseExportService {
  static const PdfColor primaryColor =
      PdfColor.fromInt(0xFF673AB7); // Deep Purple
  static const PdfColor secondaryColor = PdfColor.fromInt(0xFF9575CD);
  static const PdfColor tableHeaderColor = PdfColor.fromInt(0xFFEDE7F6);

  static Future<void> generatePdfReport({
    required List<ExpenseModel> expenses,
    required String dateRangeStr,
    required DateTime rangeStart,
    required DateTime rangeEnd,
    required String branchName,
    required List<String> branchIds,
  }) async {
    final pdf = pw.Document();

    // Load Branding
    Uint8List? logoBytes;
    try {
      final logoData = await rootBundle.load('assets/Qore.JPG');
      logoBytes = logoData.buffer.asUint8List();
    } catch (e) {
      // Fallback if logo not found
    }

    // Load Fonts for Universal Support
    pw.Font? regular;
    pw.Font? bold;
    pw.Font? arabic;

    try {
      regular = await PdfGoogleFonts.robotoRegular();
      bold = await PdfGoogleFonts.robotoBold();
      arabic = await PdfGoogleFonts.notoSansArabicRegular();
    } catch (e) {
      // Fallback to standard fonts if network/loading fails
      regular = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
    }

    // Summary Calculations
    double totalSpent = 0;
    double recurringTotal = 0;
    double oneTimeTotal = 0;
    int transactionCount = 0;
    Map<ExpenseCategory, double> categoryBreakdown = {};

    for (var e in expenses) {
      final proration =
          ExpenseService.prorationFactorForBranches(e.branchIds, branchIds);
      double spentOnThis = 0;
      if (e.paymentHistory.isNotEmpty) {
        for (var p in e.paymentHistory) {
          if (_isInRange(p.paidAt, rangeStart, rangeEnd)) {
            spentOnThis += p.amount * proration;
            transactionCount++;
          }
        }
      } else if (_isInRange(e.startDate, rangeStart, rangeEnd)) {
        spentOnThis += e.amount * proration;
        transactionCount++;
      }
      if (spentOnThis <= 0) continue;

      totalSpent += spentOnThis;
      if (e.isRecurring) {
        recurringTotal += spentOnThis;
      } else {
        oneTimeTotal += spentOnThis;
      }

      categoryBreakdown[e.category] =
          (categoryBreakdown[e.category] ?? 0) + spentOnThis;
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        theme: pw.ThemeData.withFont(
          base: regular,
          bold: bold,
        ).copyWith(
          defaultTextStyle: pw.TextStyle(
            fontFallback: arabic != null ? [arabic] : [],
          ),
        ),
        header: (context) => _buildHeader(logoBytes, dateRangeStr, branchName),
        footer: (context) => _buildFooter(context),
        build: (context) => [
          _buildSummarySection(
              totalSpent, recurringTotal, oneTimeTotal, transactionCount),
          pw.SizedBox(height: 24),
          _buildCategoryBreakdown(categoryBreakdown),
          pw.SizedBox(height: 24),
          _buildDetailedLedger(expenses, branchIds, rangeStart, rangeEnd),
        ],
      ),
    );

    await Printing.layoutPdf(
      onLayout: (format) async => pdf.save(),
      name:
          'Expense_Report_${DateFormat('yyyyMMdd').format(DateTime.now())}.pdf',
    );
  }

  static pw.Widget _buildHeader(
      Uint8List? logo, String dateRange, String branch) {
    return pw.Column(
      children: [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            if (logo != null)
              pw.Image(pw.MemoryImage(logo), width: 70, height: 70)
            else
              pw.Text('QORE',
                  style: pw.TextStyle(
                      fontSize: 24,
                      fontWeight: pw.FontWeight.bold,
                      color: primaryColor)),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text('Expense Analysis Report',
                    style: pw.TextStyle(
                        fontSize: 20,
                        fontWeight: pw.FontWeight.bold,
                        color: primaryColor)),
                pw.SizedBox(height: 4),
                pw.Text(dateRange,
                    style: const pw.TextStyle(
                        fontSize: 11, color: PdfColors.grey700)),
                pw.Text('Branch: $branch',
                    style: const pw.TextStyle(
                        fontSize: 10, color: PdfColors.grey600)),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 8),
        pw.Divider(color: primaryColor, thickness: 1.5),
        pw.SizedBox(height: 16),
      ],
    );
  }

  static pw.Widget _buildSummarySection(
      double total, double recurring, double oneTime, int count) {
    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        _buildKpiCard('TOTAL EXPENDITURE', 'QAR ${total.toStringAsFixed(2)}',
            PdfColors.red700),
        _buildKpiCard('RECURRING COSTS', 'QAR ${recurring.toStringAsFixed(2)}',
            primaryColor),
        _buildKpiCard('ONE-TIME COSTS', 'QAR ${oneTime.toStringAsFixed(2)}',
            PdfColors.teal700),
        _buildKpiCard('TRANSACTIONS', '$count', PdfColors.grey800),
      ],
    );
  }

  static pw.Widget _buildKpiCard(String label, String value, PdfColor color) {
    return pw.Container(
      width: 115,
      padding: const pw.EdgeInsets.all(12),
      decoration: pw.BoxDecoration(
        color: PdfColors.grey50,
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: PdfColors.grey200),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(label,
              style: pw.TextStyle(
                  fontSize: 8,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.grey600)),
          pw.SizedBox(height: 6),
          pw.Text(value,
              style: pw.TextStyle(
                  fontSize: 13, fontWeight: pw.FontWeight.bold, color: color)),
        ],
      ),
    );
  }

  static pw.Widget _buildCategoryBreakdown(
      Map<ExpenseCategory, double> breakdown) {
    final sortedEntries = breakdown.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text('CATEGORY BREAKDOWN',
            style: pw.TextStyle(
                fontSize: 12,
                fontWeight: pw.FontWeight.bold,
                color: primaryColor)),
        pw.SizedBox(height: 8),
        pw.Table.fromTextArray(
          headers: ['Category', 'Total Amount', '% of Total'],
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
              fontSize: 10),
          headerDecoration: const pw.BoxDecoration(color: primaryColor),
          cellHeight: 25,
          cellStyle: const pw.TextStyle(fontSize: 10),
          cellAlignment: pw.Alignment.center,
          data: sortedEntries.map((e) {
            final total = breakdown.values.fold(0.0, (sum, val) => sum + val);
            final pct =
                total > 0 ? (e.value / total * 100).toStringAsFixed(1) : '0';
            return [
              _capitalize(e.key.name),
              'QAR ${e.value.toStringAsFixed(2)}',
              '$pct%',
            ];
          }).toList(),
        ),
      ],
    );
  }

  static pw.Widget _buildDetailedLedger(
    List<ExpenseModel> expenses,
    List<String> branchIds,
    DateTime rangeStart,
    DateTime rangeEnd,
  ) {
    final df = DateFormat('MMM dd, yyyy');
    final rows = <List<String>>[];

    for (final e in expenses) {
      final proration =
          ExpenseService.prorationFactorForBranches(e.branchIds, branchIds);
      if (e.paymentHistory.isEmpty) {
        if (_isInRange(e.startDate, rangeStart, rangeEnd)) {
          rows.add([
            df.format(e.startDate),
            e.title,
            _capitalize(e.category.name),
            e.vendorName ?? '-',
            'QAR ${(e.amount * proration).toStringAsFixed(2)}'
          ]);
        }
        continue;
      }

      for (final p in e.paymentHistory) {
        if (!_isInRange(p.paidAt, rangeStart, rangeEnd)) continue;
        rows.add([
          df.format(p.paidAt),
          e.title,
          _capitalize(e.category.name),
          e.vendorName ?? '-',
          'QAR ${(p.amount * proration).toStringAsFixed(2)}'
        ]);
      }
    }

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text('DETAILED TRANSACTION LEDGER',
            style: pw.TextStyle(
                fontSize: 12,
                fontWeight: pw.FontWeight.bold,
                color: primaryColor)),
        pw.SizedBox(height: 8),
        pw.Table.fromTextArray(
          headers: ['Date', 'Title', 'Category', 'Vendor', 'Amount'],
          headerStyle: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
              fontSize: 10),
          headerDecoration: const pw.BoxDecoration(color: primaryColor),
          rowDecoration: const pw.BoxDecoration(
              border: pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.grey200, width: 0.5))),
          cellPadding:
              const pw.EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          cellStyle: const pw.TextStyle(fontSize: 9),
          oddRowDecoration: const pw.BoxDecoration(color: tableHeaderColor),
          headerAlignments: {
            0: pw.Alignment.center,
            1: pw.Alignment.center,
            2: pw.Alignment.center,
            3: pw.Alignment.center,
            4: pw.Alignment.center,
          },
          cellAlignments: {
            0: pw.Alignment.center,
            1: pw.Alignment.center,
            2: pw.Alignment.center,
            3: pw.Alignment.center,
            4: pw.Alignment.center,
          },
          data: rows,
        ),
      ],
    );
  }

  static bool _isInRange(DateTime date, DateTime start, DateTime end) {
    return !date.isBefore(start) && !date.isAfter(end);
  }

  static pw.Widget _buildFooter(pw.Context context) {
    return pw.Container(
      alignment: pw.Alignment.centerRight,
      margin: const pw.EdgeInsets.only(top: 20),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Divider(color: PdfColors.grey300),
          pw.SizedBox(height: 4),
          pw.Text(
            'Page ${context.pageNumber} of ${context.pagesCount} | Generated on ${DateFormat('MMM dd, yyyy HH:mm').format(DateTime.now())}',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
          pw.SizedBox(height: 2),
          pw.Text('Qore Operations Intelligence Report',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey400)),
        ],
      ),
    );
  }

  static String _capitalize(String value) =>
      value.isNotEmpty ? '${value[0].toUpperCase()}${value.substring(1)}' : '';
}
