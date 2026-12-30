import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mdd/Screens/pos/DeliveryOrdersPanel.dart';
import 'package:mdd/Screens/pos/OnlineOrdersPanel.dart';
import 'package:mdd/Screens/pos/PosScreen.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';

void main() {
  group('POS Orders vs Online Orders separation', () {
    const configs = <AggregatorConfig>[];

    final talabatOrder = <String, dynamic>{
      'source': 'talabat',
      'Order_type': 'delivery',
      'status': 'pending',
      'orderNumber': '1001',
      'externalOrderId': 'TLB-9988',
      'customerName': 'Aisha',
      'customerPhone': '55112233',
      'totalAmount': 85.0,
      'isAggregatorOrder': true,
    };
    final snoonuOrder = <String, dynamic>{
      'source': 'snoonu',
      'Order_type': 'delivery',
      'status': 'preparing',
      'orderNumber': '1002',
      'externalOrderId': 'SNN-4455',
      'customerName': 'Omar',
      'customerPhone': '55443322',
      'totalAmount': 62.5,
      'isAggregatorOrder': true,
    };
    final rafeeqOrder = <String, dynamic>{
      'source': 'rafeeq',
      'Order_type': 'delivery',
      'status': 'prepared',
      'orderNumber': '1003',
      'totalAmount': 45.0,
      'isAggregatorOrder': true,
    };
    final keetaOrder = <String, dynamic>{
      'source': 'keeta',
      'Order_type': 'delivery',
      'status': 'delivered',
      'orderNumber': '1004',
      'totalAmount': 70.0,
      'isAggregatorOrder': true,
    };

    final kioskOrder = <String, dynamic>{
      'source': 'kiosk',
      'Order_type': 'takeaway',
      'status': 'pending',
      'orderNumber': '2001',
      'totalAmount': 35.0,
    };
    final dineInOrder = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'dine_in',
      'status': 'preparing',
      'tableNumber': '4',
      'orderNumber': '2002',
      'totalAmount': 120.0,
    };
    final takeawayOrder = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'takeaway',
      'status': 'prepared',
      'orderNumber': '2003',
      'totalAmount': 40.0,
    };
    final inHouseDeliveryOrder = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'delivery',
      'status': 'pending',
      'orderNumber': '2004',
      'totalAmount': 95.0,
    };
    final websiteOrder = <String, dynamic>{
      'source': 'web_app',
      'Order_type': 'delivery',
      'status': 'pending',
      'orderNumber': '3001',
      'totalAmount': 55.0,
    };
    final whatsappOrder = <String, dynamic>{
      'source': 'whatsapp',
      'Order_type': 'delivery',
      'status': 'pending',
      'orderNumber': '3002',
      'totalAmount': 48.0,
    };

    test('PosViewMode places onlineOrders at the very end', () {
      expect(PosViewMode.values.last, PosViewMode.onlineOrders);
    });

    test('POS in-house filter strictly excludes ALL aggregator, website, and whatsapp orders', () {
      for (final online in [
        talabatOrder,
        snoonuOrder,
        rafeeqOrder,
        keetaOrder,
        websiteOrder,
        whatsappOrder,
      ]) {
        for (final filter in PosInHouseOrderFilter.values) {
          expect(
            DeliveryOrdersBoardLogic.matchesInHouseFilter(
              online,
              filter: filter,
              onlyUnpaid: false,
              configs: configs,
            ),
            isFalse,
            reason:
                'Online order ${online['source']} must never appear in POS Orders (${filter.name})',
          );
        }
      }
    });

    test('POS in-house filter includes only matching Kiosk, Dine-In, Takeaway, Delivery', () {
      expect(
        DeliveryOrdersBoardLogic.matchesInHouseFilter(
          kioskOrder,
          filter: PosInHouseOrderFilter.kiosk,
          onlyUnpaid: false,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesInHouseFilter(
          kioskOrder,
          filter: PosInHouseOrderFilter.takeaway,
          onlyUnpaid: false,
          configs: configs,
        ),
        isFalse,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesInHouseFilter(
          dineInOrder,
          filter: PosInHouseOrderFilter.dineIn,
          onlyUnpaid: false,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesInHouseFilter(
          takeawayOrder,
          filter: PosInHouseOrderFilter.takeaway,
          onlyUnpaid: false,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesInHouseFilter(
          inHouseDeliveryOrder,
          filter: PosInHouseOrderFilter.delivery,
          onlyUnpaid: false,
          configs: configs,
        ),
        isTrue,
      );
      for (final order in [
        kioskOrder,
        dineInOrder,
        takeawayOrder,
        inHouseDeliveryOrder,
      ]) {
        expect(
          DeliveryOrdersBoardLogic.matchesInHouseFilter(
            order,
            filter: PosInHouseOrderFilter.all,
            onlyUnpaid: false,
            configs: configs,
          ),
          isTrue,
        );
      }
    });

    test('OrdersBoardScope.inHouseOnly works in legacy matchesFilters helper', () {
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          talabatOrder,
          platform: DeliveryPlatform.all,
          onlyUnpaid: false,
          configs: configs,
          scope: OrdersBoardScope.inHouseOnly,
        ),
        isFalse,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          talabatOrder,
          platform: DeliveryPlatform.all,
          onlyUnpaid: false,
          configs: configs,
          scope: OrdersBoardScope.aggregatorsOnly,
        ),
        isTrue,
      );
    });

    test('OnlineOrdersBoardLogic accepts aggregators, website (web/web_app), and whatsapp', () {
      expect(
        OnlineOrdersBoardLogic.isAggregator(kioskOrder, configs: configs),
        isFalse,
      );
      expect(
        OnlineOrdersBoardLogic.isAggregator(inHouseDeliveryOrder, configs: configs),
        isFalse,
      );
      expect(
        OnlineOrdersBoardLogic.isAggregator(talabatOrder, configs: configs),
        isTrue,
      );
      expect(
        OnlineOrdersBoardLogic.isAggregator(websiteOrder, configs: configs),
        isTrue,
      );
      expect(
        OnlineOrdersBoardLogic.isAggregator(whatsappOrder, configs: configs),
        isTrue,
      );
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          websiteOrder,
          configs: configs,
          aggregatorSourceKey: 'website',
        ),
        isTrue,
      );
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          whatsappOrder,
          configs: configs,
          aggregatorSourceKey: 'whatsapp',
        ),
        isTrue,
      );

      expect(
        OnlineOrdersBoardLogic.stageForData(talabatOrder),
        OnlineOrderStage.pending,
      );
      expect(
        OnlineOrdersBoardLogic.stageForData(snoonuOrder),
        OnlineOrderStage.preparing,
      );
      expect(
        OnlineOrdersBoardLogic.stageForData(rafeeqOrder),
        OnlineOrderStage.ready,
      );
      expect(
        OnlineOrdersBoardLogic.stageForData(keetaOrder),
        OnlineOrderStage.completed,
      );
      expect(
        OnlineOrdersBoardLogic.stageForData({'status': 'cancelled'}),
        OnlineOrderStage.cancelled,
      );
    });

    test('OnlineOrdersBoardLogic searches by external order ID, phone, and name', () {
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          talabatOrder,
          configs: configs,
          searchQuery: 'tlb-99',
        ),
        isTrue,
      );
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          talabatOrder,
          configs: configs,
          searchQuery: '55112233',
        ),
        isTrue,
      );
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          talabatOrder,
          configs: configs,
          searchQuery: 'omar',
        ),
        isFalse,
      );
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          talabatOrder,
          configs: configs,
          aggregatorSourceKey: 'snoonu',
        ),
        isFalse,
      );
    });

    test('OnlineOrdersBoardLogic SLA urgency colors follow thresholds', () {
      expect(
        OnlineOrdersBoardLogic.slaColor(5, OnlineOrderStage.pending),
        equals(const Color(0xFF16A34A)),
      );
      expect(
        OnlineOrdersBoardLogic.slaColor(12, OnlineOrderStage.pending),
        equals(const Color(0xFFD97706)),
      );
      expect(
        OnlineOrdersBoardLogic.slaColor(25, OnlineOrderStage.pending),
        equals(const Color(0xFFDC2626)),
      );
      expect(
        OnlineOrdersBoardLogic.slaColor(40, OnlineOrderStage.completed),
        equals(const Color(0xFF64748B)),
      );
      expect(OnlineOrdersBoardLogic.formatElapsed(0), '<1m');
      expect(OnlineOrdersBoardLogic.formatElapsed(14), '14m');
      expect(OnlineOrdersBoardLogic.formatElapsed(75), '1h 15m');
    });

    test('OnlineOrdersBoardLogic stage: null returns orders from every stage', () {
      for (final order in [
        talabatOrder,
        snoonuOrder,
        rafeeqOrder,
        keetaOrder,
        {'source': 'talabat', 'Order_type': 'delivery', 'status': 'cancelled', 'isAggregatorOrder': true},
      ]) {
        expect(
          OnlineOrdersBoardLogic.matchesFilters(
            order,
            configs: configs,
            stage: null,
          ),
          isTrue,
        );
      }
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          talabatOrder,
          configs: configs,
          stage: OnlineOrderStage.preparing,
        ),
        isFalse,
      );
      expect(
        OnlineOrdersBoardLogic.matchesFilters(
          snoonuOrder,
          configs: configs,
          stage: OnlineOrderStage.preparing,
        ),
        isTrue,
      );
    });
  });
}
