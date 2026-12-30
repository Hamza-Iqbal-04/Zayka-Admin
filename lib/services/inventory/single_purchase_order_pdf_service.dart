import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../utils/display_name_formatter.dart';
import '../../utils/safe_firestore_value.dart';

class SinglePurchaseOrderPdfService {
  static const _ink = PdfColor.fromInt(0xFF111827);
  static const _inkSoft = PdfColor.fromInt(0xFF374151);
  static const _muted = PdfColor.fromInt(0xFF6B7280);
  static const _accent = PdfColor.fromInt(0xFFB91C1C); // Chowking crimson
  static const _accentSoft = PdfColor.fromInt(0xFFFEF2F2);
  static const _surface = PdfColor.fromInt(0xFFF9FAFB);
  static const _surfaceAlt = PdfColor.fromInt(0xFFF3F4F6);
  static const _border = PdfColor.fromInt(0xFFE5E7EB);
  static const _borderStrong = PdfColor.fromInt(0xFFD1D5DB);

  /// Generates a clean, print-ready A4 Purchase Order / LPO PDF.
  ///
  /// Pass [branchOverride] (or [logoBytesOverride]) in unit tests or when the
  /// caller has already loaded the branch document from Firestore.
  static Future<Uint8List> generatePoPdfBytes(
    Map<String, dynamic> po, [
    Map<String, dynamic>? supplier,
    Map<String, dynamic>? branchOverride,
    Uint8List? logoBytesOverride,
  ]) async {
    final branch = await _loadBranchIdentity(
      po,
      branchOverride: branchOverride,
      logoBytesOverride: logoBytesOverride,
    );

    final pdf = pw.Document(
      title: 'Purchase Order ${(po['poNumber'] ?? 'DRAFT').toString()}',
      author: branch.name,
      theme: pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      ),
    );

    final poNumber = _nonEmpty(po['poNumber'], 'DRAFT');
    final supplierName =
        _nonEmpty(supplier?['companyName'], _nonEmpty(po['supplierName'], 'Supplier'));
    final orderDate =
        SafeFirestoreValue.timestamp(po['orderDate']) ?? DateTime.now();
    final expectedDate =
        SafeFirestoreValue.timestamp(po['expectedDeliveryDate']);
    final paymentTerms = _resolvePaymentTerms(po, supplier);
    final notes = (po['notes'] ?? '').toString().trim();
    final sourceRequestNumber = (po['sourceRequestNumber'] ?? '').toString().trim();
    final preparedBy = DisplayNameFormatter.preferName(
      displayName: _firstNonEmpty([
        po['approvedBy'],
        po['requestedBy'],
        po['createdBy'],
      ]),
      fallback: 'Procurement Team',
    );
    final approvedBy = DisplayNameFormatter.preferName(
      displayName: (po['approvedBy'] ?? '').toString(),
      fallback: '',
    );

