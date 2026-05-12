import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../main.dart';
import '../../services/inventory/purchase_order_service.dart';
import '../../services/inventory/purchase_order_export_service.dart';
import 'CreatePurchaseOrderScreen.dart';
import 'ReceivePurchaseOrderScreen.dart';
import 'SuppliersScreen.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/inventory/purchase_order.dart';
import '../../services/inventory/single_purchase_order_pdf_service.dart';
import 'components/purchase_order_table.dart';
import 'components/supplier_quick_grid.dart';
import 'components/purchase_order_filters.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../theme/app_theme_tokens.dart';

class PurchaseOrdersScreen extends StatefulWidget {
  const PurchaseOrdersScreen({super.key});

  @override
  State<PurchaseOrdersScreen> createState() => _PurchaseOrdersScreenState();
}

class _PurchaseOrdersScreenState extends State<PurchaseOrdersScreen> {
  late final PurchaseOrderService _service;
  bool _servicesInitialized = false;
  PurchaseFilterSelection _filters = const PurchaseFilterSelection.all();
  // bool _isImportingSuppliers = false;
  List<PurchaseOrder> _latestPurchaseOrders = const [];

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

  void _openPurchaseDrawer({Supplier? supplier, PurchaseOrder? editingPo}) {
    if (editingPo != null) {
      if (editingPo.status == 'received' || editingPo.status == 'partial') {
        _showSnackBar(
          'Warning: Editing a ${editingPo.status.toUpperCase()} order may lead to inventory discrepancies.',
          backgroundColor: Colors.orange,
        );
      }
    }
    setState(() {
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

      if (search.isNotEmpty && !searchHaystack.contains(search)) return false;
      if (_filters.status != 'all' && order.status != _filters.status)
        return false;
      if ((_filters.supplierId ?? '').isNotEmpty &&
          order.supplierId != _filters.supplierId) return false;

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
            59);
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
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final searchService = context.watch<GlobalSearchService>();
    final actionService = context.watch<ScreenActionService>();
    final currentSearchQuery = searchService.query.trim().toLowerCase();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final drawerWidth =
        screenWidth < 900 ? screenWidth * 0.96 : screenWidth * 0.5;

    // Handle AppBar actions
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (actionService.pendingAction == ScreenAction.newPurchaseOrder) {
        actionService.clearAction();
        _openPurchaseDrawer();
      }
    });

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
              padding: const EdgeInsets.all(24),
              children: [
                _buildSectionHeader('Active Suppliers',
                    trail: _ViewAllButton(onTap: () {
                  Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const SuppliersScreen()));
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

  Widget _buildSectionHeader(String title, {Widget? trail}) {
    final theme = Theme.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(title,
            style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color)),
        if (trail != null) trail,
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

  Widget _buildHistoryHeader(ThemeData theme) {
    final colors = context.appColors;
    final title = Text(
      'Procurement Order History',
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

  Widget _buildSuppliersGrid(List<String> branchIds, String searchQuery) {
    if (branchIds.isEmpty) return const SizedBox.shrink();
    return StreamBuilder<List<Supplier>>(
      stream: _service.streamSuppliers(branchIds, isActive: true),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildNoBranchState('Could not load suppliers right now.');
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final suppliers = snapshot.data!
            .where((supplier) => _matchesSupplierSearch(supplier, searchQuery))
            .toList();
        return SupplierQuickGrid(
          suppliers: suppliers,
          createLabel: _canCreatePurchaseOrder ? 'Order' : 'Request',
          onCreatePO: (s) => _openPurchaseDrawer(supplier: s),
          onViewSupplier: (s) => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) =>
                      SuppliersScreen(initialSearchQuery: s.companyName))),
          onCall: (s) => _launchSupplierCall(s.phone),
          onEmail: (s) => _launchSupplierEmail(s.email),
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
      stream: _service.streamPurchaseRequests(branchIds),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildNoBranchState('Could not load purchase requests.');
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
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
            return Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: colors.border),
              ),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.assignment_outlined,
                        color: theme.colorScheme.primary),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${request.poNumber} • ${request.supplierName}',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${request.itemsCount} item(s) • ${request.createdBy.isEmpty ? request.requestedBy : request.createdBy}',
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.textMuted,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    'QAR ${request.totalAmount.toStringAsFixed(2)}',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (_canApproveProcurement) ...[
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
                  ] else
                    _StatusPill(
                        status: request.status, color: request.statusColor),
                ],
              ),
            );
          }).toList(),
        );
      },
    );
  }

  Widget _buildOrdersTable(List<String> branchIds, String currentSearchQuery) {
    if (branchIds.isEmpty)
      return _buildNoBranchState('Please select a branch to view orders.');
    return StreamBuilder<List<PurchaseOrder>>(
      stream: _service.streamPurchaseOrders(branchIds),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildNoBranchState('Could not load procurement orders.');
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        _latestPurchaseOrders = snapshot.data!;
        final filtered =
            _applyOrderFilters(_latestPurchaseOrders, currentSearchQuery);
        return PurchaseOrderTable(
          orders: filtered,
          onEdit: (o) => _openPurchaseDrawer(editingPo: o),
          onReceive: (o) => Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) =>
                      ReceivePurchaseOrderScreen(purchaseOrder: o.toMap()))),
          onDownload: (o) =>
              SinglePurchaseOrderPdfService.downloadPoPdf(o.toMap()),
          onDelete: _confirmDeletePO,
        );
      },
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
    try {
      await _service.approvePurchaseRequest(
        id: request.id,
        userId: userScope.userIdentifier,
        userName: userScope.userEmail,
      );
      _showSnackBar(
        '${request.poNumber} approved and converted to purchase order',
        backgroundColor: Colors.green,
      );
    } catch (e) {
      _showSnackBar('Approval failed: $e');
    }
  }

  Future<void> _rejectRequest(PurchaseOrder request) async {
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
    if (confirmed != true) {
      reasonCtrl.dispose();
      return;
    }
    try {
      await _service.rejectPurchaseRequest(
        id: request.id,
        userId: userScope.userIdentifier,
        userName: userScope.userEmail,
        reason: reasonCtrl.text,
      );
      _showSnackBar('Purchase request rejected', backgroundColor: Colors.red);
    } catch (e) {
      _showSnackBar('Rejection failed: $e');
    } finally {
      reasonCtrl.dispose();
    }
  }

  Future<void> _confirmDeletePO(PurchaseOrder po) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Order?'),
        content: Text(
            'Delete ${po.poNumber}? This will hide it from active history.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm == true) {
      await _service.deletePurchaseOrder(
          id: po.id,
          userId: userScope.userIdentifier,
          userName: userScope.userEmail);
      _showSnackBar('Order deleted', backgroundColor: Colors.red);
    }
  }

  void _launchSupplierCall(String phone) {
    if (phone.isEmpty) return _showSnackBar('No phone number available.');
    launchUrl(Uri.parse('tel:$phone'));
  }

  void _launchSupplierEmail(String email) {
    if (email.isEmpty) return _showSnackBar('No email available.');
    launchUrl(Uri.parse('mailto:$email'));
  }

  List<Map<String, String>> _buildSupplierFilterOptions(
      List<PurchaseOrder> orders) {
    final seen = <String>{};
    final options = <Map<String, String>>[];
    for (final order in orders) {
      if (seen.add(order.supplierId))
        options.add({'id': order.supplierId, 'name': order.supplierName});
    }
    return options;
  }

  Future<void> _openExportOptionsDialog() async {
    final query =
        context.read<GlobalSearchService>().query.trim().toLowerCase();
    final filtered = _applyOrderFilters(_latestPurchaseOrders, query);
    if (filtered.isEmpty)
      return _showSnackBar('Nothing to export.',
          backgroundColor: Colors.orange);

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
    if (format != null)
      await PurchaseOrderExportService.exportOrders(context,
          orders: filtered, format: format);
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
