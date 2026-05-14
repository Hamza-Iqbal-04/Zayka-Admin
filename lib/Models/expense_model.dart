// lib/Models/expense_model.dart

import 'package:cloud_firestore/cloud_firestore.dart';

enum ExpenseCategory {
  rent,
  utilities, // electricity, water, gas
  salaries, // staff salaries
  maintenance, // repairs, equipment
  marketing, // ads, promotions
  supplies, // non-inventory supplies
  insurance,
  licenses, // permits, licenses
  delivery, // delivery costs
  equipment, // new equipment purchase
  cleaning,
  security,
  internet,
  phone,
  packaging,
  other
}

enum ExpenseFrequency { oneTime, daily, weekly, monthly, quarterly, yearly }

enum ExpenseStatus {
  active, // recurring expense still active
  paused, // temporarily paused
  cancelled, // no longer recurring
  completed // one-time expense paid
}

class ExpenseModel {
  final String id;
  final String title; // "Monthly Rent - Branch 2"
  final String? description; // Optional remarks
  final ExpenseCategory category;
  final ExpenseFrequency frequency;
  final double amount; // in QAR
  final ExpenseStatus status;

  // Dates
  final DateTime startDate; // When this expense starts
  final DateTime? endDate; // For recurring - when it stops (null = indefinite)
  final DateTime? nextDueDate; // Calculated: when next payment is due
  final DateTime? lastPaidDate; // When last payment was made

  // Branch & User
  final List<String> branchIds;
  final String createdBy; // userId
  final String createdByName; // for display
  final DateTime createdAt;
  final DateTime? updatedAt;

  // Payment tracking
  final List<ExpensePayment> paymentHistory;

  // Attachments (optional)
  final String? receiptUrl; // Firebase Storage receipt image
  final List<Map<String, dynamic>>
      attachments; // e.g., [{"url": "...", "name": "receipt.pdf", "ext": "pdf"}]
  final String? vendorName; // Who you pay this to
  final String? vendorContact; // Optional vendor info

  // For reporting
  final List<String> tags; // Custom tags for filtering
  final bool isRecurring; // Computed from frequency
  final Map<String, dynamic> extraFields;

  ExpenseModel({
    required this.id,
    required this.title,
    this.description,
    required this.category,
    required this.frequency,
    required this.amount,
    required this.status,
    required this.startDate,
    this.endDate,
    this.nextDueDate,
    this.lastPaidDate,
    required this.branchIds,
    required this.createdBy,
    required this.createdByName,
    required this.createdAt,
    this.updatedAt,
    this.paymentHistory = const [],
    this.receiptUrl,
    this.attachments = const [],
    this.vendorName,
    this.vendorContact,
    this.tags = const [],
    required this.isRecurring,
    this.extraFields = const {},
  });

  factory ExpenseModel.fromFirestore(DocumentSnapshot doc) {
    final Map<String, dynamic> data =
        Map<String, dynamic>.from(doc.data() as Map);
    final category = _categoryFromString(data['category']);
    final isPayrollLinked = category == ExpenseCategory.salaries &&
        ((data['isSystemGenerated'] as bool? ?? false) ||
            (data['linkedPayrollRunId']?.toString().isNotEmpty ?? false));
    final frequency = _frequencyFromString(
        data['frequency'] ?? (isPayrollLinked ? 'oneTime' : null));
    final payments = _parsePaymentHistory(data['paymentHistory']);
    final createdAt = _dateFromValue(data['createdAt']) ??
        _latestPaymentDate(payments) ??
        DateTime.now();
    final startDate = _dateFromValue(data['startDate']) ??
        _latestPaymentDate(payments) ??
        createdAt;
    final lastPaidDate =
        _dateFromValue(data['lastPaidDate']) ?? _latestPaymentDate(payments);
    final amount = _doubleFromValue(data['amount']) ??
        (payments.isNotEmpty
            ? payments.fold<double>(0.0, (sum, p) => sum + p.amount)
            : 0.0);
    final status = data.containsKey('status')
        ? _statusFromString(data['status'])
        : (isPayrollLinked ||
                lastPaidDate != null && frequency == ExpenseFrequency.oneTime
            ? ExpenseStatus.completed
            : ExpenseStatus.active);
    final extraFields = Map<String, dynamic>.from(data)
      ..removeWhere((key, _) => _standardFieldKeys.contains(key));

    return ExpenseModel(
      id: doc.id,
      title: data['title']?.toString() ?? 'Unknown Expense',
      description: data['description']?.toString(),
      category: category,
      frequency: frequency,
      amount: amount,
      status: status,
      startDate: startDate,
      endDate: _dateFromValue(data['endDate']),
      nextDueDate: isPayrollLinked ? null : _dateFromValue(data['nextDueDate']),
      lastPaidDate: lastPaidDate,
      branchIds: _parseBranchIds(data),
      createdBy: data['createdBy']?.toString() ?? '',
      createdByName: data['createdByName']?.toString() ?? 'Unknown',
      createdAt: createdAt,
      updatedAt: _dateFromValue(data['updatedAt']),
      paymentHistory: payments,
      receiptUrl: data['receiptUrl']?.toString(),
      attachments: _mapListFromValue(data['attachments']),
      vendorName: data['vendorName']?.toString(),
      vendorContact: data['vendorContact']?.toString(),
      tags: (data['tags'] as List? ?? []).map((e) => e.toString()).toList(),
      isRecurring: (data['isRecurring'] as bool?) ??
          frequency != ExpenseFrequency.oneTime,
      extraFields: extraFields,
    );
  }

