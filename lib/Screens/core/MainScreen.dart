import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../providers/kiosk_mode_provider.dart';
import '../../main.dart';
import '../dashboard/DashboardScreen.dart';
import '../../Widgets/ExportReportDialog.dart';
import '../inventory/InventoryDashboardScreen.dart';
import '../orders/OrdersScreen.dart';
import '../purchases/PurchaseOrdersScreen.dart';
import '../orders/RidersScreen.dart';
import '../orders/ManualAssignmentScreen.dart';
import '../purchases/SuppliersScreen.dart';
import '../settings/SettingsScreen.dart';
import '../operations/RestaurantTimingScreen.dart';
import '../large/RestaurantTimingScreenLarge.dart';
import '../../utils/responsive_helper.dart';
import '../pos/PosScreen.dart';
import '../pos/KitchenDisplayScreen.dart';
import '../../Widgets/MyTimeClockWidget.dart';
import '../../Widgets/ai/ask_qore_chat_sheet.dart';
import '../expenses/ExpensesScreen.dart';
import '../../Widgets/Authorization.dart';
import '../../Widgets/order_cancellation_request_listener.dart';
import '../../Widgets/manual_assignment_reminder_listener.dart';
import '../../Widgets/AppNotificationBell.dart';
import '../../Widgets/SafeNetworkAvatar.dart';
import '../../Widgets/profile_editor_dialog.dart';
import '../inventory/CentralKitchenScreen.dart';
import '../../services/inventory/ck_alert_service.dart';
import '../../services/staff/attendance_config_service.dart';
import '../../services/staff/attendance_auto_absent_service.dart';
import '../../services/staff/payroll_config_service.dart';
import '../attendance/AttendanceScreen.dart';
import '../management/StaffManagementScreen.dart';
import '../payroll/PayrollScreen.dart';
import '../large/analytics_screen_large.dart';
import '../large/promotions_screen_large.dart';
import '../large/customer_outreach_screen_large.dart';
import '../mobile/mobile_customer_outreach_screen.dart';
import '../mobile/mobile_promotions_hub_screen.dart';
import '../mobile/mobile_reports_screen.dart';
import '../dev/app_control_panel_screen.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/critical_modal_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../Widgets/aggregator_store_status_dropdown.dart';
import '../../Widgets/HelpCenterDialog.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/app_config_service.dart';
import '../../services/core/industry_context_service.dart';
import '../../utils/industry_context_extension.dart';
import '../inventory/bulk_upload_studio.dart';
import '../../services/inventory/bulk_import_service.dart';
import '../../Models/industry_model.dart';

// ── NEW: Helper class for Submenus ──
class SidebarSection {
  final String title;
  final Widget icon;
  final List<AppTab> tabs;
  SidebarSection(this.title, this.icon, this.tabs);
}

class _MobileNavEntry {
  const _MobileNavEntry({
    required this.tab,
    required this.index,
    required this.item,
  });

  final AppTab tab;
  final int index;
  final BottomNavigationBarItem item;
}

