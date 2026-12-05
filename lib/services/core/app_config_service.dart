import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import '../../Models/industry_model.dart';
import '../../utils/currency_formatter.dart';
import '../../Widgets/TimeUtils.dart';

class AppConfigService extends ChangeNotifier {
  AppConfigService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance {
    _authSubscription = _auth.authStateChanges().listen((user) {
      if (_disposed) return;
      if (user == null) {
        _stopListening();
        return;
      }
      if (_subscription != null) {
        _stopListening();
        startListening();
      }
    });
  }

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _subscription;
  StreamSubscription<User?>? _authSubscription;
  bool _disposed = false;
  
  bool _isLoaded = false;
  IndustryType _industry = IndustryType.food;
  String _kdsLabel = 'KDS';
  String _menuLabel = 'Menu Management';
  String _currencySymbol = 'QAR ';
  String _currencyCode = 'QAR';
  String _timeZoneLocation = 'Asia/Qatar';
  int _timeZoneOffsetHours = 3;

  bool get isLoaded => _isLoaded;
  IndustryType get industry => _industry;
  bool get isFood => _industry.isFood;
  String get kdsLabel => _kdsLabel;
  String get menuLabel => _menuLabel;
  String get currencySymbol => _currencySymbol;
  String get currencyCode => _currencyCode;
  String get timeZoneLocation => _timeZoneLocation;
  int get timeZoneOffsetHours => _timeZoneOffsetHours;

  void startListening() {
    if (_disposed) return;
    if (_subscription != null) return;
    if (_auth.currentUser == null) return;

    _subscription = _db.collection('config').doc('app_config').snapshots().listen(
      (snapshot) {
        if (_disposed) return;
        final data = snapshot.data();
        if (data == null) return;
        
        _industry = IndustryTypeExtension.fromId(data['industry']?.toString() ?? 'food');
        _kdsLabel = data['kdsLabel']?.toString() ?? 'KDS';
        _menuLabel = data['menuLabel']?.toString() ?? 'Menu Management';

        final rawSymbol = (data['currencySymbol'] ?? data['currency'] ?? 'QAR').toString();
        _currencySymbol = rawSymbol.endsWith(' ') || rawSymbol.length > 3
            ? rawSymbol
            : '$rawSymbol ';
        _currencyCode = (data['currencyCode'] ?? data['currency'] ?? 'QAR').toString().trim();
        _timeZoneLocation = (data['timeZoneLocation'] ?? data['timezone'] ?? 'Asia/Qatar').toString().trim();
        _timeZoneOffsetHours = (data['timeZoneOffsetHours'] as num?)?.toInt() ?? 3;

        final int? decimals = (data['decimalPlaces'] ?? data['currencyDecimals']) is num
            ? ((data['decimalPlaces'] ?? data['currencyDecimals']) as num).toInt()
            : null;
        CurrencyFormatter.setCurrencySymbol(_currencyCode.isNotEmpty ? _currencyCode : _currencySymbol, decimals);
        TimeUtils.setTimeZoneLocation(_timeZoneLocation);

        _isLoaded = true;
        
        notifyListeners();
      },
      onError: (error) {
        debugPrint('⚠️ [AppConfigService] Error reading app_config: $error');
      },
    );
  }

  void _stopListening() {
    _subscription?.cancel();
    _subscription = null;
    _isLoaded = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopListening();
    _authSubscription?.cancel();
    super.dispose();
  }
}
