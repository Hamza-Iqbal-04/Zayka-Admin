import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../utils/safe_firestore_value.dart';

class SinglePurchaseOrderPdfService {
  static const _primaryColor = PdfColor.fromInt(0xFF4527A0); // Deep Purple
  static const _accentColor = PdfColor.fromInt(0xFF7E57C2);
  static const _textDark = PdfColor.fromInt(0xFF212121);
  static const _textMuted = PdfColor.fromInt(0xFF757575);
  static const _bgLight = PdfColor.fromInt(0xFFF8F9FA);
  static const _borderColor = PdfColor.fromInt(0xFFE0E0E0);

  static Future<Uint8List> generatePoPdfBytes(Map<String, dynamic> po,
      [Map<String, dynamic>? supplier]) async {
    final branchIdentity = await _loadBranchIdentity(po);
    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: pw.Font.helvetica(),
        bold: pw.Font.helveticaBold(),
      ),
    );

    final poNumber = (po['poNumber'] ?? 'DRAFT').toString();
    final supplierName = (po['supplierName'] ?? 'Unknown').toString();
    final orderDate =
        SafeFirestoreValue.timestamp(po['orderDate']) ?? DateTime.now();
    final expectedDate =
        SafeFirestoreValue.timestamp(po['expectedDeliveryDate']);
    final totalAmount = (po['totalAmount'] ?? 0.0).toDouble();
    final notes = (po['notes'] ?? '').toString();

    final lineItems = List<Map<String, dynamic>>.from(po['lineItems'] ?? []);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        header: (context) => _buildHeader(branchIdentity),
        footer: (context) => _buildFooter(context),
        build: (context) {
          return [
            pw.SizedBox(height: 20),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text('PURCHASE ORDER',
                    style: pw.TextStyle(
                        fontSize: 28,
                        fontWeight: pw.FontWeight.bold,
                        color: _primaryColor,
                        letterSpacing: 1.2)),
                pw.Container(
                    padding: const pw.EdgeInsets.symmetric(
                        horizontal: 12, vertical: 6),
                    decoration: pw.BoxDecoration(
                        color: _bgLight,
                        borderRadius: pw.BorderRadius.circular(4),
                        border: pw.Border.all(color: _borderColor)),
                    child: pw.Row(children: [
                      pw.Text('LPO NO: ',
                          style: pw.TextStyle(fontSize: 12, color: _textMuted)),
                      pw.Text(poNumber,
                          style: pw.TextStyle(
                              fontSize: 14,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.red800)),
                    ]))
              ],
            ),
            pw.SizedBox(height: 24),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                    child: _buildInfoCard(
                        'Supplier Information', supplierName, supplier, true)),
                pw.SizedBox(width: 20),
                pw.Expanded(
                    child: _buildOrderDetailsCard(
                        poNumber, orderDate, expectedDate, notes)),
              ],
            ),
            pw.SizedBox(height: 24),
            pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                    color: _bgLight,
                    borderRadius: pw.BorderRadius.circular(6),
                    border: pw.Border.all(color: _borderColor)),
                child: pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('NOTE: ',
                          style: pw.TextStyle(
                              fontSize: 10,
                              fontWeight: pw.FontWeight.bold,
                              color: _accentColor)),
                      pw.Expanded(
                          child: pw.Text(
                              'Please arrange to supply the goods/services listed below as per the agreed terms. This LPO is deemed cancelled if items are not delivered within 7 days unless specified otherwise.',
                              style: pw.TextStyle(
                                  fontSize: 10,
                                  color: _textDark,
                                  lineSpacing: 2)))
                    ])),
            pw.SizedBox(height: 20),
            _buildTable(lineItems, totalAmount),
            pw.SizedBox(height: 30),
            _buildTermsAndSignature(notes, branchIdentity),
          ];
        },
      ),
    );

    final bytes = await pdf.save();
    return Uint8List.fromList(bytes);
  }

  static Future<void> downloadPoPdf(Map<String, dynamic> po,
      [Map<String, dynamic>? supplier]) async {
    final poNumber = (po['poNumber'] ?? 'DRAFT').toString();
    final bytes = await generatePoPdfBytes(po, supplier);
    await FileSaver.instance.saveFile(
      name: 'PO_$poNumber',
      bytes: bytes,
      fileExtension: 'pdf',
      mimeType: MimeType.pdf,
    );
  }

  static Future<Uint8List?> _loadChowkingLogo() async {
    try {
      final data = await rootBundle.load('assets/chowking.webp');
      return data.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  static Future<_BranchIdentity> _loadBranchIdentity(
      Map<String, dynamic> po) async {
    final chowkingLogo = await _loadChowkingLogo();
    final branchIds = (po['branchIds'] as List? ?? const [])
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toList();
    if (branchIds.isEmpty) return _BranchIdentity.fallback(chowkingLogo);

    try {
      final snap = await FirebaseFirestore.instance
          .collection('Branch')
          .doc(branchIds.first)
          .get();
      if (!snap.exists) return _BranchIdentity.fallback(chowkingLogo);
      final data = snap.data() ?? {};
      Uint8List? logoBytes;
      final logoUrl = (data['logoUrl'] ?? '').toString().trim();
      if (logoUrl.startsWith('http')) {
        try {
          final response = await http
              .get(Uri.parse(logoUrl))
              .timeout(const Duration(seconds: 6));
          final contentType = response.headers['content-type'] ?? '';
          if (response.statusCode >= 200 &&
              response.statusCode < 300 &&
              (contentType.contains('png') ||
                  contentType.contains('jpeg') ||
                  contentType.contains('jpg') ||
                  contentType.contains('webp'))) {
            logoBytes = response.bodyBytes;
          }
        } catch (_) {}
      }
      logoBytes ??= chowkingLogo;
      final address = data['address'] as Map? ?? const {};
      final addressLine = [
        address['street'],
        address['city'],
        'Qatar',
      ]
          .map((part) => (part ?? '').toString().trim())
          .where((part) => part.isNotEmpty)
          .join(', ');
      return _BranchIdentity(
        name: (data['name'] ?? 'Chowking Restaurant').toString(),
        phone: (data['phone'] ?? '').toString(),
        email: (data['email'] ?? '').toString(),
        addressLine: addressLine.isEmpty ? 'Doha, Qatar' : addressLine,
        logoBytes: logoBytes,
      );
    } catch (_) {
      return _BranchIdentity.fallback(chowkingLogo);
    }
  }

  static pw.Widget _buildHeader(_BranchIdentity branch) {
    return pw
        .Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.center,
                    children: [
                      if (branch.logoBytes != null) ...[
                        pw.Container(
                          width: 42,
                          height: 42,
                          child: pw.Image(
                            pw.MemoryImage(branch.logoBytes!),
                            fit: pw.BoxFit.contain,
                          ),
                        ),
                        pw.SizedBox(width: 10),
                      ],
                      pw.Text(branch.name.toUpperCase(),
                          style: pw.TextStyle(
                              fontSize: 22,
                              fontWeight: pw.FontWeight.bold,
                              color: _primaryColor,
                              letterSpacing: 1.2)),
                    ],
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text('Restaurant Management & Services',
                      style: pw.TextStyle(
                          fontSize: 10,
                          color: _accentColor,
                          letterSpacing: 0.5)),
                ]),
            pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text(branch.addressLine,
                  style: pw.TextStyle(fontSize: 10, color: _textDark)),
              if (branch.phone.isNotEmpty)
                pw.Text('Tel: ${branch.phone}',
                    style: pw.TextStyle(fontSize: 10, color: _textDark)),
              if (branch.email.isNotEmpty)
                pw.Text('Email: ${branch.email}',
                    style: pw.TextStyle(fontSize: 10, color: _textDark)),
            ])
          ]),
      pw.SizedBox(height: 16),
      pw.Divider(color: _primaryColor, thickness: 2),
    ]);
  }

  static pw.Widget _buildFooter(pw.Context context) {
    return pw.Column(children: [
      pw.Divider(color: _borderColor, thickness: 1),
      pw.SizedBox(height: 8),
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
        pw.Text('Powered by QORE ERP',
            style: pw.TextStyle(fontSize: 9, color: _textMuted)),
        pw.Text('Page ${context.pageNumber} of ${context.pagesCount}',
            style: pw.TextStyle(fontSize: 9, color: _textMuted)),
      ])
    ]);
  }

  static pw.Widget _buildInfoCard(
      String title, String name, Map<String, dynamic>? data, bool isSupplier) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: _borderColor),
      ),
      child:
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: pw.BoxDecoration(
            color: _bgLight,
            borderRadius:
                const pw.BorderRadius.vertical(top: pw.Radius.circular(7)),
          ),
          child: pw.Text(title,
              style: pw.TextStyle(
                  fontSize: 11,
                  fontWeight: pw.FontWeight.bold,
                  color: _primaryColor)),
        ),
        pw.Container(
            padding: const pw.EdgeInsets.all(12),
            child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(name,
                      style: pw.TextStyle(
                          fontSize: 12,
                          fontWeight: pw.FontWeight.bold,
                          color: _textDark)),
                  pw.SizedBox(height: 8),
                  _buildInfoRow(
                      'Attn:',
                      data?['contactPerson'] ??
                          (isSupplier
                              ? 'Sales Department'
                              : 'Procurement Manager')),
                  pw.SizedBox(height: 4),
                  _buildInfoRow('Tel:', data?['phone'] ?? '+974 0000 0000'),
                  pw.SizedBox(height: 4),
                  _buildInfoRow(
                      'Email:', data?['email'] ?? 'info@supplier.com'),
                ]))
      ]),
    );
  }

  static pw.Widget _buildOrderDetailsCard(
      String no, DateTime date, DateTime? expectedDate, String notes) {
    return pw.Container(
      decoration: pw.BoxDecoration(
        borderRadius: pw.BorderRadius.circular(8),
        border: pw.Border.all(color: _borderColor),
      ),
      child:
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: pw.BoxDecoration(
            color: _primaryColor,
            borderRadius:
                const pw.BorderRadius.vertical(top: pw.Radius.circular(7)),
          ),
          child: pw.Text('Order Details',
              style: pw.TextStyle(
                  fontSize: 11,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white)),
        ),
        pw.Container(
            padding: const pw.EdgeInsets.all(12),
            child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  _buildInfoRow(
                      'Order Date:', DateFormat('dd MMM yyyy').format(date)),
                  pw.SizedBox(height: 6),
                  _buildInfoRow(
                      'Expected:',
                      expectedDate != null
                          ? DateFormat('dd MMM yyyy').format(expectedDate)
                          : 'ASAP'),
                  pw.SizedBox(height: 6),
                  _buildInfoRow('Terms:', '30 Days Net'),
                  if (notes.isNotEmpty) ...[
                    pw.SizedBox(height: 6),
                    pw.Divider(color: _borderColor, thickness: 0.5),
                    pw.SizedBox(height: 6),
                    pw.Text('Sub:',
                        style: pw.TextStyle(fontSize: 9, color: _textMuted)),
                    pw.Text(notes,
                        style: pw.TextStyle(
                            fontSize: 10,
                            fontWeight: pw.FontWeight.bold,
                            color: PdfColors.red800),
                        maxLines: 2),
                  ]
                ]))
      ]),
    );
  }

  static pw.Widget _buildInfoRow(String label, String value) {
    return pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.SizedBox(
          width: 50,
          child: pw.Text(label,
              style: pw.TextStyle(fontSize: 10, color: _textMuted))),
      pw.Expanded(
          child: pw.Text(value,
              style: pw.TextStyle(
                  fontSize: 10,
                  color: _textDark,
                  fontWeight: pw.FontWeight.bold))),
    ]);
  }

  static pw.Widget _buildTable(
      List<Map<String, dynamic>> lineItems, double totalAmount) {
    return pw.Container(
        decoration: pw.BoxDecoration(
          borderRadius: pw.BorderRadius.circular(8),
          border: pw.Border.all(color: _borderColor),
        ),
        child: pw.Column(children: [
          pw.Container(
              decoration: const pw.BoxDecoration(
                color: _bgLight,
                borderRadius:
                    pw.BorderRadius.vertical(top: pw.Radius.circular(7)),
              ),
              child: pw.Row(children: [
                _cell('S/N', width: 40, bold: true, align: pw.Alignment.center),
                _cell('Item Description', flex: 1, bold: true),
                _cell('QTY', width: 60, bold: true, align: pw.Alignment.center),
                _cell('UOM', width: 60, bold: true, align: pw.Alignment.center),
                _cell('Unit Price',
                    width: 80, bold: true, align: pw.Alignment.centerRight),
                _cell('Amount (QAR)',
                    width: 90, bold: true, align: pw.Alignment.centerRight),
              ])),
          ...List.generate(lineItems.length, (i) {
            final item = lineItems[i];
            final qty = item['orderedQty']?.toString() ?? '1';
            final price = item['unitCost']?.toString() ?? '0';
            final lineTotal = item['lineTotal']?.toString() ?? '0';
            final isLast = i == lineItems.length - 1;
            return pw.Container(
                decoration: isLast
                    ? null
                    : const pw.BoxDecoration(
                        border: pw.Border(
                            bottom: pw.BorderSide(
                                color: _borderColor, width: 0.5))),
                child: pw.Row(children: [
                  _cell('${i + 1}', width: 40, align: pw.Alignment.center),
                  _cell(item['ingredientName']?.toString() ?? '', flex: 1),
                  _cell(qty, width: 60, align: pw.Alignment.center),
                  _cell(item['unit']?.toString() ?? 'unit',
                      width: 60, align: pw.Alignment.center),
                  _cell(double.parse(price).toStringAsFixed(2),
                      width: 80, align: pw.Alignment.centerRight),
                  _cell(double.parse(lineTotal).toStringAsFixed(2),
                      width: 90, align: pw.Alignment.centerRight, bold: true),
                ]));
          }),
          pw.Container(
            height: 1.5,
            color: _primaryColor,
          ),
          pw.Container(
              padding: const pw.EdgeInsets.symmetric(vertical: 12),
              decoration: const pw.BoxDecoration(
                borderRadius:
                    pw.BorderRadius.vertical(bottom: pw.Radius.circular(7)),
                color: _bgLight,
              ),
              child: pw.Row(children: [
                pw.Expanded(
                    child: pw.Padding(
                        padding: const pw.EdgeInsets.only(left: 12),
                        child: pw.Text('TOTAL ORDER VALUE',
                            style: pw.TextStyle(
                                fontSize: 12,
                                fontWeight: pw.FontWeight.bold,
                                color: _primaryColor)))),
                pw.Container(
                    width: 120,
                    alignment: pw.Alignment.centerRight,
                    padding: const pw.EdgeInsets.only(right: 12),
                    child: pw.Text('QAR ${totalAmount.toStringAsFixed(2)}',
                        style: pw.TextStyle(
                            fontSize: 14,
                            fontWeight: pw.FontWeight.bold,
                            color: _primaryColor)))
              ]))
        ]));
  }

  static pw.Widget _cell(String text,
      {double? width,
      int? flex,
      bool bold = false,
      pw.Alignment align = pw.Alignment.centerLeft}) {
    pw.Widget contents() {
      return pw.Container(
        width: width,
        padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        alignment: align,
        child: pw.Text(text,
            style: pw.TextStyle(
                fontSize: 10,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                color: bold ? _primaryColor : _textDark)),
      );
    }

    if (flex != null) {
      return pw.Expanded(flex: flex, child: contents());
    }
    return contents();
  }

  static pw.Widget _buildTermsAndSignature(
      String notes, _BranchIdentity branch) {
    return pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      // Left Side: Terms and Details
      pw.Expanded(
          flex: 3,
          child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('DELIVERY DETAILS',
                    style: pw.TextStyle(
                        fontSize: 10,
                        fontWeight: pw.FontWeight.bold,
                        color: _primaryColor,
                        letterSpacing: 0.5)),
                pw.SizedBox(height: 6),
                pw.Text(branch.name,
                    style: pw.TextStyle(
                        fontSize: 10,
                        fontWeight: pw.FontWeight.bold,
                        color: _textDark)),
                pw.Text(branch.addressLine,
                    style: pw.TextStyle(fontSize: 10, color: _textMuted)),
                if (branch.phone.isNotEmpty)
                  pw.Text('Receiving Contact: Branch Manager (${branch.phone})',
                      style: pw.TextStyle(fontSize: 10, color: _textMuted)),
                pw.SizedBox(height: 20),
                pw.Text('TERMS & CONDITIONS',
                    style: pw.TextStyle(
                        fontSize: 10,
                        fontWeight: pw.FontWeight.bold,
                        color: _primaryColor,
                        letterSpacing: 0.5)),
                pw.SizedBox(height: 6),
                _buildBullet(
                    'All supplied items must meet health and safety standard regulations.'),
                _buildBullet(
                    'Payment strictly 30 days from date of receipt of original invoice.'),
                _buildBullet(
                    'Please confirm receipt of this order and notify delivery schedule.'),
                if (notes.isNotEmpty) ...[
                  pw.SizedBox(height: 8),
                  pw.Text('SPECIAL REMARKS:',
                      style: pw.TextStyle(
                          fontSize: 9,
                          fontWeight: pw.FontWeight.bold,
                          color: PdfColors.red800)),
                  pw.Text(notes,
                      style:
                          pw.TextStyle(fontSize: 9, color: PdfColors.red800)),
                ]
              ])),
      pw.SizedBox(width: 40),
      // Right Side: Signatures
      pw.Expanded(
          flex: 2,
          child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.SizedBox(height: 20),
                pw.Text('Authorized Signature',
                    style: pw.TextStyle(fontSize: 10, color: _textMuted)),
                pw.SizedBox(height: 50), // Signature spacing
                pw.Divider(color: _textDark, thickness: 1),
                pw.SizedBox(height: 6),
                pw.Text('Procurement Department',
                    style: pw.TextStyle(
                        fontSize: 11,
                        fontWeight: pw.FontWeight.bold,
                        color: _primaryColor)),
                pw.Text(branch.name.toUpperCase(),
                    style: pw.TextStyle(fontSize: 9, color: _textMuted)),
              ]))
    ]);
  }

  static pw.Widget _buildBullet(String text) {
    return pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 4),
        child:
            pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('- ',
              style: pw.TextStyle(
                  fontSize: 10,
                  color: _accentColor,
                  fontWeight: pw.FontWeight.bold)),
          pw.Expanded(
              child: pw.Text(text,
                  style: pw.TextStyle(
                      fontSize: 9, color: _textMuted, lineSpacing: 1.2))),
        ]));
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
