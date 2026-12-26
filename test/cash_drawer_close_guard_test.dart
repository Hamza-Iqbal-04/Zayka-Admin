import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/pos/components/cash_drawer_close_guard.dart';
import 'package:mdd/services/print/printer_config_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  group('CashDrawerStatusResult.fromAgentJson', () {
    test('parses supported TCP closed status', () {
      final res = CashDrawerStatusResult.fromAgentJson({
        'status': 'ok',
        'supported': true,
        'transport': 'tcp_direct',
        'drawerOpen': false,
        'pin3High': false,
        'rawByte': 0x12,
        'message': 'Drawer is closed.',
      });

      expect(res.supported, isTrue);
      expect(res.isOpen, isFalse);
      expect(res.transport, 'tcp_direct');
      expect(res.rawByte, 0x12);
      expect(
        CashDrawerCloseGuard.describeStatus(res),
        'Closed (LAN sensor OK · byte 0x12)',
      );
    });

    test('parses supported TCP open status', () {
      final res = CashDrawerStatusResult.fromAgentJson({
        'status': 'ok',
        'supported': true,
        'transport': 'tcp_direct',
        'drawerOpen': true,
        'pin3High': true,
        'rawByte': 0x16,
      });

      expect(res.supported, isTrue);
      expect(res.isOpen, isTrue);
      expect(
        CashDrawerCloseGuard.describeStatus(res),
        'Open (LAN sensor OK · byte 0x16)',
      );
    });

    test('parses USB one-way spooler fallback cleanly', () {
      final res = CashDrawerStatusResult.fromAgentJson({
        'status': 'ok',
        'supported': false,
        'transport': 'winspool_usb',
        'reason': 'one_way_usb_spooler',
        'message':
            'USB Windows spooler is one-way and cannot read the drawer sensor.',
      });

      expect(res.supported, isFalse);
      expect(res.isOpen, isNull);
      expect(
        CashDrawerCloseGuard.describeStatus(res),
        contains('USB spooler (one-way)'),
      );
    });

    test('treats missing drawerOpen boolean as unsupported', () {
      final res = CashDrawerStatusResult.fromAgentJson({
        'status': 'ok',
        'supported': true,
        'transport': 'tcp_direct',
      });

      expect(res.supported, isFalse);
      expect(res.isOpen, isNull);
    });
  });

  group('PrinterConfigService drawer close settings', () {
    test('defaults requireDrawerCloseBeforePayment to OFF and auto mode', () async {
      final svc = PrinterConfigService();
      addTearDown(svc.dispose);
      await svc.initialize();
      expect(svc.requireDrawerCloseBeforePayment, isFalse);
      expect(svc.drawerCloseCheckMode, CashDrawerCloseCheckMode.auto);
      expect(svc.drawerSensorInvertPolarity, isFalse);
      expect(svc.drawerPrinterHostOverride, isNull);
      expect(svc.drawerNeedsClose, isFalse);
    });

    test('persists toggle, mode, polarity, and IP override', () async {
      final svc = PrinterConfigService();
      addTearDown(svc.dispose);
      await svc.initialize();
      await svc.setRequireDrawerCloseBeforePayment(true);
      await svc.setDrawerCloseCheckMode(CashDrawerCloseCheckMode.physical);
      await svc.setDrawerSensorInvertPolarity(true);
      await svc.setDrawerPrinterHostOverride(' 192.168.1.50 ');

      final reloaded = PrinterConfigService();
      addTearDown(reloaded.dispose);
      await reloaded.initialize();
      expect(reloaded.requireDrawerCloseBeforePayment, isTrue);
      expect(reloaded.drawerCloseCheckMode, CashDrawerCloseCheckMode.physical);
      expect(reloaded.drawerSensorInvertPolarity, isTrue);
      expect(reloaded.drawerPrinterHostOverride, '192.168.1.50');
    });

    test('tracks and clears drawerNeedsClose flag', () async {
      final svc = PrinterConfigService();
      addTearDown(svc.dispose);
      await svc.initialize();
      await svc.setRequireDrawerCloseBeforePayment(true);

      svc.markDrawerNeedsClose(reason: 'cash_payment');
      expect(svc.drawerNeedsClose, isTrue);
      expect(svc.lastDrawerOpenReason, 'cash_payment');

      svc.acknowledgeDrawerClosed();
      expect(svc.drawerNeedsClose, isFalse);
      expect(svc.lastDrawerOpenReason, isNull);
    });
  });

  group('CashDrawerCloseGuard widget behavior', () {
    Future<BuildContext> pumpHost(WidgetTester tester) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: [AppThemeColors.light(AppThemeColors.defaultPrimary)],
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return captured;
    }

    testWidgets('passes immediately when guard setting is OFF', (tester) async {
      final svc = PrinterConfigService();
      await svc.initialize();
      svc.markDrawerNeedsClose(reason: 'cash_payment');

      final ctx = await pumpHost(tester);
      final result = await CashDrawerCloseGuard.ensureClosedBeforePayment(
        ctx,
        configOverride: svc,
        statusChecker: () async =>
            throw StateError('Should not query when disabled'),
      );

      expect(result, isTrue);
      expect(find.text('Close Cash Drawer First'), findsNothing);
      svc.dispose();
    });

    testWidgets('software mode blocks until confirmed, cancel preserves flag',
        (tester) async {
      final svc = PrinterConfigService();
      await svc.initialize();
      await svc.setRequireDrawerCloseBeforePayment(true);
      await svc.setDrawerCloseCheckMode(CashDrawerCloseCheckMode.software);
      svc.markDrawerNeedsClose(reason: 'cash_payment');

      final ctx = await pumpHost(tester);

      // Cancel path
      final cancelFuture = CashDrawerCloseGuard.ensureClosedBeforePayment(
        ctx,
        configOverride: svc,
      );
      await tester.pumpAndSettle();
      expect(find.text('Close Cash Drawer First'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await cancelFuture, isFalse);
      expect(svc.drawerNeedsClose, isTrue);

      // Confirm path
      final confirmFuture = CashDrawerCloseGuard.ensureClosedBeforePayment(
        ctx,
        configOverride: svc,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Drawer Is Closed — Continue'));
      await tester.pumpAndSettle();
      expect(await confirmFuture, isTrue);
      expect(svc.drawerNeedsClose, isFalse);
      svc.dispose();
    });

    testWidgets('auto mode passes silently when physical sensor reports closed',
        (tester) async {
      final svc = PrinterConfigService();
      await svc.initialize();
      await svc.setRequireDrawerCloseBeforePayment(true);
      await svc.setDrawerCloseCheckMode(CashDrawerCloseCheckMode.auto);
      svc.markDrawerNeedsClose(reason: 'cash_payment');

      final ctx = await pumpHost(tester);
      final allowed = await CashDrawerCloseGuard.ensureClosedBeforePayment(
        ctx,
        configOverride: svc,
        statusChecker: () async => const CashDrawerStatusResult(
          supported: true,
          isOpen: false,
          transport: 'tcp_direct',
          rawByte: 0x12,
          message: 'Drawer is closed.',
        ),
      );

      expect(allowed, isTrue);
      expect(svc.drawerNeedsClose, isFalse);
      expect(find.text('Close Cash Drawer First'), findsNothing);
      svc.dispose();
    });

    testWidgets('auto mode falls back to software popup on USB spooler',
        (tester) async {
      final svc = PrinterConfigService();
      await svc.initialize();
      await svc.setRequireDrawerCloseBeforePayment(true);
      await svc.setDrawerCloseCheckMode(CashDrawerCloseCheckMode.auto);
      svc.markDrawerNeedsClose(reason: 'cash_payment');

      final ctx = await pumpHost(tester);
      final future = CashDrawerCloseGuard.ensureClosedBeforePayment(
        ctx,
        configOverride: svc,
        statusChecker: () async => const CashDrawerStatusResult(
          supported: false,
          isOpen: null,
          transport: 'winspool_usb',
          message: 'USB Windows spooler is one-way.',
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('USB Printer — Manual Confirm'), findsOneWidget);
      await tester.tap(find.text('Drawer Is Closed — Continue'));
      await tester.pumpAndSettle();
      expect(await future, isTrue);
      expect(svc.drawerNeedsClose, isFalse);
      svc.dispose();
    });

    testWidgets('physical live dialog auto-closes when sensor flips to closed',
        (tester) async {
      final svc = PrinterConfigService();
      await svc.initialize();
      await svc.setRequireDrawerCloseBeforePayment(true);
      await svc.setDrawerCloseCheckMode(CashDrawerCloseCheckMode.auto);

      int calls = 0;
      final ctx = await pumpHost(tester);
      final future = CashDrawerCloseGuard.ensureClosedBeforePayment(
        ctx,
        configOverride: svc,
        statusChecker: () async {
          calls++;
          return CashDrawerStatusResult(
            supported: true,
            isOpen: calls < 2,
            transport: 'tcp_direct',
            rawByte: calls < 2 ? 0x16 : 0x12,
            message: calls < 2 ? 'Drawer is open.' : 'Drawer is closed.',
          );
        },
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('LAN Sensor Active'), findsOneWidget);
      expect(find.text('Manager Override (PIN)'), findsOneWidget);
      expect(find.text('Drawer Is Closed — Continue'), findsNothing);

      // Advance past poll interval (500ms) + auto-close hold (350ms)
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(await future, isTrue);
      expect(calls, greaterThanOrEqualTo(2));
      svc.dispose();
    });
  });
}
