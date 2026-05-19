// lib/Widgets/ExportReportDialog.dart
// Export Report Dialog — Multi-select checkboxes for data sections, date range, format

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../main.dart';
import '../Widgets/BranchFilterService.dart';
import '../Widgets/Permissions.dart';
import '../services/export/export_report_service.dart';
import '../services/core/app_feature_service.dart';
import '../services/core/feature_access_matrix.dart';
import '../theme/app_theme_tokens.dart';

class _ExportReportOption {
  final String key;
  final String label;
  final IconData icon;
  final String desc;
  final Set<String> sectionKeys;
  final bool Function(AppFeatureService features) allows;
  final bool Function(Map<String, dynamic> rawFeatures) allowsRaw;

  const _ExportReportOption({
    required this.key,
    required this.label,
    required this.icon,
    required this.desc,
    required this.sectionKeys,
    required this.allows,
    required this.allowsRaw,
  });
}

class ExportReportDialog extends StatefulWidget {
  /// Pre-selected sections based on the context screen
  final Set<String>? preSelectedSections;
  final DateTimeRange? initialDateRange;
  final String initialFormat;
  final String orderTypeFilter;
  final String statusFilter;

  const ExportReportDialog({
    super.key,
    this.preSelectedSections,
    this.initialDateRange,
    this.initialFormat = 'pdf',
    this.orderTypeFilter = 'All',
    this.statusFilter = 'All',
  });

  /// Show the export report dialog with optional context-aware pre-selections
  static Future<void> show(BuildContext context,
      {Set<String>? preSelectedSections,
      DateTimeRange? initialDateRange,
      String initialFormat = 'pdf',
      String orderTypeFilter = 'All',
      String statusFilter = 'All'}) {
    return showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => ExportReportDialog(
        preSelectedSections: preSelectedSections,
        initialDateRange: initialDateRange,
        initialFormat: initialFormat,
        orderTypeFilter: orderTypeFilter,
        statusFilter: statusFilter,
      ),
    );
  }

  static Set<String> get allSectionKeys =>
      _ExportReportDialogState.allSectionKeys;

  static Set<String> get allReportOptionKeys =>
      _ExportReportDialogState.allReportOptionKeys;

  static Set<String> normalizeSections(Set<String>? rawSections) =>
      _ExportReportDialogState.normalizeSections(rawSections);

  static List<String> visibleReportOptionKeysRaw(
          Map<String, dynamic> rawFeatures) =>
      _ExportReportDialogState.visibleReportOptionKeysRaw(rawFeatures);

  static Set<String> exportSectionsForReportOptionsRaw(
    Map<String, dynamic> rawFeatures,
    Iterable<String> optionKeys,
  ) =>
      _ExportReportDialogState.exportSectionsForReportOptionsRaw(
        rawFeatures,
        optionKeys,
      );

  @override
  State<ExportReportDialog> createState() => _ExportReportDialogState();
}

class _ExportReportDialogState extends State<ExportReportDialog> {
  // Date range presets
  String _datePreset = 'today';
  DateTimeRange? _customRange;

  // Format
  String _format = 'pdf'; // 'pdf' or 'excel'

  // Multi-select report options. Each visible option expands to a strict set
  // of tier-allowed export sections just before generation.
  late Set<String> _selectedReportOptions;

  bool _isGenerating = false;
  String? _error;

