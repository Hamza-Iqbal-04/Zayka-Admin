import 'package:cloud_firestore/cloud_firestore.dart';

class Supplier {
  final String id;
  final String companyName;
  final String contactPerson;
  final String phone;
  final String email;
  final String address;
  final String notes;
  final List<String> branchIds;
  final List<String> ingredientIds;
  final List<String> supplierCategories;
  final String paymentTerms;
  final int rating;
  final bool isActive;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Supplier({
    required this.id,
    required this.companyName,
    this.contactPerson = '',
    this.phone = '',
    this.email = '',
    this.address = '',
    this.notes = '',
    this.branchIds = const [],
    this.ingredientIds = const [],
    this.supplierCategories = const [],
    this.paymentTerms = 'Net 30',
    this.rating = 0,
    this.isActive = true,
    this.createdAt,
    this.updatedAt,
  });

  factory Supplier.fromMap(String id, Map<String, dynamic> map) {
    return Supplier(
      id: id,
      companyName: map['companyName']?.toString() ?? '',
      contactPerson: map['contactPerson']?.toString() ?? '',
      phone: map['phone']?.toString() ?? '',
      email: map['email']?.toString() ?? '',
      address: map['address']?.toString() ?? '',
      notes: map['notes']?.toString() ?? '',
      branchIds: List<String>.from(map['branchIds'] ?? []),
      ingredientIds: List<String>.from(map['ingredientIds'] ?? []),
      supplierCategories: List<String>.from(map['supplierCategories'] ?? []),
      paymentTerms: map['paymentTerms']?.toString() ?? 'Net 30',
      rating: (map['rating'] as num?)?.toInt() ?? 0,
      isActive: map['isActive'] ?? true,
      createdAt: (map['createdAt'] as Timestamp?)?.toDate(),
      updatedAt: (map['updatedAt'] as Timestamp?)?.toDate(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'companyName': companyName,
      'contactPerson': contactPerson,
      'phone': phone,
      'email': email,
      'address': address,
      'notes': notes,
      'branchIds': branchIds,
      'ingredientIds': ingredientIds,
      'supplierCategories': supplierCategories,
      'paymentTerms': paymentTerms,
      'rating': rating,
      'isActive': isActive,
      'updatedAt': FieldValue.serverTimestamp(),
      if (id.isEmpty) 'createdAt': FieldValue.serverTimestamp(),
    };
  }

  Supplier copyWith({
    String? companyName,
    String? contactPerson,
    String? phone,
    String? email,
    String? address,
    String? notes,
    List<String>? branchIds,
    List<String>? ingredientIds,
    List<String>? supplierCategories,
    String? paymentTerms,
    int? rating,
    bool? isActive,
  }) {
    return Supplier(
      id: id,
      companyName: companyName ?? this.companyName,
      contactPerson: contactPerson ?? this.contactPerson,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      address: address ?? this.address,
      notes: notes ?? this.notes,
      branchIds: branchIds ?? this.branchIds,
      ingredientIds: ingredientIds ?? this.ingredientIds,
      supplierCategories: supplierCategories ?? this.supplierCategories,
      paymentTerms: paymentTerms ?? this.paymentTerms,
      rating: rating ?? this.rating,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  String get initials {
    if (companyName.isEmpty) return 'S';
    final parts = companyName.split(' ');
    if (parts.length > 1) {
      return (parts[0][0] + parts[1][0]).toUpperCase();
    }
    return companyName.substring(0, companyName.length > 1 ? 2 : 1).toUpperCase();
  }
}
