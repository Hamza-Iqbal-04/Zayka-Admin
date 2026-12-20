import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/DeliveryOrdersPanel.dart';
import 'package:mdd/services/aggregators/aggregator_service.dart';

void main() {
  group('DeliveryOrdersLayoutSpec', () {
    test('opens order detail as sidebar on POS and tablet widths (>= 680)', () {
      for (final width in [800.0, 944.0, 1024.0]) {
        final unselected = DeliveryOrdersLayoutSpec.resolveForWidth(
          width,
          hasSelection: false,
        );
        expect(unselected.isPhoneOverlay, isFalse);
        expect(unselected.showSidebar, isFalse);

        final selected = DeliveryOrdersLayoutSpec.resolveForWidth(
          width,
          hasSelection: true,
        );
        expect(selected.isPhoneOverlay, isFalse);
        expect(selected.showSidebar, isTrue);
        expect(selected.sidebarWidth, inInclusiveRange(320.0, 460.0));
        expect(width - selected.sidebarWidth, greaterThanOrEqualTo(430.0));
      }
    });

    test('keeps sidebar visible on desktop widths (>= 1180) and overlays only on phone (< 680)', () {
      final desktopUnselected = DeliveryOrdersLayoutSpec.resolveForWidth(
        1280.0,
        hasSelection: false,
      );
      expect(desktopUnselected.isPhoneOverlay, isFalse);
      expect(desktopUnselected.showSidebar, isTrue);
      expect(desktopUnselected.sidebarWidth, inInclusiveRange(430.0, 500.0));

      final phoneSelected = DeliveryOrdersLayoutSpec.resolveForWidth(
        520.0,
        hasSelection: true,
      );
      expect(phoneSelected.isPhoneOverlay, isTrue);
      expect(phoneSelected.showSidebar, isFalse);
    });
  });

  group('DeliveryOrdersBoardLogic sorting (latest orders first)', () {
    test('places latest orders above older stale orders across Timestamp, int, and ISO fields', () {
      final now = DateTime.utc(2026, 12, 13, 20, 0, 0);
      final staleOlder = <String, dynamic>{
        'status': 'pending',
        'staleOrder': true,
        'timestamp': Timestamp.fromDate(now.subtract(const Duration(hours: 6))),
      };
      final latestPos = <String, dynamic>{
        'status': 'preparing',
        'source': 'pos',
        'timestamp': Timestamp.fromDate(now.subtract(const Duration(minutes: 1))),
      };
      final middleIso = <String, dynamic>{
        'status': 'prepared',
        'createdAt': now.subtract(const Duration(minutes: 15)).toIso8601String(),
      };
      final pendingWrite = <String, dynamic>{
        'status': 'pending',
        'source': 'pos',
      };

      final items = <Map<String, dynamic>>[staleOlder, middleIso, latestPos];
      items.sort((a, b) => DeliveryOrdersBoardLogic.compareOrderData(a, b));
      expect(items, [latestPos, middleIso, staleOlder]);

      // Pending serverTimestamp local write gets sorted right to the top
      expect(
        DeliveryOrdersBoardLogic.compareOrderData(
          pendingWrite,
          latestPos,
          aHasPendingWrites: true,
          nowMillis: now.millisecondsSinceEpoch,
        ),
        lessThan(0),
      );
    });
  });

  group('DeliveryOrdersBoardLogic filtering (Unpaid combines with all filters)', () {
    final configs = <AggregatorConfig>[
      AggregatorConfig(
        id: 'jahez',
        name: 'Jahez',
        sourceKey: 'jahez',
        logoUrl: '',
        isActive: true,
        isBuiltIn: false,
        commissionPercent: 0,
        commissionPerOrder: 0,
        riderRatePerDelivery: 0,
        riderMode: AggregatorService.riderModeAggregator,
      ),
    ];

    final posUnpaid = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'takeaway',
      'status': 'preparing',
      'isPaid': false,
      'paymentStatus': 'unpaid',
    };
    final posPaid = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'takeaway',
      'status': 'paid',
      'isPaid': true,
      'paymentStatus': 'paid',
    };
    final dineInUnpaid = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'dine_in',
      'status': 'served',
      'isPaid': false,
    };
    final dineInPartiallyPaid = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'dine_in',
      'status': 'preparing',
      'isPaid': true,
      'totalAmount': 100.0,
      'paidAmount': 60.0,
    };
    final snoonuPrepaid = <String, dynamic>{
      'source': 'snoonu',
      'Order_type': 'delivery',
      'status': 'preparing',
      'isPaid': true,
      'paymentStatus': 'paid',
    };
    final snoonuCodUnpaid = <String, dynamic>{
      'source': 'snoonu',
      'Order_type': 'delivery',
      'status': 'preparing',
      'isPaid': false,
      'paymentStatus': 'unpaid',
    };
    final kioskUnpaid = <String, dynamic>{
      'source': 'kiosk',
      'Order_type': 'kiosk',
      'status': 'pending',
      'isPaid': false,
    };
    final customJahezUnpaid = <String, dynamic>{
      'source': 'jahez',
      'Order_type': 'delivery',
      'status': 'pending',
      'isPaid': false,
    };
    final cancelledUnpaid = <String, dynamic>{
      'source': 'pos',
      'Order_type': 'takeaway',
      'status': 'cancelled',
      'isPaid': false,
    };

    test('Unpaid works on All and excludes paid & cancelled orders', () {
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          posUnpaid,
          platform: DeliveryPlatform.all,
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          dineInPartiallyPaid,
          platform: DeliveryPlatform.all,
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          posPaid,
          platform: DeliveryPlatform.all,
          onlyUnpaid: true,
          configs: configs,
        ),
        isFalse,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          cancelledUnpaid,
          platform: DeliveryPlatform.all,
          onlyUnpaid: true,
          configs: configs,
        ),
        isFalse,
      );
    });

    test('Unpaid combines cleanly with POS, Dine-in, Takeaway, Kiosk, Snoonu, and Custom Aggregator', () {
      // POS + Unpaid
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          posUnpaid,
          platform: DeliveryPlatform.pos,
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          snoonuCodUnpaid,
          platform: DeliveryPlatform.pos,
          onlyUnpaid: true,
          configs: configs,
        ),
        isFalse,
      );

      // Dine-in + Unpaid
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          dineInUnpaid,
          platform: DeliveryPlatform.dineIn,
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          posUnpaid,
          platform: DeliveryPlatform.dineIn,
          onlyUnpaid: true,
          configs: configs,
        ),
        isFalse,
      );

      // Takeaway + Unpaid
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          posUnpaid,
          platform: DeliveryPlatform.takeaway,
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );

      // Kiosk + Unpaid
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          kioskUnpaid,
          platform: DeliveryPlatform.kiosk,
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );

      // Snoonu + Unpaid
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          snoonuCodUnpaid,
          platform: DeliveryPlatform.snoonu,
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          snoonuPrepaid,
          platform: DeliveryPlatform.snoonu,
          onlyUnpaid: true,
          configs: configs,
        ),
        isFalse,
      );

      // Custom Aggregator + Unpaid
      expect(
        DeliveryOrdersBoardLogic.matchesFilters(
          customJahezUnpaid,
          platform: DeliveryPlatform.all,
          aggregatorSourceKey: 'jahez',
          onlyUnpaid: true,
          configs: configs,
        ),
        isTrue,
      );
    });
  });
}
