// lib/services/core/user_scope_service.dart
// Shared staff role, permission & branch scope service used by both Admin
// (main.dart, which re-exports this class) and the standalone Kiosk app
// (main_kiosk.dart) without coupling Kiosk to Admin UI/workers.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../../Widgets/Permissions.dart';
import '../../constants.dart';
import 'workspace_bootstrap_error.dart';

class UserScopeService with ChangeNotifier {
  UserScopeService({FirebaseFirestore? db}) : _injectedDb = db;

  final FirebaseFirestore? _injectedDb;
  FirebaseFirestore get _db => _injectedDb ?? FirebaseFirestore.instance;
  static const Duration _scopeLookupTimeout = Duration(seconds: 12);
  StreamSubscription? _scopeSubscription;
  StreamSubscription? _branchSubscription;
  List<String> _explicitBranchIds = [];
  String _staffDocumentId = '';
  String _role = 'unknown';
  List<String> _branchIds = [];
  Map<String, bool> _permissions = {};
  bool _isLoaded = false;
  bool _isAccountMissing = false;
  bool _isRecoverableScopeError = false;
  bool _isCacheRecoveryScopeError = false;
  String _errorMessage = '';
  String _userEmail = '';
  String _userIdentifier = '';
  DocumentReference? _staffRef;
  bool _hasAcceptedTerms = false;
  String _displayName = '';
  String _phone = '';
  String _profileImageUrl = '';
  String _qid = '';
  String _passportNumber = '';

  String get role => _role;
  List<String> get branchIds => _branchIds;
  String get userEmail => _userEmail;
  String get userIdentifier => _userIdentifier;
  String get displayName => _displayName;
  String get phone => _phone;
  String get profileImageUrl => _profileImageUrl;
  String get qid => _qid;
  String get passportNumber => _passportNumber;
  String get staffDocumentId => _staffDocumentId;
  DocumentReference? get staffRef => _staffRef;
  bool get hasAcceptedTerms => _hasAcceptedTerms;
  bool get isLoaded => _isLoaded;
  bool get isAccountMissing => _isAccountMissing;
  bool get isRecoverableScopeError => _isRecoverableScopeError;
  bool get isCacheRecoveryScopeError => _isCacheRecoveryScopeError;
  String get errorMessage => _errorMessage;
  bool get isSuperAdmin => _isSuperAdminRole(_role);
  bool get isDevAdmin => _isDevAdminRole(_role);
  Map<String, bool> get permissions => _permissions;

  static const Set<String> _nonKioskRoles = {
    'super_admin',
    'superadmin',
    'dev_admin',
    'branch_admin',
    'admin',
    'manager',
    'branch_manager',
    'owner',
    'sales',
    'sales_agent',
  };

  bool get isPosOnlyUser {
    if (isSuperAdmin || isDevAdmin) return false;
    final normalized = _normalizeRole(_role);
    if (_nonKioskRoles.contains(normalized)) return false;
    if (_hasAnyAdminPermission() || can(Permissions.canViewKitchenDisplay)) {
      return false;
    }
    return normalized == 'cashier' || can(Permissions.canManagePOS);
  }

  bool get isKitchenOnlyUser {
    if (isSuperAdmin || isDevAdmin) return false;
    final normalized = _normalizeRole(_role);
    if (_nonKioskRoles.contains(normalized)) return false;
    if (_hasAnyAdminPermission() || can(Permissions.canManagePOS)) {
      return false;
    }
    return normalized == 'chef' || can(Permissions.canViewKitchenDisplay);
  }

