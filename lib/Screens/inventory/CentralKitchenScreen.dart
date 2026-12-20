import 'dart:async';
import 'dart:math';
import 'dart:ui' show PointerDeviceKind;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../constants.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../main.dart';
import '../../Models/IngredientModel.dart';
import '../../services/inventory/central_kitchen_service.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../services/inventory/transfer_packing_slip_pdf_service.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../utils/currency_formatter.dart';
import '../../services/core/screen_action_service.dart';
import '../../utils/responsive_helper.dart';
import '../../services/core/global_search_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/pos/bulk_order_model.dart';
import '../../services/pos/bulk_order_service.dart';
import '../../services/inventory/dish_stock_service.dart';
import '../../Widgets/large_segmented_tabs.dart';
import 'components/production_batches_tab.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// CENTRAL KITCHEN DASHBOARD
/// ═══════════════════════════════════════════════════════════════════════════
/// Full-featured dashboard for managing stock transfers between the Central
/// Kitchen and branches. Features:
///   • Transfer creation wizard
///   • Pending transfers queue (approve/reject)
///   • Incoming transfers (receive)
///   • Transfer history with filters
///   • Quick stats (outgoing, incoming, pending, in-transit)
/// ═══════════════════════════════════════════════════════════════════════════
class CentralKitchenScreen extends StatefulWidget {
  const CentralKitchenScreen({super.key});

  @override
  State<CentralKitchenScreen> createState() => _CentralKitchenScreenState();
}

class _CentralKitchenScreenState extends State<CentralKitchenScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final CentralKitchenService _ckService = CentralKitchenService();
  bool _isTableView = true;

  // Single shared transfer subscription powering KPI row + all 4 transfer tabs.
  StreamSubscription<List<Map<String, dynamic>>>? _transfersSub;
  String _transfersScopeKey = '';
  List<Map<String, dynamic>>? _sharedTransfers;
  Object? _sharedTransfersError;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
  }

  void _ensureTransfersStream(List<String> branchIds, bool isSuperAdmin) {
    final sorted = List<String>.from(branchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin';
    if (_transfersScopeKey == key && _transfersSub != null) return;
    _transfersScopeKey = key;
    final oldSub = _transfersSub;
    _transfersSub = null;
    if (oldSub != null) {
      Future.microtask(oldSub.cancel);
    }
    _sharedTransfers = null;
    _sharedTransfersError = null;
    _transfersSub = _ckService
        .streamTransfers(branchIds, isSuperAdmin: isSuperAdmin)
        .listen(
      (data) {
        if (!mounted || _transfersScopeKey != key) return;
        setState(() {
          _sharedTransfers = data;
          _sharedTransfersError = null;
        });
      },
      onError: (Object error) {
        if (!mounted || _transfersScopeKey != key) return;
        setState(() {
          _sharedTransfersError = error;
        });
      },
    );
  }

  @override
  void dispose() {
    _transfersSub?.cancel();
    _tabController.dispose();
    super.dispose();
  }

  Widget _buildViewModeButton({
    required IconData icon,
    required String tooltip,
    required bool isSelected,
    required Color primary,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? primary : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 18,
            color: isSelected
                ? Colors.white
                : (isDark ? Colors.white70 : Colors.grey.shade700),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final isDesktop = ResponsiveHelper.isLargeWorkspace(context);
    final actionService = context.watch<ScreenActionService>();
    final searchService = context.watch<GlobalSearchService>();
    final currentSearchQuery = searchService.query;
    _ensureTransfersStream(filterBranchIds, userScope.isSuperAdmin);

    if (actionService.pendingAction == ScreenAction.newTransfer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        actionService.clearAction();
        _showCreateTransferDialog(context);
      });
    }

    // ✅ Set background to transparent so MainScreen's white container shows through
    final colors = context.appColors;

    // Background transparent with NestedScrollView so KPI cards and toggle scroll with content
    return Container(
      color: Colors.transparent,
      child: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // â”€â”€ Header (Hidden on Desktop because MainScreen has its own AppBar) â”€â”€
                if (!isDesktop)
                  Container(
                    padding: EdgeInsets.fromLTRB(
                      ResponsiveHelper.isCompactWithinLarge(context) ? 16 : 32,
                      ResponsiveHelper.isCompactWithinLarge(context) ? 16 : 28,
                      ResponsiveHelper.isCompactWithinLarge(context) ? 16 : 32,
                      0,
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: primary.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(Icons.factory, color: primary, size: 24),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'CENTRAL KITCHEN',
                                style: theme.textTheme.headlineMedium?.copyWith(
                                  fontWeight: FontWeight.w900,
                                  color: theme.textTheme.bodyLarge?.color,
                                  letterSpacing: -0.5,
                                ),
                              ),
                              Text(
                                'Manage production, stock transfers & branch distribution',
                                style: TextStyle(
                                  color: theme.textTheme.bodySmall?.color,
                                  fontWeight: FontWeight.w500,
                                  fontSize: 13,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        ElevatedButton.icon(
                          onPressed: () => _showCreateTransferDialog(context),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('NEW TRANSFER'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 16,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            elevation: 0,
                            textStyle: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 20),

                // â”€â”€ Stats Row (KPI Cards) â”€â”€
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal:
                        ResponsiveHelper.isCompactWithinLarge(context) ? 16 : 32,
                  ),
                  child: _StatsRow(
                    transfers: _sharedTransfers,
                    error: _sharedTransfersError,
                    primary: primary,
                  ),
                ),
                SizedBox(
                  height: ResponsiveHelper.isCompactWithinLarge(context) ? 14 : 20,
                ),

                // â”€â”€ Tab Bar Toggle & View Switcher â”€â”€
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal:
                        ResponsiveHelper.isCompactWithinLarge(context) ? 16 : 32,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: QoreLargeTabControllerBar(
                          controller: _tabController,
                          compact: !isDesktop,
                          labels: const [
                            'All Transfers',
                            'Pending Approval',
                            'Incoming',
                            'History',
                            'Production',
                          ],
                          icons: const [
                            Icons.sync_alt_rounded,
                            Icons.pending_actions_rounded,
                            Icons.move_to_inbox_rounded,
                            Icons.history_rounded,
                            Icons.precision_manufacturing_rounded,
                          ],
                        ),
                      ),
                      if (isDesktop) ...[
                        const SizedBox(width: 16),
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: colors.surfaceSubtle,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: colors.border.withValues(alpha: 0.6),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _buildViewModeButton(
                                icon: Icons.table_rows_rounded,
                                tooltip: 'Table View',
                                isSelected: _isTableView,
                                primary: primary,
                                isDark: isDark,
                                onTap: () => setState(() => _isTableView = true),
                              ),
                              const SizedBox(width: 4),
                              _buildViewModeButton(
                                icon: Icons.grid_view_rounded,
                                tooltip: 'Grid Cards View',
                                isSelected: !_isTableView,
                                primary: primary,
                                isDark: isDark,
                                onTap: () => setState(() => _isTableView = false),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],
            ),
          ),
        ],
        body: TabBarView(
          controller: _tabController,
          children: [
            _AllTransfersTab(
              transfers: _sharedTransfers,
              error: _sharedTransfersError,
              ckService: _ckService,
              userEmail: userScope.userEmail,
              searchQuery: currentSearchQuery,
              isTableView: _isTableView && isDesktop,
            ),
            _PendingApprovalTab(
              transfers: _sharedTransfers,
              error: _sharedTransfersError,
              branchIds: filterBranchIds,
              ckService: _ckService,
              userEmail: userScope.userEmail,
              isSuperAdmin: userScope.isSuperAdmin,
              searchQuery: currentSearchQuery,
              isTableView: _isTableView && isDesktop,
            ),
            _IncomingTab(
              transfers: _sharedTransfers,
              error: _sharedTransfersError,
              branchIds: filterBranchIds,
              ckService: _ckService,
              userEmail: userScope.userEmail,
              isSuperAdmin: userScope.isSuperAdmin,
              searchQuery: currentSearchQuery,
              isTableView: _isTableView && isDesktop,
            ),
            _HistoryTab(
              transfers: _sharedTransfers,
              error: _sharedTransfersError,
              ckService: _ckService,
              searchQuery: currentSearchQuery,
              isTableView: _isTableView && isDesktop,
            ),
            ProductionBatchesTab(
              branchIds: filterBranchIds,
              isSuperAdmin: userScope.isSuperAdmin,
              userEmail: userScope.userEmail,
              searchQuery: currentSearchQuery,
            ),
          ],
        ),
      ),
    );
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  CREATE TRANSFER DIALOG
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  void _showCreateTransferDialog(BuildContext context) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _CreateTransferDialog(ckService: _ckService),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  STATS ROW
// ═══════════════════════════════════════════════════════════════════════════
class _StatsRow extends StatelessWidget {
  final List<Map<String, dynamic>>? transfers;
  final Object? error;
  final Color primary;

  const _StatsRow({
    required this.transfers,
    required this.error,
    required this.primary,
  });

  Widget _buildScrollableCardRow(BuildContext context, List<Widget> cards) {
    const double minCardWidth = 240.0;
    const double spacing = 16.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalSpacing = spacing * (cards.length - 1);
        final totalMinWidth = (minCardWidth * cards.length) + totalSpacing;
        final bool canFit = constraints.maxWidth >= totalMinWidth;

        final Widget content = canFit
            ? SizedBox(
                width: constraints.maxWidth,
                child: Row(
                  children: [
                    for (int i = 0; i < cards.length; i++) ...[
                      Expanded(child: cards[i]),
                      if (i != cards.length - 1) const SizedBox(width: spacing),
                    ],
                  ],
                ),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < cards.length; i++) ...[
                    SizedBox(width: minCardWidth, child: cards[i]),
                    if (i != cards.length - 1) const SizedBox(width: spacing),
                  ],
                ],
              );

        return ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            dragDevices: {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad,
              PointerDeviceKind.stylus,
            },
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: content,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (error != null) {
      return _buildUnavailableStats(theme, context);
    }
    if (transfers == null) {
      return _buildLoadingStats(theme, context);
    }
    final list = transfers!;
    final pending = list
        .where((t) => t['status'] == AppConstants.transferStatusPending)
        .length;
    final inTransit = list
        .where((t) => t['status'] == AppConstants.transferStatusInTransit)
        .length;
    final received = list
        .where((t) =>
            t['status'] == AppConstants.transferStatusReceived ||
            t['status'] == 'received_with_variance')
        .length;
    final total = list.length;

    final cards = [
      _StatCard(
          label: 'Total Transfers',
          value: '$total',
          icon: Icons.swap_horiz,
          color: primary,
          theme: theme),
      _StatCard(
          label: 'Pending Approval',
          value: '$pending',
          icon: Icons.pending_actions,
          color: Colors.orange,
          theme: theme),
      _StatCard(
          label: 'In Transit',
          value: '$inTransit',
          icon: Icons.local_shipping,
          color: Colors.blue,
          theme: theme),
      _StatCard(
          label: 'Received',
          value: '$received',
          icon: Icons.check_circle,
          color: Colors.green,
          theme: theme),
    ];

    return _buildScrollableCardRow(context, cards);
  }

  Widget _buildLoadingStats(ThemeData theme, BuildContext context) {
    final cards = [
      _StatCard(
          label: 'Total Transfers',
          value: '...',
          icon: Icons.swap_horiz,
          color: primary,
          theme: theme),
      _StatCard(
          label: 'Pending Approval',
          value: '...',
          icon: Icons.pending_actions,
          color: Colors.orange,
          theme: theme),
      _StatCard(
          label: 'In Transit',
          value: '...',
          icon: Icons.local_shipping,
          color: Colors.blue,
          theme: theme),
      _StatCard(
          label: 'Received',
          value: '...',
          icon: Icons.check_circle,
          color: Colors.green,
          theme: theme),
    ];
    return _buildScrollableCardRow(context, cards);
  }

  Widget _buildUnavailableStats(ThemeData theme, BuildContext context) {
    final cards = [
      _StatCard(
          label: 'Total Transfers',
          value: '--',
          icon: Icons.swap_horiz,
          color: primary,
          theme: theme),
      _StatCard(
          label: 'Pending Approval',
          value: '--',
          icon: Icons.pending_actions,
          color: Colors.orange,
          theme: theme),
      _StatCard(
          label: 'In Transit',
          value: '--',
          icon: Icons.local_shipping,
          color: Colors.blue,
          theme: theme),
      _StatCard(
          label: 'Received',
          value: '--',
          icon: Icons.check_circle,
          color: Colors.green,
          theme: theme),
    ];
    return _buildScrollableCardRow(context, cards);
  }
}