  Map<String, dynamic> toFirestore() {
    return {
      ...extraFields,
      'title': title,
      'description': description,
      'category': category.name,
      'frequency': frequency.name,
      'amount': amount,
      'status': status.name,
      'startDate': Timestamp.fromDate(startDate),
      'endDate': endDate != null ? Timestamp.fromDate(endDate!) : null,
      'nextDueDate':
          nextDueDate != null ? Timestamp.fromDate(nextDueDate!) : null,
      'lastPaidDate':
          lastPaidDate != null ? Timestamp.fromDate(lastPaidDate!) : null,
      'branchIds': _normalizeBranchIds(branchIds),
      'createdBy': createdBy,
      'createdByName': createdByName,
      'createdAt': Timestamp.fromDate(createdAt),
      'updatedAt': updatedAt != null ? Timestamp.fromDate(updatedAt!) : null,
      'paymentHistory': paymentHistory.map((e) => e.toMap()).toList(),
      'receiptUrl': receiptUrl,
      'attachments': attachments,
      'vendorName': vendorName,
      'vendorContact': vendorContact,
      'tags': tags,
      'isRecurring': isRecurring,
    };
  }

  ExpenseModel copyWith({
    String? id,
    String? title,
    String? description,
    ExpenseCategory? category,
    ExpenseFrequency? frequency,
    double? amount,
    ExpenseStatus? status,
    DateTime? startDate,
    DateTime? endDate,
    DateTime? nextDueDate,
    DateTime? lastPaidDate,
    List<String>? branchIds,
    String? createdBy,
    String? createdByName,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<ExpensePayment>? paymentHistory,
    String? receiptUrl,
    List<Map<String, dynamic>>? attachments,
    String? vendorName,
    String? vendorContact,
    List<String>? tags,
    bool? isRecurring,
    Map<String, dynamic>? extraFields,
  }) {
    return ExpenseModel(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
      category: category ?? this.category,
      frequency: frequency ?? this.frequency,
      amount: amount ?? this.amount,
      status: status ?? this.status,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      nextDueDate: nextDueDate ?? this.nextDueDate,
      lastPaidDate: lastPaidDate ?? this.lastPaidDate,
      branchIds: branchIds ?? this.branchIds,
      createdBy: createdBy ?? this.createdBy,
      createdByName: createdByName ?? this.createdByName,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      paymentHistory: paymentHistory ?? this.paymentHistory,
      receiptUrl: receiptUrl ?? this.receiptUrl,
      attachments: attachments ?? this.attachments,
      vendorName: vendorName ?? this.vendorName,
      vendorContact: vendorContact ?? this.vendorContact,
      tags: tags ?? this.tags,
      isRecurring: isRecurring ?? this.isRecurring,
      extraFields: extraFields ?? this.extraFields,
    );
  }

  static const Set<String> _standardFieldKeys = {
    'title',
    'description',
    'category',
    'frequency',
    'amount',
    'status',
    'startDate',
    'endDate',
    'nextDueDate',
    'lastPaidDate',
    'branchIds',
    'createdBy',
    'createdByName',
    'createdAt',
    'updatedAt',
    'paymentHistory',
    'receiptUrl',
    'attachments',
    'vendorName',
    'vendorContact',
    'tags',
    'isRecurring',
  };

  static ExpenseCategory _categoryFromString(dynamic val) {
    if (val == null) return ExpenseCategory.other;
    final normalized = _enumKey(val);
    return ExpenseCategory.values.firstWhere(
      (e) => e.name == normalized,
      orElse: () => ExpenseCategory.other,
    );
  }

