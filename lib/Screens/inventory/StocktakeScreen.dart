import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../Models/IngredientModel.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../constants.dart';
import '../../services/inventory/inventory_service.dart';
import '../../services/export/csv_export_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/safe_firestore_value.dart';

class StocktakeScreen extends StatefulWidget {
  final FirebaseFirestore? firestore;
  final Stream<QuerySnapshot<Map<String, dynamic>>>? pendingApprovalsStream;

  const StocktakeScreen({
    super.key,
    this.firestore,
    this.pendingApprovalsStream,
  });

  @override
  State<StocktakeScreen> createState() => _StocktakeScreenState();
}

class _StocktakeScreenState extends State<StocktakeScreen>
    with AutomaticKeepAliveClientMixin {
  late final InventoryService _service;
  bool _serviceInitialized = false;

  @override
  bool get wantKeepAlive => true;

  final Map<String, TextEditingController> _actualControllers = {};
  final Map<String, String> _reasons = {};
  final Map<String, TextEditingController> _noteControllers = {};

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';
  String _selectedCategory = 'All';
  String _selectedStatus = 'All';
  static const List<String> _statusFilters = [
    'All',
    'Available',
    'Low Stock',
    'Out of Stock',
  ];

  bool _matchesStatusFilter(IngredientModel item, String branchId) {
    switch (_selectedStatus) {
      case 'Available':
        return item.getAvailable(branchId) > 0;
      case 'Low Stock':
        return item.isLowStock(branchId);
      case 'Out of Stock':
        return item.isOutOfStock(branchId);
      case 'All':
      default:
        return true;
    }
  }
  bool _isSavingDraft = false;
  bool _isConfirming = false;
  bool _blindCountMode = false;
  DateTime _lastSync = DateTime.now();
  String? _lastLoadedDraftKey;
  Stream<List<IngredientModel>>? _ingredientsStream;
  String? _lastStreamBranchKey;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _approvalsStream;
  String? _lastApprovalsStreamKey;
  int _selectedTab = 0; // 0: Count, 1: Approvals
  final ScrollController _scrollController = ScrollController();
  bool _approvalDialogPushed = false;
  final ValueNotifier<int> _tableUpdateNotifier = ValueNotifier<int>(0);

  static bool _hasApprovalRole(UserScopeService userScope) {
    final role = userScope.role.trim().toLowerCase();
    return userScope.isSuperAdmin ||
        userScope.isDevAdmin ||
        role == 'manager' ||
        role == 'branch_manager' ||
        role == 'branchmanager' ||
        role == 'branch_admin' ||
        role == 'branchadmin' ||
        role == 'admin';
  }

  void _onSearchChanged(String v) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      if (mounted) {
        setState(() => _searchQuery = v.trim());
      }
    });
  }

  void _forceReloadStream() {
    if (mounted) {
      setState(() {
        _lastStreamBranchKey = null;
        _ingredientsStream = null;
        _lastLoadedDraftKey = null;
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _service = Provider.of<InventoryService>(context, listen: false);
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _tableUpdateNotifier.dispose();
    for (final c in _actualControllers.values) {
      c.dispose();
    }
    for (final c in _noteControllers.values) {
      c.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  String _stocktakeBranchId(List<String> branchIds) {
    assert(branchIds.length <= 1,
        'Stocktake requires at most one branch; got ${branchIds.length}');
    for (final id in BranchQuerySnapshotHelper.normalizeBranchIds(branchIds)) {
      if (id.isNotEmpty) return id;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final userScope = context.watch<UserScopeService>();
    final canApprove = _hasApprovalRole(userScope);
    final effectiveSelectedTab = canApprove ? _selectedTab : 0;
    final branchFilter = context.watch<BranchFilterService>();
    final stocktakeEnabled = context.select<AppFeatureService, bool>(
      (features) => FeatureAccessMatrix.requirementForRouteKey('stocktake')
          .allowsOperational(features),
    );
    if (!stocktakeEnabled) {
      return _buildFeatureUnavailableState();
    }

    final concreteBranchId =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    final List<String> branchIds =
        concreteBranchId == null ? [] : [concreteBranchId];
    final bool isAllBranches = concreteBranchId == null;
    final String? draftKey =
        branchIds.isNotEmpty ? _draftKey(branchIds, userScope) : null;

    if (!isAllBranches && branchIds.isEmpty && userScope.branchIds.isEmpty) {
      return _buildNoBranchState();
    }

    final branchKey = isAllBranches
        ? "all_${userScope.branchIds.join(',')}"
        : "${branchIds.join(',')}_${userScope.isSuperAdmin}";

    if (!isAllBranches &&
        (_ingredientsStream == null || _lastStreamBranchKey != branchKey)) {
      if (_lastStreamBranchKey != null && _lastStreamBranchKey != branchKey) {
        for (final c in _actualControllers.values) {
          c.dispose();
        }
        for (final c in _noteControllers.values) {
          c.dispose();
        }
        _actualControllers.clear();
        _noteControllers.clear();
        _reasons.clear();
        _lastLoadedDraftKey = null;
      }
      _lastStreamBranchKey = branchKey;
      _ingredientsStream = _service.streamIngredients(branchIds,
          isSuperAdmin: userScope.isSuperAdmin);
    }

    return Stack(
      children: [
        Scrollbar(
          controller: _scrollController,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _scrollController,
            primary: false,
            child: Container(
              color: Colors.transparent,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHeaderAndControls(branchFilter, userScope, branchIds),
                  _buildTabs(),
                  if (isAllBranches)
                    _buildSelectBranchPrompt(branchFilter, userScope)
                  else
                    IndexedStack(
                      index: effectiveSelectedTab.clamp(0, canApprove ? 1 : 0),
                      children: [
                        _buildActiveCountTab(branchIds, userScope, draftKey),
                        if (canApprove)
                          _buildApprovalsTab(branchIds, userScope)
                        else
                          const SizedBox.shrink(),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        if (_isConfirming)
          Positioned.fill(
            child: Container(
              color: Colors.black.withOpacity(0.4),
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 40, vertical: 32),
                  decoration: BoxDecoration(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white,
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.2),
                        blurRadius: 32,
                        spreadRadius: -4,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        'Submitting Stocktake...',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).textTheme.bodyLarge?.color,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Please wait while your counts are being saved.',
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.color
                              ?.withOpacity(0.6),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLoadingState() {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Loading stocktake items...',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Fetching real-time inventory feed for this branch',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: _forceReloadStream,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Force Reload'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: theme.colorScheme.primary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const QoreKpiGridSkeleton(count: 4, cardHeight: 88),
          const SizedBox(height: 18),
          const QoreTableSkeleton(rows: 8, columns: 6),
        ],
      ),
    );
  }

  Widget _buildActiveCountTab(
    List<String> branchIds,
    UserScopeService userScope,
    String? draftKey,
  ) {
    return StreamBuilder<List<IngredientModel>>(
      stream: _ingredientsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _buildLoadingState();
        }
        if (snapshot.hasError) {
          return _buildLoadErrorState(
            'Stocktake could not load right now. Refresh the screen and try again.',
            onRetry: _forceReloadStream,
          );
        }

        final allItems = snapshot.data ?? [];

        if (snapshot.hasData && allItems.isNotEmpty) {
          _lastSync = DateTime.now();
        }

        final safeDraftKey = draftKey ?? _draftKey(branchIds, userScope);

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _loadDraftOnce(safeDraftKey);
        });

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            allItems.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(64.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.inventory_2_outlined,
                              size: 48, color: Theme.of(context).dividerColor),
                          const SizedBox(height: 16),
                          const Text(
                            'No active ingredients for stocktake in this branch.',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 16),
                          OutlinedButton.icon(
                            onPressed: _forceReloadStream,
                            icon: const Icon(Icons.refresh, size: 16),
                            label: const Text('Refresh'),
                          ),
                        ],
                      ),
                    ),
                  )
                : _buildMainContent(allItems, safeDraftKey, branchIds),
            _buildActionBar(allItems, userScope, safeDraftKey, branchIds),
          ],
        );
      },
    );
  }

  Widget _buildMainContent(
      List<IngredientModel> allItems, String draftKey, List<String> branchIds) {
    _ensureState(allItems, branchIds);

    final branchId = _stocktakeBranchId(branchIds);
    final filteredItems = allItems.where((item) {
      final matchesSearch =
          item.name.toLowerCase().contains(_searchQuery.toLowerCase()) ||
              (item.sku?.toLowerCase().contains(_searchQuery.toLowerCase()) ??
                  false);
      final matchesCategory = _selectedCategory == 'All' ||
          item.category == _selectedCategory ||
          IngredientModel.categoryLabel(item.category) == _selectedCategory;
      final matchesStatus = _matchesStatusFilter(item, branchId);
      return matchesSearch && matchesCategory && matchesStatus;
    }).toList();

    final horizontalPad = ResponsiveHelper.isCompactWithinLarge(context) ? 16.0 : 32.0;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: horizontalPad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildItemsTable(filteredItems, branchIds),
          const SizedBox(height: 24),
          _buildSummaryArea(allItems, branchIds),
        ],
      ),
    );
  }

  Widget _buildTabs() {
    final userScope = context.read<UserScopeService>();
    final canApprove = _hasApprovalRole(userScope);
    final compactLarge = ResponsiveHelper.isCompactWithinLarge(context);

    return Container(
      padding: EdgeInsets.symmetric(horizontal: compactLarge ? 16 : 32),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withOpacity(0.01)
            : Colors.white,
        border:
            Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Row(
        children: [
          _tabItem(0, 'Active Count', Icons.edit_note),
          if (canApprove) ...[
            SizedBox(width: compactLarge ? 20 : 32),
            _tabItem(1, 'Pending Approvals', Icons.rule),
          ],
        ],
      ),
    );
  }

  Widget _tabItem(int index, String label, IconData icon) {
    final bool isSelected = _selectedTab == index;
    return InkWell(
      onTap: () => setState(() => _selectedTab = index),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: isSelected
                  ? Theme.of(context).colorScheme.primary
                  : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 18,
                color: isSelected
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.color
                        ?.withOpacity(0.6)),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    fontWeight:
                        isSelected ? FontWeight.bold : FontWeight.normal,
                    color: isSelected
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.color
                            ?.withOpacity(0.6))),
          ],
        ),
      ),
    );
  }

  Widget _buildApprovalsTab(
      List<String> branchIds, UserScopeService userScope) {
    final canApprove = _hasApprovalRole(userScope);
    if (!canApprove) {
      return const Center(child: Text('Access Denied'));
    }
    final filterIds = BranchQuerySnapshotHelper.normalizeBranchIds(branchIds);

    if (filterIds.length != 1) {
      return _buildSelectBranchPrompt();
    }

    Stream<QuerySnapshot<Map<String, dynamic>>> stream;
    if (widget.pendingApprovalsStream != null) {
      stream = widget.pendingApprovalsStream!;
    } else {
      bool firebaseReady = false;
      try {
        firebaseReady = Firebase.apps.isNotEmpty;
      } catch (_) {
        firebaseReady = false;
      }

      if (!firebaseReady) {
        return const Center(
          child: Text('Approvals unavailable in offline/test environment'),
        );
      }

      final approvalsKey =
          '${filterIds.join('|')}::${userScope.isSuperAdmin}';
      if (_approvalsStream == null || _lastApprovalsStreamKey != approvalsKey) {
        _lastApprovalsStreamKey = approvalsKey;
        final query = (widget.firestore ?? FirebaseFirestore.instance)
            .collection(AppConstants.collectionStocktakes)
            .where('status',
                whereIn: const ['pending_approval', 'partial_failed']);

        _approvalsStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: query,
          branchIds: filterIds,
          isSuperAdmin: userScope.isSuperAdmin && branchIds.isEmpty,
          operation: 'Stocktake pending approvals',
        );
      }
      stream = _approvalsStream!;
    }

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: stream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildLoadErrorState(
            'Pending stocktake approvals could not be loaded right now. Refresh the screen and try again.',
          );
        }
        if (!snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: QoreListCardSkeleton(count: 4),
          );
        }

        final docs = snapshot.data!.docs;

        if (docs.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(64.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.check_circle_outline,
                      size: 64, color: Colors.green.withOpacity(0.2)),
                  const SizedBox(height: 16),
                  const Text('All caught up!',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const Text('No pending stocktake approvals.',
                      style: TextStyle(color: Colors.grey)),
                ],
              ),
            ),
          );
        }

        return ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(32),
          itemCount: docs.length,
          separatorBuilder: (_, __) => const SizedBox(height: 16),
          itemBuilder: (context, index) {
            final data = docs[index].data();
            final docBranchIds = List<String>.from(data['branchIds'] ?? []);
            final rawBranchId = docBranchIds.isNotEmpty ? docBranchIds.first : '';
            final branchFilter = context.read<BranchFilterService>();
            final branchLabel = rawBranchId.isNotEmpty
                ? branchFilter.getBranchName(rawBranchId)
                : 'Unknown Branch';
            final date = SafeFirestoreValue.timestamp(data['createdAt']) ??
                DateTime.now();
            final recorder = data['recordedBy'] as String? ?? 'Unknown';
            final status = (data['status'] as String?) ?? 'pending_approval';
            final conflictDetected = data['conflictDetected'] == true;
            final lastError = data['lastError']?.toString();
            final items = data['items'] as List? ?? [];
            final totalVariance =
                (data['totalVarianceValue'] as num?)?.toDouble() ?? 0.0;

            return Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: Theme.of(context).dividerColor),
              ),
              child: ExpansionTile(
                title: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          branchLabel.toUpperCase(),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).colorScheme.primary,
                            letterSpacing: 1,
                          ),
                        ),
                        Text(DateFormat('MMM d, yyyy - h:mm a').format(date),
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                      ],
                    ),
                    _statusChip(status),
                    if (conflictDetected) _statusChip('stock_conflict'),
                  ],
                ),
                subtitle: Text(
                  lastError != null && lastError.isNotEmpty
                      ? 'Recorded by: $recorder | Total Variance: ${CurrencyFormatter.format(totalVariance)} • $lastError'
                      : 'Recorded by: $recorder | Total Variance: ${CurrencyFormatter.format(totalVariance)}',
                ),
                children: [
                  Container(
                    padding: const EdgeInsets.all(24),
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white.withOpacity(0.5),
                    child: Column(
                      children: [
                        Table(
                          columnWidths: const {
                            0: FlexColumnWidth(2),
                            1: FlexColumnWidth(1),
                            2: FlexColumnWidth(1),
                            3: FlexColumnWidth(1),
                          },
                          children: [
                            TableRow(
                              children: [
                                _th('Ingredient'),
                                _th('System'),
                                _th('Actual'),
                                _th('Variance'),
                              ],
                            ),
                            ...items.map((item) {
                              final v =
                                  (item['variance'] as num?)?.toDouble() ?? 0.0;
                              return TableRow(
                                children: [
                                  _td(item['ingredientName'] ?? 'Unknown'),
                                  _td((item['systemStock'] as num?)
                                          ?.toDouble()
                                          .toStringAsFixed(2) ??
                                      '0.00'),
                                  _td((item['actualCount'] as num?)
                                          ?.toDouble()
                                          .toStringAsFixed(2) ??
                                      '0.00'),
                                  _td(v.toStringAsFixed(2),
                                      color: v < 0
                                          ? Colors.red
                                          : (v > 0 ? Colors.green : null)),
                                ],
                              );
                            }),
                          ],
                        ),
                        const SizedBox(height: 24),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (status != 'partial_failed') ...[
                              TextButton.icon(
                                onPressed: () =>
                                    _handleRejection(docs[index].id, userScope),
                                icon: const Icon(Icons.close, color: Colors.red),
                                label: const Text('Reject',
                                    style: TextStyle(color: Colors.red)),
                              ),
                              const SizedBox(width: 16),
                            ],
                            ElevatedButton.icon(
                              onPressed: () =>
                                  _handleApproval(docs[index].id, userScope),
                              style: ElevatedButton.styleFrom(
                                backgroundColor:
                                    Theme.of(context).colorScheme.primary,
                                foregroundColor: Colors.white,
                              ),
                              icon: Icon(status == 'partial_failed'
                                  ? Icons.refresh
                                  : Icons.check),
                              label: Text(status == 'partial_failed'
                                  ? 'Resume & Apply'
                                  : 'Approve & Apply'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  String _actorId(UserScopeService userScope) => userScope.userEmail.isNotEmpty
      ? userScope.userEmail
      : (userScope.userIdentifier.isNotEmpty
          ? userScope.userIdentifier
          : 'system');

  String _actorName(UserScopeService userScope) =>
      userScope.displayName.isNotEmpty
          ? userScope.displayName
          : (userScope.userEmail.isNotEmpty
              ? userScope.userEmail
              : (userScope.userIdentifier.isNotEmpty
                  ? userScope.userIdentifier
                  : 'system'));

  Future<void> _handleApproval(
      String stocktakeId, UserScopeService userScope) async {
    final canApprove = _hasApprovalRole(userScope);
    if (!canApprove) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('You do not have permission to approve stocktakes.')),
      );
      return;
    }
    _approvalDialogPushed = false;
    try {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Confirm Approval'),
          content: const Text(
              'This will apply all stock adjustments to the inventory. This action cannot be undone.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Colors.white),
              child: const Text('Confirm Approval'),
            ),
          ],
        ),
      );

      if (confirm == true) {
        if (!mounted) return;
        _approvalDialogPushed = true;
        showDialog(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.black54,
          builder: (context) => Center(
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(
                      color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 16),
                  const Text('Applying stocktake...',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        );

        await _service.approveStocktake(
          stocktakeId,
          _actorId(userScope),
          approvedByName: _actorName(userScope),
          approvedByEmail: userScope.userEmail,
          approvedByUid: userScope.userIdentifier,
        );

        if (!mounted) return;
        if (_approvalDialogPushed) {
          Navigator.pop(context);
          _approvalDialogPushed = false;
        }

        await showDialog(
          context: context,
          builder: (context) => TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.0, end: 1.0),
            duration: const Duration(milliseconds: 500),
            curve: Curves.elasticOut,
            builder: (context, value, child) => AlertDialog(
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Transform.scale(
                    scale: value,
                    child: const Icon(Icons.check_circle,
                        color: Colors.green, size: 80),
                  ),
                  const SizedBox(height: 16),
                  const Text('Stocktake Approved!',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const Text('Inventory has been updated successfully.'),
                ],
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Great')),
              ],
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        if (_approvalDialogPushed) {
          Navigator.pop(context);
          _approvalDialogPushed = false;
        }
        showAppErrorDialog(
          context,
          Exception(InventoryService.displayError(e)),
          title: 'Notice',
        );
      }
    }
  }

  Future<void> _handleRejection(
      String stocktakeId, UserScopeService userScope) async {
    final canReject = _hasApprovalRole(userScope);
    if (!canReject) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('You do not have permission to reject stocktakes.')),
      );
      return;
    }
    final controller = TextEditingController();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final isReasonEmpty = controller.text.trim().isEmpty;
          return AlertDialog(
            title: const Text('Reject Stocktake'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Please provide a reason for rejection:'),
                const SizedBox(height: 16),
                TextField(
                  controller: controller,
                  onChanged: (_) => setDialogState(() {}),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: 'e.g. Inaccurate counts, recount needed',
                  ),
                  maxLines: 3,
                ),
                if (isReasonEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 8.0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Reason is required to reject.',
                        style: TextStyle(color: Colors.red, fontSize: 12),
                      ),
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed:
                    isReasonEmpty ? null : () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Reject Stocktake'),
              ),
            ],
          );
        },
      ),
    );

    final reason = controller.text.trim();
    controller.dispose();
    if (confirm == true && reason.isNotEmpty) {
      bool rejectionDialogPushed = false;
      try {
        if (!mounted) return;
        rejectionDialogPushed = true;
        showDialog(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.black54,
          builder: (context) => Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(color: Colors.red),
                  const SizedBox(height: 16),
                  const Text('Rejecting stocktake...',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ),
        );

        await _service.rejectStocktake(
          stocktakeId,
          _actorId(userScope),
          reason,
          rejectedByName: _actorName(userScope),
          rejectedByEmail: userScope.userEmail,
          rejectedByUid: userScope.userIdentifier,
        );

        if (!mounted) return;
        if (rejectionDialogPushed) {
          Navigator.pop(context);
          rejectionDialogPushed = false;
        }

        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Stocktake rejected.')));
      } catch (e) {
        if (mounted) {
          if (rejectionDialogPushed) {
            Navigator.pop(context);
          }
          showAppErrorDialog(
            context,
            Exception(InventoryService.displayError(e)),
            title: 'Notice',
          );
        }
      }
    }
  }

  Widget _buildHeaderAndControls(BranchFilterService branchFilter,
      UserScopeService userScope, List<String> branchIds) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(32, 16, 32, 24),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF303134) : Colors.white,
        border: Border(
            bottom: BorderSide(
          color: isDark
              ? const Color(0xFF3C4043).withOpacity(0.15)
              : Colors.black.withOpacity(0.06),
        )),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 800;
          return Column(
            children: [
              if (isNarrow) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Physical Stocktake',
                        style: TextStyle(
                            fontSize: 20, fontWeight: FontWeight.bold)),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .primary
                            .withOpacity(0.1),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text('Active Session',
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontSize: 12,
                              fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 40,
                        child: TextField(
                          controller: _searchController,
                          onChanged: _onSearchChanged,
                          decoration: InputDecoration(
                            hintText: 'Search ingredients...',
                            hintStyle: TextStyle(
                                fontSize: 13,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.color
                                    ?.withOpacity(0.6)),
                            prefixIcon: Icon(Icons.search,
                                size: 18,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.color
                                    ?.withOpacity(0.6)),
                            suffixIcon: _searchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close, size: 16),
                                    onPressed: () {
                                      _searchController.clear();
                                      _searchDebounce?.cancel();
                                      setState(() => _searchQuery = '');
                                    },
                                  )
                                : null,
                            filled: true,
                            fillColor:
                                (Theme.of(context).brightness == Brightness.dark
                                    ? Colors.white.withOpacity(0.05)
                                    : const Color(0xFFF1F5F9)),
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide.none),
                            contentPadding: EdgeInsets.zero,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    _blindCountToggle(),
                    const SizedBox(width: 8),
                    _iconButton(Icons.refresh,
                        tooltip: 'Reload Stocktake',
                        onTap: _forceReloadStream),
                    const SizedBox(width: 8),
                    _iconButton(Icons.history, tooltip: 'Stocktake History', onTap: () {
                      final branchId = _stocktakeBranchId(branchIds);
                      if (branchId.isNotEmpty) {
                        _showHistoryDialog(branchId);
                      } else {
                        showAppErrorDialog(
                          context,
                          Exception(
                              'Select one branch before viewing history.'),
                          title: 'Notice',
                        );
                      }
                    }),
                  ],
                ),
              ] else ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Physical Stocktake',
                            style: TextStyle(
                                fontSize: 20, fontWeight: FontWeight.bold)),
                        const SizedBox(width: 16),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .primary
                                .withOpacity(0.1),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text('Active Session',
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        SizedBox(
                          width: 256,
                          height: 40,
                          child: TextField(
                            controller: _searchController,
                            onChanged: _onSearchChanged,
                            decoration: InputDecoration(
                              hintText: 'Search ingredients...',
                              hintStyle: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.color
                                      ?.withOpacity(0.6)),
                              prefixIcon: Icon(Icons.search,
                                  size: 18,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.color
                                      ?.withOpacity(0.6)),
                              suffixIcon: _searchQuery.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.close, size: 16),
                                      onPressed: () {
                                        _searchController.clear();
                                        _searchDebounce?.cancel();
                                        setState(() => _searchQuery = '');
                                      },
                                    )
                                  : null,
                              filled: true,
                              fillColor: (Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Colors.white.withOpacity(0.05)
                                  : const Color(0xFFF1F5F9)),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide.none),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        _blindCountToggle(),
                        const SizedBox(width: 8),
                        _iconButton(Icons.refresh,
                            tooltip: 'Reload Stocktake',
                            onTap: _forceReloadStream),
                        const SizedBox(width: 8),
                        _iconButton(Icons.history, tooltip: 'Stocktake History', onTap: () {
                          final branchId = _stocktakeBranchId(branchIds);
                          if (branchId.isNotEmpty) {
                            _showHistoryDialog(branchId);
                          } else {
                            showAppErrorDialog(
                              context,
                              Exception(
                                  'Select one branch before viewing history.'),
                              title: 'Notice',
                            );
                          }
                        }),
                      ],
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('CATEGORY',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.color
                                    ?.withOpacity(0.6),
                                letterSpacing: 1)),
                        const SizedBox(height: 4),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              'All',
                              ...IngredientModel.categories
                            ].map((cat) {
                              final label = cat == 'All'
                                  ? 'All'
                                  : IngredientModel.categoryLabel(cat);
                              return Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: InkWell(
                                  onTap: () =>
                                      setState(() => _selectedCategory = cat),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: _selectedCategory == cat
                                          ? Theme.of(context)
                                              .colorScheme
                                              .primary
                                          : Theme.of(context)
                                              .colorScheme
                                              .primary
                                              .withOpacity(0.2),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: _selectedCategory == cat
                                            ? Theme.of(context)
                                                .colorScheme
                                                .primary
                                            : Theme.of(context)
                                                .colorScheme
                                                .primary
                                                .withOpacity(0.4),
                                      ),
                                    ),
                                    child: Text(label,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: _selectedCategory == cat
                                              ? Colors.white
                                              : Theme.of(context)
                                                  .colorScheme
                                                  .primary,
                                        )),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('Last sync',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.color
                                  ?.withOpacity(0.6))),
                      Text(DateFormat('MMM d, yyyy - h:mm a').format(_lastSync),
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('STATUS',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.color
                                    ?.withOpacity(0.6),
                                letterSpacing: 1)),
                        const SizedBox(height: 4),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: _statusFilters.map((status) {
                              final isSelected = _selectedStatus == status;
                              final Color activeColor = switch (status) {
                                'Available' => const Color(0xFF10B981),
                                'Low Stock' => const Color(0xFFF59E0B),
                                'Out of Stock' => const Color(0xFFEF4444),
                                _ => Theme.of(context).colorScheme.primary,
                              };
                              return Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () =>
                                      setState(() => _selectedStatus = status),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: isSelected
                                          ? activeColor
                                          : activeColor.withOpacity(0.14),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: isSelected
                                            ? activeColor
                                            : activeColor.withOpacity(0.35),
                                      ),
                                    ),
                                    child: Text(
                                      status,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: isSelected
                                            ? Colors.white
                                            : activeColor,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _blindCountToggle() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: _blindCountMode
            ? Theme.of(context).colorScheme.primary.withOpacity(0.1)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _blindCountMode
              ? Theme.of(context).colorScheme.primary.withOpacity(0.3)
              : Theme.of(context).dividerColor,
        ),
      ),
      child: Row(
        children: [
          Icon(
            _blindCountMode ? Icons.visibility_off : Icons.visibility,
            size: 16,
            color: _blindCountMode
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withOpacity(0.6),
          ),
          const SizedBox(width: 8),
          Text(
            'Blind Count',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: _blindCountMode
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.color
                      ?.withOpacity(0.6),
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: _blindCountMode,
            onChanged: (v) => setState(() => _blindCountMode = v),
            activeColor: Theme.of(context).colorScheme.primary,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ],
      ),
    );
  }

  Widget _buildSelectBranchPrompt([
    BranchFilterService? branchFilter,
    UserScopeService? userScope,
  ]) {
    final availableBranches = branchFilter?.branchNames ?? {};
    final userBranches = userScope?.branchIds ?? [];
    final allowedBranchIds = userScope?.isSuperAdmin == true || userScope?.isDevAdmin == true
        ? availableBranches.keys.toList()
        : userBranches;

    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.storefront_rounded,
                size: 48, color: Theme.of(context).colorScheme.primary),
          ),
          const SizedBox(height: 20),
          const Text(
            'Branch Selection Required',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Text(
              'Stocktake counts physical inventory per location. Select a branch below or use the header filter to begin counting.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withValues(alpha: 0.65),
              ),
            ),
          ),
          if (allowedBranchIds.isNotEmpty && branchFilter != null) ...[
            const SizedBox(height: 24),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              alignment: WrapAlignment.center,
              children: allowedBranchIds.map((bId) {
                final bName = branchFilter.getBranchName(bId);
                return ActionChip(
                  avatar: const Icon(Icons.location_on_outlined, size: 16),
                  label: Text(bName,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  onPressed: () {
                    branchFilter.selectBranch(bId);
                  },
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFeatureUnavailableState() {
    return _centeredInfoPanel(
      icon: Icons.lock_outline,
      title: 'Stocktake is not enabled',
      message:
          'This tier can still use Stock Overview and Stock List, but full physical stocktake is not enabled.',
    );
  }

  Widget _buildLoadErrorState(String message, {VoidCallback? onRetry}) {
    return _centeredInfoPanel(
      icon: Icons.error_outline,
      title: 'Stocktake unavailable',
      message: message,
      onRetry: onRetry,
    );
  }

  Widget _centeredInfoPanel({
    required IconData icon,
    required String title,
    required String message,
    VoidCallback? onRetry,
  }) {
    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 58, color: Theme.of(context).dividerColor),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.color
                  ?.withValues(alpha: 0.65),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Try Again'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNoBranchState() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      color: Colors.transparent,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF303134) : Colors.white,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: isDark
                ? const Color(0xFF3C4043).withOpacity(0.15)
                : Colors.black.withOpacity(0.06),
          ),
          boxShadow: [
            BoxShadow(
              color: isDark
                  ? Colors.black.withOpacity(0.25)
                  : Colors.black.withOpacity(0.06),
              blurRadius: 32,
              spreadRadius: -4,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_tree_outlined,
              size: 34,
              color: Theme.of(context).colorScheme.primary,
            ),
            SizedBox(height: 14),
            Text(
              'Assign or select a branch before starting stocktake.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).textTheme.bodyLarge?.color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItemsTable(
      List<IngredientModel> items, List<String> branchIds) {
    final Map<int, TableColumnWidth> columnWidths = _blindCountMode
        ? const {
            0: FlexColumnWidth(2.5),
            1: FlexColumnWidth(0.8),
            2: FlexColumnWidth(1),
            3: FlexColumnWidth(2),
          }
        : const {
            0: FlexColumnWidth(2.5),
            1: FlexColumnWidth(0.8),
            2: FlexColumnWidth(1),
            3: FlexColumnWidth(1),
            4: FlexColumnWidth(0.8),
            5: FlexColumnWidth(2),
          };

    return Container(
      margin: const EdgeInsets.only(top: 24),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.02),
              blurRadius: 10,
              offset: const Offset(0, 4))
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: LayoutBuilder(
          builder: (context, tableConstraints) {
            final tableWidth = tableConstraints.maxWidth > 1000
                ? tableConstraints.maxWidth
                : 1000.0;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: tableWidth,
                child: Table(
              columnWidths: columnWidths,
              children: [
                TableRow(
                  decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withOpacity(0.05)),
                  children: [
                    _th('Ingredient Name / SKU'),
                    _th('Unit'),
                    if (!_blindCountMode) _th('System Stock'),
                    _th('Actual Count'),
                    if (!_blindCountMode) _th('Variance'),
                    _th('Reason / Notes'),
                  ],
                ),
                ...items.map((item) {
                  final controller = _actualControllers[item.id] ??=
                      TextEditingController(text: '');
                  final branchId = _stocktakeBranchId(branchIds);
                  final systemStock = item.getStock(branchId);

                  return TableRow(
                    decoration: BoxDecoration(
                      border: Border(
                          bottom: BorderSide(
                              color: Theme.of(context).dividerColor)),
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.name,
                                style: const TextStyle(
                                    fontSize: 14, fontWeight: FontWeight.bold)),
                            Text(item.sku ?? '-',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.color
                                        ?.withOpacity(0.6))),
                          ],
                        ),
                      ),
                      _td(item.unit),
                      if (!_blindCountMode)
                        _td(systemStock.toStringAsFixed(2), isMono: true),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        child: Center(
                          child: SizedBox(
                            width: 96,
                            height: 36,
                            child: TextField(
                              controller: controller,
                              onChanged: (_) => _tableUpdateNotifier.value++,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.bold),
                              decoration: InputDecoration(
                                filled: true,
                                fillColor:
                                    Theme.of(context).scaffoldBackgroundColor,
                                contentPadding: EdgeInsets.zero,
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: const BorderSide(
                                        color: Color(0x3317CF54))),
                                focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                        width: 2)),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (!_blindCountMode)
                        TableCell(
                          verticalAlignment: TableCellVerticalAlignment.middle,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 24),
                            child: ValueListenableBuilder<int>(
                              valueListenable: _tableUpdateNotifier,
                              builder: (context, _, __) {
                                final actual =
                                    double.tryParse(controller.text.trim()) ??
                                        0.0;
                                final diff = actual - systemStock;
                                return Text(
                                  (diff == 0
                                      ? '0.00'
                                      : '${diff > 0 ? '+' : ''}${diff.toStringAsFixed(2)}'),
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                    color: diff == 0
                                        ? Theme.of(context).colorScheme.primary
                                        : (diff < 0
                                            ? Colors.red
                                            : Theme.of(context)
                                                .colorScheme
                                                .primary),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        child: Row(
                          children: [
                            Builder(builder: (context) {
                              final reasonItems = SafeDropdown.uniqueItems(
                                [
                                  'Waste / Spoilage',
                                  'Unrecorded sale',
                                  'Theft',
                                  'Inventory Adjustment',
                                  'Incorrect Delivery'
                                ].map((r) => DropdownMenuItem<String>(
                                    value: r, child: Text(r))),
                              );
                              final selectedReason =
                                  _reasons[item.id] == 'Select reason...'
                                      ? null
                                      : _reasons[item.id];
                              return Expanded(
                                child: DropdownButtonHideUnderline(
                                  child: DropdownButton<String>(
                                    isExpanded: true,
                                    value: SafeDropdown.value(
                                        selectedReason, reasonItems),
                                    hint: const Text('Select reason...',
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontStyle: FontStyle.italic)),
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyLarge
                                            ?.color),
                                    items: reasonItems,
                                    onChanged: (v) {
                                      _reasons[item.id] =
                                          v ?? 'Select reason...';
                                      _tableUpdateNotifier.value++;
                                    },
                                  ),
                                ),
                              );
                            }),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _noteControllers[item.id] ??=
                                    TextEditingController(),
                                style: const TextStyle(
                                    fontSize: 12, fontStyle: FontStyle.italic),
                                decoration: InputDecoration(
                                  hintText: 'Add note...',
                                  hintStyle: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6)),
                                  border: InputBorder.none,
                                  contentPadding: EdgeInsets.zero,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                }),
              ],
            ),
          ),
        );
      },
    ),
  ),
);
  }

  Widget _buildSummaryArea(
      List<IngredientModel> allItems, List<String> branchIds) {
    return ValueListenableBuilder<int>(
      valueListenable: _tableUpdateNotifier,
      builder: (context, _, __) {
        double totalVarianceValue = 0;
        int itemsWithVariance = 0;
        int completedCount = 0;

        for (final item in allItems) {
          final controller = _actualControllers[item.id];
          final actualStr = controller?.text ?? '';
          if (actualStr.isNotEmpty) completedCount++;

          if (_blindCountMode && actualStr.isEmpty) {
            continue; // Skip variance for uncounted items in blind mode
          }

          final actual = double.tryParse(actualStr) ??
              item.getStock(_stocktakeBranchId(branchIds));
          final diff = actual - item.getStock(_stocktakeBranchId(branchIds));
          if (diff.abs() > 0.0001 && diff.toStringAsFixed(3) != '0.000') {
            itemsWithVariance++;
            totalVarianceValue += diff * item.costPerUnit;
          }
        }

        final progress =
            allItems.isEmpty ? 0.0 : completedCount / allItems.length;

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 2,
              child: _summaryCard(
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withOpacity(0.1),
                          borderRadius: BorderRadius.circular(999)),
                      child: Icon(Icons.info_outline,
                          color: Theme.of(context).colorScheme.primary),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Discrepancy Policy',
                              style: TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.bold)),
                          SizedBox(height: 4),
                          Text(
                            'Any variance exceeding 5% of system stock or QAR 50 in value requires manager approval and a secondary recount. Please ensure all waste logs from the previous shift have been entered before submitting.',
                            style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .textTheme
                                    .bodyMedium
                                    ?.color
                                    ?.withOpacity(0.6),
                                height: 1.4),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!_blindCountMode) ...[
              const SizedBox(width: 24),
              Expanded(
                child: _summaryCard(
                  Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _actionBtn('Sync All', Icons.sync, onTap: () {
                            final branchId = _stocktakeBranchId(branchIds);
                            for (var item in allItems) {
                              (_actualControllers[item.id] ??=
                                      TextEditingController(text: ''))
                                  .text =
                                  item.getStock(branchId).toStringAsFixed(2);
                            }
                            _tableUpdateNotifier.value++;
                          }),
                          _actionBtn('Clear All', Icons.clear_all, onTap: () {
                            for (var c in _actualControllers.values) {
                              c.clear();
                            }
                            _tableUpdateNotifier.value++;
                          }),
                        ],
                      ),
                      const Divider(height: 32),
                      _summaryRow('Total Variance Value',
                          CurrencyFormatter.format(totalVarianceValue),
                          color: totalVarianceValue < 0
                              ? Colors.red
                              : (totalVarianceValue > 0
                                  ? Theme.of(context).colorScheme.primary
                                  : Theme.of(context)
                                      .textTheme
                                      .bodyLarge
                                      ?.color),
                          isBold: true),
                      const SizedBox(height: 12),
                      _summaryRow(
                          'Items with Variance', '$itemsWithVariance Items'),
                      const SizedBox(height: 12),
                      _summaryRow('Total Recount Progress',
                          '${(progress * 100).toInt()}% Complete'),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: progress,
                          backgroundColor:
                              (Theme.of(context).brightness == Brightness.dark
                                  ? Colors.white.withOpacity(0.05)
                                  : const Color(0xFFF1F5F9)),
                          valueColor: AlwaysStoppedAnimation(
                              Theme.of(context).colorScheme.primary),
                          minHeight: 6,
                        ),
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(24),
                  borderColor:
                      Theme.of(context).colorScheme.primary.withOpacity(0.2),
                  bgColor:
                      Theme.of(context).colorScheme.primary.withOpacity(0.05),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Future<void> _printStocktakeSheet(List<IngredientModel> items,
      List<String> branchIds, UserScopeService userScope) async {
    final branchFilter = context.read<BranchFilterService>();
    final branchName = branchFilter.selectedBranchId != null
        ? branchFilter.getBranchName(branchFilter.selectedBranchId!)
        : 'All Branches';
    final dateStr = DateFormat('dd MMM yyyy, HH:mm').format(DateTime.now());

    Uint8List? logoBytes;
    try {
      final logoData = await rootBundle.load('assets/chowking.webp');
      logoBytes = logoData.buffer.asUint8List();
    } catch (_) {}

    final pdf = pw.Document();
    final font = await PdfGoogleFonts.nunitoSansRegular();
    final fontBold = await PdfGoogleFonts.nunitoSansBold();

    const rowsPerPage = 30;
    for (int page = 0; page < (items.length / rowsPerPage).ceil(); page++) {
      final pageItems =
          items.skip(page * rowsPerPage).take(rowsPerPage).toList();
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(24),
          build: (pw.Context ctx) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        if (logoBytes != null) ...[
                          pw.Container(
                            width: 36,
                            height: 36,
                            child: pw.Image(
                              pw.MemoryImage(logoBytes),
                              fit: pw.BoxFit.contain,
                            ),
                          ),
                          pw.SizedBox(width: 10),
                        ],
                        pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text('Physical Stocktake Sheet',
                                style: pw.TextStyle(font: fontBold, fontSize: 16)),
                            pw.Text('Chowking Restaurant Management',
                                style: pw.TextStyle(
                                    font: font,
                                    fontSize: 9,
                                    color: PdfColors.grey700)),
                          ],
                        ),
                      ],
                    ),
                    pw.Text(dateStr,
                        style: pw.TextStyle(
                            font: font,
                            fontSize: 11,
                            color: PdfColors.grey600)),
                  ],
                ),
                pw.SizedBox(height: 4),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('Branch: $branchName',
                        style: pw.TextStyle(font: font, fontSize: 12)),
                    pw.Text(
                        'Recorder: ${userScope.displayName.isNotEmpty ? userScope.displayName : (userScope.userEmail.isNotEmpty ? userScope.userEmail : userScope.userIdentifier)}',
                        style: pw.TextStyle(font: font, fontSize: 12)),
                  ],
                ),
                pw.SizedBox(height: 12),
                pw.Divider(thickness: 0.5),
                pw.SizedBox(height: 8),
                pw.TableHelper.fromTextArray(
                  context: ctx,
                  headerStyle: pw.TextStyle(font: fontBold, fontSize: 12),
                  cellStyle: pw.TextStyle(font: font, fontSize: 12),
                  headerDecoration:
                      const pw.BoxDecoration(color: PdfColors.grey200),
                  cellHeight: 22,
                  columnWidths: {
                    0: const pw.FlexColumnWidth(3),
                    1: const pw.FlexColumnWidth(2),
                    2: const pw.FlexColumnWidth(1),
                    3: const pw.FlexColumnWidth(1.5),
                    4: const pw.FlexColumnWidth(1.5),
                    5: const pw.FlexColumnWidth(2),
                  },
                  headers: [
                    'Ingredient',
                    'Category',
                    'Unit',
                    'System Qty',
                    'Actual Count',
                    'Notes'
                  ],
                  data: pageItems.map((item) {
                    final stock = item.getStock(_stocktakeBranchId(branchIds));
                    return [
                      item.name,
                      IngredientModel.categoryLabel(item.category),
                      item.unit,
                      stock.toStringAsFixed(2),
                      '',
                      '',
                    ];
                  }).toList(),
                ),
                pw.Spacer(),
                pw.Divider(thickness: 0.5),
                pw.SizedBox(height: 8),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('Signature: ____________________________',
                        style: pw.TextStyle(font: font, fontSize: 12)),
                    pw.Text('Powered by QORE ERP',
                        style: pw.TextStyle(
                            font: font,
                            fontSize: 10,
                            color: PdfColors.grey700)),
                    pw.Text(
                        'Page ${page + 1} of ${(items.length / rowsPerPage).ceil()}',
                        style: pw.TextStyle(
                            font: font,
                            fontSize: 12,
                            color: PdfColors.grey500)),
                  ],
                ),
              ],
            );
          },
        ),
      );
    }

    await Printing.layoutPdf(
      onLayout: (format) async => pdf.save(),
      name: 'Stocktake_${DateFormat('yyyyMMdd').format(DateTime.now())}',
    );
  }

  void _exportStocktakeCsv(BuildContext context, List<IngredientModel> items,
      List<String> branchIds) {
    final rows = <List<dynamic>>[
      if (_blindCountMode)
        [
          'Ingredient',
          'Category',
          'Unit',
          'Actual Count',
          'Reason',
          'Notes',
        ]
      else
        [
          'Ingredient',
          'Category',
          'Unit',
          'System Stock',
          'Actual Count',
          'Variance',
          'Variance %',
          'Reason',
          'Notes',
        ],
    ];

    for (final item in items) {
      final systemStock = item.getStock(_stocktakeBranchId(branchIds));
      final actualText = (_actualControllers[item.id]?.text ?? '').trim();
      final parsedActual = double.tryParse(actualText);
      final reason = _reasons[item.id] ?? 'Select reason...';
      final notes = (_noteControllers[item.id]?.text ?? '').trim();

      if (_blindCountMode) {
        rows.add([
          item.name,
          IngredientModel.categoryLabel(item.category),
          item.unit,
          parsedActual != null ? parsedActual.toStringAsFixed(2) : '',
          reason == 'Select reason...' ? '' : reason,
          notes,
        ]);
      } else {
        final actual = parsedActual ?? systemStock;
        final variance = actual - systemStock;
        final variancePct = systemStock.abs() > 0.0001
            ? ((variance / systemStock.abs()) * 100)
            : (variance.abs() > 0.0001 ? 100.0 : 0.0);
        rows.add([
          item.name,
          IngredientModel.categoryLabel(item.category),
          item.unit,
          systemStock.toStringAsFixed(2),
          actual.toStringAsFixed(2),
          variance.toStringAsFixed(2),
          '${variancePct.toStringAsFixed(3)}%',
          reason == 'Select reason...' ? '' : reason,
          notes,
        ]);
      }
    }

    CsvExportService.exportStocktakeFromRows(context, rows);
  }

  Widget _buildActionBar(List<IngredientModel> allItems,
      UserScopeService userScope, String draftKey, List<String> branchIds) {
    return Container(
      height: 80,
      padding: const EdgeInsets.symmetric(horizontal: 32),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
          Row(
            children: [
              _actionBtn('Print Sheet', Icons.print, onTap: () {
                if (branchIds.isEmpty || allItems.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('No stocktake data to print.'),
                      backgroundColor: Colors.orange,
                    ),
                  );
                  return;
                }
                _printStocktakeSheet(allItems, branchIds, userScope);
              }),
              const SizedBox(width: 16),
              _actionBtn('Export CSV', Icons.cloud_download, onTap: () {
                if (branchIds.isEmpty || allItems.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('No stocktake data available to export.'),
                      backgroundColor: Colors.orange,
                    ),
                  );
                  return;
                }
                _exportStocktakeCsv(context, allItems, branchIds);
              }),
            ],
          ),
          Row(
            children: [
              OutlinedButton(
                onPressed:
                    _isSavingDraft ? null : () => _saveDraft(context, draftKey),
                style: OutlinedButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
                  side: const BorderSide(color: Color(0x3317CF54)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                child: _isSavingDraft
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Theme.of(context).colorScheme.primary))
                    : Text('Save Progress',
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.primary,
                            fontWeight: FontWeight.bold)),
              ),
              const SizedBox(width: 16),
              ElevatedButton(
                onPressed: _isConfirming || allItems.isEmpty
                    ? null
                    : () => _confirmStocktake(
                        context: context,
                        items: allItems,
                        userScope: userScope,
                        draftKey: draftKey,
                        branchIds: branchIds),
                style: ElevatedButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                child: _isConfirming
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color:
                                Theme.of(context).brightness == Brightness.dark
                                    ? const Color(0xFF303134)
                                    : Colors.white))
                    : Text('Submit Stocktake',
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ],
      ),
    ),
  ),
),
);
  }

  Widget _th(String text) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Text(text.toUpperCase(),
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withOpacity(0.6),
                letterSpacing: 1)),
      );

  Widget _td(String text, {bool isMono = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Text(text,
            style: TextStyle(
                fontSize: 13,
                color: color ?? Theme.of(context).textTheme.bodyMedium?.color,
                fontWeight: isMono ? FontWeight.bold : FontWeight.normal,
                fontFamily: isMono ? 'monospace' : null)),
      );

  Widget _iconButton(IconData icon,
      {bool hasBadge = false, VoidCallback? onTap, String? tooltip}) {
    Widget button = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(8)),
        child: Stack(
          children: [
            Icon(icon,
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withValues(alpha: 0.6),
                size: 22),
            if (hasBadge)
              Positioned(
                  top: 2,
                  right: 2,
                  child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          shape: BoxShape.circle))),
          ],
        ),
      ),
    );
    if (tooltip != null) {
      button = Tooltip(message: tooltip, child: button);
    }
    return button;
  }

  void _showHistoryDialog(String branchId) {
    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          width: (MediaQuery.sizeOf(context).width - 48).clamp(320.0, 900.0),
          height:
              (MediaQuery.sizeOf(context).height * 0.85).clamp(400.0, 780.0),
          decoration: BoxDecoration(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF121212)
                : Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
                color: Theme.of(context).dividerColor.withOpacity(0.2)),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 24,
                  offset: const Offset(0, 8))
            ],
          ),
          padding: const EdgeInsets.all(32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Stocktake History',
                          style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.5,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyLarge
                                  ?.color)),
                      Text('Review past physical counts and variance reports.',
                          style: TextStyle(
                              fontSize: 13,
                              color: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.color
                                  ?.withOpacity(0.6))),
                    ],
                  ),
                  IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close)),
                ],
              ),
              const SizedBox(height: 32),
              Expanded(
                child: StatefulBuilder(
                  builder: (context, setDialogState) {
                    final historyStream = FirebaseFirestore.instance
                        .collection(AppConstants.collectionStocktakes)
                        .where('branchIds', arrayContains: branchId)
                        .orderBy('createdAt', descending: true)
                        .limit(20)
                        .snapshots();

                    return StreamBuilder<QuerySnapshot>(
                      stream: historyStream,
                      builder: (context, snapshot) {
                        if (snapshot.hasError) {
                          return Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.error_outline,
                                    color: Colors.red, size: 48),
                                const SizedBox(height: 16),
                                Text('History unavailable',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyLarge
                                            ?.color)),
                                const SizedBox(height: 8),
                                Text(
                                    'Stocktake history could not be loaded right now. Refresh the screen and try again.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(context)
                                            .textTheme
                                            .bodyMedium
                                            ?.color
                                            ?.withOpacity(0.6))),
                              ],
                            ),
                          );
                        }
                        if (snapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const Center(
                              child: CircularProgressIndicator());
                        }

                        final docs = snapshot.data?.docs ?? [];
                        if (docs.isEmpty) {
                          return const Center(
                              child: Text('No history found for this branch.'));
                        }

                        return ListView.separated(
                          itemCount: docs.length,
                          separatorBuilder: (_, __) => const Divider(),
                          itemBuilder: (context, index) {
                            final rawData = docs[index].data();
                            final data = rawData is Map
                                ? Map<String, dynamic>.from(rawData)
                                : <String, dynamic>{};
                            final date = SafeFirestoreValue.timestamp(
                                    data['createdAt']) ??
                                DateTime.now();
                            final status =
                                data['status'] as String? ?? 'completed';
                            final recorder =
                                data['recordedBy'] as String? ?? 'Unknown';
                            final approvedBy = data['approvedBy'] as String?;
                            final rejectedBy = data['rejectedBy'] as String?;
                            final rejectionReason =
                                data['rejectionReason'] as String?;
                            final items = data['items'] as List? ?? [];
                            final totalVariance =
                                (data['totalVarianceValue'] as num?)
                                        ?.toDouble() ??
                                    0.0;
                            final adjustedCount = items
                                .where((i) =>
                                    ((i['variance'] as num?)?.toDouble() ?? 0.0)
                                        .abs() >
                                    0.001)
                                .length;

                            return ExpansionTile(
                              title: Row(
                                children: [
                                  Text(
                                      DateFormat('MMM d, yyyy - h:mm a')
                                          .format(date),
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          color: Theme.of(context)
                                              .textTheme
                                              .bodyLarge
                                              ?.color)),
                                  const SizedBox(width: 12),
                                  _statusChip(status),
                                ],
                              ),
                              subtitle: Text(
                                  'Recorded by: $recorder | Items Adjusted: $adjustedCount | Variance: ${CurrencyFormatter.format(totalVariance)}',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.color
                                          ?.withOpacity(0.6))),
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.color
                                        ?.withOpacity(0.03),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (approvedBy != null)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                              bottom: 8.0),
                                          child: Text(
                                              '✅ Approved by: $approvedBy',
                                              style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                  color: Colors.green)),
                                        ),
                                      if (rejectedBy != null)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                              bottom: 8.0),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text('❌ Rejected by: $rejectedBy',
                                                  style: const TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      color: Colors.red)),
                                              if (rejectionReason != null)
                                                Text('Reason: $rejectionReason',
                                                    style: const TextStyle(
                                                        fontSize: 12,
                                                        fontStyle:
                                                            FontStyle.italic,
                                                        color: Colors.grey)),
                                            ],
                                          ),
                                        ),
                                      Table(
                                        columnWidths: const {
                                          0: FlexColumnWidth(2),
                                          1: FlexColumnWidth(1),
                                          2: FlexColumnWidth(1),
                                          3: FlexColumnWidth(1),
                                        },
                                        children: [
                                          TableRow(
                                            children: [
                                              _th('Ingredient'),
                                              _th('System'),
                                              _th('Actual'),
                                              _th('Variance'),
                                            ],
                                          ),
                                          ...items.map((item) {
                                            final v = (item['variance'] as num?)
                                                    ?.toDouble() ??
                                                0.0;
                                            return TableRow(
                                              children: [
                                                _td(item['ingredientName'] ??
                                                    'Unknown'),
                                                _td((item['systemStock']
                                                            as num?)
                                                        ?.toDouble()
                                                        .toStringAsFixed(2) ??
                                                    '0.00'),
                                                _td((item['actualCount']
                                                            as num?)
                                                        ?.toDouble()
                                                        .toStringAsFixed(2) ??
                                                    '0.00'),
                                                _td(v.toStringAsFixed(2),
                                                    color: v < 0
                                                        ? Colors.red
                                                        : (v > 0
                                                            ? Colors.green
                                                            : null)),
                                              ],
                                            );
                                          }),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statusChip(String status) {
    Color color = Colors.green;
    if (status == 'pending_approval') color = Colors.orange;
    if (status == 'partial_failed' || status == 'stock_conflict') {
      color = Colors.deepOrange;
    }
    if (status == 'applying' || status == 'approving') color = Colors.blue;
    if (status == 'rejected') color = Colors.red;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color),
      ),
      child: Text(
        status.replaceAll('_', ' ').toUpperCase(),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
  }

  Widget _actionBtn(String label, IconData icon,
      {required VoidCallback onTap, bool isPrimary = false}) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: isPrimary ? primary : primary.withOpacity(0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: primary.withOpacity(0.2)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: isPrimary ? Colors.white : primary),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: isPrimary ? Colors.white : primary)),
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(Widget child,
      {EdgeInsets? padding, Color? borderColor, Color? bgColor}) {
    return Container(
      padding: padding ?? const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: bgColor ??
            (Theme.of(context).brightness == Brightness.dark
                    ? Colors.white.withOpacity(0.05)
                    : const Color(0xFFF1F5F9))
                .withOpacity(0.5),
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: borderColor ?? Theme.of(context).dividerColor),
      ),
      child: child,
    );
  }

  Widget _summaryRow(String label, String value,
      {Color? color, bool isBold = false}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.color
                      ?.withOpacity(0.6),
                  letterSpacing: 0.5),
              overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 8),
        Text(value,
            style: TextStyle(
                fontSize: isBold ? 18 : 13,
                fontWeight: isBold ? FontWeight.w900 : FontWeight.bold,
                color: color ?? Theme.of(context).textTheme.bodyLarge?.color)),
      ],
    );
  }

  void _ensureState(List<IngredientModel> items, List<String> branchIds) {
    final currentItemIds = items.map((i) => i.id).toSet();
    
    // Clean up orphaned controllers
    final orphanedKeys = _actualControllers.keys.where((k) => !currentItemIds.contains(k)).toList();
    for (final key in orphanedKeys) {
      _actualControllers[key]?.dispose();
      _noteControllers[key]?.dispose();
      _actualControllers.remove(key);
      _noteControllers.remove(key);
      _reasons.remove(key);
    }

    for (final i in items) {
      _actualControllers.putIfAbsent(
          i.id, () => TextEditingController(text: ''));
      _reasons.putIfAbsent(i.id, () => 'Select reason...');
      _noteControllers.putIfAbsent(i.id, () => TextEditingController());
    }
  }

  String _draftKey(List<String> branchIds, [UserScopeService? userScope]) {
    final userPart = userScope != null && userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : (userScope?.userEmail.isNotEmpty == true
            ? userScope!.userEmail
            : 'default_user');
    final cleanUser = userPart.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return 'stocktake_draft_v2_${cleanUser}_${branchIds.join("_")}';
  }

  Future<void> _loadDraftOnce(String key) async {
    if (_lastLoadedDraftKey == key) return;
    _lastLoadedDraftKey = key;

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) {
      if (mounted) {
        setState(() {
          for (final c in _actualControllers.values) {
            c.dispose();
          }
          _actualControllers.clear();
          for (final c in _noteControllers.values) {
            c.dispose();
          }
          _noteControllers.clear();
          _reasons.clear();
        });
      }
      return;
    }
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final counts = map['counts'] as Map<String, dynamic>? ?? {};
      final reasons = map['reasons'] as Map<String, dynamic>? ?? {};
      final notes = map['notes'] as Map<String, dynamic>? ?? {};

      final savedAtRaw = map['savedAt'] as String?;
      final savedAt = savedAtRaw != null ? DateTime.tryParse(savedAtRaw) : null;
      if (savedAt != null) {
        try {
          final snap = await FirebaseFirestore.instance
              .collection(AppConstants.collectionStocktakes)
              .where('status',
                  whereIn: ['completed', 'approved', 'pending_approval'])
              .orderBy('createdAt', descending: true)
              .limit(1)
              .get()
              .timeout(const Duration(seconds: 4));
          if (snap.docs.isNotEmpty) {
            final lastSubmittedAt = SafeFirestoreValue.timestamp(
              snap.docs.first.data()['createdAt'],
            );
            if (lastSubmittedAt != null && lastSubmittedAt.isAfter(savedAt)) {
              await prefs.remove(key);
              return;
            }
          }
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        counts.forEach((k, v) {
          if (_actualControllers.containsKey(k)) {
            _actualControllers[k]!.text = (v as num? ?? 0.0).toStringAsFixed(2);
          }
        });
        reasons.forEach((k, v) => _reasons[k] = v.toString());
        notes.forEach((k, v) {
          if (_noteControllers.containsKey(k)) {
            _noteControllers[k]!.text = v.toString();
          }
        });
      });
    } catch (_) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(key);
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Your previous draft could not be restored and has been cleared.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    }
  }

  Future<void> _saveDraft(BuildContext context, String key) async {
    setState(() => _isSavingDraft = true);
    try {
      final counts = <String, double>{};
      final reasons = <String, String>{};
      final notes = <String, String>{};

      for (final id in _actualControllers.keys) {
        final text = _actualControllers[id]?.text.trim() ?? '';
        if (text.isNotEmpty) {
          counts[id] = double.tryParse(text) ?? 0.0;
        }
        reasons[id] = _reasons[id] ?? '';
        notes[id] = _noteControllers[id]?.text.trim() ?? '';
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          key,
          jsonEncode({
            'counts': counts,
            'reasons': reasons,
            'notes': notes,
            'savedAt': DateTime.now().toIso8601String(),
          }));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: const Text('Progress saved'),
            backgroundColor: Theme.of(context).colorScheme.primary));
      }
    } finally {
      if (mounted) setState(() => _isSavingDraft = false);
    }
  }

  Future<void> _confirmStocktake({
    required BuildContext context,
    required List<IngredientModel> items,
    required UserScopeService userScope,
    required String draftKey,
    required List<String> branchIds,
  }) async {
    if (branchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select a branch before submitting stocktake.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    if (branchIds.length > 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Multi-branch stocktake is currently unsupported. Please select a single branch.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    _ensureState(items, branchIds);

    final Map<String, double> actualCountsMap = {};
    final Map<String, String> reasonsMap = {};
    final Map<String, String> notesMap = {};
    int matched = 0;
    int mismatched = 0;
    final List<String> skippedItems = [];
    final List<String> invalidItems = [];

    for (final i in items) {
      final rawText =
          (_actualControllers[i.id] ??= TextEditingController(text: ''))
              .text
              .trim();
      if (rawText.isEmpty) {
        skippedItems.add(i.name);
        continue;
      }
      final actual = double.tryParse(rawText);
      if (actual == null || !actual.isFinite || actual < 0) {
        invalidItems.add('${i.name} ("$rawText")');
        continue;
      }
      actualCountsMap[i.id] = actual;
      final reason = _reasons[i.id];
      reasonsMap[i.id] = (reason == null || reason == 'Select reason...') ? '' : reason;
      notesMap[i.id] =
          (_noteControllers[i.id] ??= TextEditingController()).text.trim();
      final diff = actual - i.getStock(_stocktakeBranchId(branchIds));
      if (diff.abs() < 0.0001 || diff.toStringAsFixed(3) == '0.000') {
        matched++;
      } else {
        mismatched++;
      }
    }

    if (invalidItems.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Fix invalid count(s) before submitting: ${invalidItems.take(4).join(', ')}${invalidItems.length > 4 ? '…' : ''}',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (skippedItems.isNotEmpty) {
      final submissionChoice = await showDialog<String>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('Uncounted Items Detected'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${skippedItems.length} item(s) have no count entered:',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 140),
                child: SingleChildScrollView(
                  child: Text(
                    skippedItems.join('\n'),
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'How would you like to proceed?',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.refresh, color: Colors.blue),
                title: const Text('Partial / Cycle Count', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                subtitle: const Text('Submit entered counts only; uncounted items remain unchanged.', style: TextStyle(fontSize: 11)),
                onTap: () => Navigator.pop(dialogCtx, 'partial'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.exposure_zero, color: Colors.orange),
                title: const Text('Full Stocktake (Zero Uncounted)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                subtitle: const Text('Set all uncounted items to 0 (Wall-to-wall stocktake).', style: TextStyle(fontSize: 11)),
                onTap: () => Navigator.pop(dialogCtx, 'zero'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, 'cancel'),
              child: const Text('Cancel & Return'),
            ),
          ],
        ),
      );

      if (submissionChoice == null || submissionChoice == 'cancel') return;
      if (!context.mounted) return;

      if (submissionChoice == 'zero') {
        for (final i in items) {
          if (!actualCountsMap.containsKey(i.id)) {
            actualCountsMap[i.id] = 0.0;
            reasonsMap[i.id] = 'Uncounted item zeroed out';
            notesMap[i.id] = 'Full stocktake default';
            final diff = 0.0 - i.getStock(_stocktakeBranchId(branchIds));
            if (diff.abs() < 0.0001) {
              matched++;
            } else {
              mismatched++;
            }
          }
        }
      }
    }

    final String dialogContent = _blindCountMode
        ? 'Submit physical counts for ${actualCountsMap.length} items?'
        : '$matched items matched.\n$mismatched items have discrepancies.\n\nProceed with updates?';

    if (!context.mounted) return;
    final proceed = await showDialog<bool>(
          context: context,
          builder: (dialogCtx) => AlertDialog(
            title: const Text('Submit Stocktake'),
            content: Text(dialogContent),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialogCtx, false),
                  child: const Text('Cancel')),
              ElevatedButton(
                  onPressed: () => Navigator.pop(dialogCtx, true),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary),
                  child: const Text('Confirm')),
            ],
          ),
        ) ??
        false;

    if (!proceed) return;
    setState(() => _isConfirming = true);
    try {
      final ingredientNamesMap = <String, String>{
        for (final i in items) i.id: i.name,
      };
      final stocktakeId = await _service.applyStocktake(
        branchIds: branchIds,
        recordedBy: _actorId(userScope),
        recordedByName: _actorName(userScope),
        recordedByEmail: userScope.userEmail,
        recordedByUid: userScope.userIdentifier,
        actualCounts: actualCountsMap,
        ingredientNames: ingredientNamesMap,
        reasons: reasonsMap,
        notes: notesMap,
      );

      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(draftKey);

      final stDoc = await FirebaseFirestore.instance
          .collection(AppConstants.collectionStocktakes)
          .doc(stocktakeId)
          .get();
      final status = stDoc.data()?['status'] ?? 'completed';
      final bool conflictDetected = stDoc.data()?['conflictDetected'] == true;
      final bool isPartialFailed = status == 'partial_failed';
      final bool isPending = status == 'pending_approval';
      final bool isQueuedOffline = status == 'queued_offline';

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            duration: const Duration(seconds: 6),
            content: Row(
              children: [
                Icon(
                  conflictDetected || isPending || isPartialFailed
                      ? Icons.warning_amber_rounded
                      : isQueuedOffline
                          ? Icons.cloud_off
                          : Icons.check_circle_outline,
                  color: Colors.white,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    conflictDetected
                        ? 'Concurrent stock movement detected while counting. Held for manager review in Pending Approvals.'
                        : isPartialFailed
                            ? 'Stocktake partially applied due to an interruption. Resume it safely from Pending Approvals.'
                            : isPending
                                ? 'Stocktake submitted. Some items exceed variance thresholds and are PENDING APPROVAL.'
                                : isQueuedOffline
                                    ? 'Stocktake saved offline. Inventory will update when this device reconnects.'
                                    : 'Stocktake completed successfully!',
                  ),
                ),
              ],
            ),
            backgroundColor: isPartialFailed
                ? Colors.deepOrange
                : (conflictDetected || isPending)
                    ? Colors.orange
                    : isQueuedOffline
                        ? Colors.blueGrey
                        : Theme.of(context).colorScheme.primary));

        for (final c in _actualControllers.values) {
          c.clear();
        }
        for (final c in _noteControllers.values) {
          c.clear();
        }
        _reasons.clear();
      }
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(
          context,
          Exception(InventoryService.displayError(e)),
          title: 'Notice',
        );
      }
    } finally {
      if (mounted) setState(() => _isConfirming = false);
    }
  }
}