// ✅ PREMIUM KPI CARD: Exact match to RidersScreenLarge (Clean white floating box)
class _StatCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final ThemeData theme;

  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.25)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24), // Matches all wrappers
        border: Border.all(
          color: isDark
              ? const Color(0xFF3C4043).withOpacity(0.15)
              : color.withOpacity(0.15), // Hint of color on the border
          width: 1,
        ),
        boxShadow: premiumShadow, // Deep elevated shadow
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: theme.textTheme.bodyMedium?.color
                        ?.withOpacity(isDark ? 0.8 : 0.5),
                  ),
                ),
              ),
              Icon(
                icon,
                color: color.withOpacity(
                    isDark ? 0.8 : 0.6), // Subtle hint of color for the icon
                size: 20,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w900,
              color: theme.textTheme.bodyLarge?.color,
              letterSpacing: -1.0,
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  ALL TRANSFERS TAB
// ═══════════════════════════════════════════════════════════════════════════
class _AllTransfersTab extends StatelessWidget {
  final List<Map<String, dynamic>>? transfers;
  final Object? error;
  final CentralKitchenService ckService;
  final String userEmail;
  final String searchQuery;
  final bool isTableView;

  const _AllTransfersTab({
    required this.transfers,
    required this.error,
    required this.ckService,
    required this.userEmail,
    required this.searchQuery,
    this.isTableView = false,
  });

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return LargeScreenErrorState(
        title: 'Transfers could not load',
        message:
            'Refresh this screen. If transfers still do not load, contact an admin.',
        source: 'CentralKitchenScreen.allTransfers',
        error: error,
      );
    }
    if (transfers == null) {
      return const SingleChildScrollView(
        padding: EdgeInsets.all(24),
        child: QoreListCardSkeleton(count: 5, padding: EdgeInsets.zero),
      );
    }
    if (transfers!.isEmpty) {
      return _buildEmptyState(context, 'No transfers yet',
          'Create your first stock transfer to distribute inventory.');
    }
    return _TransferListView(
      transfers: transfers!,
      ckService: ckService,
      userEmail: userEmail,
      searchQuery: searchQuery,
      isTableView: isTableView,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  PENDING APPROVAL TAB
//  Shows transfers WHERE this branch is the SOURCE (needs to approve/dispatch)
// ═══════════════════════════════════════════════════════════════════════════
class _PendingApprovalTab extends StatelessWidget {
  final List<Map<String, dynamic>>? transfers;
  final Object? error;
  final List<String> branchIds;
  final CentralKitchenService ckService;
  final bool isSuperAdmin;
  final String userEmail;
  final String searchQuery;
  final bool isTableView;

  const _PendingApprovalTab({
    required this.transfers,
    required this.error,
    required this.branchIds,
    required this.ckService,
    required this.userEmail,
    required this.isSuperAdmin,
    required this.searchQuery,
    this.isTableView = false,
  });

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return _buildEmptyState(context, 'Transfers unavailable',
          'Pending transfers could not be refreshed. Please try again.');
    }
    if (transfers == null) {
      return const SingleChildScrollView(
        padding: EdgeInsets.all(24),
        child: QoreListCardSkeleton(count: 5, padding: EdgeInsets.zero),
      );
    }
    final filtered = transfers!.where((t) {
      if (t['status'] != AppConstants.transferStatusPending) return false;
      if (isSuperAdmin && branchIds.isEmpty) return true;
      final sourceId = (t['sourceBranchId'] ?? '').toString();
      return branchIds.contains(sourceId);
    }).toList();
    if (filtered.isEmpty) {
      return _buildEmptyState(context, 'No pending transfers',
          'Transfers you need to approve will appear here.');
    }
    return _TransferListView(
      transfers: filtered,
      ckService: ckService,
      userEmail: userEmail,
      showApproveActions: true,
      searchQuery: searchQuery,
      isTableView: isTableView,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  INCOMING TAB
//  Shows transfers WHERE this branch is the DESTINATION (needs to receive)
// ═══════════════════════════════════════════════════════════════════════════
class _IncomingTab extends StatelessWidget {
  final List<Map<String, dynamic>>? transfers;
  final Object? error;
  final List<String> branchIds;
  final CentralKitchenService ckService;
  final String userEmail;
  final bool isSuperAdmin;
  final String searchQuery;
  final bool isTableView;

  const _IncomingTab({
    required this.transfers,
    required this.error,
    required this.branchIds,
    required this.ckService,
    required this.userEmail,
    required this.isSuperAdmin,
    required this.searchQuery,
    this.isTableView = false,
  });

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return _buildEmptyState(context, 'Incoming transfers unavailable',
          'Incoming transfers could not be refreshed. Please try again.');
    }
    if (transfers == null) {
      return const SingleChildScrollView(
        padding: EdgeInsets.all(24),
        child: QoreListCardSkeleton(count: 5, padding: EdgeInsets.zero),
      );
    }
    final filtered = transfers!.where((t) {
      if (t['status'] != AppConstants.transferStatusInTransit) return false;
      if (isSuperAdmin && branchIds.isEmpty) return true;
      final destId = (t['destinationBranchId'] ?? '').toString();
      return branchIds.contains(destId);
    }).toList();
    if (filtered.isEmpty) {
      return _buildEmptyState(context, 'No incoming transfers',
          'Transfers being sent to this branch will appear here.');
    }
    return _TransferListView(
      transfers: filtered,
      ckService: ckService,
      userEmail: userEmail,
      showReceiveActions: true,
      searchQuery: searchQuery,
      isTableView: isTableView,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  HISTORY TAB
//  Shows received/cancelled transfers. Branch sees only their own history.
// ═══════════════════════════════════════════════════════════════════════════
class _HistoryTab extends StatelessWidget {
  final List<Map<String, dynamic>>? transfers;
  final Object? error;
  final CentralKitchenService ckService;
  final String searchQuery;
  final bool isTableView;

  const _HistoryTab({
    required this.transfers,
    required this.error,
    required this.ckService,
    required this.searchQuery,
    this.isTableView = false,
  });

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return _buildEmptyState(context, 'History unavailable',
          'Transfer history could not be refreshed. Please try again.');
    }
    if (transfers == null) {
      return const SingleChildScrollView(
        padding: EdgeInsets.all(24),
        child: QoreListCardSkeleton(count: 5, padding: EdgeInsets.zero),
      );
    }
    final filtered = transfers!
        .where((t) =>
            t['status'] == AppConstants.transferStatusReceived ||
            t['status'] == 'received_with_variance' ||
            t['status'] == AppConstants.transferStatusCancelled)
        .toList();
    if (filtered.isEmpty) {
      return _buildEmptyState(context, 'No history yet',
          'Completed transfers will appear here.');
    }
    return _TransferListView(
      transfers: filtered,
      ckService: ckService,
      userEmail: '',
      searchQuery: searchQuery,
      isTableView: isTableView,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  TRANSFER LIST VIEW (shared across tabs)
// ═══════════════════════════════════════════════════════════════════════════
String _safeText(dynamic value, [String fallback = '']) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? fallback : text;
}

double _safeTransferNumber(dynamic value) {
  if (value is num) {
    final parsed = value.toDouble();
    return parsed.isFinite ? parsed : 0.0;
  }
  if (value is String) {
    final parsed = double.tryParse(value.replaceAll(',', '').trim());
    if (parsed != null && parsed.isFinite) return parsed;
  }
  return 0.0;
}

DateTime? _safeTransferDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

List<Map<String, dynamic>> _safeTransferItems(dynamic raw) {
  if (raw is! Iterable) return <Map<String, dynamic>>[];
  return raw
      .whereType<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .toList();
}

class _TransferListView extends StatefulWidget {
  final List<Map<String, dynamic>> transfers;
  final CentralKitchenService ckService;
  final String userEmail;
  final bool showApproveActions;
  final bool showReceiveActions;
  final String searchQuery;
  final bool isTableView;

  const _TransferListView({
    required this.transfers,
    required this.ckService,
    required this.userEmail,
    this.showApproveActions = false,
    this.showReceiveActions = false,
    this.searchQuery = '',
    this.isTableView = false,
  });

  @override
  State<_TransferListView> createState() => _TransferListViewState();
}

class _TransferListViewState extends State<_TransferListView> {
  final Map<String, String> _processingActionByTransferId = {};
  final Map<String, String> _actionOperationIds = {};

  String _stableOpId(String transferId, String action) {
    final key = '$transferId:$action';
    return _actionOperationIds.putIfAbsent(
      key,
      () =>
          'ck_${action}_${transferId}_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(0x7fffffff).toRadixString(36)}',
    );
  }

  void _clearOpId(String transferId, String action) {
    _actionOperationIds.remove('$transferId:$action');
  }

  List<String> _transferBranchIds(String transferId) {
    final match = widget.transfers
        .where((t) => (t['id'] ?? '').toString() == transferId)
        .firstOrNull;
    if (match == null) return const [];
    return [
      (match['sourceBranchId'] ?? '').toString(),
      (match['destinationBranchId'] ?? '').toString(),
    ].where((id) => id.isNotEmpty).toList();
  }

  bool _isProcessing(String transferId) =>
      _processingActionByTransferId.containsKey(transferId);

  bool _isProcessingAction(String transferId, String action) =>
      _processingActionByTransferId[transferId] == action;

  bool _beginProcessing(String transferId, String action) {
    if (transferId.isEmpty || _isProcessing(transferId)) return false;
    setState(() => _processingActionByTransferId[transferId] = action);
    return true;
  }

  void _endProcessing(String transferId) {
    if (!mounted) return;
    setState(() => _processingActionByTransferId.remove(transferId));
  }

  Widget _actionIcon({
    required String transferId,
    required String action,
    required IconData icon,
    Color? color,
  }) {
    if (!_isProcessingAction(transferId, action)) {
      return Icon(icon, size: 16, color: color);
    }
    return SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        color: color ?? Colors.white,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;

    // ✅ Match Premium Setup
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.25)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    final filteredTransfers = widget.transfers.where((t) {
      if (widget.searchQuery.isEmpty) return true;
      final q = widget.searchQuery.toLowerCase();
      final transferNumber =
          (t['transferNumber'] ?? '').toString().toLowerCase();
      final sourceName = (t['sourceBranchName'] ?? '').toString().toLowerCase();
      final destName =
          (t['destinationBranchName'] ?? '').toString().toLowerCase();
      return transferNumber.contains(q) ||
          sourceName.contains(q) ||
          destName.contains(q);
    }).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;

        if (widget.isTableView && width >= 768) {
          return _buildTableView(
            filteredTransfers,
            isDark,
            cardBg,
            glassBorder,
            premiumShadow,
            primary,
            theme,
          );
        }

        final int columnsCount;
        if (width < 768) {
          columnsCount = 1;
        } else if (width < 1400) {
          columnsCount = 2;
        } else if (width < 2000) {
          columnsCount = 3;
        } else {
          columnsCount = 4;
        }

        final rowCount = (filteredTransfers.length / columnsCount).ceil();
        return ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
          itemCount: rowCount,
          itemBuilder: (context, rowIndex) {
            final startIndex = rowIndex * columnsCount;

            return Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int col = 0; col < columnsCount; col++) ...[
                    if (col > 0) const SizedBox(width: 16),
                    Expanded(
                      child: (startIndex + col < filteredTransfers.length)
                          ? _buildTransferCard(
                              filteredTransfers[startIndex + col],
                              isDark,
                              cardBg,
                              glassBorder,
                              premiumShadow,
                              primary,
                              theme,
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTableView(
    List<Map<String, dynamic>> transfers,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color primary,
    ThemeData theme,
  ) {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
      child: Container(
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: glassBorder, width: 1),
          boxShadow: premiumShadow,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            // Table Header
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withOpacity(0.04)
                    : Colors.black.withOpacity(0.02),
                border: Border(
                  bottom: BorderSide(color: glassBorder, width: 1),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: _buildTableHeaderCell('TRANSFER #', theme),
                  ),
                  Expanded(
                    flex: 2,
                    child: _buildTableHeaderCell('ROUTE (SOURCE → DEST)', theme),
                  ),
                  Expanded(
                    flex: 3,
                    child: _buildTableHeaderCell('ITEMS SUMMARY', theme),
                  ),
                  Expanded(
                    flex: 1,
                    child: _buildTableHeaderCell('TOTAL VALUE', theme),
                  ),
                  Expanded(
                    flex: 1,
                    child: _buildTableHeaderCell('STATUS', theme),
                  ),
                  Expanded(
                    flex: 2,
                    child: _buildTableHeaderCell('ACTIONS', theme, alignEnd: true),
                  ),
                ],
              ),
            ),
            // Table Rows
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: transfers.length,
              separatorBuilder: (context, index) =>
                  Divider(height: 1, color: glassBorder),
              itemBuilder: (context, index) {
                final t = transfers[index];
                return _buildTableRow(
                  t,
                  isDark,
                  primary,
                  theme,
                  glassBorder,
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTableHeaderCell(String title, ThemeData theme,
      {bool alignEnd = false}) {
    return Text(
      title,
      textAlign: alignEnd ? TextAlign.end : TextAlign.start,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.5,
        color: theme.textTheme.bodySmall?.color?.withOpacity(0.7),
      ),
    );
  }

  Widget _buildTableRow(
    Map<String, dynamic> t,
    bool isDark,
    Color primary,
    ThemeData theme,
    Color glassBorder,
  ) {
    final status = _safeText(t['status']);
    final items = _safeTransferItems(t['items']);
    final createdAt = _safeTransferDate(t['createdAt']);
    final transferNumber = _safeText(t['transferNumber'], 'Transfer');
    final transferId = (t['id'] ?? '').toString();
    final isBusy = _isProcessing(transferId);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final destBranchId = (t['destinationBranchId'] ?? '').toString();
    final sourceBranchId = (t['sourceBranchId'] ?? '').toString();
    final canReceive = widget.showReceiveActions ||
        userScope.isSuperAdmin ||
        userScope.branchIds.contains(destBranchId);
    final canApprove = widget.showApproveActions ||
        userScope.isSuperAdmin ||
        userScope.branchIds.contains(sourceBranchId);

    Color statusColor;
    IconData statusIcon;
    String statusLabel;
    switch (status) {
      case 'pending':
        statusColor = Colors.orange;
        statusIcon = Icons.pending_actions;
        statusLabel = 'PENDING';
        break;
      case 'in_transit':
        statusColor = Colors.blue;
        statusIcon = Icons.local_shipping;
        statusLabel = 'IN TRANSIT';
        break;
      case 'received':
        statusColor = Colors.green;
        statusIcon = Icons.check_circle;
        statusLabel = 'RECEIVED';
        break;
      case 'received_with_variance':
        statusColor = Colors.amber.shade700;
        statusIcon = Icons.warning_amber_rounded;
        statusLabel = 'RECEIVED (VARIANCE)';
        break;
      case 'cancelled':
        statusColor = Colors.red;
        statusIcon = Icons.cancel;
        statusLabel = 'CANCELLED';
        break;
      default:
        statusColor = Colors.grey;
        statusIcon = Icons.help;
        statusLabel = status.toUpperCase();
    }

    final hasFefo = t['batchAllocationsByIngredient'] != null &&
        (t['batchAllocationsByIngredient'] as Map).isNotEmpty;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _showTransferDetails(
          context: context,
          transfer: t,
          items: items,
          statusColor: statusColor,
          statusIcon: statusIcon,
          statusLabel: statusLabel,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Row(
            children: [
              // Transfer # & Date
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      transferNumber,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                    ),
                    if (createdAt != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        '${createdAt.day}/${createdAt.month}/${createdAt.year} ${createdAt.hour.toString().padLeft(2, '0')}:${createdAt.minute.toString().padLeft(2, '0')}',
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.textTheme.bodySmall?.color,
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // Route (Source -> Destination)
              Expanded(
                flex: 2,
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        _safeText(t['sourceBranchName'], 'Unknown'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: theme.textTheme.bodyMedium?.color,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Icon(Icons.arrow_forward, size: 12, color: primary),
                    ),
                    Flexible(
                      child: Text(
                        _safeText(t['destinationBranchName'], 'Unknown'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: theme.textTheme.bodyMedium?.color,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Items Summary
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${items.length} ${items.length == 1 ? 'item' : 'items'} (' +
                          items.take(2).map((i) => '${_safeText(i['itemName'] ?? i['ingredientName'])} x${_safeTransferNumber(i['quantity']).toStringAsFixed(1)}').join(', ') +
                          (items.length > 2 ? ' +${items.length - 2} more' : '') +
                          ')',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.textTheme.bodyMedium?.color,
                      ),
                    ),
                    if (hasFefo) ...[
                      const SizedBox(height: 2),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: const [
                          Icon(Icons.layers_outlined, size: 10, color: Colors.teal),
                          SizedBox(width: 3),
                          Text(
                            'FEFO Batches Assigned',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Colors.teal,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              // Total Cost / Value
              Expanded(
                flex: 1,
                child: Text(
                  '${AppConstants.currencySymbol}${_safeTransferNumber(t['totalCost']).toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: primary,
                  ),
                ),
              ),

              // Status Badge
              Expanded(
                flex: 1,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: statusColor.withOpacity(0.3),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(statusIcon, size: 12, color: statusColor),
                        const SizedBox(width: 4),
                        Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: statusColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Actions
              Expanded(
                flex: 2,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if ((widget.showApproveActions || canApprove) && status == 'pending') ...[
                      IconButton(
                        tooltip: 'Reject',
                        icon: _actionIcon(
                          transferId: transferId,
                          action: 'cancel',
                          icon: Icons.close,
                          color: Colors.red,
                        ),
                        onPressed: isBusy
                            ? null
                            : () => _cancelTransfer(context, transferId),
                      ),
                      const SizedBox(width: 4),
                      ElevatedButton.icon(
                        onPressed: isBusy
                            ? null
                            : () => _approveTransfer(context, transferId),
                        icon: _actionIcon(
                          transferId: transferId,
                          action: 'approve',
                          icon: Icons.check,
                        ),
                        label: Text(_isProcessingAction(transferId, 'approve')
                            ? 'Dispatching...'
                            : 'Dispatch'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8)),
                          elevation: 0,
                          textStyle: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (status == 'in_transit') ...[
                      if (canReceive) ...[
                        ElevatedButton.icon(
                          onPressed: isBusy
                              ? null
                              : () => _openReceiveInspectionDialog(context, t),
                          icon: _actionIcon(
                            transferId: transferId,
                            action: 'receive',
                            icon: Icons.inventory,
                          ),
                          label: Text(_isProcessingAction(transferId, 'receive')
                              ? 'Receiving...'
                              : 'Receive'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 8),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8)),
                            elevation: 0,
                            textStyle: const TextStyle(
                                fontSize: 11, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ] else ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.blue.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: Colors.blue.withOpacity(0.2)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.local_shipping_outlined,
                                  size: 12, color: Colors.blue),
                              const SizedBox(width: 4),
                              Text(
                                'Awaiting ${t['destinationBranchName'] ?? 'Receipt'}',
                                style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.blue),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                    OutlinedButton(
                      onPressed: () => _showTransferDetails(
                        context: context,
                        transfer: t,
                        items: items,
                        statusColor: statusColor,
                        statusIcon: statusIcon,
                        statusLabel: statusLabel,
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 8),
                        side: BorderSide(color: glassBorder),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                      child: Text(
                        'Details',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: theme.textTheme.bodyMedium?.color,
                        ),
                      ),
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

  Widget _buildTransferCard(
    Map<String, dynamic> t,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    Color primary,
    ThemeData theme,
  ) {
    final status = _safeText(t['status']);
    final items = _safeTransferItems(t['items']);
    final createdAt = _safeTransferDate(t['createdAt']);
    final transferNumber = _safeText(t['transferNumber'], 'Transfer');
    final transferId = (t['id'] ?? '').toString();
    final isBusy = _isProcessing(transferId);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final destBranchId = (t['destinationBranchId'] ?? '').toString();
    final sourceBranchId = (t['sourceBranchId'] ?? '').toString();
    final canReceive = widget.showReceiveActions ||
        userScope.isSuperAdmin ||
        userScope.branchIds.contains(destBranchId);
    final canApprove = widget.showApproveActions ||
        userScope.isSuperAdmin ||
        userScope.branchIds.contains(sourceBranchId);

    Color statusColor;
    IconData statusIcon;
    String statusLabel;
    switch (status) {
      case 'pending':
        statusColor = Colors.orange;
        statusIcon = Icons.pending_actions;
        statusLabel = 'PENDING';
        break;
      case 'in_transit':
        statusColor = Colors.blue;
        statusIcon = Icons.local_shipping;
        statusLabel = 'IN TRANSIT';
        break;
      case 'received':
        statusColor = Colors.green;
        statusIcon = Icons.check_circle;
        statusLabel = 'RECEIVED';
        break;
      case 'received_with_variance':
        statusColor = Colors.amber.shade700;
        statusIcon = Icons.warning_amber_rounded;
        statusLabel = 'RECEIVED (VARIANCE)';
        break;
      case 'cancelled':
        statusColor = Colors.red;
        statusIcon = Icons.cancel;
        statusLabel = 'CANCELLED';
        break;
      default:
        statusColor = Colors.grey;
        statusIcon = Icons.help;
        statusLabel = status.toUpperCase();
    }

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24), // ✅ Premium radius
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow, // ✅ Deep elevated shadow
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () => _showTransferDetails(
          context: context,
          transfer: t,
          items: items,
          statusColor: statusColor,
          statusIcon: statusIcon,
          statusLabel: statusLabel,
        ),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header row
              Row(children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(statusIcon, color: statusColor, size: 18),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(transferNumber,
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              color: theme.textTheme.bodyLarge?.color)),
                      const SizedBox(height: 4),
                      Row(children: [
                        Icon(Icons.factory,
                            size: 12,
                            color: theme.textTheme.bodySmall?.color),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            _safeText(t['sourceBranchName'], 'Unknown'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12,
                                color: theme.textTheme.bodySmall?.color),
                          ),
                        ),
                        Padding(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 8),
                          child: Icon(Icons.arrow_forward,
                              size: 12, color: primary),
                        ),
                        Icon(Icons.store,
                            size: 12,
                            color: theme.textTheme.bodySmall?.color),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            _safeText(
                                t['destinationBranchName'], 'Unknown'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12,
                                color: theme.textTheme.bodySmall?.color),
                          ),
                        ),
                      ]),
                    ],
                  ),
                ),
                // Status badge
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: statusColor.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(statusLabel,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: statusColor,
                          letterSpacing: 0.5)),
                ),
              ]),
              const SizedBox(height: 16),

              // ✅ Clean Inner Summary Box
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF202124)
                      : const Color(0xFFF9FAFB),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: glassBorder),
                ),
                child: Column(
                  children: [
                    ...items.take(3).map((item) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(children: [
                            Expanded(
                              child: Text(
                                  item['itemName'] ??
                                      item['ingredientName'] ??
                                      'Unknown Item',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                      color: theme
                                          .textTheme.bodyMedium?.color)),
                            ),
                            Text(
                                '${_safeTransferNumber(item['quantity']).toStringAsFixed(3)} ${_safeText(item['unit'])}',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color:
                                        theme.textTheme.bodyLarge?.color)),
                          ]),
                        )),
                    if (items.length > 3)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text('+${items.length - 3} more items',
                            style: TextStyle(
                                fontSize: 12,
                                fontStyle: FontStyle.italic,
                                color: theme.textTheme.bodySmall?.color)),
                      ),
                    if (t['batchAllocationsByIngredient'] != null &&
                        (t['batchAllocationsByIngredient'] as Map).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.teal.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: const [
                              Icon(Icons.layers_outlined,
                                  size: 11, color: Colors.teal),
                              SizedBox(width: 4),
                              Text(
                                'Batches & Expiry (FEFO) Transferred',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.teal,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              // Footer: date, cost, actions
              const SizedBox(height: 16),
              Wrap(
                spacing: 16,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (createdAt != null)
                    Text(
                      '${createdAt.day}/${createdAt.month}/${createdAt.year} ${createdAt.hour.toString().padLeft(2, '0')}:${createdAt.minute.toString().padLeft(2, '0')}',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: theme.textTheme.bodySmall?.color),
                    ),
                  Text(
                    '${AppConstants.currencySymbol}${_safeTransferNumber(t['totalCost']).toStringAsFixed(2)}',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: primary),
                  ),

                  // Approve/Reject actions
                  if ((widget.showApproveActions || canApprove) && status == 'pending') ...[
                    TextButton.icon(
                      onPressed: isBusy
                          ? null
                          : () => _cancelTransfer(context, transferId),
                      icon: _actionIcon(
                        transferId: transferId,
                        action: 'cancel',
                        icon: Icons.close,
                        color: Colors.red,
                      ),
                      label: Text(_isProcessingAction(transferId, 'cancel')
                          ? 'Rejecting...'
                          : 'Reject'),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.red,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        textStyle: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: isBusy
                          ? null
                          : () => _approveTransfer(context, transferId),
                      icon: _actionIcon(
                        transferId: transferId,
                        action: 'approve',
                        icon: Icons.check,
                      ),
                      label: Text(_isProcessingAction(transferId, 'approve')
                          ? 'Dispatching...'
                          : 'Approve & Dispatch'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        elevation: 0,
                        textStyle: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],

                  // Receive action
                  if (status == 'in_transit') ...[
                    if (canReceive)
                      ElevatedButton.icon(
                        onPressed: isBusy
                            ? null
                            : () => _openReceiveInspectionDialog(context, t),
                        icon: _actionIcon(
                          transferId: transferId,
                          action: 'receive',
                          icon: Icons.inventory,
                        ),
                        label: Text(_isProcessingAction(transferId, 'receive')
                            ? 'Receiving...'
                            : 'Mark Received'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 12),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                          elevation: 0,
                          textStyle: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w700),
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.blue.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                              color: Colors.blue.withOpacity(0.2)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.local_shipping_outlined,
                                size: 14, color: Colors.blue),
                            const SizedBox(width: 6),
                            Text(
                              'Awaiting receipt at ${_safeText(t['destinationBranchName'], 'destination')}',
                              style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.blue),
                            ),
                          ],
                        ),
                      ),
                  ],

                  // Cancel action for pending/in_transit
                  if (!canApprove &&
                      !canReceive &&
                      (status == 'pending' || status == 'in_transit'))
                    TextButton.icon(
                      onPressed: isBusy
                          ? null
                          : () => _cancelTransfer(context, transferId),
                      icon: _actionIcon(
                        transferId: transferId,
                        action: 'cancel',
                        icon: Icons.cancel_outlined,
                        color: Colors.red,
                      ),
                      label: Text(_isProcessingAction(transferId, 'cancel')
                          ? 'Cancelling...'
                          : 'Cancel'),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.red,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        textStyle: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _cleanError(Object e) {
    final raw = e.toString();
    if (raw.startsWith('Exception: ')) {
      return raw.replaceFirst('Exception: ', '');
    }
    if (raw.startsWith('Error: ')) return raw.replaceFirst('Error: ', '');
    return raw;
  }

  Future<void> _approveTransfer(BuildContext context, String transferId) async {
    if (!_beginProcessing(transferId, 'approve')) return;
    final messenger = ScaffoldMessenger.of(context);
    final opId = _stableOpId(transferId, 'approve');
    try {
      await widget.ckService.approveAndDispatch(
        transferId: transferId,
        approvedBy: widget.userEmail,
        operationId: opId,
        branchIds: _transferBranchIds(transferId),
      );
      _clearOpId(transferId, 'approve');
      if (mounted) {
        messenger.showSnackBar(const SnackBar(
          content: Text('Transfer approved and dispatched.'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (!context.mounted) return;
      showAppErrorDialog(context, Exception(_cleanError(e)));
    } finally {
      _endProcessing(transferId);
    }
  }

  void _openReceiveInspectionDialog(
      BuildContext context, Map<String, dynamic> transfer) {
    final transferId = (transfer['id'] ?? '').toString();
    final items = _safeTransferItems(transfer['items']);
    if (items.isEmpty) {
      _receiveTransfer(context, transferId);
      return;
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _ReceiveInspectionDialog(
        transfer: transfer,
        items: items,
        onConfirm: (receivedItems, notes) async {
          await _receiveTransfer(
            context,
            transferId,
            receivedItems: receivedItems,
            notes: notes,
            rethrowOnError: true,
          );
        },
      ),
    );
  }

  Future<void> _receiveTransfer(
    BuildContext context,
    String transferId, {
    List<Map<String, dynamic>>? receivedItems,
    String? notes,
    bool rethrowOnError = false,
  }) async {
    if (!_beginProcessing(transferId, 'receive')) return;
    final messenger = ScaffoldMessenger.of(context);
    final opId = _stableOpId(transferId, 'receive');
    try {
      await widget.ckService.receiveTransfer(
        transferId: transferId,
        receivedBy: widget.userEmail,
        notes: notes,
        receivedItems: receivedItems,
        operationId: opId,
        branchIds: _transferBranchIds(transferId),
      );
      _clearOpId(transferId, 'receive');
      if (mounted) {
        messenger.showSnackBar(const SnackBar(
          content: Text('Transfer received and stock updated successfully.'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (rethrowOnError) rethrow;
      if (!context.mounted) return;
      showAppErrorDialog(context, Exception(_cleanError(e)));
    } finally {
      _endProcessing(transferId);
    }
  }

  Future<void> _cancelTransfer(BuildContext context, String transferId) async {
    if (!_beginProcessing(transferId, 'cancel')) return;
    final messenger = ScaffoldMessenger.of(context);
    final colors = context.appColors;
    final match = widget.transfers
        .where((t) => (t['id'] ?? '').toString() == transferId)
        .firstOrNull;
    final isInTransit = (match?['status'] ?? '').toString() == 'in_transit';
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.border),
        ),
        title: Text('Cancel Transfer?',
            style: TextStyle(color: colors.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isInTransit
                  ? 'This transfer is in transit. Cancelling will restore stock and original FEFO batches back to the source branch.'
                  : 'This pending transfer will be cancelled. No stock has been moved yet.',
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                labelText: 'Cancellation reason (optional)',
                hintText: 'e.g. Incorrect quantities, vehicle delay',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Keep', style: TextStyle(color: colors.textMuted)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Cancel Transfer'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (!mounted || confirmed != true) {
      _endProcessing(transferId);
      return;
    }

    final opId = _stableOpId(transferId, 'cancel');
    try {
      await widget.ckService.cancelTransfer(
        transferId: transferId,
        cancelledBy: widget.userEmail,
        reason: reason.isEmpty ? 'Cancelled by staff' : reason,
        operationId: opId,
        branchIds: _transferBranchIds(transferId),
      );
      _clearOpId(transferId, 'cancel');
      if (mounted) {
        messenger.showSnackBar(SnackBar(
          content: Text(isInTransit
              ? 'Transfer cancelled. Stock & FEFO batches restored to source.'
              : 'Pending transfer cancelled.'),
          backgroundColor: Colors.orange,
        ));
      }
    } catch (e) {
      if (!context.mounted) return;
      showAppErrorDialog(context, Exception(_cleanError(e)));
    } finally {
      _endProcessing(transferId);
    }
  }

  void _showTransferDetails({
    required BuildContext context,
    required Map<String, dynamic> transfer,
    required List<Map<String, dynamic>> items,
    required Color statusColor,
    required IconData statusIcon,
    required String statusLabel,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final status = _safeText(transfer['status']);
    final transferId = (transfer['id'] ?? '').toString();
    final destBranchId = (transfer['destinationBranchId'] ?? '').toString();
    final sourceBranchId = (transfer['sourceBranchId'] ?? '').toString();
    final canReceive = userScope.isSuperAdmin ||
        userScope.branchIds.contains(destBranchId);
    final canApprove = userScope.isSuperAdmin ||
        userScope.branchIds.contains(sourceBranchId);

    // ✅ Setup Premium Modal
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);

    final createdAt = _safeTransferDate(transfer['createdAt']);
    final dateStr = createdAt != null
        ? '${createdAt.day}/${createdAt.month}/${createdAt.year} ${createdAt.hour.toString().padLeft(2, '0')}:${createdAt.minute.toString().padLeft(2, '0')}'
        : 'Unknown Date';

    final isDesktop = ResponsiveHelper.isLargeWorkspace(context);

    Widget buildContent() {
      return Container(
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.vertical(
            top: const Radius.circular(32),
            bottom: isDesktop ? const Radius.circular(32) : Radius.zero,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF18181A) : Colors.white,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(32)),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withOpacity(0.04),
                      blurRadius: 16,
                      offset: const Offset(0, 4))
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          _safeText(
                              transfer['transferNumber'], 'Transfer Details'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: theme.textTheme.bodyLarge?.color,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: statusColor.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(statusIcon, size: 14, color: statusColor),
                            const SizedBox(width: 6),
                            Text(
                              statusLabel,
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: statusColor,
                                  letterSpacing: 0.5),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (status == 'in_transit') ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.blue.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.blue.withOpacity(0.25)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.local_shipping_outlined,
                              color: Colors.blue, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Shipment In Transit',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.blue,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Stock was deducted from ${_safeText(transfer['sourceBranchName'], 'source')} and is currently en route. Dish portions are held in in-transit custody and will be credited to ${_safeText(transfer['destinationBranchName'], 'destination')} stock and recorded in Stock Movements as soon as received.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.35,
                                    color: isDark
                                        ? const Color(0xFF90CAF9)
                                        : const Color(0xFF1565C0),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  _buildDetailRow(
                      context, Icons.calendar_today, 'Date', dateStr),
                  const SizedBox(height: 8),
                  _buildDetailRow(context, Icons.factory, 'From',
                      _safeText(transfer['sourceBranchName'], 'Unknown')),
                  const SizedBox(height: 8),
                  _buildDetailRow(
                      context,
                      Icons.store,
                      'To',
                      _safeText(
                          transfer['destinationBranchName'], 'Unknown')),
                  if ((transfer['createdBy'] ?? '')
                      .toString()
                      .isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _buildDetailRow(context, Icons.person_outline,
                        'Created By', _safeText(transfer['createdBy'])),
                  ],
                  if ((transfer['approvedBy'] ?? '')
                      .toString()
                      .isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _buildDetailRow(context, Icons.local_shipping_outlined,
                        'Sent By', _safeText(transfer['approvedBy'])),
                  ],
                  if ((transfer['receivedBy'] ?? '')
                      .toString()
                      .isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _buildDetailRow(context, Icons.inventory_2_outlined,
                        'Received By', _safeText(transfer['receivedBy'])),
                  ],
                  if ((transfer['notes'] ?? '').toString().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _buildDetailRow(context, Icons.notes, 'Notes',
                        _safeText(transfer['notes'])),
                  ],
                ],
              ),
            ),

            // Items List
            Expanded(
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(24),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final item = items[index];
                          final isDish = (item['itemType'] ?? '') ==
                              AppConstants.transferItemTypeDish;
                          final qty = _safeTransferNumber(item['quantity']);
                          final cost = _safeTransferNumber(isDish
                              ? item['pricePerUnit']
                              : item['costPerUnit']);
                          final total = qty * cost;

                          return Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(16),
                            // ✅ Clean Inner Box
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF202124)
                                  : const Color(0xFFF9FAFB),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: glassBorder),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: (isDish
                                            ? const Color(0xFF8AB4F8)
                                            : Colors.teal)
                                        .withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Icon(
                                    isDish
                                        ? Icons.restaurant
                                        : Icons.science_outlined,
                                    color: isDish
                                        ? const Color(0xFF8AB4F8)
                                        : Colors.teal,
                                    size: 20,
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _safeText(
                                            item['itemName'] ??
                                                item['ingredientName'],
                                            'Unknown Item'),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 15),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Total: QAR ${total.toStringAsFixed(2)} • $qty ${_safeText(item['unit'])}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: theme.colorScheme.primary,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (isDish) ...[
                                        const SizedBox(height: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF8AB4F8)
                                                .withOpacity(0.12),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            border: Border.all(
                                                color: const Color(0xFF8AB4F8)
                                                    .withOpacity(0.25)),
                                          ),
                                          child: Text(
                                            item['purpose'] == 'bulk_order'
                                                ? '🍽️ Dish Portions • Reserved for Bulk Order: ${_safeText(item['linkedBulkOrderId'])}'
                                                : '🍽️ Dish Portions • Stored in Menu Item Stock (POS ready upon receipt)',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Color(0xFF8AB4F8),
                                            ),
                                          ),
                                        ),
                                      ],
                                      if (!isDish) ...[
                                        () {
                                          final ingId = (item['ingredientId'] ?? '').toString();
                                          final batchMap = transfer['batchAllocationsByIngredient'] as Map?;
                                          final allocs = (batchMap?[ingId] as List?) ?? const [];
                                          if (allocs.isEmpty) return const SizedBox.shrink();
                                          return Padding(
                                            padding: const EdgeInsets.only(top: 8),
                                            child: Wrap(
                                              spacing: 6,
                                              runSpacing: 4,
                                              children: allocs.map<Widget>((rawAlloc) {
                                                final alloc = rawAlloc is Map ? Map<String, dynamic>.from(rawAlloc) : <String, dynamic>{};
                                                final bId = alloc['batchId']?.toString() ?? '';
                                                final vBatch = alloc['vendorBatchNumber']?.toString() ?? '';
                                                final allocQty = (alloc['quantity'] as num?)?.toDouble() ?? 0.0;
                                                final rawExp = alloc['expiryDate'];
                                                DateTime? expDate;
                                                if (rawExp is Timestamp) {
                                                  expDate = rawExp.toDate();
                                                } else if (rawExp is String) {
                                                  expDate = DateTime.tryParse(rawExp);
                                                }
                                                final expText = expDate != null
                                                    ? '${expDate.day}/${expDate.month}/${expDate.year}'
                                                    : 'No Expiry';
                                                return Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                  decoration: BoxDecoration(
                                                    color: Colors.teal.withOpacity(0.08),
                                                    borderRadius: BorderRadius.circular(8),
                                                    border: Border.all(color: Colors.teal.withOpacity(0.2)),
                                                  ),
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      const Icon(Icons.layers_outlined, size: 12, color: Colors.teal),
                                                      const SizedBox(width: 4),
                                                      Text(
                                                        'Batch: ${vBatch.isNotEmpty ? vBatch : (bId.length > 12 ? bId.substring(0, 12) : bId)}',
                                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.teal),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      Text(
                                                        '$allocQty ${_safeText(item['unit'])}',
                                                        style: TextStyle(fontSize: 11, color: theme.textTheme.bodySmall?.color),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                        decoration: BoxDecoration(
                                                          color: Colors.orange.withOpacity(0.12),
                                                          borderRadius: BorderRadius.circular(4),
                                                        ),
                                                        child: Text(
                                                          'Exp: $expText (FEFO)',
                                                          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Colors.orange),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                              }).toList(),
                                            ),
                                          );
                                        }(),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                          childCount: items.length,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Bottom Total Bar
              Container(
                padding: EdgeInsets.only(
                  left: 24,
                  right: 24,
                  top: 20,
                  bottom: MediaQuery.of(context).padding.bottom + 20,
                ),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF18181A) : Colors.white,
                  boxShadow: [
                    BoxShadow(
                        color: Colors.black.withOpacity(0.05),
                        blurRadius: 10,
                        offset: const Offset(0, -4))
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Total Value',
                            style: TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600)),
                        Text(
                          CurrencyFormatter.format(
                              _safeTransferNumber(transfer['totalCost'])),
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        try {
                          await TransferPackingSlipPdfService.printOrDownload(
                              transfer);
                        } catch (e) {
                          if (!context.mounted) return;
                          showAppErrorDialog(
                              context, Exception(_cleanError(e)));
                        }
                      },
                      icon: const Icon(Icons.print_outlined, size: 16),
                      label: const Text('Packing Slip'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (status == 'in_transit' && canReceive)
                      ElevatedButton.icon(
                        onPressed: () {
                          Navigator.pop(context);
                          _openReceiveInspectionDialog(context, transfer);
                        },
                        icon: const Icon(Icons.inventory_2_outlined, size: 16),
                        label: const Text('Receive Shipment'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: theme.colorScheme.primary,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 12),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                          textStyle: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      )
                    else if (status == 'pending' && canApprove)
                      ElevatedButton.icon(
                        onPressed: () {
                          Navigator.pop(context);
                          _approveTransfer(context, transferId);
                        },
                        icon: const Icon(Icons.check_circle_outline, size: 16),
                        label: const Text('Approve & Dispatch'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 12),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                          textStyle: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      }

      if (isDesktop) {
        showDialog(
          context: context,
          builder: (ctx) => Dialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680, maxHeight: 720),
              child: buildContent(),
            ),
          ),
        );
      } else {
        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (context) {
            return SizedBox(
              height: MediaQuery.of(context).size.height * 0.85,
              child: buildContent(),
            );
          },
        );
      }
    }

  Widget _buildDetailRow(
      BuildContext context, IconData icon, String label, String value) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon,
            size: 16,
            color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5)),
        const SizedBox(width: 12),
        SizedBox(
          width: 70,
          child: Text(
            label,
            style: TextStyle(
                fontSize: 13,
                color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
                fontWeight: FontWeight.w500),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: theme.textTheme.bodyLarge?.color,
            ),
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  EMPTY STATE HELPER
// ═══════════════════════════════════════════════════════════════════════════
Widget _buildEmptyState(BuildContext context, String title, String subtitle) {
  final theme = Theme.of(context);
  return Center(
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.inventory_2_outlined, size: 64, color: theme.dividerColor),
      const SizedBox(height: 16),
      Text(title,
          style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: theme.textTheme.bodyLarge?.color)),
      const SizedBox(height: 4),
      Text(subtitle,
          style:
              TextStyle(fontSize: 13, color: theme.textTheme.bodySmall?.color)),
    ]),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
