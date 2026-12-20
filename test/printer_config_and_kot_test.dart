import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/PrintingService.dart';
import 'package:mdd/services/print/printer_config_service.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PrinterConfigService KOT/POS separation', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await PrinterConfigService.instance.initialize();
      await PrinterConfigService.instance.setPrinter(PrinterSlot.receipt, null);
      await PrinterConfigService.instance.setPrinter(PrinterSlot.kitchen, null);
      await PrinterConfigService.instance.setAlsoPrintKotAtPos(false);
      await PrinterConfigService.instance.setAutoPrintReceiptOnPayment(true);
    });

    test('defaults have alsoPrintKotAtPos OFF and autoPrintReceiptOnPayment ON',
        () {
      final config = PrinterConfigService.instance;
      expect(config.alsoPrintKotAtPos, isFalse);
      expect(config.autoPrintReceiptOnPayment, isTrue);
    });

    test('kitchen slot does not implicitly fall back to receipt printer',
        () async {
      final config = PrinterConfigService.instance;
      await config.setPrinter(
        PrinterSlot.receipt,
        const Printer(url: 'url://pos-80', name: 'POS-Thermal-80'),
      );

      expect(config.isConfigured(PrinterSlot.receipt), isTrue);
      expect(config.isConfigured(PrinterSlot.kitchen), isFalse);
      expect(config.getPrinterName(PrinterSlot.kitchen), isNull);
      expect(config.getPrinterUrl(PrinterSlot.kitchen), isNull);
      expect(config.resolveKotTargetSlots(), isEmpty);
    });

    test('resolveKotTargetSlots respects alsoPrintKotAtPos and deduplicates',
        () async {
      final config = PrinterConfigService.instance;
      await config.setPrinter(
        PrinterSlot.receipt,
        const Printer(url: 'url://pos-80', name: 'POS-Counter-80'),
      );
      await config.setPrinter(
        PrinterSlot.kitchen,
        const Printer(url: 'url://kitchen-80', name: 'Kitchen-KOT-80'),
      );

      // Default OFF -> Kitchen only
      expect(
        config.resolveKotTargetSlots(),
        equals([PrinterSlot.kitchen]),
      );

      // Toggle ON with distinct printers -> Kitchen + Receipt
      await config.setAlsoPrintKotAtPos(true);
      expect(
        config.resolveKotTargetSlots(),
        equals([PrinterSlot.kitchen, PrinterSlot.receipt]),
      );

      // Same physical printer assigned to both slots -> deduplicated to Kitchen
      await config.setPrinter(
        PrinterSlot.kitchen,
        const Printer(url: 'url://pos-80', name: 'POS-Counter-80'),
      );
      expect(
        config.resolveKotTargetSlots(),
        equals([PrinterSlot.kitchen]),
      );

      // QSR single-printer mode: only POS printer configured + toggle ON
      await config.setPrinter(PrinterSlot.kitchen, null);
      expect(
        config.resolveKotTargetSlots(),
        equals([PrinterSlot.receipt]),
      );
    });
  });

  group('KOT ticket types & CashDrawerKickResult', () {
    test('defines all expected KotTicketType stamps', () {
      expect(
        KotTicketType.values,
        containsAll(const [
          KotTicketType.initial,
          KotTicketType.addOn,
          KotTicketType.cancel,
          KotTicketType.modify,
          KotTicketType.reprint,
        ]),
      );
    });

    test('CashDrawerKickResult preserves status and diagnostic message', () {
      const ok = CashDrawerKickResult(success: true, message: 'Drawer opened');
      const err = CashDrawerKickResult(
        success: false,
        message: 'Agent unreachable',
      );
      expect(ok.success, isTrue);
      expect(ok.message, 'Drawer opened');
      expect(err.success, isFalse);
      expect(err.message, 'Agent unreachable');
    });
  });
}
