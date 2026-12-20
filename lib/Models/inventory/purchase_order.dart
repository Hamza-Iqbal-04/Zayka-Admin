import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

class PurchaseOrderLineItem {
  final String ingredientId;
  final String ingredientName;
  final double orderedQty;
  final double receivedQty;
  final String unit;
  final double unitCost;
  final String supplierId;
  final String supplierName;
  final String supplierPriceListId;
  final double quotedUnitCost;
  final double normalizedUnitCost;
  final String priceSource;
  final List<Map<String, dynamic>> comparisonOptions;
  final String selectedReason;
  final String overrideReason;
  final String priceWarning;
  final DateTime? expiryDate;
  final String vendorBatchNumber;

  PurchaseOrderLineItem({
    required this.ingredientId,
    required this.ingredientName,
    required this.orderedQty,
    this.receivedQty = 0.0,
    required this.unit,
    required this.unitCost,
    this.supplierId = '',
    this.supplierName = '',
    this.supplierPriceListId = '',
    this.quotedUnitCost = 0.0,
    this.normalizedUnitCost = 0.0,
    this.priceSource = '',
    this.comparisonOptions = const [],
    this.selectedReason = '',
    this.overrideReason = '',
    this.priceWarning = '',
    this.expiryDate,
    this.vendorBatchNumber = '',
  });

