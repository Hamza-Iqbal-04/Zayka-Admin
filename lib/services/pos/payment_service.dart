import 'package:flutter/material.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'pos_models.dart';

class PaymentResult {
  final bool isSuccess;
  final String? invoiceId;
  final String? paymentUrl;
  final String? errorMessage;

  const PaymentResult({
    required this.isSuccess,
    this.invoiceId,
    this.paymentUrl,
    this.errorMessage,
  });
}

class PaymentService {
  static const String _currencyIso = 'KWD'; // Match Customer app

  static final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  /// Initialize the SDK (Not needed for Web/Functions, but keeping for compatibility)
  static Future<void> init() async {
    // No-op for Web/Functions
  }

  /// Get Payment Methods
  static Future<List<Map<String, dynamic>>> getPaymentMethods(
      double invoiceAmount) async {
    try {
      debugPrint(
          "PaymentService: Calling myFatoorahInitiatePayment for amount $invoiceAmount");
      final callable = _functions.httpsCallable('myFatoorahInitiatePayment');
      final response = await callable.call({
        'invoiceAmount': invoiceAmount,
        'currencyIso': _currencyIso,
      });

      final data = Map<String, dynamic>.from(response.data as Map);
      final methods = data['paymentMethods'] as List<dynamic>;
      debugPrint("PaymentService: Received ${methods.length} payment methods");
      return methods.map((method) {
        final m = Map<String, dynamic>.from(method as Map);
        return {
          'id': m['PaymentMethodId'],
          'name': m['PaymentMethodEn'],
          'imageUrl': m['ImageUrl'],
        };
      }).toList();
    } catch (e) {
      debugPrint("PaymentService Error in getPaymentMethods: $e");
      rethrow;
    }
  }

  /// Execute Payment
  static Future<PaymentResult> executePayment({
    required int paymentMethodId,
    required double amount,
    required String customerName,
    required String customerEmail,
    required String customerMobile,
    required String orderId,
    required String callbackUrl,
    required String errorUrl,
  }) async {
    try {
      debugPrint("PaymentService: Calling myFatoorahExecutePayment");
      debugPrint(
          "Params: methodId=$paymentMethodId, amount=$amount, customer=$customerName, phone=$customerMobile, orderId=$orderId");

      final callable = _functions.httpsCallable('myFatoorahExecutePayment');
      final response = await callable.call({
        'paymentMethodId': paymentMethodId,
        'invoiceValue': amount,
        'displayCurrencyIso': _currencyIso,
        'customerName': customerName,
        'customerEmail': customerEmail,
        'customerMobile': customerMobile,
        'customerReference': orderId,
        'callbackUrl': callbackUrl,
        'errorUrl': errorUrl,
        'language': 'EN',
      });

      final data = Map<String, dynamic>.from(response.data as Map);
      final paymentUrl = data['paymentUrl'] as String?;
      final invoiceId = data['invoiceId']?.toString();

      debugPrint(
          "PaymentService: Response success. invoiceId=$invoiceId, paymentUrl=$paymentUrl");

      if (paymentUrl == null || paymentUrl.isEmpty) {
        return const PaymentResult(
          isSuccess: false,
          errorMessage: 'Payment URL was not returned.',
        );
      }

      return PaymentResult(
        isSuccess: true,
        invoiceId: invoiceId,
        paymentUrl: paymentUrl,
      );
    } catch (e) {
      debugPrint("PaymentService Error in executePayment: $e");
      if (e is FirebaseFunctionsException) {
        return PaymentResult(
          isSuccess: false,
          errorMessage: e.message ?? 'Payment request failed.',
        );
      }
      return PaymentResult(
        isSuccess: false,
        errorMessage: e.toString(),
      );
    }
  }

  /// Verify Payment
  static Future<String> verifyPayment(
    String paymentId, {
    String keyType = 'PaymentId',
  }) async {
    try {
      debugPrint(
          "PaymentService: Calling myFatoorahGetPaymentStatus for $paymentId ($keyType)");
      final callable = _functions.httpsCallable('myFatoorahGetPaymentStatus');
      final response = await callable.call({
        'paymentId': paymentId,
        'keyType': keyType,
      });

      final data = Map<String, dynamic>.from(response.data as Map);
      final status = data['invoiceStatus'] as String;
      debugPrint("PaymentService: Status for $paymentId is $status");
      return status;
    } catch (e) {
      debugPrint("PaymentService Error in verifyPayment: $e");
      rethrow;
    }
  }

