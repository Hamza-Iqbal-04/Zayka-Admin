import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/inventory/central_kitchen_service.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../utils/currency_formatter.dart';
import '../../services/core/screen_action_service.dart';
import '../../utils/responsive_helper.dart';
import '../../services/core/global_search_service.dart';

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

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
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

    if (actionService.pendingAction == ScreenAction.newTransfer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        actionService.clearAction();
        _showCreateTransferDialog(context);
      });
    }

    // ✅ Set background to transparent so MainScreen's white container shows through
    return Container(
      color: Colors.transparent,
      child: Column(
        children: [
          // ── Header (Hidden on Desktop because MainScreen has its own AppBar) ──
          if (!isDesktop)
            Container(
              padding: const EdgeInsets.fromLTRB(32, 28, 32, 0),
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
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('CENTRAL KITCHEN',
                          style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w900,
                              color: theme.textTheme.bodyLarge?.color,
                              letterSpacing: -0.5)),
                      Text(
                          'Manage production, stock transfers & branch distribution',
                          style: TextStyle(
                              color: theme.textTheme.bodySmall?.color,
                              fontWeight: FontWeight.w500,
                              fontSize: 13)),
                    ],
                  ),
                  const Spacer(),
                  ElevatedButton.icon(
                    onPressed: () => _showCreateTransferDialog(context),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('NEW TRANSFER'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      elevation: 0,
                      textStyle: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 24),

          // ── Stats Row ──
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: _StatsRow(
              branchIds: filterBranchIds,
              ckService: _ckService,
              primary: primary,
              isSuperAdmin: userScope.isSuperAdmin,
            ),
          ),
          const SizedBox(height: 32),

          // ── Tab Bar ──
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 32),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withOpacity(0.05)
                  : const Color(0xFFF1F5F9), // Clean subtle contrast for tabs
              borderRadius: BorderRadius.circular(12),
            ),
            child: TabBar(
              controller: _tabController,
              indicator: BoxDecoration(
                color: primary,
                borderRadius: BorderRadius.circular(10),
              ),
              labelColor: Colors.white,
              unselectedLabelColor:
                  isDark ? Colors.white70 : Colors.grey.shade700,
              labelStyle:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              unselectedLabelStyle:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              indicatorSize: TabBarIndicatorSize.tab,
              dividerColor: Colors.transparent,
              padding: const EdgeInsets.all(4),
              tabs: const [
                Tab(text: 'ALL TRANSFERS'),
                Tab(text: 'PENDING APPROVAL'),
                Tab(text: 'INCOMING'),
                Tab(text: 'HISTORY'),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // ── Tab Content ──
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _AllTransfersTab(
                  branchIds: filterBranchIds,
                  ckService: _ckService,
                  isSuperAdmin: userScope.isSuperAdmin,
                  userEmail: userScope.userEmail,
                  searchQuery: currentSearchQuery,
                ),
                _PendingApprovalTab(
                  branchIds: filterBranchIds,
                  ckService: _ckService,
                  userEmail: userScope.userEmail,
                  isSuperAdmin: userScope.isSuperAdmin,
                  searchQuery: currentSearchQuery,
                ),
                _IncomingTab(
                  branchIds: filterBranchIds,
                  ckService: _ckService,
                  userEmail: userScope.userEmail,
                  isSuperAdmin: userScope.isSuperAdmin,
                  searchQuery: currentSearchQuery,
                ),
                _HistoryTab(
                  branchIds: filterBranchIds,
                  ckService: _ckService,
                  isSuperAdmin: userScope.isSuperAdmin,
                  searchQuery: currentSearchQuery,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ═════════════════════════════════════════════════════════════════════════
  //  CREATE TRANSFER DIALOG
  // ═════════════════════════════════════════════════════════════════════════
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
  final List<String> branchIds;
  final CentralKitchenService ckService;
  final Color primary;
  final bool isSuperAdmin;

  const _StatsRow({
    required this.branchIds,
    required this.ckService,
    required this.primary,
    required this.isSuperAdmin,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: ckService.streamTransfers(branchIds, isSuperAdmin: isSuperAdmin),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildUnavailableStats(theme);
        }
        if (!snapshot.hasData) {
          return _buildLoadingStats(theme);
        }
        final transfers = snapshot.data ?? [];
        final pending = transfers
            .where((t) => t['status'] == AppConstants.transferStatusPending)
            .length;
        final inTransit = transfers
            .where((t) => t['status'] == AppConstants.transferStatusInTransit)
            .length;
        final received = transfers
            .where((t) => t['status'] == AppConstants.transferStatusReceived)
            .length;
        final total = transfers.length;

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

        return LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth < 760) {
            final width = (constraints.maxWidth - 16) / 2;
            return Wrap(
              spacing: 16,
              runSpacing: 16,
              children: cards
                  .map((card) =>
                      SizedBox(width: width.clamp(220.0, 360.0), child: card))
                  .toList(),
            );
          }
          return Row(
            children: [
              for (int i = 0; i < cards.length; i++) ...[
                Expanded(child: cards[i]),
                if (i != cards.length - 1) const SizedBox(width: 16),
              ],
            ],
          );
        });
      },
    );
  }

  Widget _buildLoadingStats(ThemeData theme) {
    return const SizedBox(
      height: 96,
      child: Center(child: CircularProgressIndicator()),
    );
  }

  Widget _buildUnavailableStats(ThemeData theme) {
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
    return Row(
      children: [
        for (int i = 0; i < cards.length; i++) ...[
          Expanded(child: cards[i]),
          if (i != cards.length - 1) const SizedBox(width: 16),
        ],
      ],
    );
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
  final List<String> branchIds;
  final CentralKitchenService ckService;
  final bool isSuperAdmin;
  final String userEmail;
  final String searchQuery;

  const _AllTransfersTab({
    required this.branchIds,
    required this.ckService,
    required this.isSuperAdmin,
    required this.userEmail,
    required this.searchQuery,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: ckService.streamTransfers(branchIds, isSuperAdmin: isSuperAdmin),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Transfers could not load',
            message:
                'Refresh this screen. If transfers still do not load, contact an admin.',
            source: 'CentralKitchenScreen.allTransfers',
            error: snapshot.error,
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final transfers = snapshot.data!;
        if (transfers.isEmpty) {
          return _buildEmptyState(context, 'No transfers yet',
              'Create your first stock transfer to distribute inventory.');
        }
        return _TransferListView(
          transfers: transfers,
          ckService: ckService,
          userEmail: userEmail,
          searchQuery: searchQuery,
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  PENDING APPROVAL TAB
//  Shows transfers WHERE this branch is the SOURCE (needs to approve/dispatch)
// ═══════════════════════════════════════════════════════════════════════════
class _PendingApprovalTab extends StatelessWidget {
  final List<String> branchIds;
  final CentralKitchenService ckService;
  final bool isSuperAdmin;
  final String userEmail;
  final String searchQuery;

  const _PendingApprovalTab({
    required this.branchIds,
    required this.ckService,
    required this.userEmail,
    required this.isSuperAdmin,
    required this.searchQuery,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: ckService.streamTransfersByStatus(
        branchIds: branchIds,
        status: AppConstants.transferStatusPending,
        isSuperAdmin: isSuperAdmin,
        roleFilter: 'source',
      ),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildEmptyState(context, 'Transfers unavailable',
              'Pending transfers could not be refreshed. Please try again.');
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final transfers = snapshot.data!;
        if (transfers.isEmpty) {
          return _buildEmptyState(context, 'No pending transfers',
              'Transfers you need to approve will appear here.');
        }
        return _TransferListView(
          transfers: transfers,
          ckService: ckService,
          userEmail: userEmail,
          showApproveActions: true,
          searchQuery: searchQuery,
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  INCOMING TAB
//  Shows transfers WHERE this branch is the DESTINATION (needs to receive)
// ═══════════════════════════════════════════════════════════════════════════
class _IncomingTab extends StatelessWidget {
  final List<String> branchIds;
  final CentralKitchenService ckService;
  final String userEmail;
  final bool isSuperAdmin;
  final String searchQuery;

  const _IncomingTab({
    required this.branchIds,
    required this.ckService,
    required this.userEmail,
    required this.isSuperAdmin,
    required this.searchQuery,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: ckService.streamTransfersByStatus(
        branchIds: branchIds,
        status: AppConstants.transferStatusInTransit,
        isSuperAdmin: isSuperAdmin,
        roleFilter: 'destination',
      ),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildEmptyState(context, 'Incoming transfers unavailable',
              'Incoming transfers could not be refreshed. Please try again.');
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final transfers = snapshot.data!;
        if (transfers.isEmpty) {
          return _buildEmptyState(context, 'No incoming transfers',
              'Transfers being sent to this branch will appear here.');
        }
        return _TransferListView(
          transfers: transfers,
          ckService: ckService,
          userEmail: userEmail,
          showReceiveActions: true,
          searchQuery: searchQuery,
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  HISTORY TAB
//  Shows received/cancelled transfers. Branch sees only their own history.
// ═══════════════════════════════════════════════════════════════════════════
class _HistoryTab extends StatelessWidget {
  final List<String> branchIds;
  final CentralKitchenService ckService;
  final bool isSuperAdmin;
  final String searchQuery;

  const _HistoryTab({
    required this.branchIds,
    required this.ckService,
    required this.isSuperAdmin,
    required this.searchQuery,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: ckService.streamTransfers(branchIds, isSuperAdmin: isSuperAdmin),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildEmptyState(context, 'History unavailable',
              'Transfer history could not be refreshed. Please try again.');
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        // Only completed/cancelled transfers
        final transfers = snapshot.data!
            .where((t) =>
                t['status'] == AppConstants.transferStatusReceived ||
                t['status'] == AppConstants.transferStatusCancelled)
            .toList();
        if (transfers.isEmpty) {
          return _buildEmptyState(context, 'No history yet',
              'Completed transfers will appear here.');
        }
        return _TransferListView(
          transfers: transfers,
          ckService: ckService,
          userEmail: '', // Not needed for history
          searchQuery: searchQuery,
        );
      },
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

  const _TransferListView({
    required this.transfers,
    required this.ckService,
    required this.userEmail,
    this.showApproveActions = false,
    this.showReceiveActions = false,
    this.searchQuery = '',
  });

  @override
  State<_TransferListView> createState() => _TransferListViewState();
}

class _TransferListViewState extends State<_TransferListView> {
  final Map<String, String> _processingActionByTransferId = {};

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

    final rowCount = (filteredTransfers.length / 2).ceil();
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
      itemCount: rowCount,
      itemBuilder: (context, rowIndex) {
        final firstIndex = rowIndex * 2;
        final secondIndex = firstIndex + 1;
        final hasSecond = secondIndex < filteredTransfers.length;

        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _buildTransferCard(
                  filteredTransfers[firstIndex],
                  isDark,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  primary,
                  theme,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: hasSecond
                    ? _buildTransferCard(
                        filteredTransfers[secondIndex],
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
          ),
        );
      },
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
                                '${_safeTransferNumber(item['quantity']).toStringAsFixed(1)} ${_safeText(item['unit'])}',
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
                  if (widget.showApproveActions && status == 'pending') ...[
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
                  if (widget.showReceiveActions && status == 'in_transit')
                    ElevatedButton.icon(
                      onPressed: isBusy
                          ? null
                          : () => _receiveTransfer(context, transferId),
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
                    ),

                  // Cancel action for pending/in_transit
                  if (!widget.showApproveActions &&
                      !widget.showReceiveActions &&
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
    try {
      await widget.ckService.approveAndDispatch(
          transferId: transferId, approvedBy: widget.userEmail);
      if (mounted) {
        messenger.showSnackBar(const SnackBar(
          content: Text('✅ Transfer approved and dispatched!'),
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

  Future<void> _receiveTransfer(BuildContext context, String transferId) async {
    if (!_beginProcessing(transferId, 'receive')) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await widget.ckService.receiveTransfer(
          transferId: transferId, receivedBy: widget.userEmail);
      if (mounted) {
        messenger.showSnackBar(const SnackBar(
          content: Text('✅ Transfer received successfully!'),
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

  Future<void> _cancelTransfer(BuildContext context, String transferId) async {
    if (!_beginProcessing(transferId, 'cancel')) return;
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Cancel Transfer?'),
        content: const Text(
            'This will cancel the transfer. If stock was already moved, it will be rolled back.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('No')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Cancel Transfer',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (!mounted) {
      _endProcessing(transferId);
      return;
    }
    if (confirmed != true) {
      _endProcessing(transferId);
      return;
    }

    try {
      await widget.ckService.cancelTransfer(
          transferId: transferId, cancelledBy: widget.userEmail);
      if (mounted) {
        messenger.showSnackBar(const SnackBar(
          content: Text('Transfer cancelled.'),
          backgroundColor: Colors.orange,
        ));
      }
    } catch (e) {
      if (!context.mounted) return;
      showAppErrorDialog(context, e);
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

    // ✅ Setup Premium Modal
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);

    final createdAt = _safeTransferDate(transfer['createdAt']);
    final dateStr = createdAt != null
        ? '${createdAt.day}/${createdAt.month}/${createdAt.year} ${createdAt.hour.toString().padLeft(2, '0')}:${createdAt.minute.toString().padLeft(2, '0')}'
        : 'Unknown Date';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return Container(
          height: MediaQuery.of(context).size.height * 0.85,
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
          ),
          child: Column(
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
                                          isDish
                                              ? 'Dish Transfer'
                                              : 'Ingredient Transfer',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0.5,
                                            color: (isDark
                                                    ? Colors.white
                                                    : Colors.black)
                                                .withOpacity(0.5),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text(
                                        '${qty.toStringAsFixed(1)} ${_safeText(item['unit'])}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: 15),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Total: QAR ${total.toStringAsFixed(2)}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: theme.colorScheme.primary,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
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
                    const Text('Total Value',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w800)),
                    Text(
                      CurrencyFormatter.format(
                          _safeTransferNumber(transfer['totalCost'])),
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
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

  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _ingredients = [];
  List<Map<String, dynamic>> _menuItems = [];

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
    if (branchId == null || branchId.isEmpty) return null;
    for (final branch in _branches) {
      if ((branch['id'] ?? '').toString() == branchId) return branch;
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
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Change transfer type?'),
          content: const Text(
              'Changing the transfer type will clear the current item list.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep Editing'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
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
    if (selectedId == null || selectedId.isEmpty) return null;
    final count =
        options.where((b) => (b['id'] ?? '').toString() == selectedId).length;
    return count == 1 ? selectedId : null;
  }

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    try {
      final branches = await widget.ckService.getAllBranches();
      final ingredientSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionIngredients)
          .where('isActive', isEqualTo: true)
          .get();
      final ingredients =
          ingredientSnap.docs.map((d) => {...d.data(), 'id': d.id}).toList();
      final menuItems = await widget.ckService.getMenuItems();

      if (mounted) {
        setState(() {
          _loadError = null;
          _branches = _uniqueById(branches);
          _ingredients = _uniqueById(ingredients);
          _menuItems = _uniqueById(menuItems);
        });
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

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;
    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    final dialogWidth =
        (MediaQuery.of(context).size.width - 48).clamp(320.0, 560.0);

    final isBranchRequest = _transferType == AppConstants.transferTypeBranchRequest;

    final sourceOptions = _branches.where((b) {
      final id = (b['id'] ?? '').toString();
      if (id == _destBranchId) return false;
      if (isBranchRequest) {
        return b['isCentralKitchen'] == true;
      }
      return true;
    }).toList();

    final destOptions = _branches.where((b) {
      final id = (b['id'] ?? '').toString();
      if (id == _sourceBranchId) return false;
      if (isBranchRequest) {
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
              _sourceBranchId = sourceOptions.first['id'] as String?;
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
          }
        });
      }
    }

    final safeSourceBranchId = _safeBranchValue(_sourceBranchId, sourceOptions);
    final safeDestBranchId = _safeBranchValue(_destBranchId, destOptions);
    final routeInvalid = safeSourceBranchId == null ||
        safeDestBranchId == null ||
        _sourceBranchId == _destBranchId;
    final transferTypeItems = SafeDropdown.uniqueItems(
      <DropdownMenuItem<String>>[
        DropdownMenuItem<String>(
          value: AppConstants.transferTypeIngredient,
          child: const Row(children: [
            Icon(Icons.science_outlined, size: 14),
            SizedBox(width: 6),
            Text('Ingredient Transfer'),
          ]),
        ),
        DropdownMenuItem<String>(
          value: AppConstants.transferTypeProduction,
          child: const Row(children: [
            Icon(Icons.factory_outlined, size: 14),
            SizedBox(width: 6),
            Text('Production Distribution'),
          ]),
        ),
        DropdownMenuItem<String>(
          value: AppConstants.transferTypeBranchRequest,
          child: const Row(children: [
            Icon(Icons.store_mall_directory_outlined, size: 14),
            SizedBox(width: 6),
            Text('Branch Request'),
          ]),
        ),
      ],
    );

    return AlertDialog(
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF303134)
          : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      actionsOverflowAlignment: OverflowBarAlignment.end,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(children: [
        Icon(Icons.swap_horiz, color: primary),
        const SizedBox(width: 10),
        const Expanded(
          child: Text('Create Stock Transfer',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        ),
        IconButton(
          onPressed: () => Navigator.pop(context),
          icon: Icon(Icons.close, size: 20, color: theme.disabledColor),
        ),
      ]),
      content: SizedBox(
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
                    color: Colors.orange.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.orange.withOpacity(0.35)),
                  ),
                  child: Text(
                    _loadError!,
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              // Transfer Type
              Text('TRANSFER TYPE',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: theme.textTheme.bodySmall?.color,
                      letterSpacing: 1)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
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
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                ),
                items: transferTypeItems,
              ),
              const SizedBox(height: 16),

              // Source Branch
              Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('SOURCE',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: theme.textTheme.bodySmall?.color,
                              letterSpacing: 1)),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: safeSourceBranchId,
                        hint: const Text('Select source'),
                        isExpanded: true,
                        items: sourceOptions
                            .map((b) => DropdownMenuItem<String>(
                                  value: b['id'] as String,
                                  child: Row(children: [
                                    Icon(
                                        b['isCentralKitchen'] == true
                                            ? Icons.factory
                                            : Icons.store,
                                        size: 14,
                                        color: primary),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        b['name'] ?? '',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ]),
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
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 12),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Icon(Icons.arrow_forward, color: primary),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('DESTINATION',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: theme.textTheme.bodySmall?.color,
                              letterSpacing: 1)),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: safeDestBranchId,
                        hint: const Text('Select destination'),
                        isExpanded: true,
                        items: destOptions
                            .map((b) => DropdownMenuItem<String>(
                                  value: b['id'] as String,
                                  child: Row(children: [
                                    Icon(
                                        b['isCentralKitchen'] == true
                                            ? Icons.factory
                                            : Icons.store,
                                        size: 14,
                                        color: primary),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        b['name'] ?? '',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ]),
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
                        },
                        decoration: InputDecoration(
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
              const SizedBox(height: 20),

              // Items
              Row(children: [
                Text('ITEMS',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: theme.textTheme.bodySmall?.color,
                        letterSpacing: 1)),
                const Spacer(),
                TextButton.icon(
                  onPressed: _addItem,
                  icon: const Icon(Icons.add, size: 14),
                  label: const Text('Add Item'),
                  style: TextButton.styleFrom(
                    foregroundColor: primary,
                    textStyle: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ]),
              const SizedBox(height: 8),

              if (_items.isEmpty)
                Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF202124)
                        : const Color(0xFFF9FAFB),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: glassBorder),
                  ),
                  child: Center(
                    child: Text('Add items to transfer',
                        style:
                            TextStyle(color: theme.textTheme.bodySmall?.color)),
                  ),
                )
              else
                ...List.generate(_items.length, (i) {
                  final item = _items[i];
                  final isDish =
                      item.itemType == AppConstants.transferItemTypeDish;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isDark
                          ? const Color(0xFF202124)
                          : const Color(0xFFF9FAFB),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color:
                              isDish ? primary.withOpacity(0.3) : glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Row 1: Type toggle + delete
                        Row(children: [
                          // Item type static label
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
                            onPressed: () => setState(() => _items.removeAt(i)),
                            icon: const Icon(Icons.remove_circle_outline,
                                size: 18, color: Colors.red),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ]),
                        const SizedBox(height: 8),
                        // Row 2: Item selector + qty
                        Row(children: [
                          Expanded(
                            flex: 3,
                            child: isDish
                                ? DropdownButtonFormField<String>(
                                    value: _safeBranchValue(
                                        item.menuItemId, _menuItems),
                                    hint: const Text('Select dish',
                                        style: TextStyle(fontSize: 12)),
                                    items: _menuItems
                                        .map((m) => DropdownMenuItem<String>(
                                              value: m['id'] as String,
                                              child: Row(children: [
                                                const Icon(Icons.restaurant,
                                                    size: 13,
                                                    color: Color(0xFF8AB4F8)),
                                                const SizedBox(width: 6),
                                                Expanded(
                                                    child: Text(m['name'] ?? '',
                                                        style: const TextStyle(
                                                            fontSize: 12),
                                                        overflow: TextOverflow
                                                            .ellipsis)),
                                              ]),
                                            ))
                                        .toList(),
                                    onChanged: (v) {
                                      final m = _menuItems
                                          .firstWhere((x) => x['id'] == v);
                                      setState(() {
                                        item.menuItemId = v;
                                        item.itemName = m['name'] ?? '';
                                        item.unit = 'portions';
                                        item.pricePerUnit =
                                            (m['price'] as num?)?.toDouble() ??
                                                0;
                                      });
                                    },
                                    isExpanded: true,
                                    decoration: const InputDecoration(
                                      border: InputBorder.none,
                                      isDense: true,
                                      contentPadding: EdgeInsets.zero,
                                    ),
                                  )
                                : DropdownButtonFormField<String>(
                                    value: _safeBranchValue(
                                        item.ingredientId, _ingredients),
                                    hint: const Text('Select ingredient',
                                        style: TextStyle(fontSize: 12)),
                                    items: _ingredients
                                        .map((ing) {
                                          final available = _getAvailableStock(ing);
                                          final hasSource = _sourceBranchId != null;
                                          final stockText = hasSource
                                              ? ' (Stock: ${available.toStringAsFixed(1)} ${ing['unit'] ?? 'pieces'})'
                                              : '';
                                          final isOutOfStock = hasSource && available <= 0;
                                          final label = '${ing['name'] ?? ''}${isOutOfStock ? ' - OUT OF STOCK' : stockText}';
                                          return DropdownMenuItem<String>(
                                            value: ing['id'] as String,
                                            child: Text(
                                              label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: isOutOfStock ? Colors.red : null,
                                                fontWeight: isOutOfStock ? FontWeight.bold : null,
                                              ),
                                            ),
                                          );
                                        })
                                        .toList(),
                                    onChanged: (v) {
                                      final ing = _ingredients
                                          .firstWhere((x) => x['id'] == v);
                                      setState(() {
                                        item.ingredientId = v;
                                        item.itemName = ing['name'] ?? '';
                                        item.unit = ing['unit'] ?? 'pieces';
                                        item.costPerUnit =
                                            (ing['costPerUnit'] as num?)
                                                    ?.toDouble() ??
                                                0;
                                      });
                                    },
                                    isExpanded: true,
                                    decoration: const InputDecoration(
                                      border: InputBorder.none,
                                      isDense: true,
                                      contentPadding: EdgeInsets.zero,
                                    ),
                                  ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 72,
                            child: TextFormField(
                              initialValue: item.quantity > 0
                                  ? item.quantity.toString()
                                  : '',
                              onChanged: (v) =>
                                  item.quantity = double.tryParse(v) ?? 0,
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(
                                hintText: 'Qty',
                                hintStyle: const TextStyle(fontSize: 12),
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8)),
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 8),
                              ),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(item.unit,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: theme.textTheme.bodySmall?.color)),
                        ]),
                        _buildStockStatus(item, theme),
                        if (isDish) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: DropdownButtonFormField<String>(
                                  value: item.purpose,
                                  decoration: InputDecoration(
                                    labelText: 'Purpose',
                                    labelStyle: const TextStyle(fontSize: 11),
                                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                  ),
                                  style: const TextStyle(fontSize: 12),
                                  items: const [
                                    DropdownMenuItem(
                                      value: 'pos_sale',
                                      child: Text('🛒 POS / Online Sale', style: TextStyle(fontSize: 12)),
                                    ),
                                    DropdownMenuItem(
                                      value: 'bulk_order',
                                      child: Text('🎉 Bulk Order Reserved', style: TextStyle(fontSize: 12)),
                                    ),
                                  ],
                                  onChanged: (val) {
                                    if (val != null) {
                                      setState(() {
                                        item.purpose = val;
                                        if (val != 'bulk_order') {
                                          item.linkedBulkOrderId = null;
                                        }
                                      });
                                    }
                                  },
                                ),
                              ),
                              if (item.purpose == 'bulk_order') ...[
                                const SizedBox(width: 8),
                                Expanded(
                                  flex: 3,
                                  child: TextFormField(
                                    initialValue: item.linkedBulkOrderId ?? '',
                                    onChanged: (val) => item.linkedBulkOrderId = val.trim(),
                                    decoration: InputDecoration(
                                      labelText: 'Bulk Order ID (Optional)',
                                      labelStyle: const TextStyle(fontSize: 11),
                                      hintText: 'Order # or ID',
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                                      isDense: true,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                    ),
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ],
                          ),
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
                decoration: InputDecoration(
                  hintText: 'Notes (optional)',
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10)),
                  contentPadding: const EdgeInsets.all(12),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('Cancel',
              style: TextStyle(color: theme.textTheme.bodySmall?.color)),
        ),
        ElevatedButton(
          onPressed: (_isLoading || routeInvalid) ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: primary,
            foregroundColor: Colors.white,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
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
    );
  }

  void _addItem() {
    setState(() => _items.add(_TransferItem(
          itemType: _isDishTransferType(_transferType)
              ? AppConstants.transferItemTypeDish
              : AppConstants.transferItemTypeIngredient,
        )));
  }

  double _getAvailableStock(Map<String, dynamic> ingData) {
    if (_sourceBranchId == null || _sourceBranchId!.isEmpty) return 0.0;
    final branchStocks = ingData['branchStocks'] as Map<String, dynamic>? ?? {};
    final branchReserved = ingData['branchReservedStocks'] as Map<String, dynamic>? ?? {};
    final onHand = (branchStocks[_sourceBranchId] as num?)?.toDouble() ?? 0.0;
    final reserved = (branchReserved[_sourceBranchId] as num?)?.toDouble() ?? 0.0;
    return onHand - reserved;
  }

  Widget _buildStockStatus(_TransferItem item, ThemeData theme) {
    if (_sourceBranchId == null || item.ingredientId == null || item.itemType != AppConstants.transferItemTypeIngredient) {
      return const SizedBox.shrink();
    }
    final ingData = _ingredients.firstWhere(
      (ing) => ing['id'] == item.ingredientId,
      orElse: () => <String, dynamic>{},
    );
    if (ingData.isEmpty) return const SizedBox.shrink();

    final available = _getAvailableStock(ingData);
    final unit = ingData['unit'] ?? 'pieces';

    if (available <= 0) {
      return Padding(
        padding: const EdgeInsets.only(top: 6, left: 2),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 14),
            const SizedBox(width: 4),
            const Text(
              'OUT OF STOCK',
              style: TextStyle(color: Colors.red, fontSize: 11, fontWeight: FontWeight.bold),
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
            exceeds ? Icons.warning_amber_rounded : Icons.info_outline,
            color: exceeds ? Colors.orange : theme.colorScheme.primary,
            size: 14,
          ),
          const SizedBox(width: 4),
          Text(
            exceeds
                ? 'Quantity exceeds available stock ($available $unit)'
                : 'Available Stock: $available $unit',
            style: TextStyle(
              color: exceeds ? Colors.orange : theme.textTheme.bodySmall?.color,
              fontSize: 11,
              fontWeight: exceeds ? FontWeight.bold : FontWeight.normal,
            ),
          ),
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
      if (item.itemType == AppConstants.transferItemTypeIngredient &&
          item.ingredientId == null) {
        _showError('Please select an ingredient for all ingredient items.');
        return;
      }

      // Check available stock for ingredients
      if (item.itemType == AppConstants.transferItemTypeIngredient) {
        final ingData =
            _ingredients.firstWhere((ing) => ing['id'] == item.ingredientId);
        final branchStocks =
            ingData['branchStocks'] as Map<String, dynamic>? ?? {};
        final branchReserved =
            ingData['branchReservedStocks'] as Map<String, dynamic>? ?? {};

        final onHand = (branchStocks[_sourceBranchId] as num?)?.toDouble() ?? 0;
        final reserved =
            (branchReserved[_sourceBranchId] as num?)?.toDouble() ?? 0;
        final available = onHand - reserved;

        if (available < item.quantity) {
          _showError(
            'Insufficient stock for "${item.itemName}": Available $available, Requested ${item.quantity}',
          );
          return;
        }
      }
    }

    setState(() => _isLoading = true);

    try {
      final userScope = context.read<UserScopeService>();
      await widget.ckService.createTransfer(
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
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Transfer created successfully!'),
          backgroundColor: Colors.green,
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
