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

enum ExpenseSourceType {
  manual,
  purchaseOrder,
  payroll,
  directReceive,
  unknownLinked,
}

class ExpenseMutationPolicy {
  final ExpenseSourceType sourceType;
  final bool hasPayments;
  final bool isCancelledOrVoided;
  final bool isManagerReviewRequired;
  final double paidAmount;
  final double balanceDue;

  const ExpenseMutationPolicy({
    required this.sourceType,
    required this.hasPayments,
    required this.isCancelledOrVoided,
    required this.isManagerReviewRequired,
    required this.paidAmount,
    required this.balanceDue,
  });

  factory ExpenseMutationPolicy.fromExpense(ExpenseModel expense) {
    final sourceType = _sourceTypeFor(expense);
    final paidAmount = expense.paymentHistory.fold<double>(
      0.0,
      (sum, payment) => sum + payment.amount,
    );
    final explicitPaid = _doubleFromValue(expense.extraFields['paidAmount']);
    final payableStatus =
        _clean(expense.extraFields['payableStatus']).toLowerCase();
    final status = expense.status;
    final hasPayments = expense.paymentHistory.isNotEmpty ||
        (explicitPaid != null && explicitPaid > 0.01);
    final balanceDue = _doubleFromValue(expense.extraFields['balanceDue']) ??
        (expense.amount - paidAmount).clamp(0.0, double.infinity).toDouble();
    final isCancelledOrVoided = status == ExpenseStatus.cancelled ||
        payableStatus == 'cancelled' ||
        payableStatus == 'canceled' ||
        payableStatus == 'void' ||
        payableStatus == 'voided' ||
        payableStatus == 'deleted' ||
        expense.extraFields['voidedAt'] != null ||
        expense.extraFields['cancelledAt'] != null;

    return ExpenseMutationPolicy(
      sourceType: sourceType,
      hasPayments: hasPayments,
      isCancelledOrVoided: isCancelledOrVoided,
      isManagerReviewRequired: payableStatus == 'manager_review_required',
      paidAmount: paidAmount,
      balanceDue: balanceDue,
    );
  }

  bool get isManual => sourceType == ExpenseSourceType.manual;
  bool get isSourceLinked => sourceType != ExpenseSourceType.manual;
  bool get canHardDelete => isManual && !hasPayments && !isCancelledOrVoided;
  bool get canVoidFromExpenses =>
      isManual && hasPayments && !isCancelledOrVoided;
  bool get canEditCoreFields => isManual && !isCancelledOrVoided;
  bool get canEditNotesAndAttachments => !isCancelledOrVoided;

  bool canRecordPaymentFor(ExpenseModel expense) {
    if (isCancelledOrVoided || isManagerReviewRequired) return false;
    if (expense.status == ExpenseStatus.paused) return false;
    if (expense.status == ExpenseStatus.completed) return false;
    if (balanceDue <= 0.01 && _isPayableLike(expense)) return false;
    return true;
  }

  String get sourceLabel {
    switch (sourceType) {
      case ExpenseSourceType.manual:
        return 'Manual expense';
      case ExpenseSourceType.purchaseOrder:
        return 'Purchase order payable';
      case ExpenseSourceType.payroll:
        return 'Payroll payable';
      case ExpenseSourceType.directReceive:
        return 'Supplier receiving payable';
      case ExpenseSourceType.unknownLinked:
        return 'Linked payable';
    }
  }

  String get protectedActionLabel {
    switch (sourceType) {
      case ExpenseSourceType.purchaseOrder:
        return 'Open Purchase Orders to cancel or reverse this payable.';
      case ExpenseSourceType.payroll:
        return 'Open Payroll to adjust or reverse this salary payable.';
      case ExpenseSourceType.directReceive:
        return 'Open Procurement to review this supplier receiving payable.';
      case ExpenseSourceType.unknownLinked:
        return 'Review the source module before changing this payable.';
      case ExpenseSourceType.manual:
        return 'This manual expense can be managed here.';
    }
  }

