import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';

import '../../Widgets/Authorization.dart'; // For AuthService
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/Permissions.dart'; // For permission constants
import '../../Widgets/BugReportDialog.dart'; // âœ… Bug Reporting
import '../../main.dart'; // UserScopeService
import '../../services/core/dashboard_theme_service.dart'; // âœ… Added
import '../../services/app/app_update_service.dart'; // âœ… Force Update
import '../../Widgets/notification.dart'; // âœ… Added
import '../../Widgets/SafeNetworkAvatar.dart';
import '../../Widgets/profile_editor_dialog.dart';
import '../../Widgets/HelpCenterDialog.dart';

import 'promotions_screen_large.dart';
import '../management/BranchManagement.dart';
import '../orders/OrderHistory.dart';
import '../operations/RestaurantTimingScreen.dart';
import '../management/TableManagement.dart';
import 'BranchManagementScreenLarge.dart';
import '../settings/ThemeSettingsScreen.dart'; // âœ… Added
import '../settings/AggregatorSettingsScreen.dart';
import '../settings/PrinterSettingsDialog.dart';
import '../../Widgets/ExportReportDialog.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../kiosk/kiosk_launch_dialog.dart'; // âœ… Customer Kiosk
import '../settings/BackupRestoreScreen.dart'; // ✅ Backup & Restore
import '../settings/DataMaintenanceScreen.dart'; // ✅ Data Maintenance
import '../settings/RiderAssignmentSettingsScreen.dart'; // ✅ Rider Assignment Settings
import '../settings/KioskSettingsScreen.dart'; // ✅ Kiosk Settings
import '../settings/PosOrderSettingsScreen.dart'; // ✅ POS Auto-Accept Settings

class SettingsScreenLarge extends StatefulWidget {
  const SettingsScreenLarge({super.key});

  @override
  State<SettingsScreenLarge> createState() => _SettingsScreenLargeState();
}

class _SettingsScreenLargeState extends State<SettingsScreenLarge> {
  static const double _desktopSidebarWidth = 280;
  static const double _tabletSidebarWidth = 204;
  static const double _collapsedSidebarWidth = 76;

  String _selectedSection = 'timings';
  bool _isSidebarCollapsed = false;
  bool _didInitCompactSidebar = false;

  // Instance-level keys to prevent static duplicate GlobalKey collisions in AnimatedSwitcher
  final GlobalKey<OrderHistoryScreenState> _orderHistoryKey =
      GlobalKey<OrderHistoryScreenState>();
  final GlobalKey _tableManagementKey = GlobalKey();
  final GlobalKey<PromotionsScreenLargeState> _promotionsKey =
      GlobalKey<PromotionsScreenLargeState>();

  bool get _settingsSidebarCollapsed => _isSidebarCollapsed;

  double get _settingsSidebarExpandedWidth =>
      ResponsiveHelper.viewportSizeOf(context).width < 1200
          ? _tabletSidebarWidth
          : _desktopSidebarWidth;

  double get _settingsSidebarHeaderPadding =>
      _settingsSidebarExpandedWidth < 260 ? 16 : 24;

  double get _settingsSidebarListPadding =>
      _settingsSidebarExpandedWidth < 260 ? 10 : 16;

  double get _settingsSidebarItemPadding =>
      _settingsSidebarExpandedWidth < 260 ? 12 : 16;

  double get _settingsSidebarHeaderContentWidth => _settingsSidebarCollapsed
      ? 80.0
      : (_settingsSidebarExpandedWidth - (_settingsSidebarHeaderPadding * 2))
          .clamp(160.0, 232.0)
          .toDouble();

  double get _settingsSidebarItemContentWidth => _settingsSidebarCollapsed
      ? 80.0
      : (_settingsSidebarExpandedWidth -
              (_settingsSidebarListPadding * 2) -
              (_settingsSidebarItemPadding * 2))
          .clamp(144.0, 216.0)
          .toDouble();