class _MobileOverflowAction {
  const _MobileOverflowAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.danger = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool danger;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {

  bool _isKioskUser(List<AppTab> visibleTabs) {
    if (visibleTabs.isEmpty) return false;
    return visibleTabs.every((tab) => tab == AppTab.pos || tab == AppTab.kitchenDisplay);
  }

  bool get _currentTabIsPosOrKds {
    if (_currentIndex < 0 || _currentIndex >= _visibleTabs.length) return false;
    final currentTab = _visibleTabs[_currentIndex];
    return currentTab == AppTab.pos || currentTab == AppTab.kitchenDisplay;
  }

  bool get _currentTabIsInventory {
    if (_currentIndex < 0 || _currentIndex >= _visibleTabs.length) return false;
    return _visibleTabs[_currentIndex] == AppTab.inventory;
  }

  bool _subscriptionBannerDismissed = false;
  bool _lastLicenseAlertWasExpired = false;
  int _currentIndex = 0;
  List<Widget> _screens = [];
  List<BottomNavigationBarItem> _navItems = [];
  Map<AppTab, AppScreen> _allScreens = {};
  bool _showDashboardReturn = false;

  bool _isRestaurantStatusInitialized = false;
  bool _isBuildingNavItems = false;
  bool _allScreensRebuilt = false;
  String? _lastKnownBranchId;
  IndustryType? _lastKnownIndustry;
  bool _isSidebarCollapsed = false;
  bool _didInitCompactSidebar = false;
  String _lastKnownPermissions = '';
  String _lastBadgeScopeKey = '';
  String _lastCkScopeKey = '';
  String _lastAutoAbsentScopeKey = '';
  String _lastHrConfigScopeKey = '';
  String _lastStatusScopeKey = '';
  String _lastLayoutMode = '';
  bool _operationalListenerSyncScheduled = false;
  List<AppTab> _visibleTabs = const [];

  // CK alert popup subscription
  StreamSubscription<CKAlert>? _ckAlertSub;
  StreamSubscription<bool>? _closingPopupSub;
  bool _isCKDialogOpen = false;

  RestaurantStatusService? _restaurantStatusService;
  CKAlertService? _ckAlertService;
  AttendanceAutoAbsentService? _attendanceAutoAbsentService;
  AttendanceConfigService? _attendanceConfigService;
  PayrollConfigService? _payrollConfigService;
  BadgeCountProvider? _badgeCountProvider;
  CriticalModalService? _criticalModalService;
  bool _closingWarningDeferred = false;
  final Set<String> _deferredCkAlertIds = <String>{};

  // ── Large Workspace App Bar Horizontal Scroll Controller ──
  final ScrollController _largeAppBarScrollController = ScrollController();

  // ── Draggable AI Button position ──
  final double _fabX =
      -1; // -1 means uninitialized; will be placed on first build
  final double _fabY = -1;
  final double _pointerOffsetDx = 0;
  final double _pointerOffsetDy = 0;

  // ── State for expanded submenus (persisted across tab switches) ──
  static final Set<String> _persistedExpandedMenuSections = {};
  Set<String> get _expandedMenuSections => _persistedExpandedMenuSections;

  // ── NEW: Define the hierarchical layout ──
  List<dynamic> get _menuLayout {
    final industryCtx = context.watch<IndustryContextService>();
    final industry = industryCtx.currentIndustry;
    final strings = industryCtx.strings;
    
    return [
      AppTab.dashboard,
      AppTab.pos,
      AppTab.orders,
      if (industry.supportsDelivery)
        SidebarSection('Delivery', const Icon(Icons.two_wheeler),
            [AppTab.riders, AppTab.manualAssignment]),
      SidebarSection(strings.kds, industry.isFood ? const Icon(Icons.soup_kitchen) : const Icon(Icons.display_settings),
          [AppTab.kitchenDisplay, if (industry.isFood) AppTab.centralKitchen]),
      SidebarSection('${strings.stock} & Supply', const Icon(Icons.inventory_2),
          [AppTab.inventory, AppTab.purchases, AppTab.suppliers]),
      SidebarSection('Finance', const Icon(Icons.account_balance_wallet), [AppTab.expenses]),
      SidebarSection('Promotions', const Icon(Icons.campaign_outlined),
          [AppTab.promotions, AppTab.customerOutreach]),
      SidebarSection('Reports', const Icon(Icons.query_stats_rounded), [
        AppTab.reportSales,
        AppTab.reportFinance,
        AppTab.reportOperations,
      ]),
      SidebarSection('Human Resources', const Icon(Icons.people_alt_outlined),
          [AppTab.staffManagement, AppTab.attendance, AppTab.payroll]),
    ];
  }

  BranchFilterService get branchFilter =>
      Provider.of<BranchFilterService>(context, listen: false);
  UserScopeService get userScope =>
      Provider.of<UserScopeService>(context, listen: false);

  int _indexForTab(AppTab tab) {
    final screen = _allScreens[tab]?.screen;
    if (screen == null) return -1;
    return _screens.indexOf(screen);
  }

  void _navigateToTab(
    AppTab tab, {
    bool rememberDashboardReturn = false,
  }) {
    final currentScope = context.read<UserScopeService>();
    if (!_canAccessTab(tab, currentScope)) {
      _showFeatureUnavailableNotice(tab);
      return;
    }
    final index = _indexForTab(tab);
    if (index < 0) {
      _showFeatureUnavailableNotice(tab);
      return;
    }
    final nextTabIsKiosk = tab == AppTab.pos || tab == AppTab.kitchenDisplay;
    if (!nextTabIsKiosk) {
      context.read<KioskModeProvider>().setFullscreen(false);
    }
    context.read<GlobalSearchService>().clearQuery();
    setState(() {
      _currentIndex = index;
      if (ResponsiveHelper.isCompactWithinLarge(context) && nextTabIsKiosk) {
        _isSidebarCollapsed = true;
      }
      _showDashboardReturn = rememberDashboardReturn && tab != AppTab.dashboard;
    });
  }

  void _showFeatureUnavailableNotice(AppTab tab) {
    if (!mounted) return;
    final label = _tabLabel(tab);
    context.read<AppFeatureService>().recordDiagnostic(
          'Blocked unavailable tab navigation',
          level: 'warning',
          details: label,
        );
    showAppErrorDialog(
      context,
      Exception('$label is not available for this account or plan.'),
      title: 'Notice',
    );
  }

  void _showRequirementUnavailableNotice(
    FeatureAccessRequirement requirement,
  ) {
    if (!mounted) return;
    context.read<AppFeatureService>().recordDiagnostic(
          'Blocked disabled feature action',
          level: 'warning',
          details: requirement.label,
        );
    showAppErrorDialog(
      context,
      Exception(FeatureAccessMatrix.unavailableMessage(requirement)),
      title: 'Notice',
    );
  }

  String _tabLabel(AppTab tab) {
    if (tab == AppTab.devControlPanel) {
      final isSales = userScope.role == 'sales' || userScope.role == 'sales_agent';
      return isSales ? 'Client Onboarding' : 'App Control';
    }
    final label = _allScreens[tab]?.navItem.label;
    if (label != null && label.trim().isNotEmpty) return label.trim();
    return tab.name.replaceAllMapped(
      RegExp(r'([A-Z])'),
      (match) => ' ${match.group(1)}',
    );
  }

  bool _featureRequirementAllows(FeatureAccessRequirement requirement) {
    final features = context.read<AppFeatureService>();
    return requirement.allows(features, isDevAdmin: false);
  }

  bool _guardFeatureRequirement(FeatureAccessRequirement requirement) {
    if (_featureRequirementAllows(requirement)) return true;
    _showRequirementUnavailableNotice(requirement);
    return false;
  }

  void _triggerScreenAction(ScreenAction action) {
    final requirement = FeatureAccessMatrix.requirementForScreenAction(action);
    if (!_guardFeatureRequirement(requirement)) return;
    context.read<ScreenActionService>().triggerAction(action);
  }

  Future<void> _showExportReport({
    Set<String>? preSelectedSections,
    DateTimeRange? initialDateRange,
    String initialFormat = 'pdf',
    String orderTypeFilter = 'All',
    String statusFilter = 'All',
  }) {
    final features = context.read<AppFeatureService>();
    final normalizedSections =
        ExportReportDialog.normalizeSections(preSelectedSections);
    final sectionsToCheck = preSelectedSections == null
        ? ExportReportDialog.allSectionKeys
        : normalizedSections;
    final allowedSections = FeatureAccessMatrix.allowedReportSections(
      features,
      sectionsToCheck,
      isDevAdmin: false,
    );
    if (allowedSections.isEmpty ||
        !FeatureAccessMatrix.canExportAnyReport(
          features,
          isDevAdmin: false,
        )) {
      _showRequirementUnavailableNotice(
        const FeatureAccessRequirement(
          label: 'Reports',
          anyOf: [
            FeatureKey('reports', 'sales_report'),
            FeatureKey('reports', 'finance_report'),
            FeatureKey('reports', 'operations_report'),
          ],
        ),
      );
      return Future.value();
    }
    return ExportReportDialog.show(
      context,
      preSelectedSections: preSelectedSections == null ? null : allowedSections,
      initialDateRange: initialDateRange,
      initialFormat: initialFormat,
      orderTypeFilter: orderTypeFilter,
      statusFilter: statusFilter,
    );
  }

  void _selectTabIndex(
    int index, {
    bool clearDashboardReturn = true,
    bool collapseSidebarOnLarge = false,
  }) {
    if (index < 0 || index >= _screens.length) return;
    final nextTab = index >= 0 && index < _visibleTabs.length ? _visibleTabs[index] : null;
    final nextTabIsKiosk = nextTab == AppTab.pos || nextTab == AppTab.kitchenDisplay;
    context.read<GlobalSearchService>().clearQuery();
    setState(() {
      _currentIndex = index;
      if (clearDashboardReturn) _showDashboardReturn = false;
      if (collapseSidebarOnLarge &&
          !_isSidebarCollapsed &&
          !ResponsiveHelper.isMobile(context)) {
        _isSidebarCollapsed = true;
      }
      if (!nextTabIsKiosk) {
        context.read<KioskModeProvider>().setFullscreen(false);
      }
    });
  }

  static const List<AppTab> _mobilePrimaryTabs = [
    AppTab.dashboard,
    AppTab.pos,
    AppTab.orders,
    AppTab.inventory,
  ];

  List<_MobileNavEntry> _mobilePrimaryNavEntries() {
    final entries = <_MobileNavEntry>[];
    for (final tab in _mobilePrimaryTabs) {
      final index = _visibleTabs.indexOf(tab);
      if (index < 0 || index >= _navItems.length) continue;
      entries
          .add(_MobileNavEntry(tab: tab, index: index, item: _navItems[index]));
    }

    if (entries.isEmpty && _visibleTabs.isNotEmpty && _navItems.isNotEmpty) {
      entries.add(_MobileNavEntry(
        tab: _visibleTabs.first,
        index: 0,
        item: _navItems.first,
      ));
    }
    return entries.take(4).toList(growable: false);
  }

  List<_MobileNavEntry> _mobileMoreNavEntries(
      List<_MobileNavEntry> primaryEntries) {
    final primaryTabs = primaryEntries.map((entry) => entry.tab).toSet();
    final entries = <_MobileNavEntry>[];
    for (var i = 0; i < _visibleTabs.length && i < _navItems.length; i++) {
      final tab = _visibleTabs[i];
      if (primaryTabs.contains(tab)) continue;
      entries.add(_MobileNavEntry(tab: tab, index: i, item: _navItems[i]));
    }
    return entries;
  }

  Widget _buildMobileBottomNavigation() {
    final colors = context.appColors;
    final primaryEntries = _mobilePrimaryNavEntries();
    final moreEntries = _mobileMoreNavEntries(primaryEntries);
    final destinations = <NavigationDestination>[
      for (final entry in primaryEntries)
        NavigationDestination(
          icon: entry.item.icon,
          selectedIcon: entry.item.activeIcon,
          label: entry.item.label ?? _tabLabel(entry.tab),
        ),
      if (moreEntries.isNotEmpty)
        const NavigationDestination(
          icon: Icon(Icons.apps_rounded),
          selectedIcon: Icon(Icons.apps),
          label: 'More',
        ),
    ];

    if (destinations.isEmpty) return const SizedBox.shrink();

    final selectedPrimaryIndex =
        primaryEntries.indexWhere((entry) => entry.index == _currentIndex);
    final selectedIndex = selectedPrimaryIndex >= 0
        ? selectedPrimaryIndex
        : moreEntries.isNotEmpty
            ? destinations.length - 1
            : 0;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        child: Container(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: colors.border),
            boxShadow: colors.panelShadow(blur: 20, y: 8),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: NavigationBar(
              selectedIndex:
                  selectedIndex.clamp(0, destinations.length - 1).toInt(),
              height: 76,
              backgroundColor: colors.surface,
              indicatorColor: colors.primary.withValues(alpha: 0.14),
              labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
              destinations: destinations,
              onDestinationSelected: (index) {
                if (index < primaryEntries.length) {
                  _selectTabIndex(primaryEntries[index].index);
                  return;
                }
                _showMobileMoreSheet(moreEntries);
              },
            ),
          ),
        ),
      ),
    );
  }

  void _showMobileMoreSheet(List<_MobileNavEntry> entries) {
    if (entries.isEmpty) return;
    var query = '';
    showQoreMobileBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final colors = context.appColors;
            final filtered = entries.where((entry) {
              final label =
                  (entry.item.label ?? _tabLabel(entry.tab)).toLowerCase();
              return query.isEmpty || label.contains(query.toLowerCase());
            }).toList(growable: false);
            final grouped = <String, List<_MobileNavEntry>>{};
            for (final entry in filtered) {
              grouped
                  .putIfAbsent(_mobileSectionForTab(entry.tab), () => [])
                  .add(entry);
            }

            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  QoreMobileHeader(
                    title: 'More',
                    subtitle: 'Open any enabled module',
                    icon: Icons.apps_rounded,
                    actions: [
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  TextField(
                    onChanged: (value) =>
                        setSheetState(() => query = value.trim()),
                    decoration: InputDecoration(
                      hintText: 'Search modules',
                      prefixIcon:
                          Icon(Icons.search_rounded, color: colors.textMuted),
                      filled: true,
                      fillColor: colors.surfaceSubtle,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(color: colors.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(color: colors.border),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: filtered.isEmpty
                        ? const QoreMobileAsyncState(
                            title: 'No modules found',
                            message: 'Try a different search term.',
                            icon: Icons.search_off_rounded,
                          )
                        : ListView(
                            shrinkWrap: true,
                            children: [
                              for (final group in grouped.entries) ...[
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(4, 12, 4, 6),
                                  child: Text(
                                    group.key.toUpperCase(),
                                    style: TextStyle(
                                      color: colors.textMuted,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                ),
                                for (final entry in group.value)
                                  _buildMobileMoreTile(sheetContext, entry),
                              ],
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

  Widget _buildMobileMoreTile(
      BuildContext sheetContext, _MobileNavEntry entry) {
    final colors = sheetContext.appColors;
    final selected = entry.index == _currentIndex;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.12)
            : colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          leading: IconTheme(
            data: IconThemeData(
              color: selected ? colors.primary : colors.textSecondary,
            ),
            child: selected ? entry.item.activeIcon : entry.item.icon,
          ),
          title: Text(
            entry.item.label ?? _tabLabel(entry.tab),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? colors.primary : colors.textPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
          trailing: Icon(Icons.chevron_right_rounded,
              color: selected ? colors.primary : colors.textMuted),
          onTap: () {
            Navigator.of(sheetContext).pop();
            _selectTabIndex(entry.index);
          },
        ),
      ),
    );
  }

  String _mobileSectionForTab(AppTab tab) {
    switch (tab) {
      case AppTab.dashboard:
      case AppTab.pos:
      case AppTab.orders:
        return 'Core';
      case AppTab.kitchenDisplay:
      case AppTab.centralKitchen:
        return 'Kitchen';
      case AppTab.inventory:
      case AppTab.purchases:
      case AppTab.suppliers:
        return 'Supply Chain';
      case AppTab.riders:
      case AppTab.manualAssignment:
        return 'Delivery';
      case AppTab.expenses:
      case AppTab.reportSales:
      case AppTab.reportFinance:
      case AppTab.reportOperations:
      case AppTab.analytics:
        return 'Finance & Reports';
      case AppTab.promotions:
      case AppTab.customerOutreach:
        return 'Promotions';
      case AppTab.staffManagement:
      case AppTab.attendance:
      case AppTab.payroll:
        return 'People';
      case AppTab.devControlPanel:
      case AppTab.settings:
        return 'System';
    }
  }

  Widget _wrapOperationalListeners(Widget child) {
    final canShowOrderActions =
        _featureAllowsTab(AppTab.orders) || _featureAllowsTab(AppTab.pos);
    final canShowManualAssignment = _featureAllowsTab(AppTab.manualAssignment);

    Widget wrapped = AppTabNavigationScope(
      navigateToTab: _navigateToTab,
      child: child,
    );
    if (canShowManualAssignment) {
      wrapped = ManualAssignmentReminderListener(
        onOpenAssignment: _openManualAssignmentOrder,
        child: wrapped,
      );
    }
    if (canShowOrderActions) {
      wrapped = OrderCancellationRequestListener(child: wrapped);
    }
    return wrapped;
  }

  Widget _withDashboardReturn(Widget child) {
    return WillPopScope(
      onWillPop: () async {
        if (_showDashboardReturn) {
          _navigateToTab(AppTab.dashboard);
          return false;
        }
        return true;
      },
      child: child,
    );
  }

  void _openManualAssignmentOrder(String orderId) {
    final cleanOrderId = orderId.trim();
    if (cleanOrderId.isEmpty) return;
    if (!_canAccessTab(
        AppTab.manualAssignment, context.read<UserScopeService>())) {
      _showFeatureUnavailableNotice(AppTab.manualAssignment);
      return;
    }
    final index = _indexForTab(AppTab.manualAssignment);
    if (index < 0) {
      _showFeatureUnavailableNotice(AppTab.manualAssignment);
      return;
    }
    final searchService = context.read<GlobalSearchService>();
    searchService.clearQuery();
    searchService.selectManualAssignmentOrder(cleanOrderId);
    setState(() {
      _currentIndex = index;
      _showDashboardReturn = false;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _cacheLifecycleServices();
      _ensureShellPopupSubscriptions();
    });
  }

  @override
  void dispose() {
    _largeAppBarScrollController.dispose();
    _closingPopupSub?.cancel();
    _ckAlertSub?.cancel();
    _stopOperationalListeners(useContextFallback: false);
    super.dispose();
  }

  void _cacheLifecycleServices() {
    final restaurantStatusService = context.read<RestaurantStatusService>();
    if (!identical(_restaurantStatusService, restaurantStatusService)) {
      _closingPopupSub?.cancel();
      _closingPopupSub = null;
      _restaurantStatusService = restaurantStatusService;
    }

    final ckAlertService = context.read<CKAlertService>();
    if (!identical(_ckAlertService, ckAlertService)) {
      _ckAlertSub?.cancel();
      _ckAlertSub = null;
      _ckAlertService = ckAlertService;
    }

    _attendanceAutoAbsentService = context.read<AttendanceAutoAbsentService>();
    _attendanceConfigService = context.read<AttendanceConfigService>();
    _payrollConfigService = context.read<PayrollConfigService>();
    _badgeCountProvider = context.read<BadgeCountProvider>();
    _criticalModalService = context.read<CriticalModalService>();
  }

  void _ensureShellPopupSubscriptions() {
    if (!mounted) return;

    final statusService = _restaurantStatusService;
    if (statusService != null && _closingPopupSub == null) {
      _closingPopupSub = statusService.closingPopupStream.listen((shouldShow) {
        if (!mounted || !shouldShow) return;
        _showClosingWarningDialog(context);
      });
    }

    final ckAlertService = _ckAlertService;
    if (ckAlertService != null && _ckAlertSub == null) {
      _ckAlertSub = ckAlertService.newAlertStream.listen((alert) {
        if (!mounted) return;
        _showCKAlertPopup(alert);
      });
    }
  }

  void _scheduleOperationalListenerSync() {
    if (_operationalListenerSyncScheduled) return;
    _operationalListenerSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _operationalListenerSyncScheduled = false;
      if (!mounted) return;
      _syncOperationalListeners();
    });
  }

  void _syncOperationalListeners() {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final featureService = context.read<AppFeatureService>();

    if (userScope.isLoaded) {
      featureService.startListening();
      context.read<AppConfigService>().startListening();
      context.read<IndustryContextService>().startListening();
    }

    if (!userScope.isLoaded || !featureService.isReadyForUi) {
      _stopOperationalListeners();
      return;
    }

    final filteredBranchIds = branchFilter.getFilterBranchIds(
      userScope.branchIds,
    );
    final branchScopeKey = [
      userScope.userIdentifier,
      userScope.isDevAdmin ? 'dev' : 'user',
      ...filteredBranchIds,
    ].join('|');

    if (_lastBadgeScopeKey != branchScopeKey) {
      _lastBadgeScopeKey = branchScopeKey;
      (_badgeCountProvider ?? context.read<BadgeCountProvider>())
          .initializeStream(
        userScope,
        branchFilter,
      );
    }

    if (_lastStatusScopeKey != branchScopeKey) {
      _lastStatusScopeKey = branchScopeKey;
      final effectiveBranchId = branchFilter.effectiveSelectedBranchId(userScope.branchIds) ?? 
                                (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : null);
      if (effectiveBranchId != null) {
        (_restaurantStatusService ?? context.read<RestaurantStatusService>()).initialize(
          effectiveBranchId, 
          restaurantName: branchFilter.getBranchName(effectiveBranchId),
        );
      }
    }

    final canUseCentralKitchen =
        FeatureAccessMatrix.forTab(AppTab.centralKitchen)
                .allows(featureService, isDevAdmin: false) &&
            userScope.can(Permissions.canManageCentralKitchen);
    final ckScopeKey = '$branchScopeKey|ck=${canUseCentralKitchen ? 1 : 0}';
    if (_lastCkScopeKey != ckScopeKey) {
      _lastCkScopeKey = ckScopeKey;
      final ckAlertService = _ckAlertService ?? context.read<CKAlertService>();
      if (canUseCentralKitchen) {
        ckAlertService.startListening(
          filteredBranchIds,
          includeAllBranches:
              (userScope.isDevAdmin || userScope.isSuperAdmin) &&
                  filteredBranchIds.isEmpty,
        );
      } else {
        ckAlertService.stopListening();
      }
    }

    final canUseAttendance = FeatureAccessMatrix.forTab(AppTab.attendance)
        .allows(featureService, isDevAdmin: false);
    final canUsePayroll = FeatureAccessMatrix.forTab(AppTab.payroll)
        .allows(featureService, isDevAdmin: false);
    final hrConfigScopeKey = '$branchScopeKey|attendanceConfig='
        '${canUseAttendance ? 1 : 0}|payrollConfig=${canUsePayroll ? 1 : 0}';
    if (_lastHrConfigScopeKey != hrConfigScopeKey) {
      _lastHrConfigScopeKey = hrConfigScopeKey;
      final attendanceConfig =
          _attendanceConfigService ?? context.read<AttendanceConfigService>();
      final payrollConfig =
          _payrollConfigService ?? context.read<PayrollConfigService>();
      if (canUseAttendance) {
        unawaited(attendanceConfig.load());
      }
      if (canUsePayroll) {
        unawaited(payrollConfig.load());
      }
    }

    final autoAbsentScopeKey =
        '$branchScopeKey|autoAbsent=${canUseAttendance ? 1 : 0}';
    if (_lastAutoAbsentScopeKey != autoAbsentScopeKey) {
      _lastAutoAbsentScopeKey = autoAbsentScopeKey;
      final autoAbsentService = _attendanceAutoAbsentService ??
          context.read<AttendanceAutoAbsentService>();
      if (canUseAttendance && userScope.branchIds.isNotEmpty) {
        autoAbsentService.startMonitoring(
          branchIds: filteredBranchIds,
          config: _attendanceConfigService ??
              context.read<AttendanceConfigService>(),
        );
      } else {
        autoAbsentService.stop();
      }
    }
  }

  void _stopOperationalListeners({bool useContextFallback = true}) {
    _lastCkScopeKey = '';
    _lastAutoAbsentScopeKey = '';
    _lastHrConfigScopeKey = '';
    _lastStatusScopeKey = '';
    final ckAlertService = _ckAlertService ??
        (useContextFallback && mounted ? context.read<CKAlertService>() : null);
    final autoAbsentService = _attendanceAutoAbsentService ??
        (useContextFallback && mounted
            ? context.read<AttendanceAutoAbsentService>()
            : null);
    final attendanceConfig = _attendanceConfigService ??
        (useContextFallback && mounted
            ? context.read<AttendanceConfigService>()
            : null);
    final payrollConfig = _payrollConfigService ??
        (useContextFallback && mounted
            ? context.read<PayrollConfigService>()
            : null);

    ckAlertService?.stopListening();
    autoAbsentService?.stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    _cacheLifecycleServices();
    if (!_didInitCompactSidebar) {
      _didInitCompactSidebar = true;
      if (ResponsiveHelper.isCompactWithinLarge(context)) {
        _isSidebarCollapsed = true;
      }
    }
    _ensureShellPopupSubscriptions();

    final userScope = Provider.of<UserScopeService>(context);
    Provider.of<BranchFilterService>(context);
    final featureService = Provider.of<AppFeatureService>(context);
    final industryCtx = Provider.of<IndustryContextService>(context);
    final currentIndustry = industryCtx.currentIndustry;
    final strings = industryCtx.strings;

    _scheduleOperationalListenerSync();
    if (!featureService.isReadyForUi) {
      return;
    }
    final layoutMode = ResponsiveHelper.isMobile(context) ? 'phone' : 'large';
    if (_allScreens.isEmpty ||
        layoutMode != _lastLayoutMode ||
        currentIndustry != _lastKnownIndustry ||
        (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : null) !=
            _lastKnownBranchId) {
      _lastLayoutMode = layoutMode;
      _lastKnownIndustry = currentIndustry;
      _lastKnownBranchId =
          userScope.branchIds.isNotEmpty ? userScope.branchIds.first : null;
      _allScreensRebuilt = true; // ← mark that nav items need rebuilding too

      _allScreens = {
        AppTab.dashboard: AppScreen(
          tab: AppTab.dashboard,
          permissionKey: Permissions.canViewDashboard,
          screen: DashboardScreen(onTabChange: _navigateToTab),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.dashboard_outlined),
            activeIcon: const Icon(Icons.dashboard),
            label: 'Dashboard',
          ),
        ),
        AppTab.inventory: AppScreen(
          tab: AppTab.inventory,
          permissionKey: Permissions.canManageInventory,
          screen: const InventoryDashboardScreen(),
          navItem: BottomNavigationBarItem(
            icon: const Icon(Icons.inventory_2_outlined),
            activeIcon: const Icon(Icons.inventory_2),
            label: strings.stock,
          ),
        ),
        AppTab.orders: AppScreen(
          tab: AppTab.orders,
          permissionKey: Permissions.canManageOrders,
          screen: const OrdersScreen(),
          navItem: BottomNavigationBarItem(
            icon: const Icon(Icons.receipt_long_outlined),
            activeIcon: const Icon(Icons.receipt_long),
            label: strings.orders,
          ),
        ),
        AppTab.purchases: AppScreen(
          tab: AppTab.purchases,
          permissionKey: Permissions.canManagePurchases,
          screen: const PurchaseOrdersScreen(),
          navItem: BottomNavigationBarItem(
            icon: const Icon(Icons.shopping_bag_outlined),
            activeIcon: const Icon(Icons.shopping_bag),
            label: strings.purchaseOrder,
          ),
        ),
        AppTab.riders: AppScreen(
          tab: AppTab.riders,
          permissionKey: Permissions.canManageRiders,
          screen: const RidersScreen(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.delivery_dining_outlined),
            activeIcon: const Icon(Icons.delivery_dining),
            label: 'Riders',
          ),
        ),
        AppTab.manualAssignment: AppScreen(
          tab: AppTab.manualAssignment,
          permissionKey: Permissions.canManageManualAssignment,
          screen: const ManualAssignmentScreen(),
          navItem: const BottomNavigationBarItem(
            icon: ManualAssignmentBadge(),
            activeIcon: ManualAssignmentBadge(isActive: true),
            label: 'Assignments',
          ),
        ),
        AppTab.suppliers: AppScreen(
          tab: AppTab.suppliers,
          permissionKey: Permissions.canManagePurchases,
          screen: const SuppliersScreen(),
          navItem: BottomNavigationBarItem(
            icon: const Icon(Icons.people_outline),
            activeIcon: const Icon(Icons.people),
            label: '${strings.supplier}s',
          ),
        ),
        AppTab.pos: AppScreen(
          tab: AppTab.pos,
          permissionKey: Permissions.canManagePOS,
          screen: const PosScreen(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.point_of_sale_outlined),
            activeIcon: const Icon(Icons.point_of_sale),
            label: 'POS',
          ),
        ),
        AppTab.kitchenDisplay: AppScreen(
          tab: AppTab.kitchenDisplay,
          permissionKey: Permissions.canViewKitchenDisplay,
          screen: const KitchenDisplayScreen(),
          navItem: BottomNavigationBarItem(
            icon: currentIndustry.isFood ? const Icon(Icons.kitchen_outlined) : const Icon(Icons.display_settings_outlined),
            activeIcon: currentIndustry.isFood ? const Icon(Icons.kitchen) : const Icon(Icons.display_settings),
            label: strings.kds,
          ),
        ),
        AppTab.expenses: AppScreen(
          tab: AppTab.expenses,
          permissionKey: Permissions.canManageExpenses,
          screen: const ExpensesScreen(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.account_balance_wallet_outlined),
            activeIcon: const Icon(Icons.account_balance_wallet),
            label: 'Expenses',
          ),
        ),
        AppTab.promotions: AppScreen(
          tab: AppTab.promotions,
          permissionKey: Permissions.canManageCoupons,
          screen: layoutMode == 'phone'
              ? const MobilePromotionsHubScreen()
              : const PromotionsScreenLarge(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.local_offer_outlined),
            activeIcon: const Icon(Icons.local_offer),
            label: 'Promotions',
          ),
        ),
        AppTab.customerOutreach: AppScreen(
          tab: AppTab.customerOutreach,
          permissionKey: Permissions.canManageCustomerOutreach,
          screen: layoutMode == 'phone'
              ? const MobileCustomerOutreachScreen()
              : const CustomerOutreachScreenLarge(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.mark_email_unread_outlined),
            activeIcon: const Icon(Icons.mark_email_unread),
            label: 'Customer Outreach',
          ),
        ),
        AppTab.reportSales: AppScreen(
          tab: AppTab.reportSales,
          permissionKey: Permissions.canViewDashboard,
          screen: layoutMode == 'phone'
              ? const MobileReportsScreen(kind: MobileReportKind.sales)
              : const AnalyticsScreenLarge(
                  reportView: AnalyticsReportView.sales,
                ),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.bar_chart_outlined),
            activeIcon: const Icon(Icons.bar_chart),
            label: 'Sales Report',
          ),
        ),
        AppTab.reportFinance: AppScreen(
          tab: AppTab.reportFinance,
          permissionKey: Permissions.canViewDashboard,
          screen: layoutMode == 'phone'
              ? const MobileReportsScreen(kind: MobileReportKind.finance)
              : const AnalyticsScreenLarge(
                  reportView: AnalyticsReportView.finance,
                ),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.account_balance_outlined),
            activeIcon: const Icon(Icons.account_balance),
            label: 'Finance Report',
          ),
        ),
        AppTab.reportOperations: AppScreen(
          tab: AppTab.reportOperations,
          permissionKey: Permissions.canViewDashboard,
          screen: layoutMode == 'phone'
              ? const MobileReportsScreen(kind: MobileReportKind.operations)
              : const AnalyticsScreenLarge(
                  reportView: AnalyticsReportView.operations,
                ),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.insights_outlined),
            activeIcon: const Icon(Icons.insights),
            label: 'Operations Report',
          ),
        ),
        AppTab.centralKitchen: AppScreen(
          tab: AppTab.centralKitchen,
          permissionKey: Permissions.canManageCentralKitchen,
          screen: const CentralKitchenScreen(),
          navItem: BottomNavigationBarItem(
            icon: const Icon(Icons.factory_outlined),
            activeIcon: const Icon(Icons.factory),
            label: currentIndustry.isFood ? 'Central Kitchen' : 'Central Workshop',
          ),
        ),
        AppTab.attendance: AppScreen(
          tab: AppTab.attendance,
          permissionKey: Permissions.canManageAttendance,
          screen: const AttendanceScreen(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.fingerprint_outlined),
            activeIcon: const Icon(Icons.fingerprint),
            label: 'Attendance',
          ),
        ),
        AppTab.staffManagement: AppScreen(
          tab: AppTab.staffManagement,
          permissionKey: Permissions.canManageStaff,
          screen: const StaffManagementScreen(embedded: true),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.groups_2_outlined),
            activeIcon: const Icon(Icons.groups_2),
            label: 'Staff Management',
          ),
        ),
        AppTab.payroll: AppScreen(
          tab: AppTab.payroll,
          permissionKey: Permissions.canManagePayroll,
          screen: const PayrollScreen(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.payments_outlined),
            activeIcon: const Icon(Icons.payments),
            label: 'Payroll',
          ),
        ),
        AppTab.devControlPanel: AppScreen(
          tab: AppTab.devControlPanel,
          permissionKey: Permissions.canManageSettings,
          screen: const AppControlPanelScreen(),
          navItem: const BottomNavigationBarItem(
            icon: const Icon(Icons.tune_rounded),
            activeIcon: const Icon(Icons.tune),
            label: 'App Control',
          ),
        ),
      }; // end _allScreens

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _initializeRestaurantStatus();
        }
      });
    }

    // ✅ FIX: Only rebuild nav items when _screens is empty, permissions
    // changed, OR _allScreens was rebuilt (branchId change).
    final newPermissionKey = '${userScope.can(Permissions.canViewDashboard)}'
        '${userScope.can(Permissions.canManageInventory)}'
        '${userScope.can(Permissions.canManageOrders)}'
        '${userScope.can(Permissions.canManagePurchases)}'
        '${userScope.can(Permissions.canManageRiders)}'
        '${userScope.can(Permissions.canManageManualAssignment)}'
        '${userScope.can(Permissions.canManagePOS)}'
        '${userScope.can(Permissions.canViewKitchenDisplay)}'
        '${userScope.can(Permissions.canManageExpenses)}'
        '${userScope.can(Permissions.canManageCoupons)}'
        '${userScope.can(Permissions.canViewAnalytics)}'
        '${userScope.can(Permissions.canManageAnalytics)}'
        '${userScope.can(Permissions.canManageCentralKitchen)}'
        '${userScope.can(Permissions.canManageStaff)}'
        '${userScope.can(Permissions.canManageAttendance)}'
        '${userScope.can(Permissions.canManagePayroll)}'
        '${userScope.isDevAdmin}'
        '${featureService.accessSignature}'
        '${ResponsiveHelper.isMobile(context)}';

    final needsRebuild = _screens.isEmpty ||
        newPermissionKey != _lastKnownPermissions ||
        _allScreensRebuilt;

    if (needsRebuild) {
      _lastKnownPermissions = newPermissionKey;
      final bool wasRebuilt = _allScreensRebuilt;
      _allScreensRebuilt = false;
      _buildNavItems(forceUpdate: wasRebuilt);
    }
  }

  void _initializeRestaurantStatus() {
    final scopeService = context.read<UserScopeService>();
    final statusService = context.read<RestaurantStatusService>();

    if (scopeService.branchIds.isNotEmpty && !_isRestaurantStatusInitialized) {
      String restaurantName = "Branch ${scopeService.branchIds.first}";
      // ✅ Support both email and phone users for display
      if (scopeService.userIdentifier.isNotEmpty) {
        final displayName = scopeService.userEmail.isNotEmpty
            ? scopeService.userEmail.split('@').first
            : scopeService.userIdentifier; // Phone number
        restaurantName = "Restaurant ($displayName)";
      }

      statusService.initialize(scopeService.branchIds.first,
          restaurantName: restaurantName);
      _isRestaurantStatusInitialized = true;
    }
  }

  void _openTimingSettingsScreen(BuildContext context, {String? branchId}) {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final targetBranchId = (branchId ?? '').trim().isNotEmpty
        ? branchId!.trim()
        : (_restaurantStatusService?.restaurantId ??
            branchFilter.effectiveSelectedBranchId(userScope.branchIds) ??
            (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : ''));

    if (ResponsiveHelper.isLargeWorkspace(context) &&
        targetBranchId.isNotEmpty) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => Scaffold(
            appBar: AppBar(title: const Text('Timing Management')),
            body: RestaurantTimingScreenLarge(branchId: targetBranchId),
          ),
        ),
      );
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const RestaurantTimingScreen()),
    );
  }

  void _showClosingWarningDialog(
    BuildContext context, {
    bool allowDeferral = true,
  }) {
    final critical = _criticalModalService;
    if (allowDeferral && critical != null && critical.blocksOperationalPopups) {
      _deferClosingWarning();
      return;
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Row(
          children: const [
            Icon(Icons.timer_off, color: Colors.red),
            SizedBox(width: 10),
            Text('Restaurant is Closing'),
          ],
        ),
        content: const Text(
          'The scheduled closing time is in less than 2 minutes.\n\nDo you want to close now or extend the timing?',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
            },
            child: const Text('Okay, Let it Close',
                style:
                    TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _openTimingSettingsScreen(context);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
            ),
            child: const Text('Extend Time'),
          ),
        ],
      ),
    );
  }

  void _deferClosingWarning() {
    if (_closingWarningDeferred) return;
    final critical = _criticalModalService;
    if (critical == null) return;
    _closingWarningDeferred = true;
    critical.runAfterUnblocked(() {
      _closingWarningDeferred = false;
      if (!mounted) return;
      _showClosingWarningDialog(context, allowDeferral: false);
    });
  }

  Widget _buildRestaurantToggle(RestaurantStatusService statusService) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final currentBranchId =
        branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    final hasMultipleBranches = userScope.branchIds.length > 1;

    // Ensure statusService is initialized for the active branch if one is selected
    if (currentBranchId != null && statusService.restaurantId != currentBranchId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          statusService.initialize(
            currentBranchId,
            restaurantName: branchFilter.getBranchName(currentBranchId),
          );
        }
      });
    }

    return Stack(
      alignment: Alignment.center,
      children: [
        if (statusService.isLoading || statusService.isToggling)
          Container(
            width: 50,
            height: 30,
            decoration: BoxDecoration(
              color: Colors.grey[200],
              borderRadius: BorderRadius.circular(15),
            ),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          )
        else if (hasMultipleBranches && currentBranchId == null)
          // SuperAdmin with multiple branches and "All Branches" selected:
          // Show neutral multi-branch selector rather than one arbitrary branch's status.
          Tooltip(
            message: 'Select a branch to toggle open/closed status',
            child: GestureDetector(
              onTap: _showBranchSelectorForToggle,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .primary
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.45),
                    width: 1.5,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.store_mall_directory_outlined,
                      color: Theme.of(context).colorScheme.primary,
                      size: 18,
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.arrow_drop_down,
                        size: 18, color: Colors.grey),
                  ],
                ),
              ),
            ),
          )
        else
          // Specific branch selected (or single branch): Show functional Switch toggle
          Switch(
            value: statusService.isOpen,
            onChanged: (newValue) {
              _showStatusChangeConfirmation(newValue);
            },
            activeColor: Colors.green,
            activeTrackColor: Colors.green[100],
            inactiveThumbColor: Colors.red,
            inactiveTrackColor: Colors.red[100],
          ),
      ],
    );
  }

  void _showBranchSelectorForToggle() async {
    final userScope = context.read<UserScopeService>();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) =>
          _BranchStatusToggleSheet(branchIds: userScope.branchIds),
    );
  }

  void _showStatusChangeConfirmation(bool newValue) {
    final statusService = context.read<RestaurantStatusService>();
    final userScope = context.read<UserScopeService>();
    final actorName = userScope.displayName.trim().isNotEmpty
        ? userScope.displayName.trim()
        : (userScope.userEmail.trim().isNotEmpty ? userScope.userEmail.trim() : 'Admin');

    if (newValue == true && !statusService.isScheduleOpen) {
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: Row(
            children: const [
              Icon(Icons.schedule, color: Colors.orange),
              SizedBox(width: 10),
              Text('Outside Schedule'),
            ],
          ),
          content: const Text(
            'The restaurant is closed according to the current schedule. Opening now will create a manual override until the next scheduled transition.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            TextButton.icon(
              onPressed: () {
                Navigator.pop(context);
                _openTimingSettingsScreen(context);
              },
              icon: const Icon(Icons.edit_calendar, size: 16),
              label: const Text('Update Timings'),
            ),
            ElevatedButton.icon(
              onPressed: () async {
                Navigator.pop(context);
                try {
                  await statusService.toggleRestaurantStatus(true,
                      actorName: actorName);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content:
                          Text('Restaurant is now OPEN (Manual Override)'),
                      backgroundColor: Colors.green,
                    ),
                  );
                } catch (e) {
                  if (!context.mounted) return;
                  showAppErrorDialog(
                    context,
                    Exception(RestaurantStatusService.displayError(e)),
                  );
                }
              },
              icon: const Icon(Icons.storefront, size: 16),
              label: const Text('Open Now'),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
            ),
          ],
        ),
      );
      return;
    }

    if (newValue == false && statusService.isScheduleOpen) {
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: Row(
            children: const [
              Icon(Icons.warning_amber_rounded, color: Colors.orange),
              SizedBox(width: 10),
              Text('Schedule is Active'),
            ],
          ),
          content: const Text(
              'The restaurant is currently scheduled to be OPEN.\n\nClosing it now will manually override the schedule. Are you sure?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(context);
                try {
                  await statusService.toggleRestaurantStatus(false,
                      actorName: actorName);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text(
                            '🛑 Restaurant is now CLOSED (Manual Override)'),
                        backgroundColor: Colors.red),
                  );
                } catch (e) {
                  if (!context.mounted) return;
                  showAppErrorDialog(
                    context,
                    Exception(RestaurantStatusService.displayError(e)),
                  );
                }
              },
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text('Yes, Close'),
            ),
          ],
        ),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Row(
          children: [
            Icon(
              newValue ? Icons.storefront : Icons.storefront_outlined,
              color: newValue ? Colors.green : Colors.red,
            ),
            const SizedBox(width: 12),
            Text(
              newValue ? 'Open ${context.read<IndustryContextService>().currentIndustry.businessLabel}?' : 'Close ${context.read<IndustryContextService>().currentIndustry.businessLabel}?',
              style: TextStyle(
                color: newValue ? Colors.green : Colors.red,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Text(
          newValue
              ? 'The ${context.read<IndustryContextService>().currentIndustry.businessLabel.toLowerCase()} will be manually set to OPEN. (Schedule checks will apply)'
              : 'The ${context.read<IndustryContextService>().currentIndustry.businessLabel.toLowerCase()} will be manually CLOSED immediately.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              try {
                await statusService.toggleRestaurantStatus(newValue,
                    actorName: actorName);

                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      newValue
                          ? '✅ ${context.read<IndustryContextService>().currentIndustry.businessLabel} is now OPEN'
                          : '🛑 ${context.read<IndustryContextService>().currentIndustry.businessLabel} is now CLOSED',
                    ),
                    backgroundColor: newValue ? Colors.green : Colors.red,
                  ),
                );
              } catch (e) {
                if (!mounted) return;
                showAppErrorDialog(
                  context,
                  Exception(RestaurantStatusService.displayError(e)),
                );
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: newValue ? Colors.green : Colors.red,
            ),
            child: Text(
              newValue ? 'Open ${context.read<IndustryContextService>().currentIndustry.businessLabel}' : 'Close ${context.read<IndustryContextService>().currentIndustry.businessLabel}',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  void _buildNavItems({bool forceUpdate = false}) {
    if (_isBuildingNavItems) return;
    _isBuildingNavItems = true;

    final userScope = context.read<UserScopeService>();
    final List<AppScreen> allowedScreens = [];
    const tabOrder = [
      AppTab.dashboard,
      AppTab.inventory,
      AppTab.orders,
      AppTab.purchases,
      AppTab.riders,
      AppTab.manualAssignment,
      AppTab.suppliers,
      AppTab.pos,
      AppTab.kitchenDisplay,
      AppTab.expenses,
      AppTab.promotions,
      AppTab.customerOutreach,
      AppTab.reportSales,
      AppTab.reportFinance,
      AppTab.reportOperations,
      AppTab.centralKitchen,
      AppTab.attendance,
      AppTab.staffManagement,
      AppTab.payroll,
      AppTab.devControlPanel,
    ];

    for (final tab in tabOrder) {
      if (!_canAccessTab(tab, userScope)) continue;
      final screen = _allScreens[tab];
      if (screen != null) allowedScreens.add(screen);
    }
    final nextTabs = allowedScreens.map((screen) => screen.tab).toList();
    final previousScreen = _currentIndex >= 0 && _currentIndex < _screens.length
        ? _screens[_currentIndex]
        : null;
    final nextScreens = allowedScreens.map((s) => s.screen).toList();
    final wasCurrentRemoved =
        previousScreen != null && !nextScreens.contains(previousScreen);
    final tabsUnchanged = _sameTabs(_visibleTabs, nextTabs);
    
    // Bypass early return if forceUpdate is true, ensuring new screen instances are set.
    if (!forceUpdate &&
        tabsUnchanged &&
        !wasCurrentRemoved &&
        _screens.length == nextScreens.length &&
        _currentIndex < nextScreens.length) {
      _isBuildingNavItems = false;
      return;
    }

    if (mounted) {
      setState(() {
        _visibleTabs = List<AppTab>.unmodifiable(nextTabs);
        _screens = nextScreens;
        _navItems = allowedScreens.map((s) {
          if (s.tab == AppTab.devControlPanel && (userScope.role == 'sales' || userScope.role == 'sales_agent')) {
            return BottomNavigationBarItem(
              icon: s.navItem.icon,
              activeIcon: s.navItem.activeIcon,
              label: 'Client Onboarding',
            );
          }
          return s.navItem;
        }).toList();
        if (_screens.isEmpty) {
          _currentIndex = 0;
          _showDashboardReturn = false;
        } else if (wasCurrentRemoved) {
          _currentIndex = 0;
          _showDashboardReturn = false;
        } else if (_currentIndex >= _screens.length) {
          _currentIndex = 0;
          _showDashboardReturn = false;
        }
        _isBuildingNavItems = false;
      });
    } else {
      _isBuildingNavItems = false;
    }
  }

  bool _sameTabs(List<AppTab> a, List<AppTab> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _canAccessTab(AppTab tab, UserScopeService userScope) {
    final screenConfig = _allScreens[tab];
    if (screenConfig == null) return false;
    if (userScope.isPosOnlyUser) {
      return tab == AppTab.pos && _featureAllowsTab(tab);
    }
    if (userScope.isKitchenOnlyUser) {
      return tab == AppTab.kitchenDisplay && _featureAllowsTab(tab);
    }
    if (tab == AppTab.devControlPanel) {
      return userScope.isDevAdmin ||
          userScope.role == 'sales' ||
          userScope.role == 'sales_agent';
    }
    if (!_featureAllowsTab(tab)) return false;

    switch (tab) {
      case AppTab.staffManagement:
        return (userScope.isSuperAdmin || userScope.isDevAdmin) &&
            userScope.can(Permissions.canManageStaff);
      case AppTab.manualAssignment:
        return !ResponsiveHelper.isMobile(context) &&
            userScope.can(Permissions.canManageManualAssignment);
      case AppTab.reportSales:
      case AppTab.reportFinance:
      case AppTab.reportOperations:
        return userScope.can(Permissions.canManageAnalytics) ||
            userScope.can(Permissions.canViewAnalytics) ||
            userScope.can(Permissions.canViewDashboard);
      default:
        return userScope.can(screenConfig.permissionKey);
    }
  }

  bool _featureAllowsTab(AppTab tab) {
    final features = context.read<AppFeatureService>();
    final industry = context.read<IndustryContextService>().currentIndustry;

    if (features.isRecoveryMode && tab != AppTab.dashboard) {
      return false;
    }

    if (tab == AppTab.kitchenDisplay && !industry.supportsKDS) {
      return false;
    }
    if ((tab == AppTab.riders || tab == AppTab.manualAssignment) && !industry.supportsDelivery) {
      return false;
    }
    if (tab == AppTab.centralKitchen && !industry.supportsRecipes && !industry.isFood && industry.id != 'garage') {
      return false;
    }

    return FeatureAccessMatrix.isTabAllowed(
      features,
      tab,
      isDevAdmin: false,
    );
  }

  String _formatDuration(Duration d) {
    if (d.inMinutes >= 5) {
      return '${d.inMinutes} mins';
    } else {
      final minutes = d.inMinutes;
      final seconds = d.inSeconds % 60;
      return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
  }

  Future<void> _showCKAlertPopup(CKAlert alert) async {
    if (!mounted) return;
    if (_isCKDialogOpen) return;
    final critical = _criticalModalService;
    if (critical != null && critical.blocksOperationalPopups) {
      _deferCKAlertPopup(alert);
      return;
    }
    if (!_featureRequirementAllows(FeatureAccessMatrix.forTab(
      AppTab.centralKitchen,
    ))) {
      context.read<CKAlertService>().dismissAlert(alert.id);
      return;
    }

    try {
      final expectedStatus =
          alert.type == CKAlertType.inboundRequest ? 'pending' : 'in_transit';
      final snap = await FirebaseFirestore.instance
          .collection('stock_transfers')
          .doc(alert.transferId)
          .get();
      if (!mounted) return;
      final status = (snap.data()?['status'] ?? '').toString();
      if (!snap.exists || status != expectedStatus) {
        context.read<CKAlertService>().dismissAlert(alert.id);
        return;
      }
    } catch (e) {
      debugPrint('⚠️ CK alert refresh failed: $e');
      return;
    }

    final ctx = context;
    if (!ctx.mounted) return;

    _isCKDialogOpen = true;
    showDialog<void>(
      context: ctx,
      barrierDismissible: true,
      builder: (_) => _CKTransferPopupDialog(
        alert: alert,
        onNavigate: () {
          context.read<CKAlertService>().dismissAlert(alert.id);
          if (_guardFeatureRequirement(
              FeatureAccessMatrix.forTab(AppTab.centralKitchen))) {
            _navigateToTab(AppTab.centralKitchen);
          }
        },
        onDismiss: () {
          context.read<CKAlertService>().dismissAlert(alert.id);
        },
      ),
    ).then((_) {
      _isCKDialogOpen = false;
    });
  }

  void _deferCKAlertPopup(CKAlert alert) {
    final critical = _criticalModalService;
    if (critical == null) return;
    if (!_deferredCkAlertIds.add(alert.id)) return;
    critical.runAfterUnblocked(() {
      _deferredCkAlertIds.remove(alert.id);
      if (!mounted) return;
      _showCKAlertPopup(alert);
    });
  }

  Widget _buildExpiredScreen(BuildContext context, AppFeatureService service) {
    final colors = context.appColors;
    final dateText = service.subscriptionEndDate != null
        ? DateFormat('d MMMM yyyy').format(service.subscriptionEndDate!)
        : 'unknown date';

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: Column(
        children: [
          _buildLicenseNoticeBanner(
            context,
            service,
            isExpired: true,
            dismissible: false,
          ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Container(
                    padding: const EdgeInsets.all(28),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: colors.border),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.08),
                          blurRadius: 28,
                          offset: const Offset(0, 16),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.lock_clock_rounded,
                          color: colors.danger,
                          size: 42,
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'License expired',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Access is paused because this tenant license expired on $dateText. Check again after renewal, or contact support.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 14,
                            height: 1.45,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: colors.primary,
                                  foregroundColor: colors.onPrimary,
                                  elevation: 0,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 14),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: () async {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content:
                                          Text('Checking license status...'),
                                      duration: Duration(seconds: 1),
                                    ),
                                  );
                                  await service.restartListening();
                                },
                                icon:
                                    const Icon(Icons.refresh_rounded, size: 18),
                                label: const Text(
                                  'Check Status',
                                  style: TextStyle(fontWeight: FontWeight.w800),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: colors.textPrimary,
                                  side: BorderSide(color: colors.border),
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 14),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: () =>
                                    _showLicenseSupportDialog(context, service),
                                icon: const Icon(Icons.support_agent_rounded,
                                    size: 18),
                                label: const Text(
                                  'Contact',
                                  style: TextStyle(fontWeight: FontWeight.w800),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLicenseNoticeBanner(
    BuildContext context,
    AppFeatureService service, {
    required bool isExpired,
    required bool dismissible,
  }) {
    final colors = context.appColors;
    final accent = isExpired ? colors.danger : colors.warning;
    final remainingDays = service.subscriptionDaysRemaining ?? 0;
    final dateText = service.subscriptionEndDate != null
        ? DateFormat('d MMM yyyy').format(service.subscriptionEndDate!)
        : '';
    final noticeText = isExpired
        ? 'License expired. Renew to restore access.'
        : 'License renewal required. Expires in $remainingDays day${remainingDays == 1 ? '' : 's'}${dateText.isEmpty ? '.' : ' on $dateText.'}';

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          bottom: BorderSide(
            color: colors.border,
            width: 1,
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: accent.withValues(alpha: 0.2)),
            ),
            child: Icon(
              isExpired
                  ? Icons.error_outline_rounded
                  : Icons.verified_user_outlined,
              color: accent,
              size: 16,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              noticeText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                height: 1.25,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              visualDensity: VisualDensity.compact,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () => _showLicenseSupportDialog(context, service),
            child: Text(
              isExpired ? 'Contact' : 'Renew',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          if (dismissible) ...[
            IconButton(
              icon: Icon(
                Icons.close_rounded,
                color: colors.textMuted,
                size: 18,
              ),
              onPressed: () {
                setState(() {
                  _subscriptionBannerDismissed = true;
                });
              },
              tooltip: 'Dismiss notice',
              splashRadius: 20,
              constraints: const BoxConstraints.tightFor(width: 32, height: 32),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ],
      ),
    );
  }

  void _showLicenseSupportDialog(
    BuildContext context,
    AppFeatureService service,
  ) {
    final colors = context.appColors;
    final dateText = service.subscriptionEndDate != null
        ? DateFormat('d MMMM yyyy').format(service.subscriptionEndDate!)
        : 'the configured license date';
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surfaceRaised,
        title: Text(
          'Renew License',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w900,
          ),
        ),
        content: Text(
          'Please contact your organization administrator or Qore support to renew this license.\n\nLicense date: $dateText',
          style: TextStyle(color: colors.textSecondary, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _withLicenseNotice(
    Widget child,
    AppFeatureService service, {
    required bool isExpired,
    required bool isExpiringSoon,
  }) {
    if ((!isExpired && !isExpiringSoon) || _subscriptionBannerDismissed) {
      return child;
    }

    return Column(
      children: [
        _buildLicenseNoticeBanner(
          context,
          service,
          isExpired: isExpired,
          dismissible: true,
        ),
        Expanded(child: child),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final featureUiDependency = context.select<AppFeatureService, String>(
      (service) => [
        service.isReadyForUi ? 'ready' : 'pending',
        service.bootstrapState.name,
        service.isConfigUnavailable ? 'unavailable' : 'available',
        service.isUsingCachedFeatures ? 'cache' : 'server',
        service.accessSignature,
      ].join('|'),
    );
    final featureService = context.read<AppFeatureService>();
    final statusService = context.watch<RestaurantStatusService>();
    final userScope = context.watch<UserScopeService>();
    final timeUntilClose = statusService.timeUntilClose;
    ResponsiveHelper.debugLogLayout(context, source: 'MainScreen');
    final _ = featureUiDependency;

    if (!featureService.isReadyForUi) {
      return _buildWorkspaceBootstrap(featureService);
    }

    if (userScope.isLoaded && !userScope.hasAcceptedTerms) {
      return _TermsAcceptanceWidget(userScope: userScope);
    }

    final isExpired = featureService.isSubscriptionExpired;
    if (_lastLicenseAlertWasExpired != isExpired) {
      _subscriptionBannerDismissed = false;
      _lastLicenseAlertWasExpired = isExpired;
    }
    final isBlocked = isExpired && !userScope.isDevAdmin;

    if (isBlocked) {
      return _buildExpiredScreen(context, featureService);
    }

    final isExpiringSoon = featureService.isSubscriptionExpiringSoon;
    if (!isExpired && !isExpiringSoon && _subscriptionBannerDismissed) {
      _subscriptionBannerDismissed = false;
    }

    final bool isMobile = ResponsiveHelper.isMobile(context);

    final String appBarTitle =
        _navItems.isNotEmpty && _currentIndex < _navItems.length
            ? _navItems[_currentIndex].label ?? 'Qore Admin'
            : 'Qore Admin';
    final pageActions = _getScreenActions(appBarTitle, context);
    final bool hasBottomRow = !isMobile && pageActions.isNotEmpty;

    final colors = context.appColors;
    if (_navItems.isEmpty || _screens.isEmpty) {
      if (featureService.isReadyForUi) {
        return Scaffold(
          backgroundColor: colors.pageBackground,
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Container(
                  padding: const EdgeInsets.all(28),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: colors.border),
                    boxShadow: colors.panelShadow(),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          color: colors.danger.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Icon(
                          Icons.lock_outline_rounded,
                          color: colors.danger,
                          size: 30,
                        ),
                      ),
                      const SizedBox(height: 22),
                      Text(
                        'Access Restricted',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Your account does not have permission to access any modules in this workspace. Please contact your administrator to assign role permissions.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.textSecondary,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        onPressed: () => context.read<AuthService>().signOut(),
                        icon: const Icon(Icons.logout),
                        label: const Text('Sign out'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
      return _buildWorkspaceBootstrap(featureService);
    }

    if (_currentIndex >= _screens.length) {
      _currentIndex = 0;
      _showDashboardReturn = false;
    }

    final kioskMode = context.watch<KioskModeProvider>();
    final bool isKiosk = _isKioskUser(_visibleTabs);
    final bool showKioskMode = isKiosk || (kioskMode.isFullscreen && _currentTabIsPosOrKds);

    if (kioskMode.isKioskUser != isKiosk) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          context.read<KioskModeProvider>().setKioskUser(isKiosk);
        }
      });
    }

    if (showKioskMode) {
      return _wrapOperationalListeners(
        _withLicenseNotice(
          _buildKioskScaffold(),
          featureService,
          isExpired: isExpired,
          isExpiringSoon: isExpiringSoon,
        ),
      );
    }

    final isSalesAgent = userScope.role.toLowerCase().contains('sales');

    final Widget mainBody = Column(
      children: [
        if (timeUntilClose != null)
          Container(
            width: double.infinity,
            color: Colors.orange,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.warning_amber_rounded,
                    color: Colors.white, size: 20),
                const SizedBox(width: 8),
                Text(
                  'Closing in ${_formatDuration(timeUntilClose)}',
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
        if (_featureRequirementAllows(FeatureAccessMatrix.forTab(
          AppTab.centralKitchen,
        )))
          const _CKAlertBanner(),
        Expanded(
          child: Center(
            child: _screens[_currentIndex],
          ),
        ),
      ],
    );


    
    if (isSalesAgent) {
      final colors = context.appColors;
      return _wrapOperationalListeners(
        _withLicenseNotice(
          Scaffold(
            backgroundColor: colors.pageBackground,
            appBar: PreferredSize(
              preferredSize: const Size.fromHeight(72),
              child: LayoutBuilder(
                builder: (context, constraints) {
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
                      child: SizedBox(
                        width: math.max(constraints.maxWidth, 720.0),
                        height: 72,
                        child: _buildAppBar(
                          'Qore Sales Portal',
                          statusService,
                          isMobile: false,
                          backgroundColor: colors.surface,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            body: mainBody,
          ),
          featureService,
          isExpired: isExpired,
          isExpiringSoon: isExpiringSoon,
        ),
      );
    }

    if (!isMobile) {
      final colors = context.appColors;
      final Color cardBg = colors.surface;
      final Color glassBorder = colors.border;
      final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
      final double shellGap = compactLarge ? 8 : 16;
      final double shellRadius = compactLarge ? 18 : 24;
      final double appBarHeight =
          hasBottomRow ? (compactLarge ? 116 : 140) : (compactLarge ? 64 : 80);

      return _wrapOperationalListeners(
        _withDashboardReturn(_withLicenseNotice(
          Scaffold(
            backgroundColor: colors.pageBackground,
            body: Row(
              children: [
                _buildSidebar(context),
                Expanded(
                  child: Column(
                    children: [
                      Container(
                        margin: EdgeInsets.only(
                            top: shellGap, right: shellGap, bottom: 8),
                        height: appBarHeight,
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(shellRadius),
                          border: Border.all(
                            color:
                                glassBorder, // Removed the harsh black border
                            width: 1,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: colors.shadow,
                              blurRadius: 32,
                              spreadRadius: -4,
                              offset: const Offset(0, 12),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(shellRadius),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final minContentWidth = _getAppBarMinContentWidth(
                                context,
                                appBarTitle,
                                featureService,
                              );
                              final contentWidth = math.max(
                                constraints.maxWidth,
                                minContentWidth,
                              );
                              return ScrollConfiguration(
                                behavior:
                                    ScrollConfiguration.of(context).copyWith(
                                  dragDevices: {
                                    PointerDeviceKind.touch,
                                    PointerDeviceKind.mouse,
                                    PointerDeviceKind.trackpad,
                                    PointerDeviceKind.stylus,
                                  },
                                ),
                                child: SingleChildScrollView(
                                  controller: _largeAppBarScrollController,
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(),
                                  child: SizedBox(
                                    width: contentWidth,
                                    height: appBarHeight,
                                    child: _buildAppBar(
                                      appBarTitle,
                                      statusService,
                                      isMobile: false,
                                      backgroundColor: Colors.transparent,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      Expanded(
                        child: Container(
                          margin: EdgeInsets.only(
                              right: shellGap, bottom: shellGap),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(shellRadius),
                            border: Border.all(
                              color:
                                  glassBorder, // Removed the harsh black border
                              width: 1,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: colors.shadow,
                                blurRadius: 32,
                                spreadRadius: -4,
                                offset: const Offset(0, 12),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(shellRadius),
                            child: Theme(
                              data: Theme.of(context).copyWith(
                                scaffoldBackgroundColor: Colors.transparent,
                              ),
                              child: mainBody,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          featureService,
          isExpired: isExpired,
          isExpiringSoon: isExpiringSoon,
        )),
      );
    }

    return _wrapOperationalListeners(
      _withDashboardReturn(_withLicenseNotice(
        QoreMobileScaffold(
          appBar: _screenOwnsMobileAppBar(appBarTitle)
              ? null
              : _buildMobileAppBar(appBarTitle, statusService),
          bottomNavigationBar: _buildMobileBottomNavigation(),
          child: mainBody,
        ),
        featureService,
        isExpired: isExpired,
        isExpiringSoon: isExpiringSoon,
      )),
    );
  }

  bool _screenOwnsMobileAppBar(String appBarTitle) {
    final kdsLabel = context.read<AppConfigService>().kdsLabel;
    return {
      'Dashboard',
      'POS',
      kdsLabel,
      'Promotions',
      'Customer Outreach',
      'Settings',
      'Sales Report',
      'Finance Report',
      'Operations Report',
    }.contains(appBarTitle);
  }

  Widget _buildWorkspaceBootstrap(AppFeatureService featureService) {
    final colors = context.appColors;
    final unavailable = featureService.isConfigUnavailable;
    final missingConfig = featureService.isMissingConfig;
    final title = unavailable
        ? missingConfig
            ? 'Workspace feature setup required'
            : 'Workspace configuration unavailable'
        : 'Loading workspace...';
    final message = unavailable
        ? missingConfig
            ? 'Feature settings are not initialized for this workspace. Ask the developer administrator to open App Control and apply a tier.'
            : 'We could not load the enabled features for this workspace. Check your connection and try again.'
        : 'Preparing your enabled modules and controls.';
    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Container(
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: colors.border),
                boxShadow: colors.panelShadow(),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      color: (unavailable ? colors.danger : colors.primary)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(
                      unavailable
                          ? Icons.cloud_off_rounded
                          : Icons.tune_rounded,
                      color: unavailable ? colors.danger : colors.primary,
                      size: 30,
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.textSecondary,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (unavailable)
                    FilledButton.icon(
                      onPressed: () =>
                          context.read<AppFeatureService>().restartListening(),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Retry'),
                    )
                  else
                    SizedBox(
                      width: 30,
                      height: 30,
                      child: CircularProgressIndicator(
                        strokeWidth: 3,
                        color: colors.primary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGlobalBranchSelector({bool compact = false}) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = userScope.branchIds.toSet().toList();
    final effectiveBranchId = branchFilter.effectiveSelectedBranchId(branchIds);
    final showSelector = branchIds.length > 1;
    final double nameMaxWidth = compact ? 92 : 120;

    if (branchIds.isEmpty) return const SizedBox.shrink();
    branchFilter.loadBranchNames(branchIds);

    if (!showSelector && effectiveBranchId != null) {
      return Container(
        margin: EdgeInsets.symmetric(horizontal: compact ? 2 : 4),
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: 6),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primary.withOpacity(0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: Theme.of(context).colorScheme.primary.withOpacity(0.2),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.store,
                size: compact ? 15 : 16,
                color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: nameMaxWidth),
              child: Text(
                branchFilter.getBranchName(effectiveBranchId),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w600,
                  fontSize: compact ? 11.5 : 12,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: EdgeInsets.symmetric(horizontal: compact ? 2 : 4),
      child: PopupMenuButton<String>(
        offset: const Offset(0, 45),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Container(
          padding:
              EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: 6),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.primary.withOpacity(0.08),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: Theme.of(context).colorScheme.primary.withOpacity(0.2),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.store,
                  size: compact ? 15 : 16,
                  color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: nameMaxWidth),
                child: Text(
                  effectiveBranchId == null
                      ? 'All Branches'
                      : branchFilter.getBranchName(effectiveBranchId),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                    fontSize: compact ? 11.5 : 12,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.arrow_drop_down,
                  color: Theme.of(context).colorScheme.primary, size: 18),
            ],
          ),
        ),
        itemBuilder: (context) => [
          PopupMenuItem<String>(
            value: BranchFilterService.allBranchesValue,
            child: Row(
              children: [
                Icon(
                  branchFilter.selectedBranchId == null
                      ? Icons.check_circle
                      : Icons.circle_outlined,
                  size: 18,
                  color: branchFilter.selectedBranchId == null
                      ? Theme.of(context).colorScheme.primary
                      : Colors.grey,
                ),
                const SizedBox(width: 10),
                const Text('All Branches'),
              ],
            ),
          ),
          const PopupMenuDivider(),
          ...branchIds.map((branchId) => PopupMenuItem<String>(
                value: branchId,
                child: Row(
                  children: [
                    Icon(
                      branchFilter.selectedBranchId == branchId
                          ? Icons.check_circle
                          : Icons.circle_outlined,
                      size: 18,
                      color: branchFilter.selectedBranchId == branchId
                          ? Theme.of(context).colorScheme.primary
                          : Colors.grey,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        branchFilter.getBranchName(branchId),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              )),
        ],
        onSelected: (value) {
          final sService =
              Provider.of<RestaurantStatusService>(context, listen: false);
          branchFilter.selectBranch(value);
          if (value != BranchFilterService.allBranchesValue) {
            sService.initialize(value,
                restaurantName: branchFilter.getBranchName(value));
          }
        },
      ),
    );
  }

  String _getScreenSubtitle(String title) {
    switch (title) {
      case 'Dashboard':
        return 'Track orders, riders, and revenue in real-time';
      case 'Inventory':
      case 'Stock':
        return 'Monitor stock levels, waste, and stocktakes';
      case 'Orders':
        return 'Monitor and manage real-time customer orders';
      case 'Procurement':
        return 'Manage purchase requests, orders, receiving, and suppliers';
      case 'Riders':
        return 'Track rider locations and delivery performance';
      case 'Assignments':
        return 'Manual rider assignment and tracking';
      case 'Suppliers':
        return 'Manage your procurement network and vendors';
      case 'Expenses':
        return 'Track and categorize business expenses';
      case 'Promotions':
        return 'Manage coupons, offers, combos, and campaign performance';
      case 'Customer Outreach':
        return 'Build customer audiences for WhatsApp, SMS, and email campaigns';
      case 'Sales Report':
        return 'Sales, channels, aggregators, customer behavior, and order trends';
      case 'Finance Report':
        return 'Profit and loss, food cost, cashflow, payroll, and deductions';
      case 'Operations Report':
        return 'Live order flow, staff attendance, riders, and service quality';
      case 'Central Kitchen':
        return 'Manage global production and distribution';
      case 'Staff Management':
        return 'Manage staff profiles, roles, shifts, and access';
      case 'Attendance':
        return 'Employee clock-in and attendance records';
      case 'Payroll':
        return 'Run payroll, review history, and manage pay rules';
      default:
        return '';
    }
  }

  Widget _buildAppBarButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    required Color primary,
    required BuildContext context,
    bool filled = false,
  }) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: filled
          ? ElevatedButton.icon(
              onPressed: onTap,
              icon: Icon(icon, size: 18),
              label: Text(label),
              style: ElevatedButton.styleFrom(
                backgroundColor: primary,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
            )
          : OutlinedButton.icon(
              onPressed: onTap,
              icon: Icon(icon, size: 18),
              label: Text(label),
              style: OutlinedButton.styleFrom(
                foregroundColor: primary,
                backgroundColor: primary.withValues(alpha: 0.08),
                side: BorderSide(color: colors.border),
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
            ),
    );
  }

  Widget _buildAppBarIconAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    required BuildContext context,
  }) {
    final colors = context.appColors;
    final primary = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.border),
              ),
              child: Icon(icon, color: primary, size: 20),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAppBarSearch(
      {required String hint,
      required BuildContext context,
      double width = 300}) {
    final searchService = context.watch<GlobalSearchService>();
    final colors = context.appColors;
    final compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final effectiveWidth = compactLarge ? math.min(width, 200.0) : width;
    return Container(
      width: effectiveWidth,
      margin: EdgeInsets.only(right: compactLarge ? 10 : 16),
      child: TextField(
        onChanged: (v) => searchService.updateQuery(v.trim().toLowerCase()),
        decoration: InputDecoration(
          hintText: hint,
          prefixIcon: Icon(Icons.search, color: colors.textMuted, size: 18),
          filled: true,
          fillColor: colors.surfaceSubtle,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none),
          contentPadding:
              const EdgeInsets.symmetric(vertical: 0, horizontal: 14),
          isDense: true,
        ),
        style: TextStyle(fontSize: compactLarge ? 13 : 14, color: colors.textPrimary),
      ),
    );
  }

  Widget _buildInventoryAppBarTabs(
    ScreenActionService service,
    BuildContext context,
  ) {
    final colors = context.appColors;
    final tabs = service.inventoryTabs;
    if (!service.shouldShowInventoryAppBarTabs || tabs.isEmpty) {
      return const SizedBox.shrink();
    }

    final availableWidth = MediaQuery.sizeOf(context).width;
    final showLabels = availableWidth >= 940;
    final maxWidth = tabs.length == 2
        ? (showLabels ? 320.0 : 118.0)
        : (showLabels ? 430.0 : 172.0);

    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      margin: const EdgeInsets.only(right: 8),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: tabs.map((tab) {
          final selected = service.selectedInventoryTabKey == tab.key;
          final foreground = selected ? Colors.white : colors.textSecondary;
          final background = selected ? colors.primary : Colors.transparent;

          return Flexible(
            child: Padding(
              padding: EdgeInsets.only(right: tab == tabs.last ? 0 : 4),
              child: Tooltip(
                message: tab.label,
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    onTap: () => service.selectInventoryTab(tab.key),
                    borderRadius: BorderRadius.circular(10),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      padding: EdgeInsets.symmetric(
                        horizontal: showLabels ? 10 : 9,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: background,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(tab.icon, size: 17, color: foreground),
                          if (showLabels) ...[
                            const SizedBox(width: 7),
                            Flexible(
                              child: Text(
                                tab.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: foreground,
                                  fontSize: 12,
                                  fontWeight: selected
                                      ? FontWeight.w800
                                      : FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  List<Widget> _getScreenActions(String title, BuildContext context) {
    Widget buildIconAction({
      required IconData icon,
      required String tooltip,
      required VoidCallback onTap,
    }) =>
        _buildAppBarIconAction(
          icon: icon,
          tooltip: tooltip,
          onPressed: onTap,
          context: context,
        );

    switch (title) {
      case 'Attendance':
      case 'Payroll':
      default:
        return [];
    }
  }

  void _handleAppNotificationNavigation(String routeKey, String entityId) {
    final normalized = routeKey.trim().toLowerCase();
    final features = context.read<AppFeatureService>();
    final routeRequirement =
        FeatureAccessMatrix.requirementForRouteKey(normalized);
    if (!routeRequirement.allows(features, isDevAdmin: false)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${routeRequirement.label} is not enabled for this tier.',
          ),
        ),
      );
      return;
    }
    if (normalized == 'manual_assignment' ||
        normalized == 'rider_assignment' ||
        normalized == 'assignments') {
      _openManualAssignmentOrder(entityId);
      return;
    }
    final targetTab = FeatureAccessMatrix.tabForRouteKey(normalized);
    _navigateToTab(targetTab);
  }

  PreferredSizeWidget _buildMobileAppBar(
    String appBarTitle,
    RestaurantStatusService statusService,
  ) {
    final colors = context.appColors;
    final primary = colors.primary;
    final subtitle = _getScreenSubtitle(appBarTitle);
    final actions = _mobileOverflowActions(appBarTitle, statusService);

    return AppBar(
      toolbarHeight: 70,
      elevation: 0,
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      leading: _showDashboardReturn && appBarTitle != 'Dashboard'
          ? IconButton(
              tooltip: 'Back to Dashboard',
              onPressed: () => _navigateToTab(AppTab.dashboard),
              icon: Icon(Icons.arrow_back_rounded, color: primary),
            )
          : null,
      titleSpacing: _showDashboardReturn ? 0 : 16,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            appBarTitle == 'Dashboard' ? 'Dashboard' : appBarTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: primary,
              fontSize: 19,
              fontWeight: FontWeight.w900,
              letterSpacing: 0,
            ),
          ),
          if (subtitle.isNotEmpty)
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
        ],
      ),
      actions: [
        Consumer<KioskModeProvider>(
          builder: (context, kioskMode, _) {
            if (!kioskMode.isBrowserFullscreenSupported) {
              return const SizedBox.shrink();
            }
            return IconButton(
              tooltip: kioskMode.isBrowserFullscreen
                  ? 'Exit Fullscreen'
                  : 'Fullscreen (Hide Browser & Taskbar)',
              onPressed: () {
                kioskMode.toggleBrowserFullscreen();
              },
              icon: Icon(
                kioskMode.isBrowserFullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                color: primary,
              ),
            );
          },
        ),
        AppNotificationBell(onNavigate: _handleAppNotificationNavigation),
        IconButton(
          tooltip: 'Branch',
          onPressed: () => _showMobileBranchSheet(statusService),
          icon: Icon(Icons.storefront_rounded, color: primary),
        ),
        PopupMenuButton<int>(
          tooltip: 'More actions',
          icon: Icon(Icons.more_vert_rounded, color: primary),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          onSelected: (index) => actions[index].onTap(),
          itemBuilder: (context) => [
            for (var i = 0; i < actions.length; i++)
              PopupMenuItem<int>(
                value: i,
                child: Row(
                  children: [
                    Icon(
                      actions[i].icon,
                      size: 20,
                      color: actions[i].danger ? colors.danger : colors.primary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        actions[i].label,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Divider(height: 1, color: colors.border),
      ),
    );
  }

  List<_MobileOverflowAction> _mobileOverflowActions(
    String appBarTitle,
    RestaurantStatusService statusService,
  ) {
    final featureService = context.read<AppFeatureService>();
    final actions = <_MobileOverflowAction>[];

    void add({
      required String label,
      required IconData icon,
      required VoidCallback onTap,
      bool danger = false,
    }) {
      actions.add(_MobileOverflowAction(
        label: label,
        icon: icon,
        onTap: onTap,
        danger: danger,
      ));
    }

    void addExport(Set<String>? sections, {String label = 'Export Report'}) {
      add(
        label: label,
        icon: Icons.download_rounded,
        onTap: () => _showExportReport(preSelectedSections: sections),
      );
    }

    if (appBarTitle == 'Dashboard') {
      addExport(null);
    } else if (appBarTitle == 'Inventory' || appBarTitle == 'Stock' || _currentTabIsInventory) {
      if (FeatureAccessMatrix.requirementForScreenAction(
        ScreenAction.quickStockIn,
      ).allows(featureService, isDevAdmin: false)) {
        add(
          label: 'Quick Stock-In',
          icon: Icons.qr_code_scanner_rounded,
          onTap: () => _triggerScreenAction(ScreenAction.quickStockIn),
        );
      }
      add(
        label: 'Bulk Upload',
        icon: Icons.cloud_upload_rounded,
        onTap: () {
          final userScope = context.read<UserScopeService>();
          final branchFilter = context.read<BranchFilterService>();
          final branchNames = <String, String>{};
          for (final id in userScope.branchIds) {
            branchNames[id] = branchFilter.getBranchName(id);
          }
          showBulkUploadStudio(
            context,
            service: BulkImportService(),
            availableBranchIds: userScope.branchIds,
            branchNames: branchNames,
          );
        },
      );
      if (FeatureAccessMatrix.requirementForReportSection('inventory_stock')
          .allows(featureService, isDevAdmin: false)) {
        addExport({'inventory'}, label: 'Export Inventory');
      }
    } else if (appBarTitle == 'Orders') {
      addExport({'orders'}, label: 'Export Orders');
    } else if (appBarTitle == 'Procurement') {
      add(
        label: 'New Procurement',
        icon: Icons.add_shopping_cart_rounded,
        onTap: () => _triggerScreenAction(ScreenAction.newPurchaseOrder),
      );
    } else if (appBarTitle == 'Suppliers') {
      add(
        label: 'Import Suppliers',
        icon: Icons.upload_file_rounded,
        onTap: () => _triggerScreenAction(ScreenAction.importSuppliers),
      );
      add(
        label: 'Add Supplier',
        icon: Icons.person_add_alt_1_rounded,
        onTap: () => _triggerScreenAction(ScreenAction.addSupplier),
      );
    } else if (appBarTitle == 'Expenses') {
      addExport({'expense_summary', 'cash_flow'}, label: 'Export Expenses');
      add(
        label: 'Budgets',
        icon: Icons.savings_rounded,
        onTap: () => _triggerScreenAction(ScreenAction.setBudgets),
      );
      add(
        label: 'New Expense',
        icon: Icons.add_card_rounded,
        onTap: () => _triggerScreenAction(ScreenAction.newExpense),
      );
    } else if (appBarTitle == 'Promotions') {
      addExport(
        {'promotions_performance', 'customer_summary'},
        label: 'Export Promotions',
      );
    } else if (appBarTitle == 'Customer Outreach') {
      addExport(
        {'customer_summary', 'promotions_performance', 'order_details'},
        label: 'Export Customers',
      );
    } else if (appBarTitle == 'Central Kitchen') {
      add(
        label: 'New Transfer',
        icon: Icons.add_road_rounded,
        onTap: () => _triggerScreenAction(ScreenAction.newTransfer),
      );
    } else if (appBarTitle == 'Sales Report') {
      addExport({
        'sales_summary',
        'revenue_by_source',
        'aggregator_summary',
        'item_wise_sales',
        'supplier_summary',
      });
    } else if (appBarTitle == 'Finance Report') {
      addExport({
        'cash_flow',
        'balance_sheet',
        'expense_summary',
        'payroll_summary',
        'profit_margin',
        'supplier_summary',
      });
    } else if (appBarTitle == 'Operations Report') {
      addExport({'order_details', 'staff_summary', 'ck_transfers'});
    } else if (appBarTitle == 'Staff Management') {
      add(
        label: 'Add Staff',
        icon: Icons.person_add_rounded,
        onTap: () => _triggerScreenAction(ScreenAction.addStaff),
      );
    } else if (appBarTitle == 'Attendance') {
      addExport({'attendance'}, label: 'Export Attendance');
    }

    add(
      label:
          statusService.isOpen ? 'Close Restaurant' : 'Open Restaurant',
      icon: statusService.isOpen
          ? Icons.power_settings_new_rounded
          : Icons.storefront_rounded,
      danger: statusService.isOpen,
      onTap: () {
        if (context.read<UserScopeService>().branchIds.length > 1) {
          _showBranchSelectorForToggle();
        } else {
          _showStatusChangeConfirmation(!statusService.isOpen);
        }
      },
    );

    final currentSelectedBranch = branchFilter.effectiveSelectedBranchId(userScope.branchIds);
    if (currentSelectedBranch != null && currentSelectedBranch.isNotEmpty) {
      add(
        label: 'Aggregator Status',
        icon: Icons.delivery_dining_rounded,
        onTap: () {
          showAggregatorStoreStatusSheet(context, currentSelectedBranch);
        },
      );
    }

    if (FeatureAccessMatrix.forTab(AppTab.attendance)
        .allows(featureService, isDevAdmin: false)) {
      add(
        label: 'Attendance',
        icon: Icons.fingerprint_rounded,
        onTap: () => _navigateToTab(AppTab.attendance),
      );
    }

    if (const FeatureAccessRequirement(
      label: 'Ask Qore',
      anyOf: [FeatureKey('ai', 'ask_qore')],
    ).allowsOperational(featureService)) {
      add(
        label: 'Ask Qore',
        icon: Icons.auto_awesome_rounded,
        onTap: () {
          if (!_guardFeatureRequirement(const FeatureAccessRequirement(
            label: 'Ask Qore',
            anyOf: [FeatureKey('ai', 'ask_qore')],
          ))) {
            return;
          }
          AskQoreChatSheet.show(context);
        },
      );
    }

    if (FeatureAccessMatrix.forTab(AppTab.settings)
        .allows(featureService, isDevAdmin: false)) {
      add(
        label: 'Settings',
        icon: Icons.settings_rounded,
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const SettingsScreen()),
        ),
      );
    }

    add(
      label: 'Help',
      icon: Icons.help_outline_rounded,
      onTap: () => HelpCenterDialog.show(context),
    );

    return actions;
  }

  void _showMobileBranchSheet(RestaurantStatusService statusService) {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final branchIds = userScope.branchIds.toSet().toList(growable: false);
    if (branchIds.isEmpty) return;
    branchFilter.loadBranchNames(branchIds);

    showQoreMobileBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final selected =
            branchFilter.effectiveSelectedBranchId(userScope.branchIds);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              QoreMobileHeader(
                title: 'Branch',
                subtitle: selected == null
                    ? 'All branches selected'
                    : branchFilter.getBranchName(selected),
                icon: Icons.storefront_rounded,
                actions: [
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              _buildMobileBranchTile(
                sheetContext,
                label: 'All Branches',
                selected: selected == null,
                onTap: () {
                  branchFilter
                      .selectBranch(BranchFilterService.allBranchesValue);
                  Navigator.of(sheetContext).pop();
                },
              ),
              for (final branchId in branchIds)
                _buildMobileBranchTile(
                  sheetContext,
                  label: branchFilter.getBranchName(branchId),
                  selected: selected == branchId,
                  onTap: () {
                    branchFilter.selectBranch(branchId);
                    statusService.initialize(
                      branchId,
                      restaurantName: branchFilter.getBranchName(branchId),
                    );
                    Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMobileBranchTile(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.12)
            : colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          leading: Icon(
            selected ? Icons.check_circle_rounded : Icons.circle_outlined,
            color: selected ? colors.primary : colors.textMuted,
          ),
          title: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? colors.primary : colors.textPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
          onTap: onTap,
        ),
      ),
    );
  }

  double _getAppBarMinContentWidth(
    BuildContext context,
    String appBarTitle,
    AppFeatureService featureService,
  ) {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final canAskQore = const FeatureAccessRequirement(
      label: 'Ask Qore',
      anyOf: [FeatureKey('ai', 'ask_qore')],
    ).allowsOperational(featureService);
    final canUseAttendanceClock = FeatureAccessMatrix.forTab(AppTab.attendance)
        .allows(featureService, isDevAdmin: false);

    double width = compactLarge ? 210 : 320; // Title, subtitle, padding
    if (_showDashboardReturn && appBarTitle != 'Dashboard') {
      width += compactLarge ? 140 : 170;
    }

    // Screen specific action buttons / search bars
    final double searchDelta = compactLarge ? -100 : 0;
    if (appBarTitle == 'Dashboard') width += 60;
    if (appBarTitle == 'Inventory' || appBarTitle == 'Stock' || _currentTabIsInventory) {
      width += compactLarge ? 380 : 460;
    }
    if (appBarTitle == 'Staff Management') width += 150;
    if (appBarTitle == 'Orders') width += 320 + searchDelta;
    if (appBarTitle == 'Procurement') width += 420 + searchDelta;
    if (appBarTitle == 'Riders') width += 390 + searchDelta;
    if (appBarTitle == 'Assignments') width += 260 + searchDelta;
    if (appBarTitle == 'Suppliers') width += 540 + (compactLarge ? -60 : 0);
    if (appBarTitle == 'Expenses') width += 560 + searchDelta;
    if (appBarTitle == 'Promotions') width += 80;
    if (appBarTitle == 'Customer Outreach') width += 80;
    if (appBarTitle == 'Central Kitchen') width += 400 + searchDelta;
    if (appBarTitle.contains('Report') || appBarTitle == 'Analytics') width += 80;

    // Global trailing controls
    if (_hasPosAndKdsAccess) width += compactLarge ? 124 : 160;
    if (_currentTabIsPosOrKds) width += 46;
    width += 48; // Notifications
    if (canAskQore) width += 46;
    if (canUseAttendanceClock) width += compactLarge ? 105 : 140;
    if (userScope.role != 'sales' &&
        userScope.role != 'sales_agent' &&
        appBarTitle != 'App Control' &&
        appBarTitle != 'Client Onboarding') {
      width += compactLarge ? 132 : 170; // Branch selector
      if (branchFilter.effectiveSelectedBranchId(userScope.branchIds) != null) {
        width += compactLarge ? 86 : 120; // Restaurant toggle
        width += compactLarge ? 112 : 140; // Aggregator dropdown
      }
    }
    return compactLarge ? width : math.max(width, 1100.0);
  }

  PreferredSizeWidget _buildAppBar(
      String appBarTitle, RestaurantStatusService statusService,
      {bool isMobile = true, Color? backgroundColor}) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final screenActionService = context.watch<ScreenActionService>();
    final featureService = context.read<AppFeatureService>();
    final canAskQore = const FeatureAccessRequirement(
      label: 'Ask Qore',
      anyOf: [FeatureKey('ai', 'ask_qore')],
    ).allowsOperational(featureService);
    final canUseAttendanceClock = FeatureAccessMatrix.forTab(AppTab.attendance)
        .allows(featureService, isDevAdmin: false);
    final subtitle = _getScreenSubtitle(appBarTitle);
    final pageActions = _getScreenActions(appBarTitle, context);
    final bool compactLarge =
        !isMobile && ResponsiveHelper.isCompactWithinLarge(context);
    final bool hasBottomRow = !isMobile && pageActions.isNotEmpty;
    final colors = context.appColors;
    final primary = colors.primary;
    final canRunQuickStockIn = FeatureAccessMatrix.requirementForScreenAction(
      ScreenAction.quickStockIn,
    ).allows(featureService, isDevAdmin: false);
    final canExportInventory =
        FeatureAccessMatrix.requirementForReportSection('inventory_stock')
            .allows(featureService, isDevAdmin: false);

    return AppBar(
      toolbarHeight: isMobile ? kToolbarHeight : (compactLarge ? 64 : 80),
      titleSpacing: isMobile ? null : (compactLarge ? 16 : 24),
      centerTitle: isMobile,
      elevation: 0,
      backgroundColor: backgroundColor,
      primary: isMobile,
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            isMobile ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          Text(
            appBarTitle == 'Dashboard' ? 'Dashboard Overview' : appBarTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: primary,
              fontWeight: FontWeight.bold,
              fontSize: isMobile ? 20 : (compactLarge ? 21 : 26),
              letterSpacing: 0,
            ),
          ),
          if (!isMobile && subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compactLarge ? 12 : 14,
                  color: colors.textMuted,
                  fontWeight: FontWeight.normal,
                ),
              ),
            ),
        ],
      ),
      actions: [
        if (!isMobile && _showDashboardReturn && appBarTitle != 'Dashboard')
          TextButton.icon(
            onPressed: () => _navigateToTab(AppTab.dashboard),
            icon: Icon(Icons.arrow_back_rounded, color: primary, size: 20),
            label: Text(
              'Back to Dashboard',
              style: TextStyle(
                color: primary,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
          ),
        if (appBarTitle == 'Dashboard' ||
            appBarTitle == 'Inventory' ||
            appBarTitle == 'Stock' ||
            _currentTabIsInventory ||
            appBarTitle == 'Orders' ||
            appBarTitle == 'Procurement' ||
            appBarTitle == 'Riders' ||
            appBarTitle == 'Assignments' ||
            appBarTitle == 'Suppliers' ||
            appBarTitle == 'Expenses' ||
            appBarTitle == 'Analytics' ||
            appBarTitle == 'Sales Report' ||
            appBarTitle == 'Finance Report' ||
            appBarTitle == 'Operations Report' ||
            appBarTitle == 'Promotions' ||
            appBarTitle == 'Customer Outreach' ||
            appBarTitle == 'Central Kitchen' ||
            appBarTitle == 'Staff Management' ||
            appBarTitle == 'Attendance') ...[
          if (appBarTitle == 'Dashboard')
            IconButton(
              onPressed: () => _showExportReport(),
              tooltip: 'Export Report',
              icon: Icon(
                Icons.download_rounded,
                color: Theme.of(context).colorScheme.primary,
                size: 22,
              ),
            ),
          if (appBarTitle == 'Inventory' ||
              appBarTitle == 'Stock' ||
              _currentTabIsInventory) ...[
            if (canRunQuickStockIn)
              TextButton.icon(
                onPressed: () =>
                    _triggerScreenAction(ScreenAction.quickStockIn),
                icon: Icon(Icons.qr_code_scanner,
                    color: Theme.of(context).colorScheme.primary, size: 20),
                label: Text(
                  'Quick Stock-In',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ),
            if (!isMobile)
              _buildAppBarButton(
                icon: Icons.cloud_upload_rounded,
                label: 'Bulk Upload',
                primary: Theme.of(context).colorScheme.primary,
                context: context,
                onTap: () {
                  final userScope = context.read<UserScopeService>();
                  final branchFilter = context.read<BranchFilterService>();
                  final branchNames = <String, String>{};
                  for (final id in userScope.branchIds) {
                    branchNames[id] = branchFilter.getBranchName(id);
                  }
                  showBulkUploadStudio(
                    context,
                    service: BulkImportService(),
                    availableBranchIds: userScope.branchIds,
                    branchNames: branchNames,
                  );
                },
              )
            else
              _buildAppBarIconAction(
                onPressed: () {
                  final userScope = context.read<UserScopeService>();
                  final branchFilter = context.read<BranchFilterService>();
                  final branchNames = <String, String>{};
                  for (final id in userScope.branchIds) {
                    branchNames[id] = branchFilter.getBranchName(id);
                  }
                  showBulkUploadStudio(
                    context,
                    service: BulkImportService(),
                    availableBranchIds: userScope.branchIds,
                    branchNames: branchNames,
                  );
                },
                icon: Icons.cloud_upload_rounded,
                tooltip: 'Bulk Upload',
                context: context,
              ),
            if (canExportInventory)
              _buildAppBarIconAction(
                onPressed: () =>
                    _showExportReport(preSelectedSections: {'inventory'}),
                icon: Icons.download_rounded,
                tooltip: 'Export Inventory',
                context: context,
              ),
            if (!isMobile && screenActionService.shouldShowInventoryAppBarTabs)
              _buildInventoryAppBarTabs(screenActionService, context),
          ],
          if (appBarTitle == 'Staff Management')
            _buildAppBarIconAction(
              onPressed: () => _triggerScreenAction(ScreenAction.addStaff),
              icon: Icons.person_add_alt_1_rounded,
              tooltip: 'Add Staff',
              context: context,
            ),
          if (appBarTitle == 'Orders') ...[
            if (!isMobile)
              _buildAppBarSearch(
                  hint: 'Search order, customer, phone...', context: context),
            _buildAppBarIconAction(
              onPressed: () =>
                  _showExportReport(preSelectedSections: {'orders'}),
              icon: Icons.download_rounded,
              tooltip: 'Export Orders',
              context: context,
            ),
          ],
          if (appBarTitle == 'Procurement') ...[
            if (!isMobile)
              _buildAppBarSearch(
                  hint: 'Search request, PO #, supplier...', context: context),
            _buildAppBarButton(
              icon: Icons.add,
              label: 'New Procurement',
              filled: true,
              onTap: () => _triggerScreenAction(ScreenAction.newPurchaseOrder),
              primary: Theme.of(context).colorScheme.primary,
              context: context,
            ),
          ],
          if (appBarTitle == 'Riders') ...[
            if (!isMobile)
              _buildAppBarSearch(
                  hint: 'Search rider name...', context: context),
            _buildAppBarButton(
              icon: Icons.person_add,
              label: 'Add Rider',
              filled: true,
              onTap: () => _triggerScreenAction(ScreenAction.addRider),
              primary: Theme.of(context).colorScheme.primary,
              context: context,
            ),
          ],
          if (appBarTitle == 'Assignments') ...[
            if (!isMobile)
              _buildAppBarSearch(
                  hint: 'Search order, customer, phone...', context: context),
          ],
          if (appBarTitle == 'Suppliers') ...[
            if (!isMobile)
              _buildAppBarSearch(
                  hint: 'Search supplier or ingredient...',
                  width: 260,
                  context: context),
            _buildAppBarButton(
              icon: Icons.upload_file_rounded,
              label: 'Import',
              onTap: () => _triggerScreenAction(ScreenAction.importSuppliers),
              primary: Theme.of(context).colorScheme.primary,
              context: context,
            ),
            _buildAppBarButton(
              icon: Icons.add,
              label: 'Add Supplier',
              filled: true,
              onTap: () => _triggerScreenAction(ScreenAction.addSupplier),
              primary: Theme.of(context).colorScheme.primary,
              context: context,
            ),
          ],
          if (appBarTitle == 'Expenses') ...[
            if (!isMobile)
              _buildAppBarSearch(hint: 'Search expenses...', context: context),
            _buildAppBarIconAction(
              onPressed: () => _showExportReport(
                  preSelectedSections: {'expense_summary', 'cash_flow'}),
              icon: Icons.download_rounded,
              tooltip: 'Export Expenses',
              context: context,
            ),
            _buildAppBarButton(
              icon: Icons.settings,
              label: 'Budgets',
              onTap: () => _triggerScreenAction(ScreenAction.setBudgets),
              primary: Theme.of(context).colorScheme.primary,
              context: context,
            ),
            _buildAppBarButton(
              icon: Icons.add,
              label: 'New Expense',
              filled: true,
              onTap: () => _triggerScreenAction(ScreenAction.newExpense),
              primary: Theme.of(context).colorScheme.primary,
              context: context,
            ),
          ],
          if (appBarTitle == 'Promotions') ...[
            _buildAppBarIconAction(
              onPressed: () => _showExportReport(preSelectedSections: {
                'promotions_performance',
                'customer_summary',
              }),
              icon: Icons.download_rounded,
              tooltip: 'Export Promotions',
              context: context,
            ),
          ],
          if (appBarTitle == 'Customer Outreach') ...[
            _buildAppBarIconAction(
              onPressed: () => _showExportReport(preSelectedSections: {
                'customer_summary',
                'promotions_performance',
                'order_details',
              }),
              icon: Icons.download_rounded,
              tooltip: 'Export Customers',
              context: context,
            ),
          ],
          if (appBarTitle == 'Central Kitchen') ...[
            if (!isMobile)
              _buildAppBarSearch(hint: 'Search transfers...', context: context),
            _buildAppBarButton(
              icon: Icons.add,
              label: 'New Transfer',
              filled: true,
              onTap: () => _triggerScreenAction(ScreenAction.newTransfer),
              primary: Theme.of(context).colorScheme.primary,
              context: context,
            ),
          ],
          if (appBarTitle == 'Analytics' ||
              appBarTitle == 'Sales Report' ||
              appBarTitle == 'Finance Report' ||
              appBarTitle == 'Operations Report') ...[
            _buildAppBarIconAction(
              onPressed: () => _showExportReport(
                preSelectedSections: {
                  if (appBarTitle == 'Sales Report') ...{
                    'sales_summary',
                    'revenue_by_source',
                    'aggregator_summary',
                    'item_wise_sales',
                    'supplier_summary',
                  } else if (appBarTitle == 'Finance Report') ...{
                    'cash_flow',
                    'balance_sheet',
                    'expense_summary',
                    'payroll_summary',
                    'profit_margin',
                    'supplier_summary',
                  } else if (appBarTitle == 'Operations Report') ...{
                    'order_details',
                    'staff_summary',
                    'ck_transfers',
                  }
                },
              ),
              icon: Icons.download_rounded,
              tooltip: 'Export Report',
              context: context,
            ),
          ],
          if (appBarTitle == 'Attendance')
            _buildAppBarIconAction(
              onPressed: () => _showExportReport(
                preSelectedSections: {'attendance'},
              ),
              icon: Icons.download_rounded,
              tooltip: 'Export Report',
              context: context,
            ),
          Container(
            height: 24,
            width: 1,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            color: Theme.of(context).dividerColor,
          ),
        ],
        if (_hasPosAndKdsAccess)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: compactLarge ? 2 : 4),
            child: _buildPosKdsSwitchButton(
              context,
              colors,
              compact: compactLarge,
            ),
          ),
        if (!isMobile)
          Consumer<KioskModeProvider>(
            builder: (context, kioskMode, _) {
              if (!kioskMode.isBrowserFullscreenSupported) {
                return const SizedBox.shrink();
              }
              return _buildAppBarIconAction(
                onPressed: () {
                  kioskMode.toggleBrowserFullscreen();
                },
                icon: kioskMode.isBrowserFullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                tooltip: kioskMode.isBrowserFullscreen
                    ? 'Exit Fullscreen'
                    : 'Fullscreen (Hide Browser & Taskbar)',
                context: context,
              );
            },
          ),
        if (!isMobile)
          AppNotificationBell(
            onNavigate: _handleAppNotificationNavigation,
          ),
        if (canAskQore)
          IconButton(
            tooltip: 'Ask Qore AI',
            onPressed: () {
              final requirement = const FeatureAccessRequirement(
                label: 'Ask Qore',
                anyOf: [FeatureKey('ai', 'ask_qore')],
              );
              if (!_guardFeatureRequirement(requirement)) return;
              AskQoreChatSheet.show(context);
            },
            icon: Icon(Icons.auto_awesome,
                color: Theme.of(context).colorScheme.primary),
          ),
        if (canUseAttendanceClock)
          MyTimeClockWidget(compact: compactLarge ? true : null),
        if (userScope.role != 'sales' && userScope.role != 'sales_agent' && appBarTitle != 'App Control' && appBarTitle != 'Client Onboarding') ...[
          _buildGlobalBranchSelector(compact: compactLarge),
          if (branchFilter.effectiveSelectedBranchId(userScope.branchIds) != null) ...[
            Padding(
              padding: EdgeInsets.symmetric(horizontal: compactLarge ? 4.0 : 8.0),
              child: _buildRestaurantToggle(statusService),
            ),
            if (!isMobile)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: compactLarge ? 2.0 : 4.0),
                child: AggregatorStoreStatusDropdown(
                  isCompact: ResponsiveHelper.viewportSizeOf(context).width < 1180,
                ),
              ),
          ],
        ],
        if (isMobile &&
            userScope.can(Permissions.canManageSettings) &&
            FeatureAccessMatrix.forTab(AppTab.settings).allowsOperational(
              context.read<AppFeatureService>(),
            ))
          Padding(
            padding: const EdgeInsets.only(right: 8.0),
            child: IconButton(
              tooltip: 'Settings',
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                );
              },
              icon: Icon(
                Icons.settings_rounded,
                size: 22,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        if (appBarTitle == 'Zayka Sales Portal') ...[
          Padding(
            padding: const EdgeInsets.only(right: 8.0),
            child: _buildSidebarProfileButton(userScope, Theme.of(context).brightness == Brightness.dark),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 16.0),
            child: _buildSidebarLogoutButton(context.read<AuthService>()),
          ),
        ],
      ],
      bottom: hasBottomRow
          ? PreferredSize(
              preferredSize: Size.fromHeight(compactLarge ? 52 : 60),
              child: Container(
                padding: EdgeInsets.only(
                  left: compactLarge ? 16 : 24,
                  right: compactLarge ? 16 : 24,
                  bottom: compactLarge ? 10 : 16,
                ),
                child: Row(
                  children: pageActions,
                ),
              ),
            )
          : null,
    );
  }

  Widget _buildKioskScaffold() {
    final kioskTabs = _visibleTabs
        .where((tab) => tab == AppTab.pos || tab == AppTab.kitchenDisplay)
        .toList();

    return Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          Consumer<KioskModeProvider>(
            builder: (context, kioskMode, _) {
              if (!kioskMode.isKioskUser ||
                  !kioskMode.isBrowserFullscreenSupported ||
                  kioskMode.isBrowserFullscreen) {
                return const SizedBox.shrink();
              }
              return Material(
                color: const Color(0xFFB45309),
                child: InkWell(
                  onTap: () => kioskMode.enterBrowserFullscreen(),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.fullscreen_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        SizedBox(width: 8),
                        Text(
                          'POS Fullscreen Required — Tap to Enter Full Screen',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          if (kioskTabs.length > 1)
            _buildKioskTabBar(kioskTabs),
          Expanded(
            child: _screens[_currentIndex],
          ),
        ],
      ),
    );
  }

  Widget _buildKioskTabBar(List<AppTab> kioskTabs) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF18181B) : const Color(0xFF0F172A),
        border: Border(
          bottom: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.15)
                : Colors.white.withValues(alpha: 0.1),
            width: 1,
          ),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.primary.withValues(alpha: 0.4)),
            ),
            child: Icon(Icons.soup_kitchen_rounded, color: colors.primary, size: 20),
          ),
          const SizedBox(width: 10),
          const Text(
            'Zayka Kiosk',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: 16,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: kioskTabs.map((tab) {
                  final int screenIndex = _indexForTab(tab);
                  final bool isSelected = _currentIndex == screenIndex;
                  final String label = tab == AppTab.pos
                      ? 'POS Terminal'
                      : context.read<AppConfigService>().kdsLabel;
                  final IconData icon = tab == AppTab.pos
                      ? Icons.point_of_sale_rounded
                      : Icons.kitchen_rounded;

                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            _currentIndex = screenIndex;
                          });
                        },
                        borderRadius: BorderRadius.circular(12),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? colors.primary
                                : Colors.white.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected
                                  ? colors.primary
                                  : Colors.white.withValues(alpha: 0.35),
                              width: 1.5,
                            ),
                            boxShadow: isSelected
                                ? [
                                    BoxShadow(
                                      color: colors.primary.withValues(alpha: 0.4),
                                      blurRadius: 10,
                                      offset: const Offset(0, 3),
                                    )
                                  ]
                                : [],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                icon,
                                size: 16,
                                color: isSelected
                                    ? Colors.white
                                    : Colors.white.withValues(alpha: 0.9),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                label,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          Consumer<KioskModeProvider>(
            builder: (context, kioskMode, _) {
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (kioskMode.isBrowserFullscreenSupported &&
                      (!kioskMode.isKioskUser ||
                          !kioskMode.isBrowserFullscreen))
                    IconButton(
                      tooltip: kioskMode.isKioskUser
                          ? 'Enter Full Screen'
                          : (kioskMode.isBrowserFullscreen
                              ? 'Exit Fullscreen'
                              : 'Fullscreen (Hide Browser & Taskbar)'),
                      icon: Icon(
                        (!kioskMode.isKioskUser &&
                                kioskMode.isBrowserFullscreen)
                            ? Icons.fullscreen_exit_rounded
                            : Icons.fullscreen_rounded,
                        color: Colors.white70,
                      ),
                      onPressed: () {
                        if (kioskMode.isKioskUser) {
                          kioskMode.enterBrowserFullscreen();
                        } else {
                          kioskMode.toggleBrowserFullscreen();
                        }
                      },
                    ),
                  if (!kioskMode.isKioskUser)
                    IconButton(
                      tooltip: 'Exit Fullscreen Kiosk',
                      icon: const Icon(Icons.close_fullscreen_rounded,
                          color: Colors.white70),
                      onPressed: () {
                        kioskMode.exitAllFullscreen();
                      },
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  bool get _hasPosAndKdsAccess =>
      _visibleTabs.contains(AppTab.pos) &&
      _visibleTabs.contains(AppTab.kitchenDisplay);

  Widget _buildPosKdsSwitchButton(
    BuildContext context,
    dynamic colors, {
    bool compact = false,
  }) {
    if (!_hasPosAndKdsAccess) return const SizedBox.shrink();

    final currentTab = _currentIndex >= 0 && _currentIndex < _visibleTabs.length
        ? _visibleTabs[_currentIndex]
        : AppTab.pos;
    final targetTab =
        currentTab == AppTab.pos ? AppTab.kitchenDisplay : AppTab.pos;
    final targetIndex = _indexForTab(targetTab);
    final kdsLabel = context.read<AppConfigService>().kdsLabel;
    final targetLabel = targetTab == AppTab.pos ? 'POS' : kdsLabel;
    final targetIcon = targetTab == AppTab.pos
        ? Icons.point_of_sale_rounded
        : Icons.soup_kitchen_rounded;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          setState(() {
            _currentIndex = targetIndex;
          });
        },
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 9 : 12,
            vertical: compact ? 5 : 6,
          ),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: isDark ? 0.2 : 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: colors.primary.withValues(alpha: isDark ? 0.5 : 0.35),
              width: 1.5,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(targetIcon, size: compact ? 15 : 16, color: colors.primary),
              SizedBox(width: compact ? 4 : 6),
              Text(
                'Switch to $targetLabel',
                style: TextStyle(
                  color: colors.primary,
                  fontWeight: FontWeight.w800,
                  fontSize: compact ? 11.5 : 12.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final authService = context.read<AuthService>();
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = context.appColors;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final double expandedWidth = compactLarge ? 236 : 280;
    final double collapsedWidth = compactLarge ? 72 : 80;
    final double sidebarMargin = compactLarge ? 10 : 16;
    final double sidebarRadius = compactLarge ? 20 : 24;
    final double horizontalPadding =
        _isSidebarCollapsed ? 0 : (compactLarge ? 10 : 16);

    final Color sidebarBg = colors.surface;
    final Color glassBorder = colors.border;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      width: _isSidebarCollapsed ? collapsedWidth : expandedWidth,
      margin: EdgeInsets.all(sidebarMargin),
      decoration: BoxDecoration(
        color: sidebarBg,
        borderRadius: BorderRadius.circular(sidebarRadius),
        border: Border.all(
          color: glassBorder, // Removed the harsh black border
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(sidebarRadius),
        child: Column(
          children: [
            _buildModernSidebarHeader(isDark),
            Divider(height: 1, color: colors.border, thickness: 0.5),
            Expanded(
              child: ListView.builder(
                padding: EdgeInsets.symmetric(
                  vertical: compactLarge ? 10 : 16,
                  horizontal: horizontalPadding,
                ),
                itemCount: _menuLayout.length,
                itemBuilder: (context, index) {
                  final node = _menuLayout[index];

                  if (node is AppTab) {
                    final screenConfig = _allScreens[node];
                    if (screenConfig == null) return const SizedBox.shrink();

                    if (!_canAccessTab(node, userScope)) {
                      return const SizedBox.shrink();
                    }

                    final actualIndex = _screens.indexOf(screenConfig.screen);
                    if (actualIndex == -1) return const SizedBox.shrink();

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _buildModernSidebarItem(screenConfig.navItem,
                          _currentIndex == actualIndex, actualIndex, isDark),
                    );
                  } else if (node is SidebarSection) {
                    return _buildExpandableSection(node, userScope, isDark);
                  }
                  return const SizedBox.shrink();
                },
              ),
            ),
            if (userScope.isDevAdmin) _buildDevControlItem(isDark),
            Divider(height: 1, color: colors.border, thickness: 0.5),
            _buildModernSidebarFooter(isDark, userScope, authService),
          ],
        ),
      ),
    );
  }

  Widget _buildModernSidebarHeader(bool isDark) {
    final colors = context.appColors;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final double expandedWidth = compactLarge ? 236 : 280;
    final double collapsedWidth = compactLarge ? 72 : 80;
    final double horizontalPadding =
        _isSidebarCollapsed ? 0 : (compactLarge ? 14 : 24);
    final double logoSize = compactLarge ? 36 : 40;
    final double headerInnerWidth = _isSidebarCollapsed
        ? collapsedWidth
        : expandedWidth - (horizontalPadding * 2);
    return Container(
      height: 80,
      padding: EdgeInsets.symmetric(
        horizontal: horizontalPadding,
        vertical: 12,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: SizedBox(
          width: headerInnerWidth,
          child: Row(
            mainAxisAlignment: _isSidebarCollapsed
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              if (!_isSidebarCollapsed) ...[
                Container(
                  width: logoSize,
                  height: logoSize,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(
                      colors: [
                        colors.primary.withValues(alpha: 0.7),
                        colors.primary,
                      ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: colors.primary.withValues(alpha: 0.3),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.asset(
                      'assets/chowking.webp',
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Qore',
                        style: TextStyle(
                          fontSize: compactLarge ? 22 : 24,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0,
                          color: colors.textPrimary,
                        ),
                      ),
                      Text(
                        'Operating System',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: compactLarge ? 1.2 : 2,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                GestureDetector(
                  onTap: () => setState(() => _isSidebarCollapsed = false),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      gradient: LinearGradient(
                        colors: [
                          colors.primary.withValues(alpha: 0.7),
                          colors.primary,
                        ],
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.asset(
                        'assets/chowking.webp',
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
              ],
              if (!_isSidebarCollapsed)
                IconButton(
                  onPressed: () => setState(
                      () => _isSidebarCollapsed = !_isSidebarCollapsed),
                  icon: Icon(
                    _isSidebarCollapsed ? Icons.menu : Icons.menu_open,
                    color: isDark ? colors.textMuted : colors.primary,
                    size: 22,
                  ),
                  tooltip: _isSidebarCollapsed ? 'Expand' : 'Collapse',
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 36),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExpandableSection(
      SidebarSection section, UserScopeService userScope, bool isDark) {
    final permittedTabs = section.tabs.where((t) {
      final config = _allScreens[t];
      return config != null &&
          _canAccessTab(t, userScope) &&
          _screens.contains(config.screen);
    }).toList();

    if (permittedTabs.isEmpty) return const SizedBox.shrink();

    final isExpanded = _expandedMenuSections.contains(section.title);

    bool hasActiveChild = false;
    for (var t in permittedTabs) {
      final config = _allScreens[t];
      if (config != null && _screens.indexOf(config.screen) == _currentIndex) {
        hasActiveChild = true;
        break;
      }
    }

    final colors = context.appColors;
    final Color parentColor =
        hasActiveChild ? colors.primary : colors.textPrimary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () {
            if (_isSidebarCollapsed) {
              setState(() => _isSidebarCollapsed = false);
            }
            setState(() {
              if (isExpanded) {
                _expandedMenuSections.remove(section.title);
              } else {
                _expandedMenuSections.add(section.title);
              }
            });
          },
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
            child: Row(
              mainAxisAlignment: _isSidebarCollapsed
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: [
                IconTheme(
                  data: IconThemeData(
                    size: 20,
                    color: parentColor.withValues(alpha: 0.8),
                  ),
                  child: section.icon,
                ),
                if (!_isSidebarCollapsed) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      section.title.toUpperCase(),
                      style: TextStyle(
                        color: parentColor.withValues(alpha: 0.8),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  Icon(
                    isExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 16,
                    color: parentColor.withValues(alpha: 0.5),
                  )
                ]
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
          child: (!_isSidebarCollapsed && (isExpanded || hasActiveChild))
              ? Column(
                  children: permittedTabs.map((tab) {
                    final config = _allScreens[tab]!;
                    final actualIndex = _screens.indexOf(config.screen);
                    return Padding(
                      padding: const EdgeInsets.only(left: 12, bottom: 4),
                      child: _buildModernSidebarItem(config.navItem,
                          _currentIndex == actualIndex, actualIndex, isDark,
                          isSubmenuItem: true),
                    );
                  }).toList(),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildModernSidebarItem(
      BottomNavigationBarItem item, bool isSelected, int index, bool isDark,
      {bool isSubmenuItem = false}) {
    final colors = context.appColors;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final Color activeColor = colors.primary;
    final Color inactiveColor = colors.textMuted;
    final double collapsedItemWidth = compactLarge ? 72 : 80;
    final double expandedItemWidth = compactLarge
        ? (isSubmenuItem ? 190 : 204)
        : (isSubmenuItem ? 208 : 220);

    return Tooltip(
      message: item.label ?? '',
      waitDuration: const Duration(milliseconds: 450),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            _selectTabIndex(index, collapseSidebarOnLarge: true);
          },
          borderRadius: BorderRadius.circular(16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: EdgeInsets.symmetric(
              horizontal: _isSidebarCollapsed ? 0 : (isSubmenuItem ? 12 : 16),
              vertical: isSubmenuItem ? 10 : 12,
            ),
            decoration: BoxDecoration(
              color: isSelected ? activeColor : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isSelected ? activeColor : Colors.transparent,
              ),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: _isSidebarCollapsed
                    ? collapsedItemWidth
                    : expandedItemWidth,
                child: Row(
                  mainAxisAlignment: _isSidebarCollapsed
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: [
                    if (_isSidebarCollapsed)
                      Center(
                        child: IconTheme(
                          data: IconThemeData(
                            color: isSelected ? Colors.white : inactiveColor,
                            size: 24,
                          ),
                          child: isSelected ? item.activeIcon : item.icon,
                        ),
                      )
                    else ...[
                      IconTheme(
                        data: IconThemeData(
                          color: isSelected ? Colors.white : inactiveColor,
                          size: 20,
                        ),
                        child: isSelected ? item.activeIcon : item.icon,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          item.label ?? '',
                          style: TextStyle(
                            color: isSelected ? Colors.white : inactiveColor,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
                            fontSize: isSubmenuItem ? 13 : 14,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool _canShowSidebarSettings() {
    final userScope = context.read<UserScopeService>();
    return userScope.can(Permissions.canManageSettings) &&
        FeatureAccessMatrix.forTab(AppTab.settings).allowsOperational(
          context.read<AppFeatureService>(),
        );
  }

  Widget _buildDevControlItem(bool isDark) {
    final screenConfig = _allScreens[AppTab.devControlPanel];
    if (screenConfig == null) return const SizedBox.shrink();
    final actualIndex = _screens.indexOf(screenConfig.screen);
    if (actualIndex < 0) return const SizedBox.shrink();
    final colors = context.appColors;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final isSelected = _currentIndex == actualIndex;
    final activeColor = colors.primary;
    final inactiveColor = colors.textMuted;
    final double itemWidth = _isSidebarCollapsed
        ? (compactLarge ? 72 : 80)
        : (compactLarge ? 204 : 220);

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _isSidebarCollapsed ? 0 : 16,
        vertical: 4,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () =>
              _selectTabIndex(actualIndex, collapseSidebarOnLarge: true),
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: EdgeInsets.symmetric(
              horizontal: _isSidebarCollapsed ? 0 : 16,
              vertical: 12,
            ),
            decoration: BoxDecoration(
              color: isSelected ? activeColor : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSelected
                    ? activeColor
                    : colors.primary.withValues(alpha: 0.35),
              ),
            ),
            child: SizedBox(
              width: itemWidth,
              child: Row(
                mainAxisAlignment: _isSidebarCollapsed
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Icon(
                    Icons.tune_rounded,
                    size: _isSidebarCollapsed ? 24 : 20,
                    color: isSelected ? Colors.white : inactiveColor,
                  ),
                  if (!_isSidebarCollapsed) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'App Control',
                        style: TextStyle(
                          color: isSelected ? Colors.white : inactiveColor,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModernSidebarFooter(
      bool isDark, UserScopeService userScope, AuthService authService) {
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final bool canShowSettings = _canShowSidebarSettings();
    final bool browserFsSupported = context.select<KioskModeProvider, bool>(
      (k) => k.isBrowserFullscreenSupported,
    );
    final utilityButtons = <Widget>[
      if (browserFsSupported)
        Consumer<KioskModeProvider>(
          builder: (context, kioskMode, _) {
            return _buildSidebarUtilityButton(
              tooltip: kioskMode.isBrowserFullscreen
                  ? 'Exit Fullscreen'
                  : 'Fullscreen (Hide Chrome & Taskbar)',
              icon: kioskMode.isBrowserFullscreen
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              onTap: () {
                kioskMode.toggleBrowserFullscreen();
              },
            );
          },
        ),
      if (canShowSettings)
        _buildSidebarUtilityButton(
          tooltip: 'Settings',
          icon: Icons.settings_rounded,
          onTap: () {
            if (!_isSidebarCollapsed && !ResponsiveHelper.isMobile(context)) {
              setState(() {
                _isSidebarCollapsed = true;
              });
            }
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SettingsScreen()),
            );
          },
        ),
      _buildSidebarUtilityButton(
        tooltip: 'Help',
        icon: Icons.help_center_rounded,
        onTap: () => HelpCenterDialog.show(context),
      ),
      _buildSidebarUtilityButton(
        tooltip: 'Bulk Upload Studio',
        icon: Icons.cloud_upload_rounded,
        onTap: () {
          final userScope = context.read<UserScopeService>();
          final branchFilter = context.read<BranchFilterService>();
          final branchNames = <String, String>{};
          for (final id in userScope.branchIds) {
            branchNames[id] = branchFilter.getBranchName(id);
          }
          showBulkUploadStudio(
            context,
            service: BulkImportService(),
            availableBranchIds: userScope.branchIds,
            branchNames: branchNames,
          );
        },
      ),
      _buildSidebarProfileButton(userScope, isDark),
      _buildSidebarLogoutButton(authService),
    ];

    final Widget utilityRow = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: compactLarge ? 6 : 8,
      runSpacing: compactLarge ? 6 : 8,
      children: utilityButtons,
    );

    final double collapsedGridWidth = compactLarge ? 68 : 72;
    final Widget utilityGrid = SizedBox(
      width: collapsedGridWidth,
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: compactLarge ? 6 : 8,
        runSpacing: compactLarge ? 6 : 8,
        children: utilityButtons,
      ),
    );

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: _isSidebarCollapsed ? 0 : (compactLarge ? 12 : 16),
        vertical: compactLarge ? 12 : 16,
      ),
      child: _isSidebarCollapsed ? utilityGrid : utilityRow,
    );
  }

  Widget _buildSidebarUtilityButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final colors = context.appColors;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final double size = _isSidebarCollapsed
        ? (compactLarge ? 30 : 32)
        : (compactLarge ? 38 : 42);
    final double iconSize = _isSidebarCollapsed
        ? (compactLarge ? 16 : 17)
        : (compactLarge ? 18 : 20);

    return Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: size,
        child: Material(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Icon(
              icon,
              size: iconSize,
              color: colors.textMuted,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarProfileButton(UserScopeService userScope, bool isDark) {
    final colors = context.appColors;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final double size = _isSidebarCollapsed
        ? (compactLarge ? 30 : 32)
        : (compactLarge ? 38 : 42);
    final double radius = _isSidebarCollapsed
        ? (compactLarge ? 10 : 11)
        : (compactLarge ? 13 : 15);

    return Tooltip(
      message: 'Edit profile',
      child: SizedBox.square(
        dimension: size,
        child: Material(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: () => ProfileEditorDialog.show(context),
            borderRadius: BorderRadius.circular(12),
            child: Center(
              child: SafeNetworkAvatar(
                imageUrl: userScope.profileImageUrl,
                radius: radius,
                backgroundColor: isDark
                    ? colors.surface
                    : colors.primary.withValues(alpha: 0.1),
                iconColor: colors.primary,
                fallbackText: _profileInitials(_profileDisplayName(userScope)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarLogoutButton(AuthService authService) {
    final colors = context.appColors;
    final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
    final double size = _isSidebarCollapsed
        ? (compactLarge ? 30 : 32)
        : (compactLarge ? 38 : 42);
    final double iconSize = _isSidebarCollapsed
        ? (compactLarge ? 16 : 17)
        : (compactLarge ? 18 : 20);

    return Tooltip(
      message: 'Logout',
      child: SizedBox.square(
        dimension: size,
        child: Material(
          color: colors.danger.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: () => _showLogoutDialog(context, authService),
            borderRadius: BorderRadius.circular(12),
            child: Icon(
              Icons.logout_rounded,
              size: iconSize,
              color: colors.danger,
            ),
          ),
        ),
      ),
    );
  }

  String _profileDisplayName(UserScopeService userScope) {
    final name = userScope.displayName.trim();
    if (name.isNotEmpty) return name;
    if (userScope.userEmail.isNotEmpty) {
      return userScope.userEmail.split('@').first;
    }
    return userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : 'User';
  }

  String _profileInitials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts.first.runes.take(2).map(String.fromCharCode).join();
    }
    return parts
        .take(2)
        .map((part) => String.fromCharCode(part.runes.first))
        .join();
  }

  void _showLogoutDialog(BuildContext context, AuthService authService) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign Out'),
        content: const Text('Are you sure you want to sign out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              authService.signOut();
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );
  }
}

class _CKAlertBanner extends StatelessWidget {
  const _CKAlertBanner();

  @override
  Widget build(BuildContext context) {
    final ckAlerts = context.watch<CKAlertService>();

    if (ckAlerts.activeAlerts.isEmpty) return const SizedBox.shrink();

    final alert = ckAlerts.activeAlerts.first;
    final isRequest = alert.type == CKAlertType.inboundRequest;
    final accent = Theme.of(context).colorScheme.primary;

    final banner = Material(
      color: Colors.transparent,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: isRequest
                ? [accent, accent.withValues(alpha: 0.75)]
                : [Colors.blue.shade700, Colors.blue.shade900],
          ),
          boxShadow: [
            BoxShadow(
              color: (isRequest ? accent : Colors.blue).withValues(alpha: 0.4),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              isRequest ? Icons.factory : Icons.local_shipping,
              color: Colors.white,
              size: 18,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  alert.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
                Text(
                  alert.body,
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.85),
                    fontSize: 11,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => ckAlerts.dismissAlert(alert.id),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              backgroundColor: Colors.white.withOpacity(0.18),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Dismiss',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
          ),
          if (ckAlerts.alertCount > 1)
            Container(
              margin: const EdgeInsets.only(left: 4),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.25),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '+${ckAlerts.alertCount - 1}',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w800),
              ),
            ),
        ]),
      ),
    );

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      transitionBuilder: (child, animation) => SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, -1),
          end: Offset.zero,
        ).animate(CurvedAnimation(
          parent: animation,
          curve: Curves.easeOut,
        )),
        child: child,
      ),
      child: banner,
    );
  }
}

class _CKTransferPopupDialog extends StatefulWidget {
  final CKAlert alert;
  final VoidCallback onNavigate;
  final VoidCallback onDismiss;

  const _CKTransferPopupDialog({
    required this.alert,
    required this.onNavigate,
    required this.onDismiss,
  });

  @override
  State<_CKTransferPopupDialog> createState() => _CKTransferPopupDialogState();
}

class _CKTransferPopupDialogState extends State<_CKTransferPopupDialog> {
  static const int _totalSeconds = 30;
  int _countdown = _totalSeconds;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_countdown <= 1) {
        t.cancel();
        if (mounted) Navigator.of(context, rootNavigator: true).pop();
        widget.onDismiss();
      } else {
        if (mounted) setState(() => _countdown--);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isRequest = widget.alert.type == CKAlertType.inboundRequest;
    final accentColor = isRequest
        ? Theme.of(context).colorScheme.primary
        : Colors.blue.shade700;
    final progress = _countdown / _totalSeconds;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 12,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: Theme.of(context).colorScheme.surface,
          border: Border.all(color: accentColor.withOpacity(0.25)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 18, 16, 18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: isRequest
                      ? [
                          accentColor,
                          accentColor.withValues(alpha: 0.72),
                        ]
                      : [Colors.blue.shade700, Colors.blue.shade900],
                ),
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(16)),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      isRequest ? Icons.factory : Icons.local_shipping,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.alert.title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 15,
                          ),
                        ),
                        if (widget.alert.transferNumber.isNotEmpty)
                          Text(
                            'Ref: ${widget.alert.transferNumber}',
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.75),
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 44,
                        height: 44,
                        child: CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 3,
                          backgroundColor: Colors.white.withOpacity(0.2),
                          valueColor:
                              const AlwaysStoppedAnimation(Colors.white),
                        ),
                      ),
                      Text(
                        '$_countdown',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _infoRow(
                    icon: Icons.store_outlined,
                    label: isRequest ? 'From Branch' : 'Source',
                    value: isRequest
                        ? widget.alert.destinationBranchName
                        : widget.alert.sourceBranchName,
                    color: accentColor,
                  ),
                  const SizedBox(height: 8),
                  _infoRow(
                    icon: Icons.inventory_2_outlined,
                    label: 'Items',
                    value:
                        '${widget.alert.itemCount} item${widget.alert.itemCount != 1 ? 's' : ''}: ${widget.alert.itemSummary}',
                    color: accentColor,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Auto-dismiss in $_countdown seconds',
                    style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.color
                          ?.withOpacity(0.6),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        _timer?.cancel();
                        widget.onDismiss();
                        Navigator.of(context, rootNavigator: true).pop();
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        backgroundColor: accentColor,
                        side: BorderSide(color: accentColor),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                      child: const Text('Dismiss',
                          style: TextStyle(fontWeight: FontWeight.bold)),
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

  Widget _infoRow({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: color.withOpacity(0.08),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(icon, size: 16, color: color),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.color
                      ?.withOpacity(0.6),
                ),
              ),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class ManualAssignmentBadge extends StatelessWidget {
  final bool isActive;
  const ManualAssignmentBadge({super.key, this.isActive = false});

  @override
  Widget build(BuildContext context) {
    final count = context.watch<BadgeCountProvider>().manualAssignmentCount;
    final colors = context.appColors;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(
          isActive ? Icons.person_pin_circle : Icons.person_pin_circle_outlined,
          color: isActive ? colors.primary : colors.textMuted,
        ),
        if (count > 0)
          Positioned(
            top: -4,
            right: -8,
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.red,
                shape: BoxShape.circle,
                border: Border.all(color: colors.surface, width: 1.5),
              ),
              constraints: const BoxConstraints(
                minWidth: 18,
                minHeight: 18,
              ),
              child: Text(
                count > 9 ? '9+' : '$count',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ),
      ],
    );
  }
}

class BadgeCountProvider with ChangeNotifier {
  int _manualAssignmentCount = 0;
  int get manualAssignmentCount => _manualAssignmentCount;

  StreamSubscription<QuerySnapshot>? _subscription;
  String? _currentScopeKey;

  void initializeStream(
      UserScopeService userScope, BranchFilterService branchFilter) {
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final scopeKey = filterBranchIds.join(',');

    if (_currentScopeKey == scopeKey && _subscription != null) return;

    _currentScopeKey = scopeKey;
    _subscription?.cancel();

    final query = FirebaseFirestore.instance
        .collection('Orders')
        .where('status', isEqualTo: 'needs_rider_assignment')
        .where('Order_type', isEqualTo: 'delivery');
    final scopedBranchIds =
        filterBranchIds.isNotEmpty ? filterBranchIds : userScope.branchIds;

    _subscription = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: scopedBranchIds,
      isSuperAdmin: userScope.isSuperAdmin && filterBranchIds.isEmpty,
      operation: 'Manual assignment badge count',
    ).listen((snapshot) {
      final activeDocs = snapshot.docs.where((doc) {
        final data = doc.data() as Map<String, dynamic>;
        final aggregatorCharge = AggregatorService.calculateOrderCharge(data);
        if (aggregatorCharge.isThirdPartyRiderFlow) return false;
        return true;
      }).toList();

      final newCount = activeDocs.length;

      if (newCount != _manualAssignmentCount) {
        debugPrint(
            'BadgeCountProvider: Count updated from $_manualAssignmentCount to $newCount (scope: $scopeKey)');
        _manualAssignmentCount = newCount;
        notifyListeners();
      }
    }, onError: (error) {
      debugPrint('BadgeCountProvider stream error: $error');
      if (_manualAssignmentCount != 0) {
        _manualAssignmentCount = 0;
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }
}

class _BranchStatusToggleSheet extends StatefulWidget {
  final List<String> branchIds;
  const _BranchStatusToggleSheet({required this.branchIds});

  @override
  State<_BranchStatusToggleSheet> createState() =>
      _BranchStatusToggleSheetState();
}

class _BranchStatusToggleSheetState extends State<_BranchStatusToggleSheet> {
  List<Map<String, dynamic>> _branches = [];
  bool _isLoading = true;
  final Set<String> _togglingIds = {};
  final List<StreamSubscription<DocumentSnapshot>> _subscriptions = [];

  @override
  void initState() {
    super.initState();
    _loadBranches();
  }

  void _loadBranches() {
    if (widget.branchIds.isEmpty) {
      setState(() {
        _branches = [];
        _isLoading = false;
      });
      return;
    }

    _branches = widget.branchIds
        .map((id) => {'id': id, 'name': id, 'isOpen': false})
        .toList();

    for (final id in widget.branchIds) {
      final sub = FirebaseFirestore.instance
          .collection('Branch')
          .doc(id)
          .snapshots()
          .listen((doc) {
        if (!mounted) return;
        if (doc.exists) {
          final data = doc.data()!;
          setState(() {
            final index = _branches.indexWhere((b) => b['id'] == id);
            if (index >= 0) {
              _branches[index]['name'] = data['name'] ?? id;
              _branches[index]['isOpen'] = data['isOpen'] ?? false;
            }
            _isLoading = false;
          });
        }
      }, onError: (e) {
        debugPrint('Error loading branch stream: $e');
        if (mounted) setState(() => _isLoading = false);
      });
      _subscriptions.add(sub);
    }
  }

  @override
  void dispose() {
    for (var sub in _subscriptions) {
      sub.cancel();
    }
    super.dispose();
  }

  Future<void> _toggleBranch(String branchId, bool newStatus) async {
    setState(() => _togglingIds.add(branchId));

    try {
      final scheduleStatus =
          await RestaurantStatusService.checkBranchScheduleStatus(branchId);
      final isScheduleOpen = scheduleStatus['isScheduleOpen'] as bool;

      if (newStatus == true && !isScheduleOpen) {
        setState(() => _togglingIds.remove(branchId));
        if (!mounted) return;

        showDialog(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Row(
              children: const [
                Icon(Icons.schedule, color: Colors.orange),
                SizedBox(width: 10),
                Text('Outside Schedule'),
              ],
            ),
            content: const Text(
              'The restaurant is closed according to the current schedule. Opening now will create a manual override until the next scheduled transition.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child:
                    const Text('Cancel', style: TextStyle(color: Colors.grey)),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  Navigator.pop(context);
                  if (ResponsiveHelper.isLargeWorkspace(context)) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => Scaffold(
                          appBar:
                              AppBar(title: const Text('Timing Management')),
                          body:
                              RestaurantTimingScreenLarge(branchId: branchId),
                        ),
                      ),
                    );
                  } else {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (context) => const RestaurantTimingScreen()),
                    );
                  }
                },
                icon: const Icon(Icons.edit_calendar, size: 16),
                label: const Text('Update Timings'),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  await _executeBranchToggle(branchId, true, isScheduleOpen);
                },
                icon: const Icon(Icons.storefront, size: 16),
                label: const Text('Open Now'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        );
        return;
      }

      if (newStatus == false && isScheduleOpen) {
        setState(() => _togglingIds.remove(branchId));
        if (!mounted) return;

        showDialog(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Row(
              children: const [
                Icon(Icons.warning_amber_rounded, color: Colors.orange),
                SizedBox(width: 10),
                Text('Schedule is Active'),
              ],
            ),
            content: const Text(
              'The restaurant is currently scheduled to be OPEN.\n\nClosing it now will manually override the schedule. Are you sure?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child:
                    const Text('Cancel', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  await _executeBranchToggle(branchId, false, isScheduleOpen);
                },
                style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                child: const Text('Yes, Close'),
              ),
            ],
          ),
        );
        return;
      }

      await _executeBranchToggle(branchId, newStatus, isScheduleOpen);
    } catch (e) {
      debugPrint('Error toggling branch: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
      }
    } finally {
      setState(() => _togglingIds.remove(branchId));
    }
  }

  Future<void> _executeBranchToggle(
      String branchId, bool newStatus, bool isScheduleOpen) async {
    setState(() => _togglingIds.add(branchId));

    try {
      final userScope = context.read<UserScopeService>();
      final actorName = userScope.displayName.trim().isNotEmpty
          ? userScope.displayName.trim()
          : (userScope.userEmail.trim().isNotEmpty ? userScope.userEmail.trim() : 'Admin');

      await RestaurantStatusService.setBranchOpenStatus(
        branchId: branchId,
        isOpen: newStatus,
        actorName: actorName,
      );

      setState(() {
        final index = _branches.indexWhere((b) => b['id'] == branchId);
        if (index >= 0) {
          _branches[index]['isOpen'] = newStatus;
        }
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text('Branch ${newStatus ? "opened" : "closed"} successfully!'),
            backgroundColor: newStatus ? Colors.green : Colors.orange,
            duration: const Duration(seconds: 1),
          ),
        );
      }
    } catch (e) {
      debugPrint('Error toggling branch: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _togglingIds.remove(branchId));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.6,
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.store, color: colors.primary),
              const SizedBox(width: 12),
              Text(
                'Branch Status Control',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: colors.primary,
                ),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          const Divider(),
          const SizedBox(height: 8),
          if (_isLoading)
            const Center(
                child: Padding(
              padding: EdgeInsets.all(20),
              child: CircularProgressIndicator(),
            ))
          else if (_branches.isEmpty)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.store_outlined, size: 48, color: Colors.grey),
                    SizedBox(height: 12),
                    Text(
                      'No branches available',
                      style: TextStyle(color: Colors.grey, fontSize: 16),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Contact admin to assign branches',
                      style: TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ],
                ),
              ),
            )
          else
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _branches.length,
                itemBuilder: (context, index) {
                  final branch = _branches[index];
                  final isOpen = branch['isOpen'] ?? false;
                  final isToggling = _togglingIds.contains(branch['id']);

                  return Card(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    child: ListTile(
                      leading: Icon(
                        isOpen ? Icons.storefront : Icons.store_outlined,
                        color: isOpen ? Colors.green : Colors.red,
                      ),
                      title: Text(
                        branch['name'],
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        isOpen ? 'Currently OPEN' : 'Currently CLOSED',
                        style: TextStyle(
                          color: isOpen ? Colors.green : Colors.red,
                          fontSize: 12,
                        ),
                      ),
                      trailing: isToggling
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Switch(
                              value: isOpen,
                              onChanged: (val) =>
                                  _toggleBranch(branch['id'], val),
                              activeThumbColor: Colors.white,
                              activeTrackColor: Colors.green,
                              inactiveThumbColor: Colors.red,
                            ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _TermsAcceptanceWidget extends StatefulWidget {
  final UserScopeService userScope;
  const _TermsAcceptanceWidget({required this.userScope});

  @override
  State<_TermsAcceptanceWidget> createState() => _TermsAcceptanceWidgetState();
}

class _TermsAcceptanceWidgetState extends State<_TermsAcceptanceWidget> {
  late ScrollController _scrollController;
  bool _scrolledToBottom = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController()..addListener(_scrollListener);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollListener() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 40) {
      if (!_scrolledToBottom) {
        setState(() {
          _scrolledToBottom = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 800),
            padding: const EdgeInsets.all(36),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: colors.border),
              boxShadow: colors.panelShadow(blur: 24),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.primary.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Icon(Icons.gavel_rounded, color: colors.primary, size: 28),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Terms & Conditions',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 26,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Please review and accept our platform Terms of Service to continue.',
                            style: TextStyle(color: colors.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 28),
                const Divider(),
                const SizedBox(height: 20),
                Container(
                  height: 320,
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: colors.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Scrollbar(
                    controller: _scrollController,
                    thumbVisibility: true,
                    child: ListView(
                      controller: _scrollController,
                      padding: const EdgeInsets.all(20),
                      children: [
                        Text(
                          'ZAYKA PLATFORM AGREEMENT',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Welcome to Zayka Admin Console. By accessing or using our SaaS services, POS systems, KDS panels, and core database endpoints, you agree to be bound by these Terms of Service.\n\n'
                          '1. LICENSE GRANT & ACCESS\n'
                          'Subject to your compliance with these terms, IngridTech grants you a non-exclusive, non-transferable, revocable license to access and use the Zayka platform solely for managing restaurant operations, inventory, and sales billing. Any unauthorized reverse engineering, sharing of credentials, or scraping of system APIs is strictly prohibited.\n\n'
                          '2. DATA PRIVACY & ISOLATION\n'
                          'Zayka utilizes a hybrid tenant-isolation architecture. Each client database is sandbox-configured to enforce data security. You agree to maintain confidential access credentials. Zayka is not responsible for data leakages occurring due to credential theft on your localized POS/KDS devices.\n\n'
                          '3. ACCEPTABLE USE & LIMITATIONS\n'
                          'You agree not to bypass feature gates, inject malicious scripts into branch timing controls, or automate spam onboarding requests. Violation of this clause will lead to immediate cancellation of your SaaS subscription and suspension of project indexes.\n\n'
                          '4. INTELLECTUAL PROPERTY\n'
                          'All codebases, design systems, vector assets, and AI insights (Ask Qore) remain the exclusive intellectual property of IngridTech. Any modifications made by developers on the developer console remain subject to repository-level license constraints.\n\n'
                          '5. AMENDMENTS & NOTIFICATION\n'
                          'IngridTech reserves the right to modify these Terms at any time. Your continued use of the platform after updates have been pushed constitutes implicit acceptance of the revised conditions.',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 14,
                            height: 1.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Icon(
                      _scrolledToBottom ? Icons.check_circle_outline : Icons.arrow_downward_rounded,
                      color: _scrolledToBottom ? Colors.green : colors.warning,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _scrolledToBottom
                            ? 'You have scrolled to the end. Ready to accept.'
                            : 'Please scroll to the bottom of the terms to enable acceptance.',
                        style: TextStyle(
                          color: _scrolledToBottom ? Colors.green : colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 32),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                      ),
                      onPressed: () {
                        context.read<AuthService>().signOut();
                      },
                      icon: const Icon(Icons.logout_rounded),
                      label: const Text('Decline & Sign Out'),
                    ),
                    const SizedBox(width: 16),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
                        backgroundColor: _scrolledToBottom ? colors.primary : Colors.grey,
                      ),
                      onPressed: (_scrolledToBottom && !_isSaving)
                          ? () async {
                              setState(() => _isSaving = true);
                              try {
                                await widget.userScope.acceptTerms();
                              } catch (e) {
                                if (!context.mounted) return;
                                showAppErrorDialog(context, e, title: 'Error Accepting Terms');
                              } finally {
                                if (context.mounted) setState(() => _isSaving = false);
                              }
                            }
                          : null,
                      icon: _isSaving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.check_rounded),
                      label: const Text('I Accept the Terms'),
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
}
