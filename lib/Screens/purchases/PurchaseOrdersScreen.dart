import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/display_name_formatter.dart';
import '../../main.dart';
import '../../services/inventory/purchase_order_service.dart';
import '../../services/inventory/purchase_order_email_service.dart';
import '../../services/inventory/purchase_order_export_service.dart';
import 'CreatePurchaseOrderScreen.dart';
import 'ReceivePurchaseOrderScreen.dart';
import 'SuppliersScreen.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/inventory/purchase_order.dart';
import '../../services/inventory/single_purchase_order_pdf_service.dart';
import 'components/purchase_order_email_dialog.dart';
import 'components/purchase_order_table.dart';
import 'components/supplier_email_dialog.dart';
import 'components/supplier_quick_grid.dart';
import 'components/purchase_order_filters.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/industry_context_service.dart';
import '../../utils/responsive_helper.dart';

class PurchaseOrdersScreen extends StatefulWidget {
  const PurchaseOrdersScreen({super.key});

  @override
  State<PurchaseOrdersScreen> createState() => _PurchaseOrdersScreenState();
}

class _PurchaseOrdersScreenState extends State<PurchaseOrdersScreen> {
  late final PurchaseOrderService _service;
  late final PurchaseOrderEmailService _emailService;
  bool _servicesInitialized = false;
  PurchaseFilterSelection _filters = const PurchaseFilterSelection.all();
  // bool _isImportingSuppliers = false;
  List<PurchaseOrder> _latestPurchaseOrders = const [];
  final Set<String> _busyRequestIds = <String>{};
  bool _isDuplicating = false;
  bool _isDeleting = false;

  Stream<List<Supplier>>? _suppliersStream;
  String _suppliersStreamKey = '';
  Stream<List<PurchaseOrder>>? _requestsStream;
  String _requestsStreamKey = '';
  Stream<List<PurchaseOrder>>? _ordersStream;
  String _ordersStreamKey = '';
  Stream<List<PurchaseOrderEmailRequest>>? _sentEmailsStream;

  String _branchKey(List<String> branchIds) {
    final sorted = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return sorted.join('|');
  }

  Stream<List<Supplier>> _suppliersStreamFor(List<String> branchIds) {
    final key = _branchKey(branchIds);
    if (_suppliersStream == null || _suppliersStreamKey != key) {
      _suppliersStreamKey = key;
      _suppliersStream = _service.streamSuppliers(branchIds, isActive: true);
    }
    return _suppliersStream!;
  }

  Stream<List<PurchaseOrder>> _requestsStreamFor(List<String> branchIds) {
    final key = _branchKey(branchIds);
    if (_requestsStream == null || _requestsStreamKey != key) {
      _requestsStreamKey = key;
      _requestsStream = _service.streamPurchaseRequests(branchIds);
    }
    return _requestsStream!;
  }

  Stream<List<PurchaseOrder>> _ordersStreamFor(List<String> branchIds) {
    final key = _branchKey(branchIds);
    if (_ordersStream == null || _ordersStreamKey != key) {
      _ordersStreamKey = key;
      _ordersStream = _service.streamPurchaseOrders(branchIds);
    }
    return _ordersStream!;
  }

  Stream<List<PurchaseOrderEmailRequest>> _sentEmailsStreamFor() {
    _sentEmailsStream ??= _emailService.streamEmailRequests(
      status: PurchaseOrderEmailService.statusSent,
    );
    return _sentEmailsStream!;
  }

  String _friendlyError(Object error, String fallback) {
    final raw = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    if (raw.isEmpty ||
        raw.contains('cloud_firestore') ||
        raw.contains('package:') ||
        raw.contains('permission-denied')) {
      return fallback;
    }
    return raw;
  }

  UserScopeService get userScope =>
      Provider.of<UserScopeService>(context, listen: false);
  String? _drawerSupplierId;
  String _drawerSupplierName = '';
  String _drawerSupplierEmail = '';
  PurchaseOrder? _editingPo;
  int _drawerSessionKey = 0;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  bool get _canApproveProcurement {
    final scope = userScope;
    final role =
        scope.role.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
    return scope.isSuperAdmin ||
        scope.isDevAdmin ||
        role == 'admin' ||
        role == 'branch_admin' ||
        role == 'branchadmin';
  }