  @override
  Widget build(BuildContext context) {
    if (!_didInitCompactSidebar) {
      _didInitCompactSidebar = true;
      if (ResponsiveHelper.isCompactWithinLarge(context)) {
        _isSidebarCollapsed = true;
      }
    }
    final bool compactShell = ResponsiveHelper.isCompactWithinLarge(context);
    final double outerPad = compactShell ? 10 : 16;
    final userScope = context.watch<UserScopeService>();
    final featureDependency = context.select<AppFeatureService, String>(
      (service) => service.accessSignature,
    );
    final authService = context.read<AuthService>();
    final allowedSections = _availableSections(userScope);
    final colors = context.appColors;
    final _ = featureDependency;

    // âœ… Define the premium card theme here so we can apply it to the main content wrapper
    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;

    final effectiveSelectedSection = allowedSections.contains(_selectedSection)
        ? _selectedSection
        : (allowedSections.isNotEmpty
            ? allowedSections.first
            : _selectedSection);

    _ensureValidSelectedSection(allowedSections);

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: SafeArea(
        child: Row(
          children: [
            _buildModernSettingsSidebar(context, userScope, authService),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                    top: outerPad, right: outerPad, bottom: outerPad, left: 0),
                child: Column(
                  children: [
                    _buildContentHeader(
                        effectiveSelectedSection, cardBg, glassBorder),
                    SizedBox(height: compactShell ? 10 : 16),
                    Expanded(
                      // âœ… Added the premium elevated container wrapper around the inner pages
                      child: Container(
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: glassBorder, width: 1),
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
                          borderRadius: BorderRadius.circular(24),
                          // âœ… Theme override forces all inner pages to become transparent and inherit the premium card background
                          child: Theme(
                            data: Theme.of(context).copyWith(
                              scaffoldBackgroundColor: Colors.transparent,
                            ),
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 180),
                              child: KeyedSubtree(
                                key: ValueKey(effectiveSelectedSection),
                                child: _buildContent(
                                  userScope,
                                  allowedSections,
                                  effectiveSelectedSection,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<String> _availableSections(UserScopeService userScope) {
    final sections = <String>[];
    final features = context.read<AppFeatureService>();

    bool allowed(String section) =>
        FeatureAccessMatrix.requirementForSettingsSection(section).allows(
          features,
          isDevAdmin: false,
        );

    final isAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;

    if (isAdmin && allowed('timings')) {
      sections.add('timings');
    }
    if ((isAdmin || userScope.role.toLowerCase().contains('branch')) &&
        allowed('history')) {
      sections.add('history');
    }
    if (isAdmin && allowed('branches')) {
      sections.add('branches');
    }
    if (isAdmin && allowed('aggregators')) {
      sections.add('aggregators');
    }
    if (isAdmin && allowed('app_theme')) {
      sections.add('app_theme');
    }
    if (userScope.can(Permissions.canManageCoupons) && allowed('promotions')) {
      sections.add('promotions');
    }
    if ((isAdmin || userScope.role == 'branch_admin') && allowed('tables')) {
      sections.add('tables');
    }
    if (isAdmin ||
        userScope.role.toLowerCase().contains('branch') ||
        userScope.role.toLowerCase() == 'manager') {
      sections.add('pos_order_settings');
    }
    if (isAdmin) {
      sections.add('rider_assignment');
      sections.add('backup_restore');
      sections.add('data_maintenance');
      sections.add('kiosk_settings');
    }

    sections.add('terms_conditions');

    return sections;
  }

  void _ensureValidSelectedSection(List<String> allowedSections) {
    if (allowedSections.isEmpty || allowedSections.contains(_selectedSection)) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || allowedSections.isEmpty) {
        return;
      }

      setState(() {
        _selectedSection = allowedSections.first;
      });
    });
  }

  void _handleBackToHome() {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }
  }

  String _sectionTitle(String section) {
    switch (section) {
      case 'timings':
        return 'Restaurant Timings';
      case 'history':
        return 'Order History';
      case 'branches':
        return 'Branch Settings';
      case 'aggregators':
        return 'Aggregator Setup';
      case 'promotions':
        return 'Promotions';
      case 'tables':
        return 'Table Management';
      case 'app_theme':
        return 'Theme Settings';
      case 'rider_assignment':
        return 'Rider Assignment';
      case 'backup_restore':
        return 'Backup & Restore';
      case 'data_maintenance':
        return 'Data Maintenance & Sync';
      case 'kiosk_settings':
        return 'Kiosk Settings';
      case 'pos_order_settings':
        return 'POS Order Settings';
      case 'terms_conditions':
        return 'Terms & Conditions';
      default:
        return 'Settings';
    }
  }

  String _sectionSubtitle(String section) {
    switch (section) {
      case 'timings':
        return 'Control open hours and service windows across branches.';
      case 'history':
        return 'Review historical orders with operational context and filters.';
      case 'branches':
        return 'Maintain branch-level configuration and business information.';
      case 'aggregators':
        return 'Manage third-party order fees, rider mode, and settlement rules.';
      case 'promotions':
        return 'Configure offers, campaigns, and discount rules.';
      case 'tables':
        return 'Adjust floor layout and dine-in table configuration.';
      case 'app_theme':
        return 'Customize visual identity and colors for all users.';
      case 'rider_assignment':
        return 'Configure auto-dispatching, timeout limits, and rider workflow rules.';
      case 'backup_restore':
        return 'Create encrypted local backups and restore your data.';
      case 'data_maintenance':
        return 'Repair dish branch associations, recalculate recipe costs, and sync inventory.';
      case 'kiosk_settings':
        return 'Manage self-service kiosks, timeouts, pricing rules, and fleet telemetry.';
      case 'pos_order_settings':
        return 'Configure POS-only auto-accept delay or send orders directly to Preparing.';
      case 'terms_conditions':
        return 'Review Zayka platform agreement and legal policies.';
      default:
        return 'Operational settings for the admin platform.';
    }
  }

  String _sectionTag(String section) {
    switch (section) {
      case 'timings':
        return '';
      case 'history':
        return '';
      case 'branches':
        return '';
      case 'aggregators':
        return '';
      case 'promotions':
        return '';
      case 'tables':
        return '';
      case 'app_theme':
        return '';
      case 'rider_assignment':
        return 'DISPATCH';
      case 'backup_restore':
        return 'DATA';
      case 'data_maintenance':
        return 'MAINTENANCE';
      case 'kiosk_settings':
        return 'KIOSK';
      case 'pos_order_settings':
        return 'POS';
      case 'terms_conditions':
        return 'LEGAL';
      default:
        return 'SYSTEM';
    }
  }

  Widget _buildAppBarButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    required Color primary,
    bool filled = false,
  }) {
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
                foregroundColor: Theme.of(context).textTheme.bodyLarge?.color,
                side: BorderSide(color: Theme.of(context).dividerColor),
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
      required ValueChanged<String> onChanged,
      double width = 300}) {
    final colors = context.appColors;
    return Container(
      width: width,
      margin: const EdgeInsets.only(right: 16),
      child: TextField(
        onChanged: onChanged,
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

  Widget _buildContentHeader(
      String selectedSection, Color cardBg, Color glassBorder) {
    final colors = context.appColors;
    final primary = colors.primary;

    Widget titleBlock() {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  _sectionTitle(selectedSection),
                  style: TextStyle(
                    color: primary,
                    fontWeight: FontWeight.bold,
                    fontSize: 26,
                    letterSpacing: 0,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_sectionTag(selectedSection).isNotEmpty) ...[
                const SizedBox(width: 12),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _sectionTag(selectedSection),
                    style: TextStyle(
                      color: primary,
                      fontWeight: FontWeight.w800,
                      fontSize: 10,
                      letterSpacing: 1.0,
                    ),
                  ),
                ),
              ]
            ],
          ),
          const SizedBox(height: 2),
          Text(
            _sectionSubtitle(selectedSection),
            style: TextStyle(
              fontSize: 14,
              color: colors.textMuted,
              fontWeight: FontWeight.normal,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      );
    }

    Widget actionsRow() {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selectedSection == 'tables')
              _buildAppBarSearch(
                hint: 'Search branches or tables...',
                onChanged: (v) {
                  final dynamic state = _tableManagementKey.currentState;
                  if (state != null) {
                    try {
                      state.updateSearchQuery(v);
                    } catch (_) {}
                  }
                },
                width: 240,
              ),
            if (selectedSection == 'history') ...[
              _buildAppBarSearch(
                hint: 'Search orders...',
                onChanged: (v) => context
                    .read<GlobalSearchService>()
                    .updateQuery(v.trim().toLowerCase()),
                width: 220,
              ),
              _buildAppBarButton(
                icon: Icons.calendar_month_rounded,
                label: 'Filter Date',
                primary: primary,
                onTap: () => _orderHistoryKey.currentState?.selectDateRange(context),
              ),
            ],
            if (selectedSection == 'branches' ||
                selectedSection == 'promotions') ...[
              TextButton.icon(
                onPressed: () {
                  ExportReportDialog.show(context, preSelectedSections: {
                    if (selectedSection == 'branches') ...{
                      'revenue_by_branch',
                      'sales_summary',
                    },
                    if (selectedSection == 'promotions') ...{
                      'promotions_performance',
                      'customer_summary',
                      'sales_summary',
                    }
                  });
                },
                icon: Icon(Icons.download_rounded, color: primary, size: 20),
                label: Text(
                  'Export Report',
                  style: TextStyle(
                    color: primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ),
              const SizedBox(width: 8),
              if (selectedSection == 'branches')
                _buildAppBarButton(
                  icon: Icons.add,
                  label: 'New Branch',
                  filled: true,
                  primary: primary,
                  onTap: () => showDialog(
                      context: context, builder: (_) => const BranchDialog()),
                ),
              if (selectedSection == 'promotions')
                _buildAppBarButton(
                  icon: Icons.rocket_launch_rounded,
                  label: 'New Campaign',
                  filled: true,
                  primary: primary,
                  onTap: () => _promotionsKey.currentState?.launchCampaign(),
                ),
              Container(
                height: 24,
                width: 1,
                margin: const EdgeInsets.only(left: 4, right: 12),
                color: Theme.of(context).dividerColor,
              ),
            ],
            _buildAppBarButton(
              icon: Icons.arrow_back_rounded,
              label: 'Back to Home',
              primary: primary,
              onTap: _handleBackToHome,
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompactHeader = constraints.maxWidth < 860;
        return Container(
          width: double.infinity,
          constraints: const BoxConstraints(minHeight: 80),
          padding: EdgeInsets.symmetric(
            horizontal: isCompactHeader ? 18 : 24,
            vertical: 12,
          ),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: glassBorder, width: 1),
            boxShadow: [
              BoxShadow(
                color: colors.shadow,
                blurRadius: 32,
                spreadRadius: -4,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: isCompactHeader
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    titleBlock(),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: actionsRow(),
                    ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: titleBlock()),
                    const SizedBox(width: 16),
                    Flexible(
                        child: Align(
                      alignment: Alignment.centerRight,
                      child: actionsRow(),
                    )),
                  ],
                ),
        );
      },
    );
  }