  static const List<Map<String, dynamic>> _allSections = [
    {
      'key': 'sales_summary',
      'label': 'Sales Summary',
      'icon': Icons.summarize,
      'desc': 'Orders, revenue, AOV'
    },
    {
      'key': 'order_details',
      'label': 'Order Details',
      'icon': Icons.list_alt,
      'desc': 'Line-by-line order listing'
    },
    {
      'key': 'revenue_by_source',
      'label': 'Revenue by Source',
      'icon': Icons.pie_chart,
      'desc': 'App, POS, Web breakdown'
    },
    {
      'key': 'aggregator_summary',
      'label': 'Aggregator Overview',
      'icon': Icons.hub,
      'desc': 'Orders, total sales, net'
    },
    {
      'key': 'aggregator_commission',
      'label': 'Aggregator Commission',
      'icon': Icons.percent,
      'desc': 'Fees, rider cost, net'
    },
    {
      'key': 'aggregator_sales_history',
      'label': 'Aggregator History',
      'icon': Icons.receipt_long,
      'desc': 'All aggregator orders'
    },
    {
      'key': 'revenue_by_branch',
      'label': 'Revenue by Branch',
      'icon': Icons.business,
      'desc': 'Branch-wise split'
    },
    {
      'key': 'item_wise_sales',
      'label': 'Item-wise Sales',
      'icon': Icons.restaurant,
      'desc': 'Top selling items'
    },
    {
      'key': 'profit_margin',
      'label': 'Profit & Margin',
      'icon': Icons.trending_up,
      'desc': 'Item-level cost & margin'
    },
    {
      'key': 'inventory_stock',
      'label': 'Inventory & Stock',
      'icon': Icons.inventory_2,
      'desc': 'Stock levels, low alerts'
    },
    {
      'key': 'staff_summary',
      'label': 'Staff Summary',
      'icon': Icons.groups,
      'desc': 'Team count & attendance'
    },
    {
      'key': 'promotions_performance',
      'label': 'Promotions',
      'icon': Icons.campaign,
      'desc': 'Active deals & usage'
    },
    {
      'key': 'customer_summary',
      'label': 'Customer Orders',
      'icon': Icons.contact_mail_outlined,
      'desc': 'Customer contact, order count, spend'
    },
    {
      'key': 'expense_summary',
      'label': 'Expense Summary',
      'icon': Icons.receipt_long,
      'desc': 'Paid expenses list'
    },
    {
      'key': 'supplier_summary',
      'label': 'Supplier Purchases',
      'icon': Icons.local_shipping_outlined,
      'desc': 'Supplier, PO, ingredient, received cost detail'
    },
    {
      'key': 'payroll_summary',
      'label': 'Payroll & Salaries',
      'icon': Icons.payments,
      'desc': 'Monthly payroll breakdown'
    },
    {
      'key': 'ck_transfers',
      'label': 'CK Transfers',
      'icon': Icons.factory,
      'desc': 'Central Kitchen stock & dish transfers'
    },
    {
      'key': 'cash_flow',
      'label': 'Income & Cash Flow',
      'icon': Icons.account_balance_wallet,
      'desc': 'P&L plus cash in/out'
    },
    {
      'key': 'balance_sheet',
      'label': 'Balance Sheet',
      'icon': Icons.balance,
      'desc': 'Assets, liabilities, equity'
    },
  ];

  static final Set<String> _sectionKeys =
      _allSections.map((s) => s['key'] as String).toSet();

  static Set<String> get allSectionKeys => Set<String>.from(_sectionKeys);

