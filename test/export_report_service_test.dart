import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/export/export_report_service.dart';
import 'package:mdd/Widgets/ExportReportDialog.dart';
import 'package:mdd/services/core/app_feature_service.dart';

void main() {
  group('ExportReportService - resolveOrderAmount accuracy', () {
    test('resolves standard totalAmount as num', () {
      final order = {'totalAmount': 145.50};
      expect(ExportReportService.resolveOrderAmount(order), 145.50);
    });

    test('resolves grandTotal when totalAmount is missing', () {
      final order = {'grandTotal': 89.25};
      expect(ExportReportService.resolveOrderAmount(order), 89.25);
    });

    test('resolves finalTotal and netTotal fallbacks correctly', () {
      expect(ExportReportService.resolveOrderAmount({'finalTotal': 210.0}), 210.0);
      expect(ExportReportService.resolveOrderAmount({'netTotal': 75.0}), 75.0);
      expect(ExportReportService.resolveOrderAmount({'amount': 60.5}), 60.5);
      expect(ExportReportService.resolveOrderAmount({'total': 99.99}), 99.99);
    });

    test('resolves string representations of order amounts', () {
      final order = {'totalAmount': '120.75'};
      expect(ExportReportService.resolveOrderAmount(order), 120.75);
    });

    test('returns 0.0 on empty order or missing total fields', () {
      expect(ExportReportService.resolveOrderAmount({}), 0.0);
      expect(ExportReportService.resolveOrderAmount({'status': 'completed'}), 0.0);
      expect(ExportReportService.resolveOrderAmount({'totalAmount': 'invalid'}), 0.0);
    });

    test('prefers earlier keys in priority order', () {
      final order = {
        'totalAmount': 100.0,
        'grandTotal': 80.0,
        'finalTotal': 50.0,
      };
      expect(ExportReportService.resolveOrderAmount(order), 100.0);
    });
  });

  group('ExportReportService - resolveCustomerName accuracy', () {
    test('resolves standard customerName', () {
      final order = {'customerName': 'Ahmed Al-Thani'};
      expect(ExportReportService.resolveCustomerName(order), 'Ahmed Al-Thani');
    });

    test('resolves customer_name and name keys', () {
      expect(ExportReportService.resolveCustomerName({'customer_name': 'Fatima'}), 'Fatima');
      expect(ExportReportService.resolveCustomerName({'name': 'John Doe'}), 'John Doe');
    });

    test('resolves customer map with name or phone', () {
      final orderWithMap = {
        'customer': {'name': 'Sara Khan', 'phone': '97455001122'}
      };
      expect(ExportReportService.resolveCustomerName(orderWithMap), 'Sara Khan');

      final orderWithMapPhoneOnly = {
        'customer': {'phone': '97455001122'}
      };
      expect(ExportReportService.resolveCustomerName(orderWithMapPhoneOnly), '97455001122');
    });

    test('falls back to customerPhone when name is blank or missing', () {
      final order = {'customerPhone': '33112233'};
      expect(ExportReportService.resolveCustomerName(order), '33112233');

      final orderEmptyName = {'customerName': '   ', 'phone': '44556677'};
      expect(ExportReportService.resolveCustomerName(orderEmptyName), '44556677');
    });

    test('defaults to Guest when no identifiers exist', () {
      expect(ExportReportService.resolveCustomerName({}), 'Guest');
      expect(ExportReportService.resolveCustomerName({'status': 'delivered'}), 'Guest');
    });
  });

  group('ExportReportDialog - normalization and section contracts', () {
    test('allSectionKeys contains all 19 standard report sections', () {
      final keys = ExportReportDialog.allSectionKeys;
      expect(keys, containsAll([
        'sales_summary',
        'order_details',
        'revenue_by_source',
        'aggregator_summary',
        'aggregator_commission',
        'aggregator_sales_history',
        'revenue_by_branch',
        'item_wise_sales',
        'profit_margin',
        'inventory_stock',
        'staff_summary',
        'promotions_performance',
        'customer_summary',
        'expense_summary',
        'supplier_summary',
        'payroll_summary',
        'ck_transfers',
        'cash_flow',
        'balance_sheet',
      ]));
      expect(keys.length, 19);
    });

    test('allReportOptionKeys includes sales_report bundle option', () {
      final optionKeys = ExportReportDialog.allReportOptionKeys;
      expect(optionKeys.contains('sales_report'), isTrue);
      expect(optionKeys.length, 20);
    });

    test('normalizeSections maps aliases and handles fallbacks', () {
      expect(ExportReportDialog.normalizeSections(null), {'sales_summary'});
      expect(ExportReportDialog.normalizeSections({}), {'sales_summary'});

      final normalizedOrders = ExportReportDialog.normalizeSections({'orders'});
      expect(normalizedOrders, contains('sales_summary'));
      expect(normalizedOrders, contains('order_details'));
      expect(normalizedOrders, contains('revenue_by_source'));

      final normalizedAggregators = ExportReportDialog.normalizeSections({'aggregators'});
      expect(normalizedAggregators, contains('aggregator_summary'));
      expect(normalizedAggregators, contains('aggregator_commission'));
      expect(normalizedAggregators, contains('aggregator_sales_history'));

      final normalizedFinance = ExportReportDialog.normalizeSections({'finance_report'});
      expect(normalizedFinance, containsAll([
        'expense_summary',
        'supplier_summary',
        'profit_margin',
        'cash_flow',
        'balance_sheet',
      ]));
    });

    test('visibleReportOptionKeysRaw restricts to sales bundle when tier only allows sales', () {
      final basic = AppFeatureService.presets['basic']!;
      final visible = ExportReportDialog.visibleReportOptionKeysRaw(basic);
      expect(visible, ['sales_report']);
    });

    test('exportSectionsForReportOptionsRaw expands sales_report on basic tier', () {
      final basic = AppFeatureService.presets['basic']!;
      final sections = ExportReportDialog.exportSectionsForReportOptionsRaw(
        basic,
        ['sales_report'],
      );
      expect(sections, contains('sales_summary'));
      expect(sections, contains('order_details'));
      expect(sections, contains('revenue_by_source'));
      expect(sections, contains('item_wise_sales'));
    });

    test('exportSectionsForReportOptionsRaw resolves individual sections on elite tier', () {
      final elite = AppFeatureService.presets['elite']!;
      final sections = ExportReportDialog.exportSectionsForReportOptionsRaw(
        elite,
        ['sales_summary', 'expense_summary', 'inventory_stock'],
      );
      expect(sections, {'sales_summary', 'expense_summary', 'inventory_stock'});
    });
  });
}
