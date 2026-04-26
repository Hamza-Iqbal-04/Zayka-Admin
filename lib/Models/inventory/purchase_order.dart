import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

class PurchaseOrderLineItem {
  final String ingredientId;
  final String ingredientName;
  final double orderedQty;
  final double receivedQty;
  final String unit;
  final double unitCost;

  PurchaseOrderLineItem({
    required this.ingredientId,
    required this.ingredientName,
    required this.orderedQty,
    this.receivedQty = 0.0,
    required this.unit,
    required this.unitCost,
  });

  factory PurchaseOrderLineItem.fromMap(Map<String, dynamic> map) {
    return PurchaseOrderLineItem(
      ingredientId: (map['ingredientId'] ?? '').toString(),
      ingredientName: (map['ingredientName'] ?? '').toString(),
      orderedQty: (map['orderedQty'] as num?)?.toDouble() ?? 0.0,
      receivedQty: (map['receivedQty'] as num?)?.toDouble() ?? 0.0,
      unit: (map['unit'] ?? 'units').toString(),
      unitCost: (map['unitCost'] as num?)?.toDouble() ?? 0.0,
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
    };
  }

  double get lineTotal => orderedQty * unitCost;
  double get receivedTotal => receivedQty * unitCost;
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
  final List<PurchaseOrderLineItem> lineItems;
  final double totalAmount;
  final String notes;
  final List<String> branchIds;
  final String createdBy;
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
    required this.lineItems,
    required this.totalAmount,
    this.notes = '',
    required this.branchIds,
    required this.createdBy,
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
      expectedDeliveryDate: (map['expectedDeliveryDate'] as Timestamp?)?.toDate(),
      receivedDate: (map['receivedDate'] as Timestamp?)?.toDate(),
      lineItems: (map['lineItems'] as List? ?? [])
          .map((item) => PurchaseOrderLineItem.fromMap(Map<String, dynamic>.from(item)))
          .toList(),
      totalAmount: (map['totalAmount'] as num?)?.toDouble() ?? 0.0,
      notes: (map['notes'] ?? '').toString(),
      branchIds: List<String>.from(map['branchIds'] ?? []),
      createdBy: (map['createdBy'] ?? '').toString(),
      createdAt: (map['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      history: List<Map<String, dynamic>>.from(map['history'] ?? []),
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
      'expectedDeliveryDate': expectedDeliveryDate != null ? Timestamp.fromDate(expectedDeliveryDate!) : null,
      'receivedDate': receivedDate != null ? Timestamp.fromDate(receivedDate!) : null,
      'lineItems': lineItems.map((i) => i.toMap()).toList(),
      'totalAmount': totalAmount,
      'notes': notes,
      'branchIds': branchIds,
      'createdBy': createdBy,
      'createdAt': Timestamp.fromDate(createdAt),
      'history': history,
    };
  }

  Color get statusColor {
    switch (status) {
      case 'received': return Colors.green;
      case 'partial': return Colors.orange;
      case 'submitted': return Colors.blue;
      case 'draft': return Colors.grey.shade600;
      case 'cancelled': return Colors.red;
      default: return Colors.grey;
    }
  }

  int get itemsCount => lineItems.length;
  
  bool get isEditable => status == 'draft' || status == 'submitted';
  bool get isReceivable => status == 'submitted' || status == 'partial';
}
