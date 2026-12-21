import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/CancellationDialog.dart';
import '../../Widgets/RiderAssignment.dart';
import '../../Widgets/AutoAssignmentTracker.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../utils/currency_formatter.dart';
import '../../services/core/global_search_service.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/app_feature_service.dart';
import '../../utils/responsive_helper.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Date Preset Enum
// ─────────────────────────────────────────────────────────────────────────────
enum _DatePreset { today, yesterday, last7, last30, allTime, custom }

// ─────────────────────────────────────────────────────────────────────────────
// Main Screen
// ─────────────────────────────────────────────────────────────────────────────
class ManualAssignmentScreenLarge extends StatefulWidget {
  const ManualAssignmentScreenLarge({super.key});

  @override
  State<ManualAssignmentScreenLarge> createState() =>
      _ManualAssignmentScreenLargeState();
}

class _ManualAssignmentScreenLargeState
    extends State<ManualAssignmentScreenLarge> {
  String? _selectedOrderId;
  bool _selectionDismissed = false;
  // Manual-assignment orders are operational until resolved. Default to All
  // Time so abandoned orders from a previous business day never disappear.
  _DatePreset _datePreset = _DatePreset.allTime;
  late DateTimeRange _customDateRange;

  @override
  void initState() {
    super.initState();
    _customDateRange = _todayRange();
  }

  // ── Query Builder ────────────────────────────────────────────────────────
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _buildOrdersStream(
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) {
    final baseQuery = FirebaseFirestore.instance
        .collection('Orders')
        .where('status', isEqualTo: 'needs_rider_assignment')
        .where('Order_type', isEqualTo: 'delivery')
        .orderBy('timestamp', descending: true);

    final filterBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );
    final scopedBranchIds = filterBranchIds.isNotEmpty
        ? filterBranchIds
        : (userScope.isSuperAdmin ? const <String>[] : userScope.branchIds);

    if (scopedBranchIds.isEmpty) {
      return userScope.isSuperAdmin
          ? baseQuery.limit(500).snapshots().map((snapshot) => snapshot.docs)
          : Stream.value(const <QueryDocumentSnapshot<Map<String, dynamic>>>[]);
    }

    final cleanBranchIds = scopedBranchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false)
      ..sort();
    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: baseQuery.limit(500),
      branchIds: cleanBranchIds,
      operation: 'Manual assignment large orders',
      sort: (a, b) {
        final aTs = _timestampMillis(a.data()['timestamp']);
        final bTs = _timestampMillis(b.data()['timestamp']);
        return bTs.compareTo(aTs);
      },
    ).map((snapshot) => snapshot.docs);
  }

  int _timestampMillis(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num) return value.toInt();
    return DateTime.tryParse(value?.toString() ?? '')?.millisecondsSinceEpoch ??
        0;
  }

  // ── Build ────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = Provider.of<BranchFilterService>(context);
    final searchService = context.watch<GlobalSearchService>();
    final currentSearchQuery = searchService.query;
    final theme = Theme.of(context);
    final colors = context.appColors;
    final primaryColor = colors.primary;
    final bool isDark = theme.brightness == Brightness.dark;

    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;
    final List<BoxShadow> premiumShadow = colors.panelShadow(blur: 32, y: 12);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (userScope.branchIds.length > 1 && !branchFilter.isLoaded) {
        branchFilter.loadBranchNames(userScope.branchIds);
      }
    });

    final ordersStream = _buildOrdersStream(userScope, branchFilter);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
        stream: ordersStream,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 48,
                    color: colors.danger.withValues(alpha: 0.55),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Unable to load assignments',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Please check your network connection or try again.',
                    style: TextStyle(color: colors.textMuted, fontSize: 13),
                  ),
                ],
              ),
            );
          }

          if (!snapshot.hasData) {
            return Center(
              child: CircularProgressIndicator(color: primaryColor),
            );
          }

          final allDocs = snapshot.data ?? const [];
          final filteredDocs = _applyFilters(
            allDocs,
            branchFilter,
            currentSearchQuery,
          );
          _syncSelectedOrder(
            allDocs: allDocs,
            filteredDocs: filteredDocs,
            requestedOrderId: searchService.manualAssignmentOrderId,
            searchService: searchService,
          );

          final selectedDoc = _selectionDismissed && _selectedOrderId == null
              ? null
              : (_resolveSelectedDoc(filteredDocs) ??
                  (filteredDocs.isNotEmpty ? filteredDocs.first : null));

          final overdueCount = filteredDocs.where((doc) {
            final ts = (doc.data()['timestamp'] as Timestamp?)?.toDate();
            return ts != null &&
                TimeUtils.nowQatar().difference(ts).inMinutes >= 25;
          }).length;

          final avgWait = _calculateAvgWait(filteredDocs);

          return LayoutBuilder(
            builder: (context, bodyConstraints) {
              final innerWidth = bodyConstraints.maxWidth;
              final pagePadding = ResponsiveHelper.contentPaddingValue(innerWidth);
              final double viewportHeight =
                  ResponsiveHelper.viewportSizeOf(context).height;
              final double splitHeight =
                  math.max(440.0, viewportHeight - 250.0);
              final bool stackPanes = innerWidth < 840;
              final double queueWidth =
                  innerWidth < 1050 ? 290.0 : 360.0;

              final queueWidget = _buildOrderQueue(
                filteredDocs,
                branchFilter,
                selectedDoc?.id,
                primaryColor,
                cardBg,
                glassBorder,
                premiumShadow,
              );

              final detailWidget = selectedDoc != null
                  ? _AssignmentDetailPane(
                      orderId: selectedDoc.id,
                      initialOrderDoc: selectedDoc,
                      userScope: userScope,
                      branchFilter: branchFilter,
                      onClose: _clearSelection,
                      cardBg: cardBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                    )
                  : _buildEmptyDetail(
                      primaryColor,
                      cardBg,
                      glassBorder,
                      premiumShadow,
                    );

              return Column(
                children: [
                  // ═══════ MAIN CONTENT ═══════
                  Expanded(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.all(pagePadding),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // ═══════ FILTER BAR ═══════
                          Center(
                            child: _buildFilterBar(
                              context,
                              primaryColor,
                              cardBg,
                              glassBorder,
                              premiumShadow,
                            ),
                          ),
                          SizedBox(height: innerWidth < 960 ? 14 : 20),

                          // ═══════ METRICS ROW ═══════
                          _buildMetricsRow(
                            primary: primaryColor,
                            pending: filteredDocs.length,
                            overdue: overdueCount,
                            avgWait: avgWait,
                            branchLabel: _buildBranchLabel(userScope, branchFilter),
                            isDark: isDark,
                            cardBg: cardBg,
                            premiumShadow: premiumShadow,
                          ),
                          SizedBox(height: innerWidth < 960 ? 14 : 20),

                          // ═══════ TWO-PANEL LAYOUT ═══════
                          if (stackPanes)
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(height: 360, child: queueWidget),
                                const SizedBox(height: 16),
                                SizedBox(height: 500, child: detailWidget),
                              ],
                            )
                          else
                            SizedBox(
                              height: splitHeight,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  SizedBox(width: queueWidth, child: queueWidget),
                                  SizedBox(width: innerWidth < 1050 ? 14 : 20),
                                  Expanded(child: detailWidget),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  // ── Metrics Row ──────────────────────────────────────────────────────────
  Widget _buildMetricsRow({
    required Color primary,
    required int pending,
    required int overdue,
    required String avgWait,
    required String branchLabel,
    required bool isDark,
    required Color cardBg,
    required List<BoxShadow> premiumShadow,
  }) {
    final colors = context.appColors;
    final pendingProgress = (pending / 20).clamp(0.0, 1.0);
    final waitMinutes =
        double.tryParse(avgWait.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0.0;
    final waitProgress = (waitMinutes / 30).clamp(0.0, 1.0);
    final isWaitHigh = waitMinutes > 15;

    return SizedBox(
      width: double.infinity,
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _MetricCard(
                title: 'Pending Orders',
                value: '$pending',
                change: pending == 0 ? 'Clear' : 'Live',
                progress: pendingProgress,
                color: primary,
                icon: Icons.assignment_outlined,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
              const SizedBox(width: 16),
              _MetricCard(
                title: 'Overdue (25m+)',
                value: '$overdue',
                change: overdue > 0 ? 'Attention' : 'Stable',
                progress:
                    pending > 0 ? (overdue / pending).clamp(0.0, 1.0) : 0.0,
                color: overdue > 0 ? colors.danger : primary,
                isIncident: overdue > 0,
                icon: Icons.access_time_filled_rounded,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
              const SizedBox(width: 16),
              _MetricCard(
                title: 'Avg. Wait Time',
                value: avgWait,
                change: isWaitHigh ? 'Slow' : 'Good',
                progress: waitProgress,
                color: isWaitHigh ? colors.warning : primary,
                icon: Icons.hourglass_empty_rounded,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
              const SizedBox(width: 16),
              _MetricCard(
                title: 'Branch Scope',
                value: branchLabel,
                change: 'Active',
                progress: 1.0,
                color: primary,
                icon: Icons.store_mall_directory_outlined,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Filter Bar ───────────────────────────────────────────────────────────
  Widget _buildFilterBar(
    BuildContext context,
    Color primary,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _DateChip(
            label: 'Today',
            selected: _datePreset == _DatePreset.today,
            primary: primary,
            onTap: () => setState(() => _datePreset = _DatePreset.today),
          ),
          _DateChip(
            label: 'Yesterday',
            selected: _datePreset == _DatePreset.yesterday,
            primary: primary,
            onTap: () => setState(() => _datePreset = _DatePreset.yesterday),
          ),
          _DateChip(
            label: '7 Days',
            selected: _datePreset == _DatePreset.last7,
            primary: primary,
            onTap: () => setState(() => _datePreset = _DatePreset.last7),
          ),
          _DateChip(
            label: '30 Days',
            selected: _datePreset == _DatePreset.last30,
            primary: primary,
            onTap: () => setState(() => _datePreset = _DatePreset.last30),
          ),
          _DateChip(
            label: 'All Time',
            selected: _datePreset == _DatePreset.allTime,
            primary: primary,
            onTap: () => setState(() => _datePreset = _DatePreset.allTime),
          ),
          OutlinedButton.icon(
            onPressed: _pickCustomRange,
            icon: const Icon(Icons.calendar_month_rounded, size: 16),
            label: Text(
              _datePreset == _DatePreset.custom
                  ? _dateRangeLabel()
                  : 'Custom Range',
              style: const TextStyle(fontSize: 13),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: primary,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              side: BorderSide(color: primary.withValues(alpha: 0.3)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Order Queue Panel ────────────────────────────────────────────────────
  Widget _buildOrderQueue(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    BranchFilterService branchFilter,
    String? selectedOrderId,
    Color primary,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Assignment Queue',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${docs.length} orders • ${_dateRangeLabel()}',
                        style: TextStyle(color: colors.textMuted, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    '${docs.length}',
                    style: TextStyle(
                      color: primary,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.border),
          Expanded(
            child: docs.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.assignment_turned_in_outlined,
                          size: 48,
                          color: colors.borderStrong,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'No pending assignments',
                          style: TextStyle(
                            color: colors.textMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Adjust filters to see more orders.',
                          style: TextStyle(
                            color: colors.textMuted.withValues(alpha: 0.75),
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: docs.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final doc = docs[index];
                      return _OrderTile(
                        doc: doc,
                        isSelected: doc.id == selectedOrderId,
                        branchFilter: branchFilter,
                        isDark: Theme.of(context).brightness == Brightness.dark,
                        glassBorder: glassBorder,
                        onTap: () {
                          setState(() {
                            _selectedOrderId = doc.id;
                            _selectionDismissed = false;
                          });
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  // ── Empty Detail State ───────────────────────────────────────────────────
  Widget _buildEmptyDetail(
    Color primary,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.touch_app_rounded, size: 64, color: colors.borderStrong),
            const SizedBox(height: 16),
            Text(
              'Select an order to view details',
              style: TextStyle(color: colors.textMuted, fontSize: 16),
            ),
            const SizedBox(height: 8),
            Text(
              'Order info, customer details, and rider selection will appear here.',
              style: TextStyle(
                color: colors.textMuted.withValues(alpha: 0.7),
                fontSize: 13,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _applyFilters(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    BranchFilterService branchFilter,
    String currentSearchQuery,
  ) {
    return docs.where((doc) {
      final data = doc.data();
      final aggregatorCharge = AggregatorService.calculateOrderCharge(data);
      if (aggregatorCharge.isThirdPartyRiderFlow) return false;
      final ts = (data['timestamp'] as Timestamp?)?.toDate();
      if (!_matchesDateRange(ts)) return false;
      if (!_matchesSearch(data, doc.id, branchFilter, currentSearchQuery)) {
        return false;
      }
      return true;
    }).toList()
      ..sort((a, b) {
        final aTime = (a.data()['timestamp'] as Timestamp?)?.toDate() ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = (b.data()['timestamp'] as Timestamp?)?.toDate() ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });
  }

  bool _matchesSearch(
    Map<String, dynamic> data,
    String orderId,
    BranchFilterService branchFilter,
    String currentSearchQuery,
  ) {
    final q = currentSearchQuery.trim().toLowerCase();
    if (q.isEmpty) return true;

    final branchIds =
        (data['branchIds'] as List?)?.map((e) => e.toString()).toList() ?? [];
    final branchNames = branchIds
        .map((id) => branchFilter.getBranchName(id))
        .join(' ')
        .toLowerCase();

    final values = [
      orderId,
      OrderNumberHelper.getDisplayNumber(data, orderId: orderId),
      data['customerName']?.toString() ?? '',
      data['customerPhone']?.toString() ?? '',
      data['assignmentNotes']?.toString() ?? '',
      branchNames,
    ];
    return values.any((v) => v.toLowerCase().contains(q));
  }

  bool _matchesDateRange(DateTime? ts) {
    if (ts == null) return false;
    final range = _activeDateRange;
    return !ts.isBefore(range.start) && !ts.isAfter(range.end);
  }

  DateTimeRange get _activeDateRange {
    switch (_datePreset) {
      case _DatePreset.today:
        return _todayRange();
      case _DatePreset.yesterday:
        final start = TimeUtils.startOfRestaurantDay().subtract(
          const Duration(days: 1),
        );
        return DateTimeRange(
          start: start,
          end: TimeUtils.endOfRestaurantDay(start),
        );
      case _DatePreset.last7:
        final today = TimeUtils.startOfRestaurantDay();
        return DateTimeRange(
          start: today.subtract(const Duration(days: 6)),
          end: TimeUtils.endOfRestaurantDay(today),
        );
      case _DatePreset.last30:
        final today = TimeUtils.startOfRestaurantDay();
        return DateTimeRange(
          start: today.subtract(const Duration(days: 29)),
          end: TimeUtils.endOfRestaurantDay(today),
        );
      case _DatePreset.allTime:
        return DateTimeRange(
          start: DateTime.fromMillisecondsSinceEpoch(0),
          end: DateTime(9999, 12, 31, 23, 59, 59, 999),
        );
      case _DatePreset.custom:
        return _customDateRange;
    }
  }

  DateTimeRange _todayRange() {
    final now = TimeUtils.startOfRestaurantDay();
    return DateTimeRange(start: now, end: TimeUtils.endOfRestaurantDay(now));
  }

  String _dateRangeLabel() {
    switch (_datePreset) {
      case _DatePreset.today:
        return 'Today';
      case _DatePreset.yesterday:
        return 'Yesterday';
      case _DatePreset.last7:
        return 'Last 7 Days';
      case _DatePreset.last30:
        return 'Last 30 Days';
      case _DatePreset.allTime:
        return 'All Time';
      case _DatePreset.custom:
        return '${DateFormat('MMM d').format(_customDateRange.start)} – ${DateFormat('MMM d, yyyy').format(_customDateRange.end)}';
    }
  }

  String _buildBranchLabel(
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) {
    final selectedBranchId = branchFilter.selectedBranchId;
    if (selectedBranchId != null) {
      return branchFilter.getBranchName(selectedBranchId);
    }
    if (userScope.isSuperAdmin) return 'All Branches';
    final scopedBranchIds = userScope.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList();
    if (scopedBranchIds.length == 1) {
      return branchFilter.getBranchName(scopedBranchIds.first);
    }
    return '${scopedBranchIds.length} Branches';
  }

  String _calculateAvgWait(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
  ) {
    if (docs.isEmpty) return '0m';
    final now = TimeUtils.nowQatar();
    double total = 0;
    int count = 0;
    for (final doc in docs) {
      final ts = (doc.data()['timestamp'] as Timestamp?)?.toDate();
      if (ts != null) {
        total += now.difference(ts).inMinutes;
        count++;
      }
    }
    if (count == 0) return '0m';
    final avg = total / count;
    if (avg < 60) return '${avg.round()}m';
    return '${(avg / 60).toStringAsFixed(3)}h';
  }

  Future<void> _pickCustomRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: TimeUtils.nowQatar().add(const Duration(days: 365)),
      initialDateRange: _customDateRange,
      helpText: 'Select Assignment Date Range',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _customDateRange = DateTimeRange(
        start: DateTime(
          picked.start.year,
          picked.start.month,
          picked.start.day,
        ),
        end: DateTime(
          picked.end.year,
          picked.end.month,
          picked.end.day,
          23,
          59,
          59,
          999,
        ),
      );
      _datePreset = _DatePreset.custom;
    });
  }

  void _syncSelectedOrder({
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> filteredDocs,
    required String? requestedOrderId,
    required GlobalSearchService searchService,
  }) {
    final cleanRequested = requestedOrderId?.trim() ?? '';
    if (cleanRequested.isNotEmpty) {
      final available = allDocs.any((doc) => doc.id == cleanRequested);
      if (available) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          setState(() {
            _selectedOrderId = cleanRequested;
            _selectionDismissed = false;
            if (_resolveSelectedDoc(filteredDocs, orderId: cleanRequested) ==
                null) {
              _datePreset = _DatePreset.allTime;
            }
          });
          searchService.clearManualAssignmentOrder(cleanRequested);
        });
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        searchService.clearManualAssignmentOrder(cleanRequested);
      });
    }

    final docs = filteredDocs;
    final currentSelection = _resolveSelectedDoc(docs);
    final shouldKeepDismissed =
        _selectionDismissed && _selectedOrderId == null && docs.isNotEmpty;
    final nextSelected = shouldKeepDismissed
        ? null
        : (currentSelection ?? (docs.isNotEmpty ? docs.first : null));

    if (nextSelected == null) {
      if (_selectedOrderId == null && docs.isNotEmpty) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _selectedOrderId = null;
          if (docs.isEmpty) _selectionDismissed = false;
        });
      });
      return;
    }

    if (_selectedOrderId == nextSelected.id) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectedOrderId == nextSelected.id) return;
      setState(() => _selectedOrderId = nextSelected.id);
    });
  }

  QueryDocumentSnapshot<Map<String, dynamic>>? _resolveSelectedDoc(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs, {
    String? orderId,
  }) {
    final targetOrderId = orderId ?? _selectedOrderId;
    for (final doc in docs) {
      if (doc.id == targetOrderId) return doc;
    }
    return null;
  }

  void _clearSelection() {
    if (!mounted) return;
    setState(() {
      _selectedOrderId = null;
      _selectionDismissed = true;
    });
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Metric Card (same style as Riders screen)
// ─────────────────────────────────────────────────────────────────────────────
class _MetricCard extends StatelessWidget {
  final String title;
  final String value;
  final String change;
  final double progress;
  final Color color;
  final bool isIncident;
  final IconData? icon;
  final Color cardBg;
  final List<BoxShadow> premiumShadow;
  final bool isDark;

  const _MetricCard({
    required this.title,
    required this.value,
    required this.change,
    required this.progress,
    required this.color,
    this.isIncident = false,
    this.icon,
    required this.cardBg,
    required this.premiumShadow,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final statusColor = isIncident ? colors.danger : color;

    return Container(
      width: 220,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color:
              isIncident ? statusColor.withValues(alpha: 0.24) : colors.border,
          width: 1,
        ),
        boxShadow: premiumShadow,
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
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              if (icon != null)
                Icon(
                  icon,
                  color: statusColor.withValues(alpha: isDark ? 0.8 : 0.65),
                  size: 20,
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w900,
                    color: colors.textPrimary,
                    letterSpacing: 0,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  change.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                    letterSpacing: 0,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              minHeight: 6,
              value: progress.clamp(0.0, 1.0),
              backgroundColor: colors.surfaceSubtle,
              valueColor: AlwaysStoppedAnimation<Color>(statusColor),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Date Preset Chip
// ─────────────────────────────────────────────────────────────────────────────
class _DateChip extends StatelessWidget {
  final String label;
  final bool selected;
  final Color primary;
  final VoidCallback onTap;

  const _DateChip({
    required this.label,
    required this.selected,
    required this.primary,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = context.appColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? primary
              : primary.withValues(alpha: isDark ? 0.05 : 0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? primary : colors.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected
                ? Colors.white
                : (isDark ? colors.textSecondary : primary),
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Order List Tile (compact)
// ─────────────────────────────────────────────────────────────────────────────
class _OrderTile extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final bool isSelected;
  final BranchFilterService branchFilter;
  final VoidCallback onTap;
  final bool isDark;
  final Color glassBorder;

  const _OrderTile({
    required this.doc,
    required this.isSelected,
    required this.branchFilter,
    required this.onTap,
    required this.isDark,
    required this.glassBorder,
  });

  @override
  Widget build(BuildContext context) {
    final data = doc.data();
    final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
    final totalAmount = (data['totalAmount'] as num? ?? 0).toDouble();
    final customerName =
        (data['customerName'] ?? 'Unknown Customer').toString();
    final orderNumber = OrderNumberHelper.getDisplayNumber(
      data,
      orderId: doc.id,
    );
    final branchLabel = _branchLabel(data);
    final manualNote = (data['assignmentNotes'] ?? '').toString().trim();
    final orderTimestamp = timestamp;
    final waitDuration = orderTimestamp != null
        ? TimeUtils.nowQatar().difference(orderTimestamp)
        : null;
    final waitColor = _waitColor(waitDuration, context);
    final colors = context.appColors;
    final primary = colors.primary;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: isSelected
                ? primary.withValues(alpha: isDark ? 0.15 : 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isSelected ? primary : glassBorder,
              width: isSelected ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Order #$orderNumber',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: isSelected ? primary : colors.textPrimary,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: waitColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      waitDuration == null ? '--' : _formatWait(waitDuration),
                      style: TextStyle(
                        color: waitColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                customerName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textSecondary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _Pill(
                    icon: Icons.schedule_rounded,
                    label: timestamp == null
                        ? 'No time'
                        : DateFormat('hh:mm a').format(timestamp),
                  ),
                  _Pill(icon: Icons.storefront_rounded, label: branchLabel),
                  _Pill(
                    icon: Icons.payments_outlined,
                    label: CurrencyFormatter.format(totalAmount),
                  ),
                ],
              ),
              if (manualNote.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colors.warning.withValues(
                      alpha: isDark ? 0.12 : 0.07,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.warning.withValues(
                        alpha: isDark ? 0.25 : 0.16,
                      ),
                    ),
                  ),
                  child: Text(
                    manualNote,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.warning,
                      fontWeight: FontWeight.w500,
                      fontSize: 11,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _branchLabel(Map<String, dynamic> data) {
    final branchIds = (data['branchIds'] as List?)
            ?.map((e) => e.toString().trim())
            .where((id) => id.isNotEmpty)
            .toList() ??
        [];
    if (branchIds.isEmpty) return 'No Branch';
    final first = branchFilter.getBranchName(branchIds.first);
    if (branchIds.length == 1) return first;
    return '$first +${branchIds.length - 1}';
  }

  static Color _waitColor(Duration? d, BuildContext context) {
    final colors = context.appColors;
    if (d == null) return colors.textMuted.withValues(alpha: 0.65);
    if (d.inMinutes >= 25) return colors.danger;
    if (d.inMinutes >= 12) return colors.warning;
    return colors.success;
  }

  static String _formatWait(Duration d) {
    if (d.inMinutes < 1) return '< 1m';
    if (d.inHours < 1) return '${d.inMinutes}m';
    return '${d.inHours}h ${d.inMinutes % 60}m';
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Info Pill
// ─────────────────────────────────────────────────────────────────────────────
class _Pill extends StatelessWidget {
  final IconData icon;
  final String label;

  const _Pill({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: colors.textMuted),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Detail Pane
// ─────────────────────────────────────────────────────────────────────────────
class _AssignmentDetailPane extends StatefulWidget {
  final String orderId;
  final QueryDocumentSnapshot<Map<String, dynamic>> initialOrderDoc;
  final UserScopeService userScope;
  final BranchFilterService branchFilter;
  final VoidCallback onClose;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;

  const _AssignmentDetailPane({
    required this.orderId,
    required this.initialOrderDoc,
    required this.userScope,
    required this.branchFilter,
    required this.onClose,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
  });

  @override
  State<_AssignmentDetailPane> createState() => _AssignmentDetailPaneState();
}

class _AssignmentDetailPaneState extends State<_AssignmentDetailPane> {
  bool _isCancelling = false;
  bool _isDispatchingSendit = false;
  String? _assigningRiderId;

  /// Set to true after the user taps "Stop Assignment" or "Stop & Assign Manually"
  /// so the subsequent [_handleAssign] call uses forceAssign=true, bypassing
  /// any Cloud Function guard that checks for an in-flight auto-assignment.
  bool _autoAssignWasCancelled = false;

  /// Used to scroll to the rider-selection panel when the user taps
  /// "Stop Assignment" (already on the manual-assign screen).
  final GlobalKey _riderPanelKey = GlobalKey();
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToRiderPanel() {
    final ctx = _riderPanelKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
        alignment: 0.1,
      );
    }
  }

  Future<void> _handleSenditDispatch() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Dispatch via Sendit?'),
        content: const Text(
          'This will route this order to the Sendit driver fleet for auto-assignment.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.indigo),
            child: const Text('Dispatch'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isDispatchingSendit = true);

    try {
      await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(widget.orderId)
          .update({
        'deliveryProvider': 'sendit',
        'assignmentNotes': 'Manually dispatched via Sendit',
        'senditDispatchedAt': FieldValue.serverTimestamp(),
        'lastUpdated': FieldValue.serverTimestamp(),
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Order dispatched via Sendit successfully'),
          backgroundColor: Colors.indigo,
        ),
      );
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Failed to dispatch order. Please try again.'));
    } finally {
      if (mounted) setState(() => _isDispatchingSendit = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final primary = colors.primary;

    return Container(
      decoration: BoxDecoration(
        color: widget.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: widget.glassBorder, width: 1),
        boxShadow: widget.premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance
            .collection('Orders')
            .doc(widget.orderId)
            .snapshots(),
        builder: (context, snapshot) {
          final doc = snapshot.data;
          final fallbackData = widget.initialOrderDoc.data();
          final data = doc?.data() ?? fallbackData;
          final aggregatorCharge = AggregatorService.calculateOrderCharge(data);

          if (snapshot.hasError) {
            return _StateCard(
              icon: Icons.error_outline_rounded,
              title: 'Unable to open order details',
              subtitle: 'Please check your database connection or try again.',
              color: colors.danger,
              actionLabel: 'Close',
              onAction: widget.onClose,
            );
          }

          if (!snapshot.hasData && data.isEmpty) {
            return Center(child: CircularProgressIndicator(color: primary));
          }

          if (doc != null && !doc.exists) {
            return _StateCard(
              icon: Icons.inventory_2_outlined,
              title: 'Order no longer available',
              subtitle:
                  'This assignment was removed or completed from another screen.',
              color: colors.textMuted,
              actionLabel: 'Close',
              onAction: widget.onClose,
            );
          }

          final status = (data['status'] ?? '').toString();
          if (aggregatorCharge.isThirdPartyRiderFlow) {
            return _StateCard(
              icon: Icons.handshake_outlined,
              title: 'Handled by aggregator rider',
              subtitle:
                  '${aggregatorCharge.displayName} is responsible for rider assignment and delivery.',
              color: colors.warning,
              actionLabel: 'Back to Queue',
              onAction: widget.onClose,
            );
          }

          if (status.isNotEmpty && status != 'needs_rider_assignment') {
            return _StateCard(
              icon: Icons.check_circle_outline_rounded,
              title: 'Assignment no longer required',
              subtitle:
                  'This order is now in "$status" status and has left the manual assignment queue.',
              color: colors.success,
              actionLabel: 'Back to Queue',
              onAction: widget.onClose,
            );
          }

          final orderNumber = OrderNumberHelper.getDisplayNumber(
            data,
            orderId: widget.orderId,
          );
          final timestamp = (data['timestamp'] as Timestamp?)?.toDate();
          final items = List<Map<String, dynamic>>.from(data['items'] ?? []);
          final targetBranchId = _resolveTargetBranchId(data);
          final branchLabel = _resolveBranchLabel(data);
          final waitDuration = timestamp != null
              ? TimeUtils.nowQatar().difference(timestamp)
              : null;

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.arrow_back_rounded),
                      tooltip: 'Back to queue',
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Order #$orderNumber',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: colors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              _Pill(
                                icon: Icons.schedule_rounded,
                                label: timestamp == null
                                    ? 'No timestamp'
                                    : DateFormat(
                                        'MMM d, hh:mm a',
                                      ).format(timestamp),
                              ),
                              _Pill(
                                icon: Icons.timer_rounded,
                                label: waitDuration == null
                                    ? '--'
                                    : _formatWaitDuration(waitDuration),
                              ),
                              _Pill(
                                icon: Icons.storefront_rounded,
                                label: branchLabel,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (context.watch<AppFeatureService>().isSubFeatureEnabled(
                          'delivery',
                          'sendit_integration',
                        )) ...[
                      ElevatedButton.icon(
                        onPressed:
                            _isDispatchingSendit ? null : _handleSenditDispatch,
                        icon: _isDispatchingSendit
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.alt_route_rounded, size: 18),
                        label: Text(
                          _isDispatchingSendit
                              ? 'Dispatching...'
                              : 'Dispatch via Sendit',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.indigo,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    OutlinedButton.icon(
                      onPressed: _isCancelling ? null : _handleCancelOrder,
                      icon: _isCancelling
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.cancel_outlined, size: 18),
                      label: Text(
                        _isCancelling ? 'Cancelling...' : 'Cancel Order',
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.danger,
                        side: BorderSide(
                          color: colors.danger.withValues(alpha: 0.3),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: colors.border),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final stacked = constraints.maxWidth < 960;

                    if (stacked) {
                      return Column(
                        children: [
                          Expanded(
                            flex: 4,
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                children: [
                                if (data['autoAssignFailed'] == true ||
                                      data['autoAssignStarted'] == true) ...[
                                    AutoAssignmentTracker(
                                      orderId: widget.orderId,
                                      compact: false,
                                      // "Stop & Assign Manually" is hidden because
                                      // the rider panel is already on this screen.
                                      onManualAssign: null,
                                      onStopOnly: () {
                                        setState(() => _autoAssignWasCancelled = true);
                                        _scrollToRiderPanel();
                                      },
                                    ),
                                    const SizedBox(height: 16),
                                  ],
                                  _OrderOverview(
                                    data: data,
                                    branchLabel: branchLabel,
                                    timestamp: timestamp,
                                    items: items,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Divider(height: 1, color: colors.border),
                          Expanded(
                            flex: 3,
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: _RiderSelectionPanel(
                                key: _riderPanelKey,
                                branchId: targetBranchId,
                                branchLabel: branchLabel,
                                assigningRiderId: _assigningRiderId,
                                onAssign: _handleAssign,
                              ),
                            ),
                          ),
                        ],
                      );
                    }

                    return Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              children: [
                                if (data['autoAssignFailed'] == true ||
                                    data['autoAssignStarted'] == true) ...[
                                  AutoAssignmentTracker(
                                    orderId: widget.orderId,
                                    compact: false,
                                    // "Stop & Assign Manually" is hidden because
                                    // the rider panel is already on this screen.
                                    onManualAssign: null,
                                    onStopOnly: () {
                                      setState(() => _autoAssignWasCancelled = true);
                                      _scrollToRiderPanel();
                                    },
                                  ),
                                  const SizedBox(height: 16),
                                ],
                                _OrderOverview(
                                  data: data,
                                  branchLabel: branchLabel,
                                  timestamp: timestamp,
                                  items: items,
                                ),
                              ],
                            ),
                          ),
                        ),
                        VerticalDivider(width: 1, color: colors.border),
                        SizedBox(
                          width: math.min(380, constraints.maxWidth * 0.36),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: _RiderSelectionPanel(
                              key: _riderPanelKey,
                              branchId: targetBranchId,
                              branchLabel: branchLabel,
                              assigningRiderId: _assigningRiderId,
                              onAssign: _handleAssign,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  String _resolveTargetBranchId(Map<String, dynamic> data) {
    final branchIds = (data['branchIds'] as List?)
            ?.map((e) => e.toString().trim())
            .where((id) => id.isNotEmpty)
            .toList() ??
        [];
    if (branchIds.isNotEmpty) return branchIds.first;
    final scopedBranchIds = widget.userScope.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList();
    if (scopedBranchIds.isNotEmpty) {
      return scopedBranchIds.first;
    }
    return '';
  }

  String _resolveBranchLabel(Map<String, dynamic> data) {
    final branchIds = (data['branchIds'] as List?)
            ?.map((e) => e.toString().trim())
            .where((id) => id.isNotEmpty)
            .toList() ??
        [];
    if (branchIds.isEmpty) return 'Unassigned Branch';
    final firstName = widget.branchFilter.getBranchName(branchIds.first);
    if (branchIds.length == 1) return firstName;
    return '$firstName +${branchIds.length - 1}';
  }

  Future<void> _handleCancelOrder() async {
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => const CancellationReasonDialog(
        title: 'Cancel Order?',
        confirmText: 'Confirm Cancel',
        reasons: CancellationReasons.orderReasons,
      ),
    );

    if (reason == null || reason.trim().isEmpty) return;

    setState(() => _isCancelling = true);

    try {
      await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(widget.orderId)
          .update({
        'status': AppConstants.statusCancelled,
        'orderStatus': 'cancelled',
        'cancellationReason': reason.trim(),
        'cancelledAt': FieldValue.serverTimestamp(),
        'lastUpdated': FieldValue.serverTimestamp(),
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Order cancelled successfully'),
          backgroundColor: context.appColors.success,
        ),
      );
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Failed to cancel order. Please try again.'));
    } finally {
      if (mounted) setState(() => _isCancelling = false);
    }
  }

  Future<void> _handleAssign(String riderId) async {
    setState(() => _assigningRiderId = riderId);

    // Resolve the branch that owns this order so the Cloud Function
    // can apply branch-specific config and validate correctly.
    final snap = await FirebaseFirestore.instance
        .collection('Orders')
        .doc(widget.orderId)
        .get();
    final orderData = snap.data() ?? {};
    final branchIds = (orderData['branchIds'] as List?)
            ?.map((e) => e.toString().trim())
            .where((id) => id.isNotEmpty)
            .toList() ??
        [];
    final resolvedBranchId = branchIds.isNotEmpty
        ? branchIds.first
        : (orderData['branchId']?.toString().trim() ?? '');

    final result = await RiderAssignmentService.manualAssignRider(
      orderId: widget.orderId,
      riderId: riderId,
      // forceAssign=true when the admin explicitly stopped auto-assignment
      // first — this lets the Cloud Function bypass its in-flight guard.
      forceAssign: _autoAssignWasCancelled,
      branchId: resolvedBranchId.isNotEmpty ? resolvedBranchId : null,
      assignedBy: widget.userScope.staffDocumentId.isNotEmpty
          ? widget.userScope.staffDocumentId
          : widget.userScope.userIdentifier,
      assignedByName: widget.userScope.userEmail.isNotEmpty
          ? widget.userScope.userEmail
          : widget.userScope.userIdentifier,
    );

    if (!mounted) return;

    if (!result.isSuccess) {
      showAppErrorDialog(context, Exception(result.message));
      setState(() => _assigningRiderId = null);
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: result.backgroundColor,
      ),
    );

    if (result.isSuccess) {
      widget.onClose();
      return;
    }

    setState(() => _assigningRiderId = null);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Order Overview (detail sections)
// ─────────────────────────────────────────────────────────────────────────────
class _OrderOverview extends StatelessWidget {
  final Map<String, dynamic> data;
  final String branchLabel;
  final DateTime? timestamp;
  final List<Map<String, dynamic>> items;

  const _OrderOverview({
    required this.data,
    required this.branchLabel,
    required this.timestamp,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final customerName =
        (data['customerName'] ?? 'Unknown Customer').toString();
    final customerPhone = (data['customerPhone'] ?? 'No phone').toString();
    final paymentMethod = (data['paymentMethod'] ?? 'Not specified').toString();
    final manualNote =
        (data['assignmentNotes'] ?? data['autoAssignError'] ?? '')
            .toString()
            .trim();
    final orderNotes = (data['orderNotes'] ?? '').toString().trim();
    final totalAmount = (data['totalAmount'] as num? ?? 0).toDouble();
    final subtotal = (data['subtotal'] as num? ?? 0).toDouble();
    final deliveryCharge = (data['riderPaymentAmount'] as num? ??
            data['deliveryFee'] as num? ??
            data['deliveryCharge'] as num? ??
            0)
        .toDouble();
    final DateTime? orderTimestamp = timestamp;
    final waitDuration = orderTimestamp != null
        ? TimeUtils.nowQatar().difference(orderTimestamp)
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Section(
          title: 'Assignment Summary',
          icon: Icons.assignment_late_outlined,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final tileWidth = constraints.maxWidth < 520
                  ? constraints.maxWidth
                  : math.min((constraints.maxWidth - 12) / 2, 200.0);
              final placedAt =
                  timestamp ?? DateTime.fromMillisecondsSinceEpoch(0);

              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  SizedBox(
                    width: tileWidth,
                    child: _SummaryTile(
                      label: 'Placed At',
                      value: timestamp == null
                          ? 'Unavailable'
                          : DateFormat('MMM d, yyyy hh:mm a').format(placedAt),
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _SummaryTile(
                      label: 'Wait Time',
                      value: waitDuration == null
                          ? '--'
                          : _formatWaitDuration(waitDuration),
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _SummaryTile(label: 'Branch', value: branchLabel),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _SummaryTile(label: 'Payment', value: paymentMethod),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _SummaryTile(
                      label: 'Order Type',
                      value: (data['Order_type'] ?? 'delivery').toString(),
                    ),
                  ),
                  SizedBox(
                    width: tileWidth,
                    child: _SummaryTile(
                      label: 'Items',
                      value: '${items.length}',
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        _Section(
          title: 'Customer Details',
          icon: Icons.person_outline_rounded,
          child: Column(
            children: [
              _DetailRow(
                icon: Icons.badge_outlined,
                label: 'Customer',
                value: customerName,
              ),
              const SizedBox(height: 12),
              _DetailRow(
                icon: Icons.phone_outlined,
                label: 'Phone',
                value: customerPhone,
              ),
              const SizedBox(height: 12),
              _DetailRow(
                icon: Icons.location_on_outlined,
                label: 'Address',
                value: _formatAddress(data['deliveryAddress']),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Section(
          title: 'Items & Notes',
          icon: Icons.receipt_long_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (items.isEmpty)
                Text(
                  'No line items available.',
                  style: TextStyle(color: colors.textMuted),
                )
              else
                ...items.take(8).map((item) => _buildItemRow(context, item)),
              if (items.length > 8) ...[
                const SizedBox(height: 10),
                Text(
                  '+${items.length - 8} more items',
                  style: TextStyle(
                    color: colors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (orderNotes.isNotEmpty) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.info.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    orderNotes,
                    style: TextStyle(color: colors.textPrimary, height: 1.45),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Section(
          title: 'Billing',
          icon: Icons.payments_outlined,
          child: Column(
            children: [
              _AmountRow(label: 'Subtotal', amount: subtotal),
              if (deliveryCharge > 0) ...[
                const SizedBox(height: 10),
                _AmountRow(label: 'Delivery Fee', amount: deliveryCharge),
              ],
              const SizedBox(height: 10),
              Divider(height: 1, color: colors.border),
              const SizedBox(height: 10),
              _AmountRow(label: 'Total', amount: totalAmount, emphasize: true),
            ],
          ),
        ),
        if (manualNote.isNotEmpty) ...[
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.warning.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.warning.withValues(alpha: 0.18)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Manual Assignment Reason',
                  style: TextStyle(
                    color: colors.warning,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  manualNote,
                  style: TextStyle(color: colors.warning, height: 1.45),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildItemRow(BuildContext context, Map<String, dynamic> item) {
    final name = (item['name'] ?? item['title'] ?? 'Unknown Item').toString();
    final qty = item['quantity'] ?? item['qty'] ?? 1;
    final note = (item['note'] ?? '').toString();
    final colors = context.appColors;
    final primary = colors.primary;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Center(
              child: Text(
                '$qty',
                style: TextStyle(color: primary, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
                if (note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      note,
                      style: TextStyle(color: colors.textMuted, fontSize: 13),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _formatAddress(dynamic addressData) {
    if (addressData == null) return 'No address provided';
    if (addressData is String) {
      final v = addressData.trim();
      return v.isEmpty ? 'No address provided' : v;
    }
    if (addressData is Map) {
      final parts = [
        addressData['buildingName']?.toString() ?? '',
        addressData['street']?.toString() ?? '',
        addressData['area']?.toString() ?? '',
        addressData['zone']?.toString() ?? '',
        addressData['landmark']?.toString() ?? '',
      ].where((p) => p.trim().isNotEmpty).toList();
      return parts.isEmpty ? 'No address provided' : parts.join(', ');
    }
    return addressData.toString();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Rider Selection Panel
// ─────────────────────────────────────────────────────────────────────────────
class _RiderSelectionPanel extends StatefulWidget {
  final String branchId;
  final String branchLabel;
  final String? assigningRiderId;
  final ValueChanged<String> onAssign;

  const _RiderSelectionPanel({
    super.key,
    required this.branchId,
    required this.branchLabel,
    required this.assigningRiderId,
    required this.onAssign,
  });

  @override
  State<_RiderSelectionPanel> createState() => _RiderSelectionPanelState();
}

class _RiderSelectionPanelState extends State<_RiderSelectionPanel> {
  String _searchQuery = '';

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final primary = colors.primary;

    if (widget.branchId.isEmpty) {
      return _StateCard(
        icon: Icons.storefront_outlined,
        title: 'Branch missing on order',
        subtitle:
            'This order has no branch assigned, so rider availability cannot be scoped correctly.',
        color: colors.warning,
      );
    }

    Query<Map<String, dynamic>> query = FirebaseFirestore.instance
        .collection('staff')
        .where('staffType', isEqualTo: 'driver');
    query = query.where('branchIds', arrayContains: widget.branchId);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Available Riders',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: colors.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Riders from ${widget.branchLabel}',
          style: TextStyle(color: colors.textMuted, fontSize: 13),
        ),
        const SizedBox(height: 14),
        TextField(
          onChanged: (v) =>
              setState(() => _searchQuery = v.trim().toLowerCase()),
          decoration: InputDecoration(
            hintText: 'Search rider...',
            prefixIcon: Icon(Icons.search, size: 18, color: colors.textMuted),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide.none,
            ),
            filled: true,
            fillColor: colors.surfaceSubtle,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 12,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Expanded(
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: query.snapshots(),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return _StateCard(
                  icon: Icons.error_outline_rounded,
                  title: 'Rider feed unavailable',
                  subtitle:
                      'Please check your database permissions or try again.',
                  color: colors.danger,
                );
              }

              if (!snapshot.hasData) {
                return Center(child: CircularProgressIndicator(color: primary));
              }

              final docs = snapshot.data!.docs.where((doc) {
                final data = doc.data();
                if (_searchQuery.isEmpty) return true;
                final name = (data['name'] ?? '').toString().toLowerCase();
                final phone = (data['phone'] ?? '').toString().toLowerCase();
                return name.contains(_searchQuery) ||
                    phone.contains(_searchQuery);
              }).toList()
                ..sort((a, b) {
                  final aName = (a.data()['name'] ?? '').toString();
                  final bName = (b.data()['name'] ?? '').toString();
                  return aName.toLowerCase().compareTo(bName.toLowerCase());
                });

              if (docs.isEmpty) {
                return _StateCard(
                  icon: Icons.delivery_dining_rounded,
                  title: 'No riders found',
                  subtitle:
                      'No riders assigned to this branch match your search.',
                  color: primary,
                );
              }

              return ListView.separated(
                itemCount: docs.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final doc = docs[index];
                  final data = doc.data();
                  final vehicleMap =
                      (data['vehicle'] as Map?)?.cast<String, dynamic>() ??
                          <String, dynamic>{};
                  final isAssigning = widget.assigningRiderId == doc.id;
                  final name = (data['name'] ?? 'Unknown Rider').toString();
                  final phone = (data['phone'] ?? 'No phone').toString();
                  final rating =
                      (data['rating'] ?? data['riderRating'] ?? '0').toString();
                  final totalDeliveries =
                      (data['totalDeliveries'] as num?)?.toInt() ?? 0;
                  final vehicleType =
                      (vehicleMap['type'] ?? 'Vehicle').toString();
                  final vehicleNumber =
                      (vehicleMap['number'] ?? '').toString().trim();

                  final isOnline = data['status'] == 'online';
                  final isAvailable = data['isAvailable'] ?? false;
                  final riderStateColor = (isOnline && isAvailable)
                      ? colors.success
                      : isOnline
                          ? colors.warning
                          : colors.textMuted;

                  return Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: colors.surfaceRaised,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Stack(
                              children: [
                                CircleAvatar(
                                  radius: 20,
                                  backgroundColor: primary.withValues(
                                    alpha: 0.1,
                                  ),
                                  child: Icon(
                                    Icons.person_outline_rounded,
                                    color: primary,
                                    size: 20,
                                  ),
                                ),
                                Positioned(
                                  right: 0,
                                  bottom: 0,
                                  child: Container(
                                    width: 12,
                                    height: 12,
                                    decoration: BoxDecoration(
                                      color: riderStateColor,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: colors.surfaceRaised,
                                        width: 2,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    phone,
                                    style: TextStyle(
                                      color: colors.textMuted,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: riderStateColor.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                isOnline ? 'ONLINE' : 'OFFLINE',
                                style: TextStyle(
                                  color: riderStateColor,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _Pill(
                              icon: Icons.two_wheeler_rounded,
                              label: vehicleNumber.isEmpty
                                  ? vehicleType
                                  : '$vehicleType • $vehicleNumber',
                            ),
                            _Pill(icon: Icons.star_rounded, label: rating),
                            _Pill(
                              icon: Icons.local_shipping_outlined,
                              label: '$totalDeliveries deliveries',
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: widget.assigningRiderId == null
                                ? () => widget.onAssign(doc.id)
                                : null,
                            icon: isAssigning
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(
                                    Icons.check_circle_outline_rounded,
                                  ),
                            label: Text(
                              isAssigning ? 'Assigning...' : 'Assign Rider',
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: primary,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: primary.withValues(
                                alpha: 0.5,
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Shared Building Blocks
// ─────────────────────────────────────────────────────────────────────────────

class _Section extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget child;

  const _Section({
    required this.title,
    required this.icon,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final primary = colors.primary;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: colors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _SummaryTile extends StatelessWidget {
  final String label;
  final String value;

  const _SummaryTile({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final primary = colors.primary;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: primary.withValues(
          alpha: Theme.of(context).brightness == Brightness.dark ? 0.08 : 0.04,
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label.toUpperCase(),
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: colors.textMuted),
        const SizedBox(width: 12),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 72, maxWidth: 110),
          child: Text(
            label,
            style: TextStyle(
              color: colors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value.isEmpty ? '-' : value,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              height: 1.45,
              color: colors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

class _AmountRow extends StatelessWidget {
  final String label;
  final double amount;
  final bool emphasize;

  const _AmountRow({
    required this.label,
    required this.amount,
    this.emphasize = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final primary = colors.primary;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            color: emphasize ? colors.textPrimary : colors.textSecondary,
            fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
        Text(
          CurrencyFormatter.format(amount),
          style: TextStyle(
            color: emphasize ? primary : colors.textPrimary,
            fontWeight: emphasize ? FontWeight.w800 : FontWeight.w700,
            fontSize: emphasize ? 16 : 14,
          ),
        ),
      ],
    );
  }
}

class _StateCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _StateCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 400),
        padding: const EdgeInsets.all(32),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.15)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: color),
            const SizedBox(height: 16),
            Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textMuted),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: onAction,
                icon: const Icon(Icons.arrow_back_rounded),
                label: Text(actionLabel!),
                style: FilledButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Utility
// ─────────────────────────────────────────────────────────────────────────────
String _formatWaitDuration(Duration d) {
  if (d.inMinutes < 1) return '< 1m';
  if (d.inHours < 1) return '${d.inMinutes}m waiting';
  return '${d.inHours}h ${d.inMinutes % 60}m waiting';
}
