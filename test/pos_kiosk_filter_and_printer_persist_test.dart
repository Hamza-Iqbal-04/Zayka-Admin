import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/DeliveryOrdersPanel.dart';
import 'package:mdd/services/print/printer_config_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('POS order screen second filter chip is Kiosk', () {
    expect(DeliveryPlatform.values.first, DeliveryPlatform.all);
    expect(DeliveryPlatform.values[1], DeliveryPlatform.kiosk);
  });

  test('PrinterConfigService persists printer selection across re-initialization', () async {
    final svc = PrinterConfigService();
    await svc.initialize();
    await svc.setCustomPrinterName(PrinterSlot.receipt, 'POS-80 Thermal');
    await svc.setCustomPrinterName(PrinterSlot.kitchen, 'KDS Kitchen 80');
    await svc.setPaperSize(ThermalPaperSize.roll58);
    await svc.setAutoKickDrawerOnPayment(true);
    svc.dispose();

    // Simulate page reload / new service instance reading persisted SharedPreferences
    final reloaded = PrinterConfigService();
    await reloaded.initialize();
    expect(reloaded.getPrinterName(PrinterSlot.receipt), 'POS-80 Thermal');
    expect(reloaded.getPrinterName(PrinterSlot.kitchen), 'KDS Kitchen 80');
    expect(reloaded.paperSize, ThermalPaperSize.roll58);
    expect(reloaded.resolveAgentPrinterName(PrinterSlot.receipt), 'POS-80 Thermal');
    reloaded.dispose();
  });
}
