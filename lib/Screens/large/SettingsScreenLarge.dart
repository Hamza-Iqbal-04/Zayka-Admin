import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/Authorization.dart'; // For AuthService
import '../../Widgets/Permissions.dart'; // For permission constants
import '../../Widgets/BugReportDialog.dart'; // ✅ Bug Reporting
import '../../main.dart'; // UserScopeService
import '../../services/DashboardThemeService.dart'; // ✅ Added
import '../../services/app_update_service.dart'; // ✅ Force Update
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
    final effectiveSelectedSection = allowedSections.contains(_selectedSection)
        ? _selectedSection
        : (allowedSections.isNotEmpty
            ? allowedSections.first
            : _selectedSection);

    _ensureValidSelectedSection(allowedSections);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: Row(
          children: [
            ClipRect(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeInOut,
                width: _isSidebarCollapsed
                    ? _collapsedSidebarWidth
                    : _expandedSidebarWidth,
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor,
                  border: Border(
                      right: BorderSide(color: Theme.of(context).dividerColor)),
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final showExpanded =
                        constraints.maxWidth >= _sidebarExpandedThreshold;

                    return Column(
                      children: [
                        _buildSidebarHeader(
                          showExpanded: showExpanded,
                        ),
                        Expanded(
                          child: ListView(
                            padding: EdgeInsets.symmetric(
                              vertical: 20,
                              horizontal: showExpanded ? 12 : 0,
                            ),
                            children: [
                              _buildSectionHeader(
                                'Administration',
                                showExpanded: showExpanded,
                              ),
                              if (userScope.isSuperAdmin)
                                _NavItem(
                                  icon: Icons.access_time_rounded,
                                  label: 'Timings',
                                  id: 'timings',
                                  isSelected:
                                      effectiveSelectedSection == 'timings',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'timings',
                                  ),
                                ),
                              if (userScope.isSuperAdmin ||
                                  userScope.role
                                      .toLowerCase()
                                      .contains('branch'))
                                _NavItem(
                                  icon: Icons.history_edu_rounded,
                                  label: 'Order History',
                                  id: 'history',
                                  isSelected:
                                      effectiveSelectedSection == 'history',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'history',
                                  ),
                                ),
                              if (userScope.isSuperAdmin) ...[
                                _NavItem(
                                  icon: Icons.people_alt,
                                  label: 'Staff',
                                  id: 'staff',
                                  isSelected:
                                      effectiveSelectedSection == 'staff',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'staff',
                                  ),
                                ),
                                _NavItem(
                                  icon: Icons.business_outlined,
                                  label: 'Branches',
                                  id: 'branches',
                                  isSelected:
                                      effectiveSelectedSection == 'branches',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'branches',
                                  ),
                                ),
                                _NavItem(
                                  icon: Icons.analytics_outlined,
                                  label: 'Analytics',
                                  id: 'analytics',
                                  isSelected:
                                      effectiveSelectedSection == 'analytics',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'analytics',
                                  ),
                                ),
                                _NavItem(
                                  icon: Icons.color_lens_outlined,
                                  label: 'App Theme',
                                  id: 'app_theme',
                                  isSelected:
                                      effectiveSelectedSection == 'app_theme',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'app_theme',
                                  ),
                                ),
                              ],
                              if (userScope.can(Permissions.canManageCoupons))
                                _NavItem(
                                  icon: Icons.local_offer_rounded,
                                  label: 'Promotions',
                                  id: 'promotions',
                                  isSelected:
                                      effectiveSelectedSection == 'promotions',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'promotions',
                                  ),
                                ),
                              if (userScope.isSuperAdmin ||
                                  userScope.role == 'branch_admin')
                                _NavItem(
                                  icon: Icons.table_restaurant_rounded,
                                  label: 'Tables',
                                  id: 'tables',
                                  isSelected:
                                      effectiveSelectedSection == 'tables',
                                  isCollapsed: !showExpanded,
                                  onTap: () => setState(
                                    () => _selectedSection = 'tables',
                                  ),
                                ),
                              // ✅ Force Update — SuperAdmin only
                              if (userScope.isSuperAdmin)
                                _NavItem(
                                  icon: Icons.system_update_alt_rounded,
                                  label: 'Force Update',
                                  id: 'force_update',
                                  isSelected: false,
                                  isCollapsed: !showExpanded,
                                  iconColor: Colors.cyan,
                                  onTap: () => _showForceUpdateDialog(context),
                                ),
                              const SizedBox(height: 24),
                              _buildSectionHeader(
                                'Preferences',
                                showExpanded: showExpanded,
                              ),
                              _NavItem(
                                icon: context
                                        .watch<DashboardThemeService>()
                                        .isDarkMode
                                    ? Icons.dark_mode_rounded
                                    : Icons.light_mode_rounded,
                                label: 'Dark Mode',
                                id: 'dark_mode',
                                isSelected: false,
                                isCollapsed: !showExpanded,
                                iconColor: Colors.amber,
                                trailing: Switch(
                                  value: context
                                      .watch<DashboardThemeService>()
                                      .isDarkMode,
                                  onChanged: (value) {
                                    context
                                        .read<DashboardThemeService>()
                                        .toggleDarkMode();
                                  },
                                  activeColor:
                                      Theme.of(context).colorScheme.primary,
                                ),
                                onTap: () {
                                  context
                                      .read<DashboardThemeService>()
                                      .toggleDarkMode();
                                },
                              ),
                              _NavItem(
                                icon: Icons.notifications_outlined,
                                label: 'Notifications',
                                id: 'notifications',
                                isSelected: false,
                                isCollapsed: !showExpanded,
                                iconColor: Colors.red,
                                onTap: () => _showNotificationSettings(context),
                              ),
                              const SizedBox(height: 24),
                              _buildSectionHeader(
                                'Support',
                                showExpanded: showExpanded,
                              ),
                              _NavItem(
                                icon: Icons.bug_report_rounded,
                                label: 'Report a Bug',
                                id: 'bug_report',
                                isSelected: false,
                                isCollapsed: !showExpanded,
                                iconColor: const Color(0xFFD32F2F),
                                onTap: () => BugReportDialog.show(context),
                              ),
                              _buildSidebarFooter(showExpanded: showExpanded),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
            Expanded(
              child: Container(
                color: Theme.of(context).scaffoldBackgroundColor,
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
                child: Column(
                  children: [
                    _buildContentHeader(effectiveSelectedSection),
                    const SizedBox(height: 24),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(28),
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

  Widget _buildContentHeader(String selectedSection) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withOpacity(0.02)
            : Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
            color:
                Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.03),
            blurRadius: 18,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Wrap(
        spacing: 16,
        runSpacing: 16,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .primary
                        .withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _sectionTitle(selectedSection).toUpperCase(),
                    style: const TextStyle(
                      color: Colors.deepPurple,
                      fontWeight: FontWeight.w800,
                      fontSize: 11,
                      letterSpacing: 1.0,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  _sectionTitle(selectedSection),
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _sectionSubtitle(selectedSection),
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodySmall?.color,
                    height: 1.45,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton.icon(
            onPressed: _handleBackToHome,
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('Back to Home'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.deepPurple,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
              side: BorderSide(
                  color: Theme.of(context)
                      .colorScheme
                      .primary
                      .withValues(alpha: 0.2)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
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
        return const OrderHistoryScreen();
      // Placeholder for StaffManagementScreen check
      case 'staff':
        return const StaffManagementScreenLarge();
      case 'branches':
        return const BranchManagementScreenLarge();
      case 'analytics':
        return const AnalyticsScreenLarge();

      case 'promotions':
        return const PromotionsScreenLarge();
      case 'tables':
        return const TableManagementScreen();
      case 'app_theme':
        return const ThemeSettingsScreen();
      default:
        return const Center(child: Text('Select a section'));
    }
  }

  Widget _buildSidebarHeader({required bool showExpanded}) {
    return Container(
      height: 80,
      padding: EdgeInsets.symmetric(
        horizontal: !showExpanded ? 0 : 16,
        vertical: 12,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: SizedBox(
          width: !showExpanded ? 80 : 248,
          child: Row(
            mainAxisAlignment: !showExpanded
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              if (showExpanded) ...[
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.deepPurple.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(4.0),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.asset(
                        'assets/Qore.JPG',
                        height: 32,
                        width: 32,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Qore Admin',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              IconButton(
                onPressed: () =>
                    setState(() => _isSidebarCollapsed = !_isSidebarCollapsed),
                icon: Icon(
                  !showExpanded ? Icons.menu : Icons.menu_open,
                  color: Theme.of(context).colorScheme.primary,
                  size: 26,
                ),
                tooltip: !showExpanded ? 'Expand' : 'Collapse',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarFooter({required bool showExpanded}) {
    final userScope = context.read<UserScopeService>();
    final authService = context.read<AuthService>();

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: !showExpanded ? 0 : 20,
        vertical: 20,
      ),
      child: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            child: SizedBox(
              width: !showExpanded ? 80 : 240,
              child: Row(
                mainAxisAlignment: !showExpanded
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  CircleAvatar(
                    backgroundColor: Colors.deepPurple.withOpacity(0.1),
                    child: const Icon(Icons.person, color: Colors.deepPurple),
                  ),
                  if (showExpanded) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            userScope.userEmail.isNotEmpty
                                ? userScope.userEmail.split('@').first
                                : userScope.userIdentifier,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            userScope.role.toUpperCase(),
                            style: TextStyle(
                              color:
                                  Theme.of(context).textTheme.bodySmall?.color,
                              fontSize: 12,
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
          if (showExpanded)
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _showLogoutDialog(context, authService),
                icon: const Icon(Icons.logout, size: 18),
                label: const Text('Logout'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red,
                  side: BorderSide(color: Colors.red.withOpacity(0.3)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
              ),
            )
          else
            IconButton(
              onPressed: () => _showLogoutDialog(context, authService),
              icon: const Icon(Icons.logout, color: Colors.red),
              tooltip: 'Logout',
            ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, {required bool showExpanded}) {
    if (!showExpanded) {
      return const Divider(height: 32, indent: 16, endIndent: 16);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: Theme.of(context).textTheme.bodySmall?.color?.withOpacity(0.5),
          fontSize: 11,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.0,
        ),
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
                      content: Text('✅ Force update triggered for all clients!'),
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

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final String id;
  final bool isSelected;
  final VoidCallback onTap;
  final Widget? trailing;
  final Color? iconColor;
  final Color? textColor;
  final bool isCollapsed; // ✅ Added

  const _NavItem({
    required this.icon,
    required this.label,
    required this.id,
    required this.isSelected,
    required this.onTap,
    this.trailing,
    this.iconColor,
    this.textColor,
    this.isCollapsed = false, // ✅ Added
  });

  @override
  Widget build(BuildContext context) {
    final effectiveIconColor = iconColor ??
        (isSelected
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).iconTheme.color?.withOpacity(0.6));
    final effectiveTextColor = textColor ??
        (isSelected
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).textTheme.bodyLarge?.color);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: EdgeInsets.symmetric(
            horizontal: isCollapsed ? 0 : 16,
            vertical: 12,
          ),
          decoration: BoxDecoration(
            color: isSelected
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected
                  ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.2)
                  : Colors.transparent,
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final showLabel = !isCollapsed && constraints.maxWidth >= 140;
              final showTrailing =
                  showLabel && trailing != null && constraints.maxWidth >= 210;

              return ClipRect(
                child: Row(
                  mainAxisAlignment: showLabel
                      ? MainAxisAlignment.start
                      : MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 24, color: effectiveIconColor),
                    if (showLabel) ...[
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          label,
                          style: TextStyle(
                            color: effectiveTextColor,
                            fontWeight:
                                isSelected ? FontWeight.bold : FontWeight.w500,
                            fontSize: 14,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isSelected)
                        Icon(Icons.chevron_right,
                            size: 16,
                            color: Theme.of(context).colorScheme.primary),
                      if (showTrailing) trailing!,
                    ],
                  ],
                ),
              );
            },
          ),
        ),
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
        activeColor: Theme.of(context).colorScheme.primary,
      ),
    );
  }
}