  Widget _buildContent(
    UserScopeService userScope,
    List<String> allowedSections,
    String selectedSection,
  ) {
    if (allowedSections.isEmpty) {
      return Center(
        child: Text(
          'No settings sections available for this account.',
          style: TextStyle(color: Theme.of(context).textTheme.bodyLarge?.color),
        ),
      );
    }

    switch (selectedSection) {
      case 'timings':
        return const RestaurantTimingScreen();
      case 'history':
        return OrderHistoryScreen(key: _orderHistoryKey);
      case 'branches':
        return const BranchManagementScreenLarge();
      case 'aggregators':
        return const AggregatorSettingsScreen();
      case 'promotions':
        return PromotionsScreenLarge(key: _promotionsKey);
      case 'tables':
        return TableManagementScreen(key: _tableManagementKey);
      case 'app_theme':
        return const ThemeSettingsScreen();
      case 'rider_assignment':
        return const RiderAssignmentSettingsScreen();
      case 'backup_restore':
        return const BackupRestoreScreen();
      case 'data_maintenance':
        return const DataMaintenanceScreen();
      case 'kiosk_settings':
        return const KioskSettingsScreen();
      case 'pos_order_settings':
        return const PosOrderSettingsScreen();
      case 'terms_conditions':
        return const _TermsConditionsDisplayWidget();
      default:
        return const Center(child: Text('Select a section'));
    }
  }

  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•
  //  MODERN SIDEBAR - Settings Variant
  // â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•â•

