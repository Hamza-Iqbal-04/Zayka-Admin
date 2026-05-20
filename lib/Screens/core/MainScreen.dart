import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/BranchFilterService.dart';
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
import '../dev/app_control_panel_screen.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/aggregators/aggregator_service.dart';
import '../../Widgets/HelpCenterDialog.dart';
import '../../theme/app_theme_tokens.dart';

// ── NEW: Helper class for Submenus ──
class SidebarSection {
  final String title;
  final IconData icon;
  final List<AppTab> tabs;
  SidebarSection(this.title, this.icon, this.tabs);
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _currentIndex = 0;
  List<Widget> _screens = [];
  List<BottomNavigationBarItem> _navItems = [];
  Map<AppTab, AppScreen> _allScreens = {};
  bool _showDashboardReturn = false;

  bool _isRestaurantStatusInitialized = false;
  bool _isBuildingNavItems = false;
  bool _allScreensRebuilt = false;
  String? _lastKnownBranchId;
  bool _isSidebarCollapsed = false;
  String _lastKnownPermissions = '';
  String _lastBadgeScopeKey = '';
  String _lastCkScopeKey = '';
  String _lastAutoAbsentScopeKey = '';
  String _lastHrConfigScopeKey = '';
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

  // ── Draggable AI Button position ──
  final double _fabX =
      -1; // -1 means uninitialized; will be placed on first build
  final double _fabY = -1;
  final double _pointerOffsetDx = 0;
  final double _pointerOffsetDy = 0;

  // ── NEW: State for expanded submenus ──
  final Set<String> _expandedMenuSections = {};

