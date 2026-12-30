import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AccessDeniedWidget.dart';
import '../../Widgets/Authorization.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/notification.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/BugReportDialog.dart'; // âœ… Bug Reporting
import '../../utils/responsive_helper.dart'; // âœ… Added
import '../../main.dart';
import '../../services/core/dashboard_theme_service.dart'; // âœ… Added
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/app/app_update_service.dart'; // âœ… Force Update
import '../analytics/AnalyticsScreen.dart';
import '../management/BranchManagement.dart';
import '../mobile/mobile_promotions_hub_screen.dart';
import '../mobile/mobile_reports_screen.dart';
import '../large/promotions_screen_large.dart';
import '../orders/OrderHistory.dart';
import '../operations/RestaurantTimingScreen.dart';
import '../large/SettingsScreenLarge.dart'; // âœ… Added

import '../management/TableManagement.dart';
import 'AggregatorSettingsScreen.dart';
import 'ThemeSettingsScreen.dart';
import 'TermsAndConditionsScreen.dart';
import 'PrinterSettingsDialog.dart';
import 'PosOrderSettingsScreen.dart';
import '../../theme/app_theme_tokens.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../kiosk/kiosk_launch_dialog.dart'; // ✅ Customer Kiosk
import 'BackupRestoreScreen.dart'; // ✅ Backup & Restore

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // State to track logout process
  final bool _isLoggingOut = false;

  // Cache permission state to prevent flash during scope reload
  bool? _hadPermissionOnInit;

  late OrderNotificationService _notificationService;

  @override
  void initState() {
    super.initState();
    _notificationService = context.read<OrderNotificationService>();
    // Load branch names immediately when settings screen opens
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final userScope = context.read<UserScopeService>();
      final branchFilter = context.read<BranchFilterService>();
      if (userScope.branchIds.isNotEmpty) {
        branchFilter.loadBranchNames(userScope.branchIds);
      }
    });
  }

  void _handleBackToHome() {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }
  }

  PreferredSizeWidget _buildSettingsAppBar() {
    final canPop = Navigator.of(context).canPop();
    final colors = context.appColors;
    return AppBar(
      elevation: 0,
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      automaticallyImplyLeading: false,
      leading: canPop
          ? IconButton(
              onPressed: _handleBackToHome,
              icon: Icon(
                Icons.arrow_back_rounded,
                color: colors.primary,
              ),
              tooltip: 'Back to Home',
            )
          : null,
      title: Text(
        'Settings',
        style: TextStyle(
          fontWeight: FontWeight.w900,
          color: colors.primary,
          fontSize: 21,
        ),
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Divider(height: 1, color: colors.border),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // ✅ RESPONSIVE CHECK
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return const SettingsScreenLarge();
    }

    // Check if logging out FIRST to prevent Access Denied flicker
    if (_isLoggingOut) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(
                  color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 16),
              const Text("Signing out...",
                  style: TextStyle(color: Colors.grey)),
            ],
          ),
        ),
      );
    }

    final userScope = context.watch<UserScopeService>();
    final authService = context.read<AuthService>();
    // Listen to branch filter changes to rebuild when names are loaded
    context.watch<BranchFilterService>();
    final featureDependency = context.select<AppFeatureService, String>(
      (service) => service.accessSignature,
    );
    final featureService = context.read<AppFeatureService>();
    final _ = featureDependency;
    final isAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;
    bool settingEnabled(String subFeature) => FeatureAccessRequirement(
          label: subFeature.replaceAll('_', ' '),
          anyOf: [FeatureKey('settings', subFeature)],
        ).allowsOperational(featureService);
    bool sectionEnabled(String section) =>
        FeatureAccessMatrix.requirementForSettingsSection(section)
            .allowsOperational(featureService);

    // Cache permission state when first loaded
    if (_hadPermissionOnInit == null && userScope.isLoaded) {
      _hadPermissionOnInit = userScope.can(Permissions.canManageSettings);
    }

    // Show loading while scope is loading/reloading
    if (!userScope.isLoaded) {
      return Scaffold(
        backgroundColor: context.appColors.pageBackground,
        appBar: _buildSettingsAppBar(),
        body: const QoreMobileAsyncState(
          title: 'Loading settings',
          message: 'Preparing your workspace controls.',
          isLoading: true,
        ),
      );
    }

    // Permission check - with flash prevention
    if (!userScope.can(Permissions.canManageSettings)) {
      // If we had permission before, show loading instead of Access Denied
      if (_hadPermissionOnInit == true) {
        return Scaffold(
          backgroundColor: context.appColors.pageBackground,
          appBar: _buildSettingsAppBar(),
          body: const QoreMobileAsyncState(
            title: 'Refreshing settings',
            message: 'Checking your enabled modules.',
            isLoading: true,
          ),
        );
      }
      return Scaffold(
        backgroundColor: context.appColors.pageBackground,
        appBar: _buildSettingsAppBar(),
        body: const AccessDeniedWidget(permission: 'manage settings'),
      );
    }

    // Update cached permission state
    _hadPermissionOnInit = true;

    return Scaffold(
      backgroundColor: context.appColors.pageBackground,
      appBar: _buildSettingsAppBar(),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: SingleChildScrollView(
            padding: qoreMobileScreenPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Profile Card
                _buildProfileCard(userScope, authService),
                const SizedBox(height: 24),

                // Administration Section
                if (isAdmin || userScope.can(Permissions.canManageCoupons)) ...[
                  _buildSectionTitle(
                    'Administration',
                    Icons.admin_panel_settings,
                  ),
                  const SizedBox(height: 12),
                  _buildGroupedSettingsCard([
                    if (isAdmin && settingEnabled('timing_management'))
                      _SettingsItem(
                        icon: Icons.access_time_rounded,
                        title: 'Restaurant Timings',
                        subtitle: 'Manage opening hours',
                        iconColor: Colors.orange,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) =>
                                const RestaurantTimingScreen(),
                          ),
                        ),
                      ),
                    if ((isAdmin || userScope.role == 'branchadmin') &&
                        sectionEnabled('history'))
                      _SettingsItem(
                        icon: Icons.history_edu_rounded,
                        title: 'Order History',
                        subtitle: 'View past orders',
                        iconColor: Colors.blue,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) => const OrderHistoryScreen(),
                          ),
                        ),
                      ),
                    if (userScope.can(Permissions.canManageCoupons) &&
                        sectionEnabled('promotions'))
                      _SettingsItem(
                        icon: Icons.local_offer_rounded,
                        title: 'Promotions & Deals',
                        subtitle: 'Coupons, Combos & Sales',
                        iconColor: Colors.pink,
                        onTap: () {
                          final nav = AppTabNavigationScope.maybeRead(context);
                          if (nav != null) {
                            nav(AppTab.promotions);
                            return;
                          }
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (context) =>
                                  ResponsiveHelper.isLargeWorkspace(context)
                                      ? const PromotionsScreenLarge()
                                      : const MobilePromotionsHubScreen(),
                            ),
                          );
                        },
                      ),
                    // Branch Settings - Super Admin only
                    if (isAdmin && settingEnabled('branch_management'))
                      _SettingsItem(
                        icon: Icons.business_outlined,
                        title: 'Branch Settings',
                        subtitle: 'Manage branches',
                        iconColor: Colors.indigo,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) =>
                                const BranchManagementScreen(),
                          ),
                        ),
                      ),
                    if ((isAdmin || userScope.role == 'branch_admin') &&
                        settingEnabled('table_management'))
                      _SettingsItem(
                        icon: Icons.table_restaurant_rounded,
                        title: 'Table Management',
                        subtitle: 'Manage restaurant tables',
                        iconColor: Colors.teal,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) => const TableManagementScreen(),
                          ),
                        ),
                      ),
                    if (isAdmin &&
                        FeatureAccessMatrix.forTab(AppTab.reportOperations)
                            .allows(
                          featureService,
                          isDevAdmin: false,
                        ))
                      _SettingsItem(
                        icon: Icons.analytics_outlined,
                        title: 'Business Analytics',
                        subtitle: 'View reports & insights',
                        iconColor: Colors.green,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) =>
                                ResponsiveHelper.isMobile(context)
                                    ? const MobileReportsScreen(
                                        kind: MobileReportKind.operations,
                                      )
                                    : const AnalyticsScreen(),
                          ),
                        ),
                      ),
                    if (isAdmin && settingEnabled('aggregator_settings'))
                      _SettingsItem(
                        icon: Icons.hub_outlined,
                        title: 'Aggregator Setup',
                        subtitle: 'Fees, commissions & rider mode',
                        iconColor: Colors.teal,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) =>
                                const AggregatorSettingsScreen(),
                          ),
                        ),
                      ),
                    // Developer-only release control.
                    if (userScope.isDevAdmin)
                      _SettingsItem(
                        icon: Icons.system_update_alt_rounded,
                        title: 'Force Update All Clients',
                        subtitle: 'Clear cache & reload for all users',
                        iconColor: Colors.cyan,
                        onTap: () => _showForceUpdateDialog(context),
                      ),
                  ]),
                  const SizedBox(height: 24),
                ],

                // ✅ Customer Kiosk Section (superadmin / devadmin only)
                if (isAdmin) ...[
                  _buildSectionTitle('Customer Kiosk', Icons.tablet_android_rounded),
                  const SizedBox(height: 12),
                  _buildGroupedSettingsCard([
                    _SettingsItem(
                      icon: Icons.tablet_android_rounded,
                      title: 'Self-Service Kiosk',
                      subtitle: 'Launch customer ordering kiosk',
                      iconColor: const Color(0xFF4F8EF7),
                      onTap: () => showDialog(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => const KioskLaunchDialog(),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 24),
                ],

                // App Preferences Section - Only Notifications
                _buildSectionTitle('App Preferences', Icons.tune_rounded),
                const SizedBox(height: 12),
                _buildGroupedSettingsCard([
                  if (settingEnabled('theme_settings'))
                    _SettingsItem(
                      icon: Icons.display_settings_rounded,
                      title: 'Display & Theme',
                      subtitle: 'Zoom, text size, and brand color',
                      iconColor: Theme.of(context).colorScheme.primary,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (context) => Scaffold(
                            appBar: AppBar(
                              title: const Text('Display & Theme'),
                              centerTitle: true,
                            ),
                            body: const ThemeSettingsScreen(),
                          ),
                        ),
                      ),
                    ),
                  if (settingEnabled('theme_settings'))
                    _SettingsItem(
                      icon: context.watch<DashboardThemeService>().isDarkMode
                          ? Icons.dark_mode_rounded
                          : Icons.light_mode_rounded,
                      title: 'Dashboard Appearance',
                      subtitle: 'Toggle dark mode',
                      iconColor: Colors.amber,
                      onTap: () {}, // Handled by trailing switch
                      trailing: Switch(
                        value:
                            context.watch<DashboardThemeService>().isDarkMode,
                        onChanged: (value) {
                          context
                              .read<DashboardThemeService>()
                              .toggleDarkMode();
                        },
                        activeColor: Theme.of(context).colorScheme.primary,
                        activeTrackColor: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 
                                Theme.of(context).brightness == Brightness.dark
                                    ? 0.2
                                    : 0.1),
                        inactiveTrackColor:
                            Theme.of(context).brightness == Brightness.dark
                                ? Colors.white10
                                : Colors.grey[200],
                        trackOutlineColor:
                            WidgetStateProperty.all(Colors.transparent),
                      ),
                    ),
                  _SettingsItem(
                    icon: Icons.print_rounded,
                    title: 'Thermal Printers',
                    subtitle: 'Receipt & Kitchen KOT printer routing',
                    iconColor: const Color(0xFF3B82F6),
                    onTap: () => PrinterSettingsDialog.show(context),
                  ),
                  if (isAdmin || userScope.role == 'branch_admin')
                    _SettingsItem(
                      icon: Icons.timer_outlined,
                      title: 'POS Auto-Accept',
                      subtitle: 'Set delay or send POS orders directly to Preparing',
                      iconColor: const Color(0xFFEF4444),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) =>
                              const PosOrderSettingsScreen(embedded: false),
                        ),
                      ),
                    ),
                  _SettingsItem(
                    icon: Icons.notifications_outlined,
                    title: 'Notifications',
                    subtitle: 'Push alerts & sounds',
                    iconColor: Colors.red,
                    onTap: () => _showNotificationSettings(context),
                  ),
                ]),
                const SizedBox(height: 16),

                // ✅ Backup & Restore Section
                if (isAdmin) ...[
                  _buildSectionTitle('Data', Icons.storage_outlined),
                  const SizedBox(height: 12),
                  _buildGroupedSettingsCard([
                    _SettingsItem(
                      icon: Icons.backup_outlined,
                      title: 'Backup & Restore',
                      subtitle: 'Create encrypted local backups',
                      iconColor: const Color(0xFF7C3AED),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (context) => const BackupRestoreScreen(),
                        ),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 24),
                ],

                // ✅ Support & Feedback Section
                _buildSectionTitle('Support & Feedback', Icons.support_agent),
                const SizedBox(height: 12),
                _buildGroupedSettingsCard([
                  _SettingsItem(
                    icon: Icons.bug_report_rounded,
                    title: 'Report a Bug',
                    subtitle: 'Help us fix issues faster',
                    iconColor: const Color(0xFFD32F2F),
                    onTap: () => BugReportDialog.show(context),
                  ),
                ]),
                const SizedBox(height: 24),

                // âœ… Legal Section
                _buildSectionTitle('Legal', Icons.gavel_rounded),
                const SizedBox(height: 12),
                _buildGroupedSettingsCard([
                  _SettingsItem(
                    icon: Icons.description_outlined,
                    title: 'Terms & Conditions',
                    subtitle: 'Review Zayka platform agreement',
                    iconColor: Colors.blueGrey,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (context) => const TermsAndConditionsScreen(),
                      ),
                    ),
                  ),
                ]),
                const SizedBox(height: 32),

                // Logout Button
                _buildLogoutButton(authService),
                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProfileCard(
    UserScopeService userScope,
    AuthService authService,
  ) {
    final colors = context.appColors;
    final identifier = userScope.userEmail.isNotEmpty
        ? userScope.userEmail
        : userScope.userIdentifier;
    final initials =
        identifier.isNotEmpty ? identifier.substring(0, 2).toUpperCase() : 'U';

    // Get branch names
    final branchFilter = context.read<BranchFilterService>();
    String branchText = '';

    final scopedBranchIds = userScope.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList();
    if (scopedBranchIds.isEmpty) {
      branchText = 'No Branch Assigned';
    } else if (scopedBranchIds.length == 1) {
      branchText = branchFilter.getBranchName(scopedBranchIds.first);
    } else {
      // Multiple branches
      final names =
          scopedBranchIds.map((id) => branchFilter.getBranchName(id)).toList();
      if (names.length > 2) {
        branchText = '${names.take(2).join(", ")} +${names.length - 2} more';
      } else {
        branchText = names.join(", ");
      }
    }

    return QoreMobileCard(
      padding: const EdgeInsets.all(20),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 420;

          final avatar = Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              color: colors.primary,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Center(
              child: Text(
                initials,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 22,
                ),
              ),
            ),
          );

          final info = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                identifier,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                  color:
                          _getRoleColor(userScope.role).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _formatRole(userScope.role),
                      style: TextStyle(
                        color: _getRoleColor(userScope.role),
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              if (userScope.branchIds.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.store,
                        size: 14,
                        color: colors.textMuted),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        branchText,
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 12,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: isCompact ? 2 : 1,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          );

          if (isCompact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    avatar,
                    const SizedBox(width: 16),
                    Expanded(child: info),
                  ],
                ),
              ],
            );
          }

          return Row(
            children: [
              avatar,
              const SizedBox(width: 16),
              Expanded(child: info),
            ],
          );
        },
      ),
    );
  }

  Color _getRoleColor(String role) {
    switch (role.toLowerCase()) {
      case 'super_admin':
        return Theme.of(context).colorScheme.primary;
      case 'branch_admin':
        return Colors.blue;
      case 'manager':
        return Colors.teal;
      default:
        return Colors.grey;
    }
  }

  String _formatRole(String role) {
    return role
        .replaceAll('_', ' ')
        .split(' ')
        .map(
          (word) => word.isNotEmpty
              ? '${word[0].toUpperCase()}${word.substring(1)}'
              : '',
        )
        .join(' ');
  }

  Widget _buildSectionTitle(String title, IconData icon) {
    final colors = context.appColors;
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: colors.primary, size: 18),
        ),
        const SizedBox(width: 12),
        Text(
          title,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: Theme.of(context).textTheme.titleLarge?.color,
          ),
        ),
      ],
    );
  }

  Widget _buildGroupedSettingsCard(List<_SettingsItem> items) {
    // Filter out null items
    final validItems = items.where((item) => true).toList();
    if (validItems.isEmpty) return const SizedBox.shrink();

    return QoreMobileCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: validItems.asMap().entries.map((entry) {
          final index = entry.key;
          final item = entry.value;
          final isLast = index == validItems.length - 1;

          return Column(
            children: [
              _buildSettingsRow(item),
              if (!isLast)
                Divider(
                  height: 1,
                  indent: 72,
                  endIndent: 16,
                  color: Theme.of(context).dividerColor,
                ),
            ],
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSettingsRow(_SettingsItem item) {
    return InkWell(
      onTap: item.trailing != null ? null : item.onTap,
      borderRadius: BorderRadius.circular(16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 360;
          final iconCard = Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: item.iconColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(item.icon, color: item.iconColor, size: 20),
          );

          final textBlock = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              Text(
                item.subtitle,
                style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).textTheme.bodySmall?.color),
                maxLines: isCompact ? 2 : 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          );

          final trailingWidget = item.trailing ??
              Icon(
                Icons.chevron_right_rounded,
                color: Theme.of(context).iconTheme.color?.withValues(alpha: 0.4),
                size: 22,
              );

          if (isCompact) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      iconCard,
                      const SizedBox(width: 16),
                      Expanded(child: textBlock),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: trailingWidget,
                  ),
                ],
              ),
            );
          }

          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                iconCard,
                const SizedBox(width: 16),
                Expanded(child: textBlock),
                const SizedBox(width: 12),
                trailingWidget,
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildLogoutButton(AuthService authService) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFFF5252), Color(0xFFD32F2F)],
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.red.withValues(alpha: 0.3),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _showLogoutDialog(context, authService),
          borderRadius: BorderRadius.circular(16),
          child: const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.logout_rounded, color: Colors.white, size: 22),
                SizedBox(width: 12),
                Text(
                  'Sign Out',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget buildSectionHeader(String title, IconData icon) {
    final colors = context.appColors;
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: colors.primary, size: 20),
        ),
        const SizedBox(width: 12),
        Text(
          title,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: colors.primary,
          ),
        ),
      ],
    );
  }

  Widget buildSettingsCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color? iconColor,
    Color? cardColor,
  }) {
    final effectiveIconColor = iconColor ?? context.appColors.primary;
    final effectiveCardColor = cardColor ?? Colors.white;

    return Container(
      decoration: BoxDecoration(
        color: effectiveCardColor,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: effectiveIconColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, color: effectiveIconColor, size: 26),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 14, color: Colors.grey[600]),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.grey[100],
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 16,
                  color: Colors.grey[600],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showNotificationSettings(BuildContext context) {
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
                  value: _notificationService.playSound,
                  onChanged: (value) {
                    _notificationService.setPlaySound(value);
                    setState(() {});
                  },
                ),
                _NotificationSettingItem(
                  title: 'Vibrate on Order',
                  subtitle: 'Vibrate for new orders',
                  value: _notificationService.vibrate,
                  onChanged: (value) {
                    _notificationService.setVibrate(value);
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

  // âœ… FIXED LOGOUT FUNCTION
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
      ),
    );
  }
}