  String get destructiveActionLabel {
    if (canHardDelete) return 'Delete';
    if (canVoidFromExpenses) return 'Void';
    if (isCancelledOrVoided) return 'Voided';
    return 'Protected';
  }

  static ExpenseSourceType _sourceTypeFor(ExpenseModel expense) {
    final sourceType = _clean(expense.extraFields['sourceType']).toLowerCase();
    final payableSource =
        _clean(expense.extraFields['payableSource']).toLowerCase();
    final tags = expense.tags.map((tag) => tag.toLowerCase()).toSet();
    final id = expense.id.toLowerCase();

    if (sourceType == 'purchase_order' ||
        payableSource == 'procurement' ||
        tags.contains('purchase_order') ||
        tags.contains('supplier') ||
        _clean(expense.extraFields['linkedPurchaseOrderId']).isNotEmpty ||
        _clean(expense.extraFields['linkedPurchaseOrderNumber']).isNotEmpty ||
        id.startsWith('po_')) {
      return ExpenseSourceType.purchaseOrder;
    }
    if (sourceType == 'payroll' ||
        payableSource == 'payroll' ||
        tags.contains('payroll') ||
        _clean(expense.extraFields['linkedPayrollRunId']).isNotEmpty ||
        expense.extraFields['isSystemGenerated'] == true ||
        id.startsWith('payroll_')) {
      return ExpenseSourceType.payroll;
    }
    if (sourceType == 'direct_receive' ||
        sourceType == 'supplier_direct_receive' ||
        _clean(expense.extraFields['linkedDirectReceiveId']).isNotEmpty ||
        id.startsWith('direct_receive_')) {
      return ExpenseSourceType.directReceive;
    }
    if (sourceType.isNotEmpty ||
        payableSource.isNotEmpty ||
        _clean(expense.extraFields['payableStatus']).isNotEmpty) {
      return ExpenseSourceType.unknownLinked;
    }
    return ExpenseSourceType.manual;
  }

  static bool _isPayableLike(ExpenseModel expense) =>
      _sourceTypeFor(expense) != ExpenseSourceType.manual ||
      _clean(expense.extraFields['payableStatus']).isNotEmpty ||
      _clean(expense.extraFields['payableSource']).isNotEmpty;

  static String _clean(dynamic value) {
    final text = value?.toString().trim() ?? '';
    return text.toLowerCase() == 'null' ? '' : text;
  }

