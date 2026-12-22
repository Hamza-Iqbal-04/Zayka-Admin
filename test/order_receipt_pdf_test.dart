import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/PrintingService.dart';
import 'package:mdd/services/print/printer_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PrintingService order receipt PDF layout', () {
    final branchData = <String, dynamic>{
      'name': 'Chowking Al Meera',
      'name_ar': 'تشاوكينج الميرة',
      'phone': '+974 4411 2233',
      'address': 'Al Meera Center, Doha, Qatar',
      'currency': 'QAR',
    };

    final dineInOrder = <String, dynamic>{
      'orderNumber': '1042',
      'dailyOrderNumber': '42',
      'Order_type': 'dine_in',
      'tableNumber': 'T4',
      'guestCount': 3,
      'branchName': 'Chowking Al Meera',
      'createdAt': DateTime(2026, 12, 22, 19, 30),
      'cashierName': 'Rahmath',
      'registerSessionId': 'b1_2026-12-22_ABC123',
      'customerName': 'Walk-in Customer',
      'specialInstructions': 'Less spicy please',
      'items': [
        {
          'name': 'Yang Chow Fried Rice',
          'name_ar': 'أرز مقلي يانغ تشو',
          'quantity': 2,
          'price': 28.0,
          'addons': ['Extra Egg', 'Chili Oil'],
          'notes': 'No spring onion',
        },
        {
          'name': 'Halo-Halo Special',
          'name_ar': 'هالو هالو خاص',
          'quantity': 1,
          'price': 18.0,
          'originalPrice': 22.0,
        },
        {
          'name': 'Spring Roll (Cancelled)',
          'quantity': 1,
          'price': 12.0,
          'isVoided': true,
        },
      ],
      'subtotal': 74.0,
      'discountAmount': 4.0,
      'couponCode': 'CHOW4',
      'taxAmount': 0.0,
      'serviceCharge': 0.0,
      'totalAmount': 70.0,
      'amountPaid': 100.0,
      'changeDue': 30.0,
      'paymentMethod': 'Cash',
      'paymentStatus': 'paid',
    };

    final splitOrder = <String, dynamic>{
      'orderNumber': '1043',
      'Order_type': 'dine_in',
      'tableNumber': 'T7',
      'branchName': 'Chowking Al Meera',
      'createdAt': DateTime(2026, 12, 22, 20, 0),
      'cashierName': 'Rahmath',
      'paymentMode': 'split_bill',
      'paymentStatus': 'paid',
      'items': [
        {'name': 'Crispy Chicken Lauriat', 'quantity': 2, 'price': 36.0},
        {'name': 'Beef Noodles', 'quantity': 1, 'price': 28.0},
      ],
      'subtotal': 100.0,
      'totalAmount': 100.0,
      'amountPaid': 100.0,
      'payments': [
        {'label': 'Guest 1', 'method': 'Cash', 'amount': 50.0, 'appliedAmount': 50.0},
        {'label': 'Guest 2', 'method': 'Card', 'amount': 50.0, 'appliedAmount': 50.0},
      ],
    };

    final aggregatorOrder = <String, dynamic>{
      'orderNumber': '1044',
      'Order_type': 'delivery',
      'source': 'snoonu',
      'aggregatorName': 'Snoonu',
      'aggregatorExternalOrderId': 'SN-99812',
      'branchName': 'Chowking Al Meera',
      'createdAt': DateTime(2026, 12, 22, 20, 15),
      'customerName': 'Tariq Al-Kuwari',
      'customerPhone': '+974 5500 1122',
      'deliveryAddress': {'text': 'Villa 14, Street 820, Zone 43, Doha'},
      'items': [
        {'name': 'Chicken Chao Fan', 'quantity': 1, 'price': 24.0},
      ],
      'subtotal': 24.0,
      'deliveryFee': 8.0,
      'totalAmount': 32.0,
      'amountPaid': 32.0,
      'paymentMethod': 'Online',
      'paymentStatus': 'paid',
    };

    test('Renders clean 80mm & 58mm PDFs for dine-in, duplicate, split, and aggregator orders', () async {
      final dineIn80 = await PrintingService.buildOrderReceiptPdfBytes(
        order: dineInOrder,
        orderId: 'ord_1042',
        branchData: branchData,
        paperSize: ThermalPaperSize.roll80,
      );
      final dineIn58Dup = await PrintingService.buildOrderReceiptPdfBytes(
        order: dineInOrder,
        orderId: 'ord_1042',
        branchData: branchData,
        isDuplicate: true,
        paperSize: ThermalPaperSize.roll58,
      );
      final split80 = await PrintingService.buildOrderReceiptPdfBytes(
        order: splitOrder,
        orderId: 'ord_1043',
        branchData: branchData,
        paperSize: ThermalPaperSize.roll80,
      );
      final agg80 = await PrintingService.buildOrderReceiptPdfBytes(
        order: aggregatorOrder,
        orderId: 'ord_1044',
        branchData: branchData,
        paperSize: ThermalPaperSize.roll80,
      );

      final kioskOrder = <String, dynamic>{
        'orderNumber': '1045',
        'Order_type': 'takeaway',
        'source': 'kiosk',
        'orderSource': 'kiosk',
        'branchName': 'Chowking Al Meera',
        'createdAt': DateTime(2026, 12, 22, 20, 30),
        'customerName': 'Kiosk Customer',
        'customerPhone': '+974 5512 3456',
        'items': [
          {'name': 'Beef Chaofan', 'quantity': 1, 'price': 26.0},
        ],
        'subtotal': 26.0,
        'totalAmount': 26.0,
        'amountPaid': 26.0,
        'paymentMethod': 'Card',
        'paymentStatus': 'paid',
      };
      final kiosk80 = await PrintingService.buildOrderReceiptPdfBytes(
        order: kioskOrder,
        orderId: 'ord_1045',
        branchData: branchData,
        paperSize: ThermalPaperSize.roll80,
      );

      for (final bytes in [dineIn80, dineIn58Dup, split80, agg80, kiosk80]) {
        expect(bytes.length, greaterThan(1000));
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      }
    });
  });
}
