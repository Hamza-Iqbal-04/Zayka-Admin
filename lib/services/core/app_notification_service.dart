import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';

import '../../constants.dart';
import '../../main.dart';
import 'app_feature_service.dart';
import 'feature_access_matrix.dart';
import '../../Widgets/BranchFilterService.dart';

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
  final String status;
  final DateTime? handledAt;
  final String handledBy;
  final String handledByName;
  final String handledAction;
  final Map<String, dynamic> metadata;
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
    required this.status,
    required this.handledAt,
    required this.handledBy,
    required this.handledByName,
    required this.handledAction,
    required this.metadata,
    required this.createdAt,
    required this.createdAtMs,
  });

  factory AppNotificationItem.fromDoc(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final data = doc.data() ?? <String, dynamic>{};
    final createdAtMs = _intValue(data['createdAtMs']);
    final createdAt = _dateValue(data['createdAt']) ??
        (createdAtMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(createdAtMs)
            : DateTime.now());
    final status = (data['status'] ?? 'active').toString().trim().toLowerCase();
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
      status: status.isEmpty ? 'active' : status,
      handledAt: _dateValue(data['handledAt']),
      handledBy: data['handledBy']?.toString() ?? '',
      handledByName: data['handledByName']?.toString() ?? '',
      handledAction: data['handledAction']?.toString() ?? '',
      metadata: data['metadata'] is Map
          ? Map<String, dynamic>.from(data['metadata'] as Map)
          : const <String, dynamic>{},
      createdAt: createdAt,
      createdAtMs:
          createdAtMs > 0 ? createdAtMs : createdAt.millisecondsSinceEpoch,
    );
  }

  bool isReadBy(String userKey) => readBy.contains(userKey);

  bool isDismissedBy(String userKey) => dismissedBy.contains(userKey);

  bool get isHandled => status == 'handled' || handledAt != null;

  bool get isGloballyDismissed => status == 'dismissed';

  bool get isActive => !isHandled && !isGloballyDismissed;

  AppNotificationItem copyWith({
    List<String>? readBy,
    List<String>? dismissedBy,
    String? status,
  }) {
    return AppNotificationItem(
      id: id,
      branchIds: branchIds,
      type: type,
      category: category,
      severity: severity,
      title: title,
      body: body,
      entityType: entityType,
      entityId: entityId,
      routeKey: routeKey,
      targetRoles: targetRoles,
      targetPermissions: targetPermissions,
      readBy: readBy ?? this.readBy,
      dismissedBy: dismissedBy ?? this.dismissedBy,
      status: status ?? this.status,
      handledAt: handledAt,
      handledBy: handledBy,
      handledByName: handledByName,
      handledAction: handledAction,
      metadata: metadata,
      createdAt: createdAt,
      createdAtMs: createdAtMs,
    );
  }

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
  AppFeatureService? _featureService;
  BranchFilterService? _branchFilterService;
  VoidCallback? _scopeListener;
  VoidCallback? _featureListener;
  VoidCallback? _branchFilterListener;
  String _scopeKey = '';
  String _activeScopeId = '';
  String _userKey = '';
  bool _notifyScheduled = false;
  bool _isLoading = false;
  String? _lastError;

  String get currentUserKey => _userKey;
  bool get isLoading => _isLoading;
  String? get lastError => _lastError;

  List<AppNotificationItem> get notifications {
    return _visibleNotifications(includeHandled: false);
  }

  List<AppNotificationItem> get notificationHistory {
    return _visibleNotifications(includeHandled: true);
  }

  List<AppNotificationItem> _visibleNotifications({
    required bool includeHandled,
  }) {
    final scope = _scope;
    if (scope == null || !scope.isLoaded) return const [];
    final items = _itemsById.values
        .where((item) => _isVisibleForScope(item, scope))
        .where((item) => !item.isDismissedBy(_userKey))
        .where((item) => includeHandled || item.isActive)
        .toList()
      ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return List.unmodifiable(items);
  }

  int get unreadCount =>
      notifications.where((item) => !item.isReadBy(_userKey)).length;

  void init(
    UserScopeService scope, {
    AppFeatureService? featureService,
    BranchFilterService? branchFilterService,
  }) {
    if (_scope == scope && _scopeListener != null) {
      _attachFeatureService(featureService);
      _attachBranchFilterService(branchFilterService);
      _configureForScope(scope);
      return;
    }
    if (_scope != null && _scopeListener != null) {
      _scope!.removeListener(_scopeListener!);
    }
    _scope = scope;
    _attachFeatureService(featureService);
    _attachBranchFilterService(branchFilterService);
    _scopeListener = () => _configureForScope(scope);
    scope.addListener(_scopeListener!);
    _configureForScope(scope);
  }

  void _attachBranchFilterService(BranchFilterService? branchFilterService) {
    if (_branchFilterService == branchFilterService && _branchFilterListener != null) return;
    if (_branchFilterService != null && _branchFilterListener != null) {
      _branchFilterService!.removeListener(_branchFilterListener!);
    }
    _branchFilterService = branchFilterService;
    if (branchFilterService == null) {
      _branchFilterListener = null;
      return;
    }
    _branchFilterListener = () {
      final scope = _scope;
      if (scope != null) {
        _configureForScope(scope);
      }
    };
    branchFilterService.addListener(_branchFilterListener!);
  }

  void _attachFeatureService(AppFeatureService? featureService) {
    if (_featureService == featureService && _featureListener != null) return;
    if (_featureService != null && _featureListener != null) {
      _featureService!.removeListener(_featureListener!);
    }
    _featureService = featureService;
    if (featureService == null) {
      _featureListener = null;
      return;
    }
    _featureListener = () => _notifySafely();
    featureService.addListener(_featureListener!);
  }

  Future<void> markRead(String notificationId) async {
    if (_userKey.isEmpty) return;
    final previous = _itemsById[notificationId];
    if (previous == null) return;
    if (!previous.readBy.contains(_userKey)) {
      _itemsById[notificationId] = previous.copyWith(
        readBy: [...previous.readBy, _userKey]..sort(),
      );
      _notifySafely();
    }
    try {
      await _db
          .collection(AppConstants.collectionAppNotifications)
          .doc(notificationId)
          .set({
        'readBy': FieldValue.arrayUnion([_userKey]),
        'lastReadAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (error) {
      if (previous != null) {
        _itemsById[notificationId] = previous;
      }
      _lastError = 'Could not mark notification as read: $error';
      _notifySafely();
      rethrow;
    }
  }

  Future<void> markAllRead() async {
    if (_userKey.isEmpty) return;
    final unread =
        notifications.where((item) => !item.isReadBy(_userKey)).toList();
    if (unread.isEmpty) return;
    final previous = <String, AppNotificationItem>{};
    for (final item in unread.take(400)) {
      previous[item.id] = item;
      _itemsById[item.id] = item.copyWith(
        readBy: [...item.readBy, _userKey]..sort(),
      );
    }
    _notifySafely();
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
    try {
      await batch.commit();
    } catch (error) {
      previous.forEach((id, item) => _itemsById[id] = item);
      _lastError = 'Could not mark notifications as read: $error';
      _notifySafely();
      rethrow;
    }
  }

  Future<void> dismissAll() async {
    if (_userKey.isEmpty) return;
    final active = notifications;
    if (active.isEmpty) return;
    final previous = <String, AppNotificationItem>{};
    for (final item in active.take(400)) {
      previous[item.id] = item;
      _itemsById[item.id] = item.copyWith(
        dismissedBy: [...item.dismissedBy, _userKey]..sort(),
      );
    }
    _notifySafely();
    final batch = _db.batch();
    for (final item in active.take(400)) {
      batch.set(
        _db.collection(AppConstants.collectionAppNotifications).doc(item.id),
        {
          'dismissedBy': FieldValue.arrayUnion([_userKey]),
          'lastDismissedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }
    try {
      await batch.commit();
    } catch (error) {
      previous.forEach((id, item) => _itemsById[id] = item);
      _lastError = 'Could not dismiss notifications: $error';
      _notifySafely();
      rethrow;
    }
  }

  Future<void> dismiss(String notificationId) async {
    if (_userKey.isEmpty) return;
    final previous = _itemsById[notificationId];
    if (previous != null && !previous.dismissedBy.contains(_userKey)) {
      _itemsById[notificationId] = previous.copyWith(
        dismissedBy: [...previous.dismissedBy, _userKey]..sort(),
      );
      _notifySafely();
    }
    try {
      await _db
          .collection(AppConstants.collectionAppNotifications)
          .doc(notificationId)
          .set({
        'dismissedBy': FieldValue.arrayUnion([_userKey]),
        'lastDismissedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (error) {
      if (previous != null) {
        _itemsById[notificationId] = previous;
      }
      _lastError = 'Could not dismiss notification: $error';
      _notifySafely();
      rethrow;
    }
  }

  Future<void> recordLocalError({
    required String title,
    required String body,
    String routeKey = '',
  }) async {
    debugPrint(
      'Suppressed runtime app notification "$title": $body',
    );
  }

  void _configureForScope(UserScopeService scope) {
    if (!scope.isLoaded) return;
    final branchFilter = _branchFilterService;
    final branchIds = _normalized(branchFilter != null
        ? branchFilter.getFilterBranchIds(scope.branchIds)
        : scope.branchIds);
    _userKey = _resolveUserKey(scope);
    final nextScopeKey =
        '${scope.userIdentifier}|${scope.userEmail}|${scope.role}|${scope.isSuperAdmin}|${branchIds.join(',')}';
    if (_scopeKey == nextScopeKey) return;
    _scopeKey = nextScopeKey;

    final currentScopeId = UniqueKey().toString();
    _activeScopeId = currentScopeId;

    _cancelSubscriptions();
    _itemsById.clear();
    _lastError = null;
    _isLoading = true;
    _notifySafely();

    if (!scope.isSuperAdmin && branchIds.isEmpty) {
      _isLoading = false;
      _notifySafely();
      return;
    }

    final base = _db
        .collection(AppConstants.collectionAppNotifications)
        .orderBy('createdAtMs', descending: true);
    if (scope.isSuperAdmin && branchIds.isEmpty) {
      _listen(base.limit(200), currentScopeId);
      return;
    }

    for (var i = 0; i < branchIds.length; i += 10) {
      final end = i + 10 > branchIds.length ? branchIds.length : i + 10;
      final chunk = branchIds.sublist(i, end);
      _listen(base.where('branchIds', arrayContainsAny: chunk).limit(200), currentScopeId);
    }
  }

  void _listen(Query<Map<String, dynamic>> query, String scopeId) {
    _subscriptions.add(
      query.snapshots().listen(
        (snapshot) {
          if (_activeScopeId != scopeId) return;
          _isLoading = false;
          _lastError = null;
          for (final change in snapshot.docChanges) {
            final doc = change.doc;
            if (change.type == DocumentChangeType.removed) {
              _itemsById.remove(doc.id);
              continue;
            }
            try {
              _itemsById[doc.id] = AppNotificationItem.fromDoc(doc);
            } catch (e) {
              debugPrint('Unable to parse app notification ${doc.id}: $e');
            }
          }
          _notifySafely();
        },
        onError: (error) {
          if (_activeScopeId != scopeId) return;
          debugPrint('App notification listener failed: $error');
          _isLoading = false;
          _lastError = error.toString();
          _notifySafely();
        },
      ),
    );
  }

  bool _isVisibleForScope(AppNotificationItem item, UserScopeService scope) {
    if (_isSystemRuntimeNotification(item)) return false;
    final features = _featureService;
    if (features == null || !features.isReadyForUi) return false;
    if (!FeatureAccessMatrix.canShowNotification(
      features,
      routeKey: item.routeKey,
      category: item.category,
    )) {
      return false;
    }
    final branchFilter = _branchFilterService;
    final assignedBranches = (branchFilter != null
            ? branchFilter.getFilterBranchIds(scope.branchIds)
            : scope.branchIds)
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (item.branchIds.isNotEmpty &&
        !item.branchIds
            .any((branchId) => assignedBranches.contains(branchId))) {
      return false;
    }
    if (scope.isSuperAdmin) return true;

    final normalizedRole = _normalizeRole(scope.role);
    final targetRoles = item.targetRoles.map(_normalizeRole).toSet();
    final roleAllowed =
        targetRoles.isEmpty || targetRoles.contains(normalizedRole);
    final permissionAllowed =
        item.targetPermissions.isEmpty || item.targetPermissions.any(scope.can);
    return roleAllowed || permissionAllowed;
  }

  bool _isSystemRuntimeNotification(AppNotificationItem item) {
    final type = item.type.trim().toLowerCase();
    final category = item.category.trim().toLowerCase();
    final entityType = item.entityType.trim().toLowerCase();
    return type == 'app_error' ||
        type == 'runtime_error' ||
        type == 'flutter_error' ||
        type == 'debug_error' ||
        type == 'local_error' ||
        type.startsWith('system_') ||
        type.startsWith('debug_') ||
        type.contains('runtime') ||
        type.contains('debug') ||
        type.contains('flutter_error') ||
        category == 'system' ||
        category == 'debug' ||
        category == 'error' ||
        category.startsWith('system_') ||
        category.startsWith('debug_') ||
        item.severity.trim().toLowerCase() == 'debug' ||
        entityType == 'local_error';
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
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
  }

  @override
  void dispose() {
    if (_scope != null && _scopeListener != null) {
      _scope!.removeListener(_scopeListener!);
    }
    if (_featureService != null && _featureListener != null) {
      _featureService!.removeListener(_featureListener!);
    }
    if (_branchFilterService != null && _branchFilterListener != null) {
      _branchFilterService!.removeListener(_branchFilterListener!);
    }
    _cancelSubscriptions();
    super.dispose();
  }
}
