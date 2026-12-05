import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/promo_models.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';

void main() {
  group('1. Aggregator Source Normalization & Recognition', () {
    test('normalizes standard aggregator names and aliases', () {
      expect(AggregatorService.normalizeSource('Talabat'), 'talabat');
      expect(AggregatorService.normalizeSource('KEETA'), 'keeta');
      expect(AggregatorService.normalizeSource('keta'), 'keeta');
      expect(AggregatorService.normalizeSource('Snoonu'), 'snoonu');
      expect(AggregatorService.normalizeSource('Rafeeq'), 'rafeeq');
      expect(AggregatorService.normalizeSource('rafeq'), 'rafeeq');
      expect(AggregatorService.normalizeSource('Sendit'), 'sendit');
    });

    test('correctly identifies known default aggregators', () {
      expect(AggregatorService.isKnownAggregatorSource('talabat'), isTrue);
      expect(AggregatorService.isKnownAggregatorSource('keeta'), isTrue);
      expect(AggregatorService.isKnownAggregatorSource('snoonu'), isTrue);
      expect(AggregatorService.isKnownAggregatorSource('rafeeq'), isTrue);
      expect(AggregatorService.isKnownAggregatorSource('sendit'), isTrue);
      expect(AggregatorService.isKnownAggregatorSource('pos'), isFalse);
      expect(AggregatorService.isKnownAggregatorSource('direct_web'), isFalse);
    });

    test('extracts aggregator source across multiple incoming order field variants', () {
      expect(AggregatorService.sourceFromOrder({'aggregatorSource': 'talabat'}), 'talabat');
      expect(AggregatorService.sourceFromOrder({'aggregator': 'snoonu'}), 'snoonu');
      expect(AggregatorService.sourceFromOrder({'Order_source': 'keeta'}), 'keeta');
      expect(AggregatorService.sourceFromOrder({'source': 'rafeeq'}), 'rafeeq');
      expect(AggregatorService.sourceFromOrder({'platform': 'sendit'}), 'sendit');
      expect(AggregatorService.sourceFromOrder({'salesChannel': 'talabat'}), 'talabat');
      expect(AggregatorService.sourceFromOrder({'source': 'pos'}), 'pos');
    });
  });

  group('2. Commission & Order Charge Calculation', () {
    test('calculates correct deduction with percent, fixed, and aggregator rider fee', () {
      final config = AggregatorConfig(
        id: 'talabat',
        name: 'Talabat',
        sourceKey: 'talabat',
        isActive: true,
        isBuiltIn: true,
        commissionPercent: 20.0, // 20%
        commissionPerOrder: 2.0,  // 2 QAR fixed
        riderRatePerDelivery: 5.0, // 5 QAR rider fee
        riderMode: AggregatorService.riderModeAggregator,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      final charge = AggregatorService.calculateOrderCharge(
        {
          'totalAmount': 100.0,
          'source': 'talabat',
          'isAggregatorOrder': true,
        },
        config: config,
      );

      expect(charge.isAggregator, isTrue);
      expect(charge.grossOrderAmount, 100.0);
      expect(charge.commissionPercent, 20.0);
      expect(charge.commissionPercentAmount, 20.0); // 20% of 100
      expect(charge.commissionPerOrderAmount, 2.0);
      expect(charge.aggregatorRiderFee, 5.0);
      expect(charge.ownRiderCost, 0.0);
      expect(charge.totalAggregatorDeduction, 27.0); // 20 + 2 + 5
      expect(charge.netReceivableFromAggregator, 73.0); // 100 - 27
      expect(charge.usesAggregatorRider, isTrue);
    });

    test('calculates correct deduction with own rider mode', () {
      final config = AggregatorConfig(
        id: 'snoonu',
        name: 'Snoonu',
        sourceKey: 'snoonu',
        isActive: true,
        isBuiltIn: true,
        commissionPercent: 15.0,
        commissionPerOrder: 0.0,
        riderRatePerDelivery: 10.0,
        riderMode: AggregatorService.riderModeOwn,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      final charge = AggregatorService.calculateOrderCharge(
        {
          'totalAmount': 200.0,
          'source': 'snoonu',
          'isAggregatorOrder': true,
        },
        config: config,
      );

      expect(charge.commissionPercentAmount, 30.0); // 15% of 200
      expect(charge.aggregatorRiderFee, 0.0); // own rider -> no aggregator rider fee deducted
      expect(charge.ownRiderCost, 10.0); // internal rider cost
      expect(charge.totalAggregatorDeduction, 30.0);
      expect(charge.netReceivableFromAggregator, 170.0); // 200 - 30
      expect(charge.netAfterOwnRiderCost, 160.0); // 170 - 10
      expect(charge.usesAggregatorRider, isFalse);
      expect(charge.requiresOwnRider, isTrue);
    });

    test('branch rate override takes precedence over global aggregator defaults', () {
      final config = AggregatorConfig(
        id: 'keeta',
        name: 'Keeta',
        sourceKey: 'keeta',
        isActive: true,
        isBuiltIn: true,
        commissionPercent: 22.0,
        commissionPerOrder: 1.0,
        riderRatePerDelivery: 0.0,
        riderMode: AggregatorService.riderModeAggregator,
        branchRates: {
          'branch_mansoura': AggregatorBranchRate(
            branchId: 'branch_mansoura',
            isEnabled: true,
            commissionPercent: 18.0, // Special discounted rate for this branch
            commissionPerOrder: 0.5,
            riderRatePerDelivery: 0.0,
            riderMode: AggregatorService.riderModeAggregator,
          ),
        },
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );

      final charge = AggregatorService.calculateOrderCharge(
        {
          'totalAmount': 100.0,
          'source': 'keeta',
          'branchIds': ['branch_mansoura'],
          'isAggregatorOrder': true,
        },
        config: config,
      );

      expect(charge.commissionPercent, 18.0);
      expect(charge.commissionPercentAmount, 18.0);
      expect(charge.commissionPerOrderAmount, 0.5);
      expect(charge.totalAggregatorDeduction, 18.5);
      expect(charge.netReceivableFromAggregator, 81.5);
    });
  });

  group('3. PromoSaleModel Channel Scoping & Isolation', () {
    test('defaults channelScope to [direct_web, pos] for backward compatibility', () {
      final sale = PromoSaleModel(
        saleId: 'sale_1',
        name: 'Weekend Discount',
        description: 'Test sale',
        imageUrl: '',
        discountType: 'percentage',
        discountValue: 10.0,
        targetType: 'all',
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 30),
        isActive: true,
        stackableWithCoupons: false,
        priority: 1,
        branchIds: ['branch_1'],
      );

      expect(sale.channelScope, ['direct_web', 'pos']);
      expect(sale.channelScope.contains('talabat'), isFalse);
      expect(sale.channelScope.contains('keeta'), isFalse);
      expect(sale.channelScope.contains('snoonu'), isFalse);
    });

    test('serializes and deserializes explicit multi-channel scope', () {
      final original = PromoSaleModel(
        saleId: 'mega_sale',
        name: 'Aggregator Mega Promo',
        description: 'Applied on third party portals',
        imageUrl: '',
        discountType: 'fixed',
        discountValue: 15.0,
        targetType: 'all',
        startDate: DateTime(2026, 9, 1),
        endDate: DateTime(2026, 9, 15),
        isActive: true,
        stackableWithCoupons: true,
        priority: 2,
        branchIds: ['branch_1'],
        channelScope: ['direct_web', 'pos', 'talabat', 'keeta', 'snoonu'],
      );

      final map = original.toMap();
      expect(map['channelScope'], ['direct_web', 'pos', 'talabat', 'keeta', 'snoonu']);

      final restored = PromoSaleModel.fromMap(map, 'mega_sale');
      expect(restored.channelScope, containsAll(['direct_web', 'pos', 'talabat', 'keeta', 'snoonu']));
      expect(restored.channelScope.length, 5);
    });

    test('fromMap gracefully defaults legacy documents missing channelScope', () {
      final legacyMap = {
        'name': 'Legacy Old Sale',
        'description': '',
        'discountType': 'percentage',
        'discountValue': 20.0,
        'targetType': 'all',
        'isActive': true,
        'branchIds': ['b1'],
        // Note: channelScope is deliberately omitted
      };

      final restored = PromoSaleModel.fromMap(legacyMap, 'legacy_doc');
      expect(restored.channelScope, ['direct_web', 'pos']);
    });
  });

  group('4. Omnichannel Pricing & Markup Logic', () {
    test('calculates exact markup across all aggregators', () {
      const basePrice = 40.0;
      const markupPct = 15.0; // 15%

      final markedUp = (basePrice * (1 + (markupPct / 100))).toStringAsFixed(2);
      expect(markedUp, '46.00');

      final channelPrices = {
        'talabat': double.parse(markedUp),
        'keeta': double.parse(markedUp),
        'snoonu': double.parse(markedUp),
        'pos': basePrice,
        'web': basePrice,
      };

      expect(channelPrices['talabat'], 46.0);
      expect(channelPrices['keeta'], 46.0);
      expect(channelPrices['snoonu'], 46.0);
    });
  });
}
