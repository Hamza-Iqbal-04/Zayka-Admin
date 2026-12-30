import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:intl/intl.dart';

import '../../Models/inventory/supplier.dart';
import '../../main.dart';

class SupplierEmailRequest {
  final String id;
  final String supplierId;
  final String supplierName;
  final String to;
  final String subject;
  final String bodyText;
  final String htmlPreview;
  final String status;
  final String requestedByName;
  final String requestedByEmail;
  final String reviewedByName;
  final String rejectionReason;
  final String mailDocumentId;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? sentAt;
  final DateTime? rejectedAt;

  const SupplierEmailRequest({
    required this.id,
    required this.supplierId,
    required this.supplierName,
    required this.to,
    required this.subject,
    required this.bodyText,
    required this.htmlPreview,
    required this.status,
    required this.requestedByName,
    required this.requestedByEmail,
    required this.reviewedByName,
    required this.rejectionReason,
    required this.mailDocumentId,
    this.createdAt,
    this.updatedAt,
    this.sentAt,
    this.rejectedAt,
  });

  bool get isPending => status == SupplierEmailService.statusPending;
  bool get isSent => status == SupplierEmailService.statusSent;
  bool get isRejected => status == SupplierEmailService.statusRejected;

  factory SupplierEmailRequest.fromDoc(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data() ?? const <String, dynamic>{};
    return SupplierEmailRequest(
      id: doc.id,
      supplierId: (data['supplierId'] ?? '').toString(),
      supplierName: (data['supplierName'] ?? '').toString(),
      to: (data['to'] ?? '').toString(),
      subject: (data['subject'] ?? '').toString(),
      bodyText: (data['bodyText'] ?? '').toString(),
      htmlPreview: (data['htmlPreview'] ?? '').toString(),
      status: (data['status'] ?? '').toString(),
      requestedByName: (data['requestedByName'] ?? '').toString(),
      requestedByEmail: (data['requestedByEmail'] ?? '').toString(),
      reviewedByName: (data['reviewedByName'] ?? '').toString(),
      rejectionReason: (data['rejectionReason'] ?? '').toString(),
      mailDocumentId: (data['mailDocumentId'] ?? '').toString(),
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

class SupplierEmailResult {
  final String requestId;
  final String status;
  final String? mailDocumentId;

  const SupplierEmailResult({
    required this.requestId,
    required this.status,
    this.mailDocumentId,
  });
}

class SupplierEmailService {
  static const String statusPending = 'pending_approval';
  static const String statusSent = 'sent';
  static const String statusRejected = 'rejected';
  static const String statusCancelled = 'cancelled';

  static final RegExp _emailPattern = RegExp(
    r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
    caseSensitive: false,
  );

  final FirebaseFirestore _db;
  final FirebaseFunctions _functions;

  SupplierEmailService({
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _functions =
            functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  CollectionReference<Map<String, dynamic>> get _requests =>
      _db.collection('supplier_email_requests');

  Future<SupplierEmailResult> sendOrRequestSupplierEmail({
    required Supplier supplier,
    required String to,
    required String subject,
    required String body,
    required UserScopeService scope,
  }) async {
    _assertCanAccessSupplier(supplier, scope);
    final recipient = _normalizeEmail(to);
    final cleanSubject = subject.trim();
    final cleanBody = body.trim();

    if (!_emailPattern.hasMatch(recipient)) {
      throw Exception('Please enter a valid supplier email address.');
    }
    if (cleanSubject.isEmpty || cleanSubject.length > 180) {
      throw Exception('Subject must be between 1 and 180 characters.');
    }
    if (cleanBody.isEmpty || cleanBody.length > 6000) {
      throw Exception('Message must be between 1 and 6000 characters.');
    }

    final callable = _functions.httpsCallable('supplierSendOrRequestEmail');
    final result = await callable.call(<String, dynamic>{
      'supplierId': supplier.id,
      'to': recipient,
      'subject': cleanSubject,
      'body': cleanBody,
    });
    final data = result.data is Map
        ? Map<String, dynamic>.from(result.data as Map)
        : const <String, dynamic>{};
    return SupplierEmailResult(
      requestId: (data['requestId'] ?? '').toString(),
      status: (data['status'] ?? statusPending).toString(),
      mailDocumentId: data['mailDocumentId']?.toString(),
    );
  }

  Future<void> approveEmailRequest(
    String requestId,
    UserScopeService scope,
  ) async {
    if (!canSendDirectly(scope)) {
      throw Exception('Only an admin can approve supplier emails.');
    }
    final callable = _functions.httpsCallable('supplierApproveEmailRequest');
    await callable.call(<String, dynamic>{
      'requestId': requestId.trim(),
    });
  }

  Future<void> rejectEmailRequest(
    String requestId,
    String reason,
    UserScopeService scope,
  ) async {
    if (!canSendDirectly(scope)) {
      throw Exception('Only an admin can reject supplier emails.');
    }
    final callable = _functions.httpsCallable('supplierRejectEmailRequest');
    await callable.call(<String, dynamic>{
      'requestId': requestId.trim(),
      'reason': reason.trim(),
    });
  }

  Stream<List<SupplierEmailRequest>> streamEmailsForSupplier(
    String supplierId,
  ) {
    if (supplierId.trim().isEmpty) return Stream.value(const []);
    return _requests
        .where('supplierId', isEqualTo: supplierId)
        .snapshots()
        .map((snap) {
      final rows = snap.docs.map(SupplierEmailRequest.fromDoc).toList();
      rows.sort((a, b) => _sortDate(b).compareTo(_sortDate(a)));
      return rows;
    });
  }

  Stream<List<SupplierEmailRequest>> streamEmailRequests({String? status}) {
    Query<Map<String, dynamic>> query = _requests;
    if (status != null && status.trim().isNotEmpty) {
      query = query.where('status', isEqualTo: status.trim());
    }
    return query.snapshots().map((snap) {
      final rows = snap.docs.map(SupplierEmailRequest.fromDoc).toList();
      rows.sort((a, b) => _sortDate(b).compareTo(_sortDate(a)));
      return rows;
    });
  }

  String buildEmailHtml({
    required Supplier supplier,
    required String subject,
    required String body,
    required String senderName,
  }) {
    final supplierName = _escape(
      supplier.companyName.isEmpty ? 'Supplier' : supplier.companyName,
    );
    final contact = supplier.contactPerson.trim().isEmpty
        ? supplierName
        : _escape(supplier.contactPerson.trim());
    final escapedBody = _escape(body).replaceAll('\n', '<br>');
    return '''
<!doctype html>
<html lang="en">
  <body style="margin:0;padding:0;background:#F3F4F6;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Arial,Helvetica,sans-serif;color:#111827;">
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F3F4F6;padding:28px 12px;">
      <tr>
        <td align="center">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:640px;background:#FFFFFF;border:1px solid #E5E7EB;border-radius:8px;border-collapse:separate;overflow:hidden;">
            <tr><td style="height:4px;background:#B91C1C;font-size:0;line-height:0;">&nbsp;</td></tr>
            <tr>
              <td style="padding:22px 26px 16px 26px;border-bottom:1px solid #E5E7EB;">
                <div style="font-size:11px;font-weight:700;letter-spacing:1.1px;text-transform:uppercase;color:#B91C1C;">Procurement</div>
                <h1 style="margin:4px 0 0 0;font-size:20px;line-height:1.3;color:#111827;">${_escape(subject)}</h1>
              </td>
            </tr>
            <tr>
              <td style="padding:22px 26px;">
                <p style="margin:0 0 14px 0;font-size:15px;color:#111827;">Dear <strong>$contact</strong>,</p>
                <div style="font-size:14px;line-height:1.65;color:#374151;margin:0 0 20px 0;">$escapedBody</div>
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F9FAFB;border:1px solid #E5E7EB;border-radius:6px;border-collapse:collapse;">
                  <tr>
                    <td style="padding:10px 14px;font-size:12px;color:#6B7280;">Supplier: <strong style="color:#111827;">$supplierName</strong></td>
                  </tr>
                </table>
              </td>
            </tr>
            <tr>
              <td style="padding:13px 26px;background:#F9FAFB;border-top:1px solid #E5E7EB;font-size:12px;color:#6B7280;">
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;">
                  <tr>
                    <td>Sent by ${_escape(senderName)}</td>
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
    required Supplier supplier,
    required String body,
    required String senderName,
  }) {
    final contact = supplier.contactPerson.trim().isEmpty
        ? supplier.companyName
        : supplier.contactPerson.trim();
    return 'Dear ${contact.isEmpty ? 'Supplier' : contact},\n\n'
        '${body.trim()}\n\n'
        'Supplier: ${supplier.companyName}\n'
        'Sent by $senderName through Chowking Admin (Powered by QORE ERP).';
  }

  bool canSendDirectly(UserScopeService scope) {
    final role = _normalizeRole(scope.role);
    return scope.isSuperAdmin ||
        scope.isDevAdmin ||
        role == 'admin' ||
        role == 'branch_admin' ||
        role == 'branchadmin' ||
        role == 'branch_manager' ||
        role == 'branchmanager' ||
        role == 'manager';
  }

  static String defaultSubject(Supplier supplier) {
    final name = supplier.companyName.trim();
    return name.isEmpty ? 'Message from Chowking' : 'Message for $name';
  }

  static String defaultBody(Supplier supplier, UserScopeService scope) {
    final contact = supplier.contactPerson.trim();
    final greeting = contact.isEmpty ? 'Dear Supplier,' : 'Dear $contact,';
    final sender = scope.displayName.trim().isNotEmpty
        ? scope.displayName.trim()
        : scope.userEmail.trim();
    return '$greeting\n\n'
        'Please review the details below and reply with your confirmation.\n\n'
        'Regards,\n'
        '${sender.isEmpty ? 'Chowking Procurement Team' : sender}';
  }

  static String displayError(Object error) {
    if (error is FirebaseFunctionsException) {
      final message = (error.message ?? '').trim();
      switch (error.code) {
        case 'unauthenticated':
          return 'Please sign in again before sending this supplier email.';
        case 'permission-denied':
          return message.isEmpty
              ? 'You do not have permission to send this supplier email.'
              : message;
        case 'invalid-argument':
        case 'failed-precondition':
        case 'not-found':
          return message.isEmpty
              ? 'Supplier email could not be processed right now.'
              : message;
        case 'unavailable':
        case 'deadline-exceeded':
          return 'Supplier email could not be saved right now. Check your connection and try again.';
      }
    }
    final raw = error.toString().replaceFirst('Exception: ', '').trim();
    final lower = raw.toLowerCase();
    if (lower.contains('permission-denied') || lower.contains('permission')) {
      return 'You do not have permission to send this supplier email.';
    }
    if (lower.contains('network') || lower.contains('unavailable')) {
      return 'Supplier email could not be saved right now. Check your connection and try again.';
    }
    if (lower.contains('valid supplier email') ||
        lower.contains('subject must') ||
        lower.contains('message must')) {
      return raw;
    }
    if (raw.isNotEmpty && raw.length < 180) return raw;
    return 'Supplier email could not be processed right now.';
  }

  void _assertCanAccessSupplier(Supplier supplier, UserScopeService scope) {
    _assertCanAccessBranchList(supplier.branchIds, scope);
  }

  void _assertCanAccessBranchList(
    Iterable<String> branchIds,
    UserScopeService scope,
  ) {
    if (scope.isSuperAdmin || scope.isDevAdmin) return;
    final target =
        branchIds.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet();
    if (target.isEmpty) return;
    final allowed = scope.branchIds.map((id) => id.trim()).toSet();
    if (!target.any(allowed.contains)) {
      throw Exception('This supplier is outside your branch access.');
    }
  }

  String _normalizeEmail(String value) => value.trim().toLowerCase();

  String _normalizeRole(String value) =>
      value.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_').trim();

  static DateTime _sortDate(SupplierEmailRequest request) {
    return request.updatedAt ??
        request.sentAt ??
        request.rejectedAt ??
        request.createdAt ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  String _escape(String value) => const HtmlEscape().convert(value);

  static String formatDate(DateTime? date) {
    if (date == null) return '';
    return DateFormat('MMM dd, yyyy HH:mm').format(date);
  }
}