  static const Set<String> _salesReportSections = {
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

  static const Set<String> _financeReportSections = {
    'expense_summary',
    'supplier_summary',
    'profit_margin',
    'cash_flow',
    'balance_sheet',
  };

  static const Set<String> _operationsReportSections = {
    'inventory_stock',
    'staff_summary',
    'ck_transfers',
  };

  static const Set<String> _payrollReportSections = {
    'payroll_summary',
  };

  static const Set<String> _promotionsReportSections = {
    'promotions_performance',
  };

  static final List<_ExportReportOption> _reportOptions = [
    _ExportReportOption(
      key: 'sales_report',
      label: 'Sales Report',
      icon: Icons.bar_chart,
      desc: 'Sales, orders, branches, items, aggregators, customers',
      sectionKeys: _salesReportSections,
      allows: (features) => FeatureAccessMatrix.forTab(AppTab.reportSales)
          .allowsOperational(features),
      allowsRaw: (features) => FeatureAccessMatrix.forTab(AppTab.reportSales)
          .allowsRawOperational(features),
    ),
    _ExportReportOption(
      key: 'finance_report',
      label: 'Finance Report',
      icon: Icons.account_balance,
      desc: 'Expenses, suppliers, margins, cash flow, balance sheet',
      sectionKeys: _financeReportSections,
      allows: (features) => FeatureAccessMatrix.forTab(AppTab.reportFinance)
          .allowsOperational(features),
      allowsRaw: (features) => FeatureAccessMatrix.forTab(AppTab.reportFinance)
          .allowsRawOperational(features),
    ),
    _ExportReportOption(
      key: 'payroll_report',
      label: 'Payroll & Salaries',
      icon: Icons.payments,
      desc: 'Payroll breakdown when Payroll and Attendance are enabled',
      sectionKeys: _payrollReportSections,
      allows: (features) =>
          FeatureAccessMatrix.forTab(AppTab.reportFinance)
              .allowsOperational(features) &&
          FeatureAccessMatrix.requirementForReportSection('payroll_summary')
              .allowsOperational(features),
      allowsRaw: (features) =>
          FeatureAccessMatrix.forTab(AppTab.reportFinance)
              .allowsRawOperational(features) &&
          FeatureAccessMatrix.requirementForReportSection('payroll_summary')
              .allowsRawOperational(features),
    ),
    _ExportReportOption(
      key: 'operations_report',
      label: 'Operations Report',
      icon: Icons.insights,
      desc: 'Inventory, staff, and Central Kitchen operations',
      sectionKeys: _operationsReportSections,
      allows: (features) => FeatureAccessMatrix.forTab(AppTab.reportOperations)
          .allowsOperational(features),
      allowsRaw: (features) =>
          FeatureAccessMatrix.forTab(AppTab.reportOperations)
              .allowsRawOperational(features),
    ),
    _ExportReportOption(
      key: 'promotions_report',
      label: 'Promotions Report',
      icon: Icons.campaign,
      desc: 'Promotion performance and usage',
      sectionKeys: _promotionsReportSections,
      allows: (features) => FeatureAccessMatrix.requirementForReportSection(
              'promotions_performance')
          .allowsOperational(features),
      allowsRaw: (features) => FeatureAccessMatrix.requirementForReportSection(
              'promotions_performance')
          .allowsRawOperational(features),
    ),
  ];

  static final Set<String> _reportOptionKeys =
      _reportOptions.map((option) => option.key).toSet();

  static Set<String> get allReportOptionKeys =>
      Set<String>.from(_reportOptionKeys);

  static const Map<String, Set<String>> _sectionAliases = {
    'sales_report': _salesReportSections,
    'finance_report': _financeReportSections,
    'operations_report': _operationsReportSections,
    'payroll_report': _payrollReportSections,
    'promotions_report': _promotionsReportSections,
    'orders': {
      'sales_summary',
      'order_details',
      'revenue_by_source',
      'aggregator_summary',
      'revenue_by_branch',
      'item_wise_sales',
    },
    'sales': {
      'sales_summary',
      'order_details',
      'revenue_by_source',
      'aggregator_summary',
      'revenue_by_branch',
      'item_wise_sales',
    },
    'aggregators': {
      'aggregator_summary',
      'aggregator_commission',
      'aggregator_sales_history',
      'revenue_by_source',
      'order_details'
    },
    'aggregator': {
      'aggregator_summary',
      'aggregator_commission',
      'aggregator_sales_history',
      'revenue_by_source',
      'order_details'
    },
    'inventory': {'inventory_stock', 'profit_margin'},
    'expenses': {'expense_summary'},
    'expense': {'expense_summary'},
    'purchases': {'supplier_summary', 'expense_summary', 'cash_flow'},
    'purchase': {'supplier_summary', 'expense_summary', 'cash_flow'},
    'suppliers': {'supplier_summary'},
    'supplier': {'supplier_summary'},
    'payroll': {'payroll_summary'},
    'attendance': {'staff_summary', 'payroll_summary'},
    'cashflow': {'cash_flow', 'balance_sheet'},
    'cash_flow_summary': {'cash_flow', 'balance_sheet'},
    'promotions': {'promotions_performance', 'customer_summary'},
    'promotion': {'promotions_performance', 'customer_summary'},
    'customers': {'customer_summary', 'order_details'},
    'customer': {'customer_summary', 'order_details'},
    'customer_outreach': {'customer_summary', 'promotions_performance'},
  };

  static Set<String> normalizeSections(Set<String>? rawSections) {
    if (rawSections == null || rawSections.isEmpty) return {'sales_summary'};
    final normalized = <String>{};
    for (final raw in rawSections) {
      final key = raw.trim().toLowerCase();
      if (_sectionKeys.contains(key)) {
        normalized.add(key);
        continue;
      }
      final aliases = _sectionAliases[key];
      if (aliases != null) normalized.addAll(aliases);
    }
    return normalized;
  }

  @override
  void initState() {
    super.initState();
    _selectedReportOptions =
        _normalizeSelectedReportOptions(widget.preSelectedSections);
    final initialFormat = widget.initialFormat.trim().toLowerCase();
    _format = initialFormat == 'excel' ? 'excel' : 'pdf';
    if (widget.initialDateRange != null) {
      _datePreset = 'custom';
      _customRange = _normalizeDateRange(widget.initialDateRange!);
    }
  }

  Set<String> _normalizeSelectedReportOptions(Set<String>? rawSections) {
    if (rawSections == null || rawSections.isEmpty) return {'sales_report'};

    final selected = <String>{};
    final normalizedSections =
        ExportReportDialog.normalizeSections(rawSections);
    for (final raw in rawSections) {
      final key = raw.trim().toLowerCase();
      if (_reportOptionKeys.contains(key)) selected.add(key);
    }
    for (final option in _reportOptions) {
      if (option.sectionKeys.any(normalizedSections.contains)) {
        selected.add(option.key);
      }
    }
    return selected;
  }

  DateTimeRange _normalizeDateRange(DateTimeRange range) {
    final start =
        DateTime(range.start.year, range.start.month, range.start.day);
    final end = DateTime(range.end.year, range.end.month, range.end.day);
    return DateTimeRange(start: start, end: end);
  }

  DateTimeRange get _effectiveDateRange {
    if (_datePreset == 'custom' && _customRange != null) {
      return _normalizeDateRange(_customRange!);
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (_datePreset) {
      case 'yesterday':
        final yesterday = today.subtract(const Duration(days: 1));
        return DateTimeRange(start: yesterday, end: yesterday);
      case 'this_week':
        final startOfWeek = today.subtract(Duration(days: today.weekday - 1));
        return DateTimeRange(start: startOfWeek, end: today);
      case 'this_month':
        return DateTimeRange(
            start: DateTime(now.year, now.month, 1), end: today);
      case 'last_month':
        final lastMonth = DateTime(now.year, now.month - 1, 1);
        final lastDay = DateTime(now.year, now.month, 0);
        return DateTimeRange(start: lastMonth, end: lastDay);
      case 'today':
      default:
        return DateTimeRange(start: today, end: today);
    }
  }

  static Set<String> _allowedSectionsForOptionRaw(
    _ExportReportOption option,
    Map<String, dynamic> rawFeatures,
  ) {
    if (!option.allowsRaw(rawFeatures)) return {};
    return option.sectionKeys
        .where((key) => _sectionAllowedForOptionRaw(
              option.key,
              key,
              rawFeatures,
            ))
        .toSet();
  }

  static bool _rawFeatureOn(
    Map<String, dynamic> rawFeatures,
    String module, [
    String? subFeature,
  ]) =>
      FeatureKey(module, subFeature).allowsRaw(rawFeatures);

  static bool _sectionAllowedForOptionRaw(
    String optionKey,
    String sectionKey,
    Map<String, dynamic> rawFeatures,
  ) {
    return switch (optionKey) {
      'sales_report' => _rawFeatureOn(rawFeatures, 'reports', 'sales_report') &&
          _salesReportSections.contains(sectionKey),
      'finance_report' =>
        _rawFeatureOn(rawFeatures, 'reports', 'finance_report') &&
            _financeReportSections.contains(sectionKey),
      'payroll_report' =>
        _rawFeatureOn(rawFeatures, 'reports', 'finance_report') &&
            FeatureAccessMatrix.requirementForReportSection('payroll_summary')
                .allowsRawOperational(rawFeatures) &&
            _payrollReportSections.contains(sectionKey),
      'operations_report' =>
        _rawFeatureOn(rawFeatures, 'reports', 'operations_report') &&
            _operationsReportSections.contains(sectionKey),
      'promotions_report' => FeatureAccessMatrix.requirementForReportSection(
                  'promotions_performance')
              .allowsRawOperational(rawFeatures) &&
          _promotionsReportSections.contains(sectionKey),
      _ => false,
    };
  }

  static List<String> visibleReportOptionKeysRaw(
    Map<String, dynamic> rawFeatures,
  ) {
    return _reportOptions
        .where((option) =>
            _allowedSectionsForOptionRaw(option, rawFeatures).isNotEmpty)
        .map((option) => option.key)
        .toList(growable: false);
  }

  static Set<String> exportSectionsForReportOptionsRaw(
    Map<String, dynamic> rawFeatures,
    Iterable<String> optionKeys,
  ) {
    final selected = optionKeys
        .map((key) => key.trim().toLowerCase())
        .where(_reportOptionKeys.contains)
        .toSet();
    return {
      for (final option in _reportOptions)
        if (selected.contains(option.key))
          ..._allowedSectionsForOptionRaw(option, rawFeatures),
    };
  }

  Set<String> _allowedSectionsForOption(
    _ExportReportOption option,
    AppFeatureService features,
  ) {
    if (!option.allows(features)) return {};
    return option.sectionKeys
        .where((key) => _sectionAllowedForOption(
              option.key,
              key,
              features,
            ))
        .toSet();
  }

  bool _featureOn(
    AppFeatureService features,
    String module, [
    String? subFeature,
  ]) {
    if (subFeature == null || subFeature.trim().isEmpty) {
      return features.isEnabled(module);
    }
    return features.isSubFeatureEnabled(module, subFeature);
  }

  bool _sectionAllowedForOption(
    String optionKey,
    String sectionKey,
    AppFeatureService features,
  ) {
    return switch (optionKey) {
      'sales_report' => _featureOn(features, 'reports', 'sales_report') &&
          _salesReportSections.contains(sectionKey),
      'finance_report' => _featureOn(features, 'reports', 'finance_report') &&
          _financeReportSections.contains(sectionKey),
      'payroll_report' => _featureOn(features, 'reports', 'finance_report') &&
          FeatureAccessMatrix.requirementForReportSection('payroll_summary')
              .allowsOperational(features) &&
          _payrollReportSections.contains(sectionKey),
      'operations_report' =>
        _featureOn(features, 'reports', 'operations_report') &&
            _operationsReportSections.contains(sectionKey),
      'promotions_report' => FeatureAccessMatrix.requirementForReportSection(
                  'promotions_performance')
              .allowsOperational(features) &&
          _promotionsReportSections.contains(sectionKey),
      _ => false,
    };
  }

  List<_ExportReportOption> _availableReportOptions(
    AppFeatureService features,
  ) {
    return _reportOptions
        .where(
            (option) => _allowedSectionsForOption(option, features).isNotEmpty)
        .toList(growable: false);
  }

  Set<String> _sectionsForReportOptions(
    Iterable<String> optionKeys,
    AppFeatureService features,
  ) {
    final selected = optionKeys
        .map((key) => key.trim().toLowerCase())
        .where(_reportOptionKeys.contains)
        .toSet();
    return {
      for (final option in _reportOptions)
        if (selected.contains(option.key))
          ..._allowedSectionsForOption(option, features),
    };
  }

  void _toggleAll() {
    if (_isGenerating) return;
    final features = context.read<AppFeatureService>();
    final availableKeys =
        _availableReportOptions(features).map((option) => option.key).toSet();
    final allSelected = availableKeys.isNotEmpty &&
        availableKeys.every((key) => _selectedReportOptions.contains(key));
    setState(() {
      if (allSelected) {
        _selectedReportOptions.removeAll(availableKeys);
      } else {
        _selectedReportOptions = Set<String>.from(availableKeys);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final colors = context.appColors;
    final features = context.watch<AppFeatureService>();
    final primary = colors.primary;
    final screenSize = MediaQuery.sizeOf(context);
    final isCompact = screenSize.width < 600;
    final horizontalInset = isCompact ? 12.0 : 40.0;
    final verticalInset = isCompact ? 12.0 : 24.0;
    final horizontalPadding = isCompact ? 18.0 : 28.0;
    final headerTopPadding = isCompact ? 18.0 : 24.0;
    final footerBottomPadding = isCompact ? 18.0 : 24.0;
    final availableWidth = screenSize.width - (horizontalInset * 2);
    final availableHeight = screenSize.height - (verticalInset * 2);
    final dialogMaxWidth = availableWidth < 560.0 ? availableWidth : 560.0;
    final dialogMaxHeight = availableHeight < 720.0 ? availableHeight : 720.0;
    final branchLabel = branchFilter.selectedBranchId == null
        ? (userScope.isSuperAdmin || userScope.branchIds.isNotEmpty
            ? 'All Branches'
            : 'No Branch Access')
        : branchFilter.getBranchName(branchFilter.selectedBranchId!);
    final availableOptions = _availableReportOptions(features);
    final availableKeys = availableOptions.map((option) => option.key).toSet();
    final effectiveSelectedOptions =
        _selectedReportOptions.intersection(availableKeys);
    final allSelected = availableKeys.isNotEmpty &&
        availableKeys.every(effectiveSelectedOptions.contains);
    if (effectiveSelectedOptions.length != _selectedReportOptions.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _selectedReportOptions = effectiveSelectedOptions);
      });
    }

    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: horizontalInset,
        vertical: verticalInset,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: dialogMaxWidth,
          maxHeight: dialogMaxHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Fixed header
            Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                headerTopPadding,
                horizontalPadding,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child:
                            Icon(Icons.file_download_outlined, color: primary),
                      ),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Text('Export Report',
                            style: TextStyle(
                                fontSize: 22, fontWeight: FontWeight.bold)),
                      ),
                      IconButton(
                        onPressed:
                            _isGenerating ? null : () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 20),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Branch scope indicator
                  Container(
                    constraints: BoxConstraints(
                      maxWidth: dialogMaxWidth - (horizontalPadding * 2),
                    ),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.store, size: 16, color: primary),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            branchLabel,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            // Scrollable content
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Date range
                    const Text('Date Range',
                        style: TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _buildPresetChip('Today', 'today'),
                        _buildPresetChip('Yesterday', 'yesterday'),
                        _buildPresetChip('This Week', 'this_week'),
                        _buildPresetChip('This Month', 'this_month'),
                        _buildPresetChip('Last Month', 'last_month'),
                        _buildPresetChip('Custom', 'custom'),
                      ],
                    ),
                    if (_datePreset == 'custom')
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: OutlinedButton.icon(
                          onPressed: _isGenerating
                              ? null
                              : () async {
                                  final range = await showDateRangePicker(
                                    context: context,
                                    firstDate: DateTime(2020),
                                    lastDate: DateTime.now(),
                                    initialDateRange: _customRange,
                                  );
                                  if (range != null) {
                                    setState(() {
                                      _customRange = _normalizeDateRange(range);
                                      _error = null;
                                    });
                                  }
                                },
                          icon: const Icon(Icons.calendar_today, size: 16),
                          label: Text(
                            _customRange != null
                                ? '${_fmtDate(_customRange!.start)} – ${_fmtDate(_customRange!.end)}'
                                : 'Select dates...',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                    const SizedBox(height: 20),

                    // Report data options (multi-select checkboxes)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Report Sections',
                            style: TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 14)),
                        TextButton.icon(
                          onPressed: _toggleAll,
                          icon: Icon(
                            allSelected ? Icons.deselect : Icons.select_all,
                            size: 16,
                          ),
                          label: Text(
                            allSelected ? 'Deselect All' : 'Select All',
                            style: const TextStyle(fontSize: 12),
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: primary,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${effectiveSelectedOptions.length} of ${availableOptions.length} selected',
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                    const SizedBox(height: 8),
                    // Checkbox list
                    if (availableOptions.isEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: colors.warning.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: colors.warning.withValues(alpha: 0.25),
                          ),
                        ),
                        child: Text(
                          'No report sections are enabled for this tier.',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      )
                    else
                      ...availableOptions.map((option) {
                        final key = option.key;
                        final isSelected =
                            effectiveSelectedOptions.contains(key);
                        return _buildReportOptionCheckbox(
                          key: key,
                          label: option.label,
                          desc: option.desc,
                          icon: option.icon,
                          isSelected: isSelected,
                        );
                      }),
                    const SizedBox(height: 18),

                    // Format toggle
                    const Text('Format',
                        style: TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        _buildFormatToggle('PDF', 'pdf', Icons.picture_as_pdf),
                        const SizedBox(width: 12),
                        _buildFormatToggle('Excel', 'excel', Icons.table_chart),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
            // Fixed footer
            Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                12,
                horizontalPadding,
                footerBottomPadding,
              ),
              child: Column(
                children: [
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_error!,
                          style:
                              const TextStyle(color: Colors.red, fontSize: 13)),
                    ),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed:
                          (_isGenerating || effectiveSelectedOptions.isEmpty)
                              ? null
                              : _generate,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: Colors.grey[300],
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      icon: _isGenerating
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  color: Colors.white, strokeWidth: 2))
                          : const Icon(Icons.download_rounded),
                      label: Text(
                        _isGenerating
                            ? 'Generating...'
                            : effectiveSelectedOptions.isEmpty
                                ? 'Select at least 1 report'
                                : 'Generate Report (${effectiveSelectedOptions.length} reports)',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReportOptionCheckbox({
    required String key,
    required String label,
    required String desc,
    required IconData icon,
    required bool isSelected,
  }) {
    final colors = context.appColors;
    final primary = colors.primary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          if (_isGenerating) return;
          setState(() {
            if (isSelected) {
              _selectedReportOptions.remove(key);
            } else {
              _selectedReportOptions.add(key);
            }
          });
        },
        child: Container(
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: isSelected
                ? primary.withValues(alpha: 0.06)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color:
                  isSelected ? primary.withValues(alpha: 0.3) : colors.border,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: Checkbox(
                  value: isSelected,
                  onChanged: (_) {
                    if (_isGenerating) return;
                    setState(() {
                      if (isSelected) {
                        _selectedReportOptions.remove(key);
                      } else {
                        _selectedReportOptions.add(key);
                      }
                    });
                  },
                  activeColor: Theme.of(context).colorScheme.primary,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(4)),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 12),
              Icon(icon,
                  size: 18, color: isSelected ? primary : colors.textMuted),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isSelected ? primary : colors.textPrimary,
                        )),
                    Text(desc,
                        style:
                            TextStyle(fontSize: 11, color: colors.textMuted)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPresetChip(String label, String value) {
    final selected = _datePreset == value;
    final colors = context.appColors;
    final primary = colors.primary;
    return GestureDetector(
      onTap: _isGenerating
          ? null
          : () => setState(() {
                _datePreset = value;
                _error = null;
              }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? primary : colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? primary : colors.border),
        ),
        child: Text(label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.bold : FontWeight.w500,
              color: selected ? Colors.white : colors.textPrimary,
            )),
      ),
    );
  }

  Widget _buildFormatToggle(String label, String value, IconData icon) {
    final selected = _format == value;
    final colors = context.appColors;
    final primary = colors.primary;
    return Expanded(
      child: GestureDetector(
        onTap: _isGenerating ? null : () => setState(() => _format = value),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: selected ? primary : colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? primary : colors.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 18, color: selected ? Colors.white : colors.textMuted),
              const SizedBox(width: 8),
              Text(label,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : colors.textSecondary,
                  )),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtDate(DateTime d) => '${d.day}/${d.month}/${d.year}';

  Future<void> _generate() async {
    if (_isGenerating) return;
    if (_datePreset == 'custom' && _customRange == null) {
      setState(() => _error = 'Please select a custom date range.');
      return;
    }

    if (_selectedReportOptions.isEmpty) {
      setState(() => _error = 'Please select at least one report.');
      return;
    }
    final features = context.read<AppFeatureService>();
    final availableKeys =
        _availableReportOptions(features).map((option) => option.key).toSet();
    final selectedOptions = _selectedReportOptions.intersection(availableKeys);
    final sectionsToExport = _sectionsForReportOptions(
      selectedOptions,
      features,
    );
    if (sectionsToExport.isEmpty) {
      setState(() => _error = 'No selected reports are enabled for this tier.');
      return;
    }

    final effectiveRange = _effectiveDateRange;
    if (effectiveRange.end.isBefore(effectiveRange.start)) {
      setState(() => _error = 'End date cannot be before start date.');
      return;
    }
    final rangeDays =
        effectiveRange.end.difference(effectiveRange.start).inDays + 1;
    if (rangeDays > 366) {
      setState(() => _error = 'Please select a range of 366 days or less.');
      return;
    }

    setState(() {
      _isGenerating = true;
      _error = null;
    });

    try {
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
      if (!userScope.isSuperAdmin && branchIds.isEmpty) {
        throw StateError('No branch is available for this report.');
      }

      await ExportReportService.generateReport(
        context: context,
        dateRange: effectiveRange,
        format: _format,
        selectedSections: sectionsToExport,
        branchIds: branchIds,
        branchFilter: branchFilter,
        userScope: userScope,
        orderTypeFilter: widget.orderTypeFilter,
        statusFilter: widget.statusFilter,
      );

      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = _friendlyExportError(e));
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  String _friendlyExportError(Object error) {
    final message = error.toString().toLowerCase();
    if (message.contains('permission-denied') ||
        message.contains('permission denied')) {
      return 'You do not have permission to export this report.';
    }
    if (message.contains('unavailable') ||
        message.contains('network') ||
        message.contains('timeout')) {
      return 'Report export is unavailable right now. Check your connection and try again.';
    }
    if (message.contains('branch')) {
      return 'Select an available branch and try the export again.';
    }
    if (message.contains('valid report section') ||
        message.contains('select at least')) {
      return 'Select at least one enabled report and try again.';
    }
    return 'Report could not be exported right now. Please try again.';
  }
}
