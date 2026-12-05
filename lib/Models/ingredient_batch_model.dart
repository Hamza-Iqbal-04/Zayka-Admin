import 'package:cloud_firestore/cloud_firestore.dart';

/// HACCP and SFDA compliant batch/lot tracking model for ingredients.
class IngredientBatch {
  final String id;
  final String ingredientId;
  final String? ingredientName;
  final List<String> branchIds;
  final String lotNumber;
  final String? supplierId;
  final String? supplierName;
  final String? purchaseOrderId;
  final DateTime receivedDate;
  final DateTime? expiryDate;
  final double quantityReceived;
  final double quantityRemaining;
  final String unit;
  final double costPerUnit;
  final String status; // 'active', 'expired', 'depleted', 'recalled'
  final String? notes;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const IngredientBatch({
    required this.id,
    required this.ingredientId,
    this.ingredientName,
    required this.branchIds,
    required this.lotNumber,
    this.supplierId,
    this.supplierName,
    this.purchaseOrderId,
    required this.receivedDate,
    this.expiryDate,
    required this.quantityReceived,
    required this.quantityRemaining,
    required this.unit,
    this.costPerUnit = 0.0,
    this.status = 'active',
    this.notes,
    this.createdAt,
    this.updatedAt,
  });

  bool isExpired([DateTime? now]) {
    if (expiryDate == null) return false;
    final current = now ?? DateTime.now();
    return current.isAfter(expiryDate!);
  }

  bool isExpiringSoon([DateTime? now, int days = 3]) {
    if (expiryDate == null) return false;
    final current = now ?? DateTime.now();
    if (current.isAfter(expiryDate!)) return false;
    return expiryDate!.difference(current).inDays <= days;
  }

  bool get isDepleted => quantityRemaining <= 0.0001;

  Map<String, dynamic> toMap() {
    return {
      'ingredientId': ingredientId,
      if (ingredientName != null) 'ingredientName': ingredientName,
      'branchIds': branchIds,
      'lotNumber': lotNumber,
      if (supplierId != null) 'supplierId': supplierId,
      if (supplierName != null) 'supplierName': supplierName,
      if (purchaseOrderId != null) 'purchaseOrderId': purchaseOrderId,
      'receivedDate': Timestamp.fromDate(receivedDate),
      if (expiryDate != null) 'expiryDate': Timestamp.fromDate(expiryDate!),
      'quantityReceived': quantityReceived,
      'quantityRemaining': quantityRemaining,
      'unit': unit,
      'costPerUnit': costPerUnit,
      'status': isExpired() ? 'expired' : (isDepleted ? 'depleted' : status),
      if (notes != null) 'notes': notes,
      'createdAt': createdAt != null
          ? Timestamp.fromDate(createdAt!)
          : FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  factory IngredientBatch.fromMap(Map<String, dynamic> map, String docId) {
    DateTime parseDate(dynamic val) {
      if (val is Timestamp) return val.toDate();
      if (val is DateTime) return val;
      if (val is String) return DateTime.tryParse(val) ?? DateTime.now();
      return DateTime.now();
    }

    DateTime? parseNullableDate(dynamic val) {
      if (val == null) return null;
      if (val is Timestamp) return val.toDate();
      if (val is DateTime) return val;
      if (val is String) return DateTime.tryParse(val);
      return null;
    }

    List<String> parseList(dynamic val) {
      if (val is List) return val.map((e) => e.toString().trim()).toList();
      if (val is String && val.trim().isNotEmpty) return [val.trim()];
      return const [];
    }

    return IngredientBatch(
      id: docId,
      ingredientId: (map['ingredientId'] ?? '').toString(),
      ingredientName: map['ingredientName']?.toString(),
      branchIds: parseList(map['branchIds']),
      lotNumber: (map['lotNumber'] ?? '').toString(),
      supplierId: map['supplierId']?.toString(),
      supplierName: map['supplierName']?.toString(),
      purchaseOrderId: map['purchaseOrderId']?.toString(),
      receivedDate: parseDate(map['receivedDate']),
      expiryDate: parseNullableDate(map['expiryDate']),
      quantityReceived: (map['quantityReceived'] as num?)?.toDouble() ?? 0.0,
      quantityRemaining: (map['quantityRemaining'] as num?)?.toDouble() ?? 0.0,
      unit: (map['unit'] ?? '').toString(),
      costPerUnit: (map['costPerUnit'] as num?)?.toDouble() ?? 0.0,
      status: (map['status'] ?? 'active').toString(),
      notes: map['notes']?.toString(),
      createdAt: parseNullableDate(map['createdAt']),
      updatedAt: parseNullableDate(map['updatedAt']),
    );
  }

  factory IngredientBatch.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    return IngredientBatch.fromMap(data, doc.id);
  }

  IngredientBatch copyWith({
    String? id,
    String? ingredientId,
    String? ingredientName,
    List<String>? branchIds,
    String? lotNumber,
    String? supplierId,
    String? supplierName,
    String? purchaseOrderId,
    DateTime? receivedDate,
    DateTime? expiryDate,
    double? quantityReceived,
    double? quantityRemaining,
    String? unit,
    double? costPerUnit,
    String? status,
    String? notes,
  }) {
    return IngredientBatch(
      id: id ?? this.id,
      ingredientId: ingredientId ?? this.ingredientId,
      ingredientName: ingredientName ?? this.ingredientName,
      branchIds: branchIds ?? this.branchIds,
      lotNumber: lotNumber ?? this.lotNumber,
      supplierId: supplierId ?? this.supplierId,
      supplierName: supplierName ?? this.supplierName,
      purchaseOrderId: purchaseOrderId ?? this.purchaseOrderId,
      receivedDate: receivedDate ?? this.receivedDate,
      expiryDate: expiryDate ?? this.expiryDate,
      quantityReceived: quantityReceived ?? this.quantityReceived,
      quantityRemaining: quantityRemaining ?? this.quantityRemaining,
      unit: unit ?? this.unit,
      costPerUnit: costPerUnit ?? this.costPerUnit,
      status: status ?? this.status,
      notes: notes ?? this.notes,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}
