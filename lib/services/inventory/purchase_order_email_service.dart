import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:intl/intl.dart';

import '../../Models/inventory/purchase_order.dart';
import '../../Models/inventory/supplier.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../utils/currency_formatter.dart';
import 'single_purchase_order_pdf_service.dart';

class PurchaseOrderEmailRequest {
  final String id;
  final String poId;
  final String poNumber;
  final String to;
  final String subject;
  final String htmlPreview;
  final String status;
  final String requestedByName;
  final String requestedByEmail;
  final String reviewedByName;
  final String rejectionReason;
  final String mailDocumentId;
  final List<String> attachmentUrls;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? sentAt;
  final DateTime? rejectedAt;

  const PurchaseOrderEmailRequest({
    required this.id,
    required this.poId,
    required this.poNumber,
    required this.to,
    required this.subject,
    required this.htmlPreview,
    required this.status,
    required this.requestedByName,
    required this.requestedByEmail,
    required this.reviewedByName,
    required this.rejectionReason,
    required this.mailDocumentId,
    required this.attachmentUrls,
    this.createdAt,
    this.updatedAt,
    this.sentAt,
    this.rejectedAt,
  });

  bool get isPending => status == PurchaseOrderEmailService.statusPending;
  bool get isSent => status == PurchaseOrderEmailService.statusSent;
  bool get isRejected => status == PurchaseOrderEmailService.statusRejected;

  factory PurchaseOrderEmailRequest.fromDoc(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data() ?? const <String, dynamic>{};
    return PurchaseOrderEmailRequest(
      id: doc.id,
      poId: (data['poId'] ?? '').toString(),
      poNumber: (data['poNumber'] ?? '').toString(),
      to: (data['to'] ?? '').toString(),
      subject: (data['subject'] ?? '').toString(),
      htmlPreview: (data['htmlPreview'] ?? '').toString(),
      status: (data['status'] ?? '').toString(),
      requestedByName: (data['requestedByName'] ?? '').toString(),
      requestedByEmail: (data['requestedByEmail'] ?? '').toString(),
      reviewedByName: (data['reviewedByName'] ?? '').toString(),
      rejectionReason: (data['rejectionReason'] ?? '').toString(),
      mailDocumentId: (data['mailDocumentId'] ?? '').toString(),
      attachmentUrls: (data['attachmentUrls'] as List? ?? const [])
          .map((url) => url.toString())
          .where((url) => url.isNotEmpty)
          .toList(),
      createdAt: _dateValue(data['createdAt']),
      updatedAt: _dateValue(data['updatedAt']),
      sentAt: _dateValue(data['sentAt']),
      rejectedAt: _dateValue(data['rejectedAt']),
    );
  }

  static DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }
}

class PurchaseOrderEmailResult {
  final String requestId;
  final String status;
  final String? mailDocumentId;

  const PurchaseOrderEmailResult({
    required this.requestId,
    required this.status,
    this.mailDocumentId,
  });
}

class PurchaseOrderEmailService {
  static const String statusPending = 'pending_approval';
  static const String statusSent = 'sent';
  static const String statusRejected = 'rejected';
  static const String statusCancelled = 'cancelled';

  static final RegExp _emailPattern = RegExp(
    r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
    caseSensitive: false,
  );

  final FirebaseFirestore _db;
  final FirebaseStorage _storage;
  final FirebaseFunctions _functions;

