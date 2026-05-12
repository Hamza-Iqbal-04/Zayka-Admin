import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';

import '../../constants.dart';
import '../../main.dart';

class AppNotificationItem {
  final String id;
  final List<String> branchIds;
  final String type;
  final String category;
  final String severity;
  final String title;
  final String body;
  final String entityType;
  final String entityId;
  final String routeKey;
  final List<String> targetRoles;
  final List<String> targetPermissions;
  final List<String> readBy;
  final List<String> dismissedBy;
  final DateTime createdAt;
  final int createdAtMs;

  const AppNotificationItem({
    required this.id,
    required this.branchIds,
    required this.type,
    required this.category,
    required this.severity,
    required this.title,
    required this.body,
    required this.entityType,
    required this.entityId,
    required this.routeKey,
    required this.targetRoles,
    required this.targetPermissions,
    required this.readBy,
    required this.dismissedBy,
    required this.createdAt,
    required this.createdAtMs,
  });

  factory AppNotificationItem.fromDoc(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data();
    final createdAtMs = _intValue(data['createdAtMs']);
    final createdAt = _dateValue(data['createdAt']) ??
        (createdAtMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(createdAtMs)
            : DateTime.now());
    return AppNotificationItem(
      id: doc.id,
      branchIds: _stringList(data['branchIds']),
      type: data['type']?.toString() ?? 'general',
      category: data['category']?.toString() ?? 'general',
      severity: data['severity']?.toString() ?? 'info',
      title: data['title']?.toString() ?? 'Notification',
      body: data['body']?.toString() ?? '',
      entityType: data['entityType']?.toString() ?? '',
      entityId: data['entityId']?.toString() ?? '',
      routeKey: data['routeKey']?.toString() ?? '',
      targetRoles: _stringList(data['targetRoles']),
      targetPermissions: _stringList(data['targetPermissions']),
      readBy: _stringList(data['readBy']),
      dismissedBy: _stringList(data['dismissedBy']),
      createdAt: createdAt,
      createdAtMs:
          createdAtMs > 0 ? createdAtMs : createdAt.millisecondsSinceEpoch,
    );
  }

  bool isReadBy(String userKey) => readBy.contains(userKey);

