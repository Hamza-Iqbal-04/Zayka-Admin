import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/core/global_search_service.dart';

import '../../Widgets/Authorization.dart'; // For AuthService
import '../../Widgets/Permissions.dart'; // For permission constants
import '../../Widgets/BugReportDialog.dart'; // ✅ Bug Reporting
import '../../main.dart'; // UserScopeService
import '../../services/core/dashboard_theme_service.dart'; // ✅ Added
import '../../services/app/app_update_service.dart'; // ✅ Force Update
import '../../Widgets/notification.dart'; // ✅ Added

import 'analytics_screen_large.dart';
import 'promotions_screen_large.dart';
import '../management/BranchManagement.dart';
import '../orders/OrderHistory.dart';
import '../operations/RestaurantTimingScreen.dart';
import 'staff_management_screen_large.dart';
import '../management/TableManagement.dart';
import 'BranchManagementScreenLarge.dart';
import '../settings/ThemeSettingsScreen.dart'; // ✅ Added
import '../../Widgets/ExportReportDialog.dart';

class _SidebarColors {
  // ── Google Dark Mode Palette ──────────────────────────────────────────────────────
  static const Color surfaceVariant    = Color(0xFF303134);
  static const Color outlineVariant    = Color(0xFF303134);
  static const Color onSurfaceVariant  = Color(0xFF9AA0A6);
  static const Color primary           = Color(0xFF8AB4F8);
  static const Color onPrimary         = Color(0xFF202124);
  static const Color primaryContainer  = Color(0xFF303134);
}

class SettingsScreenLarge extends StatefulWidget {
  const SettingsScreenLarge({super.key});

  @override
  State<SettingsScreenLarge> createState() => _SettingsScreenLargeState();
}

class _SettingsScreenLargeState extends State<SettingsScreenLarge> {
  static const double _expandedSidebarWidth = 280;
  static const double _collapsedSidebarWidth = 88;
  static const double _sidebarExpandedThreshold = 220;

