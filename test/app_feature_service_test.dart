import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/ExportReportDialog.dart';
import 'package:mdd/Widgets/Permissions.dart';
import 'package:mdd/services/core/feature_access_matrix.dart';
import 'package:mdd/services/core/app_feature_service.dart';
import 'package:mdd/services/core/screen_action_service.dart';

class _FeatureFlag {
  final String module;
  final String? subFeature;

  const _FeatureFlag(this.module, [this.subFeature]);

  String get key =>
      subFeature == null ? '$module.enabled' : '$module.$subFeature';
}

typedef _RawAccessExpectation = bool Function(Map<String, dynamic> raw);

List<_FeatureFlag> _allFeatureFlags() {
  return [
    for (final module in AppFeatureService.featureModules) ...[
      _FeatureFlag(module.key),
      for (final sub in module.subFeatures) _FeatureFlag(module.key, sub.key),
    ],
  ];
}

Map<String, dynamic> _featureMapWithDisabled(Iterable<_FeatureFlag> disabled) {
  final raw = AppFeatureService.normalizeRawForWriteForTesting(
    AppFeatureService.presets['elite']!,
  );
  for (final flag in disabled) {
    final moduleMap = Map<String, dynamic>.from(raw[flag.module] as Map);
    if (flag.subFeature == null) {
      moduleMap['enabled'] = false;
    } else {
      moduleMap[flag.subFeature!] = false;
    }
    raw[flag.module] = moduleMap;
  }
  return raw;
}

Iterable<Map<String, dynamic>> _pairwiseFeatureMaps() sync* {
  final flags = _allFeatureFlags();
  yield AppFeatureService.normalizeRawForWriteForTesting(
    AppFeatureService.presets['elite']!,
  );
  for (var i = 0; i < flags.length; i++) {
    yield _featureMapWithDisabled([flags[i]]);
    for (var j = i + 1; j < flags.length; j++) {
      yield _featureMapWithDisabled([flags[i], flags[j]]);
    }
  }
}

bool _featureOn(Map<String, dynamic> raw, String module, [String? subFeature]) {
  final normalized = AppFeatureService.normalizeFeatureMapForTesting(raw);
  final moduleMap = normalized[module];
  if (moduleMap is! Map) return true;
  final master = moduleMap['enabled'] == true;
  if (subFeature == null) return master;
  return master && moduleMap[subFeature] == true;
}

bool _anyFeatureOn(
  Map<String, dynamic> raw,
  Iterable<_FeatureFlag> flags,
) {
  return flags.any((flag) => _featureOn(raw, flag.module, flag.subFeature));
}

bool _payrollOperationalRaw(Map<String, dynamic> raw) =>
    _featureOn(raw, 'finance', 'payroll') &&
    _featureOn(raw, 'human_resources', 'attendance');

bool _inventoryWorkspaceRaw(Map<String, dynamic> raw) =>
    _featureOn(raw, 'inventory') &&
    (_featureOn(raw, 'inventory', 'stock_management') ||
        _featureOn(raw, 'inventory', 'waste_tracking') ||
        _featureOn(raw, 'inventory', 'stocktake') ||
        _featureOn(raw, 'inventory', 'actual_vs_theoretical') ||
        _featureOn(raw, 'inventory', 'global_stock_visibility') ||
        _featureOn(raw, 'settings', 'menu_management') ||
        _featureOn(raw, 'supply_chain', 'recipes') ||
        _featureOn(raw, 'ai', 'ai_trending'));

bool _menuInventoryIntegrationRaw(Map<String, dynamic> raw) =>
    _featureOn(raw, 'settings', 'menu_management') &&
    _featureOn(raw, 'inventory', 'stock_management') &&
    _featureOn(raw, 'supply_chain', 'ingredients') &&
    _featureOn(raw, 'supply_chain', 'recipes');

bool _promotionsWorkspaceRaw(Map<String, dynamic> raw) =>
    _featureOn(raw, 'promotions') &&
    (_featureOn(raw, 'promotions', 'coupons') ||
        _featureOn(raw, 'promotions', 'combo_meals') ||
        _featureOn(raw, 'promotions', 'promo_sales'));