//  CREATE TRANSFER DIALOG
// ═══════════════════════════════════════════════════════════════════════════
class _CreateTransferDialog extends StatefulWidget {
  final CentralKitchenService ckService;
  const _CreateTransferDialog({required this.ckService});

  @override
  State<_CreateTransferDialog> createState() => _CreateTransferDialogState();
}

class _CreateTransferDialogState extends State<_CreateTransferDialog> {
  String? _sourceBranchId;
  String? _sourceBranchName;
  String? _destBranchId;
  String? _destBranchName;
  String _transferType = AppConstants.transferTypeIngredient;
  final _notesCtrl = TextEditingController();
  final List<_TransferItem> _items = [];
  bool _isLoading = false;
  String? _loadError;
  String _createOperationId =
      'ck_v2_create_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(0x7fffffff).toRadixString(36)}';

  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _ingredients = [];
  List<Map<String, dynamic>> _menuItems = [];
  List<BulkOrder> _activeBulkOrders = [];
  bool _isLoadingBulkOrders = false;
  String _bulkOrderSearch = '';

  Future<void> _loadActiveBulkOrders([String? branchId]) async {
    final targetBranch = branchId ?? _destBranchId;
    if (mounted) setState(() => _isLoadingBulkOrders = true);
    try {
      List<BulkOrder> orders = [];
      if (targetBranch != null && targetBranch.trim().isNotEmpty) {
        orders = await BulkOrderService().getActiveBulkOrders(targetBranch);
      } else {
        // Destination branch not selected yet: load active bulk orders across all destination branches!
        final destBranches = _branches
            .where((b) => b['isCentralKitchen'] != true && b['id'] != null)
            .toList();
        if (destBranches.isNotEmpty) {
          final results = await Future.wait(
            destBranches.map((b) => BulkOrderService().getActiveBulkOrders(b['id'].toString())),
          );
          orders = results.expand((list) => list).toList();
        } else {
          final allBranches = await widget.ckService.getAllBranches();
          final nonCkBranches = allBranches
              .where((b) => b['isCentralKitchen'] != true && b['id'] != null)
              .toList();
          final results = await Future.wait(
            nonCkBranches.map((b) => BulkOrderService().getActiveBulkOrders(b['id'].toString())),
          );
          orders = results.expand((list) => list).toList();
        }
        orders.sort((a, b) => a.eventDate.compareTo(b.eventDate));
      }

      if (mounted) {
        setState(() {
          _activeBulkOrders = orders;
          _isLoadingBulkOrders = false;
          // Auto-select bulk order if appropriate
          for (final item in _items) {
            if (item.purpose == 'bulk_order' &&
                (item.linkedBulkOrderId == null || item.linkedBulkOrderId!.isEmpty)) {
              final matching = orders.where(
                (o) => o.lineItems.any((li) => li.menuItemId == item.menuItemId),
              );
              if (matching.isNotEmpty) {
                final chosen = matching.first;
                item.linkedBulkOrderId = chosen.id;
                if (_destBranchId == null) {
                  _destBranchId = chosen.branchId;
                  _destBranchName = _branchById(chosen.branchId)?['name']?.toString();
                }
                final matchItem = chosen.lineItems
                    .where((li) => li.menuItemId == item.menuItemId)
                    .firstOrNull;
                item.linkedBulkOrderLineId = matchItem?.lineId;
                if (matchItem != null && item.quantity <= 0) {
                  item.quantity = matchItem.quantity.toDouble();
                }
              } else if (orders.length == 1) {
                final chosen = orders.first;
                item.linkedBulkOrderId = chosen.id;
                if (_destBranchId == null) {
                  _destBranchId = chosen.branchId;
                  _destBranchName = _branchById(chosen.branchId)?['name']?.toString();
                }
              }
            }
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoadingBulkOrders = false;
          _loadError = 'Could not load active bulk orders: $e';
        });
      }
    }
  }

  List<Map<String, dynamic>> _uniqueById(List<Map<String, dynamic>> rows) {
    final byId = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final id = (row['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      byId[id] = {...row, 'id': id};
    }
    final values = byId.values.toList()
      ..sort((a, b) =>
          (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
    return values;
  }

  Map<String, dynamic>? _branchById(String? branchId) {
    if (branchId == null || branchId.trim().isEmpty) return null;
    final target = branchId.trim().toLowerCase();
    for (final branch in _branches) {
      final id = (branch['id'] ?? '').toString().trim().toLowerCase();
      if (id == target) return branch;
    }
    return null;
  }

  bool _isDishTransferType(String transferType) {
    return transferType == AppConstants.transferTypeProduction ||
        transferType == AppConstants.transferTypeDishTransfer;
  }

  Future<void> _changeTransferType(String nextType) async {
    if (nextType == _transferType) return;
    final nextUsesDish = _isDishTransferType(nextType);
    final currentHasIncompatibleItems = _items.any((item) {
      final isDish = item.itemType == AppConstants.transferItemTypeDish;
      return isDish != nextUsesDish;
    });
    if (_items.isNotEmpty && currentHasIncompatibleItems) {
      final colors = context.appColors;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: colors.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            'Change transfer type?',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Text(
            'Changing the transfer type will clear the current item list.',
            style: TextStyle(color: colors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                'Keep Editing',
                style: TextStyle(color: colors.textSecondary),
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.danger,
                foregroundColor: Colors.white,
              ),
              child: const Text('Clear Items'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _transferType = nextType;
      if (currentHasIncompatibleItems) {
        _items.clear();
      }
      if (nextType == AppConstants.transferTypeBranchRequest) {
        if (_sourceBranchId != null) {
          final src = _branchById(_sourceBranchId);
          if (src != null && src['isCentralKitchen'] != true) {
            _sourceBranchId = null;
            _sourceBranchName = null;
          }
        }
        if (_destBranchId != null) {
          final dst = _branchById(_destBranchId);
          if (dst != null && dst['isCentralKitchen'] == true) {
            _destBranchId = null;
            _destBranchName = null;
          }
        }
      }
    });
  }

  String? _safeBranchValue(
    String? selectedId,
    List<Map<String, dynamic>> options,
  ) {
    if (selectedId == null || selectedId.trim().isEmpty) return null;
    final normalized = selectedId.trim();
    for (final b in options) {
      final id = (b['id'] ?? '').toString().trim();
      if (id == normalized) return id;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    try {
      final userScope = context.read<UserScopeService>();
      final branches = await widget.ckService.getAllBranches();
      final ingDocs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery: FirebaseFirestore.instance
            .collection(AppConstants.collectionIngredients)
            .where('isActive', isEqualTo: true),
        branchIds: userScope.branchIds,
        isSuperAdmin: userScope.isSuperAdmin,
      );
      final ingredients =
          ingDocs.map((d) => {...d.data(), 'id': d.id}).toList();
      final menuItems = await widget.ckService.getMenuItems();

      if (mounted) {
        setState(() {
          _loadError = null;
          _branches = _uniqueById(branches);
          _ingredients = _uniqueById(ingredients);
          _menuItems = _uniqueById(menuItems);
        });
        _loadActiveBulkOrders(_destBranchId);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loadError =
            'Reference data could not be loaded. Please refresh and try again.');
      }
    }
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<bool> _confirmDiscard() async {
    final colors = context.appColors;
    final bool? shouldDiscard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Discard Transfer?',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'You have items in this transfer draft. Are you sure you want to discard them?',
          style: TextStyle(color: colors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Keep Editing',
              style: TextStyle(color: colors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return shouldDiscard == true;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final userScope = context.watch<UserScopeService>();
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final dialogWidth =
        (MediaQuery.of(context).size.width - 48).clamp(320.0, 960.0);

    final isBranchRequest = _transferType == AppConstants.transferTypeBranchRequest;

    final sourceOptions = _branches.where((b) {
      if (isBranchRequest && _branches.any((x) => x['isCentralKitchen'] == true)) {
        return b['isCentralKitchen'] == true;
      }
      return true;
    }).toList();

    final destOptions = _branches.where((b) {
      if (isBranchRequest && _branches.any((x) => x['isCentralKitchen'] != true)) {
        return b['isCentralKitchen'] != true;
      }
      return true;
    }).toList();

    // Auto-select source if exactly 1 Central Kitchen exists for Branch Request
    if (isBranchRequest &&
        (_sourceBranchId == null ||
            _safeBranchValue(_sourceBranchId, sourceOptions) == null)) {
      if (sourceOptions.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _sourceBranchId != sourceOptions.first['id']) {
            setState(() {
              _sourceBranchId = (sourceOptions.first['id'] ?? '').toString();
              _sourceBranchName = sourceOptions.first['name']?.toString();
            });
          }
        });
      }
    }

    // Auto-select destination for non-SuperAdmin user assigned to a single branch
    if (!userScope.isSuperAdmin &&
        userScope.branchIds.isNotEmpty &&
        (_destBranchId == null ||
            _safeBranchValue(_destBranchId, destOptions) == null)) {
      final userBranchId = userScope.branchIds.first;
      final matchingDest = destOptions.firstWhere(
        (b) => (b['id'] ?? '').toString() == userBranchId,
        orElse: () => <String, dynamic>{},
      );
      if (matchingDest.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _destBranchId != userBranchId) {
            setState(() {
              _destBranchId = userBranchId;
              _destBranchName = matchingDest['name']?.toString();
            });
            _loadActiveBulkOrders(userBranchId);
          }
        });
      }
    }

    final safeSourceBranchId = _safeBranchValue(_sourceBranchId, sourceOptions);
    final safeDestBranchId = _safeBranchValue(_destBranchId, destOptions);
    final transferTypeItems = SafeDropdown.uniqueItems(
      <DropdownMenuItem<String>>[
        DropdownMenuItem<String>(
          value: AppConstants.transferTypeIngredient,
          child: Row(children: [
            Icon(Icons.science_outlined, size: 14, color: colors.textSecondary),
            const SizedBox(width: 6),
            Text('Ingredient Transfer',
                style: TextStyle(fontSize: 13, color: colors.textPrimary)),
          ]),
        ),
        DropdownMenuItem<String>(
          value: AppConstants.transferTypeProduction,
          child: Row(children: [
            Icon(Icons.factory_outlined, size: 14, color: colors.textSecondary),
            const SizedBox(width: 6),
            Text('Production Distribution',
                style: TextStyle(fontSize: 13, color: colors.textPrimary)),
          ]),
        ),
        DropdownMenuItem<String>(
          value: AppConstants.transferTypeBranchRequest,
          child: Row(children: [
            Icon(Icons.store_mall_directory_outlined, size: 14, color: colors.textSecondary),
            const SizedBox(width: 6),
            Text('Branch Request',
                style: TextStyle(fontSize: 13, color: colors.textPrimary)),
          ]),
        ),
      ],
    );

    return PopScope(
      canPop: _items.isEmpty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldDiscard = await _confirmDiscard();
        if (shouldDiscard && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        actionsOverflowAlignment: OverflowBarAlignment.end,
        actionsOverflowDirection: VerticalDirection.down,
        title: Row(children: [
          Icon(Icons.swap_horiz, color: primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Create Stock Transfer',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: colors.textPrimary,
              ),
            ),
          ),
          IconButton(
            onPressed: () async {
              if (_items.isEmpty) {
                Navigator.pop(context);
                return;
              }
              final shouldDiscard = await _confirmDiscard();
              if (shouldDiscard && context.mounted) {
                Navigator.of(context).pop();
              }
            },
            icon: Icon(Icons.close, size: 20, color: colors.textMuted),
          ),
        ]),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: dialogWidth,
            maxHeight: MediaQuery.of(context).size.height * 0.82,
          ),
          child: SizedBox(
            width: dialogWidth,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_loadError != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.warning.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.warning.withOpacity(0.35)),
                      ),
                      child: Text(
                        _loadError!,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  // Transfer Type
                  Text('TRANSFER TYPE',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: colors.textMuted,
                          letterSpacing: 1)),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    dropdownColor: colors.surface,
                    style: TextStyle(fontSize: 13, color: colors.textPrimary),
                    iconEnabledColor: colors.textSecondary,
                    value: SafeDropdown.value(
                      _transferType,
                      transferTypeItems,
                      fallback: AppConstants.transferTypeIngredient,
                    ),
                    onChanged: (v) {
                      if (v == null) return;
                      _changeTransferType(v);
                    },
                    isExpanded: true,
                    decoration: InputDecoration(
                      fillColor: colors.surfaceSubtle,
                      filled: true,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: colors.border)),
                      enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: colors.border)),
                      focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: primary, width: 1.5)),
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    ),
                    items: transferTypeItems,
                  ),
                  const SizedBox(height: 16),

                  // Source & Destination
                  Row(children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('SOURCE',
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textMuted)),
                          const SizedBox(height: 4),
                          DropdownButtonFormField<String>(
                            dropdownColor: colors.surface,
                            style: TextStyle(fontSize: 13, color: colors.textPrimary),
                            iconEnabledColor: colors.textSecondary,
                            isExpanded: true,
                            value: safeSourceBranchId,
                            hint: Text('Select source',
                                style: TextStyle(fontSize: 13, color: colors.textMuted)),
                            selectedItemBuilder: (context) {
                              return sourceOptions.map((b) {
                                final name = (b['name'] ?? '').toString();
                                final isCK = b['isCentralKitchen'] == true;
                                return Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isCK ? Icons.kitchen : Icons.storefront,
                                      size: 14,
                                      color: isCK
                                          ? primary
                                          : Colors.amber,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        name,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: colors.textPrimary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                );
                              }).toList();
                            },
                            items: sourceOptions
                                .map((b) => DropdownMenuItem<String>(
                                      value: (b['id'] ?? '').toString(),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            b['isCentralKitchen'] == true
                                                ? Icons.kitchen
                                                : Icons.storefront,
                                            size: 14,
                                            color: b['isCentralKitchen'] == true
                                                ? primary
                                                : Colors.amber,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            (b['name'] ?? '').toString(),
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: colors.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ))
                                .toList(),
                            onChanged: (v) {
                              final branch = _branchById(v);
                              setState(() {
                                _sourceBranchId = v;
                                _sourceBranchName = branch?['name']?.toString();
                                if (_destBranchId == v) {
                                  _destBranchId = null;
                                  _destBranchName = null;
                                }
                              });
                            },
                            decoration: InputDecoration(
                              fillColor: colors.surfaceSubtle,
                              filled: true,
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: colors.border)),
                              enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: colors.border)),
                              focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: primary, width: 1.5)),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('DESTINATION',
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textMuted)),
                          const SizedBox(height: 4),
                          DropdownButtonFormField<String>(
                            dropdownColor: colors.surface,
                            style: TextStyle(fontSize: 13, color: colors.textPrimary),
                            iconEnabledColor: colors.textSecondary,
                            isExpanded: true,
                            value: safeDestBranchId,
                            hint: Text('Select destination',
                                style: TextStyle(fontSize: 13, color: colors.textMuted)),
                            selectedItemBuilder: (context) {
                              return destOptions.map((b) {
                                final name = (b['name'] ?? '').toString();
                                final isCK = b['isCentralKitchen'] == true;
                                return Row(
                                  children: [
                                    Icon(
                                      isCK ? Icons.kitchen : Icons.storefront,
                                      size: 14,
                                      color: isCK
                                          ? primary
                                          : Colors.amber,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        name,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: colors.textPrimary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                );
                              }).toList();
                            },
                            items: destOptions
                                .map((b) => DropdownMenuItem<String>(
                                      value: (b['id'] ?? '').toString(),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            b['isCentralKitchen'] == true
                                                ? Icons.kitchen
                                                : Icons.storefront,
                                            size: 14,
                                            color: b['isCentralKitchen'] == true
                                                ? primary
                                                : Colors.amber,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            (b['name'] ?? '').toString(),
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: colors.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ))
                                .toList(),
                            onChanged: (v) {
                              final branch = _branchById(v);
                              setState(() {
                                _destBranchId = v;
                                _destBranchName = branch?['name']?.toString();
                                if (_sourceBranchId == v) {
                                  _sourceBranchId = null;
                                  _sourceBranchName = null;
                                }
                              });
                              _loadActiveBulkOrders(v);
                            },
                            decoration: InputDecoration(
                              fillColor: colors.surfaceSubtle,
                              filled: true,
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: colors.border)),
                              enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: colors.border)),
                              focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide(color: primary, width: 1.5)),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ]),
                  const SizedBox(height: 20),

                  // FEFO Guidance Banner
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.teal.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.teal.withOpacity(0.25)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.auto_mode_rounded, size: 18, color: Colors.teal),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'FEFO Batch Transfer: Stock is dispatched from earliest-expiring batches. Batch IDs, shelf life, and expiry dates transfer seamlessly to the destination branch.',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Items
                  Row(children: [
                    Text('ITEMS',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: colors.textMuted,
                            letterSpacing: 1)),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _openItemSearchPicker,
                      icon: const Icon(Icons.add_circle_outline, size: 16),
                      label: Text(_isDishTransferType(_transferType)
                          ? 'Add Dish'
                          : 'Add Ingredient'),
                      style: TextButton.styleFrom(
                        foregroundColor: primary,
                        textStyle: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),

                  if (_items.isEmpty)
                    InkWell(
                      onTap: _openItemSearchPicker,
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: colors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: colors.border),
                        ),
                        child: Center(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.search, size: 18, color: primary),
                              const SizedBox(width: 8),
                              Text(
                                _isDishTransferType(_transferType)
                                    ? 'Search & add dishes to transfer'
                                    : 'Search & add ingredients to transfer',
                                style: TextStyle(
                                  color: primary,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    ...List.generate(_items.length, (i) {
                      final item = _items[i];
                      final isDish =
                          item.itemType == AppConstants.transferItemTypeDish;
                      final hasItem = isDish
                          ? (item.menuItemId != null && item.menuItemId!.isNotEmpty)
                          : (item.ingredientId != null &&
                              item.ingredientId!.isNotEmpty);

                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color:
                                  isDish ? primary.withOpacity(0.3) : colors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Row 1: Type toggle + delete
                            Row(children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: primary.withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(8),
                                  border:
                                      Border.all(color: primary.withOpacity(0.5)),
                                ),
                                child:
                                    Row(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(
                                      isDish
                                          ? Icons.restaurant
                                          : Icons.science_outlined,
                                      size: 12,
                                      color: primary),
                                  const SizedBox(width: 4),
                                  Text(isDish ? 'Dish' : 'Ingredient',
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: primary)),
                                ]),
                              ),
                              const Spacer(),
                              IconButton(
                                onPressed: () =>
                                    setState(() => _items.removeAt(i)),
                                icon: const Icon(Icons.remove_circle_outline,
                                    size: 18, color: Colors.red),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                              ),
                            ]),
                            const SizedBox(height: 8),

                            // Row 2: Searchable item selector card + Qty
                            Row(children: [
                              Expanded(
                                flex: 3,
                                child: InkWell(
                                  onTap: () => _openItemSearchPicker(itemIndex: i),
                                  borderRadius: BorderRadius.circular(10),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.surface,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: !hasItem
                                            ? colors.warning.withOpacity(0.6)
                                            : colors.border,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          isDish
                                              ? Icons.restaurant
                                              : Icons.science_outlined,
                                          size: 14,
                                          color: primary,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            item.itemName.isNotEmpty
                                                ? item.itemName
                                                : (isDish
                                                    ? '🔍 Search dish...'
                                                    : '🔍 Search ingredient...'),
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: item.itemName.isNotEmpty
                                                  ? FontWeight.w700
                                                  : FontWeight.normal,
                                              color: item.itemName.isNotEmpty
                                                  ? colors.textPrimary
                                                  : colors.textMuted,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        Icon(
                                          Icons.search,
                                          size: 14,
                                          color: colors.textMuted,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 80,
                                child: TextFormField(
                                  key: ValueKey(
                                      '${item.ingredientId ?? item.menuItemId}_$i'),
                                  initialValue: item.quantity > 0
                                      ? item.quantity.toString()
                                      : '',
                                  onChanged: (v) =>
                                      item.quantity = double.tryParse(v) ?? 0,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                          decimal: true),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                        RegExp(r'[0-9.]')),
                                  ],
                                  decoration: InputDecoration(
                                    hintText: 'Qty',
                                    hintStyle: TextStyle(
                                        fontSize: 12, color: colors.textMuted),
                                    fillColor: colors.surface,
                                    filled: true,
                                    border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide(color: colors.border)),
                                    enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide(color: colors.border)),
                                    focusedBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide(color: primary, width: 1.5)),
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 8),
                                  ),
                                  style: TextStyle(
                                      fontSize: 12, color: colors.textPrimary),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(item.unit,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: colors.textSecondary)),
                            ]),
                            _buildStockStatus(item, colors),
                            if (isDish) ...[
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    flex: 2,
                                    child: DropdownButtonFormField<String>(
                                      dropdownColor: colors.surface,
                                      value: item.purpose,
                                      decoration: InputDecoration(
                                        labelText: 'Purpose',
                                        labelStyle: TextStyle(
                                            fontSize: 11, color: colors.textMuted),
                                        fillColor: colors.surface,
                                        filled: true,
                                        border: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            borderSide: BorderSide(color: colors.border)),
                                        enabledBorder: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            borderSide: BorderSide(color: colors.border)),
                                        focusedBorder: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            borderSide: BorderSide(color: primary, width: 1.5)),
                                        isDense: true,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 6),
                                      ),
                                      style: TextStyle(
                                          fontSize: 12, color: colors.textPrimary),
                                      iconEnabledColor: colors.textSecondary,
                                      items: [
                                        DropdownMenuItem(
                                          value: 'pos_sale',
                                          child: Text('🛒 POS / Online Sale',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: colors.textPrimary)),
                                        ),
                                        DropdownMenuItem(
                                          value: 'bulk_order',
                                          child: Text(
                                              '🎉 Bulk Order Reserved',
                                              style: TextStyle(
                                                  fontSize: 12,
                                                  color: colors.textPrimary)),
                                        ),
                                      ],
                                      onChanged: (val) {
                                        if (val != null) {
                                          setState(() {
                                            item.purpose = val;
                    if (val != 'bulk_order') {
                      item.linkedBulkOrderId = null;
                      item.linkedBulkOrderLineId = null;
                    }
                                          });
                                        }
                                      },
                                    ),
                                  ),
                                 ],
                               ),
                               if (item.purpose == 'bulk_order') ...[
                                 const SizedBox(height: 8),
                                 _buildBulkOrderSelector(item, colors, primary),
                               ],
                            ],
                          ],
                        ),
                      );
                    }),

                  const SizedBox(height: 16),
                  // Notes
                  TextFormField(
                    controller: _notesCtrl,
                    maxLines: 2,
                    style: TextStyle(fontSize: 13, color: colors.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'Notes (optional)',
                      hintStyle: TextStyle(fontSize: 13, color: colors.textMuted),
                      fillColor: colors.surfaceSubtle,
                      filled: true,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: colors.border)),
                      enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: colors.border)),
                      focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: primary, width: 1.5)),
                      contentPadding: const EdgeInsets.all(12),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              if (_items.isEmpty) {
                Navigator.pop(context);
                return;
              }
              final shouldDiscard = await _confirmDiscard();
              if (shouldDiscard && context.mounted) {
                Navigator.of(context).pop();
              }
            },
            child: Text('Cancel',
                style: TextStyle(color: colors.textSecondary)),
          ),
          ElevatedButton(
            onPressed: _isLoading ? null : _submit,
            style: ElevatedButton.styleFrom(
              backgroundColor: primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: _isLoading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Text('Create Transfer',
                    style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _openItemSearchPicker({int? itemIndex}) async {
    final isDish = _isDishTransferType(_transferType);
    final itemsList = isDish ? _menuItems : _ingredients;
    final alreadySelected = <String>{};
    for (int i = 0; i < _items.length; i++) {
      if (itemIndex != null && i == itemIndex) continue;
      final id = isDish ? _items[i].menuItemId : _items[i].ingredientId;
      if (id != null && id.isNotEmpty) alreadySelected.add(id);
    }

    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => _ItemSearchPickerDialog(
        isDish: isDish,
        items: itemsList,
        sourceBranchId: _sourceBranchId,
        alreadySelectedIds: alreadySelected,
      ),
    );

    if (selected == null || !mounted) return;

    final selectedId = selected['id']?.toString() ?? '';
    final name = selected['name']?.toString() ?? '';

    setState(() {
      if (itemIndex != null && itemIndex < _items.length) {
        // Modifying existing row
        final item = _items[itemIndex];
        if (isDish) {
          item.menuItemId = selectedId;
          item.itemName = name;
          item.unit = 'portions';
          item.pricePerUnit = (selected['price'] as num?)?.toDouble() ?? 0;
        } else {
          item.ingredientId = selectedId;
          item.itemName = name;
          item.unit = selected['unit']?.toString() ?? 'pieces';
          item.costPerUnit =
              (selected['costPerUnit'] as num?)?.toDouble() ?? 0;
        }
      } else {
        // Adding new item
        final existingIdx = _items.indexWhere((it) =>
            (isDish ? it.menuItemId : it.ingredientId) == selectedId);

        if (existingIdx != -1) {
          // Increment quantity if already present
          _items[existingIdx].quantity += 1;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                  'Increased quantity for $name to ${_items[existingIdx].quantity}'),
              duration: const Duration(seconds: 2),
            ),
          );
        } else {
          final newItem = _TransferItem(
            itemType: isDish
                ? AppConstants.transferItemTypeDish
                : AppConstants.transferItemTypeIngredient,
          );
          if (isDish) {
            newItem.menuItemId = selectedId;
            newItem.itemName = name;
            newItem.unit = 'portions';
            newItem.pricePerUnit =
                (selected['price'] as num?)?.toDouble() ?? 0;
            newItem.quantity = 1;
          } else {
            newItem.ingredientId = selectedId;
            newItem.itemName = name;
            newItem.unit = selected['unit']?.toString() ?? 'pieces';
            newItem.costPerUnit =
                (selected['costPerUnit'] as num?)?.toDouble() ?? 0;
            newItem.quantity = 1;
          }
          _items.add(newItem);
        }
      }
    });
  }

  double _getAvailableStock(Map<String, dynamic> ingData) {
    final model = IngredientModel.fromMap(
      (ingData['id'] ?? '').toString(),
      ingData,
    );
    if (_sourceBranchId != null && _sourceBranchId!.trim().isNotEmpty) {
      final bId = _sourceBranchId!.trim();
      if (model.branchStocks.containsKey(bId)) {
        return model.getAvailable(bId);
      }
      for (final key in model.branchStocks.keys) {
        if (key.trim().toLowerCase() == bId.toLowerCase()) {
          return model.getAvailable(key);
        }
      }
      if (model.isGlobal) {
        return model.currentStock;
      }
      return model.getAvailable(bId);
    }
    return model.currentStock;
  }

  Widget _buildStockStatus(_TransferItem item, AppThemeColors colors) {
    if (item.ingredientId == null ||
        item.itemType != AppConstants.transferItemTypeIngredient) {
      return const SizedBox.shrink();
    }
    final ingData = _ingredients.firstWhere(
      (ing) => (ing['id'] ?? '').toString() == item.ingredientId,
      orElse: () => <String, dynamic>{},
    );
    if (ingData.isEmpty) return const SizedBox.shrink();

    final model = IngredientModel.fromMap(
      (ingData['id'] ?? '').toString(),
      ingData,
    );
    final hasSourceBranch =
        _sourceBranchId != null && _sourceBranchId!.trim().isNotEmpty;
    final available = _getAvailableStock(ingData);
    final unit = model.unit.isNotEmpty ? model.unit : 'pieces';

    if (!hasSourceBranch) {
      return Padding(
        padding: const EdgeInsets.only(top: 6, left: 2),
        child: Row(
          children: [
            Icon(Icons.info_outline, color: colors.primary, size: 14),
            const SizedBox(width: 4),
            Text(
              'Total Stock: ${available.toStringAsFixed(2)} $unit (Select source branch to verify)',
              style: TextStyle(
                color: colors.textMuted,
                fontSize: 11,
              ),
            ),
          ],
        ),
      );
    }

    if (available <= 0) {
      return Padding(
        padding: const EdgeInsets.only(top: 6, left: 2),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded,
                color: colors.danger, size: 14),
            const SizedBox(width: 4),
            Text(
              'OUT OF STOCK at ${_sourceBranchName ?? "source"}',
              style: TextStyle(
                color: colors.danger,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    final exceeds = item.quantity > available;
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 2),
      child: Row(
        children: [
          Icon(
            exceeds ? Icons.warning_amber_rounded : Icons.check_circle_outline,
            color: exceeds ? colors.warning : colors.success,
            size: 14,
          ),
          const SizedBox(width: 4),
          Text(
            exceeds
                ? 'Quantity exceeds available stock (${available.toStringAsFixed(2)} $unit)'
                : 'Available at ${_sourceBranchName ?? "source"}: ${available.toStringAsFixed(2)} $unit',
            style: TextStyle(
              color: exceeds ? colors.warning : colors.success,
              fontSize: 11,
              fontWeight: exceeds ? FontWeight.bold : FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBulkOrderSelector(
    _TransferItem item,
    dynamic colors,
    Color primary,
  ) {
    final needle = _bulkOrderSearch.trim().toLowerCase();
    final filteredOrders = _activeBulkOrders.where((bo) {
      if (needle.isEmpty) return true;
      final dishNames = bo.lineItems.map((li) => li.menuItemName).join(' ');
      return '${bo.eventName} ${bo.customerName} ${bo.customerPhone ?? ''} $dishNames'
          .toLowerCase()
          .contains(needle);
    }).toList(growable: false);
    final bool hasActiveOrders = filteredOrders.isNotEmpty;
    final bool isMatchingActive =
        _activeBulkOrders.any((bo) => bo.id == item.linkedBulkOrderId);
    final bool isManualCustom = item.linkedBulkOrderId == '__custom__';
    final bool isUnmatchedCustom = item.linkedBulkOrderId != null &&
        item.linkedBulkOrderId!.isNotEmpty &&
        !isMatchingActive &&
        !isManualCustom;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.event_note, size: 16, color: Colors.amber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Destination Bulk Order',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
              ),
              if (_isLoadingBulkOrders)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                IconButton(
                  tooltip: 'Refresh bulk orders',
                  icon: const Icon(Icons.refresh, size: 16),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () => _loadActiveBulkOrders(_destBranchId),
                ),
            ],
          ),
          const SizedBox(height: 8),

          if (_isLoadingBulkOrders && _activeBulkOrders.isEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Loading active bulk orders...',
                    style: TextStyle(fontSize: 12, color: colors.textMuted),
                  ),
                ],
              ),
            ),
          ] else if (_activeBulkOrders.isNotEmpty) ...[
            TextFormField(
              initialValue: _bulkOrderSearch,
              onChanged: (value) => setState(() => _bulkOrderSearch = value),
              decoration: InputDecoration(
                hintText: 'Search event, customer, or dish',
                prefixIcon: const Icon(Icons.search, size: 18),
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (!hasActiveOrders)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'No orders match this search. Clear or change the search to continue.',
                  style: TextStyle(fontSize: 11, color: colors.textMuted),
                ),
              ),
            DropdownButtonFormField<String>(
              dropdownColor: colors.surface,
              value: isMatchingActive
                  ? item.linkedBulkOrderId
                  : (isManualCustom || isUnmatchedCustom ? '__custom__' : null),
              isExpanded: true,
              hint: Text(
                '-- Select Existing Active Bulk Order () --',
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
              decoration: InputDecoration(
                fillColor: colors.surface,
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: colors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: colors.border),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: [
                ...filteredOrders.map((bo) {
                  final matchingLine = bo.lineItems
                      .where((li) => li.menuItemId == item.menuItemId)
                      .firstOrNull;
                  final String requirementText = matchingLine != null
                      ? ' • Needs ${matchingLine.quantity}x'
                      : '';
                  final branchObj = _branchById(bo.branchId);
                  final branchLabel = branchObj != null
                      ? ' [${branchObj['name']}]'
                      : '';
                  final String dateLabel =
                      '${bo.eventDate.day.toString().padLeft(2, '0')}/${bo.eventDate.month.toString().padLeft(2, '0')}';
                  final eventName =
                      bo.eventName.isNotEmpty ? bo.eventName : 'Event';
                  final String title =
                      '🎉 $eventName ($dateLabel)$branchLabel${bo.status == BulkOrderStatus.draft ? " [Draft]" : ""} • ${bo.customerName}$requirementText';

                  return DropdownMenuItem<String>(
                    value: bo.id,
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: matchingLine != null
                            ? FontWeight.w700
                            : FontWeight.normal,
                        color: matchingLine != null
                            ? Colors.amber.shade900
                            : colors.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }),
                DropdownMenuItem<String>(
                  value: '__custom__',
                  child: Text(
                    '✏️ Enter custom / other Order ID manually...',
                    style: TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      color: colors.textMuted,
                    ),
                  ),
                ),
              ],
              onChanged: (val) {
                setState(() {
                  if (val == '__custom__') {
                    item.linkedBulkOrderId = '__custom__';
                  } else if (val != null) {
                    item.linkedBulkOrderId = val;
                    final selectedOrder =
                        _activeBulkOrders.where((b) => b.id == val).firstOrNull;
                    if (selectedOrder != null) {
                      if (_destBranchId != selectedOrder.branchId) {
                        _destBranchId = selectedOrder.branchId;
                        _destBranchName =
                            _branchById(selectedOrder.branchId)?['name']?.toString();
                      }
                      if (item.quantity <= 0) {
                        final matchLine = selectedOrder.lineItems
                            .where((li) => li.menuItemId == item.menuItemId)
                            .firstOrNull;
                        if (matchLine != null) {
                          item.linkedBulkOrderLineId = matchLine.lineId;
                          item.quantity = matchLine.quantity.toDouble();
                        }
                      } else {
                        item.linkedBulkOrderLineId = selectedOrder.lineItems
                            .where((li) => li.menuItemId == item.menuItemId)
                            .firstOrNull
                            ?.lineId;
                      }
                    }
                  }
                });
              },
            ),
          ] else ...[
            Text(
              _destBranchName != null
                  ? 'No matching ongoing bulk orders found for $_destBranchName.'
                  : 'No matching ongoing bulk orders found.',
              style: TextStyle(fontSize: 11, color: colors.textMuted),
            ),
            const SizedBox(height: 6),
            InkWell(
              onTap: () {
                setState(() {
                  item.linkedBulkOrderId = '__custom__';
                });
              },
              child: Text(
                '✏️ Click here to enter bulk order ID manually instead',
                style: TextStyle(
                  fontSize: 11,
                  color: primary,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],

          // ONLY show manual text input if user explicitly chose __custom__ or has unmatched custom ID
          if (isManualCustom || isUnmatchedCustom) ...[
            const SizedBox(height: 8),
            TextFormField(
              initialValue: isUnmatchedCustom ? item.linkedBulkOrderId : '',
              onChanged: (val) => item.linkedBulkOrderId = val.trim(),
              decoration: InputDecoration(
                labelText: 'Custom Bulk Order ID *',
                hintText: 'Enter exact bulk order document ID',
                labelStyle: TextStyle(fontSize: 11, color: colors.textMuted),
                fillColor: colors.surface,
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: colors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: colors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: primary, width: 1.5),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              style: TextStyle(fontSize: 12, color: colors.textPrimary),
            ),
          ],
        ],
      ),
    );
  }

  void _showError(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
  }

  Future<void> _submit() async {
    if (_sourceBranchId == null || _destBranchId == null) {
      _showError('Please select source and destination branches.');
      return;
    }
    if (_sourceBranchId == _destBranchId) {
      _showError('Source and destination branches must be different.');
      return;
    }
    final userScope = context.read<UserScopeService>();
    if (!userScope.isSuperAdmin && userScope.branchIds.isNotEmpty) {
      final userBranches = userScope.branchIds.toSet();
      final hasSourceAccess = userBranches.contains(_sourceBranchId);
      final hasDestAccess = userBranches.contains(_destBranchId);
      if (!hasSourceAccess && !hasDestAccess) {
        _showError(
          'You can only create transfers involving a branch you manage.',
        );
        return;
      }
    }
    if (_items.isEmpty) {
      _showError('Add at least one item with a valid quantity.');
      return;
    }
    final sourceBranch = _branchById(_sourceBranchId);
    final destBranch = _branchById(_destBranchId);
    if (sourceBranch == null || destBranch == null) {
      _showError(
        'Selected branch is no longer available. Refresh and try again.',
      );
      return;
    }
    if (_transferType == AppConstants.transferTypeBranchRequest &&
        sourceBranch['isCentralKitchen'] != true) {
      _showError('Branch requests must be sourced from a central kitchen.');
      return;
    }
    if (_transferType == AppConstants.transferTypeBranchRequest &&
        destBranch['isCentralKitchen'] == true) {
      _showError('Branch requests must be sent to a regular branch.');
      return;
    }
    for (final item in _items) {
      if (item.quantity <= 0) {
        _showError('All items must have a quantity greater than 0.');
        return;
      }
      if (item.itemType == AppConstants.transferItemTypeDish &&
          item.menuItemId == null) {
        _showError('Please select a dish for all dish items.');
        return;
      }
      if (item.itemType == AppConstants.transferItemTypeDish &&
          item.purpose == 'bulk_order' &&
          (item.linkedBulkOrderLineId == null ||
              item.linkedBulkOrderLineId!.trim().isEmpty)) {
        _showError(
          'Select a matching dish line from the bulk order. Manual order IDs are not safe for production distribution.',
        );
        return;
      }
      if (item.itemType == AppConstants.transferItemTypeDish &&
          item.purpose == 'bulk_order' &&
          (item.linkedBulkOrderId == null ||
              item.linkedBulkOrderId!.trim().isEmpty)) {
        _showError(
          'Please enter a Bulk Order ID for "${item.itemName}" to reserve for that order.',
        );
        return;
      }
      if (item.itemType == AppConstants.transferItemTypeIngredient &&
          item.ingredientId == null) {
        _showError('Please select an ingredient for all ingredient items.');
        return;
      }
    }

    // Aggregate duplicate ingredient rows before checking source stock.
    final requestedByIngredient = <String, double>{};
    final nameByIngredient = <String, String>{};
    for (final item in _items) {
      if (item.itemType != AppConstants.transferItemTypeIngredient ||
          item.ingredientId == null) {
        continue;
      }
      final id = item.ingredientId!;
      requestedByIngredient[id] =
          (requestedByIngredient[id] ?? 0.0) + item.quantity;
      nameByIngredient[id] = item.itemName;
    }
    for (final entry in requestedByIngredient.entries) {
      final ingData = _ingredients.firstWhere(
        (ing) => (ing['id'] ?? '').toString() == entry.key,
        orElse: () => <String, dynamic>{},
      );
      if (ingData.isNotEmpty) {
        final available = _getAvailableStock(ingData);
        if (available + 0.0001 < entry.value) {
          _showError(
            'Insufficient stock for "${nameByIngredient[entry.key] ?? entry.key}": Available ${available.toStringAsFixed(2)}, Requested total ${entry.value.toStringAsFixed(2)}',
          );
          return;
        }
      }
    }

    setState(() => _isLoading = true);

    try {
      final userScope = context.read<UserScopeService>();
      final result = await widget.ckService.createTransfer(
        sourceBranchId: _sourceBranchId!,
        sourceBranchName: _sourceBranchName ?? '',
        destinationBranchId: _destBranchId!,
        destinationBranchName: _destBranchName ?? '',
        transferType: _transferType,
        items: _items.map((i) {
          if (i.itemType == AppConstants.transferItemTypeDish) {
            return {
              'itemType': AppConstants.transferItemTypeDish,
              'menuItemId': i.menuItemId ?? '',
              'itemName': i.itemName,
              'quantity': i.quantity,
              'unit': i.unit,
              'pricePerUnit': i.pricePerUnit,
              'purpose': i.purpose,
              if (i.linkedBulkOrderId != null && i.linkedBulkOrderId!.isNotEmpty)
                'linkedBulkOrderId': i.linkedBulkOrderId,
              if (i.linkedBulkOrderId != null && i.linkedBulkOrderId!.isNotEmpty)
                'bulkOrderId': i.linkedBulkOrderId,
              if (i.linkedBulkOrderLineId != null && i.linkedBulkOrderLineId!.isNotEmpty)
                'bulkOrderLineId': i.linkedBulkOrderLineId,
            };
          }
          return {
            'itemType': AppConstants.transferItemTypeIngredient,
            'ingredientId': i.ingredientId ?? '',
            'ingredientName': i.itemName,
            'quantity': i.quantity,
            'unit': i.unit,
            'costPerUnit': i.costPerUnit,
          };
        }).toList(),
        createdBy: userScope.userEmail,
        notes: _notesCtrl.text.trim(),
        operationId: _createOperationId,
      );
      final queuedOffline = result.startsWith('offline_') ||
          result.startsWith('queued_') ||
          result.contains('OFFLINE');
      _createOperationId =
          'ck_v2_create_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(0x7fffffff).toRadixString(36)}';
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(queuedOffline
              ? 'Offline: transfer queued and will sync automatically when connected.'
              : 'Transfer created successfully!'),
          backgroundColor: queuedOffline ? Colors.orange : Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── WORKBENCH 3-PANE DESKTOP LAYOUT ─────────────────────────────────────────

  void _linkBulkOrderLine(BulkOrder bo, BulkOrderLineItem li) {
    final transferred = bo.getTransferredPortions(li.menuItemId);
    final remainingQty = (li.quantity - transferred).clamp(1, 99999).toDouble();

    setState(() {
      _destBranchId = bo.branchId;
      _destBranchName = _branchById(bo.branchId)?['name']?.toString();
      _transferType = AppConstants.transferTypeProduction;

      final existingIdx = _items.indexWhere(
          (it) => it.linkedBulkOrderLineId == li.lineId);
      if (existingIdx != -1) {
        _items[existingIdx].quantity = remainingQty;
      } else {
        final newItem = _TransferItem(
          itemType: AppConstants.transferItemTypeDish,
        )
          ..menuItemId = li.menuItemId
          ..itemName = li.menuItemName
          ..unit = 'portions'
          ..pricePerUnit = li.unitPrice
          ..quantity = remainingQty
          ..purpose = 'bulk_order'
          ..linkedBulkOrderId = bo.id
          ..linkedBulkOrderLineId = li.lineId;
        _items.add(newItem);
      }
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
            'Added "${li.menuItemName}" (${remainingQty.toInt()} portions) linked to ${bo.eventName}'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _buildWorkbenchLayout({
    required dynamic colors,
    required Color primary,
    required List<Map<String, dynamic>> sourceOptions,
    required List<Map<String, dynamic>> destOptions,
    required List<DropdownMenuItem<String>> transferTypeItems,
    required String? safeSourceBranchId,
    required String? safeDestBranchId,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // PANE 1: Left Pane (320px) - Ongoing Bulk Orders & Line Coverage
        SizedBox(
          width: 320,
          child: _buildWorkbenchBulkOrdersPane(colors, primary),
        ),
        VerticalDivider(width: 24, thickness: 1, color: colors.border),
        // PANE 2: Center Pane (Flex: 1) - Transfer Routes & Cart
        Expanded(
          child: _buildWorkbenchCenterCartPane(
            colors: colors,
            primary: primary,
            sourceOptions: sourceOptions,
            destOptions: destOptions,
            transferTypeItems: transferTypeItems,
            safeSourceBranchId: safeSourceBranchId,
            safeDestBranchId: safeDestBranchId,
          ),
        ),
        VerticalDivider(width: 24, thickness: 1, color: colors.border),
        // PANE 3: Right Pane (320px) - Live Allocation & Preflight
        SizedBox(
          width: 320,
          child: _buildWorkbenchRightSummaryPane(colors, primary),
        ),
      ],
    );
  }

  Widget _buildWorkbenchBulkOrdersPane(dynamic colors, Color primary) {
    final needle = _bulkOrderSearch.trim().toLowerCase();
    final filteredOrders = _activeBulkOrders.where((bo) {
      if (needle.isEmpty) return true;
      final dishNames = bo.lineItems.map((li) => li.menuItemName).join(' ');
      return '${bo.eventName} ${bo.customerName} ${bo.customerPhone ?? ''} $dishNames'
          .toLowerCase()
          .contains(needle);
    }).toList(growable: false);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.event_note_rounded, size: 16, color: Colors.amber),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'ONGOING BULK ORDERS',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: colors.textPrimary,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              if (_isLoadingBulkOrders)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                IconButton(
                  tooltip: 'Refresh orders',
                  icon: const Icon(Icons.refresh, size: 16),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () => _loadActiveBulkOrders(_destBranchId),
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextFormField(
            initialValue: _bulkOrderSearch,
            onChanged: (v) => setState(() => _bulkOrderSearch = v),
            style: TextStyle(fontSize: 12, color: colors.textPrimary),
            decoration: InputDecoration(
              hintText: 'Search event, customer, dish...',
              hintStyle: TextStyle(fontSize: 12, color: colors.textMuted),
              prefixIcon: const Icon(Icons.search, size: 16),
              isDense: true,
              filled: true,
              fillColor: colors.surface,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: colors.border),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: filteredOrders.isEmpty
                ? Center(
                    child: Text(
                      _isLoadingBulkOrders
                          ? 'Loading bulk orders...'
                          : 'No active bulk orders match search.',
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                      textAlign: TextAlign.center,
                    ),
                  )
                : ListView.separated(
                    itemCount: filteredOrders.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (ctx, idx) {
                      final bo = filteredOrders[idx];
                      final destBranch = _branchById(bo.branchId);
                      return Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.surface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: colors.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    bo.eventName,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: colors.textPrimary,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: primary.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    destBranch?['name']?.toString() ?? 'Branch',
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${bo.customerName} · Party of ${bo.partySize}',
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.textSecondary,
                              ),
                            ),
                            const Divider(height: 12),
                            ...bo.lineItems.map((li) {
                              final transferred =
                                  bo.getTransferredPortions(li.menuItemId);
                              final locked = (li.quantity - transferred)
                                  .clamp(0, li.quantity)
                                  .toInt();
                              final isLinked = _items.any((it) =>
                                  it.linkedBulkOrderId == bo.id &&
                                  it.linkedBulkOrderLineId == li.lineId);

                              return Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            '${li.quantity}x ${li.menuItemName}',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: colors.textPrimary,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        InkWell(
                                          onTap: () => _linkBulkOrderLine(bo, li),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: isLinked
                                                  ? Colors.green
                                                      .withOpacity(0.15)
                                                  : primary.withOpacity(0.1),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              border: Border.all(
                                                color: isLinked
                                                    ? Colors.green
                                                    : primary.withOpacity(0.4),
                                              ),
                                            ),
                                            child: Text(
                                              isLinked ? 'Linked ✓' : '+ Transfer',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                                color: isLinked
                                                    ? Colors.green
                                                    : primary,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${li.quantity} ordered = ${transferred.toInt()} transferred + $locked raw locked',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w500,
                                        color: transferred >= li.quantity
                                            ? Colors.teal
                                            : colors.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildWorkbenchCenterCartPane({
    required dynamic colors,
    required Color primary,
    required List<Map<String, dynamic>> sourceOptions,
    required List<Map<String, dynamic>> destOptions,
    required List<DropdownMenuItem<String>> transferTypeItems,
    required String? safeSourceBranchId,
    required String? safeDestBranchId,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Route & Type Header Bar
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      dropdownColor: colors.surface,
                      style: TextStyle(fontSize: 12, color: colors.textPrimary),
                      iconEnabledColor: colors.textSecondary,
                      value: safeSourceBranchId,
                      decoration: InputDecoration(
                        labelText: 'Source Kitchen',
                        labelStyle: TextStyle(fontSize: 11, color: colors.textMuted),
                        filled: true,
                        fillColor: colors.surface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      items: sourceOptions.map((b) => DropdownMenuItem(
                        value: (b['id'] ?? '').toString(),
                        child: Text(b['name']?.toString() ?? '', overflow: TextOverflow.ellipsis),
                      )).toList(),
                      onChanged: (v) {
                        setState(() {
                          _sourceBranchId = v;
                          _sourceBranchName = _branchById(v)?['name']?.toString();
                        });
                      },
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.arrow_forward_rounded, size: 16, color: Colors.grey),
                  ),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      dropdownColor: colors.surface,
                      style: TextStyle(fontSize: 12, color: colors.textPrimary),
                      iconEnabledColor: colors.textSecondary,
                      value: safeDestBranchId,
                      decoration: InputDecoration(
                        labelText: 'Destination Branch',
                        labelStyle: TextStyle(fontSize: 11, color: colors.textMuted),
                        filled: true,
                        fillColor: colors.surface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      items: destOptions.map((b) => DropdownMenuItem(
                        value: (b['id'] ?? '').toString(),
                        child: Text(b['name']?.toString() ?? '', overflow: TextOverflow.ellipsis),
                      )).toList(),
                      onChanged: (v) {
                        setState(() {
                          _destBranchId = v;
                          _destBranchName = _branchById(v)?['name']?.toString();
                        });
                        _loadActiveBulkOrders(v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 170,
                    child: DropdownButtonFormField<String>(
                      dropdownColor: colors.surface,
                      style: TextStyle(fontSize: 12, color: colors.textPrimary),
                      iconEnabledColor: colors.textSecondary,
                      value: SafeDropdown.value(
                        _transferType,
                        transferTypeItems,
                        fallback: AppConstants.transferTypeIngredient,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Type',
                        labelStyle: TextStyle(fontSize: 11, color: colors.textMuted),
                        filled: true,
                        fillColor: colors.surface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      ),
                      items: transferTypeItems,
                      onChanged: (v) {
                        if (v != null) _changeTransferType(v);
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // Cart Header & Add Item Button
        Row(
          children: [
            Text(
              'TRANSFER CART (${_items.length})',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: colors.textMuted,
                letterSpacing: 0.5,
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: _openItemSearchPicker,
              icon: const Icon(Icons.add_circle_outline, size: 16),
              label: Text(_isDishTransferType(_transferType)
                  ? 'Add Dish'
                  : 'Add Ingredient'),
              style: TextButton.styleFrom(
                foregroundColor: primary,
                textStyle:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        // Cart Items List
        Expanded(
          child: _items.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.shopping_cart_outlined,
                          size: 36, color: colors.textMuted),
                      const SizedBox(height: 8),
                      Text(
                        'Transfer cart is empty',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: colors.textSecondary),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Select a bulk order line on the left or click "Add Dish" to begin',
                        style: TextStyle(fontSize: 11, color: colors.textMuted),
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  itemCount: _items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (ctx, i) {
                    final item = _items[i];
                    final isDish =
                        item.itemType == AppConstants.transferItemTypeDish;

                    return Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: item.linkedBulkOrderId != null
                                ? Colors.amber.withOpacity(0.5)
                                : colors.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 3),
                                decoration: BoxDecoration(
                                  color: primary.withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Icon(
                                  isDish
                                      ? Icons.restaurant
                                      : Icons.science_outlined,
                                  size: 14,
                                  color: primary,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.itemName.isNotEmpty
                                          ? item.itemName
                                          : 'Select item...',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: colors.textPrimary,
                                      ),
                                    ),
                                    if (item.linkedBulkOrderId != null)
                                      Text(
                                        'Linked Bulk Line: ${item.linkedBulkOrderLineId ?? "Order Linked"}',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.amber[800],
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              SizedBox(
                                width: 75,
                                child: TextFormField(
                                  initialValue: item.quantity > 0
                                      ? item.quantity.toInt().toString()
                                      : '',
                                  onChanged: (v) =>
                                      item.quantity = double.tryParse(v) ?? 0,
                                  keyboardType: TextInputType.number,
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: colors.textPrimary),
                                  decoration: InputDecoration(
                                    hintText: 'Qty',
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 6),
                                    border: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(6)),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(item.unit,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: colors.textSecondary)),
                              const SizedBox(width: 6),
                              IconButton(
                                icon: const Icon(Icons.remove_circle_outline,
                                    size: 16, color: Colors.red),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                onPressed: () =>
                                    setState(() => _items.removeAt(i)),
                              ),
                            ],
                          ),
                          _buildStockStatus(item, colors),
                        ],
                      ),
                    );
                  },
                ),
        ),
        const SizedBox(height: 8),
        TextFormField(
          controller: _notesCtrl,
          maxLines: 1,
          style: TextStyle(fontSize: 12, color: colors.textPrimary),
          decoration: InputDecoration(
            hintText: 'Dispatch notes & transit instructions (optional)...',
            hintStyle: TextStyle(fontSize: 12, color: colors.textMuted),
            isDense: true,
            filled: true,
            fillColor: colors.surfaceSubtle,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: colors.border),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWorkbenchRightSummaryPane(dynamic colors, Color primary) {
    final double totalPortions =
        _items.fold(0.0, (acc, it) => acc + it.quantity);
    final double totalCarriedValue = _items.fold(
      0.0,
      (acc, it) =>
          acc +
          (it.quantity *
              (it.costPerUnit > 0 ? it.costPerUnit : it.pricePerUnit)),
    );
    final linkedOrdersCount = _items
        .where((it) => it.linkedBulkOrderId != null)
        .map((it) => it.linkedBulkOrderId)
        .toSet()
        .length;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.analytics_outlined, size: 16, color: primary),
              const SizedBox(width: 8),
              Text(
                'ALLOCATION & PREFLIGHT',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Metric Tiles
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border),
            ),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Total Cart Items',
                        style: TextStyle(
                            fontSize: 11, color: colors.textSecondary)),
                    Text('${_items.length}',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: colors.textPrimary)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Total Transfer Units',
                        style: TextStyle(
                            fontSize: 11, color: colors.textSecondary)),
                    Text(
                      '${totalPortions.toInt()} portions',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: colors.textPrimary),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Bulk Orders Linked',
                        style: TextStyle(
                            fontSize: 11, color: colors.textSecondary)),
                    Text(
                      '$linkedOrdersCount order(s)',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: linkedOrdersCount > 0
                              ? Colors.amber[800]
                              : colors.textMuted),
                    ),
                  ],
                ),
                const Divider(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Carried Lot Value',
                        style: TextStyle(
                            fontSize: 11, color: colors.textSecondary)),
                    Text(
                      '${AppConstants.currencySymbol}${totalCarriedValue.toStringAsFixed(2)}',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: primary),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Carries source production lot cost into destination inventory (no fake revenue).',
                  style: TextStyle(fontSize: 10, color: colors.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // Server Integrity Rules Checklist
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.teal.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.teal.withOpacity(0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.verified_outlined,
                        size: 14, color: Colors.teal),
                    const SizedBox(width: 6),
                    Text(
                      'Server Authoritative Rules',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Colors.teal[800]),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '• FEFO batch lot allocation\n• Deterministic idempotency key\n• Raw claims released only on receipt\n• Double deduction blocked by Cloud Functions',
                  style: TextStyle(fontSize: 10, color: colors.textSecondary),
                ),
              ],
            ),
          ),
          const Spacer(),
          // Big Dispatch Button
          SizedBox(
            width: double.infinity,
            height: 44,
            child: ElevatedButton.icon(
              onPressed: _isLoading ? null : _submit,
              icon: _isLoading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.local_shipping_rounded, size: 18),
              label: Text(
                _isLoading ? 'Dispatching...' : 'DISPATCH TRANSFER',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                elevation: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TransferItem {
  String itemType;
  // Ingredient fields
  String? ingredientId;
  // Dish fields
  String? menuItemId;
  // Shared
  String itemName;
  double quantity;
  String unit;
  double costPerUnit;
  double pricePerUnit;
  String purpose;
  String? linkedBulkOrderId;
  String? linkedBulkOrderLineId;

  _TransferItem({String? itemType})
      : itemType = itemType ?? AppConstants.transferItemTypeIngredient,
        itemName = '',
        quantity = 0,
        unit = itemType == AppConstants.transferItemTypeDish
            ? 'portions'
            : 'pieces',
        costPerUnit = 0,
        pricePerUnit = 0,
        purpose = 'pos_sale';
}

class _ReceiveInspectionDialog extends StatefulWidget {
  final Map<String, dynamic> transfer;
  final List<Map<String, dynamic>> items;
  final Future<void> Function(
      List<Map<String, dynamic>>? receivedItems, String? notes) onConfirm;

  const _ReceiveInspectionDialog({
    required this.transfer,
    required this.items,
    required this.onConfirm,
  });

  @override
  State<_ReceiveInspectionDialog> createState() => _ReceiveInspectionDialogState();
}

class _ReceiveInspectionDialogState extends State<_ReceiveInspectionDialog> {
  late final List<double> _dispatchedQuantities;
  late final List<TextEditingController> _receivedControllers;
  late final List<String> _discrepancyReasons;
  final TextEditingController _notesCtrl = TextEditingController();
  bool _isSubmitting = false;
  String? _validationError;

  static const List<String> _reasons = [
    'Spoiled / Quality Rejection',
    'Transit Breakage / Spill',
    'Short Shipped from Central Kitchen',
    'Wrong Item Delivered',
    'Packaging Damaged',
    'Other / Stock Adjustment',
  ];

  @override
  void initState() {
    super.initState();
    _dispatchedQuantities = widget.items.map((item) {
      return (item['quantity'] as num?)?.toDouble() ?? 0.0;
    }).toList();

    _receivedControllers = _dispatchedQuantities.map((qty) {
      return TextEditingController(
          text: qty.toStringAsFixed(qty.truncateToDouble() == qty ? 0 : 2));
    }).toList();

    _discrepancyReasons =
        List<String>.filled(widget.items.length, _reasons.first);
  }

  @override
  void dispose() {
    for (final ctrl in _receivedControllers) {
      ctrl.dispose();
    }
    _notesCtrl.dispose();
    super.dispose();
  }

  bool get _hasDiscrepancy {
    for (int i = 0; i < widget.items.length; i++) {
      final dispatched = _dispatchedQuantities[i];
      final received =
          double.tryParse(_receivedControllers[i].text) ?? dispatched;
      if ((dispatched - received).abs() > 0.0001) return true;
    }
    return false;
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    final List<Map<String, dynamic>> receivedItems = [];
    for (int i = 0; i < widget.items.length; i++) {
      final item = Map<String, dynamic>.from(widget.items[i]);
      final dispatched = _dispatchedQuantities[i];
      final rawText = _receivedControllers[i].text.trim();
      final parsed = double.tryParse(rawText);
      final name = (item['itemName'] ?? item['ingredientName'] ?? 'Item ${i + 1}')
          .toString();
      if (rawText.isEmpty || parsed == null || !parsed.isFinite) {
        setState(() => _validationError =
            'Enter a valid numeric received quantity for "$name".');
        return;
      }
      if (parsed < 0) {
        setState(() => _validationError =
            'Received quantity cannot be negative for "$name".');
        return;
      }
      if (parsed > dispatched + 0.0001) {
        setState(() => _validationError =
            'Received quantity ($parsed) exceeds dispatched ($dispatched) for "$name". Record overages separately.');
        return;
      }
      final damaged =
          double.parse((dispatched - parsed).clamp(0.0, dispatched).toStringAsFixed(4));

      item['receivedQuantity'] = parsed;
      item['quantity'] = parsed;
      item['damagedQuantity'] = damaged;
      item['discrepancyReason'] =
          damaged > 0.0001 ? _discrepancyReasons[i] : null;
      receivedItems.add(item);
    }

    final notes =
        _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim();
    setState(() {
      _isSubmitting = true;
      _validationError = null;
    });
    try {
      await widget.onConfirm(receivedItems, notes);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _validationError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _quickAcceptAll() async {
    if (_isSubmitting) return;
    final notes =
        _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim();
    setState(() {
      _isSubmitting = true;
      _validationError = null;
    });
    try {
      await widget.onConfirm(null, notes);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _validationError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final transferNumber =
        widget.transfer['transferNumber']?.toString() ?? 'Transfer';
    final sourceName =
        widget.transfer['sourceBranchName']?.toString() ?? 'Central Kitchen';
    final destName =
        widget.transfer['destinationBranchName']?.toString() ?? 'Branch';

    return Dialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.border),
      ),
      backgroundColor: colors.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: colors.primary.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.inventory_2_rounded,
                        color: colors.primary, size: 24),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Receiving & Damage Inspection',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$transferNumber • From $sourceName ➔ $destName',
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, size: 20, color: colors.textMuted),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Discrepancy banner
              if (_hasDiscrepancy)
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.orange.withOpacity(0.3)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded,
                          size: 18, color: Colors.orange),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Transit Variance Detected: Shortages and damaged quantities will automatically be recorded as "transfer_in_shrinkage" with your reason.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? Colors.orange.shade200
                                : Colors.orange.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Items list
              Expanded(
                child: ListView.separated(
                  itemCount: widget.items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, i) {
                    final item = widget.items[i];
                    final name = (item['itemName'] ??
                            item['ingredientName'] ??
                            'Item')
                        .toString();
                    final unit = (item['unit'] ?? '').toString();
                    final dispatched = _dispatchedQuantities[i];
                    final received =
                        double.tryParse(_receivedControllers[i].text) ??
                            dispatched;
                    final damaged =
                        (dispatched - received).clamp(0.0, dispatched);
                    final isShort = damaged > 0.0001;

                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.surfaceSubtle,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isShort
                              ? Colors.orange.withOpacity(0.5)
                              : colors.border,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      name,
                                      style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                          color: colors.textPrimary),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Dispatched: ${dispatched.toStringAsFixed(3)} $unit',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: colors.textMuted,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 110,
                                child: TextFormField(
                                  controller: _receivedControllers[i],
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                          decimal: true),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                        RegExp(r'[0-9.]')),
                                  ],
                                  onChanged: (_) => setState(() {}),
                                  decoration: InputDecoration(
                                    labelText: 'Received ($unit)',
                                    labelStyle: TextStyle(
                                        fontSize: 10,
                                        color: colors.textMuted),
                                    isDense: true,
                                    contentPadding:
                                        const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 8),
                                    enabledBorder: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(8),
                                        borderSide: BorderSide(
                                            color: colors.border)),
                                    border: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(8),
                                        borderSide: BorderSide(
                                            color: colors.border)),
                                  ),
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: colors.textPrimary),
                                ),
                              ),
                            ],
                          ),
                          if (isShort) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.red.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '-${damaged.toStringAsFixed(3)} $unit Loss',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Colors.red,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: DropdownButtonFormField<String>(
                                    value: _discrepancyReasons[i],
                                    isExpanded: true,
                                    dropdownColor: colors.surface,
                                    items: _reasons
                                        .map((r) => DropdownMenuItem(
                                              value: r,
                                              child: Text(r,
                                                  style: TextStyle(
                                                      fontSize: 11,
                                                      color: colors.textPrimary)),
                                            ))
                                        .toList(),
                                    onChanged: (val) {
                                      if (val != null) {
                                        setState(() =>
                                            _discrepancyReasons[i] = val);
                                      }
                                    },
                                    decoration: InputDecoration(
                                      labelText: 'Damage / Variance Reason',
                                      labelStyle: TextStyle(
                                          fontSize: 10,
                                          color: colors.textMuted),
                                      isDense: true,
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 6),
                                      enabledBorder: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          borderSide: BorderSide(
                                              color: colors.border)),
                                      border: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          borderSide: BorderSide(
                                              color: colors.border)),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),

              const SizedBox(height: 12),
              // Receiving notes
              TextField(
                controller: _notesCtrl,
                decoration: InputDecoration(
                  hintText:
                      'Intake Notes (driver name, vehicle temp, condition, etc.)',
                  hintStyle:
                      TextStyle(fontSize: 11, color: colors.textMuted),
                  isDense: true,
                  enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.border)),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: colors.border)),
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 10),
                ),
                style: TextStyle(fontSize: 12, color: colors.textPrimary),
              ),
              const SizedBox(height: 16),

              if (_validationError != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: Colors.red.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    _validationError!,
                    style: const TextStyle(
                        fontSize: 12,
                        color: Colors.red,
                        fontWeight: FontWeight.w600),
                  ),
                ),

              // Actions
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _isSubmitting
                        ? null
                        : () => Navigator.pop(context),
                    child: Text('Cancel',
                        style: TextStyle(color: colors.textMuted)),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _isSubmitting ? null : _quickAcceptAll,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      side: BorderSide(color: colors.border),
                    ),
                    child: Text('Quick Accept 100%',
                        style: TextStyle(color: colors.textPrimary)),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _isSubmitting ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                      elevation: 0,
                    ),
                    child: _isSubmitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Text('Confirm Intake',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  ITEM SEARCH PICKER DIALOG (INGREDIENTS & DISHES)
// ═══════════════════════════════════════════════════════════════════════════
class _ItemSearchPickerDialog extends StatefulWidget {
  final bool isDish;
  final List<Map<String, dynamic>> items;
  final String? sourceBranchId;
  final Set<String> alreadySelectedIds;

  const _ItemSearchPickerDialog({
    required this.isDish,
    required this.items,
    this.sourceBranchId,
    required this.alreadySelectedIds,
  });

  @override
  State<_ItemSearchPickerDialog> createState() =>
      _ItemSearchPickerDialogState();
}

class _ItemSearchPickerDialogState extends State<_ItemSearchPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _selectedCategory = 'all';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  double _getAvailableStock(Map<String, dynamic> ingData) {
    final model = IngredientModel.fromMap(
      (ingData['id'] ?? '').toString(),
      ingData,
    );
    if (widget.sourceBranchId != null &&
        widget.sourceBranchId!.trim().isNotEmpty) {
      final bId = widget.sourceBranchId!.trim();
      if (model.branchStocks.containsKey(bId)) {
        return model.getAvailable(bId);
      }
      for (final key in model.branchStocks.keys) {
        if (key.trim().toLowerCase() == bId.toLowerCase()) {
          return model.getAvailable(key);
        }
      }
      if (model.isGlobal) {
        return model.currentStock;
      }
      return model.getAvailable(bId);
    }
    return model.currentStock;
  }

  List<String> get _categories {
    final cats = <String>{'all'};
    for (final item in widget.items) {
      final c = (item['category'] ?? '').toString().trim();
      if (c.isNotEmpty) cats.add(c);
    }
    return cats.toList();
  }

  List<Map<String, dynamic>> get _filteredItems {
    final query = _searchCtrl.text.trim().toLowerCase();
    return widget.items.where((item) {
      if (_selectedCategory != 'all') {
        final cat = (item['category'] ?? '').toString().trim();
        if (cat.toLowerCase() != _selectedCategory.toLowerCase()) return false;
      }
      if (query.isEmpty) return true;
      final name = (item['name'] ?? '').toString().toLowerCase();
      final sku = (item['sku'] ?? '').toString().toLowerCase();
      final barcode = (item['barcode'] ?? '').toString().toLowerCase();
      final category = (item['category'] ?? '').toString().toLowerCase();
      return name.contains(query) ||
          sku.contains(query) ||
          barcode.contains(query) ||
          category.contains(query);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final filtered = _filteredItems;
    final categories = _categories;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: colors.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Container(
        width: 580,
        constraints: const BoxConstraints(maxHeight: 640),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 14, 12),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: primary.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      widget.isDish ? Icons.restaurant : Icons.science_outlined,
                      color: primary,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.isDish
                              ? 'Select Dish to Transfer'
                              : 'Select Ingredient to Transfer',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.isDish
                              ? 'Search prepared dishes and menu items'
                              : 'Search raw materials and commissary stock',
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, size: 20, color: colors.textSecondary),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.border),

            // Search Bar
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                controller: _searchCtrl,
                autofocus: true,
                style: TextStyle(fontSize: 14, color: colors.textPrimary),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: widget.isDish
                      ? 'Search dish name, category...'
                      : 'Search ingredient, barcode, SKU...',
                  hintStyle: TextStyle(fontSize: 13, color: colors.textMuted),
                  prefixIcon: Icon(Icons.search, size: 20, color: colors.textMuted),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: Icon(Icons.clear, size: 18, color: colors.textMuted),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {});
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: colors.surfaceSubtle,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: colors.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: colors.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: primary, width: 1.5),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                ),
              ),
            ),

            // Category Filter Chips
            if (categories.length > 2)
              SizedBox(
                height: 36,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: categories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, idx) {
                    final cat = categories[idx];
                    final isSelected = _selectedCategory.toLowerCase() ==
                        cat.toLowerCase();
                    return ChoiceChip(
                      label: Text(
                        cat == 'all' ? 'All Items' : cat,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: isSelected
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: isSelected
                              ? Colors.white
                              : colors.textSecondary,
                        ),
                      ),
                      selected: isSelected,
                      selectedColor: primary,
                      backgroundColor: colors.surfaceSubtle,
                      side: BorderSide(
                        color: isSelected ? primary : colors.border,
                      ),
                      onSelected: (val) {
                        if (val) {
                          setState(() => _selectedCategory = cat);
                        }
                      },
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    );
                  },
                ),
              ),

            const SizedBox(height: 6),

            // Results List
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.search_off_rounded,
                            size: 48,
                            color: colors.textMuted,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'No matching items found',
                            style: TextStyle(
                              color: colors.textMuted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (context, idx) {
                        final item = filtered[idx];
                        final itemId = (item['id'] ?? '').toString();
                        final name = (item['name'] ?? '').toString();
                        final category = (item['category'] ?? '').toString();
                        final isAlreadyAdded =
                            widget.alreadySelectedIds.contains(itemId);

                        double available = 0.0;
                        String unit = '';
                        if (widget.isDish) {
                          final sourceId = widget.sourceBranchId ?? '';
                          available = DishStockService.getSellableStockFromData(
                            item,
                            sourceId,
                          );
                          unit = 'portions';
                        } else {
                          available = _getAvailableStock(item);
                          unit = (item['unit'] ?? 'pieces').toString();
                        }
                        final hasSource = widget.sourceBranchId != null &&
                            widget.sourceBranchId!.trim().isNotEmpty;
                        final isOutOfStock = hasSource && available <= 0;

                        return Material(
                          color: colors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => Navigator.pop(context, item),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isAlreadyAdded
                                      ? primary.withOpacity(0.4)
                                      : colors.border,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: (widget.isDish
                                              ? Colors.amber
                                              : (isOutOfStock
                                                  ? colors.danger
                                                  : primary))
                                          .withOpacity(0.12),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Icon(
                                      widget.isDish
                                          ? Icons.restaurant
                                          : (isOutOfStock
                                              ? Icons.warning_amber_rounded
                                              : Icons.science_outlined),
                                      size: 16,
                                      color: widget.isDish
                                          ? Colors.amber.shade700
                                          : (isOutOfStock
                                              ? colors.danger
                                              : primary),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                name,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13,
                                                  color: isOutOfStock
                                                      ? colors.danger
                                                      : colors.textPrimary,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (isAlreadyAdded)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: primary.withOpacity(0.15),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  'In Transfer',
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w700,
                                                    color: primary,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Row(
                                          children: [
                                            if (category.isNotEmpty) ...[
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 1.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: colors.surface,
                                                  borderRadius:
                                                      BorderRadius.circular(4),
                                                  border: Border.all(
                                                      color: colors.border),
                                                ),
                                                child: Text(
                                                  category,
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    color: colors.textSecondary,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                            ],
                                            if (widget.isDish) ...[
                                              Text(
                                                'Price: QAR ${((item['price'] as num?)?.toDouble() ?? 0).toStringAsFixed(2)}',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: colors.textSecondary,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                !hasSource
                                                    ? 'Stock: ${available.toStringAsFixed(0)} portions'
                                                    : (isOutOfStock
                                                        ? 'OUT OF STOCK'
                                                        : 'Avail: ${available.toStringAsFixed(0)} portions'),
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: isOutOfStock
                                                      ? colors.danger
                                                      : colors.success,
                                                ),
                                              ),
                                            ]
                                            else if (!hasSource) ...[
                                              Text(
                                                'Total Stock: ${available.toStringAsFixed(2)} $unit',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: available > 0
                                                      ? colors.success
                                                      : colors.textSecondary,
                                                ),
                                              ),
                                            ] else ...[
                                              Text(
                                                isOutOfStock
                                                    ? 'OUT OF STOCK'
                                                    : 'Avail: ${available.toStringAsFixed(2)} $unit',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: isOutOfStock
                                                      ? FontWeight.bold
                                                      : FontWeight.w600,
                                                  color: isOutOfStock
                                                      ? colors.danger
                                                      : colors.success,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(
                                    Icons.add_circle_outline,
                                    size: 20,
                                    color: isAlreadyAdded
                                        ? primary
                                        : colors.textMuted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
