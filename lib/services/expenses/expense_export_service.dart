import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../Models/expense_model.dart';
import 'expense_service.dart';

class ExpenseExportService {
  static bool _hasArabic = true;

  static const PdfColor primaryColor =
      PdfColor.fromInt(0xFF673AB7); // Deep Purple
  static const PdfColor secondaryColor = PdfColor.fromInt(0xFF9575CD);
  static const PdfColor tableHeaderColor = PdfColor.fromInt(0xFFEDE7F6);

  static Future<void> generatePaymentInvoice({
    required ExpenseModel expense,
    required ExpensePayment payment,
  }) async {
    final pdf = pw.Document();

    Uint8List? logoBytes;
    try {
      final logoData = await rootBundle.load('assets/chowking.webp');
      logoBytes = logoData.buffer.asUint8List();
    } catch (_) {
      logoBytes = null;
    }

    pw.Font? regular;
    pw.Font? bold;
    pw.Font? arabic;
    try {
      regular = await PdfGoogleFonts.robotoRegular();
      bold = await PdfGoogleFonts.robotoBold();
      arabic = await PdfGoogleFonts.notoSansArabicRegular();
      _hasArabic = true;
    } catch (_) {
      regular = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
      _hasArabic = false;
    }

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        theme: pw.ThemeData.withFont(base: regular, bold: bold).copyWith(
          defaultTextStyle: pw.TextStyle(
            fontFallback: arabic != null ? [arabic] : [],
          ),
        ),
        build: (context) {
          final paidAt =
              DateFormat('MMM dd, yyyy HH:mm').format(payment.paidAt);
          final invoiceNo = _paymentInvoiceNumber(expense, payment);
          final balance = _calculateBalanceDue(expense);
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  if (logoBytes != null)
                    pw.Image(pw.MemoryImage(logoBytes), width: 66, height: 66)
                  else
                    pw.Text(
                      'CHOWKING',
                      style: pw.TextStyle(
                        fontSize: 24,
                        fontWeight: pw.FontWeight.bold,
                        color: primaryColor,
                      ),
                    ),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text(
                        'Expense Payment Invoice',
                        style: pw.TextStyle(
                          fontSize: 22,
                          fontWeight: pw.FontWeight.bold,
                          color: primaryColor,
                        ),
                      ),
                      pw.SizedBox(height: 6),
                      pw.Text(invoiceNo,
                          style: const pw.TextStyle(
                              fontSize: 10, color: PdfColors.grey700)),
                      pw.Text(
                          'Generated ${DateFormat('MMM dd, yyyy HH:mm').format(DateTime.now())}',
                          style: const pw.TextStyle(
                              fontSize: 9, color: PdfColors.grey600)),
                    ],
                  ),
                ],
              ),
              pw.SizedBox(height: 12),
              pw.Divider(color: primaryColor, thickness: 1.4),
              pw.SizedBox(height: 22),
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Expanded(
                    child: _invoicePanel(
                      title: 'Expense',
                      rows: [
                        ['Title', expense.title],
                        ['Category', _capitalize(expense.category.name)],
                        ['Status', _capitalize(expense.status.name)],
                        ['Frequency', _capitalize(expense.frequency.name)],
                        ['Branches', expense.branchIds.join(', ')],
                      ],
                    ),
                  ),
                  pw.SizedBox(width: 14),
                  pw.Expanded(
                    child: _invoicePanel(
                      title: 'Payee',
                      rows: [
                        ['Vendor', _safeText(expense.vendorName, '-')],
                        ['Contact', _safeText(expense.vendorContact, '-')],
                        ['Created By', expense.createdByName],
                        [
                          'Created At',
                          DateFormat('MMM dd, yyyy').format(expense.createdAt)
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              pw.SizedBox(height: 22),
              pw.Text(
                'Payment Details',
                style: pw.TextStyle(
                  fontSize: 13,
                  fontWeight: pw.FontWeight.bold,
                  color: primaryColor,
                ),
              ),
              pw.SizedBox(height: 8),
              pw.Table.fromTextArray(
                headers: const ['Payment ID', 'Paid Date', 'Paid By', 'Amount'].map((h) => _safe(h)).toList(),
                headerStyle: pw.TextStyle(
                  color: PdfColors.white,
                  fontWeight: pw.FontWeight.bold,
                  fontSize: 10,
                ),
                headerDecoration: const pw.BoxDecoration(color: primaryColor),
                cellPadding:
                    const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 9),
                cellStyle: const pw.TextStyle(fontSize: 9),
                data: [
                  [
                    _safe(payment.id),
                    _safe(paidAt),
                    _safe(payment.paidByName),
                    'QAR ${payment.amount.toStringAsFixed(2)}',
                  ],
                ],
              ),
              pw.SizedBox(height: 18),
              pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Container(
                  width: 230,
                  padding: const pw.EdgeInsets.all(14),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.grey50,
                    borderRadius: pw.BorderRadius.circular(8),
                    border: pw.Border.all(color: PdfColors.grey300),
                  ),
                  child: pw.Column(
                    children: [
                      _totalRow('Expense Amount',
                          'QAR ${expense.amount.toStringAsFixed(2)}'),
                      _totalRow('This Payment',
                          'QAR ${payment.amount.toStringAsFixed(2)}',
                          bold: true),
                      _totalRow('Remaining Balance',
                          'QAR ${balance.toStringAsFixed(2)}'),
                    ],
                  ),
                ),
              ),
              if ((payment.notes ?? '').trim().isNotEmpty) ...[
                pw.SizedBox(height: 18),
                _invoicePanel(
                  title: 'Payment Notes',
                  rows: [
                    ['Notes', payment.notes!.trim()],
                  ],
                ),
              ],
              pw.Spacer(),
              pw.Divider(color: PdfColors.grey300),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    'Powered by QORE ERP',
                    style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
                  ),
                  pw.Text(
                    'Generated from expense payment history. Verify against attached vendor receipts where required.',
                    style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (format) async => pdf.save(),
      name:
          '${_safeFilePart(expense.title)}_${DateFormat('yyyyMMdd').format(payment.paidAt)}_payment_invoice.pdf',
    );
  }

  static Future<void> generateExpenseInvoice({
    required ExpenseModel expense,
    Map<String, dynamic>? linkedPurchaseOrder,
  }) async {
    final pdf = pw.Document();
    final logoBytes = await _loadLogoBytes();
    final fonts = await _loadPdfFonts();
    final isPurchaseOrderExpense = _isPurchaseOrderExpense(expense);
    final paymentTotal = _paymentTotal(expense);
    final balanceDue = _calculateBalanceDue(expense);
    final invoiceNo = _expenseInvoiceNumber(expense);
    final poAvailable =
        linkedPurchaseOrder != null && linkedPurchaseOrder.isNotEmpty;
    final sourceTitle = isPurchaseOrderExpense
        ? 'Procurement Payable Invoice'
        : 'Expense Bill Invoice';

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(34),
        theme: pw.ThemeData.withFont(
          base: fonts.regular,
          bold: fonts.bold,
        ).copyWith(
          defaultTextStyle: pw.TextStyle(
            fontFallback: fonts.arabic != null ? [fonts.arabic!] : [],
          ),
        ),
        header: (_) => _invoiceHeader(
          logoBytes: logoBytes,
          title: sourceTitle,
          documentNo: invoiceNo,
        ),
        footer: (context) => _buildFooter(context),
        build: (context) {
          final poNumber = _firstText([
            linkedPurchaseOrder?['poNumber'],
            expense.extraFields['linkedPurchaseOrderNumber'],
            expense.extraFields['purchaseOrderNumber'],
          ], fallback: '-');
          final supplierName = _firstText([
            linkedPurchaseOrder?['supplierName'],
            expense.extraFields['supplierName'],
            expense.vendorName,
          ], fallback: '-');
          final poStatus = _firstText([
            linkedPurchaseOrder?['status'],
            expense.extraFields['purchaseOrderStatus'],
          ], fallback: '-');
          final sourceRows = isPurchaseOrderExpense
              ? [
                  ['Source', 'Purchase Order / Procurement'],
                  ['PO Number', poNumber],
                  ['Supplier', supplierName],
                  ['PO Status', _capitalize(poStatus)],
                  [
                    'Expected Date',
                    _formatDateValue(
                        linkedPurchaseOrder?['expectedDeliveryDate']),
                  ],
                  [
                    'Received Date',
                    _formatDateValue(linkedPurchaseOrder?['receivedDate']),
                  ],
                ]
              : [
                  ['Source', 'Manual Expense / Bill'],
                  ['Vendor', _safeText(expense.vendorName, '-')],
                  ['Contact', _safeText(expense.vendorContact, '-')],
                  ['Category', _capitalize(expense.category.name)],
                  ['Frequency', _capitalize(expense.frequency.name)],
                  ['Status', _capitalize(expense.status.name)],
                ];

          return [
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: _invoicePanel(
                    title: 'Expense Summary',
                    rows: [
                      ['Title', expense.title],
                      ['Expense ID', expense.id],
                      ['Created By', expense.createdByName],
                      ['Created At', _formatDate(expense.createdAt)],
                      ['Start Date', _formatDate(expense.startDate)],
                      ['Next Due', _formatDateNullable(expense.nextDueDate)],
                      ['Branches', expense.branchIds.join(', ')],
                    ],
                  ),
                ),
                pw.SizedBox(width: 14),
                pw.Expanded(
                  child: _invoicePanel(
                    title: isPurchaseOrderExpense
                        ? 'Procurement Source'
                        : 'Bill Source',
                    rows: sourceRows,
                  ),
                ),
              ],
            ),
            if (isPurchaseOrderExpense && !poAvailable) ...[
              pw.SizedBox(height: 12),
              _warningBox(
                'Linked PO unavailable. This invoice was generated from the expense payable record only.',
              ),
            ],
            pw.SizedBox(height: 20),
            _amountSummary(
              amount: expense.amount,
              paid: paymentTotal,
              balance: balanceDue,
            ),
            pw.SizedBox(height: 22),
            if (isPurchaseOrderExpense)
              _buildInvoiceLineTable(
                _resolvePurchaseLines(expense, linkedPurchaseOrder),
              )
            else
              _buildBillDetailTable(expense),
            pw.SizedBox(height: 22),
            _buildPaymentHistoryTable(expense.paymentHistory),
            if ((expense.description ?? '').trim().isNotEmpty) ...[
              pw.SizedBox(height: 18),
              _invoicePanel(
                title: 'Description / Notes',
                rows: [
                  ['Notes', expense.description!.trim()],
                ],
              ),
            ],
            if ((expense.extraFields['notes'] ?? '')
                .toString()
                .trim()
                .isNotEmpty) ...[
              pw.SizedBox(height: 12),
              _invoicePanel(
                title: 'Source Notes',
                rows: [
                  ['Notes', expense.extraFields['notes'].toString().trim()],
                ],
              ),
            ],
          ];
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (format) async => pdf.save(),
      name:
          '${_safeFilePart(expense.title)}_${DateFormat('yyyyMMdd').format(DateTime.now())}_invoice.pdf',
    );
  }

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
      final logoData = await rootBundle.load('assets/chowking.webp');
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
      _hasArabic = true;
    } catch (e) {
      // Fallback to standard fonts if network/loading fails
      regular = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
      _hasArabic = false;
    }

    // Summary Calculations — track paid cash outflow separately from unpaid bills
    double totalSpent = 0;
    double paidTotal = 0;
    double unpaidBillTotal = 0;
    double recurringTotal = 0;
    double oneTimeTotal = 0;
    int transactionCount = 0;
    Map<ExpenseCategory, double> categoryBreakdown = {};

    for (var e in expenses) {
      if (ExpenseService.isCancelledOrVoided(e)) continue;
      final proration =
          ExpenseService.prorationFactorForBranches(e.branchIds, branchIds);
      double spentOnThis = 0;
      if (e.paymentHistory.isNotEmpty) {
        for (var p in e.paymentHistory) {
          if (_isInRange(p.paidAt, rangeStart, rangeEnd)) {
            final amt = p.amount * proration;
            spentOnThis += amt;
            paidTotal += amt;
            transactionCount++;
          }
        }
      } else if (_isInRange(e.startDate, rangeStart, rangeEnd)) {
        final amt = e.amount * proration;
        spentOnThis += amt;
        unpaidBillTotal += amt;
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
          if (unpaidBillTotal > 0) ...[
            pw.SizedBox(height: 8),
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: pw.BoxDecoration(
                color: PdfColors.amber50,
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Text(
                'Note: Total includes QAR ${paidTotal.toStringAsFixed(2)} paid transactions and QAR ${unpaidBillTotal.toStringAsFixed(2)} unpaid recorded bills.',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey800),
              ),
            ),
          ],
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
              pw.Text('CHOWKING',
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
                pw.Text('Branch: ${_safe(branch)}',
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
            final total = breakdown.values.fold(0.0, (runningSum, val) => runningSum + val);
            final pct =
                total > 0 ? (e.value / total * 100).toStringAsFixed(1) : '0.0';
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
      if (ExpenseService.isCancelledOrVoided(e)) continue;
      final proration =
          ExpenseService.prorationFactorForBranches(e.branchIds, branchIds);
      if (e.paymentHistory.isEmpty) {
        if (_isInRange(e.startDate, rangeStart, rangeEnd)) {
          rows.add([
            df.format(e.startDate),
            _safe(e.title),
            _capitalize(e.category.name),
            _safe(e.vendorName ?? '-'),
            'QAR ${(e.amount * proration).toStringAsFixed(2)}'
          ]);
        }
        continue;
      }

      for (final p in e.paymentHistory) {
        if (!_isInRange(p.paidAt, rangeStart, rangeEnd)) continue;
        rows.add([
          df.format(p.paidAt),
          _safe(e.title),
          _capitalize(e.category.name),
          _safe(e.vendorName ?? '-'),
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

  static Future<Uint8List?> _loadLogoBytes() async {
    try {
      final logoData = await rootBundle.load('assets/chowking.webp');
      return logoData.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  static Future<_PdfFonts> _loadPdfFonts() async {
    try {
      final regular = await PdfGoogleFonts.robotoRegular();
      final bold = await PdfGoogleFonts.robotoBold();
      final arabic = await PdfGoogleFonts.notoSansArabicRegular();
      _hasArabic = true;
      return _PdfFonts(
        regular: regular,
        bold: bold,
        arabic: arabic,
      );
    } catch (_) {
      _hasArabic = false;
      return _PdfFonts(
        regular: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      );
    }
  }

  static pw.Widget _invoiceHeader({
    required Uint8List? logoBytes,
    required String title,
    required String documentNo,
  }) {
    return pw.Column(
      children: [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            if (logoBytes != null)
              pw.Image(pw.MemoryImage(logoBytes), width: 66, height: 66)
            else
              pw.Text(
                'CHOWKING',
                style: pw.TextStyle(
                  fontSize: 24,
                  fontWeight: pw.FontWeight.bold,
                  color: primaryColor,
                ),
              ),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text(
                  _safe(title),
                  style: pw.TextStyle(
                    fontSize: 21,
                    fontWeight: pw.FontWeight.bold,
                    color: primaryColor,
                  ),
                ),
                pw.SizedBox(height: 5),
                pw.Text(_safe(documentNo),
                    style: const pw.TextStyle(
                        fontSize: 10, color: PdfColors.grey700)),
                pw.Text(
                  'Generated ${DateFormat('MMM dd, yyyy HH:mm').format(DateTime.now())}',
                  style:
                      const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
                ),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 9),
        pw.Divider(color: primaryColor, thickness: 1.4),
        pw.SizedBox(height: 14),
      ],
    );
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
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Powered by QORE ERP',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
              ),
              pw.Text(
                'Page ${context.pageNumber} of ${context.pagesCount} | Generated on ${DateFormat('MMM dd, yyyy HH:mm').format(DateTime.now())}',
                style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _capitalize(String value) =>
      value.isNotEmpty ? '${value[0].toUpperCase()}${value.substring(1)}' : '';

  static bool _isPurchaseOrderExpense(ExpenseModel expense) {
    final sourceType =
        (expense.extraFields['sourceType'] ?? '').toString().toLowerCase();
    final linkedPo =
        (expense.extraFields['linkedPurchaseOrderId'] ?? '').toString().trim();
    final payableSource =
        (expense.extraFields['payableSource'] ?? '').toString().toLowerCase();
    return sourceType == 'purchase_order' ||
        linkedPo.isNotEmpty ||
        payableSource == 'procurement';
  }

  static double _paymentTotal(ExpenseModel expense) {
    return expense.paymentHistory.fold<double>(
      0.0,
      (total, payment) => total + payment.amount,
    );
  }

  static String _expenseInvoiceNumber(ExpenseModel expense) {
    final id = expense.id.trim().isEmpty
        ? DateTime.now().millisecondsSinceEpoch.toString()
        : expense.id.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    return 'EXP-INV-$id';
  }

  static pw.Widget _amountSummary({
    required double amount,
    required double paid,
    required double balance,
  }) {
    return pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Container(
        width: 250,
        padding: const pw.EdgeInsets.all(14),
        decoration: pw.BoxDecoration(
          color: PdfColors.grey50,
          borderRadius: pw.BorderRadius.circular(8),
          border: pw.Border.all(color: PdfColors.grey300),
        ),
        child: pw.Column(
          children: [
            _totalRow('Invoice Amount', 'QAR ${amount.toStringAsFixed(2)}'),
            _totalRow('Paid Amount', 'QAR ${paid.toStringAsFixed(2)}'),
            _totalRow(
              'Balance Due',
              'QAR ${balance.toStringAsFixed(2)}',
              bold: true,
            ),
          ],
        ),
      ),
    );
  }

  static pw.Widget _warningBox(String message) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        color: PdfColors.amber50,
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: PdfColors.amber300),
      ),
      child: pw.Text(
        _safe(message),
        style: const pw.TextStyle(fontSize: 9, color: PdfColors.amber900),
      ),
    );
  }

  static List<Map<String, dynamic>> _resolvePurchaseLines(
    ExpenseModel expense,
    Map<String, dynamic>? linkedPurchaseOrder,
  ) {
    final candidates = [
      linkedPurchaseOrder?['lineItems'],
      expense.extraFields['receiptLines'],
      expense.extraFields['purchaseOrderLines'],
    ];
    for (final candidate in candidates) {
      final rows = _mapList(candidate);
      if (rows.isNotEmpty) return rows;
    }
    return const <Map<String, dynamic>>[];
  }

  static pw.Widget _buildInvoiceLineTable(List<Map<String, dynamic>> rows) {
    final data = rows.map((row) {
      final qty = _firstPositiveDouble([
        row['receivedQty'],
        row['quantity'],
        row['orderedQty'],
      ]);
      final unitCost = _safeDouble(row['unitCost']);
      final total = _safeDouble(row['lineTotal']) > 0
          ? _safeDouble(row['lineTotal'])
          : qty * unitCost;
      return [
        _firstText([row['ingredientName'], row['name']], fallback: 'Item'),
        _formatQty(qty),
        _firstText([row['unit'], row['purchaseUnit']], fallback: '-'),
        'QAR ${unitCost.toStringAsFixed(2)}',
        'QAR ${total.toStringAsFixed(2)}',
      ];
    }).toList();

    return _tableSection(
      title: 'Procurement / PO Lines',
      headers: const ['Item', 'Qty', 'Unit', 'Unit Cost', 'Total'],
      data: data.isEmpty
          ? const [
              ['No linked PO lines available', '-', '-', '-', '-']
            ]
          : data,
    );
  }

  static pw.Widget _buildBillDetailTable(ExpenseModel expense) {
    return _tableSection(
      title: 'Bill Details',
      headers: const ['Description', 'Category', 'Vendor', 'Amount'],
      data: [
        [
          expense.title,
          _capitalize(expense.category.name),
          _safeText(expense.vendorName, '-'),
          'QAR ${expense.amount.toStringAsFixed(2)}',
        ],
      ],
    );
  }

  static pw.Widget _buildPaymentHistoryTable(List<ExpensePayment> payments) {
    final rows = payments
        .map((payment) => [
              _formatDate(payment.paidAt),
              payment.paidByName,
              _safeText(payment.notes, '-'),
              'QAR ${payment.amount.toStringAsFixed(2)}',
            ])
        .toList();
    return _tableSection(
      title: 'Payment History',
      headers: const ['Paid Date', 'Paid By', 'Notes', 'Amount'],
      data: rows.isEmpty
          ? const [
              ['No payments recorded', '-', '-', 'QAR 0.00']
            ]
          : rows,
    );
  }

  static pw.Widget _tableSection({
    required String title,
    required List<String> headers,
    required List<List<String>> data,
  }) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          _safe(title),
          style: pw.TextStyle(
            fontSize: 12,
            fontWeight: pw.FontWeight.bold,
            color: primaryColor,
          ),
        ),
        pw.SizedBox(height: 8),
        pw.Table.fromTextArray(
          headers: headers.map((h) => _safe(h)).toList(),
          data: data.map((row) => row.map((cell) => _safe(cell)).toList()).toList(),
          headerStyle: pw.TextStyle(
            color: PdfColors.white,
            fontWeight: pw.FontWeight.bold,
            fontSize: 9,
          ),
          headerDecoration: const pw.BoxDecoration(color: primaryColor),
          cellPadding: const pw.EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 7,
          ),
          cellStyle: const pw.TextStyle(fontSize: 8),
          oddRowDecoration: const pw.BoxDecoration(color: tableHeaderColor),
        ),
      ],
    );
  }

  static List<Map<String, dynamic>> _mapList(dynamic value) {
    if (value is! List) return const <Map<String, dynamic>>[];
    return value
        .whereType<Map>()
        .map((entry) => Map<String, dynamic>.from(entry))
        .toList();
  }

  static double _firstPositiveDouble(List<dynamic> values) {
    for (final value in values) {
      final parsed = _safeDouble(value);
      if (parsed > 0) return parsed;
    }
    return 0;
  }

  static double _safeDouble(dynamic value) {
    if (value is num && value.isFinite) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return 0;
  }

  static String _firstText(List<dynamic> values, {required String fallback}) {
    for (final value in values) {
      final clean = value?.toString().trim() ?? '';
      if (clean.isNotEmpty && clean.toLowerCase() != 'null') return clean;
    }
    return fallback;
  }

  static String _formatQty(double value) {
    if (value == value.truncateToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static String _formatDate(DateTime value) =>
      DateFormat('MMM dd, yyyy').format(value);

  static String _formatDateNullable(DateTime? value) =>
      value == null ? '-' : _formatDate(value);

  static String _formatDateValue(dynamic value) {
    final date = _dateFromValue(value);
    return date == null ? '-' : _formatDate(date);
  }

  static DateTime? _dateFromValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static pw.Widget _invoicePanel({
    required String title,
    required List<List<String>> rows,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(12),
      decoration: pw.BoxDecoration(
        color: PdfColors.grey50,
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: PdfColors.grey300),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            _safe(title),
            style: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              color: primaryColor,
              fontSize: 11,
            ),
          ),
          pw.SizedBox(height: 8),
          ...rows.map(
            (row) => pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 5),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(
                    width: 78,
                    child: pw.Text(
                      _safe(row.first),
                      style: const pw.TextStyle(
                        color: PdfColors.grey600,
                        fontSize: 8,
                      ),
                    ),
                  ),
                  pw.Expanded(
                    child: pw.Text(
                      _safe(row.length > 1 && row[1].trim().isNotEmpty ? row[1] : '-'),
                      style: pw.TextStyle(
                        fontWeight: pw.FontWeight.bold,
                        fontSize: 9,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _totalRow(String label, String value, {bool bold = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 4),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            _safe(label),
            style: pw.TextStyle(
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              fontSize: 9,
              color: PdfColors.grey700,
            ),
          ),
          pw.Text(
            _safe(value),
            style: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              fontSize: bold ? 11 : 9,
              color: bold ? primaryColor : PdfColors.black,
            ),
          ),
        ],
      ),
    );
  }

  static String _paymentInvoiceNumber(
    ExpenseModel expense,
    ExpensePayment payment,
  ) {
    final expensePart = expense.id.trim().isEmpty
        ? 'expense'
        : expense.id.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    final paymentPart = payment.id.trim().isEmpty
        ? payment.paidAt.millisecondsSinceEpoch.toString()
        : payment.id.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    return 'INV-$expensePart-$paymentPart';
  }

  static String _safeText(String? value, String fallback) {
    final clean = value?.trim() ?? '';
    return clean.isEmpty ? fallback : clean;
  }

  static String _safeFilePart(String value) {
    final clean = value
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    return clean.isEmpty ? 'expense' : clean;
  }

  static bool _isPayableExpense(ExpenseModel expense) {
    final payableStatus =
        expense.extraFields['payableStatus']?.toString().trim().toLowerCase() ??
            '';
    final sourceType =
        expense.extraFields['sourceType']?.toString().trim().toLowerCase() ??
            '';
    final payableSource =
        expense.extraFields['payableSource']?.toString().trim().toLowerCase() ??
            '';
    return payableStatus.isNotEmpty ||
        payableSource.isNotEmpty ||
        sourceType == 'payroll' ||
        sourceType == 'purchase_order' ||
        sourceType == 'direct_receive' ||
        sourceType == 'supplier_direct_receive' ||
        (expense.extraFields['linkedPayrollRunId']?.toString().isNotEmpty ??
            false) ||
        (expense.extraFields['linkedPurchaseOrderId']?.toString().isNotEmpty ??
            false);
  }

  static double _calculateBalanceDue(ExpenseModel expense) {
    final isPayable = _isPurchaseOrderExpense(expense) || _isPayableExpense(expense);
    final paymentTotal = _paymentTotal(expense);
    
    if (isPayable || !expense.isRecurring) {
      return (expense.amount - paymentTotal).clamp(0.0, double.infinity);
    }
    
    DateTime limitDate = DateTime.now();
    if (expense.nextDueDate != null) {
      if (expense.nextDueDate!.isAfter(limitDate)) {
        limitDate = expense.nextDueDate!;
      }
    } else if (expense.endDate != null) {
      limitDate = expense.endDate!;
    }
    
    DateTime cycleDate = expense.startDate;
    int cycleCount = 0;
    
    int safetyCount = 0;
    while (cycleDate.isBefore(limitDate) && safetyCount < 1000) {
      cycleCount++;
      cycleDate = ExpenseService.nextDueDateForFrequency(cycleDate, expense.frequency);
      safetyCount++;
    }
    
    final expectedAmount = cycleCount * expense.amount;
    return (expectedAmount - paymentTotal).clamp(0.0, double.infinity);
  }

  static String _safe(String? text) {
    if (text == null) return '';
    if (_hasArabic) return text;
    final buffer = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final charCode = text.codeUnitAt(i);
      if (charCode <= 127) {
        buffer.writeCharCode(charCode);
      } else {
        buffer.write('?');
      }
    }
    return buffer.toString();
  }
}

class _PdfFonts {
  final pw.Font regular;
  final pw.Font bold;
  final pw.Font? arabic;

  const _PdfFonts({
    required this.regular,
    required this.bold,
    this.arabic,
  });
}