  static Future<Map<String, dynamic>> finalizePosPayment({
    required List<String> orderIds,
    required PosPayment payment,
    List<String> keepOpenOrderIds = const [],
    Map<String, dynamic>? provider,
    String? operationId,
    String? paymentMode,
  }) async {
    try {
      final resolvedMode = paymentMode ?? payment.paymentMode;
      final callable = _functions.httpsCallable('posFinalizePayment');
      final response = await callable.call({
        'orderIds': orderIds,
        'keepOpenOrderIds': keepOpenOrderIds,
        'paymentMode': resolvedMode,
        'paymentParts': payment.toPaymentPartMaps(),
        'payment': {
          ...payment.toMap(),
          'paymentMode': resolvedMode,
        },
        if (operationId != null && operationId.trim().isNotEmpty)
          'operationId': operationId.trim(),
        if (provider != null && provider.isNotEmpty) 'provider': provider,
      });
      return Map<String, dynamic>.from(response.data as Map);
    } on FirebaseFunctionsException catch (e) {
      final message = _friendlyFunctionMessage(e);
      debugPrint(
          "PaymentService Error in finalizePosPayment: ${e.code} $message");
      throw Exception(message);
    } catch (e) {
      debugPrint("PaymentService Error in finalizePosPayment: $e");
      rethrow;
    }
  }

  static String _friendlyFunctionMessage(FirebaseFunctionsException e) {
    final raw = (e.message ?? '').trim();
    final details = e.details;
    final reason = details is Map && details['reason'] != null
        ? details['reason'].toString().trim().toLowerCase()
        : '';
    switch (reason) {
      case 'feature_config_unavailable':
        return 'Feature access is temporarily unavailable. Reconnect and try again.';
      case 'feature_config_missing':
        return 'Feature access is not configured yet. Open App Control and apply a tier.';
      case 'feature_disabled':
      case 'pos_disabled':
        return 'POS payments are not enabled for this tier.';
      case 'split_billing_disabled':
        return 'Split billing is not enabled for this tier.';
      case 'payment_total_mismatch':
        return 'Collected payment does not match the current bill total. Refresh POS and try again.';
      case 'payment_allocation_failed':
        return 'The split payment could not be allocated across the active tickets. Refresh POS and try again.';
      case 'invalid_payment_amount':
        return 'Payment amount is invalid. Review the payment and try again.';
      case 'order_already_paid':
        return 'This order is already paid. Refresh POS before taking another payment.';
      case 'stale_order':
        return 'This order changed while payment was open. Refresh POS and try again.';
      case 'register_closed':
        return 'Open the POS register for this branch, then take payment again.';
      case 'menu_item_unavailable':
        return raw.isNotEmpty
            ? raw
            : 'A menu item on this order is no longer available. Refresh POS and try again.';
      case 'stock_guard_blocked':
      case 'stock_guard_unavailable':
        return raw.isNotEmpty
            ? raw
            : 'One or more ingredients are no longer available for this order.';
      case 'stock_reservation_failed':
        return 'Stock could not be reserved safely. Refresh POS and try again.';
    }
    if (e.code == 'internal' || raw.toLowerCase().contains('internal')) {
      return raw.isNotEmpty && !raw.toLowerCase().contains('firebase internal')
          ? raw
          : 'Payment could not be finalized. Please retry from the active table or order.';
    }
    if (raw.isNotEmpty) return raw;
    switch (e.code) {
      case 'unauthenticated':
        return 'Please sign in again before taking payment.';
      case 'permission-denied':
        return 'You do not have permission to finalize this payment.';
      case 'failed-precondition':
        return 'Payment cannot be finalized for this order state.';
      case 'not-found':
        return 'This order was not found. Refresh POS and try again.';
      case 'invalid-argument':
        return 'Payment details are incomplete. Please review and try again.';
      default:
        return 'Payment could not be finalized. Please retry from the active table or order.';
    }
  }
}