  static double? _doubleFromValue(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim());
    }
    return null;
  }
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
  final List<String> tags;
  final bool isRecurring;
  final Map<String, dynamic> extraFields;

  // Purchased ingredients (optional)
  final List<ExpensePurchasedIngredient> purchasedIngredients;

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
    this.purchasedIngredients = const [],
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
      purchasedIngredients:
          _parsePurchasedIngredients(data['purchasedIngredients']),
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
      'purchasedIngredients':
          purchasedIngredients.map((e) => e.toMap()).toList(),
    };
  }

  ExpenseModel copyWith({
    String? id,
    String? title,
    String? description,
    bool clearDescription = false,
    ExpenseCategory? category,
    ExpenseFrequency? frequency,
    double? amount,
    ExpenseStatus? status,
    DateTime? startDate,
    DateTime? endDate,
    DateTime? nextDueDate,
    bool clearNextDueDate = false,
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
    bool clearVendorName = false,
    String? vendorContact,
    bool clearVendorContact = false,
    List<String>? tags,
    bool? isRecurring,
    List<ExpensePurchasedIngredient>? purchasedIngredients,
    Map<String, dynamic>? extraFields,
  }) {
    return ExpenseModel(
      id: id ?? this.id,
      title: title ?? this.title,
      description: clearDescription ? null : (description ?? this.description),
      category: category ?? this.category,
      frequency: frequency ?? this.frequency,
      amount: amount ?? this.amount,
      status: status ?? this.status,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      nextDueDate: clearNextDueDate ? null : (nextDueDate ?? this.nextDueDate),
      lastPaidDate: lastPaidDate ?? this.lastPaidDate,
      branchIds: branchIds ?? this.branchIds,
      createdBy: createdBy ?? this.createdBy,
      createdByName: createdByName ?? this.createdByName,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      paymentHistory: paymentHistory ?? this.paymentHistory,
      receiptUrl: receiptUrl ?? this.receiptUrl,
      attachments: attachments ?? this.attachments,
      vendorName: clearVendorName ? null : (vendorName ?? this.vendorName),
      vendorContact:
          clearVendorContact ? null : (vendorContact ?? this.vendorContact),
      tags: tags ?? this.tags,
      isRecurring: isRecurring ?? this.isRecurring,
      purchasedIngredients:
          purchasedIngredients ?? this.purchasedIngredients,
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
    'purchasedIngredients',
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

  static List<ExpensePurchasedIngredient> _parsePurchasedIngredients(
      dynamic value) {
    if (value is! List) return [];
    return value
        .whereType<Map>()
        .map((e) =>
            ExpensePurchasedIngredient.fromMap(Map<String, dynamic>.from(e)))
        .toList();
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
  final String? paymentMethod;
  final String? notes;
  final String? receiptUrl;
  final List<Map<String, dynamic>> attachments;

  ExpensePayment({
    required this.id,
    required this.amount,
    required this.paidAt,
    required this.paidBy,
    required this.paidByName,
    this.paymentMethod,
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
    final method = data['paymentMethod']?.toString().trim();
    return ExpensePayment(
      id: rawId?.isNotEmpty == true
          ? rawId!
          : '${paidAt.millisecondsSinceEpoch}_${amount.toStringAsFixed(2)}',
      amount: amount,
      paidAt: paidAt,
      paidBy: data['paidBy']?.toString() ?? '',
      paidByName: data['paidByName']?.toString() ?? 'Unknown',
      paymentMethod: (method == null || method.isEmpty) ? null : method,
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
      if (paymentMethod != null && paymentMethod!.isNotEmpty)
        'paymentMethod': paymentMethod,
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
    String? paymentMethod,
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
      paymentMethod: paymentMethod ?? this.paymentMethod,
      notes: notes ?? this.notes,
      receiptUrl: receiptUrl ?? this.receiptUrl,
      attachments: attachments ?? this.attachments,
    );
  }
}

class ExpensePurchasedIngredient {
  final String ingredientId;
  final String ingredientName;
  final String unit;
  final double quantity;
  final double? unitCost;
  final DateTime? expiryDate;
  final String? batchNumber;

  ExpensePurchasedIngredient({
    required this.ingredientId,
    required this.ingredientName,
    required this.unit,
    required this.quantity,
    this.unitCost,
    this.expiryDate,
    this.batchNumber,
  });

  factory ExpensePurchasedIngredient.fromMap(Map<String, dynamic> data) {
    return ExpensePurchasedIngredient(
      ingredientId: data['ingredientId']?.toString() ?? '',
      ingredientName: data['ingredientName']?.toString() ?? '',
      unit: data['unit']?.toString() ?? '',
      quantity: ExpenseModel._doubleFromValue(data['quantity']) ?? 0.0,
      unitCost: ExpenseModel._doubleFromValue(data['unitCost']),
      expiryDate: ExpenseModel._dateFromValue(data['expiryDate']),
      batchNumber: data['batchNumber']?.toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'unit': unit,
      'quantity': quantity,
      if (unitCost != null) 'unitCost': unitCost,
      if (expiryDate != null) 'expiryDate': Timestamp.fromDate(expiryDate!),
      if (batchNumber != null) 'batchNumber': batchNumber,
    };
  }

  ExpensePurchasedIngredient copyWith({
    String? ingredientId,
    String? ingredientName,
    String? unit,
    double? quantity,
    double? unitCost,
    DateTime? expiryDate,
    String? batchNumber,
  }) {
    return ExpensePurchasedIngredient(
      ingredientId: ingredientId ?? this.ingredientId,
      ingredientName: ingredientName ?? this.ingredientName,
      unit: unit ?? this.unit,
      quantity: quantity ?? this.quantity,
      unitCost: unitCost ?? this.unitCost,
      expiryDate: expiryDate ?? this.expiryDate,
      batchNumber: batchNumber ?? this.batchNumber,
    );
  }
}