  // ── NEW: Define the hierarchical layout ──
  final List<dynamic> _menuLayout = [
    AppTab.dashboard,
    AppTab.pos,
    AppTab.orders,
    SidebarSection('Delivery', Icons.two_wheeler,
        [AppTab.riders, AppTab.manualAssignment]),
    SidebarSection('Kitchen Display System', Icons.soup_kitchen,
        [AppTab.kitchenDisplay, AppTab.centralKitchen]),
    SidebarSection('Supply Chain', Icons.inventory_2,
        [AppTab.inventory, AppTab.purchases, AppTab.suppliers]),
    SidebarSection('Finance', Icons.account_balance_wallet, [AppTab.expenses]),
    SidebarSection('Promotions', Icons.campaign_outlined,
        [AppTab.promotions, AppTab.customerOutreach]),
    SidebarSection('Reports', Icons.query_stats_rounded, [
      AppTab.reportSales,
      AppTab.reportFinance,
      AppTab.reportOperations,
    ]),
    SidebarSection('Human Resources', Icons.people_alt_outlined,
        [AppTab.staffManagement, AppTab.attendance, AppTab.payroll]),
  ];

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
    context.read<GlobalSearchService>().clearQuery();
    setState(() {
      _currentIndex = index;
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

  void _selectTabIndex(int index, {bool clearDashboardReturn = true}) {
    if (index < 0 || index >= _screens.length) return;
    context.read<GlobalSearchService>().clearQuery();
    setState(() {
      _currentIndex = index;
      if (clearDashboardReturn) _showDashboardReturn = false;
    });
  }

  Widget _wrapOperationalListeners(Widget child) {
    final canShowOrderActions =
        _featureAllowsTab(AppTab.orders) || _featureAllowsTab(AppTab.pos);
    final canShowManualAssignment = _featureAllowsTab(AppTab.manualAssignment);

    Widget wrapped = child;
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

    _attendanceAutoAbsentService =
        context.read<AttendanceAutoAbsentService>();
    _attendanceConfigService = context.read<AttendanceConfigService>();
    _payrollConfigService = context.read<PayrollConfigService>();
    _badgeCountProvider = context.read<BadgeCountProvider>();
  }

  void _ensureShellPopupSubscriptions() {
    if (!mounted) return;

    final statusService = _restaurantStatusService;
    if (statusService != null && _closingPopupSub == null) {
      _closingPopupSub =
          statusService.closingPopupStream.listen((shouldShow) {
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
        unawaited(attendanceConfig.startListening());
      } else {
        unawaited(attendanceConfig.stopListening());
      }
      if (canUsePayroll) {
        unawaited(payrollConfig.startListening());
      } else {
        unawaited(payrollConfig.stopListening());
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
    if (attendanceConfig != null) {
      unawaited(attendanceConfig.stopListening());
    }
    if (payrollConfig != null) {
      unawaited(payrollConfig.stopListening());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    _cacheLifecycleServices();
    _ensureShellPopupSubscriptions();

    final userScope = Provider.of<UserScopeService>(context);
    Provider.of<BranchFilterService>(context);
    final featureService = Provider.of<AppFeatureService>(context);

    _scheduleOperationalListenerSync();
    if (!featureService.isReadyForUi) {
      return;
    }
    if (_allScreens.isEmpty ||
        (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : null) !=
            _lastKnownBranchId) {
      _lastKnownBranchId =
          userScope.branchIds.isNotEmpty ? userScope.branchIds.first : null;
      _allScreensRebuilt = true; // ← mark that nav items need rebuilding too

      _allScreens = {
        AppTab.dashboard: AppScreen(
          tab: AppTab.dashboard,
          permissionKey: Permissions.canViewDashboard,
          screen: DashboardScreen(onTabChange: _navigateToTab),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.dashboard_outlined),
            activeIcon: Icon(Icons.dashboard),
            label: 'Dashboard',
          ),
        ),
        AppTab.inventory: AppScreen(
          tab: AppTab.inventory,
          permissionKey: Permissions.canManageInventory,
          screen: const InventoryDashboardScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.inventory_2_outlined),
            activeIcon: Icon(Icons.inventory_2),
            label: 'Inventory',
          ),
        ),
        AppTab.orders: AppScreen(
          tab: AppTab.orders,
          permissionKey: Permissions.canManageOrders,
          screen: const OrdersScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.receipt_long_outlined),
            activeIcon: Icon(Icons.receipt_long),
            label: 'Orders',
          ),
        ),
        AppTab.purchases: AppScreen(
          tab: AppTab.purchases,
          permissionKey: Permissions.canManagePurchases,
          screen: const PurchaseOrdersScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.shopping_bag_outlined),
            activeIcon: Icon(Icons.shopping_bag),
            label: 'Procurement',
          ),
        ),
        AppTab.riders: AppScreen(
          tab: AppTab.riders,
          permissionKey: Permissions.canManageRiders,
          screen: const RidersScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.delivery_dining_outlined),
            activeIcon: Icon(Icons.delivery_dining),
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
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.people_outline),
            activeIcon: Icon(Icons.people),
            label: 'Suppliers',
          ),
        ),
        AppTab.pos: AppScreen(
          tab: AppTab.pos,
          permissionKey: Permissions.canManagePOS,
          screen: const PosScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.point_of_sale_outlined),
            activeIcon: Icon(Icons.point_of_sale),
            label: 'POS',
          ),
        ),
        AppTab.kitchenDisplay: AppScreen(
          tab: AppTab.kitchenDisplay,
          permissionKey: Permissions.canViewKitchenDisplay,
          screen: const KitchenDisplayScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.kitchen_outlined),
            activeIcon: Icon(Icons.kitchen),
            label: 'Kitchen Display System',
          ),
        ),
        AppTab.expenses: AppScreen(
          tab: AppTab.expenses,
          permissionKey: Permissions.canManageExpenses,
          screen: const ExpensesScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.account_balance_wallet_outlined),
            activeIcon: Icon(Icons.account_balance_wallet),
            label: 'Expenses',
          ),
        ),
        AppTab.promotions: AppScreen(
          tab: AppTab.promotions,
          permissionKey: Permissions.canManageCoupons,
          screen: const PromotionsScreenLarge(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.local_offer_outlined),
            activeIcon: Icon(Icons.local_offer),
            label: 'Promotions',
          ),
        ),
        AppTab.customerOutreach: AppScreen(
          tab: AppTab.customerOutreach,
          permissionKey: Permissions.canManageCoupons,
          screen: const CustomerOutreachScreenLarge(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.mark_email_unread_outlined),
            activeIcon: Icon(Icons.mark_email_unread),
            label: 'Customer Outreach',
          ),
        ),
        AppTab.reportSales: AppScreen(
          tab: AppTab.reportSales,
          permissionKey: Permissions.canViewDashboard,
          screen: const AnalyticsScreenLarge(
            reportView: AnalyticsReportView.sales,
          ),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.bar_chart_outlined),
            activeIcon: Icon(Icons.bar_chart),
            label: 'Sales Report',
          ),
        ),
        AppTab.reportFinance: AppScreen(
          tab: AppTab.reportFinance,
          permissionKey: Permissions.canViewDashboard,
          screen: const AnalyticsScreenLarge(
            reportView: AnalyticsReportView.finance,
          ),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.account_balance_outlined),
            activeIcon: Icon(Icons.account_balance),
            label: 'Finance Report',
          ),
        ),
        AppTab.reportOperations: AppScreen(
          tab: AppTab.reportOperations,
          permissionKey: Permissions.canViewDashboard,
          screen: const AnalyticsScreenLarge(
            reportView: AnalyticsReportView.operations,
          ),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.insights_outlined),
            activeIcon: Icon(Icons.insights),
            label: 'Operations Report',
          ),
        ),
        AppTab.centralKitchen: AppScreen(
          tab: AppTab.centralKitchen,
          permissionKey: Permissions.canManageCentralKitchen,
          screen: const CentralKitchenScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.factory_outlined),
            activeIcon: Icon(Icons.factory),
            label: 'Central Kitchen',
          ),
        ),
        AppTab.attendance: AppScreen(
          tab: AppTab.attendance,
          permissionKey: Permissions.canManageAttendance,
          screen: const AttendanceScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.fingerprint_outlined),
            activeIcon: Icon(Icons.fingerprint),
            label: 'Attendance',
          ),
        ),
        AppTab.staffManagement: AppScreen(
          tab: AppTab.staffManagement,
          permissionKey: Permissions.canManageStaff,
          screen: const StaffManagementScreen(embedded: true),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.groups_2_outlined),
            activeIcon: Icon(Icons.groups_2),
            label: 'Staff Management',
          ),
        ),
        AppTab.payroll: AppScreen(
          tab: AppTab.payroll,
          permissionKey: Permissions.canManagePayroll,
          screen: const PayrollScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.payments_outlined),
            activeIcon: Icon(Icons.payments),
            label: 'Payroll',
          ),
        ),
        AppTab.devControlPanel: AppScreen(
          tab: AppTab.devControlPanel,
          permissionKey: Permissions.canManageSettings,
          screen: const AppControlPanelScreen(),
          navItem: const BottomNavigationBarItem(
            icon: Icon(Icons.tune_rounded),
            activeIcon: Icon(Icons.tune),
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
      _allScreensRebuilt = false;
      _buildNavItems();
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

  void _showClosingWarningDialog(BuildContext context) {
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
              Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (context) => const RestaurantTimingScreen()),
              );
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

  Widget _buildRestaurantToggle(RestaurantStatusService statusService) {
    final userScope = context.read<UserScopeService>();
    final hasMultipleBranches = userScope.branchIds.length > 1;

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
        else if (hasMultipleBranches)
          // SuperAdmin with multiple branches: Show selector button
          GestureDetector(
            onTap: _showBranchSelectorForToggle,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: statusService.isManualOpen
                    ? Colors.green.withOpacity(0.15)
                    : Colors.red.withOpacity(0.15),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: statusService.isManualOpen ? Colors.green : Colors.red,
                  width: 1.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    statusService.isManualOpen
                        ? Icons.power_settings_new
                        : Icons.power_off,
                    color:
                        statusService.isManualOpen ? Colors.green : Colors.red,
                    size: 18,
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.arrow_drop_down,
                      size: 18, color: Colors.grey),
                ],
              ),
            ),
          )
        else
          // Single branch: Show normal Switch toggle
          Switch(
            value: statusService.isManualOpen,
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
            'The restaurant is closed according to the current schedule.\n\nTo open now, please update your Timings settings.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton.icon(
              onPressed: () {
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (context) => const RestaurantTimingScreen()),
                );
              },
              icon: const Icon(Icons.edit_calendar, size: 16),
              label: const Text('Update Timings'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.primary,
                foregroundColor: Theme.of(context).colorScheme.onPrimary,
              ),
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
                  await statusService.toggleRestaurantStatus(false);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                          content: Text(
                              '🛑 Restaurant is now CLOSED (Manual Override)'),
                          backgroundColor: Colors.red),
                    );
                  }
                } catch (e) {
                  // Error handling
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
              newValue ? 'Open Restaurant?' : 'Close Restaurant?',
              style: TextStyle(
                color: newValue ? Colors.green : Colors.red,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Text(
          newValue
              ? 'The restaurant will be manually set to OPEN. (Schedule checks will apply)'
              : 'The restaurant will be manually CLOSED immediately.',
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
                await statusService.toggleRestaurantStatus(newValue);

                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        newValue
                            ? '✅ Restaurant is now OPEN'
                            : '🛑 Restaurant is now CLOSED',
                      ),
                      backgroundColor: newValue ? Colors.green : Colors.red,
                    ),
                  );
                }
              } catch (e) {
                if (mounted) {
                  showAppErrorDialog(
                    context,
                    Exception('Failed to update restaurant status: $e'),
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: newValue ? Colors.green : Colors.red,
            ),
            child: Text(
              newValue ? 'Open Restaurant' : 'Close Restaurant',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  void _buildNavItems() {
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
    if (tabsUnchanged &&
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
        _navItems = allowedScreens.map((s) => s.navItem).toList();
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
    if (tab == AppTab.devControlPanel) return userScope.isDevAdmin;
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
        return userScope.isSuperAdmin ||
            userScope.can(Permissions.canManageAnalytics) ||
            userScope.can(Permissions.canViewAnalytics) ||
            userScope.can(Permissions.canViewDashboard);
      default:
        return userScope.can(screenConfig.permissionKey);
    }
  }

  bool _featureAllowsTab(AppTab tab) {
    final features = context.read<AppFeatureService>();
    if (features.isRecoveryMode && tab != AppTab.dashboard) {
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
    final timeUntilClose = statusService.timeUntilClose;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final appColors = context.appColors;
    ResponsiveHelper.debugLogLayout(context, source: 'MainScreen');
    final _ = featureUiDependency;

    if (!featureService.isReadyForUi) {
      return _buildWorkspaceBootstrap(featureService);
    }

    final bool isMobile = ResponsiveHelper.isMobile(context);

    final String appBarTitle =
        _navItems.isNotEmpty && _currentIndex < _navItems.length
            ? _navItems[_currentIndex].label ?? 'Qore Admin'
            : 'Qore Admin';
    final pageActions = _getScreenActions(appBarTitle, context);
    final bool hasBottomRow = !isMobile && pageActions.isNotEmpty;

    if (_navItems.isEmpty || _screens.isEmpty) {
      return _buildWorkspaceBootstrap(featureService);
    }

    if (_currentIndex >= _screens.length) {
      _currentIndex = 0;
      _showDashboardReturn = false;
    }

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
          _CKAlertBanner(onNavigateToCK: () {
            _navigateToTab(AppTab.centralKitchen);
          }),
        Expanded(
          child: Center(
            child: _screens[_currentIndex],
          ),
        ),
      ],
    );

    if (!isMobile) {
      final colors = context.appColors;
      final Color cardBg = colors.surface;
      final Color glassBorder = colors.border;
      final bool compactLarge = ResponsiveHelper.isCompactWithinLarge(context);
      final double shellGap = compactLarge ? 10 : 16;
      final double shellRadius = compactLarge ? 20 : 24;
      final double appBarHeight =
          hasBottomRow ? (compactLarge ? 128 : 140) : (compactLarge ? 72 : 80);

      return _wrapOperationalListeners(
        _withDashboardReturn(Scaffold(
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
                        borderRadius: BorderRadius.circular(shellRadius),
                        child: PreferredSize(
                          preferredSize: Size.fromHeight(appBarHeight),
                          child: _buildAppBar(
                            appBarTitle,
                            statusService,
                            isMobile: false,
                            backgroundColor: Colors.transparent,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Container(
                        margin:
                            EdgeInsets.only(right: shellGap, bottom: shellGap),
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
        )),
      );
    }

    return _wrapOperationalListeners(
      _withDashboardReturn(Scaffold(
        appBar: _buildAppBar(appBarTitle, statusService),
        body: Stack(
          children: [
            Column(
              children: [
                Expanded(child: mainBody),
              ],
            ),

            // ── UPGRADED MOBILE UI: Floating Circular Capsule Dock ──
            Positioned(
              bottom: 24,
              left: 16,
              right: 16,
              child: SafeArea(
                child: Container(
                  height: 70,
                  decoration: BoxDecoration(
                    color:
                        appColors.surface.withValues(alpha: isDark ? 1 : 0.92),
                    borderRadius:
                        BorderRadius.circular(35), // Heavy circular pill shape
                    border: Border.all(
                      color: isDark
                          ? appColors.border
                          : appColors.border.withValues(alpha: 0.8),
                      width: 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: appColors.shadow,
                        blurRadius: 20,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(35),
                    child: BackdropFilter(
                      filter: ColorFilter.mode(
                          isDark ? Colors.black26 : Colors.white10,
                          BlendMode.srcOver),
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        itemCount: _navItems.length,
                        itemBuilder: (context, index) {
                          final item = _navItems[index];
                          final isSelected = _currentIndex == index;
                          final activeColor = appColors.primary;

                          return GestureDetector(
                            onTap: () {
                              _selectTabIndex(index);
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 250),
                              margin: const EdgeInsets.symmetric(
                                  horizontal: 4, vertical: 8),
                              padding: EdgeInsets.symmetric(
                                  horizontal: isSelected ? 20 : 16,
                                  vertical: 8),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? activeColor.withOpacity(0.15)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(25),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  IconTheme(
                                    data: IconThemeData(
                                      color: isSelected
                                          ? activeColor
                                          : Colors.grey.shade500,
                                      size: isSelected ? 24 : 22,
                                    ),
                                    child: isSelected
                                        ? item.activeIcon
                                        : item.icon,
                                  ),
                                  if (isSelected) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      item.label ?? '',
                                      style: TextStyle(
                                        color: activeColor,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ]
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      )),
    );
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

  Widget _buildGlobalBranchSelector() {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = userScope.branchIds.toSet().toList();
    final effectiveBranchId = branchFilter.effectiveSelectedBranchId(branchIds);
    final showSelector = branchIds.length > 1;

    if (branchIds.isEmpty) return const SizedBox.shrink();
    branchFilter.loadBranchNames(branchIds);

    if (!showSelector && effectiveBranchId != null) {
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
                size: 16, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: Text(
                branchFilter.getBranchName(effectiveBranchId),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4),
      child: PopupMenuButton<String>(
        offset: const Offset(0, 45),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
                  size: 16, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: Text(
                  effectiveBranchId == null
                      ? 'All Branches'
                      : branchFilter.getBranchName(effectiveBranchId),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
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

  Widget _buildAppBarSearch(
      {required String hint,
      required BuildContext context,
      double width = 300}) {
    final searchService = context.watch<GlobalSearchService>();
    final colors = context.appColors;
    return Container(
      width: width,
      margin: const EdgeInsets.only(right: 16),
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
              const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
          isDense: true,
        ),
        style: TextStyle(fontSize: 14, color: colors.textPrimary),
      ),
    );
  }

  List<Widget> _getScreenActions(String title, BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;

    Widget buildButton({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
      bool filled = false,
    }) =>
        _buildAppBarButton(
          icon: icon,
          label: label,
          onTap: onTap,
          primary: primary,
          context: context,
          filled: filled,
        );

    switch (title) {
      case 'Staff Management':
        return [
          buildButton(
            icon: Icons.person_add,
            label: 'Add Staff',
            filled: true,
            onTap: () => _triggerScreenAction(ScreenAction.addStaff),
          ),
        ];
      case 'Attendance':
        return [
          buildButton(
            icon: Icons.download_rounded,
            label: 'Export Attendance',
            onTap: () => _showExportReport(preSelectedSections: {'attendance'}),
          ),
        ];
      case 'Payroll':
        return [];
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

  PreferredSizeWidget _buildAppBar(
      String appBarTitle, RestaurantStatusService statusService,
      {bool isMobile = true, Color? backgroundColor}) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final featureService = context.read<AppFeatureService>();
    final canAskQore = const FeatureAccessRequirement(
      label: 'Ask Qore',
      anyOf: [FeatureKey('ai', 'ask_qore')],
    ).allowsOperational(featureService);
    final canUseAttendanceClock = FeatureAccessMatrix.forTab(AppTab.attendance)
        .allows(featureService, isDevAdmin: false);
    final subtitle = _getScreenSubtitle(appBarTitle);
    final pageActions = _getScreenActions(appBarTitle, context);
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
      toolbarHeight: isMobile ? kToolbarHeight : 80,
      titleSpacing: isMobile ? null : 24,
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
            style: TextStyle(
              color: primary,
              fontWeight: FontWeight.bold,
              fontSize: isMobile ? 20 : 26,
              letterSpacing: 0,
            ),
          ),
          if (!isMobile && subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                subtitle,
                style: TextStyle(
                  fontSize: 14,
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
            appBarTitle == 'Central Kitchen') ...[
          if (appBarTitle == 'Dashboard')
            TextButton.icon(
              onPressed: () => _showExportReport(),
              icon: Icon(Icons.download_rounded,
                  color: Theme.of(context).colorScheme.primary, size: 20),
              label: Text(
                'Export Report',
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
          if (appBarTitle == 'Inventory') ...[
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
            if (canExportInventory)
              TextButton.icon(
                onPressed: () =>
                    _showExportReport(preSelectedSections: {'inventory'}),
                icon: Icon(Icons.download_rounded,
                    color: Theme.of(context).colorScheme.primary, size: 20),
                label: Text(
                  'Export Inventory',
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
          ],
          if (appBarTitle == 'Orders') ...[
            if (!isMobile)
              _buildAppBarSearch(
                  hint: 'Search order, customer, phone...', context: context),
            TextButton.icon(
              onPressed: () =>
                  _showExportReport(preSelectedSections: {'orders'}),
              icon: Icon(Icons.download_rounded,
                  color: Theme.of(context).colorScheme.primary, size: 20),
              label: Text(
                'Export Orders',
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
            TextButton.icon(
              onPressed: () => _showExportReport(
                  preSelectedSections: {'expense_summary', 'cash_flow'}),
              icon: Icon(Icons.download_rounded,
                  color: Theme.of(context).colorScheme.primary, size: 20),
              label: Text(
                'Export',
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
            TextButton.icon(
              onPressed: () => _showExportReport(preSelectedSections: {
                'promotions_performance',
                'customer_summary',
              }),
              icon: Icon(Icons.download_rounded,
                  color: Theme.of(context).colorScheme.primary, size: 20),
              label: Text(
                'Export Promotions',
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
          ],
          if (appBarTitle == 'Customer Outreach') ...[
            TextButton.icon(
              onPressed: () => _showExportReport(preSelectedSections: {
                'customer_summary',
                'promotions_performance',
                'order_details',
              }),
              icon: Icon(Icons.download_rounded,
                  color: Theme.of(context).colorScheme.primary, size: 20),
              label: Text(
                'Export Customers',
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
            TextButton.icon(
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
              icon: Icon(Icons.download_rounded,
                  color: Theme.of(context).colorScheme.primary, size: 20),
              label: Text(
                'Export Report',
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
          ],
          Container(
            height: 24,
            width: 1,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            color: Theme.of(context).dividerColor,
          ),
        ],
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
        if (canUseAttendanceClock) const MyTimeClockWidget(),
        _buildGlobalBranchSelector(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8.0),
          child: Row(
            children: [
              if (branchFilter.effectiveSelectedBranchId(userScope.branchIds) ==
                  null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.primary,
                      width: 1,
                    ),
                  ),
                  child: Text(
                    "ALL BRANCHES",
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.bold,
                      fontSize: 10,
                    ),
                  ),
                )
              else if (statusService.isLoading)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                )
              else
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: statusService.isOpen
                        ? Colors.green.withOpacity(0.1)
                        : Colors.red.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: statusService.isOpen ? Colors.green : Colors.red,
                      width: 1,
                    ),
                  ),
                  child: Text(
                    statusService.statusText.toUpperCase(),
                    style: TextStyle(
                      color: statusService.isOpen ? Colors.green : Colors.red,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ),
              const SizedBox(width: 8),
              if (branchFilter.effectiveSelectedBranchId(userScope.branchIds) !=
                  null)
                _buildRestaurantToggle(statusService),
              const SizedBox(width: 8),
            ],
          ),
        ),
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
      ],
      bottom: hasBottomRow
          ? PreferredSize(
              preferredSize: const Size.fromHeight(60),
              child: Container(
                padding: const EdgeInsets.only(left: 24, right: 24, bottom: 16),
                child: Row(
                  children: pageActions,
                ),
              ),
            )
          : null,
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
            _buildModernSettingsItem(isDark),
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
                      'assets/Qore.JPG',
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
                        'Management Suite',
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
                        'assets/Qore.JPG',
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
                Icon(section.icon,
                    size: 20, color: parentColor.withValues(alpha: 0.8)),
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
    final Color activeColor = colors.primary;
    final Color inactiveColor = colors.textMuted;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          _selectTabIndex(index);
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
              width: _isSidebarCollapsed ? 80 : 220,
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
    );
  }

  Widget _buildModernSettingsItem(bool isDark) {
    final userScope = context.read<UserScopeService>();
    if (!userScope.can(Permissions.canManageSettings) ||
        !FeatureAccessMatrix.forTab(AppTab.settings).allowsOperational(
          context.read<AppFeatureService>(),
        )) {
      return const SizedBox.shrink();
    }

    final colors = context.appColors;
    final Color inactiveColor = colors.textMuted;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _isSidebarCollapsed ? 0 : 16,
        vertical: 4,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SettingsScreen()),
            );
          },
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: _isSidebarCollapsed ? 0 : 16,
              vertical: 12,
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: _isSidebarCollapsed ? 80 : 220,
                child: Row(
                  mainAxisAlignment: _isSidebarCollapsed
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.settings_rounded,
                      size: _isSidebarCollapsed ? 24 : 20,
                      color: inactiveColor,
                    ),
                    if (!_isSidebarCollapsed) ...[
                      const SizedBox(width: 12),
                      Text(
                        'Settings',
                        style: TextStyle(
                          color: inactiveColor,
                          fontWeight: FontWeight.w500,
                          fontSize: 14,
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

  Widget _buildDevControlItem(bool isDark) {
    final screenConfig = _allScreens[AppTab.devControlPanel];
    if (screenConfig == null) return const SizedBox.shrink();
    final actualIndex = _screens.indexOf(screenConfig.screen);
    if (actualIndex < 0) return const SizedBox.shrink();
    final colors = context.appColors;
    final isSelected = _currentIndex == actualIndex;
    final activeColor = colors.primary;
    final inactiveColor = colors.textMuted;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: _isSidebarCollapsed ? 0 : 16,
        vertical: 4,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _selectTabIndex(actualIndex),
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
              width: _isSidebarCollapsed ? 80 : 220,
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
    final colors = context.appColors;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: _isSidebarCollapsed ? 0 : 20,
        vertical: 20,
      ),
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: _isSidebarCollapsed ? 0 : 4,
              vertical: 4,
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () {
                  HelpCenterDialog.show(context);
                },
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: _isSidebarCollapsed ? 0 : 16,
                    vertical: 12,
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const NeverScrollableScrollPhysics(),
                    child: SizedBox(
                      width: _isSidebarCollapsed ? 80 : 220,
                      child: Row(
                        mainAxisAlignment: _isSidebarCollapsed
                            ? MainAxisAlignment.center
                            : MainAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.help_center,
                            size: _isSidebarCollapsed ? 24 : 20,
                            color: colors.textMuted,
                          ),
                          if (!_isSidebarCollapsed) ...[
                            const SizedBox(width: 12),
                            Text(
                              'Help',
                              style: TextStyle(
                                color: colors.textMuted,
                                fontWeight: FontWeight.w500,
                                fontSize: 14,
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
          ),
          const SizedBox(height: 8),
          Tooltip(
            message: 'Edit profile',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => ProfileEditorDialog.show(context),
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: _isSidebarCollapsed ? 0 : 10,
                    vertical: 10,
                  ),
                  child: SizedBox(
                    width: _isSidebarCollapsed ? 80 : 220,
                    child: Row(
                      mainAxisAlignment: _isSidebarCollapsed
                          ? MainAxisAlignment.center
                          : MainAxisAlignment.start,
                      children: [
                        SafeNetworkAvatar(
                          imageUrl: userScope.profileImageUrl,
                          radius: 16,
                          backgroundColor: isDark
                              ? colors.surfaceSubtle
                              : colors.primary.withValues(alpha: 0.1),
                          iconColor: colors.primary,
                          fallbackText:
                              _profileInitials(_profileDisplayName(userScope)),
                        ),
                        if (!_isSidebarCollapsed) ...[
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _profileDisplayName(userScope),
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                    color: colors.textPrimary,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  _sidebarRoleLabel(userScope),
                                  style: TextStyle(
                                    color: colors.textMuted,
                                    fontSize: 11,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            Icons.edit_outlined,
                            size: 16,
                            color: colors.textMuted,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (!_isSidebarCollapsed)
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _showLogoutDialog(context, authService),
                icon: const Icon(Icons.logout, size: 16),
                label: const Text('Logout'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red.shade300,
                  side: BorderSide(color: Colors.red.withOpacity(0.2)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            )
          else
            IconButton(
              onPressed: () => _showLogoutDialog(context, authService),
              icon: Icon(
                Icons.logout,
                color: Colors.red.shade300,
                size: 20,
              ),
              tooltip: 'Logout',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
        ],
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

  String _sidebarRoleLabel(UserScopeService userScope) {
    if (userScope.isSuperAdmin) return 'Super Admin';
    final role = userScope.role.trim().replaceAll('_', ' ');
    if (role.isEmpty || role == 'unknown') return 'Staff';
    return role
        .split(' ')
        .where((part) => part.isNotEmpty)
        .map((part) => part[0].toUpperCase() + part.substring(1))
        .join(' ');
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
  final VoidCallback onNavigateToCK;
  const _CKAlertBanner({required this.onNavigateToCK});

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
            onPressed: () {
              ckAlerts.dismissAlert(alert.id);
              onNavigateToCK();
            },
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              backgroundColor: Colors.white.withOpacity(0.15),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('View',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 4),
          IconButton(
            onPressed: () => ckAlerts.dismissAlert(alert.id),
            icon: const Icon(Icons.close, color: Colors.white, size: 16),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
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

  @override
  void initState() {
    super.initState();
    _loadBranches();
  }

  Future<void> _loadBranches() async {
    if (widget.branchIds.isEmpty) {
      setState(() {
        _branches = [];
        _isLoading = false;
      });
      return;
    }

    try {
      final List<Map<String, dynamic>> loadedBranches = [];

      final futures = widget.branchIds
          .map((id) =>
              FirebaseFirestore.instance.collection('Branch').doc(id).get())
          .toList();

      final snapshots = await Future.wait(futures);

      for (final doc in snapshots) {
        if (doc.exists) {
          final data = doc.data()!;
          loadedBranches.add({
            'id': doc.id,
            'name': data['name'] ?? doc.id,
            'isOpen': data['isOpen'] ?? false,
          });
        }
      }

      if (mounted) {
        setState(() {
          _branches = loadedBranches;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading branches: $e');
      if (mounted) setState(() => _isLoading = false);
    }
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
              'The restaurant is closed according to the current schedule.\n\nTo open now, please update your Timings settings.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child:
                    const Text('Cancel', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (context) => const RestaurantTimingScreen()),
                  );
                },
                icon: const Icon(Icons.edit_calendar, size: 16),
                label: const Text('Update Timings'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Theme.of(context).colorScheme.onPrimary,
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
        showAppErrorDialog(context, e);
      }
    } finally {
      setState(() => _togglingIds.remove(branchId));
    }
  }

  Future<void> _executeBranchToggle(
      String branchId, bool newStatus, bool isScheduleOpen) async {
    setState(() => _togglingIds.add(branchId));

    try {
      final updateData = RestaurantStatusService.buildStatusUpdateData(
          newStatus, isScheduleOpen);

      await FirebaseFirestore.instance
          .collection('Branch')
          .doc(branchId)
          .update(updateData);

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
    } finally {
      setState(() => _togglingIds.remove(branchId));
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
                              activeColor: Colors.green,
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