  bool get _canCreatePurchaseOrder =>
      _canApproveProcurement || userScope.can(Permissions.canMakePurchaseOrder);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_servicesInitialized) {
      _servicesInitialized = true;
      _service = Provider.of<PurchaseOrderService>(context, listen: false);
      _emailService =
          Provider.of<PurchaseOrderEmailService>(context, listen: false);
    }
  }

  void _showSnackBar(String message, {Color backgroundColor = Colors.red}) {
    if (!mounted) return;
    if (backgroundColor == Colors.red) {
      showAppErrorDialog(context, Exception(message));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  bool _isDrawerReadOnly = false;

  void _openPurchaseDrawer({Supplier? supplier, PurchaseOrder? editingPo}) {
    if (editingPo != null) {
      if (editingPo.status == 'received') {
        showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: context.appColors.surface,
            title: Text('Read-Only Order', style: TextStyle(color: context.appColors.textPrimary)),
            content: Text(
              'This PO was fully received. Editing line items will not update inventory.\n\nTo adjust stock, use Waste Entry or Quick Stock In. You may only edit notes or dates.',
              style: TextStyle(color: context.appColors.textSecondary),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Edit Notes Only'),
              ),
            ],
          ),
        ).then((proceed) {
          if (!mounted) return;
          if (proceed == true) {
            _proceedOpenDrawer(supplier: supplier, editingPo: editingPo, isReadOnly: true);
          }
        });
        return;
      } else if (editingPo.status == 'partial') {
        showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: context.appColors.surface,
            title: Text('Partial Order Warning', style: TextStyle(color: context.appColors.textPrimary)),
            content: Text(
              'This PO is partially received. Editing line items may cause inconsistencies. Any changes you save will NOT retroactively update inventory.',
              style: TextStyle(color: context.appColors.textSecondary),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.orange, foregroundColor: Colors.white),
                child: const Text('Proceed'),
              ),
            ],
          ),
        ).then((proceed) {
          if (!mounted) return;
          if (proceed == true) {
            _proceedOpenDrawer(supplier: supplier, editingPo: editingPo, isReadOnly: false);
          }
        });
        return;
      }
    }
    _proceedOpenDrawer(supplier: supplier, editingPo: editingPo, isReadOnly: false);
  }

  void _proceedOpenDrawer({Supplier? supplier, PurchaseOrder? editingPo, bool isReadOnly = false}) {
    setState(() {
      _isDrawerReadOnly = isReadOnly;
      if (editingPo != null) {
        _drawerSupplierId = editingPo.supplierId;
        _drawerSupplierName = editingPo.supplierName;
        _drawerSupplierEmail = '';
        _editingPo = editingPo;
      } else {
        _drawerSupplierId = supplier?.id;
        _drawerSupplierName = supplier?.companyName ?? '';
        _drawerSupplierEmail = supplier?.email ?? '';
        _editingPo = null;
      }
      _drawerSessionKey++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scaffoldKey.currentState?.openEndDrawer();
    });
  }

  List<PurchaseOrder> _applyOrderFilters(
      List<PurchaseOrder> orders, String query) {
    final search = query.trim().toLowerCase();
    return orders.where((order) {
      if (order.status == 'deleted') return false;

      final searchHaystack = [
        order.poNumber,
        order.supplierName,
        order.supplierId,
        order.status,
        order.notes,
        order.createdBy,
        order.requestedBy,
        order.approvedBy,
        order.rejectedBy,
        ...order.lineItems.map((item) => item.ingredientName),
      ].map((v) => v.toLowerCase()).join(' ');

      if (search.isNotEmpty && !searchHaystack.contains(search)) {
        return false;
      }
      if (_filters.status != 'all' && order.status != _filters.status) {
        return false;
      }
      if ((_filters.supplierId ?? '').isNotEmpty &&
          order.supplierId != _filters.supplierId) {
        return false;
      }

      if (_filters.dateRange != null) {
        final orderDate = order.orderDate;
        final start = DateTime(_filters.dateRange!.start.year,
            _filters.dateRange!.start.month, _filters.dateRange!.start.day);
        final end = DateTime(
            _filters.dateRange!.end.year,
            _filters.dateRange!.end.month,
            _filters.dateRange!.end.day,
            23,
            59,
            59,
            999);
        if (orderDate.isBefore(start) || orderDate.isAfter(end)) return false;
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final scopedBranchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final branchIds = scopedBranchIds.isNotEmpty
        ? scopedBranchIds
        : (userScope.isSuperAdmin
            ? branchFilter.branchNames.keys.toList()
            : scopedBranchIds);
    final searchService = context.watch<GlobalSearchService>();
    final actionService = context.watch<ScreenActionService>();
    final currentSearchQuery = searchService.query.trim().toLowerCase();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isPhone = screenWidth < 600;
    final drawerWidth = screenWidth < 900
        ? screenWidth * 0.96
        : (screenWidth * 0.62).clamp(640.0, 900.0);

    // Handle AppBar actions
    if (actionService.pendingAction == ScreenAction.newPurchaseOrder) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (actionService.pendingAction == ScreenAction.newPurchaseOrder) {
          actionService.clearAction();
          _openPurchaseDrawer();
        }
      });
    }

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.transparent,
      endDrawer: Drawer(
        width: drawerWidth,
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 18,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            border: Border(left: BorderSide(color: colors.border)),
          ),
          child: CreatePurchaseOrderScreen(
            key: ValueKey(_drawerSessionKey),
            isDrawer: true,
            isReadOnly: _isDrawerReadOnly,
            initialSupplierId: _drawerSupplierId,
            initialSupplierName: _drawerSupplierName,
            initialSupplierEmail: _drawerSupplierEmail,
            editingPo: _editingPo?.toMap(), // Mapping back for compatibility
            createAsRequest: !_canCreatePurchaseOrder,
          ),
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                isPhone ? 16 : 24,
                isPhone ? 16 : 24,
                isPhone ? 16 : 24,
                isPhone ? 28 : 24,
              ),
              children: [
                _buildSectionHeader('Active ${context.watch<IndustryContextService>().strings.supplier}s',
                    trail: _ViewAllButton(onTap: () {
                  _openSuppliersTab();
                })),
                const SizedBox(height: 16),
                _buildSuppliersGrid(branchIds, currentSearchQuery),
                const SizedBox(height: 40),
                _buildSectionHeader('Purchase Requests',
                    trail: _RequestModeChip(
                        canCreatePurchaseOrder: _canCreatePurchaseOrder)),
                const SizedBox(height: 16),
                _buildRequestsPanel(branchIds, currentSearchQuery),
                const SizedBox(height: 40),
                _buildHistoryHeader(theme),
                const SizedBox(height: 16),
                _buildOrdersTable(branchIds, currentSearchQuery),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openSuppliersTab({
    String initialSearchQuery = '',
    String? initialExpandedSupplierId,
  }) {
    final nav = AppTabNavigationScope.maybeRead(context);
    if (nav != null) {
      final cleanQuery = initialSearchQuery.trim();
      if (cleanQuery.isNotEmpty ||
          (initialExpandedSupplierId != null &&
              initialExpandedSupplierId.isNotEmpty)) {
        context.read<ScreenActionService>().setPendingSupplierFocus(
              searchQuery: cleanQuery,
              expandedSupplierId: initialExpandedSupplierId,
            );
      }
      nav(AppTab.suppliers);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SuppliersScreen(
          initialSearchQuery: initialSearchQuery,
          initialExpandedSupplierId: initialExpandedSupplierId,
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title, {Widget? trail}) {
    final theme = Theme.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: theme.textTheme.bodyLarge?.color,
            ),
          ),
        ),
        if (trail != null) ...[
          const SizedBox(width: 12),
          trail,
        ],
      ],
    );
  }

  Widget _buildHistoryActions(ThemeData theme) {
    final colors = context.appColors;
    final primary = colors.primary;
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 10,
      children: [
        PurchaseOrderFilters(
          selection: _filters,
          supplierOptions: _buildSupplierFilterOptions(_latestPurchaseOrders),
          onFilterChanged: (newFilters) =>
              setState(() => _filters = newFilters),
        ),
        ElevatedButton.icon(
          onPressed: _openExportOptionsDialog,
          icon: const Icon(Icons.file_download_outlined, size: 18),
          label: const Text('Export'),
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.surface,
            foregroundColor: primary,
            side: BorderSide(color: primary.withValues(alpha: 0.4), width: 1),
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ],
    );
  }

  Future<void> _duplicatePO(PurchaseOrder po) async {
    if (_isDuplicating) return;
    _isDuplicating = true;
    try {
      final newId = await _service.duplicateAsDraft(
        po.id,
        userId: userScope.userIdentifier,
        userName: DisplayNameFormatter.preferName(
          displayName: userScope.displayName,
          email: userScope.userEmail,
        ),
      );
      _showSnackBar('Purchase Order duplicated as draft', backgroundColor: Colors.green);
      final duplicatedPo = await _service.getPurchaseOrder(newId);
      if (mounted && duplicatedPo != null) {
        _openPurchaseDrawer(editingPo: duplicatedPo);
      }
    } catch (e) {
      _showSnackBar(_friendlyError(e, 'Could not duplicate purchase order.'));
    } finally {
      _isDuplicating = false;
    }
  }

  Widget _buildHistoryHeader(ThemeData theme) {
    final colors = context.appColors;
    final title = Text(
      '${context.watch<IndustryContextService>().strings.purchaseOrder} History',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.bold,
        color: colors.textPrimary,
      ),
    );
    final actions = _buildHistoryActions(theme);

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 760) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title,
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: actions,
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: title),
            const SizedBox(width: 16),
            Flexible(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: actions,
              ),
            ),
          ],
        );
      },
    );
  }

  bool _matchesSupplierSearch(Supplier supplier, String query) {
    if (query.isEmpty) return true;
    final haystack = [
      supplier.companyName,
      supplier.contactPerson,
      supplier.phone,
      supplier.email,
      supplier.paymentTerms,
      supplier.supplierCategories.join(' '),
    ].map((value) => value.toLowerCase()).join(' ');
    return haystack.contains(query);
  }

  bool _matchesRequestSearch(PurchaseOrder request, String query) {
    if (query.isEmpty) return true;
    final haystack = [
      request.poNumber,
      request.supplierName,
      request.status,
      request.createdBy,
      request.requestedBy,
      request.notes,
      ...request.lineItems.map((item) => item.ingredientName),
    ].map((value) => value.toLowerCase()).join(' ');
    return haystack.contains(query);
  }

  _RequestVendorSummary _requestVendorSummary(PurchaseOrder request) {
    final vendorIds = <String>{};
    var warningCount = 0;
    var bestPriceSavings = 0.0;
    for (final line in request.lineItems) {
      if (line.supplierId.trim().isNotEmpty) vendorIds.add(line.supplierId);
      if (line.priceWarning.trim().isNotEmpty ||
          line.supplierId.trim().isEmpty) {
        warningCount++;
      }

      double? cheapestValidUnitPrice;
      for (final option in line.comparisonOptions) {
        final warning = (option['warning'] ?? '').toString();
        if (warning.isNotEmpty) continue;
        final price = (option['pricePerPurchaseUnit'] as num?)?.toDouble() ??
            (option['quotedUnitCost'] as num?)?.toDouble() ??
            (option['unitCost'] as num?)?.toDouble();
        if (price == null || price < 0) continue;
        cheapestValidUnitPrice = cheapestValidUnitPrice == null
            ? price
            : (price < cheapestValidUnitPrice ? price : cheapestValidUnitPrice);
      }

      final selectedUnitPrice =
          line.quotedUnitCost > 0 ? line.quotedUnitCost : line.unitCost;
      if (cheapestValidUnitPrice != null &&
          selectedUnitPrice > cheapestValidUnitPrice) {
        bestPriceSavings +=
            (selectedUnitPrice - cheapestValidUnitPrice) * line.orderedQty;
      }
    }

    var vendorCount = vendorIds.length;
    if (vendorCount == 0 &&
        request.supplierId.isNotEmpty &&
        request.supplierId != 'multiple_vendors') {
      vendorCount = 1;
    }
    return _RequestVendorSummary(
      vendorCount: vendorCount,
      warningCount: warningCount,
      bestPriceSavings: bestPriceSavings,
    );
  }

  Widget _requestSummaryChip({
    required IconData icon,
    required String label,
    required Color color,
  }) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuppliersGrid(List<String> branchIds, String searchQuery) {
    if (branchIds.isEmpty) return const SizedBox.shrink();
    return StreamBuilder<List<Supplier>>(
      stream: _suppliersStreamFor(branchIds),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildNoBranchState('Could not load suppliers right now.');
        }
        if (!snapshot.hasData) {
          return const QoreShimmer(
            child: Row(
              children: [
                Expanded(child: QoreSkeletonBox(height: 150, radius: 18)),
                SizedBox(width: 16),
                Expanded(child: QoreSkeletonBox(height: 150, radius: 18)),
                SizedBox(width: 16),
                Expanded(child: QoreSkeletonBox(height: 150, radius: 18)),
              ],
            ),
          );
        }
        final suppliers = snapshot.data!
            .where((supplier) => _matchesSupplierSearch(supplier, searchQuery))
            .toList();
        return SupplierQuickGrid(
          suppliers: suppliers,
          createLabel: _canCreatePurchaseOrder ? 'Order' : 'Request',
          onCreatePO: (s) => _openPurchaseDrawer(supplier: s),
          onViewSupplier: (s) =>
              _openSuppliersTab(initialSearchQuery: s.companyName),
          onPriceList: (s) => _openSuppliersTab(
            initialSearchQuery: s.companyName,
            initialExpandedSupplierId: s.id,
          ),
          onCall: (s) => _launchSupplierCall(s.phone),
          onEmail: _openSupplierEmailDialog,
        );
      },
    );
  }

  Widget _buildRequestsPanel(List<String> branchIds, String searchQuery) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    if (branchIds.isEmpty) {
      return _buildNoBranchState('Please select a branch to view requests.');
    }
    return StreamBuilder<List<PurchaseOrder>>(
      stream: _requestsStreamFor(branchIds),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildNoBranchState('Could not load purchase requests.');
        }
        if (!snapshot.hasData) {
          return const QoreShimmer(
            child: QoreSkeletonBox(height: 110, radius: 16),
          );
        }
        final requests = snapshot.data!
            .where((request) => _matchesRequestSearch(request, searchQuery))
            .toList();
        if (requests.isEmpty) {
          return Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              children: [
                Icon(Icons.task_alt, color: colors.success),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'No pending purchase requests.',
                    style: TextStyle(color: colors.textMuted),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _openPurchaseDrawer(),
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(_canCreatePurchaseOrder
                      ? 'Create Purchase Order'
                      : 'Create Request'),
                ),
              ],
            ),
          );
        }

        return Column(
          children: requests.map((request) {
            final summary = _requestVendorSummary(request);
            final requestedBy = DisplayNameFormatter.fromEmailOrName(
              request.createdBy.isEmpty
                  ? request.requestedBy
                  : request.createdBy,
              fallback: 'Staff',
            );
            final vendorLabel = summary.vendorCount > 1
                ? '${summary.vendorCount} vendors'
                : request.supplierName;
            final chips = Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _requestSummaryChip(
                  icon: Icons.payments_outlined,
                  label: 'Est. ${CurrencyFormatter.format(request.totalAmount)}',
                  color: colors.primary,
                ),
                _requestSummaryChip(
                  icon: Icons.storefront_outlined,
                  label: '${summary.vendorCount} vendor(s)',
                  color: colors.info,
                ),
                if (summary.bestPriceSavings > 0.01)
                  _requestSummaryChip(
                    icon: Icons.savings_outlined,
                    label:
                        'Savings ${CurrencyFormatter.format(summary.bestPriceSavings)}',
                    color: colors.success,
                  ),
                if (summary.warningCount > 0)
                  _requestSummaryChip(
                    icon: Icons.warning_amber_rounded,
                    label: '${summary.warningCount} warning(s)',
                    color: colors.warning,
                  ),
              ],
            );
            final title = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${request.poNumber} • $vendorLabel',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: colors.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Text(
                  '${request.itemsCount} item(s) • ${requestedBy.isEmpty ? 'Staff' : requestedBy}',
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.textMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                chips,
              ],
            );
            final actions = _canApproveProcurement
                ? Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton(
                        onPressed: () => _rejectRequest(request),
                        child: const Text('Reject',
                            style: TextStyle(color: Colors.red)),
                      ),
                      ElevatedButton.icon(
                        onPressed: () => _approveRequest(request),
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('Approve'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: colors.success,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ],
                  )
                : _StatusPill(
                    status: request.status, color: request.statusColor);

            return Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _showPurchaseRequestDetails(request),
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: colors.border),
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final leading = Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color:
                              theme.colorScheme.primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(Icons.assignment_outlined,
                            color: theme.colorScheme.primary),
                      );
                      if (constraints.maxWidth < 720) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                leading,
                                const SizedBox(width: 12),
                                Expanded(child: title),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Align(
                              alignment: Alignment.centerRight,
                              child: actions,
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          leading,
                          const SizedBox(width: 14),
                          Expanded(child: title),
                          const SizedBox(width: 12),
                          actions,
                        ],
                      );
                    },
                  ),
                ),
              ),
            );
          }).toList(),
        );
      },
    );
  }

  Future<void> _showPurchaseRequestDetails(PurchaseOrder request) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final colors = dialogContext.appColors;
        final summary = _requestVendorSummary(request);
        final requestedBy = DisplayNameFormatter.fromEmailOrName(
          request.requestedBy.isNotEmpty
              ? request.requestedBy
              : request.createdBy,
          fallback: 'Staff',
        );
        return Dialog(
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ConstrainedBox(
            constraints: ResponsiveHelper.dialogConstraints(
              dialogContext,
              maxWidth: 900,
              maxHeight: 740,
              insetPadding:
                  const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 20, 14, 12),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(Icons.assignment_outlined,
                            color: colors.primary),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              request.poNumber,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: 20,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            Text(
                              'Purchase request from $requestedBy',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: colors.border),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          _requestSummaryChip(
                            icon: Icons.info_outline,
                            label: _prettyStatus(request.status),
                            color: request.statusColor,
                          ),
                          _requestSummaryChip(
                            icon: Icons.payments_outlined,
                            label:
                                'Est. ${CurrencyFormatter.format(request.totalAmount)}',
                            color: colors.primary,
                          ),
                          _requestSummaryChip(
                            icon: Icons.storefront_outlined,
                            label: '${summary.vendorCount} vendor(s)',
                            color: colors.info,
                          ),
                          if (summary.warningCount > 0)
                            _requestSummaryChip(
                              icon: Icons.warning_amber_rounded,
                              label: '${summary.warningCount} warning(s)',
                              color: colors.warning,
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      _requestDetailPanel(
                        title: 'Request Details',
                        rows: [
                          ['Requested By', requestedBy],
                          [
                            'Created By',
                            DisplayNameFormatter.fromEmailOrName(
                              request.createdBy,
                              fallback: '-',
                            )
                          ],
                          ['Created At', _formatDateTime(request.createdAt)],
                          [
                            'Expected Date',
                            request.expectedDeliveryDate == null
                                ? '-'
                                : _formatDateTime(request.expectedDeliveryDate!)
                          ],
                          [
                            'Branch IDs',
                            request.branchIds.isEmpty
                                ? '-'
                                : request.branchIds.join(', ')
                          ],
                          [
                            'Notes',
                            request.notes.isEmpty ? '-' : request.notes
                          ],
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Line Items',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (request.lineItems.isEmpty)
                        _emptyRequestLineState()
                      else
                        ...request.lineItems.asMap().entries.map(
                              (entry) => _requestLineCard(
                                index: entry.key,
                                line: entry.value,
                              ),
                            ),
                    ],
                  ),
                ),
                Divider(height: 1, color: colors.border),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: const Text('Close'),
                      ),
                      const Spacer(),
                      if (_canApproveProcurement) ...[
                        TextButton(
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            _rejectRequest(request);
                          },
                          child: const Text(
                            'Reject',
                            style: TextStyle(color: Colors.red),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ElevatedButton.icon(
                          onPressed: () {
                            Navigator.pop(dialogContext);
                            _approveRequest(request);
                          },
                          icon: const Icon(Icons.check_rounded, size: 18),
                          label: const Text('Approve'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colors.success,
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _requestDetailPanel({
    required String title,
    required List<List<String>> rows,
  }) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 10),
          ...rows.map((row) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 120,
                    child: Text(
                      row.first,
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      row.length > 1 && row[1].trim().isNotEmpty ? row[1] : '-',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _requestLineCard({
    required int index,
    required PurchaseOrderLineItem line,
  }) {
    final colors = context.appColors;
    final selectedCost =
        line.quotedUnitCost > 0 ? line.quotedUnitCost : line.unitCost;
    final comparison = line.comparisonOptions.take(3).toList();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: line.priceWarning.isNotEmpty || line.supplierId.isEmpty
              ? colors.warning.withValues(alpha: 0.45)
              : colors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: colors.primary.withValues(alpha: 0.12),
                child: Text(
                  '${index + 1}',
                  style: TextStyle(
                    color: colors.primary,
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      line.ingredientName.isEmpty
                          ? 'Unnamed ingredient'
                          : line.ingredientName,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_formatQty(line.orderedQty)} ${line.unit} • ${line.supplierName.isEmpty ? 'Supplier not selected' : line.supplierName}',
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                CurrencyFormatter.format(line.lineTotal),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _requestSummaryChip(
                icon: Icons.sell_outlined,
                label: 'Unit ${CurrencyFormatter.format(selectedCost)}',
                color: colors.primary,
              ),
              _requestSummaryChip(
                icon: Icons.source_outlined,
                label: _prettyPriceSource(line.priceSource),
                color: colors.info,
              ),
              if (line.selectedReason.isNotEmpty)
                _requestSummaryChip(
                  icon: Icons.check_circle_outline,
                  label: line.selectedReason,
                  color: colors.success,
                ),
              if (line.priceWarning.isNotEmpty)
                _requestSummaryChip(
                  icon: Icons.warning_amber_rounded,
                  label: line.priceWarning,
                  color: colors.warning,
                ),
              if (line.overrideReason.isNotEmpty)
                _requestSummaryChip(
                  icon: Icons.edit_note,
                  label: line.overrideReason,
                  color: colors.warning,
                ),
            ],
          ),
          if (comparison.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Vendor comparison snapshot',
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 6),
            ...comparison.map((option) {
              final supplier = (option['supplierName'] ?? 'Vendor').toString();
              final price = _safeOptionDouble(option['pricePerPurchaseUnit']);
              final unit = (option['purchaseUnit'] ?? line.unit).toString();
              final warning = (option['warning'] ?? '').toString();
              final recommended = option['recommended'] == true;
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        supplier,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (recommended)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Icon(Icons.star_rounded,
                            color: colors.success, size: 15),
                      ),
                    Text(
                      '${CurrencyFormatter.format(price)} / $unit',
                      style: TextStyle(
                        color: warning.isEmpty
                            ? colors.textSecondary
                            : colors.warning,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _emptyRequestLineState() {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Text(
        'This request has no line items.',
        style: TextStyle(color: colors.textMuted, fontWeight: FontWeight.w700),
      ),
    );
  }

  String _formatDateTime(DateTime date) =>
      DateFormat('MMM dd, yyyy HH:mm').format(date);

  String _prettyStatus(String status) {
    return status
        .replaceAll('_', ' ')
        .split(' ')
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }

  String _prettyPriceSource(String source) {
    if (source.trim().isEmpty) return 'Manual / not set';
    return _prettyStatus(source);
  }

  String _formatQty(double value) {
    if (value == value.truncateToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  double _safeOptionDouble(dynamic value) {
    if (value is num && value.isFinite) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '').trim());
      if (parsed != null && parsed.isFinite) return parsed;
    }
    return 0;
  }

  Widget _buildOrdersTable(List<String> branchIds, String currentSearchQuery) {
    if (branchIds.isEmpty) {
      return _buildNoBranchState('Please select a branch to view orders.');
    }
    return StreamBuilder<List<PurchaseOrder>>(
      stream: _ordersStreamFor(branchIds),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildNoBranchState('Could not load procurement orders.');
        }
        if (!snapshot.hasData) {
          return const QoreShimmer(
            child: Column(
              children: [
                QoreSkeletonBox(height: 52, radius: 12),
                SizedBox(height: 10),
                QoreSkeletonBox(height: 64, radius: 12),
                SizedBox(height: 10),
                QoreSkeletonBox(height: 64, radius: 12),
                SizedBox(height: 10),
                QoreSkeletonBox(height: 64, radius: 12),
              ],
            ),
          );
        }
        final latestOrders = snapshot.data!;
        if (!identical(_latestPurchaseOrders, latestOrders)) {
          _latestPurchaseOrders = latestOrders;
        }
        final filtered = _applyOrderFilters(latestOrders, currentSearchQuery);
        final branchOrderIds = latestOrders.map((o) => o.id).toSet();
        return StreamBuilder<List<PurchaseOrderEmailRequest>>(
          stream: _sentEmailsStreamFor(),
          builder: (context, emailSnapshot) {
            final emailedIds = (emailSnapshot.data ?? const [])
                .map((request) => request.poId)
                .where((poId) => poId.isNotEmpty && branchOrderIds.contains(poId))
                .toSet();
            return PurchaseOrderTable(
              orders: filtered,
              emailedOrderIds: emailedIds,
              canEdit: _canCreatePurchaseOrder,
              canReceive: _canCreatePurchaseOrder,
              canDuplicate: _canCreatePurchaseOrder,
              canDelete: _canApproveProcurement,
              onEmail: _openPurchaseOrderEmailDialog,
              onEdit: (o) => _openPurchaseDrawer(editingPo: o),
              onReceive: (po) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ReceivePurchaseOrderScreen(
                      purchaseOrder: po.toMap(),
                    ),
                  ),
                );
              },
              onDuplicate: _duplicatePO,
              onDownload: (o) => _downloadOrderPdf(o),
              onDelete: _confirmDeletePO,
            );
          },
        );
      },
    );
  }

  Future<void> _downloadOrderPdf(PurchaseOrder order) async {
    try {
      await SinglePurchaseOrderPdfService.downloadPoPdf(order.toMap());
    } catch (e) {
      _showSnackBar(_friendlyError(e, 'Could not generate purchase order PDF.'));
    }
  }

  Future<void> _openPurchaseOrderEmailDialog(PurchaseOrder order) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PurchaseOrderEmailDialog(order: order),
    );
  }

  Future<void> _openSupplierEmailDialog(Supplier supplier) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SupplierEmailDialog(supplier: supplier),
    );
  }

  Widget _buildNoBranchState(String msg) {
    return Center(
        child: Padding(
            padding: const EdgeInsets.all(40),
            child: Text(msg, style: const TextStyle(color: Colors.grey))));
  }

  // --- Actions ---

  Future<void> _approveRequest(PurchaseOrder request) async {
    if (_busyRequestIds.contains(request.id)) return;
    _busyRequestIds.add(request.id);
    try {
      final generatedPurchaseOrderIds = await _service.approvePurchaseRequest(
        id: request.id,
        userId: userScope.userIdentifier,
        userName: DisplayNameFormatter.preferName(
          displayName: userScope.displayName,
          email: userScope.userEmail,
        ),
      );
      final createdCount = generatedPurchaseOrderIds.isEmpty
          ? 'queued'
          : '${generatedPurchaseOrderIds.length}';
      _showSnackBar(
        '${request.poNumber} approved and $createdCount purchase order(s) created',
        backgroundColor: Colors.green,
      );
    } catch (e) {
      _showSnackBar(_friendlyError(e, 'Could not approve purchase request.'));
    } finally {
      _busyRequestIds.remove(request.id);
    }
  }

  Future<void> _rejectRequest(PurchaseOrder request) async {
    if (_busyRequestIds.contains(request.id)) return;
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Reject ${request.poNumber}?'),
        content: TextField(
          controller: reasonCtrl,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Reason',
            hintText: 'Optional rejection note',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Reject'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text;
    reasonCtrl.dispose();
    if (confirmed != true || !mounted) return;
    _busyRequestIds.add(request.id);
    try {
      await _service.rejectPurchaseRequest(
        id: request.id,
        userId: userScope.userIdentifier,
        userName: DisplayNameFormatter.preferName(
          displayName: userScope.displayName,
          email: userScope.userEmail,
        ),
        reason: reason,
      );
      _showSnackBar('Purchase request rejected', backgroundColor: Colors.orange);
    } catch (e) {
      _showSnackBar(_friendlyError(e, 'Could not reject purchase request.'));
    } finally {
      _busyRequestIds.remove(request.id);
    }
  }

  Future<void> _confirmDeletePO(PurchaseOrder po) async {
    if (_isDeleting) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Order?'),
        content: Text(
            'Delete ${po.poNumber}? This will hide it from active history.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    _isDeleting = true;
    try {
      await _service.deletePurchaseOrder(
          id: po.id,
          userId: userScope.userIdentifier,
          userName: DisplayNameFormatter.preferName(
            displayName: userScope.displayName,
            email: userScope.userEmail,
          ));
      _showSnackBar('Order deleted', backgroundColor: Colors.green);
    } catch (e) {
      _showSnackBar(_friendlyError(e, 'Could not delete purchase order.'));
    } finally {
      _isDeleting = false;
    }
  }

  Future<void> _launchSupplierCall(String phone) async {
    final sanitized = phone.trim().replaceAll(RegExp(r'[^0-9+]'), '');
    if (sanitized.isEmpty) {
      _showSnackBar('No valid phone number available.');
      return;
    }
    final uri = Uri.tryParse('tel:$sanitized');
    if (uri == null) {
      _showSnackBar('Invalid phone number.');
      return;
    }
    try {
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        _showSnackBar('Could not open dialer on this device.');
      }
    } catch (_) {
      _showSnackBar('Could not open dialer on this device.');
    }
  }

  List<Map<String, String>> _buildSupplierFilterOptions(
      List<PurchaseOrder> orders) {
    final seen = <String>{};
    final options = <Map<String, String>>[];
    for (final order in orders) {
      if (seen.add(order.supplierId)) {
        options.add({'id': order.supplierId, 'name': order.supplierName});
      }
    }
    return options;
  }

  Future<void> _openExportOptionsDialog() async {
    final query =
        context.read<GlobalSearchService>().query.trim().toLowerCase();
    final filtered = _applyOrderFilters(_latestPurchaseOrders, query);
    if (filtered.isEmpty) {
      return _showSnackBar('Nothing to export.',
          backgroundColor: Colors.orange);
    }

    final format = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Export Format'),
        children: [
          SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'csv'),
              child: const ListTile(
                  leading: Icon(Icons.table_rows), title: Text('CSV'))),
          SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'excel'),
              child: const ListTile(
                  leading: Icon(Icons.table_chart), title: Text('Excel'))),
          SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'pdf'),
              child: const ListTile(
                  leading: Icon(Icons.picture_as_pdf), title: Text('PDF'))),
        ],
      ),
    );
    if (!mounted) return;
    if (format != null) {
      await PurchaseOrderExportService.exportOrders(context,
          orders: filtered, format: format);
    }
  }
}