// âœ… NEW: SuperAdmin-aware status card with branch selector
class _SuperAdminStatusCard extends StatefulWidget {
  final UserScopeService userScope;

  const _SuperAdminStatusCard({required this.userScope});

  @override
  State<_SuperAdminStatusCard> createState() => _SuperAdminStatusCardState();
}

class _SuperAdminStatusCardState extends State<_SuperAdminStatusCard> {
  List<Map<String, dynamic>> _branches = [];
  String? _selectedBranchId;
  bool _isLoading = true;
  bool _isToggling = false;
  bool _isOpen = false;

  @override
  void initState() {
    super.initState();
    _loadBranches();
  }

  Future<void> _loadBranches() async {
    try {
      // Check if SuperAdmin has multiple branches assigned
      final hasMultipleBranches = widget.userScope.isSuperAdmin &&
          widget.userScope.branchIds.length > 1;

      if (hasMultipleBranches) {
        // SuperAdmin with multiple branches - load only their assigned branches
        final branchIds = widget.userScope.branchIds.toSet().toList();
        final List<Map<String, dynamic>> loadedBranches = [];

        for (final branchId in branchIds) {
          final doc = await FirebaseFirestore.instance
              .collection('Branch')
              .doc(branchId)
              .get();
          if (doc.exists) {
            final data = doc.data()!;
            loadedBranches.add({
              'id': doc.id,
              'name': data['name'] ?? doc.id,
              'isOpen': data['isOpen'] ?? false,
            });
          }
        }

        setState(() {
          _branches = loadedBranches;
          if (_branches.isNotEmpty) {
            _selectedBranchId = _branches.first['id'];
            _isOpen = _branches.first['isOpen'] ?? false;
          }
          _isLoading = false;
        });
      } else {
        // Regular admin OR SuperAdmin with single branch - use their primary branch
        final scopedBranchIds = widget.userScope.branchIds
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .toList();
        _selectedBranchId =
            scopedBranchIds.isNotEmpty ? scopedBranchIds.first : null;
        if (_selectedBranchId == null) {
          setState(() {
            _isLoading = false;
          });
          return;
        }
        final doc = await FirebaseFirestore.instance
            .collection('Branch')
            .doc(_selectedBranchId)
            .get();
        setState(() {
          _branches = [
            {
              'id': doc.id,
              'name': doc.data()?['name'] ?? doc.id,
              'isOpen': doc.data()?['isOpen'] ?? false,
            },
          ];
          _isOpen = doc.data()?['isOpen'] ?? false;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading branches: $e');
      setState(() => _isLoading = false);
    }
  }

  Future<void> _toggleStatus(bool newStatus) async {
    if (_selectedBranchId == null) return;

    setState(() => _isToggling = true);

    try {
      // Use centralized helper for accurate timezone-aware schedule check
      final scheduleStatus =
          await RestaurantStatusService.checkBranchScheduleStatus(
        _selectedBranchId!,
      );
      final isScheduleOpen = scheduleStatus['isScheduleOpen'] as bool;

      // CHECK: If trying to OPEN but schedule says CLOSED - show dialog
      if (newStatus == true && !isScheduleOpen) {
        setState(() => _isToggling = false);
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
                child: const Text(
                  'Cancel',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const RestaurantTimingScreen(),
                    ),
                  );
                },
                icon: const Icon(Icons.edit_calendar, size: 16),
                label: const Text('Update Timings'),
              ),
              ElevatedButton.icon(
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  await _executeToggle(true, isScheduleOpen);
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

      // CHECK: If trying to CLOSE but schedule says OPEN - show confirmation
      if (newStatus == false && isScheduleOpen) {
        setState(() => _isToggling = false);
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
                child: const Text(
                  'Cancel',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              ElevatedButton(
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  await _executeToggle(false, isScheduleOpen);
                },
                style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                child: const Text('Yes, Close'),
              ),
            ],
          ),
        );
        return;
      }

      // Standard case - execute toggle directly
      await _executeToggle(newStatus, isScheduleOpen);
    } catch (e) {
      debugPrint('Error in toggle status: $e');
      if (mounted) {
        showAppErrorDialog(context, e);
      }
      setState(() => _isToggling = false);
    }
  }

  Future<void> _executeToggle(bool newStatus, bool isScheduleOpen) async {
    setState(() => _isToggling = true);

    try {
      await RestaurantStatusService.setBranchOpenStatus(
        branchId: _selectedBranchId!,
        isOpen: newStatus,
      );

      setState(() {
        _isOpen = newStatus;
        // Update local cache
        final index = _branches.indexWhere((b) => b['id'] == _selectedBranchId);
        if (index >= 0) {
          _branches[index]['isOpen'] = newStatus;
        }
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Branch ${newStatus ? "opened" : "closed"} successfully!',
            ),
            backgroundColor: newStatus ? Colors.green : Colors.orange,
          ),
        );
      }
    } catch (e) {
      debugPrint('Error toggling status: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
      }
    } finally {
      setState(() => _isToggling = false);
    }
  }

  void _onBranchChanged(String? branchId) {
    if (branchId == null) return;
    final branch = _branches.firstWhere(
      (b) => b['id'] == branchId,
      orElse: () => const <String, dynamic>{},
    );
    if (branch.isEmpty) return;
    setState(() {
      _selectedBranchId = branchId;
      _isOpen = branch['isOpen'] ?? false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Card(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: const Padding(
          padding: EdgeInsets.all(20),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _isOpen ? Icons.storefront : Icons.no_food_rounded,
                  color: _isOpen ? Colors.green : Colors.red,
                ),
                const SizedBox(width: 12),
                Text(
                  'Restaurant Status',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Branch selector for SuperAdmin
            if (widget.userScope.isSuperAdmin && _branches.length > 1) ...[
              Builder(builder: (context) {
                final uniqueBranches = {
                  for (final branch in _branches)
                    (branch['id'] ?? '').toString(): branch,
                }..remove('');
                final branchOptions = uniqueBranches.values.toList();
                final safeSelectedBranchId =
                    branchOptions.any((b) => b['id'] == _selectedBranchId)
                        ? _selectedBranchId
                        : (branchOptions.isNotEmpty
                            ? branchOptions.first['id'] as String?
                            : null);
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: Colors.grey[100],
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: safeSelectedBranchId,
                      isExpanded: true,
                      icon: const Icon(Icons.keyboard_arrow_down),
                      items: branchOptions.map((branch) {
                        final branchIsOpen = branch['isOpen'] ?? false;
                        return DropdownMenuItem<String>(
                          value: branch['id'],
                          child: Row(
                            children: [
                              Icon(
                                Icons.circle,
                                size: 10,
                                color: branchIsOpen ? Colors.green : Colors.red,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  branch['name'] ?? branch['id'] ?? '',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                      onChanged: _onBranchChanged,
                    ),
                  ),
                );
              }),
              const SizedBox(height: 16),
            ],

            // Status toggle
            Row(
              children: [
                Expanded(
                  child: Text(
                    _isOpen
                        ? 'Restaurant is OPEN and accepting orders'
                        : 'Restaurant is CLOSED',
                    style: TextStyle(fontSize: 14, color: Colors.grey[600]),
                  ),
                ),
                _isToggling
                    ? const SizedBox(
                        width: 48,
                        height: 24,
                        child: Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      )
                    : Switch(
                        value: _isOpen,
                        onChanged: _toggleStatus,
                        activeThumbColor: Colors.white,
                        activeTrackColor: Colors.green,
                        inactiveThumbColor: Colors.red,
                      ),
              ],
            ),
          ],
        ),
      ), // Close Padding
    ); // Close Card
  }
}

class TermsConditionsScreen extends StatelessWidget {
  const TermsConditionsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.pageBackground,
      appBar: AppBar(
        title: const Text('Terms & Conditions'),
        backgroundColor: colors.surface,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: colors.primary),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Container(
          padding: const EdgeInsets.all(24),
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
                  fontSize: 18,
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

// Helper class for grouped settings items
class _SettingsItem {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color iconColor;
  final VoidCallback? onTap;
  final Widget? trailing;

  const _SettingsItem({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.iconColor,
    this.onTap,
    this.trailing,
  });
}

