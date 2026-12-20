import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';

/// Saved address model for customer profiles
class CustomerSavedAddress {
  final String id;
  final String label; // e.g. "Home", "Office", "Apartment", "Primary"
  final String address; // Full street/area/zone text
  final String? buildingSuite; // Building / Floor / Apt / Suite
  final String? city;
  final String? notes;
  final bool isDefault;
  final double? latitude;
  final double? longitude;

  const CustomerSavedAddress({
    required this.id,
    required this.label,
    required this.address,
    this.buildingSuite,
    this.city,
    this.notes,
    this.isDefault = false,
    this.latitude,
    this.longitude,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'label': label,
      'address': address,
      if (buildingSuite != null && buildingSuite!.isNotEmpty)
        'buildingSuite': buildingSuite,
      if (city != null && city!.isNotEmpty) 'city': city,
      if (notes != null && notes!.isNotEmpty) 'notes': notes,
      'isDefault': isDefault,
      if (latitude != null && longitude != null)
        'geolocation': GeoPoint(latitude!, longitude!),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  factory CustomerSavedAddress.fromMap(Map<String, dynamic> map, {String? defaultId}) {
    final addr = (map['street'] ?? map['address'] ?? map['streetAddress'] ?? map['fullAddress'] ?? '').toString().trim();
    
    String? bSuite = (map['buildingSuite'] ?? map['building'] ?? map['apartment'] ?? map['suite'] ?? map['unit'])?.toString().trim();
    final flat = map['flat']?.toString().trim() ?? '';
    final floor = map['floor']?.toString().trim() ?? '';
    
    final parts = <String>[];
    if (bSuite != null && bSuite.isNotEmpty) parts.add('Bldg: $bSuite');
    if (floor.isNotEmpty) parts.add('Floor: $floor');
    if (flat.isNotEmpty) parts.add('Flat: $flat');
    
    double? lat;
    double? lng;
    
    if (map['geolocation'] is GeoPoint) {
      lat = (map['geolocation'] as GeoPoint).latitude;
      lng = (map['geolocation'] as GeoPoint).longitude;
    } else if (map['location'] is GeoPoint) {
      lat = (map['location'] as GeoPoint).latitude;
      lng = (map['location'] as GeoPoint).longitude;
    }
    
    return CustomerSavedAddress(
      id: (map['id'] ?? map['addressId'] ?? defaultId ?? DateTime.now().millisecondsSinceEpoch.toString()).toString(),
      label: (map['label'] ?? map['tag'] ?? map['title'] ?? 'Address').toString().trim(),
      address: addr,
      buildingSuite: parts.isNotEmpty ? parts.join(', ') : null,
      city: (map['city'] ?? map['area'] ?? map['zone'])?.toString().trim(),
      notes: (map['notes'] ?? map['instructions'] ?? map['deliveryNotes'])?.toString().trim(),
      isDefault: map['isDefault'] == true || map['default'] == true,
      latitude: lat,
      longitude: lng,
    );
  }
}

/// Consolidated customer profile with addresses
class CustomerProfileResult {
  final String? uid;
  final String name;
  final String phone;
  final String? email;
  final List<CustomerSavedAddress> addresses;
  final String collectionName; // 'users' or 'Users'

  const CustomerProfileResult({
    this.uid,
    required this.name,
    required this.phone,
    this.email,
    required this.addresses,
    this.collectionName = 'users',
  });
}

class _CachedProfile {
  final CustomerProfileResult? result;
  final DateTime fetchedAt;
  _CachedProfile(this.result) : fetchedAt = DateTime.now();
  bool get isValid => DateTime.now().difference(fetchedAt) < CustomerAddressLookupService._cacheTtl;
}

/// Service to lookup, harvest, and persist customer delivery addresses.
/// Robust against casing variations ('users' vs 'Users'), multiple phone field names,
/// and historical orders lookup fallback.
class CustomerAddressLookupService {
  CustomerAddressLookupService._();
  static final CustomerAddressLookupService instance = CustomerAddressLookupService._();

  static const int _maxCacheEntries = 30;
  static const Duration _cacheTtl = Duration(minutes: 5);
  final Map<String, _CachedProfile> _cache = {};

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Normalize phone number to remove formatting characters (spaces, dashes, brackets).
  static String normalizePhone(String raw) {
    return raw.replaceAll(RegExp(r'[^\d+]'), '').trim();
  }

  /// Extracts digits only for fuzzy matching
  static String extractDigits(String raw) {
    return raw.replaceAll(RegExp(r'\D'), '');
  }

  /// Query customer profile by phone number. Checks both 'users' and 'Users' collections,
  /// plus historical orders in 'Orders' collection as fallback.
  Future<CustomerProfileResult?> findCustomerByPhone(String rawPhone) async {
    final phone = normalizePhone(rawPhone);
    if (phone.length < 4) return null;
    
    // Check cache
    if (_cache.containsKey(phone)) {
      final cached = _cache[phone]!;
      if (cached.isValid) {
        return cached.result;
      } else {
        _cache.remove(phone);
      }
    }

    final digits = extractDigits(phone);

    try {
      CustomerProfileResult? finalResult;
      
      // 1. Try 'users' and 'Users' collections
      bool hadAnyError = false;
      final collectionsToTry = ['users', 'Users'];
      for (final colName in collectionsToTry) {
        try {
          final profile =
              await _searchCollectionForCustomer(colName, phone, digits);
          if (profile != null) {
            finalResult = profile;
            break;
          }
        } catch (e) {
          hadAnyError = true;
          debugPrint('⚠️ [CustomerAddressLookupService] $colName search failed: $e');
        }
      }

      // 2. Fallback: Search historical orders for this phone number
      if (finalResult == null) {
        try {
          finalResult =
              await _searchHistoricalOrdersForAddresses(phone, digits);
        } catch (e) {
          hadAnyError = true;
          debugPrint('⚠️ [CustomerAddressLookupService] Orders fallback failed: $e');
        }
      }

      // Avoid poisoning the cache with null when all lookups errored out.
      if (finalResult == null && hadAnyError) {
        return null;
      }

      // Update cache
      if (_cache.length >= _maxCacheEntries) {
        // Remove oldest entry
        final oldestKey = _cache.entries
            .reduce((a, b) => a.value.fetchedAt.isBefore(b.value.fetchedAt) ? a : b)
            .key;
        _cache.remove(oldestKey);
      }
      _cache[phone] = _CachedProfile(finalResult);

      return finalResult;
    } catch (e) {
      debugPrint('⚠️ [CustomerAddressLookupService] Search error: $e');
      return null;
    }
  }

  Future<CustomerProfileResult?> _searchCollectionForCustomer(
    String colName,
    String phone,
    String digits,
  ) async {
    try {
      // Search across phone, phoneNumber, mobile fields
      final queries = [
        _db.collection(colName).where('phone', isEqualTo: phone).limit(3),
        _db.collection(colName).where('phoneNumber', isEqualTo: phone).limit(3),
        _db.collection(colName).where('mobile', isEqualTo: phone).limit(3),
      ];

      // Also try with '+' prefix or without '+' prefix if applicable
      if (phone.startsWith('+')) {
        final rawWithoutPlus = phone.substring(1);
        queries.add(_db.collection(colName).where('phone', isEqualTo: rawWithoutPlus).limit(3));
        queries.add(_db.collection(colName).where('phoneNumber', isEqualTo: rawWithoutPlus).limit(3));
      } else if (phone.isNotEmpty) {
        queries.add(_db.collection(colName).where('phone', isEqualTo: '+$phone').limit(3));
        queries.add(_db.collection(colName).where('phoneNumber', isEqualTo: '+$phone').limit(3));
      }

      final snapshots = await Future.wait(
        queries.map((q) => q.get()),
      );

      DocumentSnapshot<Map<String, dynamic>>? matchDoc;
      for (final snap in snapshots) {
        if (snap.docs.isNotEmpty) {
          matchDoc = snap.docs.first;
          break;
        }
      }

      if (matchDoc == null || !matchDoc.exists) return null;

      final data = matchDoc.data() ?? {};
      final name = (data['name'] ?? data['displayName'] ?? data['fullName'] ?? data['userName'] ?? 'Customer').toString().trim();
      final userPhone = (data['phone'] ?? data['phoneNumber'] ?? data['mobile'] ?? phone).toString().trim();
      final userEmail = data['email']?.toString().trim();
      final addresses = <CustomerSavedAddress>[];

      // Parse addresses field if array
      final possibleAddressFields = ['addresses', 'address', 'savedAddresses', 'deliveryAddresses'];
      
      for (final field in possibleAddressFields) {
        final rawVal = data[field];
        if (rawVal is List) {
          for (var i = 0; i < rawVal.length; i++) {
            final item = rawVal[i];
            if (item is Map) {
              final parsed = CustomerSavedAddress.fromMap(Map<String, dynamic>.from(item), defaultId: 'addr_$i');
              if (parsed.address.isNotEmpty) addresses.add(parsed);
            } else if (item is String && item.trim().isNotEmpty) {
              addresses.add(CustomerSavedAddress(
                id: 'addr_$i',
                label: 'Saved Address ${i + 1}',
                address: item.trim(),
              ));
            }
          }
        } else if (rawVal is String && rawVal.trim().isNotEmpty) {
          final singleAddr = rawVal.trim();
          // Make sure it doesn't look like stringified JSON
          if (!singleAddr.startsWith('[{') && !singleAddr.startsWith('{')) {
            final alreadyExists = addresses.any((a) => a.address.toLowerCase() == singleAddr.toLowerCase());
            if (!alreadyExists) {
              addresses.insert(
                0,
                CustomerSavedAddress(
                  id: 'primary_addr',
                  label: 'Default Address',
                  address: singleAddr,
                  buildingSuite: data['buildingSuite']?.toString().trim() ?? data['building']?.toString().trim(),
                  isDefault: true,
                ),
              );
            }
          }
        }
      }

      // Also check subcollection 'addresses' under this doc
      try {
        final subSnap = await _db
            .collection(colName)
            .doc(matchDoc.id)
            .collection('addresses')
            .limit(10)
            .get()
            .timeout(const Duration(seconds: 3));

        for (final subDoc in subSnap.docs) {
          final subData = subDoc.data();
          final parsed = CustomerSavedAddress.fromMap(subData, defaultId: subDoc.id);
          if (parsed.address.isNotEmpty && !addresses.any((a) => a.address.toLowerCase() == parsed.address.toLowerCase())) {
            addresses.add(parsed);
          }
        }
      } catch (e) {
        debugPrint('ℹ️ [CustomerAddressLookupService] Subcollection search info: $e');
      }

      return CustomerProfileResult(
        uid: matchDoc.id,
        name: name.isEmpty ? 'Customer' : name,
        phone: userPhone.isEmpty ? phone : userPhone,
        email: (userEmail != null && userEmail.isNotEmpty) ? userEmail : null,
        addresses: addresses,
        collectionName: colName,
      );
    } catch (e) {
      debugPrint('⚠️ [CustomerAddressLookupService] Error searching $colName: $e');
      return null;
    }
  }

  Future<CustomerProfileResult?> _searchHistoricalOrdersForAddresses(String phone, String digits) async {
    try {
      final snap = await _db
          .collection(AppConstants.collectionOrders)
          .where('customerPhone', isEqualTo: phone)
          .orderBy('createdAt', descending: true)
          .limit(15)
          .get();

      if (snap.docs.isEmpty) return null;

      String name = 'Customer';
      final addresses = <CustomerSavedAddress>[];
      final seenAddresses = <String>{};

      for (final doc in snap.docs) {
        final data = doc.data();
        final docName = (data['customerName'] ?? '').toString().trim();
        if (docName.isNotEmpty && docName != 'Walk-in Customer' && name == 'Customer') {
          name = docName;
        }

        final addrText = (data['deliveryAddress'] ?? data['address'])?.toString().trim();
        final suiteText = (data['deliveryBuildingSuite'] ?? data['buildingSuite'])?.toString().trim();

        if (addrText != null && addrText.isNotEmpty) {
          final key = '${addrText.toLowerCase()}_${suiteText?.toLowerCase() ?? ''}';
          if (!seenAddresses.contains(key)) {
            seenAddresses.add(key);
            addresses.add(CustomerSavedAddress(
              id: doc.id,
              label: 'Previous Order Address (${addresses.length + 1})',
              address: addrText,
              buildingSuite: suiteText,
            ));
          }
        }
      }

      if (addresses.isEmpty && name == 'Customer') return null;

      return CustomerProfileResult(
        name: name,
        phone: phone,
        addresses: addresses,
        collectionName: 'orders_history',
      );
    } catch (e) {
      debugPrint('ℹ️ [CustomerAddressLookupService] Orders history fallback check: $e');
      return null;
    }
  }

  /// Save or append a newly entered address to the customer's Firestore profile
  Future<void> saveAddressToCustomerProfile({
    required String phone,
    required String name,
    required String address,
    String? email,
    String? buildingSuite,
    String? label,
    String? existingUid,
    String? existingCollection,
  }) async {
    final cleanPhone = normalizePhone(phone);
    final cleanAddr = address.trim();
    if (cleanPhone.isEmpty || cleanAddr.isEmpty) return;

    try {
      final colName = existingCollection ?? 'users';
      String targetUid = existingUid ?? '';

      if (targetUid.isEmpty) {
        final snap = await _db.collection('users').where('phone', isEqualTo: cleanPhone).limit(1).get();
        if (snap.docs.isNotEmpty) {
          targetUid = snap.docs.first.id;
        }
      }

      if (targetUid.isNotEmpty) {
        // Fetch existing document to check for duplicates
        final docSnap = await _db.collection(colName).doc(targetUid).get();
        bool isDuplicate = false;

        if (docSnap.exists) {
          final data = docSnap.data()!;
          final existingAddresses = data['addresses'];
          if (existingAddresses is List) {
            for (final existing in existingAddresses) {
              if (existing is Map) {
                final existingAddr = existing['address']?.toString().trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ') ?? '';
                final existingSuite = existing['buildingSuite']?.toString().trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ') ?? '';

                final newAddrLower = cleanAddr.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
                final newSuiteLower = (buildingSuite?.trim() ?? '').toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

                if (existingAddr == newAddrLower && existingSuite == newSuiteLower) {
                  isDuplicate = true;
                  break;
                }
              }
            }
          }
        }

        if (!isDuplicate) {
          final newAddressMap = {
            'id': 'addr_${DateTime.now().millisecondsSinceEpoch}',
            'label': (label != null && label.isNotEmpty) ? label.trim() : 'Delivery Location',
            'address': cleanAddr,
            if (buildingSuite != null && buildingSuite.trim().isNotEmpty)
              'buildingSuite': buildingSuite.trim(),
            'createdAt': Timestamp.now(),
          };

          await _db.collection(colName).doc(targetUid).set({
            if (name.isNotEmpty && name != 'Walk-in Customer') 'name': name.trim(),
            if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
            'phone': cleanPhone,
            'addresses': FieldValue.arrayUnion([newAddressMap]),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));

          // Safely add to subcollection without duplication
          try {
            final subSnap = await _db.collection(colName).doc(targetUid).collection('addresses')
                .where('address', isEqualTo: cleanAddr)
                .limit(1)
                .get();
            if (subSnap.docs.isEmpty) {
              await _db.collection(colName).doc(targetUid).collection('addresses').add(newAddressMap);
            }
          } catch (e) {
            debugPrint('⚠️ [CustomerAddressLookupService] Failed to update subcollection: $e');
          }
        } else {
          // Just update profile metadata
          await _db.collection(colName).doc(targetUid).set({
            if (name.isNotEmpty && name != 'Walk-in Customer') 'name': name.trim(),
            if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
            'phone': cleanPhone,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        }
      } else {
        // Create new customer record in 'users'
        final newAddressMap = {
          'id': 'addr_${DateTime.now().millisecondsSinceEpoch}',
          'label': (label != null && label.isNotEmpty) ? label.trim() : 'Delivery Location',
          'address': cleanAddr,
          if (buildingSuite != null && buildingSuite.trim().isNotEmpty)
            'buildingSuite': buildingSuite.trim(),
          'createdAt': Timestamp.now(),
        };

        final newDocRef = _db.collection('users').doc();
        await newDocRef.set({
          'uid': newDocRef.id,
          'name': name.isEmpty ? 'Customer' : name.trim(),
          if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
          'phone': cleanPhone,
          'addresses': [newAddressMap],
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (e) {
      debugPrint('⚠️ [CustomerAddressLookupService] Error saving address: $e');
      rethrow;
    }
  }

  /// Invalidates the cache for a specific phone number.
  void invalidateCache(String rawPhone) {
    _cache.remove(normalizePhone(rawPhone));
  }

  /// Saves address to profile in the background. Never throws — errors are logged only.
  /// Call this AFTER setting PosService state and closing the dialog.
  void saveAddressToCustomerProfileBackground({
    required String phone,
    required String name,
    required String address,
    String? email,
    String? buildingSuite,
    String? label,
    String? existingUid,
    String? existingCollection,
  }) {
    saveAddressToCustomerProfile(
      phone: phone,
      name: name,
      address: address,
      email: email,
      buildingSuite: buildingSuite,
      label: label,
      existingUid: existingUid,
      existingCollection: existingCollection,
    ).then((_) {
      // Invalidate cache so next lookup gets fresh data
      invalidateCache(phone);
    }).catchError((e, st) {
      debugPrint('⚠️ [CustomerAddressLookupService] Background save failed: $e\n$st');
      // Silently swallowed — order data is safe in Firestore already
    });
  }
}