class _RequestModeChip extends StatelessWidget {
  final bool canCreatePurchaseOrder;
  const _RequestModeChip({required this.canCreatePurchaseOrder});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.primary.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            canCreatePurchaseOrder
                ? Icons.verified_user_outlined
                : Icons.assignment_outlined,
            size: 16,
            color: colors.primary,
          ),
          const SizedBox(width: 6),
          Text(
            canCreatePurchaseOrder
                ? 'Direct PO enabled'
                : 'Request approval required',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: colors.primary,
            ),
          ),
        ],
      ),
    );
  }
}

class _RequestVendorSummary {
  final int vendorCount;
  final int warningCount;
  final double bestPriceSavings;

  const _RequestVendorSummary({
    required this.vendorCount,
    required this.warningCount,
    required this.bestPriceSavings,
  });
}

class _StatusPill extends StatelessWidget {
  final String status;
  final Color color;
  const _StatusPill({required this.status, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Text(
        status.replaceAll('_', ' ').toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _ViewAllButton extends StatelessWidget {
  final VoidCallback onTap;
  const _ViewAllButton({required this.onTap});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextButton.icon(
      onPressed: onTap,
      label: Text('View All',
          style: TextStyle(
              color: theme.colorScheme.primary, fontWeight: FontWeight.bold)),
      icon:
          Icon(Icons.arrow_forward, size: 16, color: theme.colorScheme.primary),
    );
  }
}
