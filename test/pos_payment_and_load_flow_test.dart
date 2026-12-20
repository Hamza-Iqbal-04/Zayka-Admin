import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/industry_model.dart';
import 'package:mdd/Screens/pos/PosCartPanel.dart';
import 'package:mdd/constants.dart';
import 'package:mdd/main.dart';
import 'package:mdd/services/core/industry_context_service.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_models.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:mdd/utils/industry_strings.dart';
import 'package:provider/provider.dart';

class _TestIndustryContextService extends ChangeNotifier
    implements IndustryContextService {
  @override
  IndustryType get currentIndustry => IndustryType.food;

  @override
  IndustryType get industry => IndustryType.food;

  @override
  IndustryStrings get strings => const IndustryStrings(IndustryType.food);

  @override
  bool get isLoaded => true;

  @override
  bool get isSaving => false;

  @override
  bool get isFood => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _buildCartTestHarness({
  required PosService pos,
  required VoidCallback onPaymentTap,
  VoidCallback? onOrderSubmit,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<PosService>.value(value: pos),
      ChangeNotifierProvider<UserScopeService>(
        create: (_) => UserScopeService(),
      ),
      ChangeNotifierProvider<IndustryContextService>(
        create: (_) => _TestIndustryContextService(),
      ),
    ],
    child: MaterialApp(
      theme: ThemeData.light().copyWith(
        extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
      ),
      home: Scaffold(
        body: SizedBox(
          width: 420,
          height: 760,
          child: PosCartPanel(
            onOrderSubmit: onOrderSubmit ?? () {},
            onPaymentTap: onPaymentTap,
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('PosService.loadExistingOrder & delivery fee consistency', () {
    test(
      'extracts delivery address from map address/fullAddress without street and avoids double-counting deliveryFee',
      () async {
        final pos = PosService();
        addTearDown(pos.dispose);

        await pos.loadExistingOrder(
          PosOptimisticDocumentSnapshot('delivery_ord_1', {
            'Order_type': 'delivery',
            'orderType': 'delivery',
            'branchIds': ['b1'],
            'status': 'pending',
            'isPaid': false,
            'paymentStatus': 'unpaid',
            'customerName': 'Ali',
            'customerPhone': '55112233',
            'deliveryAddress': {
              'address': 'Building 14, Zone 44, Doha',
              'fullAddress': 'Building 14, Zone 44, Doha, Apt 3B',
              'buildingSuite': 'Apt 3B',
            },
            'deliveryFee': 5.0,
            'subtotal': 50.0,
            'totalAmount': 55.0,
            'items': [
              {'name': 'Chicken Chao Fan', 'price': 25.0, 'quantity': 2},
            ],
          }),
        );

        expect(pos.orderType, PosOrderType.delivery);
        expect(pos.isAppendMode, isTrue);
        expect(pos.existingOrderId, 'delivery_ord_1');
        expect(pos.deliveryAddress, 'Building 14, Zone 44, Doha');
        expect(pos.deliveryBuildingSuite, 'Apt 3B');
        expect(pos.deliveryFee, 5.0);
        expect(pos.effectiveCartDeliveryFee, 0.0);
        expect(pos.total, 0.0);
        expect(pos.ongoingTotal, 55.0);
        expect(pos.grandTotal, 55.0);

        // Adding a new 15 QAR item should not re-add the existing 5 QAR delivery fee.
        pos.addItem(
          PosCartItem(productId: 'halo', name: 'Halo-Halo', price: 15.0),
        );
        expect(pos.effectiveCartDeliveryFee, 0.0);
        expect(pos.total, 15.0);
        expect(pos.grandTotal, 70.0);

        // Increasing delivery fee from 5 -> 8 only charges the 3 QAR delta.
        pos.setDeliveryDetails(fee: 8.0);
        expect(pos.effectiveCartDeliveryFee, 3.0);
        expect(pos.total, 18.0);
        expect(pos.grandTotal, 73.0);
      },
    );

    test(
      'resets stale customer/delivery/table state across sequential loadExistingOrder calls',
      () async {
        final pos = PosService();
        addTearDown(pos.dispose);

        await pos.loadExistingOrder(
          PosOptimisticDocumentSnapshot('delivery_1', {
            'Order_type': 'delivery',
            'branchIds': ['b1'],
            'status': 'pending',
            'isPaid': false,
            'customerName': 'Dana',
            'customerPhone': '55001122',
            'customerEmail': 'dana@example.com',
            'deliveryAddress': 'Street 9',
            'deliveryBuildingSuite': 'Villa 2',
            'deliveryFee': 7.0,
            'deliveryLocation': const GeoPoint(25.28, 51.53),
            'totalAmount': 47.0,
            'items': [
              {'name': 'Siopao', 'price': 40.0, 'quantity': 1},
            ],
          }),
        );

        await pos.loadExistingOrder(
          PosOptimisticDocumentSnapshot('takeaway_2', {
            'Order_type': 'takeaway',
            'branchIds': ['b1'],
            'status': 'pending',
            'isPaid': false,
            'totalAmount': 22.0,
            'items': [
              {'name': 'Spring Rolls', 'price': 22.0, 'quantity': 1},
            ],
          }),
        );

        expect(pos.orderType, PosOrderType.takeaway);
        expect(pos.existingOrderId, 'takeaway_2');
        expect(pos.customerName, 'Walk-in Customer');
        expect(pos.customerPhone, isNull);
        expect(pos.customerEmail, isNull);
        expect(pos.deliveryAddress, isNull);
        expect(pos.deliveryBuildingSuite, isNull);
        expect(pos.deliveryFee, 0.0);
        expect(pos.deliveryLatitude, isNull);
        expect(pos.deliveryLongitude, isNull);
        expect(pos.grandTotal, 22.0);
      },
    );
  });

  group('PosCartPanel Payment button for placed/loaded unpaid orders', () {
    testWidgets(
      'enables Payment button when loaded unpaid Dine-In order has empty active cart',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(440, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final pos = PosService();
        addTearDown(pos.dispose);

        // Simulate placing a dine-in order, clearing cart, and reloading table
        pos.restoreCartState(
          items: const [],
          orderType: PosOrderType.dineIn,
          selectedTableId: 't_5',
          selectedTableName: 'Table 5',
          orderDiscount: 0,
          orderNotes: '',
          existingOrderId: 'dine_unpaid_1',
          ongoingOrders: [
            PosOptimisticDocumentSnapshot('dine_unpaid_1', {
              'Order_type': 'dine_in',
              'tableId': 't_5',
              'tableName': 'Table 5',
              'status': 'pending',
              'isPaid': false,
              'paymentStatus': 'unpaid',
              'totalAmount': 38.0,
              'items': [
                {'name': 'Beef Wanton', 'price': 38.0, 'quantity': 1},
              ],
            }),
          ],
        );

        var payTapped = 0;
        await tester.pumpWidget(
          _buildCartTestHarness(
            pos: pos,
            onPaymentTap: () => payTapped++,
          ),
        );
        await tester.pumpAndSettle();

        final payButtonFinder = find.widgetWithText(
          ElevatedButton,
          '${AppConstants.currencySymbol.trim()} 38',
        );
        expect(payButtonFinder, findsOneWidget);
        final payButton = tester.widget<ElevatedButton>(payButtonFinder);
        expect(payButton.onPressed, isNotNull);

        await tester.tap(payButtonFinder);
        await tester.pump();
        expect(payTapped, 1);

        // Add button remains disabled because there are no new cart items to add.
        final addButton = tester.widget<ElevatedButton>(
          find.widgetWithText(ElevatedButton, 'Add'),
        );
        expect(addButton.onPressed, isNull);
      },
    );

    testWidgets(
      'enables Payment button for loaded unpaid Delivery order even with map address without street or missing legacy phone',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(440, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final pos = PosService();
        addTearDown(pos.dispose);

        await pos.loadExistingOrder(
          PosOptimisticDocumentSnapshot('delivery_legacy_1', {
            'Order_type': 'delivery',
            'branchIds': ['b1'],
            'status': 'preparing',
            'isPaid': false,
            'paymentStatus': 'unpaid',
            'deliveryAddress': {'address': 'West Bay Tower 2'},
            'deliveryFee': 5.0,
            'totalAmount': 45.0,
            'items': [
              {'name': 'Combo A', 'price': 40.0, 'quantity': 1},
            ],
          }),
        );

        var payTapped = 0;
        await tester.pumpWidget(
          _buildCartTestHarness(
            pos: pos,
            onPaymentTap: () => payTapped++,
          ),
        );
        await tester.pumpAndSettle();

        // Must show 45 (not 50 double-counting deliveryFee) and stay enabled
        final payFinder = find.widgetWithText(
          ElevatedButton,
          '${AppConstants.currencySymbol.trim()} 45',
        );
        expect(payFinder, findsOneWidget);
        final payButton = tester.widget<ElevatedButton>(payFinder);
        expect(payButton.onPressed, isNotNull);

        await tester.tap(payFinder);
        await tester.pump();
        expect(payTapped, 1);
      },
    );

    testWidgets(
      'keeps Payment button disabled when loaded order is already paid',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(440, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final pos = PosService();
        addTearDown(pos.dispose);

        pos.restoreCartState(
          items: const [],
          orderType: PosOrderType.takeaway,
          orderDiscount: 0,
          orderNotes: '',
          existingOrderId: 'takeaway_paid_1',
          ongoingOrders: [
            PosOptimisticDocumentSnapshot('takeaway_paid_1', {
              'Order_type': 'takeaway',
              'status': 'preparing',
              'isPaid': true,
              'paymentStatus': 'paid',
              'totalAmount': 30.0,
              'paidAmount': 30.0,
              'items': [
                {'name': 'Rice Bowl', 'price': 30.0, 'quantity': 1},
              ],
            }),
          ],
        );

        await tester.pumpWidget(
          _buildCartTestHarness(
            pos: pos,
            onPaymentTap: () {},
          ),
        );
        await tester.pumpAndSettle();

        final payFinder = find.widgetWithText(ElevatedButton, 'Payment');
        expect(payFinder, findsOneWidget);
        expect(tester.widget<ElevatedButton>(payFinder).onPressed, isNull);
      },
    );
  });

  group('PosFirestoreMutationService totals preserve deliveryFee & exclusive tax', () {
    test('includes deliveryFee and exclusive taxAmount in totalAmount', () {
      final totals = PosFirestoreMutationService.computeTotalsFromItemsForTesting(
        [
          {
            'name': 'Meal 1',
            'price': 20.0,
            'quantity': 1,
            'total': 20.0,
            'taxPercent': 10.0,
            'taxAmount': 2.0,
            'isTaxInclusive': false,
          },
          {
            'name': 'Drink (incl tax)',
            'price': 10.0,
            'quantity': 1,
            'total': 10.0,
            'taxPercent': 5.0,
            'taxAmount': 0.48,
            'isTaxInclusive': true,
          },
        ],
        deliveryFee: 5.0,
      );

      expect(totals['subtotal'], 30.0);
      expect(totals['exclusiveTaxAmount'], 2.0);
      expect(totals['inclusiveTaxAmount'], 0.48);
      expect(totals['taxAmount'], 2.48);
      expect(totals['totalAmount'], 37.0); // 30 + 5 + 2
      expect(totals['itemCount'], 2);
    });
  });

  group('No un-tokenized Orders/audit writes remain in hardened POS screens', () {
    test('DeliveryOrdersPanel, KitchenDisplayScreen, and TableOrdersDialog use tracked POS mutations/audit events', () {
      final deliverySource =
          File('lib/Screens/pos/DeliveryOrdersPanel.dart').readAsStringSync();
      final kdsSource =
          File('lib/Screens/pos/KitchenDisplayScreen.dart').readAsStringSync();
      final tableOrdersSource =
          File('lib/Screens/pos/TableOrdersDialog.dart').readAsStringSync();

      expect(deliverySource.contains('doc.reference.update(finalUpdates)'), isFalse);
      expect(deliverySource.contains('transaction.update(freshDoc.reference, updates)'), isFalse);
      expect(kdsSource.contains("'kdsFiredEarly': true,\n          'status': targetStatus"), isFalse);
      expect(tableOrdersSource.contains("collection('order_audit_logs')"), isFalse);
    });
  });
}