  PurchaseOrderEmailService({
    FirebaseFirestore? firestore,
    FirebaseStorage? storage,
    FirebaseFunctions? functions,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _storage = storage ?? FirebaseStorage.instance,
        _functions = functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  CollectionReference<Map<String, dynamic>> get _requests =>
      _db.collection('po_email_requests');

  CollectionReference<Map<String, dynamic>> get _suppliers =>
      _db.collection(AppConstants.collectionSuppliers);

  Future<PurchaseOrderEmailResult> sendOrRequestPoEmail({
    required PurchaseOrder order,
    required String to,
    required bool includePdf,
    required UserScopeService scope,
  }) async {
    _assertCanAccessOrder(order, scope);
    final recipient = _normalizeEmail(to);
    if (!_emailPattern.hasMatch(recipient)) {
      throw Exception('Please enter a valid supplier email address.');
    }

    final supplier = await loadSupplierForOrder(order);
    final branchInfo = await _loadBranchInfoForOrder(order);
    final requestRef = _requests.doc();
    final attachments = <Map<String, dynamic>>[];
    final attachmentUrls = <String>[];

    if (includePdf) {
      final upload = await _uploadPurchaseOrderPdf(
        order: order,
        supplier: supplier,
        requestId: requestRef.id,
        branchData: branchInfo.rawData,
      );
      attachmentUrls.add(upload.url);
      attachments.add({
        'filename': upload.fileName,
        'path': upload.url,
        'contentType': 'application/pdf',
      });
    }

    final actorName = _actorName(scope);
    final subject = _subjectFor(order);
    final html = buildEmailHtml(
      order: order,
      supplier: supplier,
      branchName: branchInfo.displayName,
      branchAddress: branchInfo.addressLine,
      branchPhone: branchInfo.phone,
      branchEmail: branchInfo.email,
      preparedByName: actorName,
      includePdf: includePdf,
    );
    final text = buildEmailText(
      order: order,
      supplier: supplier,
      branchName: branchInfo.displayName,
      branchAddress: branchInfo.addressLine,
      branchPhone: branchInfo.phone,
      preparedByName: actorName,
      includePdf: includePdf,
    );
    final mailPayload = <String, dynamic>{
      'to': recipient,
      if (order.branchIds.isNotEmpty) 'branchIds': order.branchIds,
      if (branchInfo.displayName.isNotEmpty) 'branchName': branchInfo.displayName,
      if (scope.userEmail.trim().isNotEmpty) 'replyTo': scope.userEmail.trim(),
      if (scope.userEmail.trim().isNotEmpty)
        'requestedByEmail': scope.userEmail.trim(),
      'message': {
        'subject': subject,
        'html': html,
        'text': text,
        if (attachments.isNotEmpty) 'attachments': attachments,
      },
    };

    final directSend = canSendDirectly(scope);
    final baseRequest = <String, dynamic>{
      'poId': order.id,
      'poNumber': order.poNumber,
      'branchIds': order.branchIds,
      'supplierId': order.supplierId,
      'supplierName': order.supplierName,
      'to': recipient,
      'subject': subject,
      'htmlPreview': html,
      'textPreview': text,
      'mailPayload': mailPayload,
      'attachmentUrls': attachmentUrls,
      'attachments': attachments,
      'includePdf': includePdf,
      'requestedById': scope.userIdentifier,
      'requestedByUid': scope.userIdentifier,
      'requestedByName': _actorName(scope),
      'requestedByEmail': scope.userEmail,
    };

    final callable = _functions.httpsCallable('poSendOrRequestEmail');
    final response = await callable.call(baseRequest);
    final result = _functionMap(response.data);
    return PurchaseOrderEmailResult(
      requestId: (result['requestId'] ?? requestRef.id).toString(),
      status: (result['status'] ?? (directSend ? statusSent : statusPending))
          .toString(),
      mailDocumentId: result['mailDocumentId']?.toString(),
    );
  }

  Map<String, dynamic> _functionMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return const <String, dynamic>{};
  }

  Future<void> approveEmailRequest(
    String requestId,
    UserScopeService scope,
  ) async {
    final callable = _functions.httpsCallable('poApproveEmailRequest');
    await callable.call({'requestId': requestId});
  }

  Future<void> rejectEmailRequest(
    String requestId,
    String reason,
    UserScopeService scope,
  ) async {
    final callable = _functions.httpsCallable('poRejectEmailRequest');
    await callable.call({'requestId': requestId, 'reason': reason.trim()});
  }

  Stream<List<PurchaseOrderEmailRequest>> streamEmailsForPo(String poId) {
    if (poId.trim().isEmpty) return Stream.value(const []);
    return _requests.where('poId', isEqualTo: poId).snapshots().map((snap) {
      final rows = snap.docs.map(PurchaseOrderEmailRequest.fromDoc).toList();
      rows.sort((a, b) => _sortDate(b).compareTo(_sortDate(a)));
      return rows;
    });
  }

  Stream<List<PurchaseOrderEmailRequest>> streamEmailRequests({
    String? status,
  }) {
    Query<Map<String, dynamic>> query = _requests;
    if (status != null && status.trim().isNotEmpty) {
      query = query.where('status', isEqualTo: status.trim());
    }
    return query.snapshots().map((snap) {
      final rows = snap.docs.map(PurchaseOrderEmailRequest.fromDoc).toList();
      rows.sort((a, b) => _sortDate(b).compareTo(_sortDate(a)));
      return rows;
    });
  }

  Future<Supplier?> loadSupplierForOrder(PurchaseOrder order) async {
    final supplierId = order.supplierId.trim();
    if (supplierId.isEmpty || supplierId == 'multiple_vendors') return null;
    final snap = await _suppliers.doc(supplierId).get();
    if (!snap.exists) return null;
    return Supplier.fromMap(snap.id, snap.data() ?? const <String, dynamic>{});
  }

  Future<_PoBranchInfo> _loadBranchInfoForOrder(PurchaseOrder order) async {
    final branchId = order.branchIds
        .map((id) => id.trim())
        .firstWhere((id) => id.isNotEmpty, orElse: () => '');
    if (branchId.isEmpty) return const _PoBranchInfo();
    try {
      final snap = await _db.collection('Branch').doc(branchId).get();
      if (!snap.exists) return const _PoBranchInfo();
      final data = snap.data() ?? const <String, dynamic>{};
      final rawName = (data['name'] ?? '').toString().trim();
      final brand = (data['brand'] ?? '').toString().trim();
      final displayName = (brand.isNotEmpty &&
              rawName.isNotEmpty &&
              !rawName.toLowerCase().contains(brand.toLowerCase()))
          ? '$brand $rawName'
          : (rawName.isNotEmpty ? rawName : 'Chowking Restaurant');
      final rawAddress = data['address'];
      String addressLine = '';
      if (rawAddress is Map) {
        addressLine = [
          rawAddress['street'],
          rawAddress['area'],
          rawAddress['city'],
          rawAddress['country'] ?? 'Qatar',
        ]
            .map((p) => (p ?? '').toString().trim())
            .where((p) => p.isNotEmpty)
            .join(', ');
      } else if (rawAddress is String) {
        addressLine = rawAddress.trim();
      }
      return _PoBranchInfo(
        displayName: displayName,
        addressLine: addressLine,
        phone: (data['phone'] ?? '').toString().trim(),
        email: (data['email'] ?? '').toString().trim(),
        rawData: data,
      );
    } catch (_) {
      return const _PoBranchInfo();
    }
  }

  String buildEmailHtml({
    required PurchaseOrder order,
    Supplier? supplier,
    String branchName = 'Chowking Restaurant',
    String branchAddress = '',
    String branchPhone = '',
    String branchEmail = '',
    String preparedByName = '',
    bool includePdf = true,
  }) =>
      renderEmailHtml(
        order: order,
        supplier: supplier,
        branchName: branchName,
        branchAddress: branchAddress,
        branchPhone: branchPhone,
        branchEmail: branchEmail,
        preparedByName: preparedByName,
        includePdf: includePdf,
      );

  static String renderEmailHtml({
    required PurchaseOrder order,
    Supplier? supplier,
    String branchName = 'Chowking Restaurant',
    String branchAddress = '',
    String branchPhone = '',
    String branchEmail = '',
    String preparedByName = '',
    bool includePdf = true,
  }) {
    final poNumber =
        _escapeStatic(order.poNumber.isEmpty ? 'Purchase Order' : order.poNumber);
    final supplierCompany = supplier?.companyName.trim().isNotEmpty == true
        ? supplier!.companyName.trim()
        : (order.supplierName.trim().isNotEmpty
            ? order.supplierName.trim()
            : 'Supplier');
    final greetingName = supplier?.contactPerson.trim().isNotEmpty == true
        ? supplier!.contactPerson.trim()
        : supplierCompany;
    final cleanBranch = branchName.trim().isEmpty
        ? 'Chowking Restaurant'
        : branchName.trim();
    final orderDate = DateFormat('dd MMM yyyy').format(order.orderDate);
    final expected = order.expectedDeliveryDate == null
        ? 'ASAP / Confirm ETA'
        : DateFormat('dd MMM yyyy').format(order.expectedDeliveryDate!);
    final paymentTerms = order.paymentTerms.trim().isNotEmpty
        ? order.paymentTerms.trim()
        : (supplier?.paymentTerms.trim().isNotEmpty == true
            ? supplier!.paymentTerms.trim()
            : 'Net 30');
    final notesText = order.notes.trim();
    final contactBits = <String>[
      if (branchAddress.trim().isNotEmpty) _escapeStatic(branchAddress.trim()),
      if (branchPhone.trim().isNotEmpty) 'Tel: ${_escapeStatic(branchPhone.trim())}',
      if (branchEmail.trim().isNotEmpty) _escapeStatic(branchEmail.trim()),
    ].join(' &nbsp;&bull;&nbsp; ');

    final rows = List.generate(order.lineItems.length, (i) {
      final item = order.lineItems[i];
      final bg = i % 2 == 1 ? '#FAFAFA' : '#FFFFFF';
      return '''
        <tr style="background:$bg;">
          <td style="padding:11px 10px;border-bottom:1px solid #E5E7EB;font-size:13px;color:#6B7280;text-align:center;vertical-align:top;">${i + 1}</td>
          <td style="padding:11px 10px;border-bottom:1px solid #E5E7EB;font-size:13px;font-weight:600;color:#111827;vertical-align:top;">${_escapeStatic(item.ingredientName)}</td>
          <td style="padding:11px 10px;border-bottom:1px solid #E5E7EB;font-size:13px;color:#111827;text-align:right;white-space:nowrap;vertical-align:top;">${_formatQtyStatic(item.orderedQty)}</td>
          <td style="padding:11px 10px;border-bottom:1px solid #E5E7EB;font-size:13px;color:#4B5563;vertical-align:top;">${_escapeStatic(item.unit)}</td>
          <td style="padding:11px 10px;border-bottom:1px solid #E5E7EB;font-size:13px;color:#374151;text-align:right;white-space:nowrap;vertical-align:top;">${CurrencyFormatter.format(item.unitCost)}</td>
          <td style="padding:11px 10px;border-bottom:1px solid #E5E7EB;font-size:13px;font-weight:700;color:#111827;text-align:right;white-space:nowrap;vertical-align:top;">${CurrencyFormatter.format(item.lineTotal)}</td>
        </tr>
      ''';
    }).join();

    final notesBlock = notesText.isEmpty
        ? ''
        : '''
      <tr>
        <td style="padding:0 28px 20px 28px;">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;background:#F9FAFB;border:1px solid #E5E7EB;border-left:3px solid #B91C1C;">
            <tr>
              <td style="padding:12px 14px;font-size:13px;line-height:1.5;color:#1F2937;">
                <div style="font-size:11px;font-weight:700;letter-spacing:0.6px;text-transform:uppercase;color:#B91C1C;margin-bottom:4px;">Order Notes</div>
                ${_escapeStatic(notesText).replaceAll('\n', '<br>')}
              </td>
            </tr>
          </table>
        </td>
      </tr>
    ''';

    final pdfHint = includePdf
        ? 'Please find attached Purchase Order <strong>$poNumber</strong> (${order.lineItems.length} item(s)) from ${_escapeStatic(cleanBranch)}.'
        : 'Please arrange supply for the purchase order below.';

    final itemCountText = '${order.lineItems.length} item(s)';
    final totalFormatted = CurrencyFormatter.format(order.totalAmount);

    final mainBodySection = includePdf
        ? '''
            <!-- Compact summary strip (full line items are in the attached PDF) -->
            <tr>
              <td style="padding:4px 28px 20px 28px;">
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;background:#F9FAFB;border:1px solid #E5E7EB;border-radius:6px;">
                  <tr>
                    <td width="26%" style="padding:12px 14px;border-right:1px solid #E5E7EB;vertical-align:top;">
                      <div style="font-size:10px;font-weight:700;letter-spacing:0.7px;text-transform:uppercase;color:#6B7280;">PO Number</div>
                      <div style="margin-top:4px;font-size:13px;font-weight:700;color:#111827;">$poNumber</div>
                    </td>
                    <td width="26%" style="padding:12px 14px;border-right:1px solid #E5E7EB;vertical-align:top;">
                      <div style="font-size:10px;font-weight:700;letter-spacing:0.7px;text-transform:uppercase;color:#6B7280;">Expected Delivery</div>
                      <div style="margin-top:4px;font-size:13px;font-weight:700;color:#111827;">${_escapeStatic(expected)}</div>
                    </td>
                    <td width="22%" style="padding:12px 14px;border-right:1px solid #E5E7EB;vertical-align:top;">
                      <div style="font-size:10px;font-weight:700;letter-spacing:0.7px;text-transform:uppercase;color:#6B7280;">Payment Terms</div>
                      <div style="margin-top:4px;font-size:13px;font-weight:700;color:#111827;">${_escapeStatic(paymentTerms)}</div>
                    </td>
                    <td width="26%" style="padding:12px 14px;vertical-align:top;">
                      <div style="font-size:10px;font-weight:700;letter-spacing:0.7px;text-transform:uppercase;color:#6B7280;">Order Total</div>
                      <div style="margin-top:4px;font-size:13px;font-weight:800;color:#B91C1C;">$totalFormatted</div>
                    </td>
                  </tr>
                </table>
              </td>
            </tr>
        '''
        : '''
            <!-- Summary metadata strip -->
            <tr>
              <td style="padding:4px 28px 20px 28px;">
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;background:#F9FAFB;border:1px solid #E5E7EB;border-radius:6px;">
                  <tr>
                    <td width="34%" style="padding:12px 14px;border-right:1px solid #E5E7EB;vertical-align:top;">
                      <div style="font-size:10px;font-weight:700;letter-spacing:0.7px;text-transform:uppercase;color:#6B7280;">Supplier</div>
                      <div style="margin-top:4px;font-size:13px;font-weight:700;color:#111827;">${_escapeStatic(supplierCompany)}</div>
                    </td>
                    <td width="33%" style="padding:12px 14px;border-right:1px solid #E5E7EB;vertical-align:top;">
                      <div style="font-size:10px;font-weight:700;letter-spacing:0.7px;text-transform:uppercase;color:#6B7280;">Expected Delivery</div>
                      <div style="margin-top:4px;font-size:13px;font-weight:700;color:#111827;">${_escapeStatic(expected)}</div>
                    </td>
                    <td width="33%" style="padding:12px 14px;vertical-align:top;">
                      <div style="font-size:10px;font-weight:700;letter-spacing:0.7px;text-transform:uppercase;color:#6B7280;">Payment Terms</div>
                      <div style="margin-top:4px;font-size:13px;font-weight:700;color:#111827;">${_escapeStatic(paymentTerms)}</div>
                    </td>
                  </tr>
                </table>
              </td>
            </tr>
            <!-- Line items table -->
            <tr>
              <td style="padding:0 28px 20px 28px;">
                <table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;border:1px solid #E5E7EB;">
                  <thead>
                    <tr style="background:#111827;color:#FFFFFF;">
                      <th align="center" style="padding:10px;font-size:11px;font-weight:700;letter-spacing:0.5px;text-transform:uppercase;width:34px;">#</th>
                      <th align="left" style="padding:10px;font-size:11px;font-weight:700;letter-spacing:0.5px;text-transform:uppercase;">Item</th>
                      <th align="right" style="padding:10px;font-size:11px;font-weight:700;letter-spacing:0.5px;text-transform:uppercase;">Qty</th>
                      <th align="left" style="padding:10px;font-size:11px;font-weight:700;letter-spacing:0.5px;text-transform:uppercase;">Unit</th>
                      <th align="right" style="padding:10px;font-size:11px;font-weight:700;letter-spacing:0.5px;text-transform:uppercase;white-space:nowrap;">Unit Price</th>
                      <th align="right" style="padding:10px;font-size:11px;font-weight:700;letter-spacing:0.5px;text-transform:uppercase;">Amount</th>
                    </tr>
                  </thead>
                  <tbody>
                    $rows
                  </tbody>
                  <tfoot>
                    <tr style="background:#F9FAFB;">
                      <td colspan="4" style="padding:12px 10px;font-size:12px;color:#6B7280;border-top:2px solid #111827;">$itemCountText</td>
                      <td align="right" style="padding:12px 10px;font-size:13px;font-weight:700;color:#111827;border-top:2px solid #111827;white-space:nowrap;">TOTAL</td>
                      <td align="right" style="padding:12px 10px;font-size:15px;font-weight:800;color:#B91C1C;border-top:2px solid #111827;white-space:nowrap;">$totalFormatted</td>
                    </tr>
                  </tfoot>
                </table>
              </td>
            </tr>
        ''';

    final preparedLine = preparedByName.trim().isEmpty
        ? _escapeStatic(cleanBranch)
        : 'Prepared by ${_escapeStatic(preparedByName.trim())} &nbsp;&bull;&nbsp; ${_escapeStatic(cleanBranch)}';

    return '''
<!doctype html>
<html lang="en">
  <body style="margin:0;padding:0;background:#F3F4F6;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Arial,Helvetica,sans-serif;color:#111827;">
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F3F4F6;padding:28px 12px;">
      <tr>
        <td align="center">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:680px;background:#FFFFFF;border:1px solid #E5E7EB;border-radius:8px;border-collapse:separate;overflow:hidden;">
            <!-- Crimson top accent bar -->
            <tr>
              <td style="height:4px;background:#B91C1C;font-size:0;line-height:0;">&nbsp;</td>
            </tr>
            <!-- Header -->
            <tr>
              <td style="padding:24px 28px 18px 28px;border-bottom:1px solid #E5E7EB;">
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;">
                  <tr>
                    <td style="vertical-align:top;">
                      <div style="font-size:11px;font-weight:700;letter-spacing:1.1px;text-transform:uppercase;color:#B91C1C;">Purchase Order</div>
                      <h1 style="margin:4px 0 0 0;font-size:21px;line-height:1.25;color:#111827;">${_escapeStatic(cleanBranch)}</h1>
                      ${contactBits.isEmpty ? '' : '<div style="margin-top:6px;font-size:12px;color:#6B7280;line-height:1.45;">$contactBits</div>'}
                    </td>
                    <td align="right" style="vertical-align:top;padding-left:16px;white-space:nowrap;">
                      <div style="display:inline-block;background:#FEF2F2;border:1px solid #FECACA;color:#991B1B;font-size:13px;font-weight:700;padding:6px 12px;border-radius:5px;">$poNumber</div>
                      <div style="margin-top:6px;font-size:12px;color:#6B7280;">Date: ${_escapeStatic(orderDate)}</div>
                    </td>
                  </tr>
                </table>
              </td>
            </tr>
            <!-- Greeting -->
            <tr>
              <td style="padding:22px 28px 14px 28px;">
                <p style="margin:0 0 10px 0;font-size:15px;color:#111827;">Dear <strong>${_escapeStatic(greetingName)}</strong>,</p>
                <p style="margin:0;font-size:14px;line-height:1.6;color:#374151;">$pdfHint</p>
              </td>
            </tr>
            $mainBodySection
            $notesBlock
            <!-- Action note -->
            <tr>
              <td style="padding:0 28px 24px 28px;">
                <p style="margin:0;font-size:13px;line-height:1.55;color:#4B5563;">Please reply directly to this email to confirm receipt and your expected delivery schedule. Quote <strong>$poNumber</strong> on all delivery notes and invoices.</p>
              </td>
            </tr>
            <!-- Footer -->
            <tr>
              <td style="padding:14px 28px;background:#F9FAFB;border-top:1px solid #E5E7EB;font-size:12px;color:#6B7280;">
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;">
                  <tr>
                    <td>$preparedLine</td>
                    <td align="right" style="white-space:nowrap;">Powered by Qore ERP</td>
                  </tr>
                </table>
              </td>
            </tr>
          </table>
        </td>
      </tr>
    </table>
  </body>
</html>
''';
  }

  String buildEmailText({
    required PurchaseOrder order,
    Supplier? supplier,
    String branchName = 'Chowking Restaurant',
    String branchAddress = '',
    String branchPhone = '',
    String preparedByName = '',
    bool includePdf = true,
  }) =>
      renderEmailText(
        order: order,
        supplier: supplier,
        branchName: branchName,
        branchAddress: branchAddress,
        branchPhone: branchPhone,
        preparedByName: preparedByName,
        includePdf: includePdf,
      );

  static String renderEmailText({
    required PurchaseOrder order,
    Supplier? supplier,
    String branchName = 'Chowking Restaurant',
    String branchAddress = '',
    String branchPhone = '',
    String preparedByName = '',
    bool includePdf = true,
  }) {
    final supplierCompany = supplier?.companyName.trim().isNotEmpty == true
        ? supplier!.companyName.trim()
        : order.supplierName;
    final greetingName = supplier?.contactPerson.trim().isNotEmpty == true
        ? supplier!.contactPerson.trim()
        : supplierCompany;
    final orderDate = DateFormat('dd MMM yyyy').format(order.orderDate);
    final expected = order.expectedDeliveryDate == null
        ? 'ASAP / Confirm ETA'
        : DateFormat('dd MMM yyyy').format(order.expectedDeliveryDate!);
    final paymentTerms = order.paymentTerms.trim().isNotEmpty
        ? order.paymentTerms.trim()
        : (supplier?.paymentTerms.trim().isNotEmpty == true
            ? supplier!.paymentTerms.trim()
            : 'Net 30');
    final lines = order.lineItems.asMap().entries.map((entry) {
      final i = entry.key + 1;
      final item = entry.value;
      return '$i. ${item.ingredientName} - ${_formatQtyStatic(item.orderedQty)} ${item.unit} x ${CurrencyFormatter.format(item.unitCost)} = ${CurrencyFormatter.format(item.lineTotal)}';
    }).join('\n');

    final contactLine = [
      if (branchAddress.trim().isNotEmpty) branchAddress.trim(),
      if (branchPhone.trim().isNotEmpty) 'Tel: ${branchPhone.trim()}',
    ].join(' | ');

    if (includePdf) {
      return 'Dear $greetingName,\n\n'
          'Please find attached Purchase Order ${order.poNumber} (${order.lineItems.length} item(s)) from $branchName.\n\n'
          'PO Number: ${order.poNumber}\n'
          'Order Date: $orderDate\n'
          'Expected Delivery: $expected\n'
          'Payment Terms: $paymentTerms\n'
          'Order Total: ${CurrencyFormatter.format(order.totalAmount)}\n'
          '${order.notes.trim().isEmpty ? '' : '\nNotes: ${order.notes.trim()}\n'}\n'
          'Please reply directly to confirm receipt and delivery schedule. Quote ${order.poNumber} on all delivery notes and invoices.\n\n'
          'Best regards,\n'
          '${preparedByName.trim().isNotEmpty ? '${preparedByName.trim()}\n' : ''}$branchName'
          '${contactLine.isNotEmpty ? '\n$contactLine' : ''}\n\n'
          'Powered by Qore ERP';
    }

    return '$branchName\n'
        'PURCHASE ORDER: ${order.poNumber}\n'
        'Date: $orderDate | Expected Delivery: $expected | Terms: $paymentTerms\n'
        '${contactLine.isNotEmpty ? '$contactLine\n' : ''}\n'
        'Dear $greetingName,\n\n'
        'Please arrange supply for the purchase order below.\n\n'
        '$lines\n\n'
        'Total (${order.lineItems.length} item(s)): ${CurrencyFormatter.format(order.totalAmount)}\n'
        '${order.notes.trim().isEmpty ? '' : '\nNotes: ${order.notes.trim()}\n'}\n'
        'Please reply directly to confirm receipt and delivery schedule. Quote ${order.poNumber} on delivery notes and invoices.\n\n'
        '${preparedByName.trim().isNotEmpty ? 'Prepared by ${preparedByName.trim()} - ' : ''}$branchName\n'
        'Powered by Qore ERP';
  }

  static String _escapeStatic(String value) => const HtmlEscape().convert(value);

  static String _formatQtyStatic(double value) {
    if (value == value.truncateToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  bool canSendDirectly(UserScopeService scope) {
    final role = _normalizeRole(scope.role);
    return scope.isSuperAdmin ||
        scope.isDevAdmin ||
        role == 'branch_admin' ||
        role == 'branchadmin' ||
        role == 'branch_manager' ||
        role == 'branchmanager';
  }

  static String displayError(Object error) {
    if (error is FirebaseFunctionsException) {
      final message = (error.message ?? '').trim();
      final details = error.details;
      final reason = details is Map && details['reason'] != null
          ? details['reason'].toString().trim().toLowerCase()
          : '';
      switch (reason) {
        case 'feature_config_unavailable':
          return 'Feature access is temporarily unavailable. Reconnect and try again.';
        case 'feature_config_missing':
          return 'Feature access is not configured yet. Open App Control and apply a tier.';
        case 'purchase_orders_disabled':
        case 'feature_disabled':
          return 'Purchase Order email is not enabled for this tier.';
      }
      switch (error.code) {
        case 'unauthenticated':
          return 'Please sign in again before sending this purchase order email.';
        case 'permission-denied':
          return message.isEmpty
              ? 'You do not have permission to send this purchase order email.'
              : message;
        case 'invalid-argument':
        case 'failed-precondition':
        case 'not-found':
          return message.isEmpty
              ? 'Purchase order email could not be processed right now.'
              : message;
        case 'unavailable':
        case 'deadline-exceeded':
          return 'Email request could not be saved right now. Check your connection and try again.';
      }
    }
    final raw = error.toString().replaceFirst('Exception: ', '').trim();
    final lower = raw.toLowerCase();
    if (lower.contains('permission-denied') || lower.contains('permission')) {
      return 'You do not have permission to send this purchase order email.';
    }
    if (lower.contains('firebase_storage/unauthorized') ||
        lower.contains('storage/unauthorized') ||
        lower.contains('unauthorized')) {
      return 'The PO PDF attachment could not be uploaded because Storage rules have not allowed purchase order PDFs yet. Turn off the PDF attachment to test email-only sending, or deploy the updated Storage rules.';
    }
    if (lower.contains('network') || lower.contains('unavailable')) {
      return 'Email request could not be saved right now. Check your connection and try again.';
    }
    if (lower.contains('valid supplier email')) return raw;
    if (raw.isNotEmpty && raw.length < 180) return raw;
    return 'Purchase order email could not be processed right now.';
  }

  Future<_UploadedPoPdf> _uploadPurchaseOrderPdf({
    required PurchaseOrder order,
    required Supplier? supplier,
    required String requestId,
    Map<String, dynamic>? branchData,
  }) async {
    final pdfBytes = await SinglePurchaseOrderPdfService.generatePoPdfBytes(
      order.toMap(),
      supplier?.toMap(),
      branchData,
    );
    final safePoNumber =
        _safeSegment(order.poNumber.isEmpty ? 'PO' : order.poNumber);
    final fileName = 'PO_${safePoNumber}_$requestId.pdf';
    final ref = _storage
        .ref()
        .child('purchase_orders/${_safeSegment(order.id)}/$fileName');
    final snapshot = await ref.putData(
      pdfBytes,
      SettableMetadata(
        contentType: 'application/pdf',
        customMetadata: {
          'poId': order.id,
          'poNumber': order.poNumber,
          'requestId': requestId,
        },
      ),
    );
    return _UploadedPoPdf(
      fileName: fileName,
      url: await snapshot.ref.getDownloadURL(),
    );
  }

  void _assertCanAccessOrder(PurchaseOrder order, UserScopeService scope) {
    _assertCanAccessBranchList(order.branchIds, scope);
  }

  void _assertCanAccessBranchList(
    Iterable<String> branchIds,
    UserScopeService scope,
  ) {
    if (scope.isSuperAdmin || scope.isDevAdmin) return;
    final allowed = scope.branchIds.map((id) => id.trim()).toSet();
    final target =
        branchIds.map((id) => id.trim()).where((id) => id.isNotEmpty);
    if (target.isEmpty || !target.any(allowed.contains)) {
      throw Exception('This purchase order is outside your branch access.');
    }
  }

  String _subjectFor(PurchaseOrder order) {
    final number =
        order.poNumber.trim().isEmpty ? 'Purchase Order' : order.poNumber;
    return 'New Purchase Order - $number';
  }

  String _actorName(UserScopeService scope) {
    final display = scope.displayName.trim();
    if (display.isNotEmpty) return display;
    if (scope.userEmail.trim().isNotEmpty) return scope.userEmail.trim();
    return scope.userIdentifier.trim().isEmpty
        ? 'Staff'
        : scope.userIdentifier.trim();
  }

  String _normalizeEmail(String value) => value.trim().toLowerCase();

  String _normalizeRole(String value) =>
      value.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_').trim();

  static DateTime _sortDate(PurchaseOrderEmailRequest request) {
    return request.updatedAt ??
        request.sentAt ??
        request.rejectedAt ??
        request.createdAt ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  String _safeSegment(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    return cleaned.isEmpty ? 'po' : cleaned;
  }
}

class _UploadedPoPdf {
  final String fileName;
  final String url;

  const _UploadedPoPdf({
    required this.fileName,
    required this.url,
  });
}

class _PoBranchInfo {
  final String displayName;
  final String addressLine;
  final String phone;
  final String email;
  final Map<String, dynamic>? rawData;

  const _PoBranchInfo({
    this.displayName = 'Chowking Restaurant',
    this.addressLine = '',
    this.phone = '',
    this.email = '',
    this.rawData,
  });
}
