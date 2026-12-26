import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Models/pos/cash_denomination_breakdown.dart';
import 'package:mdd/services/pos/pos_register_service.dart';
import 'package:mdd/services/pos/z_report_service.dart';
import 'package:pdf/pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ZReportService PDF generation', () {
    final openDenoms = CashDenominationBreakdown.fromCounts({
      '100': 2,
      '50': 14,
      '10': 7,
      '5': 3,
      '1': 15,
    }); // 1,000.00 QAR

    final closeDenoms = CashDenominationBreakdown.fromCounts({
      '500': 2,
      '100': 4,
      '50': 1,
      '0.50': 1,
    }); // 1,450.50 QAR

    final session = PosRegisterSession(
      id: 'b1_2026-12-22_12345',
      branchIds: const ['b1'],
      openedBy: 'rahmath@chowking.qa',
      openingBalance: 1000.0,
      openedAt: DateTime(2026, 12, 22, 8, 0),
      closedAt: DateTime(2026, 12, 22, 22, 0),
      zReportNumber: 'Z-20261222-01',
      openingPackNo: 'Cash fund',
      closingPackNo: 'Pack #104',
      openingDenominations: openDenoms,
      closingDenominations: closeDenoms,
      modApprovedBy: 'Manager Ali',
    );

    final metrics = RegisterSessionMetrics(
      totalOrders: 42,
      totalCancelled: 2,
      totalRefundedOrders: 1,
      totalCashSales: 700.0,
      totalCardSales: 1200.0,
      totalOnlineSales: 300.0,
      totalWalletSales: 50.0,
      totalRefunds: 50.0,
      totalCashRefunds: 20.0,
      totalNonCashRefunds: 30.0,
      grossSales: 2350.0,
      totalDiscounts: 100.0,
      totalTax: 0.0,
      totalServiceCharge: 0.0,
      totalDeliveryFees: 40.0,
      totalTips: 25.0,
      aggregatorSales: const {'talabat': 450.0, 'snoonu': 320.0},
      channelBreakdown: const {'dine_in': 1200.0, 'takeaway': 600.0, 'delivery': 450.0},
      totalCashDrops: 200.0,
      totalPaidOuts: 30.0,
      totalPaidIns: 0.0,
      totalSales: 2250.0,
      cashMovements: [
        PosCashMovement(
          id: 'mv1',
          registerSessionId: session.id,
          branchId: 'b1',
          type: 'cash_drop',
          amount: 200.0,
          reason: 'Pack #103 safe drop',
          category: 'bank_drop',
          performedBy: 'rahmath@chowking.qa',
          timestamp: DateTime(2026, 12, 22, 16, 0),
        ),
      ],
    );

    test('Generates combined Z-Report + Cashier Breakdown PDF bytes (80mm & 58mm)', () async {
      final bytes80 = await ZReportService.buildZReportPdfBytes(
        session: session,
        metrics: metrics,
        closingBalance: 1450.50,
        expectedCashBalance: 1450.0,
        variance: 0.50,
        closedBy: 'rahmath@chowking.qa',
        zReportNumber: 'Z-20261222-01',
        openingPackNo: 'Cash fund',
        closingPackNo: 'Pack #104',
        openingDenominations: openDenoms,
        closingDenominations: closeDenoms,
        managerPinApprovedBy: 'Manager Ali',
        format: PdfPageFormat(72.0 * PdfPageFormat.mm, double.infinity),
      );

      final bytes58 = await ZReportService.buildZReportPdfBytes(
        session: session,
        metrics: metrics,
        closingBalance: 1450.50,
        expectedCashBalance: 1450.0,
        variance: 0.50,
        closedBy: 'rahmath@chowking.qa',
        isXReport: true,
        format: PdfPageFormat(48.0 * PdfPageFormat.mm, double.infinity),
      );

      final bytesDefault = await ZReportService.buildZReportPdfBytes(
        session: session,
        metrics: metrics,
        closingBalance: 1450.50,
        expectedCashBalance: 1450.0,
        variance: 0.50,
        closedBy: 'rahmath@chowking.qa',
        zReportNumber: 'Z-20261222-01',
      );

      expect(bytes80.length, greaterThan(1000));
      expect(String.fromCharCodes(bytes80.take(4)), '%PDF');
      expect(bytes58.length, greaterThan(1000));
      expect(String.fromCharCodes(bytes58.take(4)), '%PDF');
      expect(bytesDefault.length, greaterThan(1000));
      expect(String.fromCharCodes(bytesDefault.take(4)), '%PDF');

      // Ensure thermal Z-Reports stay on ONE continuous sheet so signatures
      // never get split onto a separate page.
      int countPages(List<int> pdfBytes) =>
          RegExp(r'/Type\s*/Page(?!s)\b')
              .allMatches(String.fromCharCodes(pdfBytes))
              .length;
      expect(countPages(bytes80), 1,
          reason: '80mm Z-Report must stay on 1 continuous sheet');
      expect(countPages(bytes58), 1,
          reason: '58mm Z-Report must stay on 1 continuous sheet');
      expect(countPages(bytesDefault), 1,
          reason: 'Default Z-Report must stay on 1 continuous sheet');

      // Ensure full Z-Report + combined Open/Close denomination table + signatures
      // stays comfortably below the 297mm (841.9pt) thermal/Windows driver page cut limit.
      final latin = String.fromCharCodes(bytes80);
      final mediaBoxMatch = RegExp(
        r'/MediaBox\s*\[\s*[\d.]+\s+[\d.]+\s+([\d.]+)\s+([\d.]+)\s*\]',
      ).firstMatch(latin);
      expect(mediaBoxMatch, isNotNull);
      final heightPt = double.parse(mediaBoxMatch!.group(2)!);
      final heightMm = heightPt * 25.4 / 72.0;
      expect(heightMm, lessThan(292.0),
          reason: 'Z-Report height was ${heightMm.toStringAsFixed(1)}mm (risk of cutoff at 297mm)');
      // Print exact measured height in test log for tuning near 297mm driver cap.
      // ignore: avoid_print
      print('Measured 80mm Z-Report height: ${heightMm.toStringAsFixed(1)}mm');
    });

    test('Generates Opening Z-Receipt PDF bytes (80mm & 58mm, with and without denominations)', () async {
      final opening80 = await ZReportService.buildZReportPdfBytes(
        session: session,
        metrics: null,
        closingBalance: session.openingBalance,
        expectedCashBalance: session.openingBalance,
        variance: 0.0,
        closedBy: session.openedBy,
        isOpeningReport: true,
        companyName: 'Chowking Qatar',
        branchName: 'Al Meera',
        openingPackNo: 'Cash fund',
        openingDenominations: openDenoms,
        notes: 'Morning shift float verified',
        format: PdfPageFormat(72.0 * PdfPageFormat.mm, double.infinity),
      );

      final opening58NoDenoms = await ZReportService.buildZReportPdfBytes(
        session: session,
        metrics: null,
        closingBalance: session.openingBalance,
        expectedCashBalance: session.openingBalance,
        variance: 0.0,
        closedBy: session.openedBy,
        isOpeningReport: true,
        branchName: 'Al Meera',
        openingPackNo: 'Cash fund',
        openingDenominations: null,
        format: PdfPageFormat(48.0 * PdfPageFormat.mm, double.infinity),
      );

      expect(opening80.length, greaterThan(1000));
      expect(String.fromCharCodes(opening80.take(4)), '%PDF');
      expect(opening58NoDenoms.length, greaterThan(1000));
      expect(String.fromCharCodes(opening58NoDenoms.take(4)), '%PDF');

      final latin = String.fromCharCodes(opening80);
      final mediaBoxMatch = RegExp(
        r'/MediaBox\s*\[\s*[\d.]+\s+[\d.]+\s+([\d.]+)\s+([\d.]+)\s*\]',
      ).firstMatch(latin);
      expect(mediaBoxMatch, isNotNull);
      final heightPt = double.parse(mediaBoxMatch!.group(2)!);
      final heightMm = heightPt * 25.4 / 72.0;
      expect(heightMm, lessThan(200.0),
          reason: 'Opening Z-Receipt should stay compact, got ${heightMm.toStringAsFixed(1)}mm');
      // ignore: avoid_print
      print('Measured 80mm Opening Z-Receipt height: ${heightMm.toStringAsFixed(1)}mm');
    });
  });
}