  Widget _buildModernSettingsSidebar(BuildContext context,
      UserScopeService userScope, AuthService authService) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final colors = context.appColors;
    final allowedSections = _availableSections(userScope).toSet();

    final Color sidebarBg = colors.surface;
    final Color glassBorder = colors.border;

    final double sidebarMargin =
        ResponsiveHelper.isCompactWithinLarge(context) ? 10 : 16;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      width: _settingsSidebarCollapsed
          ? _collapsedSidebarWidth
          : _settingsSidebarExpandedWidth,
      margin: EdgeInsets.all(sidebarMargin),
      decoration: BoxDecoration(
        color: sidebarBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: [
          // âœ… Deep premium shadow matching MainScreen
          BoxShadow(
            color: colors.shadow,
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Column(
          children: [
            _buildSettingsSidebarHeader(isDark),
            Divider(height: 1, color: colors.border, thickness: 1),
            Expanded(
              child: ListView(
                padding: EdgeInsets.symmetric(
                  vertical: 16,
                  horizontal: _settingsSidebarCollapsed
                      ? 0
                      : _settingsSidebarListPadding,
                ),
                children: [
                  _buildSidebarSectionHeader('Administration', isDark),
                  if (allowedSections.contains('timings'))
                    _buildSettingsNavItem(
                      icon: Icons.access_time_rounded,
                      label: 'Timings',
                      id: 'timings',
                      isSelected: _selectedSection == 'timings',
                      isDark: isDark,
                      onTap: () => setState(() => _selectedSection = 'timings'),
                    ),
                  if (allowedSections.contains('history'))
                    _buildSettingsNavItem(
                      icon: Icons.history_edu_rounded,
                      label: 'Order History',
                      id: 'history',
                      isSelected: _selectedSection == 'history',
                      isDark: isDark,
                      onTap: () => setState(() => _selectedSection = 'history'),
                    ),
                  if (allowedSections.contains('branches'))
                    _buildSettingsNavItem(
                      icon: Icons.business_outlined,
                      label: 'Branches',
                      id: 'branches',
                      isSelected: _selectedSection == 'branches',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'branches'),
                    ),
                  if (allowedSections.contains('aggregators'))
                    _buildSettingsNavItem(
                      icon: Icons.hub_outlined,
                      label: 'Aggregators',
                      id: 'aggregators',
                      isSelected: _selectedSection == 'aggregators',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'aggregators'),
                    ),
                  if (allowedSections.contains('app_theme'))
                    _buildSettingsNavItem(
                      icon: Icons.color_lens_outlined,
                      label: 'App Theme',
                      id: 'app_theme',
                      isSelected: _selectedSection == 'app_theme',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'app_theme'),
                    ),
                  if (allowedSections.contains('rider_assignment'))
                    _buildSettingsNavItem(
                      icon: Icons.two_wheeler_rounded,
                      label: 'Rider Assignment',
                      id: 'rider_assignment',
                      isSelected: _selectedSection == 'rider_assignment',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'rider_assignment'),
                    ),
                  if (allowedSections.contains('promotions'))
                    _buildSettingsNavItem(
                      icon: Icons.local_offer_rounded,
                      label: 'Promotions',
                      id: 'promotions',
                      isSelected: _selectedSection == 'promotions',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'promotions'),
                    ),
                  if (allowedSections.contains('pos_order_settings'))
                    _buildSettingsNavItem(
                      icon: Icons.timer_outlined,
                      label: 'POS Auto-Accept',
                      id: 'pos_order_settings',
                      isSelected: _selectedSection == 'pos_order_settings',
                      isDark: isDark,
                      iconColor: const Color(0xFFEF4444),
                      onTap: () =>
                          setState(() => _selectedSection = 'pos_order_settings'),
                    ),
                  if (allowedSections.contains('tables'))
                    _buildSettingsNavItem(
                      icon: Icons.table_restaurant_rounded,
                      label: 'Tables',
                      id: 'tables',
                      isSelected: _selectedSection == 'tables',
                      isDark: isDark,
                      onTap: () => setState(() => _selectedSection = 'tables'),
                    ),
                  if (userScope.isDevAdmin)
                    _buildSettingsNavItem(
                      icon: Icons.system_update_alt_rounded,
                      label: 'Force Update',
                      id: 'force_update',
                      isSelected: false,
                      isDark: isDark,
                      iconColor: Colors.cyan,
                      onTap: () => _showForceUpdateDialog(context),
                    ),
                  const SizedBox(height: 24),
                  // âœ… Customer Kiosk section (superadmin only)
                  if (userScope.isSuperAdmin || userScope.isDevAdmin) ...[
                    _buildSidebarSectionHeader('Kiosk', isDark),
                    _buildSettingsNavItem(
                      icon: Icons.tune_rounded,
                      label: 'Kiosk Settings',
                      id: 'kiosk_settings',
                      isSelected: _selectedSection == 'kiosk_settings',
                      isDark: isDark,
                      iconColor: const Color(0xFFFFBC0D),
                      onTap: () =>
                          setState(() => _selectedSection = 'kiosk_settings'),
                    ),
                    _buildSettingsNavItem(
                      icon: Icons.tablet_android_rounded,
                      label: 'Launch Kiosk',
                      id: 'customer_kiosk',
                      isSelected: false,
                      isDark: isDark,
                      iconColor: const Color(0xFF4F8EF7),
                      onTap: () => showDialog(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => const KioskLaunchDialog(),
                      ),
                    ),
                    const SizedBox(height: 24),
                  ],
                  // ✅ Data section (superadmin only)
                  if (allowedSections.contains('backup_restore')) ...[
                    _buildSidebarSectionHeader('Data', isDark),
                    _buildSettingsNavItem(
                      icon: Icons.backup_outlined,
                      label: 'Backup & Restore',
                      id: 'backup_restore',
                      isSelected: _selectedSection == 'backup_restore',
                      isDark: isDark,
                      iconColor: const Color(0xFF7C3AED),
                      onTap: () =>
                          setState(() => _selectedSection = 'backup_restore'),
                    ),
                    _buildSettingsNavItem(
                      icon: Icons.build_circle_outlined,
                      label: 'Data Maintenance',
                      id: 'data_maintenance',
                      isSelected: _selectedSection == 'data_maintenance',
                      isDark: isDark,
                      iconColor: const Color(0xFF10B981),
                      onTap: () =>
                          setState(() => _selectedSection = 'data_maintenance'),
                    ),
                    const SizedBox(height: 24),
                  ],
                  _buildSidebarSectionHeader('Preferences', isDark),
                  _buildDarkModeToggle(isDark),
                  _buildSettingsNavItem(
                    icon: Icons.print_rounded,
                    label: 'Thermal Printers',
                    id: 'printers',
                    isSelected: false,
                    isDark: isDark,
                    iconColor: const Color(0xFF3B82F6),
                    onTap: () => PrinterSettingsDialog.show(context),
                  ),
                  _buildSettingsNavItem(
                    icon: Icons.notifications_outlined,
                    label: 'Notifications',
                    id: 'notifications',
                    isSelected: false,
                    isDark: isDark,
                    iconColor: Colors.red,
                    onTap: () => _showNotificationSettings(context),
                  ),
                  const SizedBox(height: 24),
                  _buildSidebarSectionHeader('Support', isDark),
                  _buildSettingsNavItem(
                    icon: Icons.bug_report_rounded,
                    label: 'Report a Bug',
                    id: 'bug_report',
                    isSelected: false,
                    isDark: isDark,
                    iconColor: const Color(0xFFD32F2F),
                    onTap: () => BugReportDialog.show(context),
                  ),
                  const SizedBox(height: 24),
                  _buildSidebarSectionHeader('Legal', isDark),
                  _buildSettingsNavItem(
                    icon: Icons.description_outlined,
                    label: 'Terms & Conditions',
                    id: 'terms_conditions',
                    isSelected: _selectedSection == 'terms_conditions',
                    isDark: isDark,
                    onTap: () => setState(() => _selectedSection = 'terms_conditions'),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.border, thickness: 1),
            _buildSettingsSidebarFooter(isDark, userScope, authService),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsSidebarHeader(bool isDark) {
    final colors = context.appColors;
    return Container(
      height: 80,
      padding: EdgeInsets.symmetric(
        horizontal:
            _settingsSidebarCollapsed ? 0 : _settingsSidebarHeaderPadding,
        vertical: 12,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: SizedBox(
          width: _settingsSidebarHeaderContentWidth,
          child: Row(
            mainAxisAlignment: _settingsSidebarCollapsed
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              if (!_settingsSidebarCollapsed) ...[
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(
                      colors: [
                        colors.primary.withValues(alpha: 0.6),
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
                          fontSize: 24,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -1,
                          color: colors.textPrimary,
                        ),
                      ),
                      Text(
                        'Settings',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 2,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ] else ...[
                // Small logo when collapsed
                GestureDetector(
                  onTap: () => setState(() => _isSidebarCollapsed = false),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      gradient: LinearGradient(
                        colors: [
                          colors.primary.withValues(alpha: 0.6),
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
              if (!_settingsSidebarCollapsed)
                IconButton(
                  onPressed: () => setState(
                      () => _isSidebarCollapsed = !_isSidebarCollapsed),
                  icon: Icon(
                    _settingsSidebarCollapsed ? Icons.menu : Icons.menu_open,
                    color: isDark ? colors.textMuted : colors.primary,
                    size: 22,
                  ),
                  tooltip: _settingsSidebarCollapsed ? 'Expand' : 'Collapse',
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

  Widget _buildSettingsNavItem({
    required IconData icon,
    required String label,
    required String id,
    required bool isSelected,
    required bool isDark,
    required VoidCallback onTap,
    Color? iconColor,
    Widget? trailing,
  }) {
    final colors = context.appColors;
    final Color activeColor = colors.primary;
    final Color inactiveColor = colors.textMuted;
    final Color effectiveIconColor =
        iconColor ?? (isSelected ? activeColor : inactiveColor);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Tooltip(
        message: label,
        waitDuration: const Duration(milliseconds: 450),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(16),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: EdgeInsets.symmetric(
                horizontal:
                    _settingsSidebarCollapsed ? 0 : _settingsSidebarItemPadding,
                vertical: 12,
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
                  width: _settingsSidebarItemContentWidth,
                  child: Row(
                    mainAxisAlignment: _settingsSidebarCollapsed
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    children: [
                      Icon(
                        icon,
                        size: _settingsSidebarCollapsed ? 24 : 20,
                        color: isSelected ? Colors.white : effectiveIconColor,
                      ),
                      if (!_settingsSidebarCollapsed) ...[
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            label,
                            style: TextStyle(
                              color: isSelected ? Colors.white : inactiveColor,
                              fontWeight: isSelected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              fontSize: 14,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (trailing != null) trailing,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDarkModeToggle(bool isDark) {
    final colors = context.appColors;
    return _buildSettingsNavItem(
      icon: context.watch<DashboardThemeService>().isDarkMode
          ? Icons.dark_mode_rounded
          : Icons.light_mode_rounded,
      label: 'Dark Mode',
      id: 'dark_mode',
      isSelected: false,
      isDark: isDark,
      iconColor: Colors.amber,
      trailing: Switch(
        value: context.watch<DashboardThemeService>().isDarkMode,
        onChanged: (value) {
          context.read<DashboardThemeService>().toggleDarkMode();
        },
        thumbColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? colors.primary : null),
        activeTrackColor:
            colors.primary.withValues(alpha: isDark ? 0.25 : 0.14),
        inactiveTrackColor: colors.surfaceSubtle,
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      onTap: () {
        context.read<DashboardThemeService>().toggleDarkMode();
      },
    );
  }

  Widget _buildSidebarSectionHeader(String title, bool isDark) {
    final colors = context.appColors;
    if (!_settingsSidebarCollapsed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
        child: Text(
          title.toUpperCase(),
          style: TextStyle(
            color: colors.textMuted.withValues(alpha: 0.75),
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
          ),
        ),
      );
    }
    return Divider(height: 32, indent: 16, endIndent: 16, color: colors.border);
  }

  Widget _buildSettingsSidebarFooter(
      bool isDark, UserScopeService userScope, AuthService authService) {
    final utilityButtons = <Widget>[
      _buildSettingsSidebarUtilityButton(
        tooltip: 'Back to home',
        icon: Icons.home_rounded,
        onTap: _handleBackToHome,
      ),
      _buildSettingsSidebarUtilityButton(
        tooltip: 'Help',
        icon: Icons.help_center_rounded,
        onTap: () => HelpCenterDialog.show(context),
      ),
      _buildSettingsSidebarProfileButton(userScope, isDark),
      _buildSettingsSidebarLogoutButton(authService),
    ];

    final Widget utilityRow = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (int index = 0; index < utilityButtons.length; index++) ...[
          if (index > 0) const SizedBox(width: 8),
          utilityButtons[index],
        ],
      ],
    );

    final Widget utilityGrid = SizedBox(
      width: 72,
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: utilityButtons,
      ),
    );

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: _settingsSidebarCollapsed
            ? 0
            : (_settingsSidebarExpandedWidth < 260 ? 12 : 16),
        vertical: _settingsSidebarExpandedWidth < 260 ? 12 : 16,
      ),
      child: _settingsSidebarCollapsed ? utilityGrid : utilityRow,
    );
  }

  Widget _buildSettingsSidebarUtilityButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
    Color? foregroundColor,
    Color? backgroundColor,
  }) {
    final colors = context.appColors;
    final double size = _settingsSidebarCollapsed
        ? 32
        : (_settingsSidebarExpandedWidth < 260 ? 38 : 42);
    final double iconSize = _settingsSidebarCollapsed
        ? 17
        : (_settingsSidebarExpandedWidth < 260 ? 18 : 20);

    return Tooltip(
      message: tooltip,
      child: SizedBox.square(
        dimension: size,
        child: Material(
          color: backgroundColor ?? colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Icon(
              icon,
              size: iconSize,
              color: foregroundColor ?? colors.textMuted,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsSidebarProfileButton(
    UserScopeService userScope,
    bool isDark,
  ) {
    final colors = context.appColors;
    final double size = _settingsSidebarCollapsed
        ? 32
        : (_settingsSidebarExpandedWidth < 260 ? 38 : 42);
    final double radius = _settingsSidebarCollapsed
        ? 11
        : (_settingsSidebarExpandedWidth < 260 ? 13 : 15);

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

  Widget _buildSettingsSidebarLogoutButton(AuthService authService) {
    final colors = context.appColors;
    return _buildSettingsSidebarUtilityButton(
      tooltip: 'Logout',
      icon: Icons.logout_rounded,
      foregroundColor: colors.danger,
      backgroundColor: colors.danger.withValues(alpha: 0.08),
      onTap: () => _showLogoutDialog(context, authService),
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

  void _showNotificationSettings(BuildContext context) {
    final notificationService = context.read<OrderNotificationService>();
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Notification Settings'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _NotificationSettingItem(
                  title: 'Play Sound on Order',
                  subtitle: 'Play a sound for new orders',
                  value: notificationService.playSound,
                  onChanged: (value) {
                    notificationService.setPlaySound(value);
                    setState(() {});
                  },
                ),
                _NotificationSettingItem(
                  title: 'Vibrate on Order',
                  subtitle: 'Vibrate for new orders',
                  value: notificationService.vibrate,
                  onChanged: (value) {
                    notificationService.setVibrate(value);
                    setState(() {});
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
  }

  // âœ… Force Update confirmation dialog
  void _showForceUpdateDialog(BuildContext context) {
    final reasonController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.system_update_alt_rounded, color: Colors.cyan),
            SizedBox(width: 12),
            Text('Force Update All Clients'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'This will clear deploy caches, preserve user sign-in, and reload the app for every active web user.\n\nUse this after deploying a new version.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: reasonController,
              decoration: const InputDecoration(
                labelText: 'Reason (optional)',
                hintText: 'e.g. Bug fixes deployed',
              ),
              maxLength: 100,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton.icon(
            onPressed: () async {
              final hostContext = context;
              final triggeredBy =
                  hostContext.read<UserScopeService>().userIdentifier;
              final reason = reasonController.text.trim().isNotEmpty
                  ? reasonController.text.trim()
                  : 'App updated';
              Navigator.pop(ctx);
              try {
                await AppUpdateService().triggerForceUpdate(
                  triggeredBy: triggeredBy,
                  isDevAdmin: hostContext.read<UserScopeService>().isDevAdmin,
                  reason: reason,
                );
                if (hostContext.mounted) {
                  ScaffoldMessenger.of(hostContext).showSnackBar(
                    const SnackBar(
                      content:
                          Text('Force update triggered for active clients.'),
                      backgroundColor: Colors.green,
                    ),
                  );
                }
              } catch (e) {
                if (AppErrorDialog.isFirebaseShutdownNoise(e)) return;
                if (hostContext.mounted) {
                  showAppErrorDialog(
                    hostContext,
                    Exception('Failed to trigger update: $e'),
                  );
                }
              }
            },
            icon: const Icon(Icons.send, size: 18),
            label: const Text('Trigger Update'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyan,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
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

class _NotificationSettingItem extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _NotificationSettingItem({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: Switch(
        value: value,
        onChanged: onChanged,
        thumbColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected)
                ? Theme.of(context).colorScheme.primary
                : null),
        activeTrackColor: Theme.of(context).colorScheme.primary.withValues(alpha: 
            Theme.of(context).brightness == Brightness.dark ? 0.2 : 0.1),
        inactiveTrackColor: Theme.of(context).brightness == Brightness.dark
            ? Colors.white10
            : Colors.grey[200],
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
    );
  }
}

class _TermsConditionsDisplayWidget extends StatelessWidget {
  const _TermsConditionsDisplayWidget();

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SingleChildScrollView(
        padding: EdgeInsets.all(compact ? 16 : 32),
        child: Container(
          padding: EdgeInsets.all(compact ? 18 : 32),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ZAYKA PLATFORM AGREEMENT',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 20,
                ),
              ),
              const SizedBox(height: 16),
              const Divider(),
              const SizedBox(height: 16),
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
    );
  }
}