void main() {
  group('AppFeatureService', () {
    test('defaults every known feature to enabled', () {
      final defaults = AppFeatureService.defaultFeatureMap;

      for (final module in AppFeatureService.featureModules) {
        final moduleMap = defaults[module.key] as Map<String, dynamic>;
        expect(moduleMap['enabled'], isTrue, reason: module.key);
        for (final subFeature in module.subFeatures) {
          expect(
            moduleMap[subFeature.key],
            isTrue,
            reason: '${module.key}.${subFeature.key}',
          );
        }
      }
    });

    test('malformed and missing config values fail open', () {
      final normalized = AppFeatureService.normalizeFeatureMapForTesting({
        'pos': {
          'enabled': 'not-a-bool',
          'qr_ordering': null,
          'cash_register': 'off',
        },
        'finance': 'broken',
      });

      expect(normalized['pos']['enabled'], isTrue);
      expect(normalized['pos']['qr_ordering'], isTrue);
      expect(normalized['pos']['cash_register'], isFalse);
      expect(normalized['finance']['enabled'], isTrue);
      expect(normalized['finance']['expenses'], isTrue);
    });

    test('strict operational normalization fails closed', () {
      final strict = AppFeatureService.normalizeFeatureMapStrictForTesting({
        'pos': {
          'enabled': 'not-a-bool',
          'qr_ordering': null,
          'cash_register': 'off',
        },
        'reports': {
          'enabled': true,
          'sales_report': true,
          'finance_report': 'yes',
        },
        'finance': 'broken',
      });

      expect(strict['pos']['enabled'], isFalse);
      expect(strict['pos']['qr_ordering'], isFalse);
      expect(strict['pos']['cash_register'], isFalse);
      expect(strict['reports']['enabled'], isTrue);
      expect(strict['reports']['sales_report'], isTrue);
      expect(strict['reports']['finance_report'], isFalse);
      expect(strict['finance']['enabled'], isFalse);

      expect(
        FeatureAccessMatrix.forTab(AppTab.pos).allowsRawOperational(strict),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.reportSales)
            .allowsRawOperational(strict),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.reportFinance)
            .allowsRawOperational(strict),
        isFalse,
      );
    });

    test('new AI panel keys respect legacy preset metadata', () {
      final intermediateLegacy =
          AppFeatureService.normalizeFeatureMapForTesting({
        'activeTier': 'intermediate',
        'ai': {
          'enabled': true,
          'ask_qore': true,
          'ai_insights': false,
        },
      });
      final eliteLegacy = AppFeatureService.normalizeFeatureMapForTesting({
        'activeTier': 'elite',
        'ai': {
          'enabled': true,
          'ask_qore': true,
          'ai_insights': true,
        },
      });

      expect(intermediateLegacy['ai']['ai_reorder'], isFalse);
      expect(intermediateLegacy['ai']['ai_trending'], isFalse);
      expect(eliteLegacy['ai']['ai_reorder'], isTrue);
      expect(eliteLegacy['ai']['ai_trending'], isTrue);
    });

    test('new wallet key is visible for legacy elite but hidden in basic', () {
      final eliteLegacy =
          AppFeatureService.normalizeFeatureMapStrictForTesting({
        'activeTier': 'elite',
        'finance': {
          'enabled': true,
          'expenses': true,
          'payroll': true,
        },
      });
      final basicLegacy =
          AppFeatureService.normalizeFeatureMapStrictForTesting({
        'activeTier': 'basic',
        'finance': {
          'enabled': true,
          'expenses': true,
          'payroll': false,
        },
      });

      expect(eliteLegacy['finance']['wallet'], isTrue);
      expect(basicLegacy['finance']['wallet'], isFalse);
    });

    test('access signature changes only when effective flags change', () {
      final raw = AppFeatureService.simulatePresetForTesting(
        const <String, dynamic>{},
        'elite',
      );
      final withMetadataOnlyChange = Map<String, dynamic>.from(raw)
        ..['revision'] = 99
        ..['updatedBy'] = 'someone@example.com'
        ..['customTierName'] = 'Display Name';
      final withFeatureChange = AppFeatureService.simulateToggleForTesting(
        raw,
        module: 'pos',
        subFeature: 'floor_management',
        enabled: false,
      );

      expect(
        AppFeatureService.accessSignatureForTesting(raw),
        AppFeatureService.accessSignatureForTesting(withMetadataOnlyChange),
      );
      expect(
        AppFeatureService.accessSignatureForTesting(raw),
        isNot(AppFeatureService.accessSignatureForTesting(withFeatureChange)),
      );
    });

    test('write normalization preserves unknown future keys', () {
      final normalized = AppFeatureService.normalizeRawForWriteForTesting({
        'revision': 7,
        'future_module': {'enabled': false, 'new_panel': true},
        'pos': {'enabled': false, 'unknown_pos_key': 'keep-me'},
      });

      expect(normalized['revision'], 7);
      expect(normalized['future_module']['enabled'], isFalse);
      expect(normalized['future_module']['new_panel'], isTrue);
      expect(normalized['pos']['enabled'], isFalse);
      expect(normalized['pos']['unknown_pos_key'], 'keep-me');
      expect(normalized['pos']['qr_ordering'], isTrue);
    });

    test('stale client toggles cannot target unknown feature keys', () {
      expect(AppFeatureService.isKnownModule('pos'), isTrue);
      expect(
        AppFeatureService.isKnownSubFeature('pos', 'floor_management'),
        isTrue,
      );
      expect(AppFeatureService.isKnownModule('future_module'), isFalse);
      expect(
        AppFeatureService.isKnownSubFeature('pos', 'future_panel'),
        isFalse,
      );
      expect(
        () => AppFeatureService.simulateToggleForTesting(
          const <String, dynamic>{},
          module: 'future_module',
          enabled: false,
        ),
        throwsException,
      );
      expect(
        () => AppFeatureService.simulateToggleForTesting(
          const <String, dynamic>{},
          module: 'pos',
          subFeature: 'future_panel',
          enabled: false,
        ),
        throwsException,
      );
    });

    test('basic preset disables the expected modules and sub-features', () {
      final basic = AppFeatureService.presets['basic']!;

      expect(AppFeatureService.validatePresetMap(basic), isEmpty);
      expect(AppFeatureService.matchedPresetName(basic), 'basic');
      expect(basic['pos']['enabled'], isTrue);
      expect(basic['pos']['qr_ordering'], isFalse);
      expect(basic['pos']['cash_register'], isTrue);
      expect(basic['supply_chain']['enabled'], isFalse);
      expect(basic['promotions']['enabled'], isFalse);
      expect(basic['ai']['enabled'], isFalse);
      expect(basic['ai']['ai_reorder'], isFalse);
      expect(basic['ai']['ai_trending'], isFalse);
      expect(basic['reports']['sales_report'], isTrue);
      expect(basic['reports']['finance_report'], isFalse);
    });

    test('elite preset produces no diff from all-enabled defaults', () {
      expect(
          AppFeatureService.validatePresetMap(
            AppFeatureService.presets['elite']!,
          ),
          isEmpty);
      expect(
        AppFeatureService.matchedPresetName(
          AppFeatureService.presets['elite']!,
        ),
        'elite',
      );
      final changes = AppFeatureService.diffFeatureMaps(
        AppFeatureService.defaultFeatureMap,
        AppFeatureService.presets['elite']!,
      );

      expect(changes, isEmpty);
    });

    test('intermediate preset has expected tier gates', () {
      final intermediate = AppFeatureService.presets['intermediate']!;

      expect(AppFeatureService.validatePresetMap(intermediate), isEmpty);
      expect(AppFeatureService.matchedPresetName(intermediate), 'intermediate');
      expect(intermediate['pos']['floor_management'], isFalse);
      expect(intermediate['inventory']['central_kitchen'], isFalse);
      expect(intermediate['reports']['operations_report'], isFalse);
      expect(intermediate['ai']['ask_qore'], isTrue);
      expect(intermediate['ai']['ai_insights'], isFalse);
      expect(intermediate['ai']['ai_reorder'], isFalse);
      expect(intermediate['ai']['ai_trending'], isFalse);
    });

    test('saved editable tier template overrides factory preset apply', () {
      final editedBasic = AppFeatureService.factoryPreset('basic');
      (editedBasic['pos'] as Map<String, dynamic>)['qr_ordering'] = true;

      final raw = {
        'tierTemplates': {'basic': editedBasic},
      };

      final effective = AppFeatureService.effectivePresetForTesting(
        raw,
        'basic',
      );
      final applied = AppFeatureService.simulatePresetForTesting(raw, 'basic');

      expect(
          AppFeatureService.presets['basic']!['pos']['qr_ordering'], isFalse);
      expect(effective['pos']['qr_ordering'], isTrue);
      expect(applied['activeTier'], 'basic');
      expect(applied['lastAppliedPreset'], 'basic');
      expect(applied['pos']['qr_ordering'], isTrue);
    });

    test('malformed saved tier template falls back to factory preset', () {
      final raw = {
        'tierTemplates': {'basic': 'broken-template'},
      };

      final effective = AppFeatureService.effectivePresetForTesting(
        raw,
        'basic',
      );

      expect(effective['pos']['qr_ordering'], isFalse);
      expect(
        AppFeatureService.diffFeatureMaps(
          effective,
          AppFeatureService.factoryPreset('basic'),
        ),
        isEmpty,
      );
    });

    test('custom tier warnings explain dependency-style states', () {
      final custom = AppFeatureService.normalizeRawForWriteForTesting(
        AppFeatureService.presets['elite']!,
      );
      custom['pos']['floor_management'] = false;
      custom['pos']['table_reservations'] = true;

      final warnings = AppFeatureService.customConfigWarnings(custom);

      expect(AppFeatureService.matchedPresetName(custom), 'custom');
      expect(
        warnings.any((warning) =>
            warning.contains('Table Reservations') &&
            warning.contains('Floor Management')),
        isTrue,
      );
    });

    test('manual toggle marks config as custom and preserves preset base', () {
      final raw = AppFeatureService.simulatePresetForTesting(
        const <String, dynamic>{},
        'intermediate',
      );

      final custom = AppFeatureService.simulateToggleForTesting(
        raw,
        module: 'pos',
        subFeature: 'floor_management',
        enabled: true,
      );
      final metadata = AppFeatureService.metadataSnapshotForTesting(custom);

      expect(metadata['activeTier'], 'custom');
      expect(metadata['customTierBase'], 'intermediate');
      expect(custom['lastAppliedPreset'], 'intermediate');
    });

    test('preset metadata is written without changing unknown future keys', () {
      final raw = {
        'future_module': {'enabled': false, 'future_panel': true},
      };
      final applied = AppFeatureService.simulatePresetForTesting(raw, 'basic');
      final metadata = AppFeatureService.metadataSnapshotForTesting(applied);

      expect(metadata['activeTier'], 'basic');
      expect(metadata['customTierBase'], 'basic');
      expect(applied['lastAppliedPreset'], 'basic');
      expect(applied['future_module']['future_panel'], isTrue);
    });

    test('audit payload includes tier metadata and summary', () {
      final payload = AppFeatureService.buildAuditPayloadForTesting(
        action: 'toggle',
        presetName: null,
        revisionBefore: 3,
        revisionAfter: 4,
        changes: const [
          AppFeatureChange(
            module: 'pos',
            subFeature: 'cash_register',
            oldValue: true,
            newValue: false,
          ),
        ],
        metadataBefore: const {'activeTier': 'elite'},
        metadataAfter: const {'activeTier': 'custom'},
      );

      expect(payload['source'], 'app_control');
      expect(payload['clientVersion'], AppFeatureService.schemaVersion);
      expect(payload['changedCount'], 1);
      expect(payload['activeTierBefore'], 'elite');
      expect(payload['activeTierAfter'], 'custom');
      expect(payload['changesSummary'], contains('pos.cash_register'));
    });

    test('feature matrix resolves tier-sensitive tabs', () {
      final basic = AppFeatureService.presets['basic']!;
      final intermediate = AppFeatureService.presets['intermediate']!;
      final elite = AppFeatureService.presets['elite']!;

      expect(
        FeatureAccessMatrix.forTab(AppTab.purchases).allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.expenses).allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.payroll).allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('floor_plan')
            .allowsRaw(intermediate),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.reportOperations)
            .allowsRaw(intermediate),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.devControlPanel).allowsRaw(
          basic,
          isDevAdmin: true,
        ),
        isTrue,
      );
      for (final tab in AppTab.values) {
        if (tab == AppTab.devControlPanel) continue;
        expect(
          FeatureAccessMatrix.forTab(tab).allowsRaw(elite),
          isTrue,
          reason: tab.name,
        );
      }
    });

    test('feature matrix resolves screen actions by tier', () {
      final basic = AppFeatureService.presets['basic']!;
      final intermediate = AppFeatureService.presets['intermediate']!;
      final elite = AppFeatureService.presets['elite']!;

      expect(
        FeatureAccessMatrix.requirementForScreenAction(
          ScreenAction.newPurchaseOrder,
        ).allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForScreenAction(
          ScreenAction.quickStockIn,
        ).allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForScreenAction(
          ScreenAction.newTransfer,
        ).allowsRaw(intermediate),
        isFalse,
      );
      for (final action in ScreenAction.values) {
        expect(
          FeatureAccessMatrix.requirementForScreenAction(action)
              .allowsRaw(elite),
          isTrue,
          reason: action.name,
        );
      }
    });

    test('feature matrix resolves route keys and POS sub-features', () {
      final basic = AppFeatureService.presets['basic']!;
      final intermediate = AppFeatureService.presets['intermediate']!;
      final elite = AppFeatureService.presets['elite']!;

      expect(
        FeatureAccessMatrix.requirementForRouteKey('qr_service_requests')
            .allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('cash_register')
            .allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('floor_plan')
            .allowsRaw(intermediate),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('table_reservations')
            .allowsRaw(intermediate),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('delivery_orders')
            .allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('ai_reorder')
            .allowsRaw(intermediate),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('network_stock')
            .allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('stocktake')
            .allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('waste').allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('expired_stock_writeoff')
            .allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('inventory_audit')
            .allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('recipes').allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('stock_overview')
            .allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('stock_list')
            .allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('menu_categories')
            .allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('menu_items')
            .allowsRaw(basic),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForPosSubFeature('split_billing')
            .allowsRaw(elite),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('unknown_feature_route')
            .allowsRaw(elite),
        isFalse,
      );
    });

    test('operational access does not use dev admin bypass', () {
      final basic = AppFeatureService.presets['basic']!;

      expect(
        FeatureAccessMatrix.requirementForRouteKey('waste')
            .allowsRawOperational(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('waste').allowsRawRecovery(
          basic,
          isDevAdmin: true,
        ),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.allowedReportSectionsRaw(
          basic,
          {'sales_summary', 'cash_flow', 'ck_transfers'},
          isDevAdmin: true,
        ),
        {'sales_summary'},
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('split_billing')
            .allowsRawOperational(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.devControlPanel).allowsRawRecovery(
          basic,
          isDevAdmin: true,
        ),
        isTrue,
      );
    });

    test('inventory menu tabs follow menu management tier flag', () {
      final custom = AppFeatureService.normalizeFeatureMap(
        AppFeatureService.presets['elite']!,
      );
      (custom['settings'] as Map<String, dynamic>)['menu_management'] = false;

      expect(
        FeatureAccessMatrix.requirementForRouteKey('menu_categories')
            .allowsRaw(custom),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('menu_items')
            .allowsRaw(custom),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('stock_list')
            .allowsRaw(custom),
        isTrue,
      );
    });

    test('menu inventory integration requires stock, ingredients, and recipes',
        () {
      final elite = AppFeatureService.presets['elite']!;
      final basic = AppFeatureService.presets['basic']!;

      expect(
        FeatureAccessMatrix.menuInventoryIntegration.allowsRaw(elite),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.menuInventoryIntegration.allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('recipe_stock_control')
            .allowsRaw(elite),
        isTrue,
      );

      for (final disabled in const [
        [_FeatureFlag('settings', 'menu_management')],
        [_FeatureFlag('inventory', 'stock_management')],
        [_FeatureFlag('supply_chain', 'ingredients')],
        [_FeatureFlag('supply_chain', 'recipes')],
      ]) {
        final custom = _featureMapWithDisabled(disabled);
        expect(
          FeatureAccessMatrix.menuInventoryIntegration.allowsRaw(custom),
          isFalse,
          reason: disabled.map((flag) => flag.key).join(','),
        );
      }
    });

    test('feature matrix resolves report sections without broken exports', () {
      final basic = AppFeatureService.presets['basic']!;
      final intermediate = AppFeatureService.presets['intermediate']!;
      final elite = AppFeatureService.presets['elite']!;

      expect(
        FeatureAccessMatrix.requirementForReportSection('cash_flow')
            .allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForReportSection('inventory_stock')
            .allowsRaw(basic),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForReportSection('ck_transfers')
            .allowsRaw(intermediate),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.allowedReportSectionsRaw(
          intermediate,
          {'sales_summary', 'ck_transfers', 'cash_flow'},
        ),
        {'sales_summary', 'cash_flow'},
      );
      for (final section in {
        'sales_summary',
        'order_details',
        'revenue_by_source',
        'aggregator_summary',
        'aggregator_commission',
        'aggregator_sales_history',
        'revenue_by_branch',
        'item_wise_sales',
        'customer_summary',
        'expense_summary',
        'supplier_summary',
        'payroll_summary',
        'cash_flow',
        'balance_sheet',
        'profit_margin',
        'inventory_stock',
        'staff_summary',
        'ck_transfers',
        'promotions_performance',
      }) {
        expect(
          FeatureAccessMatrix.requirementForReportSection(section)
              .allowsRaw(elite),
          isTrue,
          reason: section,
        );
      }
    });

    test('export report dialog shows report options allowed by active tier',
        () {
      final basic = AppFeatureService.presets['basic']!;
      final elite = AppFeatureService.presets['elite']!;
      const salesSections = {
        'sales_summary',
        'order_details',
        'revenue_by_source',
        'aggregator_summary',
        'aggregator_commission',
        'aggregator_sales_history',
        'revenue_by_branch',
        'item_wise_sales',
        'customer_summary',
      };

      expect(
        ExportReportDialog.visibleReportOptionKeysRaw(basic),
        ['sales_report'],
      );
      expect(
        ExportReportDialog.exportSectionsForReportOptionsRaw(
          basic,
          ExportReportDialog.allReportOptionKeys,
        ),
        salesSections,
      );
      expect(
        ExportReportDialog.exportSectionsForReportOptionsRaw(
          basic,
          {'finance_report', 'operations_report', 'payroll_report'},
        ),
        isEmpty,
      );
      expect(
        FeatureAccessMatrix.canExportAnyReportRaw(basic),
        isTrue,
      );

      final eliteOptions = ExportReportDialog.visibleReportOptionKeysRaw(elite);
      expect(eliteOptions, contains('sales_summary'));
      expect(eliteOptions, contains('order_details'));
      expect(eliteOptions, contains('expense_summary'));
      expect(eliteOptions, contains('supplier_summary'));
      expect(eliteOptions, contains('inventory_stock'));
      expect(eliteOptions, contains('ck_transfers'));
      expect(eliteOptions, contains('payroll_summary'));
      expect(eliteOptions, contains('promotions_performance'));
    });

    test('export report dialog hides disabled report-toggle options', () {
      final payrollWithoutAttendance = _featureMapWithDisabled(
        const [_FeatureFlag('human_resources', 'attendance')],
      );
      expect(
        ExportReportDialog.visibleReportOptionKeysRaw(payrollWithoutAttendance),
        isNot(contains('payroll_summary')),
      );
      expect(
        ExportReportDialog.exportSectionsForReportOptionsRaw(
          payrollWithoutAttendance,
          {'payroll_summary'},
        ),
        isEmpty,
      );

      final operationsReportOff = _featureMapWithDisabled(const [
        _FeatureFlag('reports', 'operations_report'),
      ]);
      expect(
        ExportReportDialog.visibleReportOptionKeysRaw(
          operationsReportOff,
        ),
        isNot(contains('inventory_stock')),
      );
      expect(
        ExportReportDialog.exportSectionsForReportOptionsRaw(
          operationsReportOff,
          {'inventory_stock', 'staff_summary', 'ck_transfers'},
        ),
        isEmpty,
      );

      final financeReportOff = _featureMapWithDisabled(const [
        _FeatureFlag('reports', 'finance_report'),
      ]);
      expect(
        ExportReportDialog.visibleReportOptionKeysRaw(financeReportOff),
        isNot(contains('expense_summary')),
      );
      expect(
        ExportReportDialog.exportSectionsForReportOptionsRaw(
          financeReportOff,
          {'expense_summary', 'supplier_summary', 'cash_flow'},
        ),
        isEmpty,
      );

      final reportsAndPromotionsOff = _featureMapWithDisabled(const [
        _FeatureFlag('reports', 'sales_report'),
        _FeatureFlag('reports', 'finance_report'),
        _FeatureFlag('reports', 'operations_report'),
        _FeatureFlag('promotions'),
      ]);
      expect(
        FeatureAccessMatrix.canExportAnyReportRaw(reportsAndPromotionsOff),
        isFalse,
      );
      expect(
        ExportReportDialog.visibleReportOptionKeysRaw(reportsAndPromotionsOff),
        isEmpty,
      );
    });

    test('payroll salary expense access requires attendance tier access', () {
      final custom = AppFeatureService.normalizeFeatureMap(
        AppFeatureService.presets['elite']!,
      );
      (custom['human_resources'] as Map<String, dynamic>)['attendance'] = false;

      expect(
        FeatureAccessMatrix.forTab(AppTab.payroll).allowsRaw(custom),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForReportSection('payroll_summary')
            .allowsRaw(custom),
        isFalse,
      );
    });

    test('uses the approved dev admin UID', () {
      expect(
        AppFeatureService.devAdminUid,
        'Tp3cxXYKamM6RK3N3xuWtOLdN5L2',
      );
    });

    test('pairwise feature combinations keep route gates deterministic', () {
      final routeExpectations = <String, _RawAccessExpectation>{
        'dashboard': (_) => true,
        'pos': (raw) => _featureOn(raw, 'pos'),
        'orders': (raw) => _featureOn(raw, 'orders', 'order_history'),
        'manual_assignment': (raw) => _anyFeatureOn(raw, const [
              _FeatureFlag('delivery', 'manual_assignment'),
              _FeatureFlag('orders', 'manual_assignment'),
            ]),
        'riders': (raw) => _featureOn(raw, 'delivery', 'riders'),
        'kds': (raw) => _featureOn(raw, 'pos', 'kitchen_display'),
        'floor_plan': (raw) => _featureOn(raw, 'pos', 'floor_management'),
        'qr_service_requests': (raw) => _featureOn(raw, 'pos', 'qr_ordering'),
        'bulk_orders': (raw) => _featureOn(raw, 'pos', 'bulk_orders'),
        'table_reservations': (raw) =>
            _featureOn(raw, 'pos', 'table_reservations'),
        'cash_register': (raw) => _featureOn(raw, 'pos', 'cash_register'),
        'delivery_orders': (raw) => _featureOn(raw, 'pos', 'delivery_orders'),
        'split_billing': (raw) => _featureOn(raw, 'pos', 'split_billing'),
        'inventory': _inventoryWorkspaceRaw,
        'stock_overview': (raw) =>
            _featureOn(raw, 'inventory', 'stock_management'),
        'stock_list': (raw) => _featureOn(raw, 'inventory', 'stock_management'),
        'quick_stock_in': (raw) =>
            _featureOn(raw, 'inventory', 'stock_management'),
        'expired_stock_writeoff': (raw) =>
            _featureOn(raw, 'inventory', 'stock_management') ||
            _featureOn(raw, 'inventory', 'waste_tracking'),
        'network_stock': (raw) =>
            _featureOn(raw, 'inventory', 'global_stock_visibility'),
        'waste': (raw) => _featureOn(raw, 'inventory', 'waste_tracking'),
        'stocktake': (raw) => _featureOn(raw, 'inventory', 'stocktake'),
        'inventory_audit': (raw) =>
            _featureOn(raw, 'inventory', 'actual_vs_theoretical'),
        'central_kitchen': (raw) =>
            _featureOn(raw, 'inventory', 'central_kitchen'),
        'menu_categories': (raw) =>
            _featureOn(raw, 'settings', 'menu_management'),
        'menu_items': (raw) => _featureOn(raw, 'settings', 'menu_management'),
        'recipe_stock_control': _menuInventoryIntegrationRaw,
        'ingredients': (raw) => _featureOn(raw, 'supply_chain', 'ingredients'),
        'recipes': (raw) => _featureOn(raw, 'supply_chain', 'recipes'),
        'ai_reorder': (raw) => _featureOn(raw, 'ai', 'ai_reorder'),
        'ai_trending': (raw) => _featureOn(raw, 'ai', 'ai_trending'),
        'purchase_orders': (raw) =>
            _featureOn(raw, 'supply_chain', 'purchase_orders'),
        'suppliers': (raw) => _featureOn(raw, 'supply_chain', 'suppliers'),
        'expenses': (raw) => _featureOn(raw, 'finance', 'expenses'),
        'payroll': _payrollOperationalRaw,
        'promotions': _promotionsWorkspaceRaw,
        'coupons': (raw) => _featureOn(raw, 'promotions', 'coupons'),
        'combo_meals': (raw) => _featureOn(raw, 'promotions', 'combo_meals'),
        'promo_sales': (raw) => _featureOn(raw, 'promotions', 'promo_sales'),
        'customer_outreach': (raw) =>
            _featureOn(raw, 'promotions', 'customer_outreach'),
        'reports': (raw) => _featureOn(raw, 'reports', 'sales_report'),
        'attendance': (raw) => _featureOn(raw, 'human_resources', 'attendance'),
        'staff_management': (raw) =>
            _featureOn(raw, 'human_resources', 'staff_management'),
        'settings': (raw) => _featureOn(raw, 'settings'),
        'unknown_feature_route': (_) => false,
        'request_bill': (raw) => _featureOn(raw, 'pos', 'qr_ordering'),
        'call_waiter': (raw) => _featureOn(raw, 'pos', 'qr_ordering'),
        'register': (raw) => _featureOn(raw, 'pos', 'cash_register'),
        'reservation': (raw) => _featureOn(raw, 'pos', 'table_reservations'),
        'purchase_request': (raw) =>
            _featureOn(raw, 'supply_chain', 'purchase_orders'),
        'po_receiving': (raw) =>
            _featureOn(raw, 'supply_chain', 'purchase_orders'),
        'supplier_prices': (raw) =>
            _featureOn(raw, 'supply_chain', 'suppliers'),
        'live_riders': (raw) => _featureOn(raw, 'delivery', 'riders'),
      };

      for (final raw in _pairwiseFeatureMaps()) {
        for (final entry in routeExpectations.entries) {
          expect(
            FeatureAccessMatrix.requirementForRouteKey(entry.key)
                .allowsRawOperational(raw),
            entry.value(raw),
            reason: 'route ${entry.key}',
          );
        }
      }
    });

    test('pairwise feature combinations keep tab/action/export gates stable',
        () {
      final tabExpectations = <AppTab, _RawAccessExpectation>{
        AppTab.dashboard: (_) => true,
        AppTab.pos: (raw) => _featureOn(raw, 'pos'),
        AppTab.orders: (raw) => _featureOn(raw, 'orders', 'order_history'),
        AppTab.riders: (raw) => _featureOn(raw, 'delivery', 'riders'),
        AppTab.manualAssignment: (raw) => _anyFeatureOn(raw, const [
              _FeatureFlag('delivery', 'manual_assignment'),
              _FeatureFlag('orders', 'manual_assignment'),
            ]),
        AppTab.inventory: _inventoryWorkspaceRaw,
        AppTab.centralKitchen: (raw) =>
            _featureOn(raw, 'inventory', 'central_kitchen'),
        AppTab.purchases: (raw) =>
            _featureOn(raw, 'supply_chain', 'purchase_orders'),
        AppTab.suppliers: (raw) => _featureOn(raw, 'supply_chain', 'suppliers'),
        AppTab.kitchenDisplay: (raw) =>
            _featureOn(raw, 'pos', 'kitchen_display'),
        AppTab.expenses: (raw) => _featureOn(raw, 'finance', 'expenses'),
        AppTab.payroll: _payrollOperationalRaw,
        AppTab.promotions: _promotionsWorkspaceRaw,
        AppTab.customerOutreach: (raw) =>
            _featureOn(raw, 'promotions', 'customer_outreach'),
        AppTab.reportSales: (raw) => _featureOn(raw, 'reports', 'sales_report'),
        AppTab.reportFinance: (raw) =>
            _featureOn(raw, 'reports', 'finance_report'),
        AppTab.reportOperations: (raw) =>
            _featureOn(raw, 'reports', 'operations_report'),
        AppTab.attendance: (raw) =>
            _featureOn(raw, 'human_resources', 'attendance'),
        AppTab.staffManagement: (raw) =>
            _featureOn(raw, 'human_resources', 'staff_management'),
        AppTab.analytics: (raw) => _featureOn(raw, 'reports'),
        AppTab.settings: (raw) => _featureOn(raw, 'settings'),
      };
      final actionExpectations = <ScreenAction, _RawAccessExpectation>{
        ScreenAction.addStaff: (raw) =>
            _featureOn(raw, 'human_resources', 'staff_management'),
        ScreenAction.addRider: (raw) => _featureOn(raw, 'delivery', 'riders'),
        ScreenAction.newPurchaseOrder: (raw) =>
            _featureOn(raw, 'supply_chain', 'purchase_orders'),
        ScreenAction.importSuppliers: (raw) =>
            _featureOn(raw, 'supply_chain', 'suppliers'),
        ScreenAction.addSupplier: (raw) =>
            _featureOn(raw, 'supply_chain', 'suppliers'),
        ScreenAction.quickStockIn: (raw) =>
            _featureOn(raw, 'inventory', 'stock_management'),
        ScreenAction.newExpense: (raw) =>
            _featureOn(raw, 'finance', 'expenses'),
        ScreenAction.setBudgets: (raw) =>
            _featureOn(raw, 'finance', 'expenses'),
        ScreenAction.newTransfer: (raw) =>
            _featureOn(raw, 'inventory', 'central_kitchen'),
        ScreenAction.runPayroll: _payrollOperationalRaw,
        ScreenAction.savePayroll: _payrollOperationalRaw,
        ScreenAction.exportPayroll: _payrollOperationalRaw,
      };
      final staffPermissionExpectations = <String, _RawAccessExpectation>{
        Permissions.canViewDashboard: (_) => true,
        Permissions.canManagePOS: (raw) => _featureOn(raw, 'pos'),
        Permissions.canViewKitchenDisplay: (raw) =>
            _featureOn(raw, 'pos', 'kitchen_display'),
        Permissions.canManageOrders: (raw) =>
            _featureOn(raw, 'orders', 'order_history'),
        Permissions.canManageRiders: (raw) =>
            _featureOn(raw, 'delivery', 'riders'),
        Permissions.canManageManualAssignment: (raw) =>
            _anyFeatureOn(raw, const [
              _FeatureFlag('delivery', 'manual_assignment'),
              _FeatureFlag('orders', 'manual_assignment'),
            ]),
        Permissions.canManageInventory: _inventoryWorkspaceRaw,
        Permissions.canManageIngredients: (raw) =>
            _featureOn(raw, 'supply_chain', 'ingredients'),
        Permissions.canManagePurchases: (raw) => _anyFeatureOn(raw, const [
              _FeatureFlag('supply_chain', 'purchase_orders'),
              _FeatureFlag('supply_chain', 'suppliers'),
            ]),
        Permissions.canMakePurchaseOrder: (raw) =>
            _featureOn(raw, 'supply_chain', 'purchase_orders'),
        Permissions.canManageWaste: (raw) =>
            _featureOn(raw, 'inventory', 'waste_tracking'),
        Permissions.canManageExpenses: (raw) =>
            _featureOn(raw, 'finance', 'expenses'),
        Permissions.canManageStaff: (raw) =>
            _featureOn(raw, 'human_resources', 'staff_management'),
        Permissions.canManageAttendance: (raw) =>
            _featureOn(raw, 'human_resources', 'attendance'),
        Permissions.canManagePayroll: _payrollOperationalRaw,
        Permissions.canManageSettings: (raw) => _featureOn(raw, 'settings'),
        Permissions.canManageCoupons: (raw) =>
            _featureOn(raw, 'promotions', 'coupons'),
        Permissions.canManageCentralKitchen: (raw) =>
            _featureOn(raw, 'inventory', 'central_kitchen'),
        Permissions.canViewAnalytics: (raw) => _anyFeatureOn(raw, const [
              _FeatureFlag('reports', 'sales_report'),
              _FeatureFlag('reports', 'finance_report'),
              _FeatureFlag('reports', 'operations_report'),
            ]),
        Permissions.canManageAnalytics: (raw) => _anyFeatureOn(raw, const [
              _FeatureFlag('reports', 'sales_report'),
              _FeatureFlag('reports', 'finance_report'),
              _FeatureFlag('reports', 'operations_report'),
            ]),
        'unknown_staff_permission': (_) => false,
      };
      final reportExpectations = <String, _RawAccessExpectation>{
        for (final section in {
          'sales_summary',
          'order_details',
          'revenue_by_source',
          'aggregator_summary',
          'aggregator_commission',
          'aggregator_sales_history',
          'revenue_by_branch',
          'item_wise_sales',
          'customer_summary',
        })
          section: (raw) => _featureOn(raw, 'reports', 'sales_report'),
        for (final section in {
          'expense_summary',
          'cash_flow',
          'balance_sheet',
          'profit_margin',
        })
          section: (raw) => _featureOn(raw, 'reports', 'finance_report'),
        'payroll_summary': _payrollOperationalRaw,
        'supplier_summary': (raw) =>
            _featureOn(raw, 'reports', 'finance_report'),
        'inventory_stock': (raw) =>
            _featureOn(raw, 'reports', 'operations_report'),
        'staff_summary': (raw) =>
            _featureOn(raw, 'reports', 'operations_report'),
        'ck_transfers': (raw) =>
            _featureOn(raw, 'reports', 'operations_report'),
        'promotions_performance': _promotionsWorkspaceRaw,
        'totally_unknown_report': (_) => false,
      };
      final settingsExpectations = <String, _RawAccessExpectation>{
        'timings': (raw) => _featureOn(raw, 'settings', 'timing_management'),
        'history': (raw) => _featureOn(raw, 'orders', 'order_history'),
        'branches': (raw) => _featureOn(raw, 'settings', 'branch_management'),
        'aggregators': (raw) =>
            _featureOn(raw, 'settings', 'aggregator_settings'),
        'promotions': _promotionsWorkspaceRaw,
        'tables': (raw) => _featureOn(raw, 'settings', 'table_management'),
        'app_theme': (raw) => _featureOn(raw, 'settings', 'theme_settings'),
        'ingredients_recipes': (raw) =>
            _featureOn(raw, 'settings', 'ingredients_recipes'),
        'totally_unknown_settings': (_) => false,
      };
      final posSubFeatureExpectations = <String, _RawAccessExpectation>{
        'qr_ordering': (raw) => _featureOn(raw, 'pos', 'qr_ordering'),
        'floor_management': (raw) => _featureOn(raw, 'pos', 'floor_management'),
        'table_reservations': (raw) =>
            _featureOn(raw, 'pos', 'table_reservations'),
        'kitchen_display': (raw) => _featureOn(raw, 'pos', 'kitchen_display'),
        'bulk_orders': (raw) => _featureOn(raw, 'pos', 'bulk_orders'),
        'delivery_orders': (raw) => _featureOn(raw, 'pos', 'delivery_orders'),
        'split_billing': (raw) => _featureOn(raw, 'pos', 'split_billing'),
        'cash_register': (raw) => _featureOn(raw, 'pos', 'cash_register'),
      };
      final notificationExpectations =
          <({String routeKey, String category}), _RawAccessExpectation>{
        (routeKey: 'attendance', category: 'attendance'): (raw) =>
            _featureOn(raw, 'human_resources', 'attendance'),
        (routeKey: 'manual_assignment', category: 'orders'): (raw) =>
            _anyFeatureOn(raw, const [
              _FeatureFlag('delivery', 'manual_assignment'),
              _FeatureFlag('orders', 'manual_assignment'),
            ]),
        (routeKey: 'inventory_menu_items', category: 'inventory'): (raw) =>
            _featureOn(raw, 'settings', 'menu_management'),
        (routeKey: 'central_kitchen', category: 'central_kitchen'): (raw) =>
            _featureOn(raw, 'inventory', 'central_kitchen'),
        (routeKey: 'procurement', category: 'procurement'): (raw) =>
            _featureOn(raw, 'supply_chain', 'purchase_orders'),
        (routeKey: 'not_a_real_route', category: 'general'): (_) => false,
        (routeKey: '', category: 'attendance'): (raw) =>
            _featureOn(raw, 'human_resources', 'attendance'),
        (routeKey: '', category: 'unknown_operational_noise'): (_) => false,
      };

      for (final raw in _pairwiseFeatureMaps()) {
        for (final entry in tabExpectations.entries) {
          expect(
            FeatureAccessMatrix.forTab(entry.key).allowsRawOperational(raw),
            entry.value(raw),
            reason: 'tab ${entry.key.name}',
          );
        }
        for (final entry in actionExpectations.entries) {
          expect(
            FeatureAccessMatrix.requirementForScreenAction(entry.key)
                .allowsRawOperational(raw),
            entry.value(raw),
            reason: 'action ${entry.key.name}',
          );
        }
        for (final entry in staffPermissionExpectations.entries) {
          expect(
            FeatureAccessMatrix.requirementForStaffPermission(entry.key)
                .allowsRawOperational(raw),
            entry.value(raw),
            reason: 'staff permission ${entry.key}',
          );
        }
        for (final entry in reportExpectations.entries) {
          expect(
            FeatureAccessMatrix.requirementForReportSection(entry.key)
                .allowsRawOperational(raw),
            entry.value(raw),
            reason: 'report ${entry.key}',
          );
        }
        for (final entry in settingsExpectations.entries) {
          expect(
            FeatureAccessMatrix.requirementForSettingsSection(entry.key)
                .allowsRawOperational(raw),
            entry.value(raw),
            reason: 'settings ${entry.key}',
          );
        }
        for (final entry in posSubFeatureExpectations.entries) {
          expect(
            FeatureAccessMatrix.requirementForPosSubFeature(entry.key)
                .allowsRawOperational(raw),
            entry.value(raw),
            reason: 'pos sub-feature ${entry.key}',
          );
        }
        for (final entry in notificationExpectations.entries) {
          expect(
            FeatureAccessMatrix.canShowNotificationRaw(
              raw,
              routeKey: entry.key.routeKey,
              category: entry.key.category,
            ),
            entry.value(raw),
            reason: 'notification ${entry.key.category}:${entry.key.routeKey}',
          );
        }
      }
    });

    test('targeted weird dependency states fail safely', () {
      final payrollWithoutAttendance = _featureMapWithDisabled(
        const [_FeatureFlag('human_resources', 'attendance')],
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.payroll)
            .allowsRawOperational(payrollWithoutAttendance),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForReportSection('payroll_summary')
            .allowsRawOperational(payrollWithoutAttendance),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForStaffPermission(
          Permissions.canManagePayroll,
        ).allowsRawOperational(payrollWithoutAttendance),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForStaffPermission(
          Permissions.canManageAttendance,
        ).allowsRawOperational(payrollWithoutAttendance),
        isFalse,
      );

      final posWithoutFloor = _featureMapWithDisabled(
        const [_FeatureFlag('pos', 'floor_management')],
      );
      expect(
        FeatureAccessMatrix.forTab(AppTab.pos)
            .allowsRawOperational(posWithoutFloor),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('floor_plan')
            .allowsRawOperational(posWithoutFloor),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('table_reservations')
            .allowsRawOperational(posWithoutFloor),
        isTrue,
      );

      final promotionsCouponsOnly = _featureMapWithDisabled(const [
        _FeatureFlag('promotions', 'combo_meals'),
        _FeatureFlag('promotions', 'promo_sales'),
        _FeatureFlag('promotions', 'customer_outreach'),
      ]);
      expect(
        FeatureAccessMatrix.forTab(AppTab.promotions)
            .allowsRawOperational(promotionsCouponsOnly),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('coupons')
            .allowsRawOperational(promotionsCouponsOnly),
        isTrue,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('combo_meals')
            .allowsRawOperational(promotionsCouponsOnly),
        isFalse,
      );

      final aiMasterOff = _featureMapWithDisabled(
        const [_FeatureFlag('ai')],
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('ai_reorder')
            .allowsRawOperational(aiMasterOff),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForRouteKey('ai_trending')
            .allowsRawOperational(aiMasterOff),
        isFalse,
      );
    });

    test('unknown destinations and unknown export preselection fail closed',
        () {
      final elite = AppFeatureService.presets['elite']!;

      expect(
        FeatureAccessMatrix.requirementForRouteKey('not_a_real_route')
            .allowsRawOperational(elite),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForSettingsSection('not_a_section')
            .allowsRawOperational(elite),
        isFalse,
      );
      expect(
        FeatureAccessMatrix.requirementForReportSection('not_a_report')
            .allowsRawOperational(elite),
        isFalse,
      );
      expect(
        ExportReportDialog.normalizeSections({'not_a_report'}),
        isEmpty,
      );
      expect(
        ExportReportDialog.normalizeSections(null),
        {'sales_summary'},
      );
    });
  });
}
