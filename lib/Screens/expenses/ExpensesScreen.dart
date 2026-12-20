import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../services/expenses/expense_service.dart';
import '../../Models/expense_model.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart'; // UserScopeService
import '../../Widgets/expenses/ExpenseFormSheet.dart';
import '../../Widgets/expenses/ExpensePaymentDialog.dart';
import '../../Widgets/expenses/ExpenseDetailSheet.dart';
import '../../utils/responsive_helper.dart';
import '../../utils/currency_formatter.dart';
import '../../constants.dart';
import '../../services/core/screen_action_service.dart';
import '../../services/core/global_search_service.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/large_kpi_card.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';

enum ExpenseSortOption {
  dateAddedDesc,
  amountDesc,
  amountAsc,
  dueDateAsc,
  categoryAsc,
  statusAsc,
}

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  DateTimeRange _dateRange = DateTimeRange(
    start: DateTime(DateTime.now().year, DateTime.now().month, 1),
    end: DateTime(
        DateTime.now().year, DateTime.now().month + 1, 0, 23, 59, 59, 999),
  );

  ExpenseCategory? _selectedCategory;
  ExpenseFrequency? _selectedFrequency;
  ExpenseStatus? _selectedStatus;
  String _searchQuery = '';
  ExpenseSortOption _sortOption = ExpenseSortOption.dateAddedDesc;

  final _searchController = TextEditingController();
  Timer? _searchDebounceTimer;

  Future<List<ExpenseModel>>? _expensesFuture;
  String _currentScopeKey = '';
  String? _lastBudgetBranchId;

  @override
  void initState() {
    super.initState();
    // Budget fetch is deferred to build() where we know the selected branch
  }

  Future<void> _selectDateRange() async {
    final colors = context.appColors;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      initialDateRange: _dateRange,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).colorScheme.copyWith(
                  primary: colors.primary,
                  onPrimary: colors.onPrimary,
                  surface: colors.surface,
                  onSurface: colors.textPrimary,
                ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null) {
      final normalized = DateTimeRange(
        start: DateTime(picked.start.year, picked.start.month, picked.start.day),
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
      if (normalized != _dateRange) {
        setState(() {
          _dateRange = normalized;
        });
      }
    }
  }

  Future<void> _showAddExpenseForm() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const ExpenseFormSheet(),
    );
    if (mounted) {
      setState(() {
        _expensesFuture = null;
      });
    }
  }

  Future<void> _showEditExpenseForm(ExpenseModel expense) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ExpenseFormSheet(expenseToEdit: expense),
    );
    if (mounted) {
      setState(() {
        _expensesFuture = null;
      });
    }
  }

  Future<void> _showPaymentDialog(ExpenseModel expense) async {
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ExpensePaymentDialog(expense: expense),
    );
    if (mounted) {
      setState(() {
        _expensesFuture = null;
      });
    }
  }

  Future<void> _showDetailSheet(ExpenseModel expense) async {
    String? nextAction;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ExpenseDetailSheet(
        expense: expense,
        onEdit: () {
          nextAction = 'edit';
          Navigator.pop(ctx);
        },
        onRecordPayment: () {
          nextAction = 'pay';
          Navigator.pop(ctx);
        },
      ),
    );
    if (!mounted) return;
    if (nextAction == 'edit') {
      await _showEditExpenseForm(expense);
    } else if (nextAction == 'pay') {
      await _showPaymentDialog(expense);
    } else {
      setState(() {
        _expensesFuture = null;
      });
    }
  }

  bool get _canEditExpenseByRole {
    final scope = context.read<UserScopeService>();
    final role =
        scope.role.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');
    return scope.isSuperAdmin ||
        scope.isDevAdmin ||
        role == 'admin' ||
        role == 'branch_admin' ||
        role == 'branch_manager' ||
        role == 'branchadmin' ||
        role == 'branchmanager' ||
        role == 'manager';
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final expenseService = context.watch<ExpenseService>();
    final effectiveUserBranches = userScope.branchIds.isNotEmpty
        ? userScope.branchIds
        : (userScope.isSuperAdmin
            ? branchFilter.branchNames.keys.toList()
            : const <String>[]);
    final branchIds = branchFilter.getFilterBranchIds(effectiveUserBranches);
    final normalizedBranchIds = ExpenseService.normalizeBranchIds(branchIds);
    final scopeKey =
        '${userScope.userIdentifier}|${userScope.isSuperAdmin}|${normalizedBranchIds.join(",")}';
    final isDesktop = ResponsiveHelper.isLargeWorkspace(context);
    final theme = Theme.of(context);
    final colors = context.appColors;
    final isDark = theme.brightness == Brightness.dark;
    final actionService = context.watch<ScreenActionService>();
    final searchService = context.watch<GlobalSearchService>();
    final currentSearchQuery = searchService.query;

    // ── Re-fetch budgets when selected branch changes ──
    final selectedBudgetBranchId = branchFilter.selectedBranchId ??
        (normalizedBranchIds.length == 1 ? normalizedBranchIds.first : '');
    if (_lastBudgetBranchId != selectedBudgetBranchId) {
      _lastBudgetBranchId = selectedBudgetBranchId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<ExpenseService>().fetchBudgets(selectedBudgetBranchId);
      });
    }

    // ✅ Premium UI Setup
    final Color scaffoldBg = colors.pageBackground;
    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;
    final List<BoxShadow> premiumShadow = colors.panelShadow(blur: 32, y: 12);

    if (actionService.pendingAction == ScreenAction.newExpense) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        actionService.clearAction();
        _showAddExpenseForm();
      });
    } else if (actionService.pendingAction == ScreenAction.setBudgets) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        actionService.clearAction();
        _showBudgetConfigDialog();
      });
    }

    if (normalizedBranchIds.isEmpty) {
      return const QoreMobileAsyncState(
        title: 'No branch scope available',
        message: 'Assign a branch or select one branch to manage expenses.',
        icon: Icons.account_tree_outlined,
      );
    }

    // Initialize or update future if branch scope changed (order-independent)
    if (_expensesFuture == null || _currentScopeKey != scopeKey) {
      _currentScopeKey = scopeKey;
      _expensesFuture = expenseService.fetchExpenses(normalizedBranchIds);
    }

    return Scaffold(
      backgroundColor: scaffoldBg, // ── Clean transparent background
      body: FutureBuilder<List<ExpenseModel>>(
          future: _expensesFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData) {
              if (!isDesktop) {
                return const QoreMobileAsyncState(
                  title: 'Loading expenses',
                  message: 'Fetching branch expense records.',
                  icon: Icons.account_balance_wallet_outlined,
                  isLoading: true,
                );
              }
              return _buildSkeletonLoader(theme, isDark, isDesktop);
            }
            if (snapshot.hasError) {
              if (!isDesktop) {
                return QoreMobileAsyncState(
                  title: 'Expenses unavailable',
                  message: 'Could not refresh expenses right now.',
                  icon: Icons.warning_amber_rounded,
                  onRetry: () => setState(() {
                    _expensesFuture = null;
                  }),
                );
              }
              return _buildErrorState(theme, snapshot.error);
            }

            List<ExpenseModel> allExpenses = snapshot.data ?? [];

            final isRefreshingWithData =
                snapshot.connectionState == ConnectionState.waiting &&
                    snapshot.hasData;
            final now = DateTime.now();
            final todayStart = DateTime(now.year, now.month, now.day);
            final dueThreshold = DateTime(
                now.year, now.month, now.day + 3, 23, 59, 59, 999);
            final rangeStart = _dateRange.start;
            final rangeEnd = _dateRange.end;

            final currentMonthStart = DateTime(now.year, now.month, 1);
            final currentMonthEnd =
                DateTime(now.year, now.month + 1, 0, 23, 59, 59, 999);
            final bool isCurrentMonth =
                rangeStart.year == currentMonthStart.year &&
                    rangeStart.month == currentMonthStart.month &&
                    rangeStart.day == currentMonthStart.day &&
                    rangeEnd.year == currentMonthEnd.year &&
                    rangeEnd.month == currentMonthEnd.month &&
                    rangeEnd.day == currentMonthEnd.day;

            final bool isFullCalendarMonth = rangeStart.day == 1 &&
                rangeStart.year == rangeEnd.year &&
                rangeStart.month == rangeEnd.month &&
                rangeEnd.day ==
                    DateTime(rangeEnd.year, rangeEnd.month + 1, 0).day;

            final String rangeLabel = isCurrentMonth
                ? 'This Month'
                : '${DateFormat('MMM dd').format(rangeStart)} - ${DateFormat('MMM dd').format(rangeEnd)}';

            double totalInRange = 0;
            double recurringInRange = 0;
            double oneTimeInRange = 0;
            int dueSoonCount = 0;
            Map<String, double> spentPerCategory = {};

            bool inRange(DateTime dt) =>
                !dt.isBefore(rangeStart) && !dt.isAfter(rangeEnd);

            for (final e in allExpenses) {
              if (ExpenseService.isCancelledOrVoided(e)) continue;
              final policy = ExpenseMutationPolicy.fromExpense(e);
              final proration = ExpenseService.prorationFactorForBranches(
                  e.branchIds, normalizedBranchIds);
              double amountToCount = 0;
              if (e.paymentHistory.isNotEmpty) {
                for (var p in e.paymentHistory) {
                  if (inRange(p.paidAt)) {
                    final amount = p.amount * proration;
                    totalInRange += amount;
                    amountToCount += amount;
                    if (e.isRecurring) {
                      recurringInRange += amount;
                    } else {
                      oneTimeInRange += amount;
                    }
                  }
                }
              } else if (e.status != ExpenseStatus.cancelled &&
                  inRange(e.startDate)) {
                final amount = e.amount * proration;
                amountToCount += amount;
                totalInRange += amount;
                if (e.isRecurring) {
                  recurringInRange += amount;
                } else {
                  oneTimeInRange += amount;
                }
              }

              if (amountToCount > 0) {
                spentPerCategory[e.category.name] =
                    (spentPerCategory[e.category.name] ?? 0) + amountToCount;
              }

              if (e.status == ExpenseStatus.active &&
                  !policy.isManagerReviewRequired &&
                  e.nextDueDate != null) {
                if (!e.nextDueDate!.isAfter(dueThreshold)) {
                  dueSoonCount++;
                }
              }
            }

            // MoM / previous-period comparison
            final DateTime prevStart;
            final DateTime prevEnd;
            if (isFullCalendarMonth) {
              prevStart = DateTime(rangeStart.year, rangeStart.month - 1, 1);
              prevEnd = DateTime(
                  rangeStart.year, rangeStart.month, 0, 23, 59, 59, 999);
            } else {
              final daySpan = DateTime(rangeEnd.year, rangeEnd.month, rangeEnd.day)
                      .difference(DateTime(
                          rangeStart.year, rangeStart.month, rangeStart.day))
                      .inDays +
                  1;
              prevStart = DateTime(
                  rangeStart.year, rangeStart.month, rangeStart.day - daySpan);
              prevEnd = DateTime(rangeStart.year, rangeStart.month,
                  rangeStart.day - 1, 23, 59, 59, 999);
            }

            double prevTotal = 0;
            bool inPrevRange(DateTime dt) =>
                !dt.isBefore(prevStart) && !dt.isAfter(prevEnd);

            for (final e in allExpenses) {
              if (ExpenseService.isCancelledOrVoided(e)) continue;
              final proration = ExpenseService.prorationFactorForBranches(
                  e.branchIds, normalizedBranchIds);
              if (e.paymentHistory.isNotEmpty) {
                for (var p in e.paymentHistory) {
                  if (inPrevRange(p.paidAt)) prevTotal += p.amount * proration;
                }
              } else if (e.status != ExpenseStatus.cancelled &&
                  inPrevRange(e.startDate)) {
                prevTotal += e.amount * proration;
              }
            }

            String? trendText;
            bool trendIsUp = false;
            if (prevTotal > 0) {
              final pct = ((totalInRange - prevTotal) / prevTotal) * 100;
              trendIsUp = pct > 0;
              trendText =
                  '${trendIsUp ? '▲' : '▼'} ${pct.abs().toStringAsFixed(1)}% vs prev';
            }
            final normalizedTrendText =
                trendText?.replaceFirst('▲', '+').replaceFirst('▼', '-');

            // Apply UI Filters to list
            final effectiveSearch = _searchQuery.isNotEmpty
                ? _searchQuery
                : currentSearchQuery.trim().toLowerCase();

            final filteredList = allExpenses.where((e) {
              if (_selectedCategory != null &&
                  e.category != _selectedCategory) {
                return false;
              }
              if (_selectedFrequency != null &&
                  e.frequency != _selectedFrequency) {
                return false;
              }
              if (_selectedStatus != null && e.status != _selectedStatus) {
                return false;
              }

              // ── Date-Range Filter ──────────────────────────────────────────────
              bool hasPaymentInRange = false;
              for (var p in e.paymentHistory) {
                if (!p.paidAt.isBefore(_dateRange.start) &&
                    !p.paidAt.isAfter(_dateRange.end)) {
                  hasPaymentInRange = true;
                  break;
                }
              }

              if (!hasPaymentInRange) {
                final dDate = e.nextDueDate ?? e.startDate;

                final bool isOverdue = e.status == ExpenseStatus.active &&
                    e.nextDueDate != null &&
                    e.nextDueDate!.isBefore(todayStart);

                if (!isOverdue &&
                    (dDate.isBefore(_dateRange.start) ||
                        dDate.isAfter(_dateRange.end))) {
                  return false;
                }
              }

              if (effectiveSearch.isNotEmpty) {
                final titleMatches = e.title.toLowerCase().contains(effectiveSearch);
                final vendorMatches =
                    e.vendorName?.toLowerCase().contains(effectiveSearch) ?? false;
                final descMatches =
                    e.description?.toLowerCase().contains(effectiveSearch) ?? false;
                if (!titleMatches && !vendorMatches && !descMatches) {
                  return false;
                }
              }

              return true;
            }).toList();

            double proratedAmount(ExpenseModel e) {
              final factor = ExpenseService.prorationFactorForBranches(
                  e.branchIds, normalizedBranchIds);
              return e.amount * (factor > 0 ? factor : 1.0);
            }

            filteredList.sort((a, b) {
              switch (_sortOption) {
                case ExpenseSortOption.dateAddedDesc:
                  return b.createdAt.compareTo(a.createdAt);
                case ExpenseSortOption.amountDesc:
                  return proratedAmount(b).compareTo(proratedAmount(a));
                case ExpenseSortOption.amountAsc:
                  return proratedAmount(a).compareTo(proratedAmount(b));
                case ExpenseSortOption.dueDateAsc:
                  final ad = a.nextDueDate ?? a.startDate;
                  final bd = b.nextDueDate ?? b.startDate;
                  return ad.compareTo(bd);
                case ExpenseSortOption.categoryAsc:
                  return a.category.name.compareTo(b.category.name);
                case ExpenseSortOption.statusAsc:
                  return a.status.name.compareTo(b.status.name);
              }
            });

            final bool hasActiveFilters = effectiveSearch.isNotEmpty ||
                _selectedCategory != null ||
                _selectedFrequency != null ||
                _selectedStatus != null;

            return RefreshIndicator(
              onRefresh: () async => setState(() {
                _expensesFuture = null;
              }),
              color: colors.primary,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(
                    child: QoreTopLoadingBar(
                      visible: isRefreshingWithData,
                      color: colors.primary,
                    ),
                  ),
                  if (expenseService.lastFetchTruncated)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                            isDesktop ? 24 : 16, 12, isDesktop ? 24 : 16, 0),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            color: colors.warning.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: colors.warning.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.info_outline,
                                  size: 18, color: colors.warning),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Showing up to 1,000 expense records per branch scope. Narrow your branch filter to see older entries.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (!isDesktop)
                    SliverToBoxAdapter(
                      child: QoreMobileActionBar(
                        actions: [
                          FilledButton.icon(
                            onPressed: _showAddExpenseForm,
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('Add Expense'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _selectDateRange,
                            icon: const Icon(Icons.date_range_rounded),
                            label: Text(rangeLabel),
                          ),
                        ],
                      ),
                    ),

                  // Summary Cards
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                          isDesktop ? 24 : 16,
                          isDesktop ? 24 : 8,
                          isDesktop ? 24 : 16,
                          24),
                      child: LayoutBuilder(builder: (context, _) {
                        final totalProgress = totalInRange <= 0 ? 0.08 : 1.0;
                        final recurringProgress = totalInRange <= 0
                            ? 0.08
                            : (recurringInRange / totalInRange)
                                .clamp(0.08, 1.0)
                                .toDouble();
                        final oneTimeProgress = totalInRange <= 0
                            ? 0.08
                            : (oneTimeInRange / totalInRange)
                                .clamp(0.08, 1.0)
                                .toDouble();
                        return LargeKpiGrid(
                          metrics: [
                            LargeKpiMetric(
                              label: 'Total · $rangeLabel',
                              value: CurrencyFormatter.format(totalInRange),
                              trend: normalizedTrendText ?? rangeLabel,
                              icon: Icons.account_balance_wallet_outlined,
                              color: colors.info,
                              progress: totalProgress,
                            ),
                            LargeKpiMetric(
                              label: 'Recurring · $rangeLabel',
                              value: CurrencyFormatter.format(recurringInRange),
                              trend: rangeLabel,
                              icon: Icons.sync,
                              color: colors.primary,
                              progress: recurringProgress,
                            ),
                            LargeKpiMetric(
                              label: 'One-Time · $rangeLabel',
                              value: CurrencyFormatter.format(oneTimeInRange),
                              trend: rangeLabel,
                              icon: Icons.payments_outlined,
                              color: colors.success,
                              progress: oneTimeProgress,
                            ),
                            LargeKpiMetric(
                              label: 'Due Soon',
                              value: '$dueSoonCount',
                              trend:
                                  dueSoonCount > 0 ? 'Action needed' : 'Clear',
                              icon: dueSoonCount > 0
                                  ? Icons.notification_important_outlined
                                  : Icons.check_circle_outline_rounded,
                              color: dueSoonCount > 0
                                  ? colors.danger
                                  : colors.success,
                              progress: dueSoonCount > 0 ? 1 : 0.08,
                            ),
                          ],
                          cardBg: cardBg,
                          glassBorder: glassBorder,
                          premiumShadow: premiumShadow,
                          appTextVariant: colors.textMuted,
                          appText: colors.textPrimary,
                        );
                      }),
                    ),
                  ),

                  // 3. Analytics Section (Charts & Budgets Structure Fixed)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding:
                          EdgeInsets.symmetric(horizontal: isDesktop ? 24 : 16),
                      child: LayoutBuilder(builder: (context, constraints) {
                        final budgets =
                            context.watch<ExpenseService>().categoryBudgets;
                        final categoriesToDisplay = ExpenseCategory.values
                            .where((c) =>
                                (budgets.containsKey(c.name) &&
                                    budgets[c.name]! > 0) ||
                                (spentPerCategory.containsKey(c.name) &&
                                    spentPerCategory[c.name]! > 0))
                            .toList();

                        if (spentPerCategory.isEmpty &&
                            categoriesToDisplay.isEmpty) {
                          return const SizedBox.shrink();
                        }

                        // ✅ FIXED STRUCTURE: Stacked vertically so they aren't crammed together,
                        // completely resolving the weird gaps.
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (spentPerCategory.isNotEmpty) ...[
                              Padding(
                                padding:
                                    const EdgeInsets.only(left: 4, bottom: 16),
                                child: Text('Top Categories',
                                    style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        color:
                                            theme.textTheme.bodyLarge?.color)),
                              ),
                              _buildCategoryChart(spentPerCategory, isDark,
                                  cardBg, glassBorder, premiumShadow),
                              const SizedBox(height: 32),
                            ],
                            if (categoriesToDisplay.isNotEmpty) ...[
                              Padding(
                                padding:
                                    const EdgeInsets.only(left: 4, bottom: 16),
                                child: Text('Budget Overview',
                                    style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        color:
                                            theme.textTheme.bodyLarge?.color)),
                              ),
                              _buildTotalBudgetCard(
                                budgets: budgets,
                                spentPerCategory: spentPerCategory,
                                isDark: isDark,
                                cardBg: cardBg,
                                glassBorder: glassBorder,
                                premiumShadow: premiumShadow,
                              ),
                              const SizedBox(height: 16),
                              _buildBudgetGrid(
                                  categoriesToDisplay,
                                  budgets,
                                  spentPerCategory,
                                  constraints.maxWidth,
                                  isDark,
                                  cardBg,
                                  glassBorder,
                                  premiumShadow),
                              const SizedBox(height: 32),
                            ],
                          ],
                        );
                      }),
                    ),
                  ),

                  // 4. Filter Bar (Premium Box)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: isDesktop ? 24 : 16, vertical: 8),
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: premiumShadow,
                          border: Border.all(color: glassBorder),
                        ),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final narrow = constraints.maxWidth < 720;
                            final controlWidth = narrow
                                ? constraints.maxWidth
                                : ((constraints.maxWidth - 36) / 4)
                                    .clamp(180.0, 260.0)
                                    .toDouble();
                            return Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                // Search (Debounced)
                                SizedBox(
                                  width: narrow
                                      ? constraints.maxWidth
                                      : controlWidth + 40,
                                  child: TextField(
                                    controller: _searchController,
                                    decoration: InputDecoration(
                                      hintText: 'Search expenses...',
                                      prefixIcon:
                                          const Icon(Icons.search, size: 18),
                                      isDense: true,
                                      filled: true,
                                      fillColor: colors.surfaceSubtle,
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                              vertical: 0, horizontal: 16),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(16),
                                        borderSide: BorderSide.none,
                                      ),
                                    ),
                                    onChanged: (v) {
                                      _searchDebounceTimer?.cancel();
                                      _searchDebounceTimer = Timer(
                                        const Duration(milliseconds: 300),
                                        () {
                                          if (mounted) {
                                            setState(() => _searchQuery =
                                                v.trim().toLowerCase());
                                          }
                                        },
                                      );
                                    },
                                  ),
                                ),

                                // Date Range
                                SizedBox(
                                  width: narrow
                                      ? constraints.maxWidth
                                      : controlWidth,
                                  child: _buildFilterChip(
                                    icon: Icons.date_range,
                                    label:
                                        '${DateFormat('MMM dd').format(_dateRange.start)} - ${DateFormat('MMM dd').format(_dateRange.end)}',
                                    onPressed: _selectDateRange,
                                    isDark: isDark,
                                    theme: theme,
                                  ),
                                ),

                                // Category
                                SizedBox(
                                  width: narrow
                                      ? constraints.maxWidth
                                      : controlWidth,
                                  child: _buildModernDropdown<ExpenseCategory?>(
                                    value: _selectedCategory,
                                    hint: 'Category',
                                    items: [
                                      const DropdownMenuItem(
                                          value: null,
                                          child: Text('All Categories')),
                                      ...ExpenseCategory.values.map((e) =>
                                          DropdownMenuItem(
                                              value: e,
                                              child:
                                                  Text(_capitalize(e.name)))),
                                    ],
                                    onChanged: (v) =>
                                        setState(() => _selectedCategory = v),
                                    isDark: isDark,
                                    theme: theme,
                                  ),
                                ),

                                // Frequency
                                SizedBox(
                                  width: narrow
                                      ? constraints.maxWidth
                                      : controlWidth,
                                  child: _buildModernDropdown<ExpenseFrequency?>(
                                    value: _selectedFrequency,
                                    hint: 'Frequency',
                                    items: [
                                      const DropdownMenuItem(
                                          value: null,
                                          child: Text('All Frequencies')),
                                      ...ExpenseFrequency.values.map((e) =>
                                          DropdownMenuItem(
                                              value: e,
                                              child:
                                                  Text(_capitalize(e.name)))),
                                    ],
                                    onChanged: (v) =>
                                        setState(() => _selectedFrequency = v),
                                    isDark: isDark,
                                    theme: theme,
                                  ),
                                ),

                                // Status
                                SizedBox(
                                  width: narrow
                                      ? constraints.maxWidth
                                      : controlWidth,
                                  child: _buildModernDropdown<ExpenseStatus?>(
                                    value: _selectedStatus,
                                    hint: 'Status',
                                    items: [
                                      const DropdownMenuItem(
                                          value: null,
                                          child: Text('All Statuses')),
                                      ...ExpenseStatus.values.map((e) =>
                                          DropdownMenuItem(
                                              value: e,
                                              child:
                                                  Text(_capitalize(e.name)))),
                                    ],
                                    onChanged: (v) =>
                                        setState(() => _selectedStatus = v),
                                    isDark: isDark,
                                    theme: theme,
                                  ),
                                ),

                                // Sort
                                SizedBox(
                                  width: narrow
                                      ? constraints.maxWidth
                                      : controlWidth,
                                  child:
                                      _buildModernSortDropdown(isDark, theme),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),

                  // 5. Expense List
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                        isDesktop ? 24 : 16, 16, isDesktop ? 24 : 16, 40),
                    sliver: filteredList.isEmpty
                        ? SliverFillRemaining(
                            hasScrollBody: false,
                            child: _buildEmptyState(theme, hasActiveFilters),
                          )
                        : SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final expense = filteredList[index];
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: _buildExpenseCard(
                                    expense,
                                    isDark,
                                    cardBg,
                                    glassBorder,
                                    premiumShadow,
                                    normalizedBranchIds,
                                  ),
                                );
                              },
                              childCount: filteredList.length,
                            ),
                          ),
                  ),
                ],
              ),
            );
          }),
    );
  }

  double _responsiveTileWidth(
    double availableWidth, {
    required double minTileWidth,
    required int maxColumns,
    required double spacing,
  }) {
    final safeWidth = availableWidth.isFinite && availableWidth > 0
        ? availableWidth
        : minTileWidth;
    var columns = maxColumns;
    while (columns > 1) {
      final width = (safeWidth - (spacing * (columns - 1))) / columns;
      if (width >= minTileWidth) return width;
      columns--;
    }
    return safeWidth;
  }

  void _showBudgetConfigDialog() {
    final branchFilter = context.read<BranchFilterService>();
    final userScope = context.read<UserScopeService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final budgetBranchId = branchFilter.selectedBranchId ??
        (branchIds.length == 1 ? branchIds.first : '');

    if (budgetBranchId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select a single branch to configure budgets.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final service = context.read<ExpenseService>();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BudgetConfigDialog(
        budgetBranchId: budgetBranchId,
        initialBudgets: Map<String, double>.from(service.categoryBudgets),
        iconBuilder: _getCategoryIcon,
        capitalize: _capitalize,
      ),
    );
  }

  Widget _buildBudgetProgressCard({
    required ExpenseCategory category,
    required double spent,
    required double budget,
    required double width,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
  }) {
    final colors = context.appColors;
    final pct = budget > 0 ? (spent / budget) : 0.0;
    final safePct = pct.isNaN || pct.isInfinite ? 0.0 : pct;
    final isOver = spent > budget && budget > 0;

    // ✅ Premium Budget Card
    return Container(
      width: width,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
            color: isOver ? colors.danger.withValues(alpha: 0.3) : glassBorder,
            width: 1),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(_getCategoryIcon(category),
                      size: 16, color: colors.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _capitalize(category.name),
                    style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 14),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (budget > 0)
                  Text('${(safePct * 100).toStringAsFixed(1)}%',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: isOver ? colors.danger : colors.textSecondary)),
              ],
            ),
            const SizedBox(height: 16),
            if (budget > 0) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: safePct.clamp(0.0, 1.0),
                  backgroundColor: colors.surfaceSubtle,
                  valueColor: AlwaysStoppedAnimation<Color>(
                      isOver ? colors.danger : colors.primary),
                  minHeight: 6,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(CurrencyFormatter.format(spent),
                      style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14)),
                  Text('/ ${CurrencyFormatter.format(budget)}',
                      style: TextStyle(color: colors.textMuted, fontSize: 12)),
                ],
              ),
            ] else ...[
              Text(CurrencyFormatter.format(spent),
                  style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 18)),
              Text('No budget set',
                  style: TextStyle(color: colors.textMuted, fontSize: 11)),
            ]
        ],
      ),
    );
  }

  Widget _buildExpenseCard(
    ExpenseModel expense,
    bool isDark,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
    List<String> activeBranchIds,
  ) {
    final colors = context.appColors;
    final policy = ExpenseMutationPolicy.fromExpense(expense);
    final proration = ExpenseService.prorationFactorForBranches(
        expense.branchIds, activeBranchIds);
    final isProrated = proration > 0 && proration < 0.999;
    final displayedAmount =
        isProrated ? expense.amount * proration : expense.amount;
    bool isOverdue = false;
    bool isDueSoon = false;
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final dueThreshold =
        DateTime(now.year, now.month, now.day + 3, 23, 59, 59, 999);

    final DateTime checkDate = expense.nextDueDate ?? expense.startDate;
    if (expense.status == ExpenseStatus.active &&
        !policy.isCancelledOrVoided &&
        !policy.isManagerReviewRequired) {
      if (checkDate.isBefore(todayStart)) {
        isOverdue = true;
      } else if (!checkDate.isAfter(dueThreshold)) {
        isDueSoon = true;
      }
    }

    final payableStatusRaw =
        expense.extraFields['payableStatus']?.toString().toLowerCase().trim() ?? '';
    final isFullyPaid = expense.status == ExpenseStatus.completed &&
        (payableStatusRaw == 'paid' || expense.paymentHistory.isNotEmpty);

    Color statusColor = colors.textMuted;
    if (isOverdue) {
      statusColor = colors.danger;
    } else if (isDueSoon) {
      statusColor = colors.warning;
    } else if (policy.isManagerReviewRequired) {
      statusColor = colors.warning;
    } else if (policy.isCancelledOrVoided) {
      statusColor = colors.textMuted;
    } else if (isFullyPaid) {
      statusColor = colors.success;
    } else if (expense.status == ExpenseStatus.active) {
      statusColor = colors.info;
    }

    final statusBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        isOverdue
            ? 'OVERDUE'
            : (isDueSoon
                ? 'DUE SOON'
                : (policy.isManagerReviewRequired
                    ? 'REVIEW'
                    : (policy.isCancelledOrVoided
                        ? 'VOIDED'
                        : (isFullyPaid ? 'PAID' : expense.status.name.toUpperCase())))),
        style: TextStyle(
            color: statusColor,
            fontSize: 10,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.5),
      ),
    );

    Widget leadingIcon() {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: statusColor.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(_getCategoryIcon(expense.category),
            color: statusColor, size: 24),
      );
    }

    Widget mainInfo() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            expense.title,
            style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 16),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                _capitalize(expense.category.name),
                style: TextStyle(
                    color: colors.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w500),
              ),
              if (expense.vendorName != null && expense.vendorName!.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: Text(
                    expense.vendorName!,
                    style: TextStyle(color: colors.textMuted, fontSize: 13),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              statusBadge,
              if (policy.isSourceLinked)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.primary.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Text(
                    policy.sourceLabel.toUpperCase(),
                    style: TextStyle(
                      color: colors.primary,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
            ],
          ),
        ],
      );
    }

    Widget amountBlock({required bool alignEnd}) {
      return Column(
        crossAxisAlignment:
            alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Text(
            CurrencyFormatter.format(displayedAmount),
            style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w900,
                fontSize: 20),
          ),
          if (isProrated) ...[
            const SizedBox(height: 2),
            Text(
              'Share of ${CurrencyFormatter.format(expense.amount)} (${expense.branchIds.length} branches)',
              style: TextStyle(color: colors.textMuted, fontSize: 11),
            ),
          ],
          const SizedBox(height: 6),
          if (expense.status == ExpenseStatus.active &&
              !policy.isCancelledOrVoided)
            Text(
              'Due ${DateFormat('MMM dd').format(checkDate)}',
              style: TextStyle(
                color: isOverdue ? colors.danger : colors.textMuted,
                fontSize: 13,
                fontWeight: isOverdue ? FontWeight.bold : FontWeight.normal,
              ),
            )
          else if (expense.lastPaidDate != null)
            Text(
              'Paid ${DateFormat('MMM dd').format(expense.lastPaidDate!)}',
              style: TextStyle(color: colors.textMuted, fontSize: 13),
            ),
          if (ExpenseService.canRecordPayment(expense)) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 32,
              child: ElevatedButton(
                onPressed: () => _showPaymentDialog(expense),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  textStyle: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold),
                ),
                child: const Text('PAY'),
              ),
            ),
          ],
        ],
      );
    }

    // ✅ Premium List Card
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: (isOverdue || isDueSoon)
              ? statusColor.withValues(alpha: 0.3)
              : glassBorder,
          width: 1,
        ),
        boxShadow: premiumShadow,
      ),
      child: InkWell(
        onTap: () => _showDetailSheet(expense),
        onLongPress:
            _canEditExpenseByRole ? () => _showEditExpenseForm(expense) : null,
        borderRadius: BorderRadius.circular(24),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 640;
            if (compact) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        leadingIcon(),
                        const SizedBox(width: 12),
                        Expanded(child: mainInfo()),
                      ],
                    ),
                    const SizedBox(height: 16),
                    amountBlock(alignEnd: false),
                  ],
                ),
              );
            }

            return Padding(
              padding: const EdgeInsets.all(20.0),
              child: Row(
                children: [
                  leadingIcon(),
                  const SizedBox(width: 16),
                  Expanded(child: mainInfo()),
                  const SizedBox(width: 16),
                  amountBlock(alignEnd: true),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  String _capitalize(String value) =>
      value.isNotEmpty ? '${value[0].toUpperCase()}${value.substring(1)}' : '';

  IconData _getCategoryIcon(ExpenseCategory category) {
    switch (category) {
      case ExpenseCategory.rent:
        return Icons.home_work_outlined;
      case ExpenseCategory.utilities:
        return Icons.bolt_outlined;
      case ExpenseCategory.salaries:
        return Icons.people_outline;
      case ExpenseCategory.maintenance:
        return Icons.build_outlined;
      case ExpenseCategory.marketing:
        return Icons.campaign_outlined;
      case ExpenseCategory.supplies:
        return Icons.inventory_2_outlined;
      case ExpenseCategory.insurance:
        return Icons.security_outlined;
      case ExpenseCategory.licenses:
        return Icons.verified_user_outlined;
      case ExpenseCategory.delivery:
        return Icons.local_shipping_outlined;
      case ExpenseCategory.equipment:
        return Icons.precision_manufacturing_outlined;
      case ExpenseCategory.cleaning:
        return Icons.cleaning_services_outlined;
      case ExpenseCategory.security:
        return Icons.shield_outlined;
      case ExpenseCategory.internet:
        return Icons.wifi;
      case ExpenseCategory.phone:
        return Icons.phone_android_outlined;
      case ExpenseCategory.packaging:
        return Icons.all_inbox_outlined;
      case ExpenseCategory.other:
        return Icons.receipt_long_outlined;
    }
  }

  // ✅ Clean, full-width Premium Chart Card
  Widget _buildCategoryChart(Map<String, double> spentPerCategory, bool isDark,
      Color cardBg, Color glassBorder, List<BoxShadow> premiumShadow) {
    final colors = context.appColors;
    if (spentPerCategory.isEmpty) {
      return Container(
        height: 200,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: glassBorder, width: 1),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.pie_chart_outline,
                size: 48, color: colors.textMuted.withValues(alpha: 0.5)),
            const SizedBox(height: 16),
            Text('No expenses to chart in this period',
                style: TextStyle(color: colors.textMuted)),
          ],
        ),
      );
    }

    final sortedEntries = spentPerCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final List<MapEntry<String, double>> chartEntries;
    if (sortedEntries.length > 5) {
      final top5 = sortedEntries.take(5).toList();
      final otherSum = sortedEntries
          .skip(5)
          .fold<double>(0.0, (sum, entry) => sum + entry.value);
      chartEntries = [...top5, MapEntry('other_grouped', otherSum)];
    } else {
      chartEntries = sortedEntries;
    }
    final total = spentPerCategory.values.isEmpty
        ? 0.0
        : spentPerCategory.values.reduce((a, b) => a + b);

    final palette = [
      context.appColors.primary,
      context.appColors.info,
      context.appColors.success,
      context.appColors.warning,
      context.appColors.danger,
      const Color(0xFF8B5CF6),
    ];

    final chartWidget = SizedBox(
      height: 200,
      width: 200,
      child: Stack(
        children: [
          PieChart(
            PieChartData(
              sectionsSpace: 4,
              centerSpaceRadius: 60,
              sections: chartEntries.asMap().entries.map((entry) {
                final idx = entry.key;
                final data = entry.value;
                return PieChartSectionData(
                  color: palette[idx % palette.length],
                  value: data.value,
                  radius: 35,
                  title: '',
                );
              }).toList(),
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Total Spent',
                    style: TextStyle(
                        fontSize: 11, color: context.appColors.textMuted)),
                Text(
                  total >= 10000
                      ? '${AppConstants.currencySymbol.trim()} ${(total / 1000).toStringAsFixed(1)}k'
                      : CurrencyFormatter.format(total),
                  style: TextStyle(
                      color: context.appColors.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w900),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final legendWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: chartEntries.asMap().entries.map((entry) {
        final idx = entry.key;
        final data = entry.value;
        final pct = total > 0 ? (data.value / total) * 100 : 0.0;
        final label =
            data.key == 'other_grouped' ? 'Other Categories' : _capitalize(data.key);
        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                    color: palette[idx % palette.length],
                    shape: BoxShape.circle),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: context.appColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                '${pct.toStringAsFixed(1)}%',
                style: TextStyle(
                    fontSize: 13,
                    color: context.appColors.textMuted,
                    fontWeight: FontWeight.w500),
              ),
            ],
          ),
        );
      }).toList(),
    );

    final compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    return Container(
      padding: EdgeInsets.all(compactLarge ? 18 : 32),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      child: ResponsiveHelper.isMobile(context)
          ? Column(
              children: [
                chartWidget,
                const SizedBox(height: 32),
                legendWidget,
              ],
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                chartWidget,
                SizedBox(width: compactLarge ? 20 : 48),
                Expanded(child: legendWidget),
              ],
            ),
    );
  }

  // ✅ Total Budget Overview Card
  Widget _buildTotalBudgetCard({
    required Map<String, double> budgets,
    required Map<String, double> spentPerCategory,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
  }) {
    final colors = context.appColors;
    double totalBudget = 0;
    double totalSpentForBudgets = 0;

    for (final cat in ExpenseCategory.values) {
      final b = budgets[cat.name] ?? 0.0;
      if (b > 0) {
        totalBudget += b;
        totalSpentForBudgets += spentPerCategory[cat.name] ?? 0.0;
      }
    }

    if (totalBudget == 0) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final pct = totalBudget > 0 ? (totalSpentForBudgets / totalBudget) : 0.0;
    final safePct = pct.isNaN || pct.isInfinite ? 0.0 : pct;
    final isOver = totalSpentForBudgets > totalBudget;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
            color: isOver ? colors.danger.withValues(alpha: 0.3) : glassBorder,
            width: 1),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.account_balance_wallet,
                    size: 24, color: colors.primary),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Total Budget Utilization',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Across all budgeted categories',
                      style: TextStyle(color: theme.hintColor, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Text('${(safePct * 100).toStringAsFixed(1)}%',
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: isOver ? colors.danger : colors.textSecondary)),
            ],
          ),
          const SizedBox(height: 24),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: safePct.clamp(0.0, 1.0),
              backgroundColor: colors.surfaceSubtle,
              valueColor: AlwaysStoppedAnimation<Color>(
                  isOver ? colors.danger : colors.primary),
              minHeight: 8,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(CurrencyFormatter.format(totalSpentForBudgets),
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 16)),
              Text('/ ${CurrencyFormatter.format(totalBudget)}',
                  style: TextStyle(color: theme.hintColor, fontSize: 14)),
            ],
          ),
        ],
      ),
    );
  }

  // ✅ Spread budgets nicely below chart
  Widget _buildBudgetGrid(
      List<ExpenseCategory> categories,
      Map<String, double> budgets,
      Map<String, double> spent,
      double width,
      bool isDark,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow) {
    return Wrap(
      spacing: 16,
      runSpacing: 16,
      children: categories.map((cat) {
        final itemWidth = _responsiveTileWidth(
          width,
          minTileWidth: 260,
          maxColumns: 3,
          spacing: 16,
        );
        return _buildBudgetProgressCard(
          category: cat,
          spent: spent[cat.name] ?? 0.0,
          budget: budgets[cat.name] ?? 0.0,
          width: itemWidth,
          isDark: isDark,
          cardBg: cardBg,
          glassBorder: glassBorder,
          premiumShadow: premiumShadow,
        );
      }).toList(),
    );
  }

  Widget _buildFilterChip({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    required bool isDark,
    required ThemeData theme,
  }) {
    final colors = context.appColors;
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: colors.primary),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModernDropdown<T>({
    required T value,
    required String hint,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
    required bool isDark,
    required ThemeData theme,
  }) {
    final colors = context.appColors;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: value != null
                ? colors.primary.withValues(alpha: 0.45)
                : colors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: Builder(builder: (context) {
          final safeItems = SafeDropdown.uniqueItems<T>(items);
          final safeValue = SafeDropdown.value<T>(value, safeItems);
          return DropdownButton<T>(
            value: safeValue,
            isExpanded: true,
            hint: Text(hint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14)),
            items: safeItems,
            onChanged: safeItems.isEmpty ? null : onChanged,
            dropdownColor: colors.surface,
            style: TextStyle(
                fontSize: 14,
                color: theme.textTheme.bodyLarge?.color,
                fontWeight: FontWeight.w500),
            icon: const Icon(Icons.keyboard_arrow_down, size: 18),
          );
        }),
      ),
    );
  }

  Widget _buildModernSortDropdown(bool isDark, ThemeData theme) {
    final colors = context.appColors;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: _sortOption != ExpenseSortOption.dateAddedDesc
                ? colors.primary.withValues(alpha: 0.45)
                : colors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: Builder(builder: (context) {
          final safeItems = SafeDropdown.uniqueItems<ExpenseSortOption>(
              ExpenseSortOption.values
                  .map((opt) => DropdownMenuItem(
                      value: opt, child: Text(_getSortLabel(opt))))
                  .toList());
          final safeValue =
              SafeDropdown.value<ExpenseSortOption>(_sortOption, safeItems) ??
                  SafeDropdown.fallbackValue(safeItems);
          return DropdownButton<ExpenseSortOption>(
            value: safeValue,
            isExpanded: true,
            items: safeItems,
            onChanged: safeItems.isEmpty
                ? null
                : (v) => setState(() => _sortOption = v!),
            dropdownColor: colors.surface,
            icon: Icon(Icons.sort, size: 18, color: colors.primary),
            style: TextStyle(
                fontSize: 14,
                color: theme.textTheme.bodyLarge?.color,
                fontWeight: FontWeight.w500),
          );
        }),
      ),
    );
  }

  String _getSortLabel(ExpenseSortOption opt) {
    switch (opt) {
      case ExpenseSortOption.dateAddedDesc:
        return 'Sort: Newest';
      case ExpenseSortOption.amountDesc:
        return 'Sort: Amount ↓';
      case ExpenseSortOption.amountAsc:
        return 'Sort: Amount ↑';
      case ExpenseSortOption.dueDateAsc:
        return 'Sort: Due Date';
      case ExpenseSortOption.categoryAsc:
        return 'Sort: Category';
      case ExpenseSortOption.statusAsc:
        return 'Sort: Status';
    }
  }

  Widget _buildEmptyState(ThemeData theme, bool isSearch) {
    final colors = context.appColors;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(isSearch ? Icons.search_off : Icons.receipt_long,
              size: 80, color: colors.textMuted.withValues(alpha: 0.22)),
          const SizedBox(height: 24),
          Text(
            isSearch ? 'No matches found' : 'No expenses recorded',
            style: TextStyle(
                color: colors.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            'Try adjusting your filters or search terms.',
            style: TextStyle(color: colors.textMuted),
          ),
          const SizedBox(height: 24),
          TextButton(
            onPressed: () => setState(() {
              _searchQuery = '';
              _searchController.clear();
              _selectedCategory = null;
              _selectedFrequency = null;
              _selectedStatus = null;
            }),
            child: const Text('Reset All Filters'),
          ),
        ],
      ),
    );
  }

  Widget _buildSkeletonLoader(ThemeData theme, bool isDark, bool isDesktop) {
    return SingleChildScrollView(
      padding: EdgeInsets.all(isDesktop ? 24.0 : 16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: const [
          QoreKpiGridSkeleton(count: 4, cardHeight: 112),
          SizedBox(height: 24),
          QoreChartSkeleton(height: 240),
          SizedBox(height: 24),
          QoreListCardSkeleton(count: 4, padding: EdgeInsets.zero),
        ],
      ),
    );
  }

  Widget _buildErrorState(ThemeData theme, dynamic error) {
    final colors = context.appColors;
    final raw = error?.toString() ?? '';
    final friendlyMessage = raw.contains('permission-denied') ||
            raw.contains('PERMISSION')
        ? 'You do not have permission to view these expenses.'
        : (raw.contains('unavailable') || raw.contains('offline')
            ? 'Network unavailable. Please check your connection and retry.'
            : 'Could not load expense records right now. Please try again.');
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error_outline, size: 64, color: colors.danger),
            const SizedBox(height: 16),
            Text('Unable to load expenses',
                style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(
              friendlyMessage,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textMuted),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
                onPressed: () => setState(() {
                      _expensesFuture = null;
                    }),
                child: const Text('Try Again')),
          ],
        ),
      ),
    );
  }
}

