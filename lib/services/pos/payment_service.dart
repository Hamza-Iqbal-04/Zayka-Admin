import 'package:flutter/material.dart';

import 'pos_firestore_mutation_service.dart';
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
  static const String _currencyIso = 'QAR';

  static Future<void> init() async {
    // POS payments are now recorded tenders in Firestore. No gateway SDK or
    // Cloud Function setup is required for cash/card/online POS checkout.
  }

  static Future<List<Map<String, dynamic>>> getPaymentMethods(
    double invoiceAmount,
  ) async {
    return const <Map<String, dynamic>>[
      {'id': 'cash', 'name': 'Cash', 'imageUrl': null},
      {'id': 'card', 'name': 'Card', 'imageUrl': null},
      {'id': 'online', 'name': 'Online', 'imageUrl': null},
    ];
  }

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
    final invoiceId =
        'pos-recorded-$orderId-${DateTime.now().millisecondsSinceEpoch}';
    debugPrint(
      'PaymentService: recorded POS tender placeholder '
      'amount=$amount currency=$_currencyIso invoiceId=$invoiceId',
    );
    return PaymentResult(isSuccess: true, invoiceId: invoiceId);
  }

  static Future<String> verifyPayment(
    String paymentId, {
    String keyType = 'PaymentId',
  }) async {
    return 'Paid';
  }

  static Future<Map<String, dynamic>> finalizePosPayment({
    required List<String> orderIds,
    required PosPayment payment,
    List<String> keepOpenOrderIds = const [],
    Map<String, dynamic>? provider,
    String? operationId,
    String? paymentMode,
    String? recordedBy,
    String? role,
    List<String> branchIds = const <String>[],
    bool isManager = false,
    bool isSuperAdmin = false,
  }) async {
    if (provider != null && provider.isNotEmpty) {
      debugPrint(
        'PaymentService: provider data ignored for POS recorded tender flow.',
      );
    }
    final result = await PosFirestoreMutationService.instance.finalizePayment(
      orderIds: orderIds,
      keepOpenOrderIds: keepOpenOrderIds,
      payment: payment,
      paymentMode: paymentMode ?? payment.paymentMode,
      operationId:
          operationId ?? 'pospay_${DateTime.now().microsecondsSinceEpoch}',
      actor: PosMutationActor.current(
        fallbackId: recordedBy,
        role: role,
        branchIds: branchIds,
        isManager: isManager,
        isSuperAdmin: isSuperAdmin,
      ),
    );
    return result.toMap();
  }

  /// Records an atomic partial tender against an order.
  /// If subsequent tenders fail or are cancelled, this tender remains securely recorded
  /// without corrupting the register or prematurely closing the order.
  static Future<Map<String, dynamic>> recordPartialTender({
    required String orderId,
    required PosPayment tender,
    required String branchId,
    String? operationId,
    String? recordedBy,
    String? role,
    bool isManager = false,
  }) async {
    final result = await PosFirestoreMutationService.instance.finalizePayment(
      orderIds: [orderId],
      keepOpenOrderIds: [orderId], // Keep table/order open
      payment: tender,
      paymentMode: 'split_partial',
      operationId:
          operationId ?? 'postender_${DateTime.now().microsecondsSinceEpoch}',
      actor: PosMutationActor.current(
        fallbackId: recordedBy,
        role: role,
        branchIds: [branchId],
        isManager: isManager,
      ),
    );
    return result.toMap();
  }
}