  factory PurchaseOrderLineItem.fromMap(Map<String, dynamic> map) {
    return PurchaseOrderLineItem(
      ingredientId: (map['ingredientId'] ?? '').toString(),
      ingredientName: (map['ingredientName'] ?? '').toString(),
      orderedQty: _doubleValue(map['orderedQty']),
      receivedQty: _doubleValue(map['receivedQty']),
      unit: (map['unit'] ?? 'units').toString(),
      unitCost: _doubleValue(map['unitCost']),
      supplierId: (map['supplierId'] ?? '').toString(),
      supplierName: (map['supplierName'] ?? '').toString(),
      supplierPriceListId: (map['supplierPriceListId'] ?? '').toString(),
      quotedUnitCost: _doubleValue(map['quotedUnitCost']),
      normalizedUnitCost: _doubleValue(map['normalizedUnitCost']),
      priceSource: (map['priceSource'] ?? '').toString(),
      comparisonOptions: (map['comparisonOptions'] as List? ?? const [])
          .whereType<Map>()
          .map((entry) => Map<String, dynamic>.from(entry))
          .toList(),
      selectedReason: (map['selectedReason'] ?? '').toString(),
      overrideReason: (map['overrideReason'] ?? '').toString(),
      priceWarning: (map['priceWarning'] ?? '').toString(),
      expiryDate: (map['expiryDate'] is Timestamp)
          ? (map['expiryDate'] as Timestamp).toDate()
          : (map['expiryDate'] is DateTime
              ? (map['expiryDate'] as DateTime)
              : (map['expiryDate'] is String
                  ? DateTime.tryParse(map['expiryDate'] as String)
                  : null)),
      vendorBatchNumber:
          (map['vendorBatchNumber'] ?? map['lotNumber'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'ingredientId': ingredientId,
      'ingredientName': ingredientName,
      'orderedQty': orderedQty,
      'receivedQty': receivedQty,
      'unit': unit,
      'unitCost': unitCost,
      'lineTotal': orderedQty * unitCost,
      if (supplierId.isNotEmpty) 'supplierId': supplierId,
      if (supplierName.isNotEmpty) 'supplierName': supplierName,
      if (supplierPriceListId.isNotEmpty)
        'supplierPriceListId': supplierPriceListId,
      if (quotedUnitCost > 0) 'quotedUnitCost': quotedUnitCost,
      if (normalizedUnitCost > 0) 'normalizedUnitCost': normalizedUnitCost,
      if (priceSource.isNotEmpty) 'priceSource': priceSource,
      if (comparisonOptions.isNotEmpty) 'comparisonOptions': comparisonOptions,
      if (selectedReason.isNotEmpty) 'selectedReason': selectedReason,
      if (overrideReason.isNotEmpty) 'overrideReason': overrideReason,
      if (priceWarning.isNotEmpty) 'priceWarning': priceWarning,
      if (expiryDate != null) 'expiryDate': Timestamp.fromDate(expiryDate!),
      if (vendorBatchNumber.isNotEmpty) 'vendorBatchNumber': vendorBatchNumber,
    };
  }

  double get lineTotal => orderedQty * unitCost;
  double get receivedTotal => receivedQty * unitCost;

  static double _doubleValue(dynamic value, [double fallback = 0.0]) {
    if (value is num && value.isFinite) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return fallback;
  }
}

class PurchaseOrder {
  final String id;
  final String poNumber;
  final String supplierId;
  final String supplierName;
  final String status;
  final DateTime orderDate;
  final DateTime? expectedDeliveryDate;
  final DateTime? receivedDate;
  final String paymentTerms;
  final String paymentTermType;
  final int paymentTermDays;
  final DateTime? paymentDueDate;
  final String linkedExpenseId;
  final List<PurchaseOrderLineItem> lineItems;
  final double totalAmount;
  final String notes;
  final List<String> branchIds;
  final String createdBy;
  final String createdById;
  final String requestedBy;
  final DateTime? requestedAt;
  final String approvedBy;
  final DateTime? approvedAt;
  final String rejectedBy;
  final DateTime? rejectedAt;
  final String rejectionReason;
  final String sourceRequestId;
  final String sourceRequestNumber;
  final DateTime createdAt;
  final List<Map<String, dynamic>> history;

  PurchaseOrder({
    required this.id,
    required this.poNumber,
    required this.supplierId,
    required this.supplierName,
    required this.status,
    required this.orderDate,
    this.expectedDeliveryDate,
    this.receivedDate,
    this.paymentTerms = 'Net 30',
    this.paymentTermType = 'net',
    this.paymentTermDays = 30,
    this.paymentDueDate,
    this.linkedExpenseId = '',
    required this.lineItems,
    required this.totalAmount,
    this.notes = '',
    required this.branchIds,
    required this.createdBy,
    this.createdById = '',
    this.requestedBy = '',
    this.requestedAt,
    this.approvedBy = '',
    this.approvedAt,
    this.rejectedBy = '',
    this.rejectedAt,
    this.rejectionReason = '',
    this.sourceRequestId = '',
    this.sourceRequestNumber = '',
    required this.createdAt,
    this.history = const [],
  });

  factory PurchaseOrder.fromMap(String id, Map<String, dynamic> map) {
    return PurchaseOrder(
      id: id,
      poNumber: (map['poNumber'] ?? '').toString(),
      supplierId: (map['supplierId'] ?? '').toString(),
      supplierName: (map['supplierName'] ?? 'Unknown').toString(),
      status: (map['status'] ?? 'draft').toString().toLowerCase(),
      orderDate: (map['orderDate'] as Timestamp?)?.toDate() ??
          (map['createdAt'] as Timestamp?)?.toDate() ??
          DateTime.now(),
      expectedDeliveryDate:
          (map['expectedDeliveryDate'] as Timestamp?)?.toDate(),
      receivedDate: (map['receivedDate'] as Timestamp?)?.toDate(),
      paymentTerms: (map['paymentTerms'] ?? 'Net 30').toString(),
      paymentTermType: (map['paymentTermType'] ?? 'net').toString(),
      paymentTermDays: _intValue(map['paymentTermDays'], 30),
      paymentDueDate: _dateValue(
          map['paymentDueDate'] ?? map['dueDate'] ?? map['nextDueDate']),
      linkedExpenseId: (map['linkedExpenseId'] ?? '').toString(),
      lineItems: (map['lineItems'] as List? ?? [])
          .whereType<Map>()
          .map((item) =>
              PurchaseOrderLineItem.fromMap(Map<String, dynamic>.from(item)))
          .toList(),
      totalAmount: PurchaseOrderLineItem._doubleValue(map['totalAmount']),
      notes: (map['notes'] ?? '').toString(),
      branchIds: _stringList(map['branchIds']),
      createdBy: (map['createdBy'] ?? '').toString(),
      createdById: (map['createdById'] ?? '').toString(),
      requestedBy: (map['requestedBy'] ?? map['createdBy'] ?? '').toString(),
      requestedAt: (map['requestedAt'] as Timestamp?)?.toDate(),
      approvedBy: (map['approvedBy'] ?? '').toString(),
      approvedAt: (map['approvedAt'] as Timestamp?)?.toDate(),
      rejectedBy: (map['rejectedBy'] ?? '').toString(),
      rejectedAt: (map['rejectedAt'] as Timestamp?)?.toDate(),
      rejectionReason: (map['rejectionReason'] ?? '').toString(),
      sourceRequestId: (map['sourceRequestId'] ?? '').toString(),
      sourceRequestNumber: (map['sourceRequestNumber'] ?? '').toString(),
      createdAt: (map['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      history: (map['history'] as List? ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'poNumber': poNumber,
      'supplierId': supplierId,
      'supplierName': supplierName,
      'status': status,
      'orderDate': Timestamp.fromDate(orderDate),
      'expectedDeliveryDate': expectedDeliveryDate != null
          ? Timestamp.fromDate(expectedDeliveryDate!)
          : null,
      'receivedDate':
          receivedDate != null ? Timestamp.fromDate(receivedDate!) : null,
      'paymentTerms': paymentTerms,
      'paymentTermType': paymentTermType,
      'paymentTermDays': paymentTermDays,
      if (paymentDueDate != null)
        'paymentDueDate': Timestamp.fromDate(paymentDueDate!),
      if (linkedExpenseId.isNotEmpty) 'linkedExpenseId': linkedExpenseId,
      'lineItems': lineItems.map((i) => i.toMap()).toList(),
      'totalAmount': totalAmount,
      'notes': notes,
      'branchIds': branchIds,
      'createdBy': createdBy,
      'createdById': createdById,
      'requestedBy': requestedBy,
      'requestedAt':
          requestedAt != null ? Timestamp.fromDate(requestedAt!) : null,
      'approvedBy': approvedBy,
      'approvedAt': approvedAt != null ? Timestamp.fromDate(approvedAt!) : null,
      'rejectedBy': rejectedBy,
      'rejectedAt': rejectedAt != null ? Timestamp.fromDate(rejectedAt!) : null,
      'rejectionReason': rejectionReason,
      if (sourceRequestId.isNotEmpty) 'sourceRequestId': sourceRequestId,
      if (sourceRequestNumber.isNotEmpty)
        'sourceRequestNumber': sourceRequestNumber,
      'createdAt': Timestamp.fromDate(createdAt),
      'history': history,
    };
  }

  Color get statusColor {
    switch (status) {
      case 'received':
        return Colors.green;
      case 'partial':
        return Colors.orange;
      case 'submitted':
        return Colors.blue;
      case 'request_pending':
        return Colors.amber.shade800;
      case 'request_approved':
        return Colors.green.shade700;
      case 'request_rejected':
        return Colors.red.shade600;
      case 'draft':
        return Colors.grey.shade600;
      case 'cancelled':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  int get itemsCount => lineItems.length;

  bool get isRequest => status.startsWith('request_');
  bool get isPendingRequest => status == 'request_pending';
  bool get isEditable =>
      status == 'draft' || status == 'submitted' || isPendingRequest;
  bool get isReceivable => status == 'submitted' || status == 'partial';

  static DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static int _intValue(dynamic value, int fallback) {
    if (value is num && value.isFinite) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((entry) => entry?.toString().trim() ?? '')
          .where((entry) => entry.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }
}