  bool _hasAnyAdminPermission() {
    const adminKeys = [
      Permissions.canViewDashboard,
      Permissions.canViewAnalytics,
      Permissions.canManageAnalytics,
      Permissions.canManageOrders,
      Permissions.canManageInventory,
      Permissions.canManageIngredients,
      Permissions.canManagePurchases,
      Permissions.canMakePurchaseOrder,
      Permissions.canManageWaste,
      Permissions.canManageRiders,
      Permissions.canManageManualAssignment,
      Permissions.canManageSettings,
      Permissions.canManageStaff,
      Permissions.canManageCoupons,
      Permissions.canManagePromotions,
      Permissions.canManageCustomerOutreach,
      Permissions.canManageExpenses,
      Permissions.canManageCentralKitchen,
      Permissions.canManageAttendance,
      Permissions.canManagePayroll,
      Permissions.canManageWallet,
    ];
    return adminKeys.any(can);
  }

  @visibleForTesting
  void setRoleAndPermissionsForTesting({
    required String role,
    Map<String, bool>? permissions,
  }) {
    _role = _normalizeRole(role);
    _permissions = Map<String, bool>.from(permissions ?? const <String, bool>{});
    _isLoaded = true;
    notifyListeners();
  }

  int _scopeLoadGeneration = 0;

  bool _isSuperAdminRole(String? role) {
    final r = _normalizeRole(role);
    return r == 'super_admin' || r == 'superadmin';
  }

  bool _isDevAdminRole(String? role) {
    final r = _normalizeRole(role);
    return r == 'dev_admin';
  }

