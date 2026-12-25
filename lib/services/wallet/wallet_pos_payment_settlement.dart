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

  /// Recursively extracts all wallet hold IDs from an order document map,
  /// matching `walletHoldIdsFromOrder` in `functions/walletFunctions.js`.
  static List<String> holdIdsFromOrderData(Map<String, dynamic> data) {
    final ids = <String>{};

    void visit(dynamic value) {
      if (value == null) return;
      if (value is Iterable) {
        for (final item in value) {
          visit(item);
        }
        return;
      }
      if (value is Map) {
        final holdId =
            (value['walletHoldId'] ?? value['holdId'])?.toString().trim() ?? '';
        if (holdId.isNotEmpty && holdId != 'null') {
          ids.add(holdId);
        }
        visit(value['walletHoldIds']);
        visit(value['walletCaptureHoldIds']);
        visit(value['walletPendingHoldIds']);
        visit(value['paymentParts']);
        visit(value['payments']);
        visit(value['splits']);
        visit(value['payment']);
        return;
      }
      final text = value.toString().trim();
      if (text.isNotEmpty && text != 'null') {
        ids.add(text);
      }
    }

    visit(data['walletHoldIds']);
    visit(data['walletCaptureHoldIds']);
    visit(data['walletHoldId']);
    visit(data['walletPendingHoldIds']);
    visit(data['payments']);
    visit(data['payment']);
    visit(data['paymentParts']);
    visit(data['splits']);

    return ids.toList(growable: false)..sort();
  }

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
      try {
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
      } catch (error) {
        debugPrint(
          '[WalletSettlement] action=capture status=failed '
          'source=$source branchId=$cleanBranchId orderId=${cleanOrderId ?? ''} '
          'holdId=$holdId error=$error',
        );
        rethrow;
      }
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
      try {
        await _walletService.releaseRedemptionHold(
          operationId: _releaseOperationId(holdId: holdId, reason: reason),
          holdId: holdId,
          branchId: cleanBranchId,
          reason: reason,
        );
      } catch (error) {
        debugPrint(
          '[WalletSettlement] action=release status=failed '
          'reason=$reason branchId=$cleanBranchId holdId=$holdId error=$error',
        );
        rethrow;
      }
    }
  }

  void captureOrderWalletHoldsEventually({
    required String orderId,
    required String branchId,
    required Iterable<String> holdIds,
    String source = 'offline_pos_sync',
  }) {
    final cleanBranchId = branchId.trim();
    final cleanOrderId = orderId.trim();
    final cleanHoldIds = holdIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
    if (cleanBranchId.isEmpty || cleanOrderId.isEmpty || cleanHoldIds.isEmpty) {
      return;
    }
    unawaited(() async {
      for (final holdId in cleanHoldIds) {
        try {
          await _walletService.captureRedemption(
            operationId: _captureOperationId(
              holdId: holdId,
              orderId: cleanOrderId,
              orderIds: [cleanOrderId],
              source: source,
            ),
            holdId: holdId,
            branchId: cleanBranchId,
            orderId: cleanOrderId,
            orderIds: [cleanOrderId],
          );
        } catch (error) {
          debugPrint(
            '[WalletSettlement] action=capture_deferred status=failed '
            'source=$source branchId=$cleanBranchId orderId=$cleanOrderId '
            'holdId=$holdId error=$error',
          );
        }
      }
    }());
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
      debugPrint(
        '[WalletSettlement] action=capture_deferred status=failed '
        'source=$source branchId=$branchId orderId=${orderId ?? ''} '
        'holdIds=${holdIdsFromPayment(payment).join(",")} error=$error',
      );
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
      debugPrint(
        '[WalletSettlement] action=release_deferred status=failed '
        'reason=$reason branchId=$branchId '
        'holdIds=${holdIdsFromPayment(payment).join(",")} error=$error',
      );
    }));
  }

  /// Robustly reverts wallet points or releases active holds when an order is cancelled.
  /// Supports optional partial refunds via [partialPointsByHoldId] (explicit points per hold)
  /// or [refundRatio] (0.0–1.0 applied to each captured hold's remaining points).
  /// Note: `walletRefundTransaction` is manager-only server-side; cashiers lacking
  /// manager permission will fail for captured holds and this method returns `false`.
  /// Returns `true` if all holds succeeded (or none existed), `false` if any failed.
  Future<bool> refundOrReleaseForOrder({
    required String orderId,
    String? branchId,
    String reason = 'order_cancelled',
    String source = 'pos',
    double? refundRatio,
    Map<String, int>? partialPointsByHoldId,
  }) async {
    final cleanOrderId = orderId.trim();
    if (cleanOrderId.isEmpty) return true;

    final clampedRatio =
        refundRatio != null ? refundRatio.clamp(0.0, 1.0).toDouble() : null;

    var allSucceeded = true;
    try {
      final doc = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(cleanOrderId)
          .get();
      if (!doc.exists) return true;
      final data = doc.data() ?? <String, dynamic>{};

      final holdIds = holdIdsFromOrderData(data);
      if (holdIds.isEmpty) return true;

      final targetBranchId = (branchId != null && branchId.trim().isNotEmpty)
          ? branchId.trim()
          : (data['branchId']?.toString().trim() ??
              (data['branchIds'] is List &&
                      (data['branchIds'] as List).isNotEmpty
                  ? (data['branchIds'] as List).first.toString().trim()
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
            final capturedPoints = (holdData['points'] is num)
                ? (holdData['points'] as num).toInt()
                : (int.tryParse(holdData['points']?.toString() ?? '') ?? 0);
            final alreadyRefunded = (holdData['refundedPoints'] is num)
                ? (holdData['refundedPoints'] as num).toInt()
                : (int.tryParse(holdData['refundedPoints']?.toString() ?? '') ??
                    0);
            final remainingPoints =
                capturedPoints > alreadyRefunded ? capturedPoints - alreadyRefunded : 0;

            int? refundPoints;
            if (partialPointsByHoldId != null &&
                partialPointsByHoldId.containsKey(holdId)) {
              refundPoints = partialPointsByHoldId[holdId];
              if (refundPoints == null || refundPoints <= 0) {
                continue;
              }
            } else if (clampedRatio != null && clampedRatio < 1.0) {
              if (capturedPoints > 0) {
                final computed = (capturedPoints * clampedRatio).round();
                refundPoints = remainingPoints > 0 && computed > remainingPoints
                    ? remainingPoints
                    : computed;
                if (refundPoints <= 0) continue;
              }
            }

            final opSuffix = refundPoints != null
                ? '_pts_${refundPoints}_${_safePart(reason)}'
                : '';
            await _walletService.refundTransaction(
              operationId: 'wallet_refund_order_${cleanOrderId}_$holdId$opSuffix',
              holdId: holdId,
              branchId: targetBranchId,
              orderId: cleanOrderId,
              orderIds: [cleanOrderId],
              points: refundPoints,
              reason: 'Order $cleanOrderId cancelled: $reason',
            );
          } else if (status == 'active') {
            await _walletService.releaseRedemptionHold(
              operationId: 'wallet_release_refund_${cleanOrderId}_$holdId',
              holdId: holdId,
              branchId: targetBranchId,
              reason: 'order_cancelled',
            );
          }
        } catch (e) {
          allSucceeded = false;
          final errText = e.toString().toLowerCase();
          final isPermissionDenied = errText.contains('permission') ||
              errText.contains('manager');
          debugPrint(
            '[WalletSettlement] action=refund_or_release status=failed '
            '${isPermissionDenied ? 'reason_code=manager_permission_required ' : ''}'
            'source=$source branchId=$targetBranchId orderId=$cleanOrderId '
            'holdId=$holdId reason=$reason error=$e',
          );
        }
      }
      return allSucceeded;
    } catch (e) {
      debugPrint(
        '[WalletSettlement] action=refund_or_release status=failed '
        'source=$source orderId=$cleanOrderId reason=$reason error=$e',
      );
      return false;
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
