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
import '../../services/DashboardThemeService.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/currency_formatter.dart';
import '../../services/core/ScreenActionService.dart';
import '../../services/core/GlobalSearchService.dart';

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

  @override
  void initState() {
    super.initState();
    Future.microtask(() => context.read<ExpenseService>().fetchBudgets());
  }

  @override
  Future<void> _selectDateRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      initialDateRange: _dateRange,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: const Color(0xFF4A148C),
              onPrimary: Colors.white,
              onSurface: const Color(0xFF4A148C),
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
    final isDesktop = ResponsiveHelper.isDesktop(context);
    final themeService = context.watch<DashboardThemeService>();
    final isDark = themeService.isDarkMode;
    final theme = Theme.of(context);
    final actionService = context.watch<ScreenActionService>();
    final searchService = context.watch<GlobalSearchService>();
    final currentSearchQuery = searchService.query;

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

    // Removed duplicate definitions

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: StreamBuilder<List<ExpenseModel>>(
        stream: _expensesStream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
             return _buildSkeletonLoader(theme, isDark, isDesktop);
          }
          if (snapshot.hasError) {
             return _buildErrorState(theme, snapshot.error);
          }
          
          List<ExpenseModel> allExpenses = snapshot.data ?? [];
          // ... (Rest of the calculation logic remains the same for now)

          
          final now = DateTime.now();
          final dueThreshold = now.add(const Duration(days: 4));
          final rangeStart = _dateRange.start;
          final rangeEnd   = _dateRange.end;

          final currentMonthStart = DateTime(now.year, now.month, 1);
          final currentMonthEnd   = DateTime(now.year, now.month + 1, 0, 23, 59, 59);
          final bool isCurrentMonth =
              rangeStart.year  == currentMonthStart.year  &&
              rangeStart.month == currentMonthStart.month &&
              rangeStart.day   == currentMonthStart.day   &&
              rangeEnd.year    == currentMonthEnd.year    &&
              rangeEnd.month   == currentMonthEnd.month;

          final String rangeLabel = isCurrentMonth
              ? 'This Month'
              : '${DateFormat('MMM dd').format(rangeStart)} - ${DateFormat('MMM dd').format(rangeEnd)}';

          double totalInRange = 0;
          double recurringInRange = 0;
          double oneTimeInRange = 0;
          int dueSoonCount = 0;
          Map<String, double> spentPerCategory = {};

          bool _inRange(DateTime dt) => !dt.isBefore(rangeStart) && !dt.isAfter(rangeEnd);

          for (final e in allExpenses) {
            double amountToCount = 0;
            if (e.paymentHistory.isNotEmpty) {
              for (var p in e.paymentHistory) {
                if (_inRange(p.paidAt)) {
                  totalInRange += p.amount;
                  amountToCount += p.amount;
                  if (e.isRecurring) recurringInRange += p.amount;
                  else oneTimeInRange += p.amount;
                }
              }
            } else if (e.status != ExpenseStatus.cancelled && _inRange(e.startDate)) {
              amountToCount += e.amount;
              totalInRange += e.amount;
              if (e.isRecurring) recurringInRange += e.amount;
              else oneTimeInRange += e.amount;
            }

            if (amountToCount > 0) {
              spentPerCategory[e.category.name] = (spentPerCategory[e.category.name] ?? 0) + amountToCount;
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
          final prevEnd = rangeStart.subtract(const Duration(milliseconds: 1));
          
          double prevTotal = 0;
          bool _inPrevRange(DateTime dt) => !dt.isBefore(prevStart) && !dt.isAfter(prevEnd);
          
          for (final e in allExpenses) {
            if (e.paymentHistory.isNotEmpty) {
              for (var p in e.paymentHistory) {
                if (_inPrevRange(p.paidAt)) prevTotal += p.amount;
              }
            } else if (e.status != ExpenseStatus.cancelled && _inPrevRange(e.startDate)) {
              prevTotal += e.amount;
            }
          }

          String? trendText;
          bool trendIsUp = false;
          if (prevTotal > 0) {
            final pct = ((totalInRange - prevTotal) / prevTotal) * 100;
            trendIsUp = pct > 0;
            trendText = '${trendIsUp ? '▲' : '▼'} ${pct.abs().toStringAsFixed(1)}% vs prev';
          }

          // Apply UI Filters to list
          final filteredList = allExpenses.where((e) {
             if (_selectedCategory != null && e.category != _selectedCategory) return false;
             if (_selectedFrequency != null && e.frequency != _selectedFrequency) return false;
             if (_selectedStatus != null && e.status != _selectedStatus) return false;

             // ── Date-Range Filter ──────────────────────────────────────────────
             bool hasPaymentInRange = false;
             for (var p in e.paymentHistory) {
               if (!p.paidAt.isBefore(_dateRange.start) && !p.paidAt.isAfter(_dateRange.end)) {
                 hasPaymentInRange = true;
                 break;
               }
             }

             if (!hasPaymentInRange) {
               final dDate = e.nextDueDate ?? e.startDate;
               
               // Always show overdue active expenses so they are not forgotten when viewing
               // the current expenses list. This avoids confusion when the "Due Soon" card 
               // shows a count but the list is empty because the item was due last month.
               final bool isOverdue = e.status == ExpenseStatus.active && 
                                      e.nextDueDate != null && 
                                      e.nextDueDate!.isBefore(DateTime.now());

               if (!isOverdue && (dDate.isBefore(_dateRange.start) || dDate.isAfter(_dateRange.end))) {
                 return false;
               }
             }

             if (currentSearchQuery.isNotEmpty) {
               if (!e.title.toLowerCase().contains(currentSearchQuery) &&
                   !(e.vendorName?.toLowerCase().contains(currentSearchQuery) ?? false)) {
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
            color: const Color(0xFF4A148C),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                // 1. App Bar
                // 1. Header (Hidden on Desktop because MainScreen has its own AppBar)
                if (!isDesktop)
                  SliverToBoxAdapter(
                    child: Container(
                      padding: EdgeInsets.fromLTRB(isDesktop ? 24 : 16, 40, isDesktop ? 24 : 16, 24),
                      decoration: BoxDecoration(
                        color: theme.cardColor,
                        border: Border(bottom: BorderSide(color: theme.dividerColor)),
                      ),
                      child: isDesktop 
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              _buildHeaderTitle(isDark),
                              _buildHeaderActions(filteredList, _dateRange, branchFilter, branchIds, isDark, isDesktop),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildHeaderTitle(isDark),
                              const SizedBox(height: 16),
                              _buildHeaderActions(filteredList, _dateRange, branchFilter, branchIds, isDark, isDesktop),
                            ],
                          ),
                    ),
                  ),

                // 2. Summary Cards
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(isDesktop ? 24 : 16, 8, isDesktop ? 24 : 16, 24),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final isMobile = constraints.maxWidth < 600;
                        final cardWidth = isMobile ? constraints.maxWidth : (constraints.maxWidth - 48) / 4;
                        return Wrap(
                          spacing: 16,
                          runSpacing: 16,
                          children: [
                            _buildSummaryCard(
                              title: 'Total · $rangeLabel',
                              value: CurrencyFormatter.format(totalInRange),
                              width: cardWidth,
                              icon: Icons.account_balance_wallet_outlined,
                              color: Colors.blue,
                              trendText: trendText,
                              trendIsUp: trendIsUp,
                              isDark: isDark,
                            ),
                            _buildSummaryCard(
                              title: 'Recurring · $rangeLabel',
                              value: CurrencyFormatter.format(recurringInRange),
                              width: cardWidth,
                              icon: Icons.sync,
                              color: const Color(0xFF4A148C),
                              isDark: isDark,
                            ),
                            _buildSummaryCard(
                              title: 'One-Time · $rangeLabel',
                              value: CurrencyFormatter.format(oneTimeInRange),
                              width: cardWidth,
                              icon: Icons.payments_outlined,
                              color: Colors.teal,
                              isDark: isDark,
                            ),
                            _buildSummaryCard(
                              title: 'Due Soon',
                              value: '$dueSoonCount',
                              width: cardWidth,
                              icon: Icons.notification_important_outlined,
                              color: dueSoonCount > 0 ? Colors.red : Colors.green,
                              isDark: isDark,
                              isAlert: dueSoonCount > 0,
                            ),
                          ],
                        );
                      }
                    ),
                  ),
                ),

                // 3. Analytics Section (Charts & Budgets)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: isDesktop ? 24 : 16),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final isMobile = constraints.maxWidth < 900;
                        final budgets = context.watch<ExpenseService>().categoryBudgets;
                        final categoriesWithBudget = ExpenseCategory.values.where((c) => budgets.containsKey(c.name) && budgets[c.name]! > 0).toList();
                        
                        if (spentPerCategory.isEmpty && categoriesWithBudget.isEmpty) return const SizedBox.shrink();

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!isMobile)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (spentPerCategory.isNotEmpty)
                                    SizedBox(
                                      width: 320,
                                      child: _buildCategoryChart(spentPerCategory, isDark),
                                    ),
                                  if (spentPerCategory.isNotEmpty && categoriesWithBudget.isNotEmpty)
                                    const SizedBox(width: 24),
                                  if (categoriesWithBudget.isNotEmpty)
                                    Expanded(
                                      child: _buildBudgetGrid(categoriesWithBudget, budgets, spentPerCategory, constraints.maxWidth - 344),
                                    ),
                                ],
                              )
                            else ...[
                              if (spentPerCategory.isNotEmpty)
                                _buildCategoryChart(spentPerCategory, isDark),
                              if (spentPerCategory.isNotEmpty && categoriesWithBudget.isNotEmpty)
                                const SizedBox(height: 24),
                              if (categoriesWithBudget.isNotEmpty)
                                _buildBudgetGrid(categoriesWithBudget, budgets, spentPerCategory, constraints.maxWidth),
                            ],
                            const SizedBox(height: 32),
                          ],
                        );
                      }
                    ),
                  ),
                ),

                // 4. Filter Bar (Non-pinned for now to avoid SliverGeometry height errors)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: isDesktop ? 24 : 16, vertical: 8),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.cardColor,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(isDark ? 0.2 : 0.05),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          )
                        ],
                        border: Border.all(color: theme.dividerColor),
                      ),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // Search
                          SizedBox(
                            width: isDesktop ? 240 : double.infinity,
                            child: TextField(
                              controller: _searchController,
                              decoration: InputDecoration(
                                hintText: 'Search expenses...',
                                prefixIcon: const Icon(Icons.search, size: 18),
                                isDense: true,
                                filled: true,
                                fillColor: isDark ? Colors.grey[900] : Colors.grey[50],
                                contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 12),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                              onChanged: (v) => setState(() => _searchQuery = v.toLowerCase()),
                            ),
                          ),
                          
                          // Date Range
                          _buildFilterChip(
                            icon: Icons.date_range,
                            label: '${DateFormat('MMM dd').format(_dateRange.start)} - ${DateFormat('MMM dd').format(_dateRange.end)}',
                            onPressed: _selectDateRange,
                            isDark: isDark,
                            theme: theme,
                          ),
                          
                          // Category
                          _buildModernDropdown<ExpenseCategory?>(
                            value: _selectedCategory,
                            hint: 'Category',
                            items: [
                              const DropdownMenuItem(value: null, child: Text('All Categories')),
                              ...ExpenseCategory.values.map((e) => DropdownMenuItem(value: e, child: Text(_capitalize(e.name)))),
                            ],
                            onChanged: (v) => setState(() => _selectedCategory = v),
                            isDark: isDark,
                            theme: theme,
                          ),

                           // Status
                          _buildModernDropdown<ExpenseStatus?>(
                            value: _selectedStatus,
                            hint: 'Status',
                            items: [
                              const DropdownMenuItem(value: null, child: Text('All Statuses')),
                              ...ExpenseStatus.values.map((e) => DropdownMenuItem(value: e, child: Text(_capitalize(e.name)))),
                            ],
                            onChanged: (v) => setState(() => _selectedStatus = v),
                            isDark: isDark,
                            theme: theme,
                          ),
                          
                          // Sort
                          _buildModernSortDropdown(isDark, theme),
                        ],
                      ),
                    ),
                  ),
                ),


                // 5. Expense List
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(isDesktop ? 24 : 16, 16, isDesktop ? 24 : 16, 40),
                  sliver: filteredList.isEmpty 
                    ? SliverFillRemaining(
                        hasScrollBody: false,
                        child: _buildEmptyState(theme, _searchQuery.isNotEmpty),
                      )
                    : SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final expense = filteredList[index];
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: _buildExpenseCard(expense),
                            );
                          },
                          childCount: filteredList.length,
                        ),
                      ),
                ),
              ],
            ),
          );

        }
      ),
    );
  }

  IconData _getCatIcon(ExpenseCategory cat) {
    switch(cat) {
      case ExpenseCategory.rent: return Icons.home_work_outlined;
      case ExpenseCategory.utilities: return Icons.bolt_outlined;
      case ExpenseCategory.salaries: return Icons.people_outline;
      case ExpenseCategory.maintenance: return Icons.build_outlined;
      case ExpenseCategory.marketing: return Icons.campaign_outlined;
      case ExpenseCategory.supplies: return Icons.inventory_2_outlined;
      case ExpenseCategory.delivery: return Icons.local_shipping_outlined;
      default: return Icons.receipt_long_outlined;
    }
  }

  void _showBudgetConfigDialog() {
    final service = context.read<ExpenseService>();
    final budgets = Map<String, double>.from(service.categoryBudgets);
    
    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: const Text('Set Category Budgets'),
              content: SizedBox(
                width: 400,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: ExpenseCategory.values.where((c) => c != ExpenseCategory.other).map((cat) {
                      final val = budgets[cat.name] ?? 0.0;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12.0),
                        child: Row(
                          children: [
                            Icon(_getCatIcon(cat), size: 20, color: const Color(0xFF4A148C)),
                            const SizedBox(width: 12),
                            Expanded(child: Text('${cat.name[0].toUpperCase()}${cat.name.substring(1)}')),
                            SizedBox(
                              width: 120,
                              child: TextFormField(
                                initialValue: val > 0 ? val.toStringAsFixed(0) : '',
                                decoration: const InputDecoration(
                                  hintText: 'No budget',
                                  prefixText: 'QAR ',
                                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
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
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
                ElevatedButton(
                  onPressed: () async {
                    await service.setBudgets(budgets);
                    if (context.mounted) Navigator.pop(context);
                  },
                  child: const Text('Save'),
                ),
              ],
            );
          }
        );
      }
    );
  }

  Widget _buildBudgetProgressCard({
    required ExpenseCategory category,
    required double spent,
    required double budget,
    required double width,
  }) {
    final theme = Theme.of(context);
    final isDark = context.watch<DashboardThemeService>().isDarkMode;
    final pct = budget > 0 ? (spent / budget) : 0.0;
    final isOver = spent > budget && budget > 0;
    
    return Container(
      width: width,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: isOver ? Colors.red.withOpacity(0.5) : theme.dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_getCatIcon(category), size: 16, color: isDark ? const Color(0xFFB39DDB) : const Color(0xFF4A148C)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${category.name[0].toUpperCase()}${category.name.substring(1)}',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                ),
              ),
              if (budget > 0)
                Text('${(pct * 100).toStringAsFixed(0)}%', style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.bold, color: isOver ? Colors.red : theme.textTheme.bodySmall?.color
                )),
            ],
          ),
          const SizedBox(height: 12),
          if (budget > 0) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: pct.clamp(0.0, 1.0),
                backgroundColor: isDark ? Colors.grey[800] : Colors.grey[200],
                valueColor: AlwaysStoppedAnimation<Color>(isOver ? Colors.red : const Color(0xFF4A148C)),
                minHeight: 6,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(CurrencyFormatter.format(spent), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                Text('/ QAR ${budget.toStringAsFixed(0)}', style: TextStyle(color: theme.hintColor, fontSize: 12)),
              ],
            ),
          ] else ...[
            Text(CurrencyFormatter.format(spent), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            Text('No budget set', style: TextStyle(color: theme.hintColor, fontSize: 11)),
          ]
        ],
      ),
    );
  }



  Widget _buildExpenseCard(ExpenseModel expense) {
    bool isOverdue = false;
    bool isDueSoon = false;
    final now = DateTime.now();

    if (expense.status == ExpenseStatus.active && expense.nextDueDate != null) {
      if (expense.nextDueDate!.isBefore(DateTime(now.year, now.month, now.day))) {
        isOverdue = true;
      } else if (expense.nextDueDate!.isBefore(now.add(const Duration(days: 3)))) {
        isDueSoon = true;
      }
    }

    final isDark = context.watch<DashboardThemeService>().isDarkMode;
    final theme = Theme.of(context);
    final primary = const Color(0xFF4A148C);

    Color statusColor = Colors.grey;
    if (isOverdue) statusColor = Colors.red;
    else if (isDueSoon) statusColor = Colors.orange;
    else if (expense.status == ExpenseStatus.completed) statusColor = Colors.teal;
    else if (expense.status == ExpenseStatus.active) statusColor = Colors.blue;

    return Container(
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: (isOverdue || isDueSoon) ? statusColor.withOpacity(0.5) : theme.dividerColor,
          width: (isOverdue || isDueSoon) ? 2 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.2 : 0.03),
            blurRadius: 10,
            offset: const Offset(0, 4),
          )
        ],
      ),
      child: InkWell(
        onTap: () => _showDetailSheet(expense),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Row(
            children: [
              // Left: Category Icon
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(_getCategoryIcon(expense.category), color: statusColor, size: 24),
              ),
              const SizedBox(width: 16),
              
              // Middle: Title & Meta
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      expense.title,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          _capitalize(expense.category.name),
                          style: TextStyle(color: theme.hintColor, fontSize: 12, fontWeight: FontWeight.w500),
                        ),
                        if (expense.vendorName != null && expense.vendorName!.isNotEmpty) ...[
                          Text(' • ', style: TextStyle(color: theme.hintColor)),
                          Expanded(
                            child: Text(
                              expense.vendorName!,
                              style: TextStyle(color: theme.hintColor, fontSize: 12),
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ]
                      ],
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        isOverdue ? 'OVERDUE' : (isDueSoon ? 'DUE SOON' : expense.status.name.toUpperCase()),
                        style: TextStyle(color: statusColor, fontSize: 9, fontWeight: FontWeight.w900, letterSpacing: 0.5),
                      ),
                    ),
                  ],
                ),
              ),
              
              // Right: Amount & Date
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    CurrencyFormatter.format(expense.amount),
                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
                  ),
                  const SizedBox(height: 4),
                  if (expense.nextDueDate != null && expense.status == ExpenseStatus.active)
                    Text(
                      'Due ${DateFormat('MMM dd').format(expense.nextDueDate!)}',
                      style: TextStyle(
                        color: isOverdue ? Colors.red : theme.hintColor,
                        fontSize: 12,
                        fontWeight: isOverdue ? FontWeight.bold : FontWeight.normal,
                      ),
                    )
                  else if (expense.lastPaidDate != null)
                    Text(
                      'Paid ${DateFormat('MMM dd').format(expense.lastPaidDate!)}',
                      style: TextStyle(color: theme.hintColor, fontSize: 12),
                    ),
                  const SizedBox(height: 8),
                  if (expense.status == ExpenseStatus.active)
                    SizedBox(
                      height: 28,
                      child: ElevatedButton(
                        onPressed: () => _showPaymentDialog(expense),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF4A148C),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                        child: const Text('PAY'),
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

  String _capitalize(String value) => value.isNotEmpty ? '${value[0].toUpperCase()}${value.substring(1)}' : '';

  IconData _getCategoryIcon(ExpenseCategory category) {
    switch(category) {
      case ExpenseCategory.rent: return Icons.home_work_outlined;
      case ExpenseCategory.utilities: return Icons.bolt_outlined;
      case ExpenseCategory.salaries: return Icons.people_outline;
      case ExpenseCategory.maintenance: return Icons.build_outlined;
      case ExpenseCategory.marketing: return Icons.campaign_outlined;
      case ExpenseCategory.supplies: return Icons.inventory_2_outlined;
      case ExpenseCategory.delivery: return Icons.local_shipping_outlined;
      default: return Icons.receipt_long_outlined;
    }
  }

  // ─── NEW PREMIUM UI HELPERS ──────────────────────────────────────────────

  Widget _buildSummaryCard({
    required String title,
    required String value,
    required double width,
    required IconData icon,
    required Color color,
    required bool isDark,
    bool isAlert = false,
    String? trendText,
    bool trendIsUp = true,
  }) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: isDark ? color.withOpacity(0.12) : color.withOpacity(0.06),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: color.withOpacity(isDark ? 0.3 : 0.15),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: isDark ? color.withOpacity(0.8) : color, size: 20),
              ),
              if (isAlert)
                const Icon(Icons.error_outline, color: Colors.red, size: 20),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white70 : Colors.black54,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w900,
              color: isDark ? Colors.white : Colors.black87,
            ),
          ),
          if (trendText != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  trendIsUp ? Icons.trending_up : Icons.trending_down,
                  size: 14,
                  color: trendIsUp ? Colors.redAccent : Colors.greenAccent,
                ),
                const SizedBox(width: 4),
                Text(
                  trendText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: trendIsUp ? Colors.redAccent : Colors.greenAccent,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCategoryChart(Map<String, double> spentPerCategory, bool isDark) {
    if (spentPerCategory.isEmpty) return const SizedBox.shrink();
    
    final sortedEntries = spentPerCategory.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final total = spentPerCategory.values.isEmpty ? 0.0 : spentPerCategory.values.reduce((a, b) => a + b);

    
    final colors = [
      const Color(0xFF4A148C), Colors.blue, Colors.teal, Colors.amber, 
      Colors.orange, Colors.pink, Colors.indigo,
    ];

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isDark ? 0.2 : 0.04),
            blurRadius: 20,
            offset: const Offset(0, 8),
          )
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Top Categories', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 24),
          SizedBox(
            height: 180,
            child: Stack(
              children: [
                PieChart(
                  PieChartData(
                    sectionsSpace: 4,
                    centerSpaceRadius: 50,
                    sections: sortedEntries.asMap().entries.map((entry) {
                      final idx = entry.key;
                      final data = entry.value;
                      return PieChartSectionData(
                        color: colors[idx % colors.length],
                        value: data.value,
                        radius: 30,
                        title: '',
                      );
                    }).toList(),
                  ),
                ),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Total Spent', style: TextStyle(fontSize: 10, color: Theme.of(context).hintColor)),
                      Text(
                        'QAR ${(total/1000).toStringAsFixed(1)}k',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          ...sortedEntries.take(3).toList().asMap().entries.map((entry) {
            final idx = entry.key;
            final data = entry.value;
            final pct = (data.value / total) * 100;
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Container(
                    width: 8, height: 8,
                    decoration: BoxDecoration(color: colors[idx % colors.length], shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _capitalize(data.key),
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                  ),
                  Text(
                    '${pct.toStringAsFixed(1)}%',
                    style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildBudgetGrid(List<ExpenseCategory> categories, Map<String, double> budgets, Map<String, double> spent, double width) {
    return Wrap(
      spacing: 16,
      runSpacing: 16,
      children: categories.map((cat) {
        final itemWidth = (width - 16) / 2;
        return _buildBudgetProgressCard(
          category: cat,
          spent: spent[cat.name] ?? 0.0,
          budget: budgets[cat.name] ?? 0.0,
          width: itemWidth > 150 ? itemWidth : width,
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
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isDark ? Colors.grey[900] : Colors.grey[50],
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: const Color(0xFF4A148C)),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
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
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: isDark ? Colors.grey[900] : Colors.grey[50],
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: value != null ? const Color(0xFF4A148C).withOpacity(0.5) : theme.dividerColor),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          hint: Text(hint, style: const TextStyle(fontSize: 13)),
          items: items,
          onChanged: onChanged,
          dropdownColor: theme.cardColor,
          style: TextStyle(fontSize: 13, color: theme.textTheme.bodyLarge?.color),
          icon: const Icon(Icons.keyboard_arrow_down, size: 18),
        ),
      ),
    );
  }

  Widget _buildModernSortDropdown(bool isDark, ThemeData theme) {
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: _sortOption != ExpenseSortOption.dateAddedDesc ? const Color(0xFF4A148C).withOpacity(0.1) : (isDark ? Colors.grey[900] : Colors.grey[50]),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _sortOption != ExpenseSortOption.dateAddedDesc ? const Color(0xFF4A148C).withOpacity(0.5) : theme.dividerColor),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<ExpenseSortOption>(
          value: _sortOption,
          items: ExpenseSortOption.values.map((opt) => DropdownMenuItem(value: opt, child: Text(_getSortLabel(opt)))).toList(),
          onChanged: (v) => setState(() => _sortOption = v!),
          dropdownColor: theme.cardColor,
          icon: const Icon(Icons.sort, size: 18, color: const Color(0xFF4A148C)),
          style: TextStyle(fontSize: 13, color: theme.textTheme.bodyLarge?.color),
        ),
      ),
    );
  }

  String _getSortLabel(ExpenseSortOption opt) {
    switch (opt) {
      case ExpenseSortOption.dateAddedDesc: return 'Sort: Newest';
      case ExpenseSortOption.amountDesc:    return 'Sort: Amount ↓';
      case ExpenseSortOption.amountAsc:     return 'Sort: Amount ↑';
      case ExpenseSortOption.dueDateAsc:    return 'Sort: Due Date';
      case ExpenseSortOption.categoryAsc:   return 'Sort: Category';
      case ExpenseSortOption.statusAsc:     return 'Sort: Status';
    }
  }

  Widget _buildEmptyState(ThemeData theme, bool isSearch) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(isSearch ? Icons.search_off : Icons.receipt_long, size: 80, color: theme.hintColor.withOpacity(0.2)),
          const SizedBox(height: 24),
          Text(
            isSearch ? 'No matches found' : 'No expenses recorded',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            'Try adjusting your filters or search terms.',
            style: TextStyle(color: theme.hintColor),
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
            children: List.generate(4, (i) => Expanded(
              child: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: _skeletonBox(double.infinity, 100, isDark),
              ),
            )),
          ),
          const SizedBox(height: 24),
          Expanded(child: _skeletonBox(double.infinity, double.infinity, isDark)),
        ],
      ),
    );
  }

  Widget _skeletonBox(double w, double h, bool isDark) {
    return Container(
      width: w, height: h,
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withOpacity(0.05) : Colors.grey[200],
        borderRadius: BorderRadius.circular(12),
      ),
    );
  }

  Widget _buildErrorState(ThemeData theme, dynamic error) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline, size: 64, color: Colors.redAccent),
          const SizedBox(height: 16),
          const Text('Oops! Something went wrong', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text('$error', style: TextStyle(color: theme.hintColor)),
          const SizedBox(height: 24),
          ElevatedButton(onPressed: () => setState(() {}), child: const Text('Try Again')),
        ],
      ),
    );
  }

  Future<void> _exportToPdf(List<ExpenseModel> expenses, DateTimeRange range, BranchFilterService filter, List<String> branchIds) async {
    final dateRangeStr = '${DateFormat('MMM dd').format(range.start)} - ${DateFormat('MMM dd').format(range.end)}';
    final branchName = filter.selectedBranchId == null ? 'All Branches' : filter.getBranchName(filter.selectedBranchId!);
    
    await ExpenseExportService.generatePdfReport(
      expenses: expenses,
      dateRangeStr: dateRangeStr,
      branchName: branchName,
      branchIds: branchIds,
    );
  }
  Widget _buildHeaderTitle(bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Expenses',
          style: GoogleFonts.outfit(
            fontSize: 30,
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : const Color(0xFF4A148C),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Track and analyze your business expenditures.',
          style: TextStyle(
            fontSize: 14,
            color: (isDark ? Colors.white : Colors.black).withOpacity(0.6),
          ),
        ),
      ],
    );
  }

  Widget _buildHeaderActions(
    List<ExpenseModel> filteredList, 
    DateTimeRange _dateRange, 
    BranchFilterService branchFilter, 
    List<String> branchIds,
    bool isDark,
    bool isDesktop
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isDesktop)
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: OutlinedButton.icon(
              onPressed: () => _exportToPdf(filteredList, _dateRange, branchFilter, branchIds),
              icon: const Icon(Icons.download, size: 18),
              label: const Text('Export Report'),
              style: OutlinedButton.styleFrom(
                foregroundColor: isDark ? const Color(0xFFB39DDB) : const Color(0xFF4A148C),
                side: BorderSide(color: const Color(0xFF4A148C).withOpacity(0.5)),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextButton.icon(
            onPressed: _showBudgetConfigDialog,
            icon: const Icon(Icons.settings_outlined, size: 18),
            label: const Text('Budgets'),
            style: TextButton.styleFrom(
              foregroundColor: isDark ? Colors.white70 : Colors.grey[800],
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
        ),
        ElevatedButton.icon(
          onPressed: _showAddExpenseForm,
          icon: const Icon(Icons.add),
          label: const Text('New Expense'),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF4A148C),
            foregroundColor: Colors.white,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ],
    );
  }
}

class _SliverFilterHeaderDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;
  _SliverFilterHeaderDelegate({required this.child});

  @override
  double get minExtent => 90.0;
  @override
  double get maxExtent => 90.0;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return child;
  }

  @override
  bool shouldRebuild(covariant _SliverFilterHeaderDelegate oldDelegate) => true;
}

