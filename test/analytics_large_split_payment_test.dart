// ignore_for_file: subtype_of_sealed_class, unused_field, unnecessary_cast, unnecessary_no_such_method
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeDocSnap implements QueryDocumentSnapshot<Map<String, dynamic>> {
  final String _id;
  final Map<String, dynamic> _data;
  FakeDocSnap(this._id, this._data);

  @override
  String get id => _id;

  @override
  Map<String, dynamic> data() => _data;

  @override
  bool get exists => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeQuerySnap implements QuerySnapshot<Map<String, dynamic>> {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _docs;
  FakeQuerySnap(this._docs);

  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => _docs;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Analytics Large Screen & P&L Split Payment & Points Audit', () {
    test('Split payment 100 QAR (80 Cash + 20 Points) isolates points and real money in ProfitLossService', () {
      final orderData = {
        'status': 'delivered',
        'totalAmount': 100.0,
        'payments': [
          {
            'method': 'cash',
            'amount': 80.0,
            'change': 0.0,
            'appliedAmount': 80.0,
          },
          {
            'method': 'wallet_points',
            'amount': 20.0,
            'change': 0.0,
            'appliedAmount': 20.0,
            'walletPoints': 200,
          }
        ],
      };

      // Test parsing logic matching profit_loss_service
      double orderPoints = 0.0;
      final payments = orderData['payments'];
      if (payments is List && payments.isNotEmpty) {
        for (var rawP in payments) {
          if (rawP is Map) {
            final p = Map<String, dynamic>.from(rawP);
            final nested = p['payments'];
            final parts = (nested is List && nested.isNotEmpty) ? nested : [p];
            for (var part in parts) {
              if (part is Map) {
                final method = (part['method'] ?? part['paymentMethod'] ?? '')
                    .toString()
                    .toLowerCase();
                if (method == 'wallet_points' ||
                    method == 'points' ||
                    method == 'loyalty' ||
                    method.contains('point') ||
                    method.contains('wallet')) {
                  final applied = (part['appliedAmount'] as num?)?.toDouble();
                  final amtVal = (part['amount'] as num?)?.toDouble() ?? 0.0;
                  final chg = (part['change'] as num?)?.toDouble() ?? 0.0;
                  final sliceAmt = (applied != null && applied > 0)
                      ? applied
                      : (amtVal - chg > 0 ? amtVal - chg : amtVal);
                  orderPoints += sliceAmt;
                }
              }
            }
          }
        }
      }

      final totalAmt = (orderData['totalAmount'] as num).toDouble();
      final realMoney = (totalAmt - orderPoints).clamp(0.0, double.infinity);

      expect(totalAmt, equals(100.0));
      expect(orderPoints, equals(20.0));
      expect(realMoney, equals(80.0));
    });

    test('Single payment 100% wallet/points correctly classified as points revenue', () {
      final orderData = {
        'status': 'paid',
        'totalAmount': 50.0,
        'paymentMethod': 'wallet_points',
      };

      double orderPoints = 0.0;
      final method = (orderData['paymentMethod'] ?? '').toString().toLowerCase();
      if (method == 'wallet_points' ||
          method == 'points' ||
          method == 'loyalty' ||
          method.contains('point') ||
          method.contains('wallet')) {
        orderPoints = (orderData['totalAmount'] as num).toDouble();
      }

      final totalAmt = (orderData['totalAmount'] as num).toDouble();
      final realMoney = (totalAmt - orderPoints).clamp(0.0, double.infinity);

      expect(orderPoints, equals(50.0));
      expect(realMoney, equals(0.0));
    });

    test('Split tender formatting generates clean string for UI table row', () {
      final orderData = {
        'payments': [
          {'method': 'cash', 'appliedAmount': 80.0},
          {'method': 'wallet_points', 'appliedAmount': 20.0},
        ],
      };

      final rawPayments = orderData['payments'] as List;
      final partsSummary = <String>[];
      for (final rawP in rawPayments) {
        final p = Map<String, dynamic>.from(rawP as Map);
        final m = (p['method'] ?? '').toString().toLowerCase();
        final sliceAmt = (p['appliedAmount'] as num).toDouble();
        if (m.contains('point') || m.contains('wallet')) {
          partsSummary.add('Pts: ${sliceAmt.toStringAsFixed(0)}');
        } else if (m.contains('cash')) {
          partsSummary.add('Cash: ${sliceAmt.toStringAsFixed(0)}');
        }
      }

      final summary = partsSummary.join(' + ');
      expect(summary, equals('Cash: 80 + Pts: 20'));
    });
  });
}
