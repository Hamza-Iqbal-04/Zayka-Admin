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
  final double ratingAvg;
  final double etaRatingAvg;
  final double qualityRatingAvg;
  final int ratingCount;
  final DateTime? lastRatedAt;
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
    this.ratingAvg = 0,
    this.etaRatingAvg = 0,
    this.qualityRatingAvg = 0,
    this.ratingCount = 0,
    this.lastRatedAt,
    this.isActive = true,
    this.createdAt,
    this.updatedAt,
  });

  factory Supplier.fromMap(String id, Map<String, dynamic> map) {
    final rating = _intValue(map['rating']);
    return Supplier(
      id: id,
      companyName: map['companyName']?.toString() ?? '',
      contactPerson: map['contactPerson']?.toString() ?? '',
      phone: map['phone']?.toString() ?? '',
      email: map['email']?.toString() ?? '',
      address: map['address']?.toString() ?? '',
      notes: map['notes']?.toString() ?? '',
      branchIds: _stringList(map['branchIds']),
      ingredientIds: _stringList(map['ingredientIds']),
      supplierCategories: _stringList(map['supplierCategories']),
      paymentTerms: map['paymentTerms']?.toString() ?? 'Net 30',
      rating: rating,
      ratingAvg: _doubleValue(map['ratingAvg'], rating.toDouble()),
      etaRatingAvg: _doubleValue(map['etaRatingAvg'], 0),
      qualityRatingAvg: _doubleValue(map['qualityRatingAvg'], 0),
      ratingCount: _intValue(map['ratingCount']),
      lastRatedAt: _dateValue(map['lastRatedAt']),
      isActive: map['isActive'] ?? true,
      createdAt: _dateValue(map['createdAt']),
      updatedAt: _dateValue(map['updatedAt']),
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
      if (lastRatedAt != null) 'lastRatedAt': Timestamp.fromDate(lastRatedAt!),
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
    double? ratingAvg,
    double? etaRatingAvg,
    double? qualityRatingAvg,
    int? ratingCount,
    DateTime? lastRatedAt,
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
      ratingAvg: ratingAvg ?? this.ratingAvg,
      etaRatingAvg: etaRatingAvg ?? this.etaRatingAvg,
      qualityRatingAvg: qualityRatingAvg ?? this.qualityRatingAvg,
      ratingCount: ratingCount ?? this.ratingCount,
      lastRatedAt: lastRatedAt ?? this.lastRatedAt,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  String get initials {
    final clean = companyName.trim();
    if (clean.isEmpty) return 'S';
    final parts = clean
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.length > 1) {
      return (parts[0][0] + parts[1][0]).toUpperCase();
    }
    final first = parts.first;
    return first.substring(0, first.length > 1 ? 2 : 1).toUpperCase();
  }

  double get effectiveRating => hasReceiptRatings ? ratingAvg : 0;

  bool get hasReceiptRatings => ratingCount > 0;

  static double _doubleValue(dynamic value, double fallback) {
    if (value is num && value.isFinite) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return fallback;
  }

  static int _intValue(dynamic value) {
    if (value is num && value.isFinite) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  static DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value);
    return null;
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
