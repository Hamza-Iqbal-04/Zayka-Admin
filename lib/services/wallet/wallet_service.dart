import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

import '../../utils/currency_formatter.dart';

class WalletSettings {
  const WalletSettings({
    this.configured = true,
    required this.enabled,
    required this.currency,
    required this.pointValueMinor,
    required this.rateVersion,
    required this.maxRedeemPercent,
    required this.maxDailyRedeemPoints,
    required this.minRedeemPoints,
    required this.maxRedeemPointsPerOrder,
    required this.holdTtlMinutes,
    required this.expiryEnabled,
    required this.expiryDays,
  });

  final bool enabled;
  final bool configured;
  final String currency;
  final int pointValueMinor;
  final int rateVersion;
  final int maxRedeemPercent;
  final int maxDailyRedeemPoints;
  final int minRedeemPoints;
  final int maxRedeemPointsPerOrder;
  final int holdTtlMinutes;
  final bool expiryEnabled;
  final int expiryDays;

  factory WalletSettings.fromMap(Map<String, dynamic> data) {
    return WalletSettings(
      configured: data['configured'] != false,
      enabled: data['enabled'] == true,
      currency: _string(data['currency'], fallback: 'QAR').toUpperCase(),
      pointValueMinor: _int(data['pointValueMinor'], fallback: 100),
      rateVersion:
          _int(data['currentRateVersion'] ?? data['rateVersion'], fallback: 1),
      maxRedeemPercent: _int(data['maxRedeemPercent'], fallback: 100),
      maxDailyRedeemPoints: _int(data['maxDailyRedeemPoints']),
      minRedeemPoints: _int(data['minRedeemPoints'], fallback: 1),
      maxRedeemPointsPerOrder: _int(data['maxRedeemPointsPerOrder']),
      holdTtlMinutes: _int(data['holdTtlMinutes'], fallback: 10),
      expiryEnabled: data['expiryEnabled'] == true,
      expiryDays: _int(data['expiryDays']),
    );
  }

  double pointsToCurrency(int points) => points * pointValueMinor / _minorDivisor();
}

class WalletBalance {
  const WalletBalance({
    required this.walletId,
    required this.customerKey,
    required this.displayName,
    required this.phone,
    required this.email,
    required this.balancePoints,
    required this.heldPoints,
    required this.availablePoints,
    required this.status,
    required this.currency,
    required this.pointValueMinor,
    required this.rateVersion,
    required this.settings,
  });

  final String walletId;
  final String customerKey;
  final String displayName;
  final String phone;
  final String email;
  final int balancePoints;
  final int heldPoints;
  final int availablePoints;
  final String status;
  final String currency;
  final int pointValueMinor;
  final int rateVersion;
  final WalletSettings settings;

  bool get isActive => status == 'active';

  double get availableValue => availablePoints * pointValueMinor / _minorDivisor();

  factory WalletBalance.fromMap(Map<String, dynamic> data) {
    final settings = WalletSettings.fromMap(_map(data['settings']));
    return WalletBalance(
      walletId: _string(data['walletId']),
      customerKey: _string(data['customerKey']),
      displayName: _string(data['displayName'], fallback: 'Customer'),
      phone: _string(data['normalizedPhone']),
      email: _string(data['email']),
      balancePoints: _int(data['balancePoints']),
      heldPoints: _int(data['heldPoints']),
      availablePoints: _int(data['availablePoints']),
      status: _string(data['status'], fallback: 'active'),
      currency: _string(data['currency'], fallback: settings.currency),
      pointValueMinor:
          _int(data['pointValueMinor'], fallback: settings.pointValueMinor),
      rateVersion: _int(data['rateVersion'], fallback: settings.rateVersion),
      settings: settings,
    );
  }
}

class WalletHold {
  const WalletHold({
    required this.holdId,
    required this.operationId,
    required this.walletId,
    required this.points,
    required this.valueMinor,
    required this.currency,
    required this.rateVersion,
    required this.expiresAt,
  });

  final String holdId;
  final String operationId;
  final String walletId;
  final int points;
  final int valueMinor;
  final String currency;
  final int rateVersion;
  final DateTime? expiresAt;

