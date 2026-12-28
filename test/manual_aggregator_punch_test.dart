import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_order_lifecycle.dart';
import 'package:mdd/services/pos/pos_register_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PosCartItem channelPrices & overrides', () {
    test('parses positive channel prices and ignores invalid entries', () {
      final parsed = PosCartItem.parseChannelPrices({
        'talabat': 28.5,
        'snoonu': '27',
        'keeta': 0,
        'rafeeq': -5,
        'bad': 'abc',
      });
      expect(parsed, {'talabat': 28.5, 'snoonu': 27.0});
    });

    test('parses optional per-dish commission overrides (0..100) with aliases', () {
      final parsed = PosCartItem.parseChannelCommissions({
        'talabat': '22.5%',
        'rafeq': 18,
        'bad': 140,
        'neg': -2,
        'zero': 0,
      });
      expect(parsed, {'talabat': 22.5, 'rafeq': 18.0, 'zero': 0.0});

      final item = PosCartItem(
        productId: 'dish_c',
        name: 'Combo',
        price: 50.0,
        channelCommissions: parsed,
      );
      expect(item.commissionForChannel('talabat'), 22.5);
      expect(item.commissionForChannel('rafeeq'), 18.0);
      expect(item.commissionForChannel('snoonu'), isNull);
    });

    test('resolves platform price with alias support and preserves base price on copyWith', () {
      final item = PosCartItem(
        productId: 'dish_1',
        name: 'Pancit Canton',
        price: 20.0,
        dishCost: 6.5,
        channelPrices: const {'talabat': 26.0, 'rafeq': 25.0},
      );

      expect(item.priceForChannel('talabat'), 26.0);
      expect(item.priceForChannel('rafeeq'), 25.0);
      expect(item.priceForChannel('snoonu'), isNull);

      final overridden = item.copyWith(
        price: 29.0,
        originalPosPrice: item.price,
        priceSource: 'manual_override',
      );
      final map = overridden.toOrderItemMap();
      expect(map['price'], 29.0);
      expect(map['originalPosPrice'], 20.0);
      expect(map['priceSource'], 'manual_override');
      expect(map['dishCost'], 6.5);
    });
  });

  group('PosPayment aggregator semantics', () {
    test('never kicks cash drawer and sets paymentMode to aggregator', () {
      final payment = PosPayment(
        method: 'talabat',
        label: 'Talabat #8842',
        amount: 100.0,
        appliedAmount: 100.0,
        aggregatorDetails: const PosAggregatorPaymentDetails(
          sourceKey: 'talabat',
          displayName: 'Talabat',
          riderMode: 'aggregator',
          externalOrderId: '8842',
          grossOrderAmount: 100.0,
          commissionPercent: 25.0,
          commissionAmount: 25.0,
          totalDeduction: 25.0,
          netReceivable: 75.0,
          netAfterOwnRiderCost: 75.0,
        ),
      );

      expect(payment.isAggregator, isTrue);
      expect(payment.paymentMode, 'aggregator');
      expect(payment.includesCash, isFalse);
      expect(payment.totalCashAmount, 0.0);
      expect(payment.toMap()['aggregatorDetails']['sourceKey'], 'talabat');
    });
  });

  group('Manual aggregator order downstream parity', () {
    test('isolated from POS till cash and tracked under aggregatorSales', () {
      final m = PosRegisterService.computeMetricsFromOrders(
        sessionId: 'S1',
        orders: [
          {
            'id': 'agg_manual_1',
            'registerSessionId': 'S1',
            'source': 'talabat',
            'orderSource': 'talabat',
            'isAggregatorOrder': true,
            'manualAggregatorEntry': true,
            'aggregatorSource': 'talabat',
            'aggregatorName': 'Talabat',
            'aggregatorExternalOrderId': '8842',
            'Order_type': 'delivery',
            'status': 'preparing',
            'isPaid': true,
            'paymentStatus': 'paid',
            'paymentMethod': 'talabat',
            'totalAmount': 100.0,
            'payments': [
              {
                'method': 'talabat',
                'amount': 100.0,
                'appliedAmount': 100.0,
                'registerSessionId': 'S1',
              },
            ],
          },
        ],
        movements: const [],
      );

      expect(m.totalCashSales, 0.0);
      expect(m.totalCardSales, 0.0);
      expect(m.totalOnlineSales, 0.0);
      expect(m.totalOrders, 0);
      expect(m.aggregatorSales['talabat'], 100.0);
      expect(m.totalAggregatorSales, 100.0);
    });

    test('KDS action uses HAND TO AGGREGATOR RIDER for aggregator fleet', () {
      final action = PosOrderLifecycle.kdsPrimaryAction({
        'Order_type': 'delivery',
        'source': 'talabat',
        'isAggregatorOrder': true,
        'aggregatorRiderMode': 'aggregator',
        'usingAggregatorRider': true,
        'status': 'prepared',
        'isPaid': true,
      });
      expect(action?['label'], 'HAND TO AGGREGATOR RIDER');
      expect(action?['nextStatus'], 'pickedUp');
    });

    test('legacy aggregator order stamped dine_in still hands off to aggregator rider', () {
      final action = PosOrderLifecycle.kdsPrimaryAction({
        'Order_type': 'dine_in',
        'dineInServiceMode': 'counter',
        'source': 'talabat',
        'isAggregatorOrder': true,
        'aggregatorRiderMode': 'aggregator',
        'usingAggregatorRider': true,
        'status': 'prepared',
        'isPaid': true,
      });
      expect(action?['label'], 'HAND TO AGGREGATOR RIDER');
      expect(action?['nextStatus'], 'pickedUp');
    });

    test('self-pickup aggregator order hands off to customer (collected)', () {
      final action = PosOrderLifecycle.kdsPrimaryAction({
        'Order_type': 'pickup',
        'source': 'talabat',
        'isAggregatorOrder': true,
        'status': 'prepared',
        'isPaid': true,
      });
      expect(action?['label'], 'HAND OFF ORDER');
      expect(action?['nextStatus'], 'collected');
    });

    test('AggregatorService recognizes manually punched platform order', () {
      final charge = AggregatorService.calculateOrderCharge({
        'source': 'snoonu',
        'orderSource': 'snoonu',
        'isAggregatorOrder': true,
        'manualAggregatorEntry': true,
        'aggregatorName': 'Snoonu',
        'aggregatorCommissionPercent': 22.0,
        'aggregatorRiderMode': 'aggregator',
        'totalAmount': 100.0,
      });

      expect(charge.isAggregator, isTrue);
      expect(charge.sourceKey, 'snoonu');
      expect(charge.commissionPercentAmount, 22.0);
      expect(charge.netReceivableFromAggregator, 78.0);
    });
  });
}
