import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/PrintingService.dart';
import 'package:mdd/services/print/printer_config_service.dart';
import 'package:pdf/pdf.dart';

int _countPdfPages(List<int> pdfBytes) {
  final latin = String.fromCharCodes(pdfBytes);
  return RegExp(r'/Type\s*/Page(?!s)\b').allMatches(latin).length;
}

List<double> _pageHeightsMm(List<int> pdfBytes) {
  final latin = String.fromCharCodes(pdfBytes);
  return RegExp(
    r'/MediaBox\s*\[\s*[\d.-]+\s+[\d.-]+\s+([\d.]+)\s+([\d.]+)\s*\]',
  )
      .allMatches(latin)
      .map((m) => double.parse(m.group(2)!) * 25.4 / 72.0)
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PrintingService KOT selection for kiosk pre-payment vs paid add-on', () {
    test('pre-payment merged kiosk order prints ALL items as initial KOT', () {
      final order = <String, dynamic>{
        'source': 'kiosk',
        'orderSource': 'kiosk',
        'status': 'preparing',
        'kioskMergedPrePayment': true,
        'hasActiveAddOns': false,
        'addOnRound': 1,
        'items': [
          {'name': 'Burger', 'quantity': 1, 'price': 20.0},
          {'name': 'Fries', 'quantity': 1, 'price': 10.0},
          {'name': 'Coke', 'quantity': 1, 'price': 5.0},
        ],
      };

      final selection = PrintingService.selectKotItemsForTesting(order: order);
      expect(selection.effectiveType, KotTicketType.initial);
      expect(
        selection.items.map((e) => e['name']).toList(),
        ['Burger', 'Fries', 'Coke'],
      );
    });

    test('legacy unprinted kiosk order with addOnRound=2 still prints ALL items', () {
      final order = <String, dynamic>{
        'source': 'kiosk',
        'status': 'preparing',
        'kotPrinted': false,
        'hasActiveAddOns': true,
        'previousItemCount': 2,
        'addOnRound': 2,
        'items': [
          {'name': 'Burger', 'quantity': 1, 'price': 20.0},
          {'name': 'Fries', 'quantity': 1, 'price': 10.0},
          {'name': 'Coke', 'quantity': 1, 'price': 5.0, 'isAddOnItem': true, 'addOnRound': 2},
        ],
      };

      final selection = PrintingService.selectKotItemsForTesting(
        order: order,
        round1PrintedRecently: false,
      );
      expect(selection.effectiveType, KotTicketType.initial);
      expect(
        selection.items.map((e) => e['name']).toList(),
        ['Burger', 'Fries', 'Coke'],
      );
    });

    test('already-paid kiosk order with later Round-2 add-on prints ONLY new item', () {
      final order = <String, dynamic>{
        'source': 'kiosk',
        'status': 'preparing',
        'kotPrinted': true,
        'hasActiveAddOns': true,
        'previousItemCount': 2,
        'addOnRound': 2,
        'items': [
          {'name': 'Burger', 'quantity': 1, 'price': 20.0},
          {'name': 'Fries', 'quantity': 1, 'price': 10.0},
          {'name': 'Coke', 'quantity': 1, 'price': 5.0, 'isAddOnItem': true, 'addOnRound': 2},
        ],
      };

      final selection = PrintingService.selectKotItemsForTesting(
        order: order,
        targetRound: 2,
        round1PrintedRecently: true,
      );
      expect(selection.effectiveType, KotTicketType.addOn);
      expect(
        selection.items.map((e) => e['name']).toList(),
        ['Coke'],
      );
    });
  });

  group('PrintingService receipt automatic 280mm pagination', () {
    Map<String, dynamic> buildOrder(int itemCount) {
      final items = List.generate(
        itemCount,
        (i) => {
          'name': 'Chowking Dish Item #${i + 1} With Extra Notes',
          'quantity': 1,
          'price': 12.0,
          'total': 12.0,
          'notes': 'Less spicy',
        },
      );
      final total = itemCount * 12.0;
      return {
        'orderNumber': '1042',
        'Order_type': 'takeaway',
        'branchId': 'b1',
        'branchName': 'Chowking Al Meera',
        'status': 'preparing',
        'paymentStatus': 'paid',
        'paymentMethod': 'cash',
        'subtotal': total,
        'totalAmount': total,
        'amountPaid': total,
        'items': items,
      };
    }

    test('short 3-item receipt stays on 1 single continuous page (< 280mm)', () async {
      final bytes = await PrintingService.buildOrderReceiptPdfBytes(
        order: buildOrder(3),
        orderId: 'ord_short',
        paperSize: ThermalPaperSize.roll80,
      );

      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      expect(_countPdfPages(bytes), 1);
      final heights = _pageHeightsMm(bytes);
      expect(heights, isNotEmpty);
      expect(heights.first, lessThan(280.0));
    });

    test('long 25-item receipt auto-paginates cleanly (<= 285mm per page) on 80mm & 58mm', () async {
      for (final size in [ThermalPaperSize.roll80, ThermalPaperSize.roll58]) {
        final bytes = await PrintingService.buildOrderReceiptPdfBytes(
          order: buildOrder(25),
          orderId: 'ord_long_${size.name}',
          paperSize: size,
        );

        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
        final pages = _countPdfPages(bytes);
        final heights = _pageHeightsMm(bytes);
        expect(pages, greaterThanOrEqualTo(2),
            reason: 'Expected 25-item ${size.name} receipt to split into >= 2 pages');
        for (final h in heights) {
          expect(h, lessThanOrEqualTo(285.0),
              reason: 'Page height ${h.toStringAsFixed(1)}mm risks driver clipping at 297mm');
        }
      }
    });

    test('long 25-item receipt stays on 1 continuous page when allowMultiPage is false', () async {
      final bytes = await PrintingService.buildOrderReceiptPdfBytes(
        order: buildOrder(25),
        orderId: 'ord_long_single_page',
        paperSize: ThermalPaperSize.roll80,
        allowMultiPage: false,
      );

      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      expect(_countPdfPages(bytes), 1,
          reason: 'Legacy QoreHardware agents must receive strictly 1 page to avoid spooler loops');
      final heights = _pageHeightsMm(bytes);
      expect(heights, isNotEmpty);
      expect(heights.first, greaterThan(280.0));
    });

    test('defaultReceiptDebounceWindow is at least 15 seconds', () {
      expect(
        PrintingService.defaultReceiptDebounceWindow,
        greaterThanOrEqualTo(const Duration(seconds: 15)),
      );
    });

    test('buildOrderReceiptPdfBytes with explicit finite format respects format', () async {
      final bytes = await PrintingService.buildOrderReceiptPdfBytes(
        order: buildOrder(5),
        orderId: 'ord_a4',
        format: PdfPageFormat.a4,
      );
      expect(String.fromCharCodes(bytes.take(4)), '%PDF');
      expect(_countPdfPages(bytes), greaterThanOrEqualTo(1));
    });
  });
}
