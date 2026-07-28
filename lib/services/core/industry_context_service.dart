import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../Models/industry_model.dart';
import '../../utils/industry_strings.dart';
import 'safe_change_notifier.dart';

class IndustryContextService extends ChangeNotifier {
  static const String _cacheKey = 'qore_industry_type_v1';
  static const String configCollection = 'config';
  static const String configDocument = 'app_config';
  static const String auditCollection = 'app_feature_audit';

  IndustryContextService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance {
    _authSubscription = _auth.authStateChanges().listen((user) {
      if (_disposed) return;
      if (user == null) {
        unawaited(stopListening());
        return;
      }
      if (_subscription != null) {
        unawaited(restartListening());
      }
    });
    unawaited(_loadFromCache());
  }

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _subscription;
  StreamSubscription<User?>? _authSubscription;

  IndustryType _industry = IndustryType.food;
  bool _isLoaded = false;
  bool _isSaving = false;
  bool _disposed = false;
  final SafeChangeNotifierDispatch _notifyDispatch = SafeChangeNotifierDispatch();

  IndustryType get currentIndustry => _industry;
  IndustryType get industry => _industry;
  bool get isLoaded => _isLoaded;
  bool get isSaving => _isSaving;
  bool get isFood => _industry.isFood;
  IndustryStrings get strings => IndustryStrings(_industry);

  DocumentReference<Map<String, dynamic>> get _configRef =>
      _db.collection(configCollection).doc(configDocument);

  Future<void> _loadFromCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedId = prefs.getString(_cacheKey);
      if (cachedId != null && cachedId.isNotEmpty) {
        _industry = IndustryTypeExtension.fromId(cachedId);
        _isLoaded = true;
        _notifySafely();
      }
    } catch (e) {
      debugPrint('ℹ️ [IndustryContextService] Cache read error: $e');
    }
  }

  Future<void> _saveToCache(IndustryType type) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey, type.id);
    } catch (e) {
      debugPrint('⚠️ [IndustryContextService] Cache write error: $e');
    }
  }

  void startListening() {
    if (_disposed) return;
    if (_subscription != null) return;
    if (_auth.currentUser == null) return;

    _subscription = _configRef.snapshots().listen(
      (snapshot) {
        if (_disposed) return;
        final data = snapshot.data();
        if (data != null) {
          final rawId = data['industryType']?.toString() ?? data['industry']?.toString() ?? 'food';
          final newIndustry = IndustryTypeExtension.fromId(rawId);
          if (newIndustry != _industry || !_isLoaded) {
            _industry = newIndustry;
            _isLoaded = true;
            unawaited(_saveToCache(newIndustry));
            _notifySafely();
          }
        } else {
          _isLoaded = true;
          _notifySafely();
        }
      },
      onError: (error) {
        debugPrint('⚠️ [IndustryContextService] Listener error: $error');
      },
    );
  }

  Future<void> stopListening() async {
    await _subscription?.cancel();
    _subscription = null;
    _isLoaded = false;
    _notifySafely();
  }

  Future<void> restartListening() async {
    await stopListening();
    startListening();
  }

  /// Sets the industry in Firestore config/app_config and logs an audit record.
  Future<void> setIndustry(
    IndustryType type, {
    required String setBy,
    required String setByUid,
  }) async {
    if (_isSaving) return;
    _isSaving = true;
    _notifySafely();

    try {
      final batch = _db.batch();
      final now = FieldValue.serverTimestamp();

      batch.set(
        _configRef,
        {
          'industryType': type.id,
          'industry': type.id,
          'industrySetAt': now,
          'industrySetBy': setBy,
          'industrySetByUid': setByUid,
        },
        SetOptions(merge: true),
      );

      final auditRef = _db.collection(auditCollection).doc();
      batch.set(auditRef, {
        'action': 'industry_change',
        'previousIndustry': _industry.id,
        'newIndustry': type.id,
        'changedAt': now,
        'changedBy': setBy,
        'changedByUid': setByUid,
        'source': 'app_control',
      });

      await batch.commit();
      _industry = type;
      await _saveToCache(type);
      debugPrint('✅ [IndustryContextService] Industry changed to ${type.id}');
    } catch (e) {
      debugPrint('❌ [IndustryContextService] Failed to set industry: $e');
      rethrow;
    } finally {
      _isSaving = false;
      _notifySafely();
    }
  }

  void _notifySafely() {
    if (_disposed) return;
    _notifyDispatch.notify(
      isDisposed: () => _disposed,
      hasListeners: () => hasListeners,
      notifyListeners: notifyListeners,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _subscription?.cancel();
    _authSubscription?.cancel();
    super.dispose();
  }
}
