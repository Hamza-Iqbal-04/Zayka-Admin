import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CompanyWalletBalance {
  final double balance;
  final String currency;

  const CompanyWalletBalance({
    required this.balance,
    required this.currency,
  });

  factory CompanyWalletBalance.fromMap(Map<String, dynamic> data) {
    return CompanyWalletBalance(
      balance: _double(data['balance']),
      currency: data['currency']?.toString() ?? 'QAR',
    );
  }
}

class CompanyWalletTransaction {
  final String id;
  final String type; // 'credit' or 'debit'
  final double amount;
  final double balanceAfter;
  final String referenceId;
  final String description;
  final DateTime? timestamp;

  const CompanyWalletTransaction({
    required this.id,
    required this.type,
    required this.amount,
    required this.balanceAfter,
    required this.referenceId,
    required this.description,
    this.timestamp,
  });

  factory CompanyWalletTransaction.fromMap(Map<String, dynamic> data) {
    return CompanyWalletTransaction(
      id: data['id']?.toString() ?? '',
      type: data['type']?.toString() ?? 'unknown',
      amount: _double(data['amount']),
      balanceAfter: _double(data['balanceAfter']),
      referenceId: data['referenceId']?.toString() ?? '',
      description: data['description']?.toString() ?? '',
      timestamp: _parseDate(data['timestamp']),
    );
  }
}

class CompanyWalletService {
  CompanyWalletService({FirebaseFunctions? functions})
      : _functions =
            functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  final FirebaseFunctions _functions;

  static const String _pendingInvoiceKey = 'pending_wallet_invoice';
  static const String _pendingBranchKey = 'pending_wallet_branch_id';

  /// Returns a real-time stream for the wallet balance of a given branch.
  /// The UI subscribes to this instead of polling — any server-side credit
  /// (e.g. from the callback) instantly updates the displayed balance.
  Stream<CompanyWalletBalance> walletBalanceStream(String branchId) {
    final walletId = 'branch_wallet_$branchId';
    return FirebaseFirestore.instance
        .collection('company_wallets')
        .doc(walletId)
        .snapshots()
        .map((snap) {
      if (!snap.exists || snap.data() == null) {
        return const CompanyWalletBalance(balance: 0, currency: 'QAR');
      }
      return CompanyWalletBalance.fromMap(snap.data()!);
    });
  }

  Future<CompanyWalletBalance> getBalance(String branchId) async {
    final result = await _call('getCompanyWalletBalance', {'branchId': branchId});
    return CompanyWalletBalance.fromMap(result);
  }

  Future<List<CompanyWalletTransaction>> getTransactions({
    required String branchId,
    int limit = 50,
    String? startAfterDocId,
  }) async {
    final result = await _call('getCompanyWalletTransactions', {
      'branchId': branchId,
      'limit': limit,
      if (startAfterDocId != null && startAfterDocId.trim().isNotEmpty)
        'startAfterDocId': startAfterDocId.trim(),
    });
    if (result is! List) {
      debugPrint(
        'CompanyWalletService.getTransactions: unexpected response type ${result.runtimeType}',
      );
      throw Exception('Failed to load wallet transactions (invalid response).');
    }
    return result
        .whereType<Map>()
        .map((row) =>
            CompanyWalletTransaction.fromMap(Map<String, dynamic>.from(row)))
        .toList();
  }

  /// Initiates a top-up using MyFatoorah and returns the payment URL.
  /// NOTE: returnUrl is intentionally NOT passed — the server always controls
  /// the callback URL for security.
  Future<Map<String, String>> initiateTopUp(
      String branchId, double amount) async {
    final cleanBranchId = branchId.trim();
    if (cleanBranchId.isEmpty) {
      throw Exception('Please select a valid branch before topping up.');
    }
    if (!amount.isFinite || amount <= 0) {
      throw Exception('Please enter a valid positive top-up amount.');
    }
    final result = await _call(
        'initiateWalletTopUp', {'branchId': cleanBranchId, 'amount': amount});
    final map = result is Map
        ? Map<String, dynamic>.from(result)
        : const <String, dynamic>{};
    final paymentUrl = map['paymentUrl']?.toString().trim() ?? '';
    final invoiceId = map['invoiceId']?.toString().trim() ?? '';

    if (invoiceId.isEmpty || paymentUrl.isEmpty) {
      throw Exception(
        'The payment gateway returned an invalid response. Please try again.',
      );
    }

    return {
      'invoiceId': invoiceId,
      'paymentUrl': paymentUrl,
    };
  }

  /// Saves the pending invoice ID and branchId to SharedPreferences for recovery
  /// if the user closes the app mid-payment.
  Future<void> savePendingInvoice(String invoiceId, String branchId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pendingInvoiceKey, invoiceId);
      await prefs.setString(_pendingBranchKey, branchId);
    } catch (e) {
      debugPrint('Error saving pending invoice: $e');
    }
  }

  /// Retrieves the pending invoice ID and branchId, if any.
  Future<Map<String, String?>> getPendingInvoice() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return {
        'invoiceId': prefs.getString(_pendingInvoiceKey),
        'branchId': prefs.getString(_pendingBranchKey),
      };
    } catch (e) {
      debugPrint('Error getting pending invoice: $e');
      return {'invoiceId': null, 'branchId': null};
    }
  }

  /// Clears the pending invoice.
  Future<void> clearPendingInvoice() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_pendingInvoiceKey);
      await prefs.remove(_pendingBranchKey);
    } catch (e) {
      debugPrint('Error clearing pending invoice: $e');
    }
  }

  /// Verifies the payment status of a top-up and credits the wallet if paid.
  Future<Map<String, dynamic>> verifyTopUp(String invoiceId) async {
    final result =
        await _call('verifyAndCreditWallet', {'invoiceId': invoiceId});
    return result;
  }

  Future<dynamic> _call(String name, Map<String, dynamic> payload) async {
    try {
      final result = await _functions.httpsCallable(name).call(payload);
      return result.data;
    } on FirebaseFunctionsException catch (error) {
      throw Exception(error.message ?? 'Wallet action failed.');
    } catch (error) {
      debugPrint('CompanyWalletService.$name failed: $error');
      throw Exception('Wallet action failed. Please retry.');
    }
  }
}

double _double(dynamic value, {double fallback = 0.0}) {
  if (value is double) return value.isFinite ? value : fallback;
  if (value is int) return value.toDouble();
  if (value is num) return value.isFinite ? value.toDouble() : fallback;
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    return (parsed != null && parsed.isFinite) ? parsed : fallback;
  }
  return fallback;
}

DateTime? _parseDate(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  if (value is num) {
    return value.isFinite
        ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
        : null;
  }
  if (value is Timestamp) return value.toDate();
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