  String _selectedSection = 'timings';
  bool _isSidebarCollapsed = false;

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final authService = context.read<AuthService>();
    final allowedSections = _availableSections(userScope);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // ✅ Define the premium card theme here so we can apply it to the main content wrapper
    final Color cardBg =
        isDark ? const Color(0xFF303134) : Colors.white; // Google Surface
    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.5) // Google Outline
        : Colors.black.withOpacity(0.06);

    final effectiveSelectedSection = allowedSections.contains(_selectedSection)
        ? _selectedSection
        : (allowedSections.isNotEmpty
            ? allowedSections.first
            : _selectedSection);

    _ensureValidSelectedSection(allowedSections);

    return Scaffold(
      backgroundColor:
          isDark ? const Color(0xFF202124) : const Color(0xFFF3F4F6),
      body: SafeArea(
        child: Row(
          children: [
            _buildModernSettingsSidebar(context, userScope, authService),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(
                    top: 16, right: 16, bottom: 16, left: 0),
                child: Column(
                  children: [
                    _buildContentHeader(
                        effectiveSelectedSection, isDark, cardBg, glassBorder),
                    const SizedBox(height: 16),
                    Expanded(
                      // ✅ Added the premium elevated container wrapper around the inner pages
                      child: Container(
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: glassBorder, width: 1),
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
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          // ✅ Theme override forces all inner pages to become transparent and inherit the premium card background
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

    if (userScope.isSuperAdmin) {
      sections.add('timings');
    }
    if (userScope.isSuperAdmin ||
        userScope.role.toLowerCase().contains('branch')) {
      sections.add('history');
    }
    if (userScope.isSuperAdmin) {
      sections.addAll(['staff', 'branches', 'analytics', 'app_theme']);
    }
    if (userScope.can(Permissions.canManageCoupons)) {
      sections.add('promotions');
    }
    if (userScope.isSuperAdmin || userScope.role == 'branch_admin') {
      sections.add('tables');
    }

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
      case 'staff':
        return 'Staff Management';
      case 'branches':
        return 'Branch Settings';
      case 'analytics':
        return 'Analytics';
      case 'promotions':
        return 'Promotions';
      case 'tables':
        return 'Table Management';
      case 'app_theme':
        return 'Theme Settings';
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
      case 'staff':
        return 'Manage internal teams, permissions, and role assignments.';
      case 'branches':
        return 'Maintain branch-level configuration and business information.';
      case 'analytics':
        return 'Track operational performance and business trends.';
      case 'promotions':
        return 'Configure offers, campaigns, and discount rules.';
      case 'tables':
        return 'Adjust floor layout and dine-in table configuration.';
      case 'app_theme':
        return 'Customize visual identity and colors for all users.';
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
      case 'staff':
        return '';
      case 'branches':
        return '';
      case 'analytics':
        return '';
      case 'promotions':
        return '';
      case 'tables':
        return '';
      case 'app_theme':
        return '';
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: width,
      margin: const EdgeInsets.only(right: 16),
      child: TextField(
        onChanged: onChanged,
        decoration: InputDecoration(
          hintText: hint,
          prefixIcon: Icon(Icons.search,
              color: Theme.of(context).disabledColor, size: 18),
          filled: true,
          fillColor:
              isDark ? Colors.white.withOpacity(0.05) : const Color(0xFFF1F5F9),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none),
          contentPadding:
              const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
          isDense: true,
        ),
        style: const TextStyle(fontSize: 14),
      ),
    );
  }

  Widget _buildContentHeader(
      String selectedSection, bool isDark, Color cardBg, Color glassBorder) {
    final primary = Theme.of(context).colorScheme.primary;

    return Container(
      height: 80, // ✅ Matches exact height of MainScreen App Bar
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withOpacity(0.4)
                : Colors.black.withOpacity(0.06),
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // ── Title & Subtitle ──
          Expanded(
            child: Column(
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
                          fontSize: 26, // ✅ Matches MainScreen Title
                          letterSpacing: -0.5,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (_sectionTag(selectedSection).isNotEmpty) ...[
                      const SizedBox(width: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: primary.withOpacity(0.08),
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
                    color: Colors.grey.shade500,
                    fontWeight: FontWeight.normal,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),

          // ── Actions ──
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selectedSection == 'tables')
                  _buildAppBarSearch(
                    hint: 'Search branches or tables...',
                    onChanged: (v) => TableManagementScreen
                        .globalKey.currentState
                        ?.updateSearchQuery(v),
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
                    onTap: () => OrderHistoryScreen.globalKey.currentState
                        ?.selectDateRange(context),
                  ),
                ],
                if (selectedSection == 'branches' ||
                    selectedSection == 'analytics' ||
                    selectedSection == 'promotions') ...[
                  TextButton.icon(
                    onPressed: () {
                      ExportReportDialog.show(context, preSelectedSections: {
                        if (selectedSection == 'branches') ...{
                          'revenue_by_branch',
                          'sales_summary',
                        },
                        if (selectedSection == 'analytics') ...{
                          'sales_summary',
                          'revenue_by_source',
                          'item_wise_sales',
                        },
                        if (selectedSection == 'promotions') ...{
                          'promotions_performance',
                          'sales_summary',
                        }
                      });
                    },
                    icon:
                        Icon(Icons.download_rounded, color: primary, size: 20),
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
                          context: context,
                          builder: (_) => const BranchDialog()),
                    ),
                  if (selectedSection == 'promotions')
                    _buildAppBarButton(
                      icon: Icons.rocket_launch_rounded,
                      label: 'New Campaign',
                      filled: true,
                      primary: primary,
                      onTap: () => PromotionsScreenLargeState
                          .globalKey.currentState
                          ?.launchCampaign(),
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
          ),
        ],
      ),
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
        return OrderHistoryScreen(key: OrderHistoryScreen.globalKey);
      case 'staff':
        return const StaffManagementScreenLarge();
      case 'branches':
        return const BranchManagementScreenLarge();
      case 'analytics':
        return const AnalyticsScreenLarge();
      case 'promotions':
        return PromotionsScreenLarge(key: PromotionsScreenLargeState.globalKey);
      case 'tables':
        return TableManagementScreen(key: TableManagementScreen.globalKey);
      case 'app_theme':
        return const ThemeSettingsScreen();
      default:
        return const Center(child: Text('Select a section'));
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  //  MODERN SIDEBAR - Settings Variant
  // ═══════════════════════════════════════════════════════════════════════════

  Widget _buildModernSettingsSidebar(BuildContext context,
      UserScopeService userScope, AuthService authService) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;

    final Color sidebarBg = isDark
        ? const Color(0xFF303134) // Google Surface
        : Colors.white;

    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.5) // Google Outline
        : Colors.black.withOpacity(0.06);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      width: _isSidebarCollapsed ? 80 : 280,
      margin: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: sidebarBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: [
          // ✅ Deep premium shadow matching MainScreen
          BoxShadow(
            color: isDark
                ? Colors.black.withOpacity(0.4)
                : Colors.black.withOpacity(0.06),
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
            Divider(
                height: 1,
                color: isDark
                    ? const Color(0xFF303134)
                    : Colors.black.withOpacity(0.06),
                thickness: 1),
            Expanded(
              child: ListView(
                padding: EdgeInsets.symmetric(
                  vertical: 16,
                  horizontal: _isSidebarCollapsed ? 0 : 16,
                ),
                children: [
                  _buildSidebarSectionHeader('Administration', isDark),
                  if (userScope.isSuperAdmin)
                    _buildSettingsNavItem(
                      icon: Icons.access_time_rounded,
                      label: 'Timings',
                      id: 'timings',
                      isSelected: _selectedSection == 'timings',
                      isDark: isDark,
                      onTap: () => setState(() => _selectedSection = 'timings'),
                    ),
                  if (userScope.isSuperAdmin ||
                      userScope.role.toLowerCase().contains('branch'))
                    _buildSettingsNavItem(
                      icon: Icons.history_edu_rounded,
                      label: 'Order History',
                      id: 'history',
                      isSelected: _selectedSection == 'history',
                      isDark: isDark,
                      onTap: () => setState(() => _selectedSection = 'history'),
                    ),
                  if (userScope.isSuperAdmin) ...[
                    _buildSettingsNavItem(
                      icon: Icons.people_alt,
                      label: 'Staff',
                      id: 'staff',
                      isSelected: _selectedSection == 'staff',
                      isDark: isDark,
                      onTap: () => setState(() => _selectedSection = 'staff'),
                    ),
                    _buildSettingsNavItem(
                      icon: Icons.business_outlined,
                      label: 'Branches',
                      id: 'branches',
                      isSelected: _selectedSection == 'branches',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'branches'),
                    ),
                    _buildSettingsNavItem(
                      icon: Icons.analytics_outlined,
                      label: 'Analytics',
                      id: 'analytics',
                      isSelected: _selectedSection == 'analytics',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'analytics'),
                    ),
                    _buildSettingsNavItem(
                      icon: Icons.color_lens_outlined,
                      label: 'App Theme',
                      id: 'app_theme',
                      isSelected: _selectedSection == 'app_theme',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'app_theme'),
                    ),
                  ],
                  if (userScope.can(Permissions.canManageCoupons))
                    _buildSettingsNavItem(
                      icon: Icons.local_offer_rounded,
                      label: 'Promotions',
                      id: 'promotions',
                      isSelected: _selectedSection == 'promotions',
                      isDark: isDark,
                      onTap: () =>
                          setState(() => _selectedSection = 'promotions'),
                    ),
                  if (userScope.isSuperAdmin ||
                      userScope.role == 'branch_admin')
                    _buildSettingsNavItem(
                      icon: Icons.table_restaurant_rounded,
                      label: 'Tables',
                      id: 'tables',
                      isSelected: _selectedSection == 'tables',
                      isDark: isDark,
                      onTap: () => setState(() => _selectedSection = 'tables'),
                    ),
                  if (userScope.isSuperAdmin)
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
                  _buildSidebarSectionHeader('Preferences', isDark),
                  _buildDarkModeToggle(isDark),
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
                ],
              ),
            ),
            Divider(
                height: 1,
                color: isDark
                    ? const Color(0xFF303134)
                    : Colors.black.withOpacity(0.06),
                thickness: 1),
            _buildSettingsSidebarFooter(isDark, userScope, authService),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsSidebarHeader(bool isDark) {
    return Container(
      height: 80,
      padding: EdgeInsets.symmetric(
        horizontal: _isSidebarCollapsed ? 0 : 24,
        vertical: 12,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: SizedBox(
          width: _isSidebarCollapsed ? 80 : 232,
          child: Row(
            mainAxisAlignment: _isSidebarCollapsed
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              if (!_isSidebarCollapsed) ...[
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(
                      colors: isDark
                          ? [const Color(0xFF8AB4F8), const Color(0xFF4A148C)]
                          : [
                              Theme.of(context)
                                  .colorScheme
                                  .primary
                                  .withOpacity(0.5),
                              Theme.of(context).colorScheme.primary
                            ],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Theme.of(context)
                            .colorScheme
                            .primary
                            .withOpacity(0.3),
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
                          fontSize: 24,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -1,
                          color: isDark ? Colors.white : Colors.black,
                        ),
                      ),
                      Text(
                        'Settings',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 2,
                          color: isDark
                              ? const Color(0xFFA1A1A1)
                              : Colors.grey.shade600,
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
                        colors: isDark
                            ? [const Color(0xFF8AB4F8), const Color(0xFF4A148C)]
                            : [
                                Theme.of(context)
                                    .colorScheme
                                    .primary
                                    .withOpacity(0.5),
                                Theme.of(context).colorScheme.primary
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
                    color: isDark
                        ? const Color(0xFFA1A1A1)
                        : Theme.of(context).colorScheme.primary,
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
    final Color activeColor = Theme.of(context).colorScheme.primary;
    final Color inactiveColor =
        isDark ? const Color(0xFFA1A1A1) : Colors.grey.shade600;
    final Color effectiveIconColor =
        iconColor ?? (isSelected ? activeColor : inactiveColor);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: EdgeInsets.symmetric(
              horizontal: _isSidebarCollapsed ? 0 : 16,
              vertical: 12,
            ),
            decoration: BoxDecoration(
              color: isSelected
                  ? activeColor.withOpacity(0.1)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isSelected 
                    ? activeColor.withOpacity(0.5) 
                    : Colors.transparent,
              ),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: _isSidebarCollapsed ? 80 : 216,
                child: Row(
                  mainAxisAlignment: _isSidebarCollapsed
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: [
                    Icon(icon,
                        size: _isSidebarCollapsed ? 24 : 20,
                        color: effectiveIconColor),
                    if (!_isSidebarCollapsed) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          label,
                          style: TextStyle(
                            color: isSelected ? activeColor : inactiveColor,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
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
    );
  }

  Widget _buildDarkModeToggle(bool isDark) {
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
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Theme.of(context).colorScheme.primary : null),
        activeTrackColor: Theme.of(context).colorScheme.primary.withOpacity(isDark ? 0.2 : 0.1),
        inactiveTrackColor: isDark ? Colors.white10 : Colors.grey[200],
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      onTap: () {
        context.read<DashboardThemeService>().toggleDarkMode();
      },
    );
  }

  Widget _buildSidebarSectionHeader(String title, bool isDark) {
    if (!_isSidebarCollapsed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
        child: Text(
          title.toUpperCase(),
          style: TextStyle(
            color: isDark
                ? const Color(0xFFA1A1A1).withOpacity(0.5)
                : Colors.grey.shade500,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
          ),
        ),
      );
    }
    return Divider(
        height: 32,
        indent: 16,
        endIndent: 16,
        color:
            isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06));
  }

  Widget _buildSettingsSidebarFooter(
      bool isDark, UserScopeService userScope, AuthService authService) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: _isSidebarCollapsed ? 0 : 20,
        vertical: 20,
      ),
      child: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            child: SizedBox(
              width: _isSidebarCollapsed ? 80 : 220,
              child: Row(
                mainAxisAlignment: _isSidebarCollapsed
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  CircleAvatar(
                    radius: 16,
                    backgroundColor: isDark
                        ? Colors.black.withOpacity(0.4)
                        : Theme.of(context)
                            .colorScheme
                            .primary
                            .withOpacity(0.1),
                    child: Icon(
                      Icons.person,
                      color: isDark
                          ? const Color(0xFF8AB4F8)
                          : Theme.of(context).colorScheme.primary,
                      size: 18,
                    ),
                  ),
                  if (!_isSidebarCollapsed) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            userScope.userEmail.isNotEmpty
                                ? userScope.userEmail.split('@').first
                                : userScope.userIdentifier,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                              color: isDark ? Colors.white : Colors.black,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            userScope.isSuperAdmin
                                ? 'Super Admin'
                                : 'Branch Admin',
                            style: TextStyle(
                              color: isDark
                                  ? const Color(0xFFA1A1A1)
                                  : Colors.grey.shade600,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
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
              icon: Icon(Icons.logout, color: Colors.red.shade300, size: 20),
              tooltip: 'Logout',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
        ],
      ),
    );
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

  // ✅ Force Update confirmation dialog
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
              'This will immediately clear the cache and reload the app for ALL active users.\n\nUse this after deploying a new version.',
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
              Navigator.pop(ctx);
              try {
                final userScope = context.read<UserScopeService>();
                await AppUpdateService().triggerForceUpdate(
                  triggeredBy: userScope.userIdentifier,
                  reason: reasonController.text.trim().isNotEmpty
                      ? reasonController.text.trim()
                      : 'App updated',
                );
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content:
                          Text('✅ Force update triggered for all clients!'),
                      backgroundColor: Colors.green,
                    ),
                  );
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('❌ Failed to trigger update: $e'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
            icon: const Icon(Icons.send, size: 18),
            label: const Text('Trigger Update'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyan,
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
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Theme.of(context).colorScheme.primary : null),
        activeTrackColor: Theme.of(context).colorScheme.primary.withOpacity(Theme.of(context).brightness == Brightness.dark ? 0.2 : 0.1),
        inactiveTrackColor: Theme.of(context).brightness == Brightness.dark ? Colors.white10 : Colors.grey[200],
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
    );
  }
}
