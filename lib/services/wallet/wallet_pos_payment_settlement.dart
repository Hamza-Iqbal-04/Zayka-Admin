import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../constants.dart';
import '../pos/pos_models.dart';
import 'wallet_service.dart';

class WalletPosPaymentSettlement {
  WalletPosPaymentSettlement({WalletService? walletService})
      : _walletService = walletService ?? WalletService();

  final WalletService _walletService;

  static List<String> holdIdsFromPayment(PosPayment? payment) {
    if (payment == null) return const <String>[];
    final ids = <String>{};

    void visit(PosPayment value) {
      final holdId = value.walletHoldId?.trim() ?? '';
      if (holdId.isNotEmpty) ids.add(holdId);
      for (final split in value.splits) {
        visit(split);
      }
    }

    visit(payment);
    return ids.toList(growable: false)..sort();
  }

  static bool hasWalletPayment(PosPayment? payment) =>
      holdIdsFromPayment(payment).isNotEmpty;

  Future<void> capturePayment({
    required PosPayment payment,
    required String branchId,
    String? orderId,
    Iterable<String> orderIds = const <String>[],
    String source = 'pos',
  }) async {
    final cleanBranchId = branchId.trim();
    final holdIds = holdIdsFromPayment(payment);
    if (cleanBranchId.isEmpty || holdIds.isEmpty) return;
    final cleanOrderIds = orderIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
    final cleanOrderId = (orderId ?? '').trim().isNotEmpty
        ? orderId!.trim()
        : (cleanOrderIds.isNotEmpty ? cleanOrderIds.first : null);

    for (final holdId in holdIds) {
      await _walletService.captureRedemption(
        operationId: _captureOperationId(
          holdId: holdId,
          orderId: cleanOrderId,
          orderIds: cleanOrderIds,
          source: source,
        ),
        holdId: holdId,
        branchId: cleanBranchId,
        orderId: cleanOrderId,
        orderIds: cleanOrderIds,
      );
    }
  }

  Future<void> releasePayment({
    required PosPayment payment,
    required String branchId,
    required String reason,
  }) async {
    final cleanBranchId = branchId.trim();
    final holdIds = holdIdsFromPayment(payment);
    if (cleanBranchId.isEmpty || holdIds.isEmpty) return;
    for (final holdId in holdIds) {
      await _walletService.releaseRedemptionHold(
        operationId: _releaseOperationId(holdId: holdId, reason: reason),
        holdId: holdId,
        branchId: cleanBranchId,
        reason: reason,
      );
    }
  }

  void capturePaymentEventually({
    required PosPayment payment,
    required String branchId,
    String? orderId,
    Iterable<String> orderIds = const <String>[],
    String source = 'pos',
  }) {
    if (!hasWalletPayment(payment)) return;
    unawaited(capturePayment(
      payment: payment,
      branchId: branchId,
      orderId: orderId,
      orderIds: orderIds,
      source: source,
    ).catchError((error) {
      debugPrint('Wallet capture deferred ($source): $error');
    }));
  }

  void releasePaymentEventually({
    required PosPayment payment,
    required String branchId,
    required String reason,
  }) {
    if (!hasWalletPayment(payment)) return;
    unawaited(releasePayment(
      payment: payment,
      branchId: branchId,
      reason: reason,
    ).catchError((error) {
      debugPrint('Wallet hold release failed ($reason): $error');
    }));
  }

  /// Robustly reverts wallet points or releases active holds when an order is cancelled.
  Future<void> refundOrReleaseForOrder({
    required String orderId,
    String? branchId,
    String reason = 'order_cancelled',
    String source = 'pos',
  }) async {
    final cleanOrderId = orderId.trim();
    if (cleanOrderId.isEmpty) return;

    try {
      final doc = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(cleanOrderId)
          .get();
      if (!doc.exists) return;
      final data = doc.data() ?? <String, dynamic>{};

      // Extract all wallet hold IDs associated with this order
      final holdIds = <String>{};
      final rawHoldIds = data['walletHoldIds'] ?? data['walletCaptureHoldIds'];
      if (rawHoldIds is Iterable) {
        for (final id in rawHoldIds) {
          final s = id?.toString().trim() ?? '';
          if (s.isNotEmpty) holdIds.add(s);
        }
      }

      final payments = data['payments'];
      if (payments is Iterable) {
        for (final p in payments) {
          if (p is Map) {
            final hId = p['walletHoldId']?.toString().trim() ?? '';
            if (hId.isNotEmpty) holdIds.add(hId);
            if (p['splits'] is Iterable) {
              for (final sp in (p['splits'] as Iterable)) {
                if (sp is Map) {
                  final sphId = sp['walletHoldId']?.toString().trim() ?? '';
                  if (sphId.isNotEmpty) holdIds.add(sphId);
                }
              }
            }
          }
        }
      }

      if (holdIds.isEmpty) return;

      final targetBranchId = (branchId != null && branchId.trim().isNotEmpty)
          ? branchId.trim()
          : (data['branchId']?.toString() ??
              (data['branchIds'] is List && (data['branchIds'] as List).isNotEmpty
                  ? (data['branchIds'] as List).first.toString()
                  : ''));

      for (final holdId in holdIds) {
        try {
          final holdDoc = await FirebaseFirestore.instance
              .collection('wallet_holds')
              .doc(holdId)
              .get();
          final holdData = holdDoc.data() ?? {};
          final status = holdData['status']?.toString().toLowerCase();

          if (status == 'captured') {
            await _walletService.refundTransaction(
              operationId: 'wallet_refund_cancel_${cleanOrderId}_$holdId',
              holdId: holdId,
              branchId: targetBranchId,
              orderId: cleanOrderId,
              orderIds: [cleanOrderId],
              reason: 'Order $cleanOrderId cancelled: $reason',
            );
          } else if (status == 'active') {
            await _walletService.releaseRedemptionHold(
              operationId: 'wallet_release_cancel_${cleanOrderId}_$holdId',
              holdId: holdId,
              branchId: targetBranchId,
              reason: 'order_cancelled',
            );
          }
        } catch (e) {
          debugPrint('⚠️ Wallet hold refund/release failed for hold $holdId: $e');
        }
      }
    } catch (e) {
      debugPrint('⚠️ Failed to process wallet refund for order $cleanOrderId: $e');
    }
  }

  String _captureOperationId({
    required String holdId,
    required String? orderId,
    required List<String> orderIds,
    required String source,
  }) {
    final target = (orderId ?? '').trim().isNotEmpty
        ? orderId!.trim()
        : (orderIds.isNotEmpty ? orderIds.join('_') : 'pending_order');
    return 'wallet_capture_${_safePart(source)}_${_safePart(target)}_${_safePart(holdId)}';
  }

  String _releaseOperationId({
    required String holdId,
    required String reason,
  }) {
    return 'wallet_release_${_safePart(reason)}_${_safePart(holdId)}';
  }

  String _safePart(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_.:-]'), '_');
    return cleaned.isEmpty ? 'wallet' : cleaned;
  }
}