class _BudgetConfigDialog extends StatefulWidget {
  final String budgetBranchId;
  final Map<String, double> initialBudgets;
  final IconData Function(ExpenseCategory) iconBuilder;
  final String Function(String) capitalize;

  const _BudgetConfigDialog({
    required this.budgetBranchId,
    required this.initialBudgets,
    required this.iconBuilder,
    required this.capitalize,
  });

  @override
  State<_BudgetConfigDialog> createState() => _BudgetConfigDialogState();
}

class _BudgetConfigDialogState extends State<_BudgetConfigDialog> {
  final _formKey = GlobalKey<FormState>();
  late final Map<ExpenseCategory, TextEditingController> _controllers;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _controllers = {
      for (final cat in ExpenseCategory.values)
        cat: TextEditingController(
          text: (widget.initialBudgets[cat.name] ?? 0.0) > 0
              ? widget.initialBudgets[cat.name]!.toStringAsFixed(0)
              : '',
        ),
    };
  }

  @override
  void dispose() {
    for (final ctrl in _controllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_isSaving) return;
    if (!_formKey.currentState!.validate()) return;

    final budgets = <String, double>{};
    for (final entry in _controllers.entries) {
      final raw = entry.value.text.replaceAll(',', '').trim();
      if (raw.isEmpty) continue;
      final parsed = double.tryParse(raw);
      if (parsed != null && parsed > 0) {
        budgets[entry.key.name] = parsed;
      }
    }

    setState(() => _isSaving = true);
    try {
      await context.read<ExpenseService>().setBudgets(
            budgets,
            budgetBranchScope: widget.budgetBranchId,
          );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        final colors = context.appColors;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Could not save budgets right now. Please try again.',
            ),
            backgroundColor: colors.danger,
          ),
        );
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return PopScope(
      canPop: !_isSaving,
      child: AlertDialog(
        title: const Text('Set Category Budgets'),
        content: SizedBox(
          width: (MediaQuery.sizeOf(context).width - 48)
              .clamp(280.0, 420.0)
              .toDouble(),
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: ExpenseCategory.values.map((cat) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12.0),
                    child: Row(
                      children: [
                        Icon(widget.iconBuilder(cat),
                            size: 20, color: colors.primary),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            widget.capitalize(cat.name),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 132,
                          child: TextFormField(
                            controller: _controllers[cat],
                            enabled: !_isSaving,
                            decoration: InputDecoration(
                              hintText: 'No budget',
                              prefixText: AppConstants.currencySymbol,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 8),
                              isDense: true,
                            ),
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            validator: (v) {
                              final raw =
                                  (v ?? '').replaceAll(',', '').trim();
                              if (raw.isEmpty) return null;
                              final parsed = double.tryParse(raw);
                              if (parsed == null ||
                                  parsed.isNaN ||
                                  parsed.isInfinite) {
                                return 'Invalid';
                              }
                              if (parsed < 0) return '>= 0';
                              return null;
                            },
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isSaving ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: _isSaving ? null : _save,
            child: _isSaving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Save'),
          ),
        ],
      ),
    );
  }
}