  bool isDismissedBy(String userKey) => dismissedBy.contains(userKey);

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((entry) => entry.toString().trim())
          .where((entry) => entry.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static int _intValue(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static DateTime? _dateValue(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return null;
  }
}

class AppNotificationService extends ChangeNotifier {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final Map<String, AppNotificationItem> _itemsById = {};
  final List<StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>
      _subscriptions = [];

  UserScopeService? _scope;
  VoidCallback? _scopeListener;
  String _scopeKey = '';
  String _userKey = '';
  bool _notifyScheduled = false;

  String get currentUserKey => _userKey;

  List<AppNotificationItem> get notifications {
    final scope = _scope;
    if (scope == null || !scope.isLoaded) return const [];
    final items = _itemsById.values
        .where((item) => _isVisibleForScope(item, scope))
        .where((item) => !item.isDismissedBy(_userKey))
        .toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return List.unmodifiable(items);
  }

  int get unreadCount =>
      notifications.where((item) => !item.isReadBy(_userKey)).length;

  void init(UserScopeService scope) {
    if (_scope == scope && _scopeListener != null) {
      _configureForScope(scope);
      return;
    }
    if (_scope != null && _scopeListener != null) {
      _scope!.removeListener(_scopeListener!);
    }
    _scope = scope;
    _scopeListener = () => _configureForScope(scope);
    scope.addListener(_scopeListener!);
    _configureForScope(scope);
  }

  Future<void> markRead(String notificationId) async {
    if (_userKey.isEmpty) return;
    await _db
        .collection(AppConstants.collectionAppNotifications)
        .doc(notificationId)
        .set({
      'readBy': FieldValue.arrayUnion([_userKey]),
      'lastReadAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> markAllRead() async {
    if (_userKey.isEmpty) return;
    final unread =
        notifications.where((item) => !item.isReadBy(_userKey)).toList();
    if (unread.isEmpty) return;
    final batch = _db.batch();
    for (final item in unread.take(400)) {
      batch.set(
        _db.collection(AppConstants.collectionAppNotifications).doc(item.id),
        {
          'readBy': FieldValue.arrayUnion([_userKey]),
          'lastReadAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }
    await batch.commit();
  }

  Future<void> dismiss(String notificationId) async {
    if (_userKey.isEmpty) return;
    await _db
        .collection(AppConstants.collectionAppNotifications)
        .doc(notificationId)
        .set({
      'dismissedBy': FieldValue.arrayUnion([_userKey]),
      'lastDismissedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> recordLocalError({
    required String title,
    required String body,
    String routeKey = '',
  }) async {
    final scope = _scope;
    if (scope == null || !scope.isLoaded || _userKey.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _db.collection(AppConstants.collectionAppNotifications).add({
      'branchIds': scope.branchIds,
      'type': 'app_error',
      'category': 'system',
      'severity': 'warning',
      'title': title,
      'body': body,
      'entityType': 'local_error',
      'entityId': _userKey,
      'routeKey': routeKey,
      'targetRoles': [scope.role],
      'targetPermissions': <String>[],
      'createdAt': FieldValue.serverTimestamp(),
      'createdAtMs': nowMs,
      'status': 'active',
      'readBy': <String>[],
      'dismissedBy': <String>[],
      'dedupeKey': 'local_error:$_userKey:$nowMs',
    });
  }

  void _configureForScope(UserScopeService scope) {
    if (!scope.isLoaded) return;
    final branchIds = _normalized(scope.branchIds);
    _userKey = _resolveUserKey(scope);
    final nextScopeKey =
        '${scope.userIdentifier}|${scope.userEmail}|${scope.role}|${scope.isSuperAdmin}|${branchIds.join(',')}';
    if (_scopeKey == nextScopeKey) return;
    _scopeKey = nextScopeKey;
    _cancelSubscriptions();
    _itemsById.clear();
    _notifySafely();

    if (!scope.isSuperAdmin && branchIds.isEmpty) return;

    final base = _db.collection(AppConstants.collectionAppNotifications);
    if (scope.isSuperAdmin && branchIds.isEmpty) {
      _listen(base.limit(200));
      return;
    }

    for (var i = 0; i < branchIds.length; i += 10) {
      final end = i + 10 > branchIds.length ? branchIds.length : i + 10;
      final chunk = branchIds.sublist(i, end);
      _listen(base.where('branchIds', arrayContainsAny: chunk).limit(200));
    }
  }

  void _listen(Query<Map<String, dynamic>> query) {
    _subscriptions.add(
      query.snapshots().listen(
        (snapshot) {
          for (final doc in snapshot.docs) {
            try {
              _itemsById[doc.id] = AppNotificationItem.fromDoc(doc);
            } catch (e) {
              debugPrint('Unable to parse app notification ${doc.id}: $e');
            }
          }
          _notifySafely();
        },
        onError: (error) {
          debugPrint('App notification listener failed: $error');
        },
      ),
    );
  }

  bool _isVisibleForScope(AppNotificationItem item, UserScopeService scope) {
    if (scope.isSuperAdmin) return true;
    final assignedBranches = scope.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (item.branchIds.isNotEmpty &&
        !item.branchIds
            .any((branchId) => assignedBranches.contains(branchId))) {
      return false;
    }

    final normalizedRole = _normalizeRole(scope.role);
    final targetRoles = item.targetRoles.map(_normalizeRole).toSet();
    final roleAllowed =
        targetRoles.isEmpty || targetRoles.contains(normalizedRole);
    final permissionAllowed =
        item.targetPermissions.isEmpty || item.targetPermissions.any(scope.can);
    return roleAllowed || permissionAllowed;
  }

  String _resolveUserKey(UserScopeService scope) {
    final candidates = [
      scope.staffDocumentId,
      scope.userIdentifier,
      scope.userEmail,
      scope.role,
    ];
    return candidates
        .map((value) => value.trim())
        .firstWhere((value) => value.isNotEmpty, orElse: () => 'unknown_user');
  }

  String _normalizeRole(String role) => role
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[\s\-]+'), '_')
      .replaceAll('branchmanager', 'branch_admin')
      .replaceAll('branch_manager', 'branch_admin')
      .replaceAll('superadmin', 'super_admin');

  List<String> _normalized(Iterable<String> values) {
    return values
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  void _notifySafely() {
    if (_notifyScheduled || !hasListeners) return;
    _notifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (hasListeners) notifyListeners();
    });
  }

  void _cancelSubscriptions() {
    final subs = List.of(_subscriptions);
    _subscriptions.clear();
    Future.microtask(() {
      for (final sub in subs) {
        sub.cancel();
      }
    });
  }

  @override
  void dispose() {
    if (_scope != null && _scopeListener != null) {
      _scope!.removeListener(_scopeListener!);
    }
    _cancelSubscriptions();
    super.dispose();
  }
}
