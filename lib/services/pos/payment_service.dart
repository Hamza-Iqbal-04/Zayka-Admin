import 'package:flutter/material.dart';
import 'package:cloud_functions/cloud_functions.dart';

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

  static final FirebaseFunctions _functions = FirebaseFunctions.instanceFor(region: 'us-central1');

  /// Initialize the SDK (Not needed for Web/Functions, but keeping for compatibility)
  static Future<void> init() async {
    // No-op for Web/Functions
  }

  /// Get Payment Methods
  static Future<List<Map<String, dynamic>>> getPaymentMethods(double invoiceAmount) async {
    try {
      debugPrint("PaymentService: Calling myFatoorahInitiatePayment for amount $invoiceAmount");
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
      debugPrint("Params: methodId=$paymentMethodId, amount=$amount, customer=$customerName, phone=$customerMobile, orderId=$orderId");
      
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
      
      debugPrint("PaymentService: Response success. invoiceId=$invoiceId, paymentUrl=$paymentUrl");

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
      debugPrint("PaymentService: Calling myFatoorahGetPaymentStatus for $paymentId ($keyType)");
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
}