  Future<bool> loadUserScope(User? user, [Object? authService]) async {
    if (user == null) return false;
    final nextIdentifier = _authIdentifier(user);
    if (_isLoaded && _userIdentifier == nextIdentifier) return true;
    final loadGeneration = ++_scopeLoadGeneration;
    await _scopeSubscription?.cancel();
    _scopeSubscription = null;
    await _branchSubscription?.cancel();
    _branchSubscription = null;
    _isLoaded = false;
    _isAccountMissing = false;
    _isRecoverableScopeError = false;
    _isCacheRecoveryScopeError = false;
    _errorMessage = '';
    _role = 'unknown';
    _branchIds = [];
    _explicitBranchIds = [];
    _permissions = {};
    _staffDocumentId = '';
    _displayName = '';
    _phone = '';
    _profileImageUrl = '';
    _qid = '';
    _passportNumber = '';
    _userEmail = _normalizeEmail(user.email);
    _userIdentifier = nextIdentifier;
    notifyListeners();
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        if (kIsWeb) {
          await Future.delayed(
            Duration(milliseconds: attempt == 0 ? 300 : 200),
          );
        }
        if (!_isCurrentScopeLoad(loadGeneration, nextIdentifier)) return false;
        if (_userIdentifier.isEmpty) {
          throw Exception('User identifier (email or phone) is null.');
        }
        final staffSnap = await _findStaffDocument(user);
        if (!_isCurrentScopeLoad(loadGeneration, nextIdentifier)) return false;
        if (staffSnap == null || !staffSnap.exists) {
          _markAccountMissing(
            'No staff profile was found for ${_userEmail.isNotEmpty ? _userEmail : _userIdentifier}. '
            'Create the staff document using the login email as the document ID, or save the same email in the staff record.',
          );
          return false;
        }
        final data = staffSnap.data();
        if (data?['isActive'] != true) {
          _markAccountMissing(
            'This staff account is inactive. Please activate the staff profile or contact the super administrator.',
          );
          return false;
        }
        _staffDocumentId = staffSnap.id;
        _staffRef = staffSnap.reference;
        await _ensureStaffAuthClaims(user, staffSnap);
        await _applyData(data, notify: false);
        if (!_isCurrentScopeLoad(loadGeneration, nextIdentifier)) return false;
        if (!isSuperAdmin && !isDevAdmin && _branchIds.isEmpty) {
          _markAccountMissing(
            'This staff account is active but has no branch assignment. Assign at least one branch and try again.',
          );
          return false;
        }
        try {
          _scopeSubscription = staffSnap.reference.snapshots().listen(
                (snapshot) => _handleScopeUpdate(snapshot, authService),
                onError: (error) => _handleScopeError(error, authService),
              );
        } catch (e) {
          debugPrint(
              '⚠️ [UserScopeService] Ignored listener attachment error (likely hot restart): $e');
        }
        _isLoaded = true;
        _isAccountMissing = false;
        _isRecoverableScopeError = false;
        _isCacheRecoveryScopeError = false;
        _errorMessage = '';
        notifyListeners();
        return true;
      } catch (e) {
        if (!_isCurrentScopeLoad(loadGeneration, nextIdentifier)) return false;
        if (attempt == 0 && isRecoverableWorkspaceLoadError(e)) {
          debugPrint(
              '⚠️ [UserScopeService] Transient scope load failure, retrying once: $e');
          continue;
        }
        debugPrint('Error loading user scope: $e');
        await _scopeSubscription?.cancel();
        _scopeSubscription = null;
        await _branchSubscription?.cancel();
        _branchSubscription = null;
        _role = 'unknown';
        _branchIds = [];
        _explicitBranchIds = [];
        _permissions = {};
        _displayName = '';
        _phone = '';
        _profileImageUrl = '';
        _qid = '';
        _passportNumber = '';
        _staffRef = null;
        _hasAcceptedTerms = false;
        _isLoaded = false;
        _isAccountMissing = false;
        _isRecoverableScopeError = isRecoverableWorkspaceLoadError(e);
        _isCacheRecoveryScopeError = isFirestoreWebCacheError(e);
        _errorMessage = _friendlyScopeError(e);
        notifyListeners();
        return false;
      }
    }
    return false;
  }

  bool _isCurrentScopeLoad(int generation, String identifier) =>
      _scopeLoadGeneration == generation && _userIdentifier == identifier;
  String _authIdentifier(User user) {
    final email = _normalizeEmail(user.email);
    if (email.isNotEmpty) return email;
    return (user.phoneNumber ?? user.uid).trim();
  }

  String _normalizeEmail(String? value) => (value ?? '').trim().toLowerCase();
  String _safeDocIdSegment(String value) {
    final sanitized = value
        .trim()
        .replaceAll('/', '_')
        .replaceAll(RegExp(r'[^A-Za-z0-9@._-]'), '_');
    return sanitized.isEmpty ? 'unknown' : sanitized;
  }

  Future<void> _ensureStaffAuthClaims(
    User user,
    DocumentSnapshot<Map<String, dynamic>> staffSnap,
  ) async {
    final docId = staffSnap.id.trim();
    if (docId.isEmpty) return;

    try {
      var tokenResult =
          await user.getIdTokenResult().timeout(const Duration(seconds: 4));
      var claimStaffDocId =
          tokenResult.claims?['staffDocId']?.toString().trim() ?? '';
      if (claimStaffDocId == docId) return;

      final callable = FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('syncMyStaffClaims');
      final response = await callable.call().timeout(const Duration(seconds: 8));
      final responseData = response.data is Map
          ? Map<String, dynamic>.from(response.data as Map)
          : const <String, dynamic>{};
      if (responseData['staffDocId']?.toString().trim() != docId) {
        throw StateError(
          'The signed-in account resolved to a different staff profile. Contact an administrator.',
        );
      }
      final refreshed =
          await user.getIdTokenResult(true).timeout(const Duration(seconds: 8));
      final refreshedStaffDocId =
          refreshed.claims?['staffDocId']?.toString().trim() ?? '';
      if (refreshedStaffDocId != docId) {
        throw StateError(
          'Staff permissions are still synchronizing. Refresh the screen and try again.',
        );
      }
    } catch (e) {
      debugPrint(
        '⚠️ [UserScopeService] Claim sync skipped for ${staffSnap.reference.path}: $e',
      );
      try {
        final latest = await user.getIdTokenResult().timeout(
              const Duration(seconds: 3),
            );
        final latestStaffDocId =
            latest.claims?['staffDocId']?.toString().trim() ?? '';
        if (latestStaffDocId == docId) return;
      } catch (_) {}
      rethrow;
    }
  }

  Future<DocumentSnapshot<Map<String, dynamic>>?> _findStaffDocument(
      User user) async {
    final email = _normalizeEmail(user.email);
    final rawEmail = (user.email ?? '').trim();
    final uid = user.uid.trim();
    final phone = (user.phoneNumber ?? '').trim();
    final candidates = <_StaffDocCandidate>[];
    final seen = <String>{};
    void addCandidate(String collection, String id) {
      final clean = id.trim();
      if (clean.isEmpty) return;
      final key = '$collection/$clean';
      if (seen.add(key)) {
        candidates.add(_StaffDocCandidate(collection, clean));
      }
    }

    for (final collection in const [AppConstants.collectionStaff, 'Staff']) {
      addCandidate(collection, email);
      addCandidate(collection, _safeDocIdSegment(email));
      addCandidate(collection, rawEmail);
      addCandidate(collection, _safeDocIdSegment(rawEmail));
      addCandidate(collection, uid);
      addCandidate(collection, phone);
    }
    FirebaseException? permissionError;
    for (final candidate in candidates) {
      try {
        final snap = await _db
            .collection(candidate.collection)
            .doc(candidate.id)
            .get()
            .timeout(_scopeLookupTimeout);
        if (snap.exists) return snap;
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') {
          permissionError = e;
          continue;
        }
        rethrow;
      }
    }
    for (final collection in const [AppConstants.collectionStaff, 'Staff']) {
      final byEmail = await _queryStaffByField(
        collection: collection,
        field: 'email',
        value: email,
        user: user,
      );
      if (byEmail != null) return byEmail;
      if (rawEmail.isNotEmpty && rawEmail != email) {
        final byRawEmail = await _queryStaffByField(
          collection: collection,
          field: 'email',
          value: rawEmail,
          user: user,
        );
        if (byRawEmail != null) return byRawEmail;
      }
      final byEmailLowercase = await _queryStaffByField(
        collection: collection,
        field: 'emailLowercase',
        value: email,
        user: user,
      );
      if (byEmailLowercase != null) return byEmailLowercase;
      if (phone.isNotEmpty) {
        final byPhone = await _queryStaffByField(
          collection: collection,
          field: 'phone',
          value: phone,
          user: user,
        );
        if (byPhone != null) return byPhone;
      }
    }
    if (permissionError != null) {
      throw permissionError;
    }
    return null;
  }

  Future<DocumentSnapshot<Map<String, dynamic>>?> _queryStaffByField({
    required String collection,
    required String field,
    required String value,
    required User user,
  }) async {
    if (value.trim().isEmpty) return null;
    try {
      final snap = await _db
          .collection(collection)
          .where(field, isEqualTo: value)
          .limit(3)
          .get()
          .timeout(_scopeLookupTimeout);
      if (snap.docs.isEmpty) return null;
      final matches = snap.docs
          .where((doc) => _staffDataMatchesAuth(doc.data(), user))
          .toList();
      final activeMatches =
          matches.where((doc) => doc.data()['isActive'] == true).toList();
      if (activeMatches.isNotEmpty) return activeMatches.first;
      if (matches.isNotEmpty) return matches.first;
      return null;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied' || e.code == 'failed-precondition') {
        debugPrint(
            '⚠️ [UserScopeService] Staff fallback query blocked ($collection.$field): ${e.code}');
        return null;
      }
      rethrow;
    }
  }

  bool _staffDataMatchesAuth(Map<String, dynamic> data, User user) {
    final authEmail = _normalizeEmail(user.email);
    final authPhone = (user.phoneNumber ?? '').trim();
    final uid = user.uid.trim();
    final staffEmail = _normalizeEmail(data['email']?.toString());
    final staffEmailLower = _normalizeEmail(data['emailLowercase']?.toString());
    final staffPhone = (data['phone'] ?? '').toString().trim();
    final staffUid = (data['uid'] ?? data['authUid'] ?? data['userId'] ?? '')
        .toString()
        .trim();
    return (authEmail.isNotEmpty &&
            (staffEmail == authEmail || staffEmailLower == authEmail)) ||
        (authPhone.isNotEmpty && staffPhone == authPhone) ||
        (uid.isNotEmpty && staffUid == uid);
  }

  void _markAccountMissing(String message) {
    _isLoaded = false;
    _isAccountMissing = true;
    _isRecoverableScopeError = false;
    _isCacheRecoveryScopeError = false;
    _errorMessage = message;
    notifyListeners();
  }

  String _friendlyScopeError(Object error) {
    final text = error.toString();
    if (text.contains('TimeoutException')) {
      return 'Credential verification timed out. Please check the internet connection and reload the app.';
    }
    if (text.contains('permission-denied')) {
      return 'Your login succeeded, but Firestore rejected the staff profile lookup. Make sure the staff document ID or email matches the authenticated email.';
    }
    return friendlyWorkspaceLoadError(error);
  }

  void clearLoadError() {
    if (_errorMessage.isEmpty &&
        !_isRecoverableScopeError &&
        !_isCacheRecoveryScopeError) {
      return;
    }
    _errorMessage = '';
    _isRecoverableScopeError = false;
    _isCacheRecoveryScopeError = false;
    notifyListeners();
  }

  Future<void> _applyData(Map<String, dynamic>? data,
      {bool notify = true}) async {
    if (data == null) return;
    _role = _normalizeRole(
      (data['role'] ?? data['roleNormalized'] ?? data['staffType'])?.toString(),
    );
    _permissions = _normalizePermissions(data['permissions']);
    _displayName = (data['name'] ?? '').toString().trim();
    _phone = (data['phone'] ?? '').toString().trim();
    _profileImageUrl = (data['profileImageUrl'] ??
            data['photoUrl'] ??
            data['photoURL'] ??
            data['avatarUrl'] ??
            '')
        .toString()
        .trim();
    _qid = (data['qid'] ?? '').toString().trim();
    _passportNumber = (data['passportNumber'] ?? '').toString().trim();
    _hasAcceptedTerms = data['hasAcceptedTerms'] == true;
    _explicitBranchIds = _normalizeStaffBranchIds(data);
    if (_isSuperAdminRole(_role) || _isDevAdminRole(_role)) {
      _startBranchListener();
    } else {
      _branchSubscription?.cancel();
      _branchSubscription = null;
      _branchIds = await _resolveBranchIds(_explicitBranchIds);
    }
    if (notify) notifyListeners();
  }

  Future<void> acceptTerms() async {
    if (_staffRef == null) return;
    await _staffRef!.update({
      'hasAcceptedTerms': true,
      'acceptedTermsAt': FieldValue.serverTimestamp(),
    });
    _hasAcceptedTerms = true;
    notifyListeners();
  }

  String _normalizeRole(String? role) {
    final normalized = (role ?? 'unknown')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    switch (normalized) {
      case 'superadmin':
      case 'super_admin':
        return 'super_admin';
      case 'devadmin':
      case 'dev_admin':
      case 'developer':
      case 'master':
        return 'dev_admin';
      case 'branchadmin':
      case 'branch_admin':
      case 'branch_manager':
      case 'branchmanager':
        return 'branch_admin';
      case 'cashier':
      case 'pos_user':
      case 'pos_operator':
      case 'pos_cashier':
      case 'pos_staff':
      case 'cashier_staff':
      case 'counter':
      case 'counter_staff':
      case 'pos':
        return 'cashier';
      case 'chef':
      case 'kitchen':
      case 'kitchen_staff':
      case 'kitchenstaff':
        return 'chef';
      case 'manager':
      case 'server':
      case 'driver':
        return normalized;
      default:
        return normalized.isEmpty ? 'unknown' : normalized;
    }
  }

  List<String> _normalizeStringList(dynamic raw) {
    if (raw is! Iterable) return [];
    return raw
        .map((value) => value.toString().trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList();
  }

  List<String> _normalizeStaffBranchIds(Map<String, dynamic> data) {
    final values = <dynamic>[];
    for (final key in const ['branchIds', 'assignedBranchIds', 'branchId']) {
      final raw = data[key];
      if (raw is Iterable && raw is! String) {
        values.addAll(raw);
      } else if (raw != null) {
        values.add(raw);
      }
    }
    return _normalizeStringList(values);
  }

  Map<String, bool> _normalizePermissions(dynamic raw) {
    final normalized = <String, bool>{};
    if (raw is Map) {
      raw.forEach((key, value) {
        final permissionKey = key.toString().trim();
        if (permissionKey.isEmpty) return;
        if (value is bool) {
          normalized[permissionKey] = value;
        } else if (value is num) {
          normalized[permissionKey] = value != 0;
        } else if (value is String) {
          final lowered = value.trim().toLowerCase();
          normalized[permissionKey] =
              lowered == 'true' || lowered == 'yes' || lowered == '1';
        }
      });
    }
    _permissionAliases.forEach((canonical, aliases) {
      final hasAlias = aliases.any((alias) => normalized[alias] == true);
      if (hasAlias && normalized[canonical] != true) {
        normalized[canonical] = true;
      }
    });
    return normalized;
  }

  static const Map<String, List<String>> _permissionAliases = {
    Permissions.canViewDashboard: [
      'dashboard',
      'analytics',
      Permissions.canViewAnalytics,
      Permissions.canManageAnalytics,
    ],
    Permissions.canViewAnalytics: [
      'analytics',
      'reports',
      Permissions.canViewDashboard,
      Permissions.canManageAnalytics,
    ],
    Permissions.canManageAnalytics: [
      'analytics',
      'reports',
      Permissions.canViewAnalytics,
      Permissions.canViewDashboard,
    ],
    Permissions.canManagePOS: ['pos', 'cashier', 'sales'],
    Permissions.canViewKitchenDisplay: [
      'kds',
      'kitchen',
      'kitchenDisplay',
    ],
    Permissions.canManageOrders: ['orders', 'order'],
    Permissions.canManageInventory: ['inventory', 'stock'],
    Permissions.canManageIngredients: ['ingredients', 'recipes', 'inventory'],
    Permissions.canManagePurchases: [
      'purchases',
      'purchase',
      'procurement',
      'suppliers',
    ],
    Permissions.canMakePurchaseOrder: [
      'canMakePurchase',
      'canCreatePurchaseOrder',
      'purchaseOrder',
    ],
    Permissions.canManageAttendance: ['attendance', 'timeClock', 'clock'],
    Permissions.canManagePayroll: ['payroll', 'salary'],
    Permissions.canManageExpenses: ['expenses', 'expense', 'finance'],
    Permissions.canManageRiders: ['riders', 'drivers', 'delivery'],
    Permissions.canManageManualAssignment: [
      'manualAssignment',
      'assignment',
      'riderAssignment',
    ],
    Permissions.canManageSettings: ['settings', 'setup'],
    Permissions.canManageCoupons: ['coupons', 'offers', 'promotions'],
    Permissions.canManageCentralKitchen: [
      'centralKitchen',
      'central_kitchen',
      'ck',
    ],
    Permissions.canManageStaff: ['staff', 'hr', 'employees'],
  };

  Future<List<String>> _resolveBranchIds(List<String> rawIds) async {
    final cleaned = rawIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (cleaned.isEmpty) return [];
    try {
      final branchSnap = await _db
          .collection(AppConstants.collectionBranch)
          .get()
          .timeout(const Duration(seconds: 8));
      final byId = <String, String>{};
      final byName = <String, String>{};
      for (final doc in branchSnap.docs) {
        byId[_branchLookupKey(doc.id)] = doc.id;
        final data = doc.data();
        final name = data['name']?.toString() ?? '';
        if (name.trim().isNotEmpty) byName[_branchLookupKey(name)] = doc.id;
      }
      return cleaned
          .map((id) =>
              byId[_branchLookupKey(id)] ?? byName[_branchLookupKey(id)])
          .whereType<String>()
          .toSet()
          .toList();
    } catch (e) {
      debugPrint('⚠️ [UserScopeService] Branch alias resolution skipped: $e');
      return cleaned;
    }
  }

  String _branchLookupKey(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');

  void _startBranchListener() {
    _branchSubscription?.cancel();
    _branchSubscription = _db
        .collection(AppConstants.collectionBranch)
        .snapshots()
        .listen((snapshot) {
      final allExistingIds = snapshot.docs.map((doc) => doc.id).toSet();
      final List<String> newList;
      if (isSuperAdmin || isDevAdmin) {
        newList = allExistingIds.toList();
      } else if (_explicitBranchIds.isNotEmpty) {
        newList = allExistingIds
            .where((id) => _explicitBranchIds.contains(id))
            .toList();
      } else {
        newList = allExistingIds.toList();
      }
      if (newList.length != _branchIds.length ||
          !newList.toSet().containsAll(_branchIds)) {
        _branchIds = newList;
        debugPrint(
            '🔄 [BranchSync] Branch list updated: ${_branchIds.length} branches');
        notifyListeners();
      }
    }, onError: (error) {
      debugPrint('⚠️ [BranchSync] Branch listener error: $error');
    });
  }

  void _handleScopeUpdate(
      DocumentSnapshot snapshot, Object? authService) async {
    if (!snapshot.exists) {
      _markAccountMissing(
        'Your staff profile was removed while you were signed in. Please contact the super administrator.',
      );
      _isLoaded = false;
      return;
    }
    final data = snapshot.data() as Map<String, dynamic>?;
    if (data?['isActive'] != true) {
      _markAccountMissing(
        'This staff account has been deactivated. Please contact the super administrator.',
      );
      _isLoaded = false;
      return;
    }
    _isLoaded = true;
    _isAccountMissing = false;
    _errorMessage = '';
    await _applyData(data, notify: false);
    notifyListeners();
  }

  bool can(String permissionKey) {
    if (isDevAdmin) return true;
    if (isSuperAdmin) return true;
    if (permissionKey == Permissions.canManagePOS &&
        _normalizeRole(_role) == 'cashier') {
      return true;
    }
    if (_permissions[permissionKey] == true) return true;
    return (_permissionAliases[permissionKey] ?? const [])
        .any((alias) => _permissions[alias] == true);
  }

  void _handleScopeError(Object error, Object? authService) {
    debugPrint('Scope Error: $error');
  }

  Future<void> clearScope() async {
    _scopeLoadGeneration++;
    await _scopeSubscription?.cancel();
    _scopeSubscription = null;
    await _branchSubscription?.cancel();
    _branchSubscription = null;
    _role = 'unknown';
    _branchIds = [];
    _explicitBranchIds = [];
    _permissions = {};
    _staffDocumentId = '';
    _displayName = '';
    _phone = '';
    _profileImageUrl = '';
    _qid = '';
    _passportNumber = '';
    _isLoaded = false;
    _isAccountMissing = false;
    _isRecoverableScopeError = false;
    _isCacheRecoveryScopeError = false;
    _errorMessage = '';
    _userEmail = '';
    _userIdentifier = '';
    notifyListeners();
  }
}

class _StaffDocCandidate {
  final String collection;
  final String id;
  const _StaffDocCandidate(this.collection, this.id);
}
