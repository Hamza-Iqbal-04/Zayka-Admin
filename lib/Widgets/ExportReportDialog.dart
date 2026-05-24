// lib/Widgets/ExportReportDialog.dart
// Export Report Dialog — Multi-select checkboxes for data sections, date range, format

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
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
  String? _activeJobId;
  String? _activeJobOperationId;

  static final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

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

  bool get _hasActiveBackgroundJob => _activeJobId != null;

  bool get _actionsLocked => _isGenerating;

  bool get _generateLocked => _isGenerating || _hasActiveBackgroundJob;

  bool _shouldUseBackgroundExport({
    required int rangeDays,
    required Set<String> sectionKeys,
    required int selectedOptionCount,
    required int availableOptionCount,
    required bool salesBundleOnly,
  }) {
    final selectedAll =
        availableOptionCount > 0 && selectedOptionCount >= availableOptionCount;
    if (salesBundleOnly && rangeDays <= 31) {
      return false;
    }
    return rangeDays > 7 || sectionKeys.length > 6 || selectedAll;
  }

  String _newExportOperationId() =>
      'report_${DateTime.now().millisecondsSinceEpoch}_${_format}_$_datePreset';

  Stream<DocumentSnapshot<Map<String, dynamic>>> _jobStream(String jobId) {
    return FirebaseFirestore.instance
        .collection('report_export_jobs')
        .doc(jobId)
        .snapshots();
  }

  Future<void> _downloadJob(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      setState(() =>
          _error = 'Report download link is invalid. Regenerate the report.');
      return;
    }
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      setState(() => _error =
          'Could not open the download link. Regenerate the report and try again.');
    }
  }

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
                        onPressed: _actionsLocked
                            ? null
                            : () => Navigator.pop(context),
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
                  if (_activeJobId != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _buildExportJobStatus(_activeJobId!),
                    ),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed:
                          (_generateLocked || effectiveSelectedOptions.isEmpty)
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
                        _hasActiveBackgroundJob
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
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _jobStream(jobId),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildExportJobMessage(
            icon: Icons.error_outline,
            iconColor: colors.danger,
            backgroundColor: colors.danger.withValues(alpha: 0.08),
            borderColor: colors.danger.withValues(alpha: 0.28),
            message:
                'Export status could not refresh. Check your connection and retry.',
            actionLabel: 'Retry',
            onAction: () => setState(() {
              _activeJobId = null;
              _activeJobOperationId = null;
            }),
          );
        }
        final data = snapshot.data?.data() ?? const <String, dynamic>{};
        final status = (data['status'] ?? 'queued').toString();
        final label =
            (data['progressLabel'] ?? 'Preparing export...').toString();
        final downloadUrl = (data['downloadUrl'] ?? '').toString();
        final missingDownload = status == 'completed' && downloadUrl.isEmpty;
        final failed = status == 'failed' || missingDownload;
        final completed = status == 'completed' && downloadUrl.isNotEmpty;
        final takingLong = _activeJobOperationId != null &&
            status != 'completed' &&
            status != 'failed';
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
          child: Row(
            children: [
              if (completed)
                Icon(Icons.check_circle, color: colors.success)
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
                  failed
                      ? (missingDownload
                          ? 'Report completed, but the download link is missing. Regenerate the export.'
                          : (data['errorMessage'] ??
                                  'Report failed. Retry with fewer sections or a shorter date range.')
                              .toString())
                      : completed
                          ? 'Report ready to download.'
                          : takingLong
                              ? '$label This can take a few minutes for long ranges.'
                              : label,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
              if (completed) ...[
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () => _downloadJob(downloadUrl),
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: const Text('Download'),
                ),
              ],
              if (failed) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => setState(() {
                    _activeJobId = null;
                    _activeJobOperationId = null;
                  }),
                  child: const Text('Retry'),
                ),
              ],
            ],
          ),
        );
      },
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

  Widget _buildFormatToggle(String label, String value, IconData icon) {
    final selected = _format == value;
    final colors = context.appColors;
    final primary = colors.primary;
    return Expanded(
      child: GestureDetector(
        onTap: _actionsLocked ? null : () => setState(() => _format = value),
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

      final useBackground = _shouldUseBackgroundExport(
        rangeDays: rangeDays,
        sectionKeys: sectionsToExport,
        selectedOptionCount: selectedOptions.length,
        availableOptionCount: availableKeys.length,
        salesBundleOnly: selectedOptions.length == 1 &&
            selectedOptions.contains('sales_report'),
      );

      if (useBackground) {
        final operationId = _activeJobOperationId ?? _newExportOperationId();
        final callable = _functions.httpsCallable('reportStartExportJob');
        final response = await callable.call({
          'operationId': operationId,
          'format': _format,
          'sectionKeys': sectionsToExport.toList()..sort(),
          'branchIds': branchIds,
          'dateRange': {
            'start': effectiveRange.start.toIso8601String(),
            'end': effectiveRange.end.toIso8601String(),
          },
          'orderTypeFilter': widget.orderTypeFilter,
          'statusFilter': widget.statusFilter,
        });
        final data =
            Map<String, dynamic>.from(response.data as Map<dynamic, dynamic>);
        final jobId = (data['jobId'] ?? '').toString();
        if (jobId.isEmpty) {
          throw StateError('Report job could not be created.');
        }
        if (!mounted) return;
        setState(() {
          _activeJobId = jobId;
          _activeJobOperationId = operationId;
          _isGenerating = false;
        });
        return;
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
    if (error is FirebaseFunctionsException) {
      final reason = error.details is Map
          ? (error.details as Map)['reason']?.toString()
          : null;
      if (reason == 'report_sections_disabled' ||
          reason == 'reports_disabled') {
        return 'These report sections are not enabled for this tier.';
      }
      if (reason == 'report_export_queue_failed') {
        return 'Report export could not start. Please retry.';
      }
      if (error.code == 'permission-denied') {
        return 'You do not have permission to export this report.';
      }
      if (error.code == 'unavailable' || error.code == 'deadline-exceeded') {
        return 'Report export is unavailable right now. Check your connection and try again.';
      }
      if ((error.message ?? '').trim().isNotEmpty) {
        return error.message!;
      }
    }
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