  static ExpenseFrequency _frequencyFromString(dynamic val) {
    if (val == null) return ExpenseFrequency.oneTime;
    final normalized = _enumKey(val);
    return ExpenseFrequency.values.firstWhere(
      (e) => e.name == normalized,
      orElse: () => ExpenseFrequency.oneTime,
    );
  }

  static ExpenseStatus _statusFromString(dynamic val) {
    if (val == null) return ExpenseStatus.active;
    final normalized = _enumKey(val);
    return ExpenseStatus.values.firstWhere(
      (e) => e.name == normalized,
      orElse: () => ExpenseStatus.active,
    );
  }

  static List<String> _parseBranchIds(Map<String, dynamic> data) {
    final ids = <String>{};
    final rawBranchIds = data['branchIds'];
    if (rawBranchIds is Iterable) {
      ids.addAll(rawBranchIds.map((id) => id.toString()));
    }
    return _normalizeBranchIds(ids);
  }

  static List<String> _normalizeBranchIds(Iterable<String> branchIds) {
    return branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static String _enumKey(dynamic value) {
    final raw = value.toString().trim();
    return raw.contains('.') ? raw.split('.').last : raw;
  }

  static double? _doubleFromValue(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim());
    }
    return null;
  }

  static DateTime? _dateFromValue(dynamic value) {
    if (value == null) return null;
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static List<ExpensePayment> _parsePaymentHistory(dynamic value) {
    if (value is! List) return [];
    return value
        .whereType<Map>()
        .map((e) => ExpensePayment.fromMap(Map<String, dynamic>.from(e)))
        .toList()
      ..sort((a, b) => a.paidAt.compareTo(b.paidAt));
  }

  static DateTime? _latestPaymentDate(List<ExpensePayment> payments) {
    if (payments.isEmpty) return null;
    return payments.map((p) => p.paidAt).reduce((a, b) => a.isAfter(b) ? a : b);
  }

  static List<Map<String, dynamic>> _mapListFromValue(dynamic value) {
    if (value is! List) return [];
    return value
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }
}

class ExpensePayment {
  final String id;
  final double amount; // Actual paid amount (may differ from expected)
  final DateTime paidAt;
  final String paidBy; // userId
  final String paidByName;
  final String? notes;
  final String? receiptUrl;
  final List<Map<String, dynamic>> attachments;

  ExpensePayment({
    required this.id,
    required this.amount,
    required this.paidAt,
    required this.paidBy,
    required this.paidByName,
    this.notes,
    this.receiptUrl,
    this.attachments = const [],
  });

  factory ExpensePayment.fromMap(Map<String, dynamic> data) {
    final paidAt = ExpenseModel._dateFromValue(data['paidAt']) ??
        ExpenseModel._dateFromValue(data['createdAt']) ??
        DateTime.now();
    final amount = ExpenseModel._doubleFromValue(data['amount']) ?? 0.0;
    final rawId = data['id']?.toString().trim();
    return ExpensePayment(
      id: rawId?.isNotEmpty == true
          ? rawId!
          : '${paidAt.millisecondsSinceEpoch}_${amount.toStringAsFixed(2)}',
      amount: amount,
      paidAt: paidAt,
      paidBy: data['paidBy']?.toString() ?? '',
      paidByName: data['paidByName']?.toString() ?? 'Unknown',
      notes: data['notes']?.toString(),
      receiptUrl: data['receiptUrl']?.toString(),
      attachments: ExpenseModel._mapListFromValue(data['attachments']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'amount': amount,
      'paidAt': Timestamp.fromDate(paidAt),
      'paidBy': paidBy,
      'paidByName': paidByName,
      'notes': notes,
      'receiptUrl': receiptUrl,
      'attachments': attachments,
    };
  }

  ExpensePayment copyWith({
    String? id,
    double? amount,
    DateTime? paidAt,
    String? paidBy,
    String? paidByName,
    String? notes,
    String? receiptUrl,
    List<Map<String, dynamic>>? attachments,
  }) {
    return ExpensePayment(
      id: id ?? this.id,
      amount: amount ?? this.amount,
      paidAt: paidAt ?? this.paidAt,
      paidBy: paidBy ?? this.paidBy,
      paidByName: paidByName ?? this.paidByName,
      notes: notes ?? this.notes,
      receiptUrl: receiptUrl ?? this.receiptUrl,
      attachments: attachments ?? this.attachments,
    );
  }
}
