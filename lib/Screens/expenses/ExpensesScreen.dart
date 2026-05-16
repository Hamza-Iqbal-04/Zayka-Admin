import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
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
import '../../services/expenses/expense_export_service.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/currency_formatter.dart';
import '../../services/core/screen_action_service.dart';
import '../../services/core/global_search_service.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../theme/app_theme_tokens.dart';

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
    end: DateTime(DateTime.now().year, DateTime.now().month + 1, 0, 23, 59, 59),
  );

  ExpenseCategory? _selectedCategory;
  ExpenseFrequency? _selectedFrequency;
  ExpenseStatus? _selectedStatus;
  String _searchQuery = '';
  ExpenseSortOption _sortOption = ExpenseSortOption.dateAddedDesc;

  final _searchController = TextEditingController();

  Stream<List<ExpenseModel>>? _expensesStream;
  List<String> _currentBranchIds = [];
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
    if (picked != null && picked != _dateRange) {
      setState(() {
        _dateRange = picked;
      });
    }
  }

  void _showAddExpenseForm() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const ExpenseFormSheet(),
    );
  }

  void _showEditExpenseForm(ExpenseModel expense) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ExpenseFormSheet(expenseToEdit: expense),
    );
  }

  void _showPaymentDialog(ExpenseModel expense) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ExpensePaymentDialog(expense: expense),
    );
  }

  void _showDetailSheet(ExpenseModel expense) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ExpenseDetailSheet(expense: expense),
    );
  }

  bool get _canEditExpenseByRole {
    final scope = context.read<UserScopeService>();
    final role =
        scope.role.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');
    return scope.isSuperAdmin ||
        role == 'branch_admin' ||
        role == 'branch_manager' ||
        role == 'branchadmin' ||
        role == 'branchmanager' ||
        role == 'manager';
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final expenseService = context.watch<ExpenseService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final isDesktop = ResponsiveHelper.isLargeWorkspace(context);
    final theme = Theme.of(context);
    final colors = context.appColors;
    final isDark = theme.brightness == Brightness.dark;
    final actionService = context.watch<ScreenActionService>();
    final searchService = context.watch<GlobalSearchService>();
    final currentSearchQuery = searchService.query;

    // ── Re-fetch budgets when selected branch changes ──
    final selectedBudgetBranchId = branchFilter.selectedBranchId ??
        (branchIds.length == 1 ? branchIds.first : '');
    if (_lastBudgetBranchId != selectedBudgetBranchId) {
      _lastBudgetBranchId = selectedBudgetBranchId;
      Future.microtask(
          () => expenseService.fetchBudgets(selectedBudgetBranchId));
    }

    // ✅ Premium UI Setup
    final Color scaffoldBg = colors.pageBackground;
    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;
    final List<BoxShadow> premiumShadow = colors.panelShadow(blur: 32, y: 12);

    if (actionService.pendingAction == ScreenAction.newExpense) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        actionService.clearAction();
        _showAddExpenseForm();
      });
    } else if (actionService.pendingAction == ScreenAction.setBudgets) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        actionService.clearAction();
        _showBudgetConfigDialog();
      });
    }

    if (branchIds.isEmpty) {
      return const Scaffold(
        body: Center(child: Text('No branches available.')),
      );
    }

    // Initialize or update stream if branchIds changed
    if (_expensesStream == null || !listEquals(_currentBranchIds, branchIds)) {
      _currentBranchIds = List.from(branchIds);
      _expensesStream = expenseService.getExpensesStream(_currentBranchIds);
    }

    return Scaffold(
      backgroundColor: scaffoldBg, // ✅ Clean transparent background
      body: StreamBuilder<List<ExpenseModel>>(
          stream: _expensesStream,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting &&
                !snapshot.hasData) {
              return _buildSkeletonLoader(theme, isDark, isDesktop);
            }
            if (snapshot.hasError) {
              return _buildErrorState(theme, snapshot.error);
            }

            List<ExpenseModel> allExpenses = snapshot.data ?? [];

            final now = DateTime.now();
            final dueThreshold = now.add(const Duration(days: 4));
            final rangeStart = _dateRange.start;
            final rangeEnd = _dateRange.end;

            final currentMonthStart = DateTime(now.year, now.month, 1);
            final currentMonthEnd =
                DateTime(now.year, now.month + 1, 0, 23, 59, 59);
            final bool isCurrentMonth =
                rangeStart.year == currentMonthStart.year &&
                    rangeStart.month == currentMonthStart.month &&
                    rangeStart.day == currentMonthStart.day &&
                    rangeEnd.year == currentMonthEnd.year &&
                    rangeEnd.month == currentMonthEnd.month;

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
              final proration = ExpenseService.prorationFactorForBranches(
                  e.branchIds, branchIds);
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

              if (e.status == ExpenseStatus.active && e.nextDueDate != null) {
                if (e.nextDueDate!.isBefore(dueThreshold)) {
                  dueSoonCount++;
                }
              }
            }

            // MoM comparison
            final diff = rangeEnd.difference(rangeStart);
            final prevStart = rangeStart.subtract(diff);
            final prevEnd =
                rangeStart.subtract(const Duration(milliseconds: 1));

            double prevTotal = 0;
            bool inPrevRange(DateTime dt) =>
                !dt.isBefore(prevStart) && !dt.isAfter(prevEnd);

            for (final e in allExpenses) {
              final proration = ExpenseService.prorationFactorForBranches(
                  e.branchIds, branchIds);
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

            // Apply UI Filters to list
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
                    e.nextDueDate!.isBefore(DateTime.now());

                if (!isOverdue &&
                    (dDate.isBefore(_dateRange.start) ||
                        dDate.isAfter(_dateRange.end))) {
                  return false;
                }
              }

              if (currentSearchQuery.isNotEmpty) {
                if (!e.title.toLowerCase().contains(currentSearchQuery) &&
                    !(e.vendorName
                            ?.toLowerCase()
                            .contains(currentSearchQuery) ??
                        false)) {
                  return false;
                }
              }

              return true;
            }).toList();

            filteredList.sort((a, b) {
              switch (_sortOption) {
                case ExpenseSortOption.dateAddedDesc:
                  return b.createdAt.compareTo(a.createdAt);
                case ExpenseSortOption.amountDesc:
                  return b.amount.compareTo(a.amount);
                case ExpenseSortOption.amountAsc:
                  return a.amount.compareTo(b.amount);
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

            return RefreshIndicator(
              onRefresh: () async => setState(() {}),
              color: colors.primary,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  // 1. Header (Hidden on Desktop because MainScreen has its own AppBar)
                  if (!isDesktop)
                    SliverToBoxAdapter(
                      child: Container(
                        padding: EdgeInsets.fromLTRB(
                            isDesktop ? 24 : 16, 40, isDesktop ? 24 : 16, 24),
                        // ✅ Removed the old flat white background/border. Keep it clean.
                        child: isDesktop
                            ? Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  _buildHeaderTitle(isDark),
                                  _buildHeaderActions(
                                      filteredList,
                                      _dateRange,
                                      branchFilter,
                                      branchIds,
                                      isDark,
                                      isDesktop),
                                ],
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _buildHeaderTitle(isDark),
                                  const SizedBox(height: 16),
                                  _buildHeaderActions(
                                      filteredList,
                                      _dateRange,
                                      branchFilter,
                                      branchIds,
                                      isDark,
                                      isDesktop),
                                ],
                              ),
                      ),
                    ),

                  // 2. Summary Cards
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                          isDesktop ? 24 : 16, 8, isDesktop ? 24 : 16, 24),
                      child: LayoutBuilder(builder: (context, constraints) {
                        final cardWidth = _responsiveTileWidth(
                          constraints.maxWidth,
                          minTileWidth: 260,
                          maxColumns: 4,
                          spacing: 16,
                        );
                        return Wrap(
                          spacing: 16,
                          runSpacing: 16,
                          children: [
                            _buildSummaryCard(
                              title: 'Total · $rangeLabel',
                              value: CurrencyFormatter.format(totalInRange),
                              width: cardWidth,
                              icon: Icons.account_balance_wallet_outlined,
                              color: colors.info,
                              trendText: trendText,
                              trendIsUp: trendIsUp,
                              isDark: isDark,
                              cardBg: cardBg,
                              glassBorder: glassBorder,
                              premiumShadow: premiumShadow,
                            ),
                            _buildSummaryCard(
                              title: 'Recurring · $rangeLabel',
                              value: CurrencyFormatter.format(recurringInRange),
                              width: cardWidth,
                              icon: Icons.sync,
                              color: colors.primary,
                              isDark: isDark,
                              cardBg: cardBg,
                              glassBorder: glassBorder,
                              premiumShadow: premiumShadow,
                            ),
                            _buildSummaryCard(
                              title: 'One-Time · $rangeLabel',
                              value: CurrencyFormatter.format(oneTimeInRange),
                              width: cardWidth,
                              icon: Icons.payments_outlined,
                              color: colors.success,
                              isDark: isDark,
                              cardBg: cardBg,
                              glassBorder: glassBorder,
                              premiumShadow: premiumShadow,
                            ),
                            _buildSummaryCard(
                              title: 'Due Soon',
                              value: '$dueSoonCount',
                              width: cardWidth,
                              icon: Icons.notification_important_outlined,
                              color: dueSoonCount > 0
                                  ? colors.danger
                                  : colors.success,
                              isDark: isDark,
                              isAlert: dueSoonCount > 0,
                              cardBg: cardBg,
                              glassBorder: glassBorder,
                              premiumShadow: premiumShadow,
                            ),
                          ],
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
                                // Search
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
                                    onChanged: (v) => setState(
                                        () => _searchQuery = v.toLowerCase()),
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
                            child: _buildEmptyState(
                                theme, _searchQuery.isNotEmpty),
                          )
                        : SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index) {
                                final expense = filteredList[index];
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: _buildExpenseCard(expense, isDark,
                                      cardBg, glassBorder, premiumShadow),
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

  IconData _getCatIcon(ExpenseCategory cat) {
    switch (cat) {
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
      case ExpenseCategory.delivery:
        return Icons.local_shipping_outlined;
      default:
        return Icons.receipt_long_outlined;
    }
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
    final colors = context.appColors;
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
    final budgets = Map<String, double>.from(service.categoryBudgets);

    bool isSaving = false;

    showDialog(
        context: context,
        builder: (context) {
          return StatefulBuilder(builder: (context, setState) {
            return AlertDialog(
              title: const Text('Set Category Budgets'),
              content: SizedBox(
                width: (MediaQuery.sizeOf(context).width - 48)
                    .clamp(280.0, 420.0)
                    .toDouble(),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: ExpenseCategory.values
                        .where((c) => c != ExpenseCategory.other)
                        .map((cat) {
                      final val = budgets[cat.name] ?? 0.0;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12.0),
                        child: Row(
                          children: [
                            Icon(_getCatIcon(cat),
                                size: 20, color: colors.primary),
                            const SizedBox(width: 12),
                            Expanded(
                                child: Text(
                                    '${cat.name[0].toUpperCase()}${cat.name.substring(1)}')),
                            SizedBox(
                              width: 120,
                              child: TextFormField(
                                initialValue:
                                    val > 0 ? val.toStringAsFixed(0) : '',
                                decoration: const InputDecoration(
                                  hintText: 'No budget',
                                  prefixText: 'QAR ',
                                  contentPadding: EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 8),
                                  isDense: true,
                                ),
                                keyboardType: TextInputType.number,
                                onChanged: (v) {
                                  budgets[cat.name] = double.tryParse(v) ?? 0.0;
                                },
                              ),
                            )
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
              actions: [
                TextButton(
                    onPressed: isSaving ? null : () => Navigator.pop(context),
                    child: const Text('Cancel')),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          setState(() => isSaving = true);
                          try {
                            await service.setBudgets(budgets,
                                budgetBranchScope: budgetBranchId);
                            if (context.mounted) Navigator.pop(context);
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Failed to save budgets: $e'),
                                  backgroundColor: colors.danger,
                                ),
                              );
                              setState(() => isSaving = false);
                            }
                          }
                        },
                  child: isSaving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save'),
                ),
              ],
            );
          });
        });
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
                child: Icon(_getCatIcon(category),
                    size: 16, color: colors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${category.name[0].toUpperCase()}${category.name.substring(1)}',
                  style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (budget > 0)
                Text('${(safePct * 100).toStringAsFixed(0)}%',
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
                Text('/ QAR ${budget.toStringAsFixed(0)}',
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

  Widget _buildExpenseCard(ExpenseModel expense, bool isDark, Color cardBg,
      Color glassBorder, List<BoxShadow> premiumShadow) {
    final colors = context.appColors;
    bool isOverdue = false;
    bool isDueSoon = false;
    final now = DateTime.now();

    final DateTime checkDate = expense.nextDueDate ?? expense.startDate;
    if (expense.status == ExpenseStatus.active) {
      if (checkDate.isBefore(DateTime(now.year, now.month, now.day))) {
        isOverdue = true;
      } else if (checkDate.isBefore(now.add(const Duration(days: 3)))) {
        isDueSoon = true;
      }
    }

    Color statusColor = colors.textMuted;
    if (isOverdue) {
      statusColor = colors.danger;
    } else if (isDueSoon) {
      statusColor = colors.warning;
    } else if (expense.status == ExpenseStatus.completed) {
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
            : (isDueSoon ? 'DUE SOON' : expense.status.name.toUpperCase()),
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
          statusBadge,
        ],
      );
    }

    Widget amountBlock({required bool alignEnd}) {
      return Column(
        crossAxisAlignment:
            alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Text(
            CurrencyFormatter.format(expense.amount),
            style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w900,
                fontSize: 20),
          ),
          const SizedBox(height: 6),
          if (expense.status == ExpenseStatus.active)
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
          if (expense.status == ExpenseStatus.active) ...[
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
      case ExpenseCategory.delivery:
        return Icons.local_shipping_outlined;
      default:
        return Icons.receipt_long_outlined;
    }
  }

  // ─── NEW PREMIUM UI HELPERS ──────────────────────────────────────────────

  // ✅ Clean, white, elevated Metric Card style
  Widget _buildSummaryCard({
    required String title,
    required String value,
    required double width,
    required IconData icon,
    required Color color,
    required bool isDark,
    required Color cardBg,
    required Color glassBorder,
    required List<BoxShadow> premiumShadow,
    bool isAlert = false,
    String? trendText,
    bool trendIsUp = true,
  }) {
    final colors = context.appColors;
    return Container(
      width: width,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isAlert
              ? colors.danger.withValues(alpha: 0.26)
              : color.withValues(alpha: 0.18),
          width: 1,
        ),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title.toUpperCase(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                  color: colors.textMuted,
                ),
              ),
              if (isAlert)
                Icon(Icons.error_outline, color: colors.danger, size: 20)
              else
                Icon(icon,
                    color: color.withValues(alpha: isDark ? 0.85 : 0.7),
                    size: 20),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            value,
            style: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w900,
              color: colors.textPrimary,
              letterSpacing: 0,
            ),
          ),
          if (trendText != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  trendIsUp ? Icons.trending_up : Icons.trending_down,
                  size: 14,
                  color: trendIsUp ? colors.danger : colors.success,
                ),
                const SizedBox(width: 6),
                Text(
                  trendText,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: trendIsUp ? colors.danger : colors.success,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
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
      const Color(0xFF14B8A6),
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
              sections: sortedEntries.asMap().entries.map((entry) {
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
                  'QAR ${(total / 1000).toStringAsFixed(1)}k',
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
      children: sortedEntries.take(5).toList().asMap().entries.map((entry) {
        final idx = entry.key;
        final data = entry.value;
        final pct = (data.value / total) * 100;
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
                  _capitalize(data.key),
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

    return Container(
      padding: const EdgeInsets.all(32),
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
                const SizedBox(width: 48),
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
              Text('/ QAR ${totalBudget.toStringAsFixed(0)}',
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
            Text(label,
                style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600)),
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
            hint: Text(hint, style: const TextStyle(fontSize: 14)),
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
              _selectedStatus = null;
            }),
            child: const Text('Reset All Filters'),
          ),
        ],
      ),
    );
  }

  Widget _buildSkeletonLoader(ThemeData theme, bool isDark, bool isDesktop) {
    return Padding(
      padding: EdgeInsets.all(isDesktop ? 24.0 : 16.0),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _skeletonBox(150, 30, isDark),
              _skeletonBox(100, 30, isDark),
            ],
          ),
          const SizedBox(height: 24),
          Row(
            children: List.generate(
                4,
                (i) => Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: _skeletonBox(double.infinity, 100, isDark),
                      ),
                    )),
          ),
          const SizedBox(height: 24),
          Expanded(
              child: _skeletonBox(double.infinity, double.infinity, isDark)),
        ],
      ),
    );
  }

  Widget _skeletonBox(double w, double h, bool isDark) {
    final colors = context.appColors;
    return Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(24),
      ),
    );
  }

  Widget _buildErrorState(ThemeData theme, dynamic error) {
    final colors = context.appColors;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.error_outline, size: 64, color: colors.danger),
          const SizedBox(height: 16),
          Text('Oops! Something went wrong',
              style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text('$error', style: TextStyle(color: colors.textMuted)),
          const SizedBox(height: 24),
          ElevatedButton(
              onPressed: () => setState(() {}), child: const Text('Try Again')),
        ],
      ),
    );
  }

  Future<void> _exportToPdf(List<ExpenseModel> expenses, DateTimeRange range,
      BranchFilterService filter, List<String> branchIds) async {
    final dateRangeStr =
        '${DateFormat('MMM dd').format(range.start)} - ${DateFormat('MMM dd').format(range.end)}';
    final branchName = filter.selectedBranchId == null
        ? 'All Branches'
        : filter.getBranchName(filter.selectedBranchId!);

    await ExpenseExportService.generatePdfReport(
      expenses: expenses,
      dateRangeStr: dateRangeStr,
      rangeStart: range.start,
      rangeEnd: range.end,
      branchName: branchName,
      branchIds: branchIds,
    );
  }

  Widget _buildHeaderTitle(bool isDark) {
    final colors = context.appColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Expenses',
          style: GoogleFonts.outfit(
            fontSize: 30,
            fontWeight: FontWeight.w900,
            letterSpacing: 0,
            color: colors.primary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Track and analyze your business expenditures.',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: colors.textMuted,
          ),
        ),
      ],
    );
  }

  Widget _buildHeaderActions(
      List<ExpenseModel> filteredList,
      DateTimeRange dateRange,
      BranchFilterService branchFilter,
      List<String> branchIds,
      bool isDark,
      bool isDesktop) {
    final colors = context.appColors;
    return Wrap(
      spacing: 12,
      runSpacing: 10,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (isDesktop)
          OutlinedButton.icon(
            onPressed: () =>
                _exportToPdf(filteredList, dateRange, branchFilter, branchIds),
            icon: const Icon(Icons.download, size: 18),
            label: const Text('Export Report',
                style: TextStyle(fontWeight: FontWeight.bold)),
            style: OutlinedButton.styleFrom(
              foregroundColor: colors.primary,
              side: BorderSide(color: colors.primary.withValues(alpha: 0.45)),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
        TextButton.icon(
          onPressed: _showBudgetConfigDialog,
          icon: const Icon(Icons.settings_outlined, size: 18),
          label: const Text('Budgets',
              style: TextStyle(fontWeight: FontWeight.bold)),
          style: TextButton.styleFrom(
            foregroundColor: colors.textSecondary,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          ),
        ),
        ElevatedButton.icon(
          onPressed: _showAddExpenseForm,
          icon: const Icon(Icons.add, size: 18),
          label: const Text('New Expense'),
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: colors.onPrimary,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle:
                const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          ),
        ),
      ],
    );
  }
}
