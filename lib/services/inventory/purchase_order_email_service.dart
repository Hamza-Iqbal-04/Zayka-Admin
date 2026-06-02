import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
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

  PurchaseOrderEmailService({
    FirebaseFirestore? firestore,
    FirebaseStorage? storage,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _storage = storage ?? FirebaseStorage.instance;

  CollectionReference<Map<String, dynamic>> get _mail => _db.collection('mail');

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
    final requestRef = _requests.doc();
    final attachments = <Map<String, dynamic>>[];
    final attachmentUrls = <String>[];

    if (includePdf) {
      final upload = await _uploadPurchaseOrderPdf(
        order: order,
        supplier: supplier,
        requestId: requestRef.id,
      );
      attachmentUrls.add(upload.url);
      attachments.add({
        'filename': upload.fileName,
        'path': upload.url,
        'contentType': 'application/pdf',
      });
    }

    final subject = _subjectFor(order);
    final html = buildEmailHtml(order: order, supplier: supplier);
    final text = buildEmailText(order: order, supplier: supplier);
    final mailPayload = <String, dynamic>{
      'to': recipient,
      'message': {
        'subject': subject,
        'html': html,
        'text': text,
        if (attachments.isNotEmpty) 'attachments': attachments,
      },
    };

    final directSend = canSendDirectly(scope);
    final now = FieldValue.serverTimestamp();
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
      'createdAt': now,
      'updatedAt': now,
    };

    if (directSend) {
      final mailRef = _mail.doc();
      final batch = _db.batch();
      batch.set(requestRef, {
        ...baseRequest,
        'status': statusSent,
        'mailDocumentId': mailRef.id,
        'sentAt': now,
        'reviewedById': scope.userIdentifier,
        'reviewedByName': _actorName(scope),
        'reviewedByEmail': scope.userEmail,
      });
      batch.set(mailRef, mailPayload);
      await batch.commit();
      return PurchaseOrderEmailResult(
        requestId: requestRef.id,
        status: statusSent,
        mailDocumentId: mailRef.id,
      );
    }

    await requestRef.set({
      ...baseRequest,
      'status': statusPending,
    });
    return PurchaseOrderEmailResult(
      requestId: requestRef.id,
      status: statusPending,
    );
  }

  Future<void> approveEmailRequest(
    String requestId,
    UserScopeService scope,
  ) async {
    if (!canSendDirectly(scope)) {
      throw Exception('Only an admin can approve purchase order emails.');
    }
    final requestRef = _requests.doc(requestId);
    final mailRef = _mail.doc();
    await _db.runTransaction((tx) async {
      final snap = await tx.get(requestRef);
      if (!snap.exists) throw Exception('Email request not found.');
      final data = snap.data() ?? const <String, dynamic>{};
      final status = (data['status'] ?? '').toString();
      if (status == statusSent) return;
      if (status != statusPending) {
        throw Exception('Only pending email requests can be approved.');
      }
      _assertCanAccessBranchList(
        (data['branchIds'] as List? ?? const []).map((id) => id.toString()),
        scope,
      );
      final rawPayload = data['mailPayload'];
      if (rawPayload is! Map) {
        throw Exception('Email request is missing the mail payload.');
      }
      final payload = Map<String, dynamic>.from(rawPayload);
      tx.set(mailRef, payload);
      tx.update(requestRef, {
        'status': statusSent,
        'mailDocumentId': mailRef.id,
        'reviewedById': scope.userIdentifier,
        'reviewedByName': _actorName(scope),
        'reviewedByEmail': scope.userEmail,
        'sentAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  Future<void> rejectEmailRequest(
    String requestId,
    String reason,
    UserScopeService scope,
  ) async {
    if (!canSendDirectly(scope)) {
      throw Exception('Only an admin can reject purchase order emails.');
    }
    final requestRef = _requests.doc(requestId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(requestRef);
      if (!snap.exists) throw Exception('Email request not found.');
      final data = snap.data() ?? const <String, dynamic>{};
      final status = (data['status'] ?? '').toString();
      if (status == statusRejected) return;
      if (status != statusPending) {
        throw Exception('Only pending email requests can be rejected.');
      }
      _assertCanAccessBranchList(
        (data['branchIds'] as List? ?? const []).map((id) => id.toString()),
        scope,
      );
      tx.update(requestRef, {
        'status': statusRejected,
        'rejectionReason': reason.trim(),
        'reviewedById': scope.userIdentifier,
        'reviewedByName': _actorName(scope),
        'reviewedByEmail': scope.userEmail,
        'rejectedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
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

  String buildEmailHtml({
    required PurchaseOrder order,
    Supplier? supplier,
  }) {
    final poNumber =
        _escape(order.poNumber.isEmpty ? 'Purchase Order' : order.poNumber);
    final supplierName = _escape(supplier?.companyName.isNotEmpty == true
        ? supplier!.companyName
        : order.supplierName);
    final expected = order.expectedDeliveryDate == null
        ? 'ASAP'
        : DateFormat('dd MMM yyyy').format(order.expectedDeliveryDate!);
    final rows = order.lineItems.map((item) {
      return '''
        <tr>
          <td>${_escape(item.ingredientName)}</td>
          <td style="text-align:right;">${_formatQty(item.orderedQty)}</td>
          <td>${_escape(item.unit)}</td>
          <td style="text-align:right;">${CurrencyFormatter.format(item.unitCost)}</td>
          <td style="text-align:right;font-weight:700;">${CurrencyFormatter.format(item.lineTotal)}</td>
        </tr>
      ''';
    }).join();

    return '''
<!doctype html>
<html>
  <body style="margin:0;background:#F5F3FF;font-family:Arial,Helvetica,sans-serif;color:#1F2937;">
    <div style="max-width:760px;margin:0 auto;padding:28px 16px;">
      <div style="background:#4527A0;color:#fff;border-radius:18px 18px 0 0;padding:28px;">
        <div style="font-size:13px;letter-spacing:1.4px;text-transform:uppercase;color:#D1C4E9;">Qore Suite Procurement</div>
        <h1 style="margin:8px 0 0;font-size:28px;line-height:1.2;">Purchase Order $poNumber</h1>
      </div>
      <div style="background:#fff;border:1px solid #E5E7EB;border-top:0;border-radius:0 0 18px 18px;padding:28px;">
        <p style="font-size:16px;margin:0 0 18px;">Dear $supplierName,</p>
        <p style="font-size:15px;line-height:1.55;margin:0 0 24px;">Please arrange supply for the purchase order below. The official PDF is attached when included by our procurement team.</p>
        <div style="display:inline-block;background:#EDE7F6;color:#4527A0;border-radius:999px;padding:8px 14px;font-weight:700;margin-bottom:20px;">Expected delivery: ${_escape(expected)}</div>
        <table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;border:1px solid #E5E7EB;border-radius:12px;overflow:hidden;">
          <thead>
            <tr style="background:#7E57C2;color:#fff;">
              <th align="left" style="padding:12px;">Item</th>
              <th align="right" style="padding:12px;">Qty</th>
              <th align="left" style="padding:12px;">Unit</th>
              <th align="right" style="padding:12px;">Unit Price</th>
              <th align="right" style="padding:12px;">Line Total</th>
            </tr>
          </thead>
          <tbody>$rows</tbody>
        </table>
        <div style="text-align:right;margin-top:22px;font-size:20px;font-weight:800;color:#4527A0;">Total: ${CurrencyFormatter.format(order.totalAmount)}</div>
        ${order.notes.trim().isEmpty ? '' : '<div style="margin-top:20px;background:#F9FAFB;border:1px solid #E5E7EB;border-radius:12px;padding:14px;"><strong>Notes:</strong><br>${_escape(order.notes)}</div>'}
        <p style="font-size:13px;color:#6B7280;margin-top:28px;">Generated by Qore Admin. Please reply to confirm receipt and delivery schedule.</p>
      </div>
    </div>
  </body>
</html>
''';
  }

  String buildEmailText({
    required PurchaseOrder order,
    Supplier? supplier,
  }) {
    final supplierName = supplier?.companyName.isNotEmpty == true
        ? supplier!.companyName
        : order.supplierName;
    final lines = order.lineItems
        .map((item) =>
            '- ${item.ingredientName}: ${_formatQty(item.orderedQty)} ${item.unit} x ${CurrencyFormatter.format(item.unitCost)} = ${CurrencyFormatter.format(item.lineTotal)}')
        .join('\n');
    return 'Dear $supplierName,\n\n'
        'Please arrange supply for Purchase Order ${order.poNumber}.\n\n'
        '$lines\n\n'
        'Total: ${CurrencyFormatter.format(order.totalAmount)}\n'
        '${order.notes.trim().isEmpty ? '' : '\nNotes: ${order.notes.trim()}\n'}\n'
        'Generated by Qore Admin.';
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
  }) async {
    final pdfBytes = await SinglePurchaseOrderPdfService.generatePoPdfBytes(
      order.toMap(),
      supplier?.toMap(),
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

  String _escape(String value) => const HtmlEscape().convert(value);

  String _formatQty(double value) {
    if (value == value.truncateToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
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
