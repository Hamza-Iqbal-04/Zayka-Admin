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

enum ExpenseFrequency {
  oneTime,
  daily,
  weekly,
  monthly,
  quarterly,
  yearly
}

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
  final List<Map<String, dynamic>> attachments; // e.g., [{"url": "...", "name": "receipt.pdf", "ext": "pdf"}]
  final String? vendorName; // Who you pay this to
  final String? vendorContact; // Optional vendor info

  // For reporting
  final List<String> tags; // Custom tags for filtering
  final bool isRecurring; // Computed from frequency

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
  });

  factory ExpenseModel.fromFirestore(DocumentSnapshot doc) {
    Map<String, dynamic> data = doc.data() as Map<String, dynamic>;

    return ExpenseModel(
      id: doc.id,
      title: data['title'] ?? 'Unknown Expense',
      description: data['description'],
      category: _categoryFromString(data['category']),
      frequency: _frequencyFromString(data['frequency']),
      amount: (data['amount'] as num?)?.toDouble() ?? 0.0,
      status: _statusFromString(data['status']),
      startDate: (data['startDate'] as Timestamp?)?.toDate() ?? DateTime.now(),
      endDate: (data['endDate'] as Timestamp?)?.toDate(),
      nextDueDate: (data['nextDueDate'] as Timestamp?)?.toDate(),
      lastPaidDate: (data['lastPaidDate'] as Timestamp?)?.toDate(),
      branchIds: _parseBranchIds(data),
      createdBy: data['createdBy'] ?? '',
      createdByName: data['createdByName'] ?? 'Unknown',
      createdAt: (data['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      updatedAt: (data['updatedAt'] as Timestamp?)?.toDate(),
      paymentHistory: (data['paymentHistory'] as List?)
              ?.map((e) => ExpensePayment.fromMap(e))
              .toList() ??
          [],
      receiptUrl: data['receiptUrl'],
      attachments: List<Map<String, dynamic>>.from(data['attachments'] ?? []),
      vendorName: data['vendorName'],
      vendorContact: data['vendorContact'],
      tags: List<String>.from(data['tags'] ?? []),
      isRecurring: data['frequency'] != 'ExpenseFrequency.oneTime' &&
          data['frequency'] != 'oneTime',
    );
  }

  Map<String, dynamic> toFirestore() {
    return {
      'title': title,
      'description': description,
      'category': category.name,
      'frequency': frequency.name,
      'amount': amount,
      'status': status.name,
      'startDate': Timestamp.fromDate(startDate),
      'endDate': endDate != null ? Timestamp.fromDate(endDate!) : null,
      'nextDueDate': nextDueDate != null ? Timestamp.fromDate(nextDueDate!) : null,
      'lastPaidDate': lastPaidDate != null ? Timestamp.fromDate(lastPaidDate!) : null,
      'branchIds': branchIds,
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
    );
  }

  static ExpenseCategory _categoryFromString(String? val) {
    if (val == null) return ExpenseCategory.other;
    return ExpenseCategory.values.firstWhere(
      (e) => e.name == val,
      orElse: () => ExpenseCategory.other,
    );
  }

  static ExpenseFrequency _frequencyFromString(String? val) {
    if (val == null) return ExpenseFrequency.oneTime;
    return ExpenseFrequency.values.firstWhere(
      (e) => e.name == val,
      orElse: () => ExpenseFrequency.oneTime,
    );
  }

  static ExpenseStatus _statusFromString(String? val) {
    if (val == null) return ExpenseStatus.active;
    return ExpenseStatus.values.firstWhere(
      (e) => e.name == val,
      orElse: () => ExpenseStatus.active,
    );
  }

  static List<String> _parseBranchIds(Map<String, dynamic> data) {
    // 1. Check primary plural field
    if (data['branchIds'] is List) {
      return List<String>.from(data['branchIds']);
    }
    // 2. Check alternate casing plural field
    if (data['branchids'] is List) {
      return List<String>.from(data['branchids']);
    }
    // 3. Fallback to singular string field (critical for lazy migration)
    if (data['branchId'] is String && (data['branchId'] as String).isNotEmpty) {
      return [data['branchId'] as String];
    }
    return [];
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
    return ExpensePayment(
      id: data['id'] ?? '',
      amount: (data['amount'] as num?)?.toDouble() ?? 0.0,
      paidAt: (data['paidAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      paidBy: data['paidBy'] ?? '',
      paidByName: data['paidByName'] ?? 'Unknown',
      notes: data['notes'],
      receiptUrl: data['receiptUrl'],
      attachments: List<Map<String, dynamic>>.from(data['attachments'] ?? []),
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
