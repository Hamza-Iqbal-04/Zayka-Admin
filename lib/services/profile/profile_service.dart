import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../constants.dart';
import '../../main.dart';

class ProfileService {
  ProfileService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;

  Future<void> updateCurrentProfile({
    required UserScopeService scope,
    required String name,
    required String phone,
    required String qid,
    required String passportNumber,
    required String profileImageUrl,
    Map<String, dynamic>? profileImageMeta,
  }) async {
    final staffId = scope.staffDocumentId.trim();
    if (staffId.isEmpty) {
      throw Exception('Your staff profile could not be identified.');
    }

    final cleanName = _clean(name);
    final cleanPhone = _clean(phone);
    final cleanQid = _clean(qid);
    final cleanPassport = _clean(passportNumber);
    final cleanImageUrl = _clean(profileImageUrl);

    _validate(cleanName, cleanPhone, cleanQid, cleanPassport);

    final user = _auth.currentUser;
    if (user == null) {
      throw Exception('Please sign in again before editing your profile.');
    }

    final docRef = _db.collection(AppConstants.collectionStaff).doc(staffId);
    final snap = await docRef.get().timeout(AppConstants.firestoreTimeout);
    final data = snap.data();
    if (!snap.exists || data == null) {
      throw Exception('Your staff profile no longer exists.');
    }
    if (data['isActive'] != true) {
      throw Exception('Your staff profile is inactive.');
    }
    if (!_matchesAuthenticatedUser(staffId, data, user)) {
      throw Exception('This profile does not match the signed-in account.');
    }

    final updateData = <String, dynamic>{
      'name': cleanName,
      'phone': cleanPhone,
      'qid': cleanQid,
      'passportNumber': cleanPassport,
      'profileImageUrl': cleanImageUrl,
      'profileUpdatedAt': FieldValue.serverTimestamp(),
      'profileUpdatedBy': scope.userIdentifier.isNotEmpty
          ? scope.userIdentifier
          : scope.userEmail,
      'lastUpdated': FieldValue.serverTimestamp(),
      'lastUpdatedBy': scope.userIdentifier.isNotEmpty
          ? scope.userIdentifier
          : scope.userEmail,
    };

    if (profileImageMeta != null) {
      updateData['profileImageMeta'] = profileImageMeta;
    }

    await docRef.update(updateData).timeout(AppConstants.firestoreWriteTimeout);
  }

  void _validate(
    String name,
    String phone,
    String qid,
    String passportNumber,
  ) {
    if (name.length < 2) {
      throw Exception('Name must be at least 2 characters.');
    }
    if (name.length > 80) {
      throw Exception('Name must be 80 characters or less.');
    }
    if (phone.isNotEmpty) {
      final validPhone = RegExp(r'^[0-9+\-\s()]{6,20}$').hasMatch(phone);
      if (!validPhone) {
        throw Exception('Enter a valid phone number.');
      }
    }
    if (qid.length > 40) {
      throw Exception('QID must be 40 characters or less.');
    }
    if (passportNumber.length > 40) {
      throw Exception('Passport number must be 40 characters or less.');
    }
  }

  bool _matchesAuthenticatedUser(
    String staffId,
    Map<String, dynamic> data,
    User user,
  ) {
    final email = _normalizeEmail(user.email);
    final phone = (user.phoneNumber ?? '').trim();
    final uid = user.uid.trim();
    final staffEmail = _normalizeEmail(data['email']?.toString());
    final staffEmailLower = _normalizeEmail(data['emailLowercase']?.toString());
    final staffPhone = (data['phone'] ?? '').toString().trim();
    final staffUid =
        (data['uid'] ?? data['authUid'] ?? data['userId'] ?? '').toString();

    return staffId == uid ||
        (email.isNotEmpty && staffId == email) ||
        (phone.isNotEmpty && staffId == phone) ||
        (email.isNotEmpty &&
            (staffEmail == email || staffEmailLower == email)) ||
        (phone.isNotEmpty && staffPhone == phone) ||
        (uid.isNotEmpty && staffUid == uid);
  }

  String _clean(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');

  String _normalizeEmail(String? value) => (value ?? '').trim().toLowerCase();
}