  double get value => valueMinor / _minorDivisor();

  factory WalletHold.fromMap(Map<String, dynamic> data) {
    return WalletHold(
      holdId: _string(data['holdId']),
      operationId: _string(data['operationId']),
      walletId: _string(data['walletId']),
      points: _int(data['points']),
      valueMinor: _int(data['valueMinor']),
      currency: _string(data['currency'], fallback: 'QAR'),
      rateVersion: _int(data['rateVersion']),
      expiresAt: _date(data['expiresAt']),
    );
  }
}

class WalletTransaction {
  const WalletTransaction({
    required this.transactionId,
    required this.operationId,
    required this.type,
    required this.status,
    required this.walletId,
    required this.pointsDelta,
    required this.heldDelta,
    required this.valueMinor,
    required this.currency,
    required this.rateVersion,
    required this.reason,
    required this.holdId,
    required this.orderId,
    required this.branchId,
    required this.customerName,
    required this.actorName,
    required this.createdAt,
    required this.canReverse,
    required this.reversalTransactionId,
  });

  final String transactionId;
  final String operationId;
  final String type;
  final String status;
  final String walletId;
  final int pointsDelta;
  final int heldDelta;
  final int valueMinor;
  final String currency;
  final int rateVersion;
  final String reason;
  final String holdId;
  final String orderId;
  final String branchId;
  final String customerName;
  final String actorName;
  final DateTime? createdAt;
  final bool canReverse;
  final String reversalTransactionId;

  double get value => valueMinor / _minorDivisor();

  factory WalletTransaction.fromMap(Map<String, dynamic> data) {
    final actor = _map(data['actor']);
    return WalletTransaction(
      transactionId: _string(data['transactionId'] ?? data['id']),
      operationId: _string(data['operationId']),
      type: _string(data['type'], fallback: 'unknown'),
      status: _string(data['status'], fallback: 'unknown'),
      walletId: _string(data['walletId']),
      pointsDelta: _int(data['pointsDelta']),
      heldDelta: _int(data['heldDelta']),
      valueMinor: _int(data['valueMinor']),
      currency: _string(data['currency'], fallback: 'QAR'),
      rateVersion: _int(data['rateVersion']),
      reason: _string(data['reason']),
      holdId: _string(data['holdId']),
      orderId: _string(data['orderId']),
      branchId: _string(data['branchId']),
      customerName: _string(data['customerName']),
      actorName: _string(actor['name'], fallback: _string(data['actorName'])),
      createdAt: _date(data['createdAt']),
      canReverse: data['canReverse'] == true,
      reversalTransactionId: _string(data['reversalTransactionId']),
    );
  }
}

class WalletService {
  WalletService({FirebaseFunctions? functions})
      : _functions =
            functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  final FirebaseFunctions _functions;

  Future<WalletBalance> getBalance({
    required String phone,
    String? email,
    String? name,
    String? branchId,
  }) async {
    final result = await _call('walletGetBalance', {
      'phone': phone,
      if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (branchId != null && branchId.trim().isNotEmpty)
        'branchId': branchId.trim(),
    });
    return WalletBalance.fromMap(result);
  }

  Future<WalletSettings> getSettings() async {
    final result = await _call('walletGetSettings', const {});
    return WalletSettings.fromMap({
      ..._map(result['settings']),
      'configured': result['configured'] != false,
    });
  }

  Future<WalletSettings> updateSettings({
    bool enabled = true,
    String? currency,
    required int pointValueMinor,
    required int maxRedeemPercent,
    required int maxDailyRedeemPoints,
    required int minRedeemPoints,
    required int maxRedeemPointsPerOrder,
    required int holdTtlMinutes,
    required bool expiryEnabled,
    required int expiryDays,
  }) async {
    final cleanCurrency = currency?.trim().toUpperCase() ?? '';
    final result = await _call('walletUpdateSettings', {
      'enabled': enabled,
      if (cleanCurrency.isNotEmpty) 'currency': cleanCurrency,
      'pointValueMinor': pointValueMinor,
      'maxRedeemPercent': maxRedeemPercent,
      'maxDailyRedeemPoints': maxDailyRedeemPoints,
      'minRedeemPoints': minRedeemPoints,
      'maxRedeemPointsPerOrder': maxRedeemPointsPerOrder,
      'holdTtlMinutes': holdTtlMinutes,
      'expiryEnabled': expiryEnabled,
      'expiryDays': expiryDays,
    });
    return WalletSettings.fromMap({
      ..._map(result['settings']),
      'configured': result['configured'] != false,
    });
  }