    final lineItems = (po['lineItems'] as List? ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();

    final computedSubtotal = lineItems.fold<double>(0.0, (acc, item) {
      final qty = _safeDouble(item['orderedQty'], 0);
      final cost = _safeDouble(item['unitCost'], 0);
      final lineTotal = _safeDouble(item['lineTotal'], qty * cost);
      return acc + (lineTotal > 0 ? lineTotal : qty * cost);
    });
    final totalAmount = _safeDouble(po['totalAmount'], computedSubtotal);
    final effectiveTotal = totalAmount > 0 ? totalAmount : computedSubtotal;

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(30, 26, 30, 26),
        header: (context) => _buildHeader(
          branch: branch,
          poNumber: poNumber,
          orderDate: orderDate,
          isContinuation: context.pageNumber > 1,
        ),
        footer: (context) => _buildFooter(
          context: context,
          branch: branch,
          poNumber: poNumber,
        ),
        build: (context) => [
          pw.SizedBox(height: 14),
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                flex: 10,
                child: _buildSupplierCard(supplierName, supplier),
              ),
              pw.SizedBox(width: 14),
              pw.Expanded(
                flex: 10,
                child: _buildOrderDetailsCard(
                  orderDate: orderDate,
                  expectedDate: expectedDate,
                  paymentTerms: paymentTerms,
                  sourceRequestNumber: sourceRequestNumber,
                  branch: branch,
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 16),
          _buildItemsTable(lineItems),
          pw.SizedBox(height: 14),
          _buildTotalsAndNotes(
            itemCount: lineItems.length,
            totalAmount: effectiveTotal,
            notes: notes,
          ),
          pw.SizedBox(height: 16),
          _buildTerms(paymentTerms: paymentTerms),
          pw.SizedBox(height: 22),
          _buildSignatures(
            branch: branch,
            preparedBy: preparedBy,
            approvedBy: approvedBy,
            supplierName: supplierName,
          ),
        ],
      ),
    );

    return Uint8List.fromList(await pdf.save());
  }

  static Future<void> downloadPoPdf(
    Map<String, dynamic> po, [
    Map<String, dynamic>? supplier,
  ]) async {
    final poNumber = _nonEmpty(po['poNumber'], 'DRAFT');
    final bytes = await generatePoPdfBytes(po, supplier);
    await FileSaver.instance.saveFile(
      name: 'PO_$poNumber',
      bytes: bytes,
      fileExtension: 'pdf',
      mimeType: MimeType.pdf,
    );
  }

  /// Ensures WebP/non-PDF-native logo bytes are converted into PNG bytes so
  /// `pw.MemoryImage` renders them reliably on every platform.
  @visibleForTesting
  static Uint8List? normalizeLogoForPdf(Uint8List? rawBytes) {
    if (rawBytes == null || rawBytes.isEmpty) return null;
    try {
      // Detect PNG / JPEG headers directly for speed.
      final isPng = rawBytes.length > 8 &&
          rawBytes[0] == 0x89 &&
          rawBytes[1] == 0x50 &&
          rawBytes[2] == 0x4E &&
          rawBytes[3] == 0x47;
      final isJpeg = rawBytes.length > 3 &&
          rawBytes[0] == 0xFF &&
          rawBytes[1] == 0xD8 &&
          rawBytes[2] == 0xFF;
      if (isPng || isJpeg) return rawBytes;

      final decoded = img.decodeImage(rawBytes);
      if (decoded == null) return null;
      return Uint8List.fromList(img.encodePng(decoded));
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _loadChowkingLogo() async {
    try {
      final data = await rootBundle.load('assets/chowking.webp');
      return normalizeLogoForPdf(data.buffer.asUint8List());
    } catch (_) {
      return null;
    }
  }

  static Future<_BranchIdentity> _loadBranchIdentity(
    Map<String, dynamic> po, {
    Map<String, dynamic>? branchOverride,
    Uint8List? logoBytesOverride,
  }) async {
    final fallbackLogo = normalizeLogoForPdf(logoBytesOverride) ??
        await _loadChowkingLogo();

    if (branchOverride != null) {
      return _identityFromBranchMap(branchOverride, fallbackLogo);
    }

    final branchIds = (po['branchIds'] as List? ?? const [])
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toList();
    if (branchIds.isEmpty) return _BranchIdentity.fallback(fallbackLogo);

    try {
      final snap = await FirebaseFirestore.instance
          .collection('Branch')
          .doc(branchIds.first)
          .get();
      if (!snap.exists) return _BranchIdentity.fallback(fallbackLogo);
      final data = snap.data() ?? const <String, dynamic>{};

      Uint8List? logoBytes;
      final logoUrl = (data['logoUrl'] ?? '').toString().trim();
      if (logoUrl.startsWith('http')) {
        try {
          final response = await http
              .get(Uri.parse(logoUrl))
              .timeout(const Duration(seconds: 6));
          if (response.statusCode >= 200 && response.statusCode < 300) {
            logoBytes = normalizeLogoForPdf(response.bodyBytes);
          }
        } catch (_) {}
      }
      return _identityFromBranchMap(data, logoBytes ?? fallbackLogo);
    } catch (_) {
      return _BranchIdentity.fallback(fallbackLogo);
    }
  }

  static _BranchIdentity _identityFromBranchMap(
    Map<String, dynamic> data,
    Uint8List? logoBytes,
  ) {
    final rawAddress = data['address'];
    String addressLine = '';
    if (rawAddress is Map) {
      addressLine = [
        rawAddress['street'],
        rawAddress['area'],
        rawAddress['city'],
        rawAddress['country'] ?? 'Qatar',
      ]
          .map((part) => (part ?? '').toString().trim())
          .where((part) => part.isNotEmpty)
          .join(', ');
    } else if (rawAddress is String) {
      addressLine = rawAddress.trim();
    }

    final rawName = _nonEmpty(data['name'], 'Chowking Restaurant');
    final brand = (data['brand'] ?? '').toString().trim();
    final fullName = (brand.isNotEmpty &&
            !rawName.toLowerCase().contains(brand.toLowerCase()))
        ? '$brand $rawName'
        : rawName;

    return _BranchIdentity(
      name: fullName,
      phone: (data['phone'] ?? '').toString().trim(),
      email: (data['email'] ?? '').toString().trim(),
      addressLine: addressLine.isEmpty ? 'Doha, Qatar' : addressLine,
      logoBytes: logoBytes,
    );
  }

  static pw.Widget _buildHeader({
    required _BranchIdentity branch,
    required String poNumber,
    required DateTime orderDate,
    required bool isContinuation,
  }) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        // Subtle crimson top accent bar
        pw.Container(height: 3.5, width: double.infinity, color: _accent),
        pw.SizedBox(height: 10),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            // Left: Logo + Branch details
            pw.Expanded(
              flex: 12,
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  if (branch.logoBytes != null) ...[
                    pw.Container(
                      width: isContinuation ? 28 : 40,
                      height: isContinuation ? 28 : 40,
                      child: pw.Image(
                        pw.MemoryImage(branch.logoBytes!),
                        fit: pw.BoxFit.contain,
                      ),
                    ),
                    pw.SizedBox(width: 10),
                  ],
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          branch.name,
                          style: pw.TextStyle(
                            fontSize: isContinuation ? 12 : 15,
                            fontWeight: pw.FontWeight.bold,
                            color: _ink,
                          ),
                        ),
                        if (!isContinuation) ...[
                          pw.SizedBox(height: 2),
                          pw.Text(
                            branch.addressLine,
                            style: const pw.TextStyle(fontSize: 8.5, color: _muted),
                          ),
                          if (branch.phone.isNotEmpty || branch.email.isNotEmpty)
                            pw.Text(
                              [
                                if (branch.phone.isNotEmpty) 'Tel: ${branch.phone}',
                                if (branch.email.isNotEmpty) branch.email,
                              ].join('  |  '),
                              style: const pw.TextStyle(fontSize: 8.5, color: _muted),
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(width: 14),
            // Right: Document title + LPO badge
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text(
                  'PURCHASE ORDER',
                  style: pw.TextStyle(
                    fontSize: isContinuation ? 12 : 17,
                    fontWeight: pw.FontWeight.bold,
                    color: _ink,
                    letterSpacing: 0.8,
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                  decoration: pw.BoxDecoration(
                    color: _accentSoft,
                    borderRadius: pw.BorderRadius.circular(3),
                    border: pw.Border.all(color: _accent, width: 0.6),
                  ),
                  child: pw.Text(
                    'LPO: $poNumber',
                    style: pw.TextStyle(
                      fontSize: 9.5,
                      fontWeight: pw.FontWeight.bold,
                      color: _accent,
                    ),
                  ),
                ),
                if (!isContinuation) ...[
                  pw.SizedBox(height: 3),
                  pw.Text(
                    'Date: ${DateFormat('dd MMM yyyy').format(orderDate)}',
                    style: const pw.TextStyle(fontSize: 8.5, color: _muted),
                  ),
                ],
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 10),
        pw.Container(height: 0.8, width: double.infinity, color: _borderStrong),
      ],
    );
  }

  static pw.Widget _buildFooter({
    required pw.Context context,
    required _BranchIdentity branch,
    required String poNumber,
  }) {
    return pw.Column(
      children: [
        pw.Container(height: 0.6, width: double.infinity, color: _border),
        pw.SizedBox(height: 6),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              '${branch.name}  |  LPO $poNumber',
              style: const pw.TextStyle(fontSize: 8, color: _muted),
            ),
            pw.Text(
              'Powered by Qore ERP',
              style: const pw.TextStyle(fontSize: 8, color: _muted),
            ),
            pw.Text(
              'Page ${context.pageNumber} of ${context.pagesCount}',
              style: pw.TextStyle(
                fontSize: 8,
                fontWeight: pw.FontWeight.bold,
                color: _inkSoft,
              ),
            ),
          ],
        ),
      ],
    );
  }

  static pw.Widget _buildSupplierCard(
    String supplierName,
    Map<String, dynamic>? supplier,
  ) {
    final contact = (supplier?['contactPerson'] ?? '').toString().trim();
    final phone = (supplier?['phone'] ?? '').toString().trim();
    final email = (supplier?['email'] ?? '').toString().trim();
    final address = (supplier?['address'] ?? '').toString().trim();

    return pw.Container(
      decoration: pw.BoxDecoration(
        color: _surface,
        borderRadius: pw.BorderRadius.circular(4),
        border: pw.Border.all(color: _border, width: 0.7),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          _cardHeader('VENDOR / SUPPLIER'),
          pw.Padding(
            padding: const pw.EdgeInsets.all(10),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  supplierName,
                  style: pw.TextStyle(
                    fontSize: 11,
                    fontWeight: pw.FontWeight.bold,
                    color: _ink,
                  ),
                ),
                pw.SizedBox(height: 5),
                if (contact.isNotEmpty) _metaLine('Attn', contact),
                if (phone.isNotEmpty) _metaLine('Phone', phone),
                if (email.isNotEmpty) _metaLine('Email', email),
                if (address.isNotEmpty) _metaLine('Address', address),
                if (contact.isEmpty &&
                    phone.isEmpty &&
                    email.isEmpty &&
                    address.isEmpty)
                  pw.Text(
                    'Details on file',
                    style: const pw.TextStyle(fontSize: 8.5, color: _muted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildOrderDetailsCard({
    required DateTime orderDate,
    required DateTime? expectedDate,
    required String paymentTerms,
    required String sourceRequestNumber,
    required _BranchIdentity branch,
  }) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        color: _surface,
        borderRadius: pw.BorderRadius.circular(4),
        border: pw.Border.all(color: _border, width: 0.7),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          _cardHeader('ORDER & DELIVERY'),
          pw.Padding(
            padding: const pw.EdgeInsets.all(10),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                _metaLine('Order Date', DateFormat('dd MMM yyyy').format(orderDate)),
                _metaLine(
                  'Delivery By',
                  expectedDate != null
                      ? DateFormat('dd MMM yyyy').format(expectedDate)
                      : 'ASAP / Confirm ETA',
                ),
                _metaLine('Terms', paymentTerms),
                if (sourceRequestNumber.isNotEmpty)
                  _metaLine('PR Ref', sourceRequestNumber),
                _metaLine('Deliver To', branch.name),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _cardHeader(String label) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: const pw.BoxDecoration(
        color: _surfaceAlt,
        border: pw.Border(bottom: pw.BorderSide(color: _border, width: 0.7)),
      ),
      child: pw.Text(
        label,
        style: pw.TextStyle(
          fontSize: 7.5,
          fontWeight: pw.FontWeight.bold,
          color: _inkSoft,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  static pw.Widget _metaLine(String label, String value) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 3),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.SizedBox(
            width: 58,
            child: pw.Text(
              label,
              style: const pw.TextStyle(fontSize: 8.5, color: _muted),
            ),
          ),
          pw.Expanded(
            child: pw.Text(
              value,
              style: pw.TextStyle(
                fontSize: 8.5,
                fontWeight: pw.FontWeight.bold,
                color: _ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildItemsTable(List<Map<String, dynamic>> lineItems) {
    final headers = ['#', 'Item Description', 'Qty', 'Unit', 'Unit Price', 'Amount (QAR)'];

    return pw.Table(
      border: pw.TableBorder(
        top: const pw.BorderSide(color: _ink, width: 0.8),
        bottom: const pw.BorderSide(color: _ink, width: 0.8),
        left: const pw.BorderSide(color: _border, width: 0.6),
        right: const pw.BorderSide(color: _border, width: 0.6),
        horizontalInside: const pw.BorderSide(color: _border, width: 0.5),
      ),
      columnWidths: {
        0: const pw.FixedColumnWidth(26),
        1: const pw.FlexColumnWidth(4),
        2: const pw.FixedColumnWidth(48),
        3: const pw.FixedColumnWidth(54),
        4: const pw.FixedColumnWidth(72),
        5: const pw.FixedColumnWidth(82),
      },
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: _ink),
          children: List.generate(headers.length, (idx) {
            final align = idx == 0
                ? pw.Alignment.center
                : (idx == 2 || idx >= 4)
                    ? pw.Alignment.centerRight
                    : pw.Alignment.centerLeft;
            return pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 7),
              alignment: align,
              child: pw.Text(
                headers[idx].toUpperCase(),
                style: pw.TextStyle(
                  fontSize: 7.5,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                  letterSpacing: 0.4,
                ),
              ),
            );
          }),
        ),
        ...List.generate(lineItems.length, (i) {
          final item = lineItems[i];
          final name = _nonEmpty(item['ingredientName'], 'Item ${i + 1}');
          final qty = _safeDouble(item['orderedQty'], 0);
          final unit = _nonEmpty(item['unit'], 'unit');
          final unitCost = _safeDouble(item['unitCost'], 0);
          final lineTotal = _safeDouble(item['lineTotal'], qty * unitCost);
          final isEven = i % 2 == 1;

          return pw.TableRow(
            decoration: pw.BoxDecoration(color: isEven ? _surface : PdfColors.white),
            children: [
              _tableCell('${i + 1}', align: pw.Alignment.center, color: _muted),
              _tableCell(name, bold: true),
              _tableCell(_formatQty(qty), align: pw.Alignment.centerRight),
              _tableCell(unit, color: _inkSoft),
              _tableCell(_formatMoney(unitCost), align: pw.Alignment.centerRight),
              _tableCell(
                _formatMoney(lineTotal),
                align: pw.Alignment.centerRight,
                bold: true,
              ),
            ],
          );
        }),
      ],
    );
  }

  static pw.Widget _tableCell(
    String text, {
    pw.Alignment align = pw.Alignment.centerLeft,
    bool bold = false,
    PdfColor color = _ink,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 6.5),
      alignment: align,
      child: pw.Text(
        text,
        style: pw.TextStyle(
          fontSize: 8.8,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          color: color,
        ),
      ),
    );
  }

  static pw.Widget _buildTotalsAndNotes({
    required int itemCount,
    required double totalAmount,
    required String notes,
  }) {
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        // Left: Order remarks (shown only once!)
        pw.Expanded(
          flex: 12,
          child: notes.isEmpty
              ? pw.Container(
                  padding: const pw.EdgeInsets.all(9),
                  decoration: pw.BoxDecoration(
                    color: _surface,
                    borderRadius: pw.BorderRadius.circular(4),
                    border: pw.Border.all(color: _border, width: 0.6),
                  ),
                  child: pw.Text(
                    'Please confirm receipt of this Purchase Order and share your confirmed delivery schedule.',
                    style: const pw.TextStyle(fontSize: 8.5, color: _inkSoft, lineSpacing: 1.4),
                  ),
                )
              : pw.Container(
                  padding: const pw.EdgeInsets.all(9),
                  decoration: const pw.BoxDecoration(
                    color: _surface,
                    border: pw.Border(
                      left: pw.BorderSide(color: _accent, width: 2.5),
                      top: pw.BorderSide(color: _border, width: 0.6),
                      right: pw.BorderSide(color: _border, width: 0.6),
                      bottom: pw.BorderSide(color: _border, width: 0.6),
                    ),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'ORDER NOTES',
                        style: pw.TextStyle(
                          fontSize: 7.5,
                          fontWeight: pw.FontWeight.bold,
                          color: _accent,
                          letterSpacing: 0.6,
                        ),
                      ),
                      pw.SizedBox(height: 3),
                      pw.Text(
                        notes,
                        style: const pw.TextStyle(
                          fontSize: 8.5,
                          color: _ink,
                          lineSpacing: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        pw.SizedBox(width: 18),
        // Right: Totals summary box
        pw.Expanded(
          flex: 8,
          child: pw.Container(
            decoration: pw.BoxDecoration(
              borderRadius: pw.BorderRadius.circular(4),
              border: pw.Border.all(color: _borderStrong, width: 0.7),
            ),
            child: pw.Column(
              children: [
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('Line Items',
                          style: const pw.TextStyle(fontSize: 8.5, color: _muted)),
                      pw.Text('$itemCount',
                          style: pw.TextStyle(
                              fontSize: 8.5,
                              fontWeight: pw.FontWeight.bold,
                              color: _ink)),
                    ],
                  ),
                ),
                pw.Container(height: 0.5, color: _border),
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('Subtotal',
                          style: const pw.TextStyle(fontSize: 8.5, color: _muted)),
                      pw.Text('QAR ${_formatMoney(totalAmount)}',
                          style: pw.TextStyle(
                              fontSize: 8.5,
                              fontWeight: pw.FontWeight.bold,
                              color: _ink)),
                    ],
                  ),
                ),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: const pw.BoxDecoration(
                    color: _ink,
                    borderRadius:
                        pw.BorderRadius.vertical(bottom: pw.Radius.circular(3)),
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'TOTAL',
                        style: pw.TextStyle(
                          fontSize: 9.5,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.white,
                          letterSpacing: 0.6,
                        ),
                      ),
                      pw.Text(
                        'QAR ${_formatMoney(totalAmount)}',
                        style: pw.TextStyle(
                          fontSize: 11.5,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static pw.Widget _buildTerms({required String paymentTerms}) {
    final bullets = <String>[
      'Please quote the LPO number on all delivery notes and tax invoices.',
      'Goods must meet agreed specifications, shelf-life, and Qatar food safety standards.',
      'Payment terms: $paymentTerms from receipt of complete delivery and original invoice.',
      'Notify the branch before dispatch if any item is out of stock or delayed.',
    ];

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          'TERMS & CONDITIONS',
          style: pw.TextStyle(
            fontSize: 7.8,
            fontWeight: pw.FontWeight.bold,
            color: _inkSoft,
            letterSpacing: 0.7,
          ),
        ),
        pw.SizedBox(height: 4),
        ...bullets.map(
          (line) => pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 3),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Container(
                  width: 3.5,
                  height: 3.5,
                  margin: const pw.EdgeInsets.only(top: 3, right: 6),
                  decoration: const pw.BoxDecoration(
                    color: _accent,
                    shape: pw.BoxShape.circle,
                  ),
                ),
                pw.Expanded(
                  child: pw.Text(
                    line,
                    style: const pw.TextStyle(fontSize: 8, color: _muted),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static pw.Widget _buildSignatures({
    required _BranchIdentity branch,
    required String preparedBy,
    required String approvedBy,
    required String supplierName,
  }) {
    final issuedLabel = approvedBy.isNotEmpty ? approvedBy : preparedBy;
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Expanded(
          child: _signatureBox(
            title: 'AUTHORIZED BY (${branch.name})',
            name: issuedLabel,
            roleHint: approvedBy.isNotEmpty ? 'Approved & Issued' : 'Prepared By',
          ),
        ),
        pw.SizedBox(width: 24),
        pw.Expanded(
          child: _signatureBox(
            title: 'ACCEPTED BY ($supplierName)',
            name: 'Name / Stamp / Date',
            roleHint: 'Supplier Confirmation',
          ),
        ),
      ],
    );
  }

  static pw.Widget _signatureBox({
    required String title,
    required String name,
    required String roleHint,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        borderRadius: pw.BorderRadius.circular(4),
        border: pw.Border.all(color: _border, width: 0.7),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            title.toUpperCase(),
            maxLines: 1,
            style: pw.TextStyle(
              fontSize: 7,
              fontWeight: pw.FontWeight.bold,
              color: _muted,
              letterSpacing: 0.5,
            ),
          ),
          pw.SizedBox(height: 28),
          pw.Container(height: 0.7, color: _inkSoft),
          pw.SizedBox(height: 4),
          pw.Text(
            name,
            style: pw.TextStyle(
              fontSize: 8.5,
              fontWeight: pw.FontWeight.bold,
              color: _ink,
            ),
          ),
          pw.Text(
            roleHint,
            style: const pw.TextStyle(fontSize: 7.5, color: _muted),
          ),
        ],
      ),
    );
  }

  static String _resolvePaymentTerms(
    Map<String, dynamic> po,
    Map<String, dynamic>? supplier,
  ) {
    final poTerms = (po['paymentTerms'] ?? '').toString().trim();
    if (poTerms.isNotEmpty) return poTerms;
    final supTerms = (supplier?['paymentTerms'] ?? '').toString().trim();
    if (supTerms.isNotEmpty) return supTerms;
    return 'Net 30';
  }

  static String _nonEmpty(dynamic raw, String fallback) {
    final v = (raw ?? '').toString().trim();
    return v.isEmpty ? fallback : v;
  }

  static String _firstNonEmpty(List<dynamic> values) {
    for (final raw in values) {
      final v = (raw ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static double _safeDouble(dynamic value, double fallback) {
    if (value is num && value.isFinite) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return fallback;
  }

  static String _formatMoney(double value) =>
      NumberFormat('#,##0.00').format(value);

  static String _formatQty(double value) {
    if (value == value.truncateToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  }
}

class _BranchIdentity {
  final String name;
  final String phone;
  final String email;
  final String addressLine;
  final Uint8List? logoBytes;

  const _BranchIdentity({
    required this.name,
    required this.phone,
    required this.email,
    required this.addressLine,
    this.logoBytes,
  });

  factory _BranchIdentity.fallback([Uint8List? logoBytes]) => _BranchIdentity(
        name: 'Chowking Restaurant',
        phone: '',
        email: '',
        addressLine: 'Doha, Qatar',
        logoBytes: logoBytes,
      );
}
