// lib/Widgets/ExportReportDialog.dart
// Export Report Dialog — Multi-select checkboxes for data sections, date range, format

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../main.dart';
import '../Widgets/BranchFilterService.dart';
import '../Widgets/Permissions.dart';
import '../services/export/report_export_queue_service.dart';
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
  String? _activeJobId;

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

  static final _ExportReportOption _salesBundleOption = _ExportReportOption(
    key: 'sales_report',
    label: 'Sales Report',
    icon: Icons.bar_chart,
    desc: 'Sales, orders, branches, items, aggregators, customers',
    sectionKeys: _salesReportSections,
    allows: (features) => FeatureAccessMatrix.forTab(AppTab.reportSales)
        .allowsOperational(features),
    allowsRaw: (features) => FeatureAccessMatrix.forTab(AppTab.reportSales)
        .allowsRawOperational(features),
  );

  static final Map<String, Map<String, dynamic>> _sectionsByKey = {
    for (final section in _allSections) section['key'] as String: section,
  };

  static final Set<String> _reportOptionKeys = {
    'sales_report',
    ..._sectionKeys,
  };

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
    selected.addAll(normalizedSections.where(_sectionKeys.contains));
    if (selected.isEmpty &&
        normalizedSections.any(_salesReportSections.contains)) {
      selected.add('sales_report');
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
      case 'last_7_days':
      case 'last_7':
        return DateTimeRange(
            start: today.subtract(const Duration(days: 7)), end: today);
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
      case 'last_30_days':
      case 'last_30':
        return DateTimeRange(
            start: today.subtract(const Duration(days: 30)), end: today);
      case 'today':
      default:
        return DateTimeRange(start: today, end: today);
    }
  }

  static bool _sectionAllowedRaw(
    String sectionKey,
    Map<String, dynamic> rawFeatures,
  ) {
    if (sectionKey == 'payroll_summary' &&
        !FeatureKey('reports', 'finance_report').allowsRaw(rawFeatures)) {
      return false;
    }
    return FeatureAccessMatrix.requirementForReportSection(sectionKey)
        .allowsRawOperational(rawFeatures);
  }

  static bool _sectionAllowed(
    String sectionKey,
    AppFeatureService features,
  ) {
    if (sectionKey == 'payroll_summary' &&
        !features.isSubFeatureEnabled('reports', 'finance_report')) {
      return false;
    }
    return FeatureAccessMatrix.requirementForReportSection(sectionKey)
        .allowsOperational(features);
  }

  static bool _salesBundleOnlyRaw(Map<String, dynamic> rawFeatures) {
    final allowed = _sectionKeys
        .where((section) => _sectionAllowedRaw(section, rawFeatures))
        .toSet();
    return allowed.isNotEmpty &&
        allowed.difference(_salesReportSections).isEmpty;
  }

  bool _salesBundleOnly(AppFeatureService features) {
    final allowed = _sectionKeys
        .where((section) => _sectionAllowed(section, features))
        .toSet();
    return allowed.isNotEmpty &&
        allowed.difference(_salesReportSections).isEmpty;
  }

  static _ExportReportOption _sectionOption(String sectionKey) {
    final meta = _sectionsByKey[sectionKey] ?? const <String, dynamic>{};
    return _ExportReportOption(
      key: sectionKey,
      label: (meta['label'] ?? sectionKey).toString(),
      icon: meta['icon'] is IconData ? meta['icon'] as IconData : Icons.article,
      desc: (meta['desc'] ?? 'Tier-enabled report section').toString(),
      sectionKeys: {sectionKey},
      allows: (features) => _sectionAllowed(sectionKey, features),
      allowsRaw: (features) => _sectionAllowedRaw(sectionKey, features),
    );
  }

  static Set<String> _sectionsForOptionRaw(
    String optionKey,
    Map<String, dynamic> rawFeatures,
  ) {
    final key = optionKey.trim().toLowerCase();
    if (key == 'sales_report') {
      if (!_salesBundleOption.allowsRaw(rawFeatures)) return {};
      return _salesReportSections
          .where((section) => _sectionAllowedRaw(section, rawFeatures))
          .toSet();
    }
    if (!_sectionKeys.contains(key) || !_sectionAllowedRaw(key, rawFeatures)) {
      return {};
    }
    return {key};
  }

  Set<String> _sectionsForOption(
    String optionKey,
    AppFeatureService features,
  ) {
    final key = optionKey.trim().toLowerCase();
    if (key == 'sales_report') {
      if (!_salesBundleOption.allows(features)) return {};
      return _salesReportSections
          .where((section) => _sectionAllowed(section, features))
          .toSet();
    }
    if (!_sectionKeys.contains(key) || !_sectionAllowed(key, features)) {
      return {};
    }
    return {key};
  }

  static List<String> visibleReportOptionKeysRaw(
    Map<String, dynamic> rawFeatures,
  ) {
    if (_salesBundleOnlyRaw(rawFeatures)) return ['sales_report'];
    return _allSections
        .map((section) => section['key'] as String)
        .where((key) => _sectionAllowedRaw(key, rawFeatures))
        .toList(growable: false);
  }

  static Set<String> exportSectionsForReportOptionsRaw(
    Map<String, dynamic> rawFeatures,
    Iterable<String> optionKeys,
  ) {
    final visible = visibleReportOptionKeysRaw(rawFeatures).toSet();
    final selected = optionKeys
        .map((key) => key.trim().toLowerCase())
        .where(visible.contains)
        .toSet();
    return {
      for (final key in selected) ..._sectionsForOptionRaw(key, rawFeatures),
    };
  }

  List<_ExportReportOption> _availableReportOptions(
    AppFeatureService features,
  ) {
    if (_salesBundleOnly(features)) return [_salesBundleOption];
    return _allSections
        .map((section) => section['key'] as String)
        .where((key) => _sectionAllowed(key, features))
        .map(_sectionOption)
        .toList(growable: false);
  }

  Set<String> _sectionsForReportOptions(
    Iterable<String> optionKeys,
    AppFeatureService features,
  ) {
    final visible = _availableReportOptions(features).map((o) => o.key).toSet();
    final selected = optionKeys
        .map((key) => key.trim().toLowerCase())
        .where(visible.contains)
        .toSet();
    return {
      for (final key in selected) ..._sectionsForOption(key, features),
    };
  }

  bool get _actionsLocked => _isGenerating;

  bool get _generateLocked {
    if (_isGenerating) return true;
    final jobId = _activeJobId;
    if (jobId == null) return false;
    return context.read<ReportExportQueueService>().job(jobId)?.isActive ==
        true;
  }

  static const Map<String, List<String>> _categoryOptionKeys = {
    'Sales & Orders': [
      'sales_report',
      'sales_summary',
      'order_details',
      'revenue_by_source',
      'revenue_by_branch',
      'item_wise_sales',
      'customer_summary',
    ],
    'Aggregator Audit': [
      'aggregator_summary',
      'aggregator_commission',
      'aggregator_sales_history',
    ],
    'Financials & P&L': [
      'profit_margin',
      'cash_flow',
      'balance_sheet',
      'expense_summary',
    ],
    'Inventory & Operations': [
      'inventory_stock',
      'ck_transfers',
      'supplier_summary',
    ],
    'Staff & Marketing': [
      'staff_summary',
      'payroll_summary',
      'promotions_performance',
    ],
  };

  static const Map<String, IconData> _categoryIcons = {
    'Sales & Orders': Icons.point_of_sale_outlined,
    'Aggregator Audit': Icons.hub_outlined,
    'Financials & P&L': Icons.account_balance_outlined,
    'Inventory & Operations': Icons.inventory_2_outlined,
    'Staff & Marketing': Icons.groups_outlined,
  };

  void _toggleAll() {
    if (_actionsLocked) return;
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
      _error = null;
    });
  }

  void _applyQuickPreset(String presetKey) {
    if (_actionsLocked) return;
    final features = context.read<AppFeatureService>();
    final availableKeys =
        _availableReportOptions(features).map((option) => option.key).toSet();
    Set<String> targetKeys;
    switch (presetKey) {
      case 'all':
        targetKeys = availableKeys;
        break;
      case 'sales':
        targetKeys = {
          'sales_report',
          'sales_summary',
          'order_details',
          'revenue_by_source',
          'revenue_by_branch',
          'item_wise_sales',
          'aggregator_summary',
          'aggregator_commission',
          'customer_summary',
        }.intersection(availableKeys);
        break;
      case 'finance':
        targetKeys = {
          'sales_summary',
          'profit_margin',
          'cash_flow',
          'balance_sheet',
          'expense_summary',
          'supplier_summary',
          'payroll_summary',
        }.intersection(availableKeys);
        break;
      case 'operations':
        targetKeys = {
          'inventory_stock',
          'profit_margin',
          'ck_transfers',
          'supplier_summary',
          'staff_summary',
        }.intersection(availableKeys);
        break;
      case 'clear':
      default:
        targetKeys = {};
        break;
    }
    setState(() {
      _selectedReportOptions = Set<String>.from(targetKeys);
      _error = null;
    });
  }

  void _toggleCategory(List<String> keysInCategory) {
    if (_actionsLocked) return;
    final allCategorySelected =
        keysInCategory.every(_selectedReportOptions.contains);
    setState(() {
      if (allCategorySelected) {
        _selectedReportOptions.removeAll(keysInCategory);
      } else {
        _selectedReportOptions.addAll(keysInCategory);
      }
      _error = null;
    });
  }

  String _dateRangeSubtitle(DateTimeRange range) {
    final days = range.end.difference(range.start).inDays + 1;
    final startStr = '${range.start.day}/${range.start.month}/${range.start.year}';
    final endStr = '${range.end.day}/${range.end.month}/${range.end.year}';
    if (days <= 1) return '$startStr (1 day)';
    return '$startStr – $endStr ($days days)';
  }

  @override
  Widget build(BuildContext context) {
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final colors = context.appColors;
    final features = context.watch<AppFeatureService>();
    final primary = colors.primary;
    final screenSize = MediaQuery.sizeOf(context);

    // Responsive breakpoints optimized for Mobile, Tablet, and Large Desktop screens
    final isWide = screenSize.width >= 960;
    final isMedium = screenSize.width >= 680 && screenSize.width < 960;
    final isCompact = screenSize.width < 680;
    final horizontalInset = isCompact ? 12.0 : (isWide ? 48.0 : 28.0);
    final verticalInset = isCompact ? 12.0 : 28.0;
    final horizontalPadding = isCompact ? 16.0 : (isWide ? 28.0 : 22.0);
    final headerTopPadding = isCompact ? 16.0 : 22.0;
    final footerBottomPadding = isCompact ? 16.0 : 22.0;
    final availableWidth = screenSize.width - (horizontalInset * 2);
    final availableHeight = screenSize.height - (verticalInset * 2);

    final dialogMaxWidth = isWide
        ? (availableWidth < 960.0 ? availableWidth : 960.0)
        : (isMedium
            ? (availableWidth < 760.0 ? availableWidth : 760.0)
            : (availableWidth < 560.0 ? availableWidth : 560.0));
    final dialogMaxHeight = availableHeight < 840.0 ? availableHeight : 840.0;

    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final branchLabel = branchFilter.selectedBranchId == null
        ? (branchIds.length > 1
            ? '${branchIds.length} Branches'
            : (branchIds.length == 1
                ? branchFilter.getBranchName(branchIds.first)
                : (userScope.isSuperAdmin
                    ? 'All Branches'
                    : 'No Branch Access')))
        : branchFilter.getBranchName(branchFilter.selectedBranchId!);
    final availableOptions = _availableReportOptions(features);
    final availableKeys = availableOptions.map((option) => option.key).toSet();
    final effectiveSelectedOptions =
        _selectedReportOptions.intersection(availableKeys);
    final allSelected = availableKeys.isNotEmpty &&
        availableKeys.every(effectiveSelectedOptions.contains);
    final effectiveRange = _effectiveDateRange;

    final exportQueue = context.watch<ReportExportQueueService>();
    final activeJob =
        _activeJobId == null ? null : exportQueue.job(_activeJobId!);
    ReportExportJob? visibleJob = activeJob;
    if (visibleJob == null && _activeJobId == null) {
      for (final job in exportQueue.jobs) {
        if (job.isActive || job.isCompleted || job.isFailed) {
          visibleJob = job;
          break;
        }
      }
    }
    final generationLocked = _isGenerating || (activeJob?.isActive ?? false);
    if (_activeJobId != null && activeJob == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _activeJobId = null);
      });
    }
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
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Export Report',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              'Generate accurate multi-branch financial and operations reports',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: _actionsLocked
                            ? null
                            : () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 20),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Branch & Date Info Chips
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.store, size: 14, color: primary),
                            const SizedBox(width: 6),
                            Text(
                              branchLabel,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 12,
                                color: primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: colors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colors.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.calendar_month,
                                size: 14, color: colors.textMuted),
                            const SizedBox(width: 6),
                            Text(
                              _dateRangeSubtitle(effectiveRange),
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 12,
                                color: colors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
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
                    const Text(
                      'Date Range',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _buildPresetChip('Today', 'today'),
                        _buildPresetChip('Yesterday', 'yesterday'),
                        _buildPresetChip('Last 7 Days', 'last_7_days'),
                        _buildPresetChip('This Week', 'this_week'),
                        _buildPresetChip('This Month', 'this_month'),
                        _buildPresetChip('Last Month', 'last_month'),
                        _buildPresetChip('Last 30 Days', 'last_30_days'),
                        _buildPresetChip('Custom', 'custom'),
                      ],
                    ),
                    if (_datePreset == 'custom')
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: OutlinedButton.icon(
                          onPressed: _actionsLocked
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

                    // Quick Presets Bar
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Report Sections',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${effectiveSelectedOptions.length} of ${availableOptions.length} selected',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                        // Quick Action Buttons
                        Wrap(
                          spacing: 6,
                          children: [
                            _buildQuickPresetButton(
                              label: 'Sales Audit',
                              onTap: () => _applyQuickPreset('sales'),
                            ),
                            _buildQuickPresetButton(
                              label: 'Financials',
                              onTap: () => _applyQuickPreset('finance'),
                            ),
                            _buildQuickPresetButton(
                              label: 'Operations',
                              onTap: () => _applyQuickPreset('operations'),
                            ),
                            TextButton.icon(
                              onPressed: _toggleAll,
                              icon: Icon(
                                allSelected ? Icons.deselect : Icons.select_all,
                                size: 15,
                              ),
                              label: Text(
                                allSelected ? 'Clear All' : 'Select All',
                                style: const TextStyle(fontSize: 12),
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: primary,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Categorized Checkbox List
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
                    else ...[
                      // Render Categories
                      ..._buildCategorizedSections(
                        availableOptions: availableOptions,
                        effectiveSelectedOptions: effectiveSelectedOptions,
                        dialogMaxWidth: dialogMaxWidth,
                      ),
                    ],
                    const SizedBox(height: 20),

                    // Format toggle
                    const Text(
                      'Export Format',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        _buildFormatToggle(
                          'PDF Document',
                          'pdf',
                          Icons.picture_as_pdf,
                          subtitle: 'Formatted print tables & visual KPIs',
                        ),
                        const SizedBox(width: 12),
                        _buildFormatToggle(
                          'Excel Workbook',
                          'excel',
                          Icons.table_chart,
                          subtitle: 'Multi-sheet spreadsheet with all raw data',
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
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
                  if (visibleJob != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _buildExportJobStatus(visibleJob.id),
                    ),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed:
                          (generationLocked || effectiveSelectedOptions.isEmpty)
                              ? null
                              : _generate,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: AppThemeColors.readableOn(primary),
                        disabledBackgroundColor:
                            context.appColors.surfaceSubtle,
                        disabledForegroundColor: context.appColors.textMuted,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      icon: _isGenerating
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                color: AppThemeColors.readableOn(primary),
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(Icons.download_rounded),
                      label: Text(
                        activeJob?.isActive == true
                            ? 'Export running...'
                            : _isGenerating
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

  Widget _buildQuickPresetButton({
    required String label,
    required VoidCallback onTap,
  }) {
    final colors = context.appColors;
    return OutlinedButton(
      onPressed: _actionsLocked ? null : onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.textPrimary,
        side: BorderSide(color: colors.border),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      child: Text(label, style: const TextStyle(fontSize: 11)),
    );
  }

  List<Widget> _buildCategorizedSections({
    required List<_ExportReportOption> availableOptions,
    required Set<String> effectiveSelectedOptions,
    required double dialogMaxWidth,
  }) {
    final colors = context.appColors;
    final primary = colors.primary;
    final optionsByKey = {
      for (final opt in availableOptions) opt.key: opt,
    };
    final handledKeys = <String>{};
    final categoryWidgets = <Widget>[];

    for (final entry in _categoryOptionKeys.entries) {
      final categoryTitle = entry.key;
      final categoryKeys = entry.value;
      final categoryOptions = categoryKeys
          .where(optionsByKey.containsKey)
          .map((k) => optionsByKey[k]!)
          .toList();

      if (categoryOptions.isEmpty) continue;
      handledKeys.addAll(categoryOptions.map((o) => o.key));

      final selectedInCategory = categoryOptions
          .where((o) => effectiveSelectedOptions.contains(o.key))
          .length;
      final allInCategorySelected =
          selectedInCategory == categoryOptions.length;
      final icon = _categoryIcons[categoryTitle] ?? Icons.folder_outlined;

      categoryWidgets.add(
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border.withValues(alpha: 0.7)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Category Header
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
                child: Row(
                  children: [
                    Icon(icon, size: 16, color: primary),
                    const SizedBox(width: 8),
                    Text(
                      categoryTitle,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: selectedInCategory > 0
                            ? primary.withValues(alpha: 0.12)
                            : colors.surface,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '$selectedInCategory/${categoryOptions.length}',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: selectedInCategory > 0
                              ? primary
                              : colors.textMuted,
                        ),
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => _toggleCategory(
                          categoryOptions.map((o) => o.key).toList()),
                      style: TextButton.styleFrom(
                        foregroundColor: primary,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        allInCategorySelected ? 'Deselect' : 'Select all',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              // Options inside category (2-column on wider screens, 1-column on narrow)
              Padding(
                padding: const EdgeInsets.all(8),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final useTwoCols = constraints.maxWidth >= 520;
                    final itemWidth = useTwoCols
                        ? (constraints.maxWidth - 8) / 2
                        : constraints.maxWidth;

                    return Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: categoryOptions.map((option) {
                        return SizedBox(
                          width: itemWidth,
                          child: _buildReportOptionCheckbox(
                            key: option.key,
                            label: option.label,
                            desc: option.desc,
                            icon: option.icon,
                            isSelected:
                                effectiveSelectedOptions.contains(option.key),
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Handle any orphaned options
    final remainingOptions = availableOptions
        .where((opt) => !handledKeys.contains(opt.key))
        .toList();
    if (remainingOptions.isNotEmpty) {
      categoryWidgets.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final useTwoCols = constraints.maxWidth >= 520;
              final itemWidth = useTwoCols
                  ? (constraints.maxWidth - 8) / 2
                  : constraints.maxWidth;

              return Wrap(
                spacing: 8,
                runSpacing: 6,
                children: remainingOptions.map((option) {
                  return SizedBox(
                    width: itemWidth,
                    child: _buildReportOptionCheckbox(
                      key: option.key,
                      label: option.label,
                      desc: option.desc,
                      icon: option.icon,
                      isSelected: effectiveSelectedOptions.contains(option.key),
                    ),
                  );
                }).toList(),
              );
            },
          ),
        ),
      );
    }

    return categoryWidgets;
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
          if (_actionsLocked) return;
          setState(() {
            if (isSelected) {
              _selectedReportOptions.remove(key);
            } else {
              _selectedReportOptions.add(key);
            }
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? primary.withValues(alpha: 0.07)
                : colors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected
                  ? primary.withValues(alpha: 0.4)
                  : colors.border.withValues(alpha: 0.6),
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: Checkbox(
                  value: isSelected,
                  onChanged: (_) {
                    if (_actionsLocked) return;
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
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: isSelected
                      ? primary.withValues(alpha: 0.12)
                      : colors.surfaceSubtle,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(icon,
                    size: 16, color: isSelected ? primary : colors.textMuted),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: isSelected ? primary : colors.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      desc,
                      style: TextStyle(fontSize: 11, color: colors.textMuted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExportJobMessage({
    required IconData icon,
    required Color iconColor,
    required Color backgroundColor,
    required Color borderColor,
    required String message,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        children: [
          Icon(icon, color: iconColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 8),
            TextButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ],
      ),
    );
  }

  Widget _buildExportJobStatus(String jobId) {
    final colors = context.appColors;
    final queue = context.watch<ReportExportQueueService>();
    final job = queue.job(jobId);
    if (job == null) {
      return _buildExportJobMessage(
        icon: Icons.info_outline,
        iconColor: colors.info,
        backgroundColor: colors.info.withValues(alpha: 0.08),
        borderColor: colors.info.withValues(alpha: 0.25),
        message: 'Export status is no longer available.',
        actionLabel: 'Start Over',
        onAction: () => setState(() => _activeJobId = null),
      );
    }

    final failed = job.isFailed;
    final completed = job.isCompleted;
    final active = job.isActive;
    final downloading =
        job.downloadStatus == ReportExportDownloadStatus.downloading;
    final downloaded =
        job.downloadStatus == ReportExportDownloadStatus.downloaded;
    final downloadFailed =
        job.downloadStatus == ReportExportDownloadStatus.failed;
    final statusMessage = failed
        ? (job.errorMessage ??
            'Report failed. Retry with fewer sections or a shorter date range.')
        : completed
            ? (downloadFailed
                ? (job.downloadErrorMessage ??
                    'Report is ready, but the download could not start. Try Download again.')
                : downloaded
                    ? '${job.artifact?.fileName ?? 'Report'} downloaded. You can download it again or clear it.'
                    : '${job.artifact?.fileName ?? 'Report'} is ready. Download before closing this app tab.')
            : job.progressLabel;

    void clearActiveIfNeeded() {
      if (_activeJobId == job.id) {
        setState(() => _activeJobId = null);
      }
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: failed
            ? colors.danger.withValues(alpha: 0.08)
            : completed
                ? colors.success.withValues(alpha: 0.08)
                : colors.info.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: failed
              ? colors.danger.withValues(alpha: 0.28)
              : completed
                  ? colors.success.withValues(alpha: 0.28)
                  : colors.info.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (completed)
                Icon(
                  downloadFailed
                      ? Icons.error_outline
                      : downloaded
                          ? Icons.download_done_rounded
                          : Icons.check_circle,
                  color: downloadFailed ? colors.danger : colors.success,
                )
              else if (failed)
                Icon(Icons.error_outline, color: colors.danger)
              else
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  statusMessage,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          if (active) ...[
            const SizedBox(height: 6),
            Text(
              'Local background export continues only while this app tab stays open.',
              style: TextStyle(
                color: colors.textMuted,
                fontWeight: FontWeight.w600,
                fontSize: 11,
              ),
            ),
          ],
          if (active) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () {
                  queue.minimize(job.id);
                  Navigator.of(context).pop();
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('Minimize'),
              ),
            ),
          ],
          if (completed) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed:
                        downloading ? null : () => queue.download(job.id),
                    icon: downloading
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_rounded, size: 16),
                    label: Text(downloaded
                        ? 'Download Again'
                        : downloadFailed
                            ? 'Try Download'
                            : downloading
                                ? 'Downloading'
                                : 'Download'),
                  ),
                  TextButton(
                    onPressed: () {
                      if (downloaded) {
                        queue.clearDownloaded(job.id);
                      } else {
                        queue.dismiss(job.id);
                      }
                      clearActiveIfNeeded();
                    },
                    child: Text(downloaded ? 'Clear' : 'Dismiss'),
                  ),
                ],
              ),
            ),
          ],
          if (failed) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  TextButton(
                    onPressed: () => queue.retry(job.id),
                    child: const Text('Retry'),
                  ),
                  TextButton(
                    onPressed: () {
                      queue.dismiss(job.id);
                      clearActiveIfNeeded();
                    },
                    child: const Text('Start Over'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPresetChip(String label, String value) {
    final selected = _datePreset == value;
    final colors = context.appColors;
    final primary = colors.primary;
    return GestureDetector(
      onTap: _actionsLocked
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

  Widget _buildFormatToggle(
    String label,
    String value,
    IconData icon, {
    String? subtitle,
  }) {
    final selected = _format == value;
    final colors = context.appColors;
    final primary = colors.primary;
    return Expanded(
      child: GestureDetector(
        onTap: _actionsLocked ? null : () => setState(() => _format = value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? primary.withValues(alpha: 0.12)
                : colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? primary : colors.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: selected ? primary : colors.surface,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: selected ? Colors.white : colors.textMuted,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: selected ? primary : colors.textPrimary,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.textMuted,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              if (selected)
                Icon(Icons.check_circle, size: 18, color: primary),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtDate(DateTime d) => '${d.day}/${d.month}/${d.year}';

  Future<void> _generate() async {
    if (_generateLocked) return;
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
    if (effectiveRange.end.difference(effectiveRange.start).inDays + 1 > 366) {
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

      final job = context.read<ReportExportQueueService>().startExport(
            ReportExportRequest(
              dateRange: effectiveRange,
              format: _format,
              selectedSections: sectionsToExport,
              branchIds: branchIds,
              branchFilter: branchFilter,
              userScope: userScope,
              orderTypeFilter: widget.orderTypeFilter,
              statusFilter: widget.statusFilter,
              selectedReportCount: selectedOptions.length,
            ),
          );
      if (!mounted) return;
      setState(() {
        _activeJobId = job.id;
        _isGenerating = false;
      });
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