  Future<Map<String, dynamic>> adminAdjustPoints({
    required String operationId,
    required String phone,
    required String name,
    required int pointsDelta,
    required String reason,
    String? email,
    String? branchId,
  }) {
    return _call('walletAdminAdjustPoints', {
      'operationId': operationId,
      'branchId': branchId ?? '',
      'customer': {
        'phone': phone,
        'name': name,
        if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
      },
      'pointsDelta': pointsDelta,
      'reason': reason,
    });
  }

  Future<List<WalletTransaction>> listTransactions({
    String? walletId,
    required String phone,
    String? email,
    String? name,
    String? status,
    String? type,
    int limit = 50,
    String? startAfterDocId,
  }) async {
    final result = await _call('walletListTransactions', {
      if (walletId != null && walletId.trim().isNotEmpty)
        'walletId': walletId.trim(),
      if (phone.trim().isNotEmpty) 'phone': phone,
      if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
      if (type != null && type.trim().isNotEmpty) 'type': type.trim(),
      'limit': limit,
      if (startAfterDocId != null && startAfterDocId.trim().isNotEmpty)
        'startAfterDocId': startAfterDocId.trim(),
    });
    final rows = result['transactions'];
    if (rows is! List) return const <WalletTransaction>[];
    return rows
        .whereType<Map>()
        .map((row) => WalletTransaction.fromMap(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> reverseAdjustment({
    required String transactionId,
    required String operationId,
    required String reason,
    String? branchId,
  }) {
    return _call('walletReverseAdjustment', {
      'transactionId': transactionId,
      'operationId': operationId,
      'reason': reason,
      if (branchId != null && branchId.trim().isNotEmpty)
        'branchId': branchId.trim(),
    });
  }

  Future<WalletHold> createRedemptionHold({
    required String operationId,
    required String phone,
    required String name,
    required int points,
    required int orderAmountMinor,
    required String branchId,
    String? email,
    String sourceApp = 'pos',
  }) async {
    final result = await _call('walletCreateRedemptionHold', {
      'operationId': operationId,
      'branchId': branchId,
      'sourceApp': sourceApp,
      'customer': {
        'phone': phone,
        'name': name,
        if (email != null && email.trim().isNotEmpty) 'email': email.trim(),
      },
      'points': points,
      'orderAmountMinor': orderAmountMinor,
    });
    return WalletHold.fromMap(result);
  }

  Future<Map<String, dynamic>> captureRedemption({
    required String operationId,
    required String holdId,
    required String branchId,
    String? orderId,
    List<String> orderIds = const [],
  }) {
    return _call('walletCaptureRedemption', {
      'operationId': operationId,
      'holdId': holdId,
      'branchId': branchId,
      if (orderId != null && orderId.trim().isNotEmpty) 'orderId': orderId,
      'orderIds': orderIds,
    });
  }

  Future<Map<String, dynamic>> releaseRedemptionHold({
    required String operationId,
    required String holdId,
    required String branchId,
    String reason = 'client_release',
  }) {
    return _call('walletReleaseRedemptionHold', {
      'operationId': operationId,
      'holdId': holdId,
      'branchId': branchId,
      'reason': reason,
    });
  }

  /// Refunds captured wallet points back to the customer's wallet.
  /// **Manager-only:** `walletRefundTransaction` enforces `requireManager` server-side;
  /// cashiers without manager privileges receive a permission-denied error.
  Future<Map<String, dynamic>> refundTransaction({
    required String operationId,
    required String holdId,
    String? branchId,
    String? orderId,
    List<String> orderIds = const [],
    int? points,
    String reason = 'order_cancelled',
  }) {
    return _call('walletRefundTransaction', {
      'operationId': operationId,
      'holdId': holdId,
      if (branchId != null && branchId.trim().isNotEmpty) 'branchId': branchId,
      if (orderId != null && orderId.trim().isNotEmpty) 'orderId': orderId,
      if (orderIds.isNotEmpty) 'orderIds': orderIds,
      if (points != null && points > 0) 'points': points,
      'reason': reason,
    });
  }

  Future<Map<String, dynamic>> _call(
    String name,
    Map<String, dynamic> payload,
  ) async {
    try {
      final result = await _functions.httpsCallable(name).call(payload);
      return _map(result.data);
    } on FirebaseFunctionsException catch (error) {
      throw Exception(friendlyMessage(error));
    } catch (error) {
      debugPrint('WalletService.$name failed: $error');
      throw Exception('Wallet action failed. Please retry.');
    }
  }

  static String friendlyMessage(FirebaseFunctionsException error) {
    final reason = (error.details is Map)
        ? (error.details as Map)['reason']?.toString()
        : null;
    switch (reason) {
      case 'wallet_disabled':
      case 'wallet_feature_disabled':
        return 'Wallet is not enabled for this tier. Enable finance.wallet in App Control.';
      case 'wallet_settings_disabled':
        return 'Wallet settings are not enabled yet. Open Wallet Settings and enable the wallet.';
      case 'wallet_identity_required':
        return 'Enter a customer phone number before using wallet.';
      case 'wallet_credit_points_required':
        return 'Enter a positive whole number of points to add.';
      case 'wallet_reason_required':
        return 'Enter an audit reason before continuing.';
      case 'wallet_customer_identity_mismatch':
        return 'This wallet belongs to a different customer.';
      case 'wallet_insufficient_points':
        return 'This wallet does not have enough available points.';
      case 'wallet_hold_expired':
        return 'Wallet hold expired. Please retry payment.';
      case 'wallet_blocked':
      case 'wallet_inactive':
        return 'This wallet is currently blocked.';
      case 'wallet_daily_limit_reached':
        return 'Daily wallet redemption limit has been reached.';
      case 'wallet_min_redeem_not_met':
        return 'Wallet redemption is below the minimum allowed points.';
      case 'wallet_order_limit_exceeded':
      case 'wallet_percent_limit_exceeded':
        return 'Wallet redemption exceeds the configured order limit.';
      case 'wallet_reversal_not_allowed':
        return 'This wallet adjustment cannot be reversed.';
      case 'wallet_reversal_manager_review_required':
        return 'Those points appear to have been spent. Manager review is required.';
      case 'wallet_transaction_not_found':
        return 'Wallet transaction was not found.';
      case 'wallet_permission_denied':
      case 'wallet_redeem_permission_denied':
        return 'You do not have permission for this wallet action.';
      default:
        final message = error.message?.trim();
        return message == null || message.isEmpty
            ? 'Wallet action failed. Please retry.'
            : message;
    }
  }
}

Map<String, dynamic> _map(dynamic value) {
  if (value is Map) return Map<String, dynamic>.from(value);
  return <String, dynamic>{};
}

String _string(dynamic value, {String fallback = ''}) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty || text == 'null' ? fallback : text;
}

double _minorDivisor() {
  final dp = CurrencyFormatter.decimalPlaces;
  final safeDp = dp < 0 ? 2 : dp;
  return math.pow(10, safeDp).toDouble();
}

int _int(dynamic value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : fallback;
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

DateTime? _date(dynamic value) {
  if (value == null) return null;
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is num) {
    return value.isFinite
        ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
        : null;
  }
  if (value is Map) {
    final rawSeconds = value['_seconds'] ?? value['seconds'];
    if (rawSeconds is num && rawSeconds.isFinite) {
      final rawNanos = value['_nanoseconds'] ?? value['nanoseconds'];
      final nanosMs =
          (rawNanos is num && rawNanos.isFinite) ? rawNanos.toInt() ~/ 1000000 : 0;
      return DateTime.fromMillisecondsSinceEpoch(
        rawSeconds.toInt() * 1000 + nanosMs,
      );
    }
  }
  return null;
}
