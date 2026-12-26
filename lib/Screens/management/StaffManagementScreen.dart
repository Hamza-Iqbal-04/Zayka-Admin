import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/Authorization.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';

// -----------------------------------------------------------------------------
// STAFF MANAGEMENT SCREEN
// Extracted from SettingsScreen.dart
// -----------------------------------------------------------------------------

import '../../utils/responsive_helper.dart';
import '../large/staff_management_screen_large.dart';

class StaffManagementScreen extends StatefulWidget {
  final bool embedded;

  const StaffManagementScreen({super.key, this.embedded = false});

  @override
  State<StaffManagementScreen> createState() => _StaffManagementScreenState();
}

class _StaffManagementScreenState extends State<StaffManagementScreen> {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // Stable stream references
  Stream<QuerySnapshot>? _staffStream;
  Stream<DocumentSnapshot>? _myProfileStream;

  List<String>? _lastFilterBranchIds;
  String? _lastSelectedBranchId;
  String? _lastMyEmail;
  String _searchQuery = '';
  bool _showInactive = false; // Component 6: active/inactive toggle

  void _updateStreams(
      UserScopeService userScope, BranchFilterService branchFilter) {
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    final bool branchIdsChanged = _lastFilterBranchIds == null ||
        _lastFilterBranchIds!.length != filterBranchIds.length ||
        !_lastFilterBranchIds!.every((id) => filterBranchIds.contains(id));

    final bool selectionChanged =
        _lastSelectedBranchId != branchFilter.selectedBranchId;
    final bool emailChanged = _lastMyEmail != userScope.userEmail;

    if (branchIdsChanged || selectionChanged) {
      _staffStream = _getStaffQuery(userScope, branchFilter);
      _lastFilterBranchIds = List.from(filterBranchIds);
      _lastSelectedBranchId = branchFilter.selectedBranchId;
    }

    if (emailChanged) {
      _myProfileStream =
          _db.collection('staff').doc(userScope.userEmail).snapshots();
      _lastMyEmail = userScope.userEmail;
    }
  }

  // Track if we had permission initially (to avoid flash during scope reload)
  bool? _hadPermissionOnInit;

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final hasValidBranchScope =
        _hasValidBranchScope(filterBranchIds, userScope.branchIds);

    // Cache the initial permission state
    if (_hadPermissionOnInit == null && userScope.isLoaded) {
      _hadPermissionOnInit =
          userScope.isSuperAdmin && userScope.can(Permissions.canManageStaff);
    }

    // Show loading indicator while scope is loading/reloading
    // This prevents flashing "Access Denied" during state transitions
    if (!userScope.isLoaded) {
      return _wrapWithScaffold(
        body: const _MobileStateBody(
          icon: Icons.groups_2_outlined,
          title: 'Loading staff workspace',
          message: 'Fetching staff permissions and branch access.',
          showLoader: true,
        ),
      );
    }

    // Only show Access Denied if we genuinely don't have permission
    // and it's not just a transitional state
    if (!userScope.isSuperAdmin || !userScope.can(Permissions.canManageStaff)) {
      // If we had permission before and now don't, it might be a reload flash
      // Give it a moment - show loading briefly
      if (_hadPermissionOnInit == true) {
        return _wrapWithScaffold(
          body: const _MobileStateBody(
            icon: Icons.sync,
            title: 'Refreshing access',
            message: 'Permissions are being refreshed.',
            showLoader: true,
          ),
        );
      }

      return _wrapWithScaffold(
        body: const _MobileStateBody(
          icon: Icons.lock_outline,
          title: 'Access denied',
          message: 'You do not have permission to manage staff.',
        ),
      );
    }

    if (!hasValidBranchScope) {
      return _wrapWithScaffold(
        body: const _MobileStateBody(
          icon: Icons.account_tree_outlined,
          title: 'No branch scope available',
          message:
              'Assign at least one branch, or reset the branch filter to continue managing staff.',
        ),
      );
    }

    // Update cached permission state
    _updateStreams(userScope, branchFilter);

    return ResponsiveLayout(
      mobile: _buildMobileLayout(context, userScope, branchFilter),
      tablet: const StaffManagementScreenLarge(),
      desktop: const StaffManagementScreenLarge(),
    );
  }

  Widget _buildMobileLayout(BuildContext context, UserScopeService userScope,
      BranchFilterService branchFilter) {
    final colors = context.appColors;
    final body = ColoredBox(
      color: colors.pageBackground,
      child: Column(
        children: [
          if (widget.embedded)
            Column(
              children: [
                QoreMobileActionBar(
                  actions: [
                    FilledButton.icon(
                      onPressed: () => _showAddStaffDialog(userScope.userEmail),
                      icon: const Icon(Icons.person_add_alt_1_rounded),
                      label: const Text('Add Staff'),
                    ),
                    const SizedBox(width: 8),
                    QoreMobileFilterChip(
                      label: 'Active',
                      selected: !_showInactive,
                      icon: Icons.check_circle_outline_rounded,
                      color: Colors.green,
                      onSelected: (_) => setState(() => _showInactive = false),
                    ),
                    const SizedBox(width: 8),
                    QoreMobileFilterChip(
                      label: 'Inactive',
                      selected: _showInactive,
                      icon: Icons.block_rounded,
                      color: Colors.orange,
                      onSelected: (_) => setState(() => _showInactive = true),
                    ),
                  ],
                ),
                QoreMobileSearchField(
                  hintText: 'Search staff by name, email or role...',
                  onChanged: (v) =>
                      setState(() => _searchQuery = v.toLowerCase()),
                ),
              ],
            ),
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: _staffStream,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const _MobileStateBody(
                    icon: Icons.groups_2_outlined,
                    title: 'Loading staff directory',
                    message:
                        'Fetching team records for the selected branch scope.',
                    showLoader: true,
                  );
                }

                if (snapshot.hasError) {
                  return const _MobileStateBody(
                    icon: Icons.error_outline,
                    title: 'Unable to load staff',
                    message:
                        'Staff data could not be refreshed right now. Please retry in a moment.',
                  );
                }

                final allStaff = snapshot.data?.docs ?? [];
                final staffMembers = allStaff.where((doc) {
                  final data = doc.data() as Map<String, dynamic>;
                  final normalizedRole = (data['role'] ?? '')
                      .toString()
                      .trim()
                      .toLowerCase()
                      .replaceAll(RegExp(r'[\s\-]+'), '_');
                  if (normalizedRole == 'dev_admin') return false;
                  final name = (data['name'] ?? '').toString().toLowerCase();
                  final email = (doc.id).toLowerCase();
                  final role = normalizedRole;
                  // Active/inactive filter
                  final isActive = data['isActive'] ?? true;
                  if (!_showInactive && !isActive) return false;
                  return name.contains(_searchQuery) ||
                      email.contains(_searchQuery) ||
                      role.contains(_searchQuery);
                }).toList();

                return CustomScrollView(
                  slivers: [
                    // 1. My Profile Section (Always Visible)
                    SliverToBoxAdapter(
                      child: StreamBuilder<DocumentSnapshot>(
                        stream: _myProfileStream,
                        builder: (context, snapshot) {
                          if (!snapshot.hasData || !snapshot.data!.exists) {
                            return const SizedBox.shrink();
                          }
                          final data =
                              snapshot.data!.data() as Map<String, dynamic>;
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 20, vertical: 8),
                            child: _StaffCard(
                              staffId: userScope.userEmail,
                              data: data,
                              isSelf: true,
                              onEdit: () => _showEditStaffDialog(
                                  userScope.userEmail, data, true),
                            ),
                          );
                        },
                      ),
                    ),

                    // 2. Staff List (Filtered)
                    if (staffMembers.isEmpty)
                      const SliverFillRemaining(
                        child: QoreMobileAsyncState(
                          title: 'No staff found',
                          message:
                              'Try a different search or branch selection.',
                          icon: Icons.group_off_outlined,
                        ),
                      )
                    else
                      SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final staff = staffMembers[index];
                            // Skip self because it's shown at top
                            if (staff.id == userScope.userEmail) {
                              return const SizedBox.shrink();
                            }

                            final data = staff.data() as Map<String, dynamic>;
                            return Center(
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 600),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 20, vertical: 8),
                                  child: _StaffCard(
                                    staffId: staff.id,
                                    data: data,
                                    isSelf: false,
                                    onEdit: () => _showEditStaffDialog(
                                        staff.id, data, false),
                                  ),
                                ),
                              ),
                            );
                          },
                          childCount: staffMembers.length,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );

    if (widget.embedded) {
      return body;
    }

    return QoreMobileScaffold(
      backgroundColor: colors.pageBackground,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        centerTitle: !(userScope.branchIds.length > 1),
        iconTheme: IconThemeData(color: colors.primary),
        title: const Text(
          'Manage Staff',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 24,
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton(
              tooltip: 'Add New Staff',
              icon: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.add, color: colors.primary),
              ),
              onPressed: () => _showAddStaffDialog(userScope.userEmail),
            ),
          ),
        ],
        // ✅ Component 6: search + filter chips in non-embedded scaffold
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(108),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              children: [
                TextField(
                  decoration: InputDecoration(
                    hintText: 'Search staff by name, email or role...',
                    prefixIcon: const Icon(Icons.search, color: Colors.grey),
                    filled: true,
                    fillColor: Colors.grey.shade50,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300)),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.grey.shade300)),
                  ),
                  onChanged: (v) =>
                      setState(() => _searchQuery = v.toLowerCase()),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8.0,
                  runSpacing: 8.0,
                  children: [
                    QoreMobileFilterChip(
                      label: 'Active',
                      selected: !_showInactive,
                      icon: Icons.check_circle_outline_rounded,
                      color: Colors.green,
                      onSelected: (_) => setState(() => _showInactive = false),
                    ),
                    QoreMobileFilterChip(
                      label: 'Inactive',
                      selected: _showInactive,
                      icon: Icons.block_rounded,
                      color: Colors.orange,
                      onSelected: (_) => setState(() => _showInactive = true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      child: body,
    );
  }

  bool _hasValidBranchScope(
      List<String> filterBranchIds, List<String> allowedBranchIds) {
    if (filterBranchIds.isEmpty) return false;
    return filterBranchIds.every(allowedBranchIds.contains);
  }

  Widget _wrapWithScaffold({required Widget body}) {
    if (widget.embedded) return body;

    final colors = context.appColors;
    return QoreMobileScaffold(
      backgroundColor: colors.pageBackground,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: colors.primary),
        title: const Text(
          'Manage Staff',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 24,
          ),
        ),
      ),
      child: body,
    );
  }

  void _showAddStaffDialog(String currentUserEmail) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => _StaffEditDialog(
        isEditing: false,
        isSelf: false,
        onSave: (staffData) => _addStaffMember(staffData),
      ),
    );
  }

  void _showEditStaffDialog(
      String staffId, Map<String, dynamic> currentData, bool isSelf) {
    final role = (currentData['role'] ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    if (role == 'dev_admin') {
      showAppErrorDialog(
        context,
        Exception('Developer administrator accounts cannot be edited here.'),
        title: 'Notice',
      );
      return;
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => _StaffEditDialog(
        isEditing: true,
        isSelf: isSelf,
        currentData: currentData,
        onSave: (staffData) => _updateStaffMember(staffId, staffData),
      ),
    );
  }

  Future<void> _addStaffMember(Map<String, dynamic> staffData) async {
    final String email = (staffData['email'] ?? '').toString().trim().toLowerCase();
    final String currentUserEmail = context.read<UserScopeService>().userEmail;
    final authService = context.read<AuthService>();
    final String posPin = (staffData['posPin'] ?? '').toString().trim();
    String password = (staffData['password'] ?? '').toString().trim();
    if (password.isEmpty && posPin.isNotEmpty) {
      const chars =
          'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#\$%';
      final rng = Random.secure();
      password = List.generate(20, (_) => chars[rng.nextInt(chars.length)]).join();
    }

    bool authCreated = false;
    try {
      final docRef = _db.collection('staff').doc(email);
      final docSnapshot = await docRef.get();

      if (docSnapshot.exists) {
        if (mounted) {
          _showSnackBar('❌ User with email $email already exists.',
              isError: true);
        }
        return;
      }

      User? createdUser;
      if (password.isNotEmpty) {
        createdUser = await authService.createStaffAuth(email, password);
        authCreated = true;
      }

      // ✅ IMPROVED: Clean staff document structure
      await docRef.set({
        if (createdUser != null && createdUser.uid.isNotEmpty)
          'uid': createdUser.uid,
        // Core user info
        'name': staffData['name'],
        'email': email,
        'phone': staffData['phone'] ?? '',
        'role': staffData['role'],
        'qid': staffData['qid'] ?? '',
        'passportNumber': staffData['passportNumber'] ?? '',
        'salary': staffData['salary'] ?? 0,
        'roleFields': staffData['roleFields'] ?? {},
        'isActive': true,

        // Branch assignments
        'branchIds': staffData['branchIds'] ?? [],

        // Permissions
        'permissions': staffData['permissions'] ?? {},

        // Metadata
        'createdAt': FieldValue.serverTimestamp(),
        'createdBy': currentUserEmail,
        'lastUpdated': FieldValue.serverTimestamp(),
      });

      if (posPin.isNotEmpty && mounted) {
        try {
          await authService.setStaffPosPin(
            staffId: email,
            pin: posPin,
          );
        } catch (pinErr) {
          if (mounted) {
            _showSnackBar('Staff added, but POS PIN failed: $pinErr',
                isError: true);
          }
          return;
        }
      }

      if (mounted) {
        _showSnackBar('✅ Staff member "$email" added successfully');
      }
    } catch (e) {
      if (authCreated && password.isNotEmpty) {
        try {
          await authService.deleteStaffAuth(email, password);
        } catch (_) {}
      }
      if (mounted) {
        String message = '$e';
        if (e is FirebaseAuthException) {
          switch (e.code) {
            case 'email-already-in-use':
              message = 'This email is already registered in Authentication.';
              break;
            case 'weak-password':
              message = 'The password is too weak.';
              break;
            case 'invalid-email':
              message = 'The email address is invalid.';
              break;
            case 'operation-not-allowed':
              message = 'Email/Password sign-in is not enabled in Firebase.';
              break;
          }
        }
        _showSnackBar('Error adding staff: $message', isError: true);
      }
    }
  }

  Future<void> _updateStaffMember(
      String staffId, Map<String, dynamic> staffData) async {
    try {
      final userScope = context.read<UserScopeService>();

      // ✅ IMPROVED: Explicitly update only allowed fields, add audit metadata
      await _db.collection('staff').doc(staffId).update({
        'name': staffData['name'],
        'phone': staffData['phone'] ?? '',
        'role': staffData['role'],
        'qid': staffData['qid'] ?? '',
        'passportNumber': staffData['passportNumber'] ?? '',
        'salary': staffData['salary'] ?? 0,
        'roleFields': staffData['roleFields'] ?? {},
        'isActive': staffData['isActive'],
        'branchIds': staffData['branchIds'] ?? [],
        'assignedBranchIds': FieldValue.delete(),
        'branchId': FieldValue.delete(),
        'permissions': staffData['permissions'] ?? {},
        'lastUpdated': FieldValue.serverTimestamp(),
        'lastUpdatedBy': userScope.userEmail,
      });

      final posPin = (staffData['posPin'] ?? '').toString().trim();
      if (posPin.isNotEmpty && mounted) {
        try {
          await context.read<AuthService>().setStaffPosPin(
                staffId: staffId,
                pin: posPin,
              );
        } catch (pinErr) {
          debugPrint('POS PIN update failed: $pinErr');
          if (mounted) {
            _showSnackBar(
                'Staff updated, but POS PIN could not be saved. Please try updating the PIN again.',
                isError: true);
          }
          return;
        }
      }

      if (mounted) {
        _showSnackBar('✅ Staff member "$staffId" updated successfully');
      }
    } catch (e) {
      debugPrint('Error updating staff: $e');
      if (mounted) {
        _showSnackBar(
            'Could not update staff member. Please check your connection and try again.',
            isError: true);
      }
    }
  }

  // ✅ Component 6: Remove all debugPrint — clean query definition
  Stream<QuerySnapshot> _getStaffQuery(
      UserScopeService userScope, BranchFilterService branchFilter) {
    final query = _db.collection('staff');
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final scopedBranchIds =
        filterBranchIds.isNotEmpty ? filterBranchIds : userScope.branchIds;

    return BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: scopedBranchIds,
      isSuperAdmin: userScope.isSuperAdmin && filterBranchIds.isEmpty,
      filter: (doc) {
        final role = (doc.data()['role'] ?? '')
            .toString()
            .trim()
            .toLowerCase()
            .replaceAll(RegExp(r'[\s\-]+'), '_');
        return role != 'dev_admin' && role != 'devadmin';
      },
      sort: (a, b) {
        final an = (a.data()['name'] ?? a.id).toString().toLowerCase();
        final bn = (b.data()['name'] ?? b.id).toString().toLowerCase();
        return an.compareTo(bn);
      },
      operation: 'Staff management staff list',
    );
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (isError) {
      showAppErrorDialog(context, Exception(message));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.green,
      ),
    );
  }
}

class _MobileStateBody extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final bool showLoader;

  const _MobileStateBody({
    required this.icon,
    required this.title,
    required this.message,
    this.showLoader = false,
  });

  @override
  Widget build(BuildContext context) {
    return QoreMobileAsyncState(
      icon: icon,
      title: title,
      message: message,
      isLoading: showLoader,
    );
  }
}

class _StaffCard extends StatefulWidget {
  final String staffId;
  final Map<String, dynamic> data;
  final VoidCallback onEdit;
  final bool isSelf;

  const _StaffCard({
    required this.staffId,
    required this.data,
    required this.onEdit,
    required this.isSelf,
  });

  @override
  State<_StaffCard> createState() => _StaffCardState();
}

class _StaffCardState extends State<_StaffCard> {
  bool _showSalary = false;

  @override
  Widget build(BuildContext context) {
    final String name = widget.data['name'] ?? 'No Name';
    final String email = widget.data['email'] ?? widget.staffId;
    final String role = widget.data['role'] ?? 'No Role';
    final bool isActive = widget.data['isActive'] ?? false;
    final num salary = widget.data['salary'] ?? 0;
    final List<dynamic> branchIds = widget.data['branchIds'] ?? [];
    final colors = context.appColors;
    final features = context.watch<AppFeatureService>();
    final salaryVisible = FeatureAccessMatrix.forTab(AppTab.payroll)
        .allows(features, isDevAdmin: false);

    return QoreMobileCard(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: widget.isSelf
                        ? colors.primary
                        : colors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Center(
                    child: Text(
                      name.isNotEmpty ? name[0].toUpperCase() : '?',
                      style: TextStyle(
                        color:
                            widget.isSelf ? colors.onPrimary : colors.primary,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                                color: colors.textPrimary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (widget.isSelf)
                            Container(
                              margin: const EdgeInsets.only(left: 8),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: colors.primary,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'YOU',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        email,
                        style: TextStyle(color: colors.textMuted, fontSize: 13),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton.filledTonal(
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: widget.onEdit,
                ),
              ],
            ),
            const SizedBox(height: 16),
            // Salary is payroll-sensitive and follows the active tier exactly.
            Builder(builder: (context) {
              final isSuperAdmin =
                  context.read<UserScopeService>().isSuperAdmin;
              if (!isSuperAdmin || !salaryVisible || salary <= 0) {
                return const SizedBox.shrink();
              }
              return Column(
                children: [
                  InkWell(
                    onTap: () => setState(() => _showSalary = !_showSalary),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          vertical: 4, horizontal: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.account_balance_wallet,
                              size: 16, color: Colors.grey),
                          const SizedBox(width: 8),
                          Text('Base Salary: ',
                              style: TextStyle(
                                  fontSize: 12, color: colors.textMuted)),
                          Text(
                            _showSalary
                                ? CurrencyFormatter.format(
                                    salary.toDouble(),
                                    null,
                                    0,
                                  )
                                : '••••',
                            style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                                color: colors.textPrimary),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                              _showSalary
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                              size: 14,
                              color: Colors.grey),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              );
            }),
            Divider(color: colors.border),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _StatusBadge(
                    label: _formatRole(role),
                    color: Colors.blue,
                    icon: Icons.security,
                  ),
                  const SizedBox(width: 8),
                  _StatusBadge(
                    label: isActive ? 'Active' : 'Inactive',
                    color: isActive ? Colors.green : Colors.red,
                    icon: isActive ? Icons.check_circle : Icons.cancel,
                  ),
                  const SizedBox(width: 8),
                  _StatusBadge(
                    label: '${branchIds.length} Branches',
                    color: Colors.orange,
                    icon: Icons.store,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatRole(String role) {
    final normalized =
        role.trim().toLowerCase().replaceAll(RegExp(r'[\s\-]+'), '_');
    switch (normalized) {
      case 'super_admin':
      case 'superadmin':
        return 'Super Admin';
      case 'branch_admin':
      case 'branchadmin':
      case 'branch_manager':
        return 'Branch Admin';
      case 'manager':
      case 'store_manager':
        return 'Manager';
      case 'supervisor':
      case 'store_supervisor':
      case 'trainee_supervisor':
        return 'Supervisor';
      case 'team_leader':
      case 'teamleader':
        return 'Team Leader';
      case 'cashier':
      case 'pos_user':
      case 'pos_operator':
      case 'pos_cashier':
        return 'Cashier';
      case 'chef':
        return 'Chef';
      case 'cook':
        return 'Cook';
      case 'kitchen_helper':
      case 'kitchenhelper':
        return 'Kitchen Helper';
      case 'kitchen_staff':
      case 'kitchenstaff':
      case 'kitchen':
        return 'Kitchen Staff';
      case 'waiter':
        return 'Waiter';
      case 'server':
        return 'Server';
      case 'driver':
        return 'Driver';
      default:
        return role.toUpperCase();
    }
  }
}

class _StatusBadge extends StatelessWidget {
  final String label;
  final Color color;
  final IconData icon;

  const _StatusBadge(
      {required this.label, required this.color, required this.icon});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _StaffEditDialog extends StatefulWidget {
  final bool isEditing;
  final bool isSelf;
  final Map<String, dynamic>? currentData;
  final Function(Map<String, dynamic>) onSave;

  const _StaffEditDialog({
    required this.isEditing,
    required this.isSelf,
    this.currentData,
    required this.onSave,
  });

  @override
  State<_StaffEditDialog> createState() => _StaffEditDialogState();
}

class _StaffEditDialogState extends State<_StaffEditDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _qidController = TextEditingController();
  final _passportController = TextEditingController();
  final _salaryController = TextEditingController();
  // Driver-specific controllers
  final _licenseController = TextEditingController();
  final _vehiclePlateController = TextEditingController();
  final _posPinController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePosPin = true;
  bool _obscurePassword = true;
  String _vehicleType = 'car';

  List<String> _branchIdsFromStaffData(Map<String, dynamic> data) {
    final values = <dynamic>[];
    for (final key in const ['branchIds', 'assignedBranchIds', 'branchId']) {
      final raw = data[key];
      if (raw is Iterable && raw is! String) {
        values.addAll(raw);
      } else if (raw != null) {
        values.add(raw);
      }
    }
    return values
        .map((value) => value.toString().trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList();
  }

  String _selectedRole = 'branch_admin';
  bool _isActive = true;
  List<String> _selectedBranches = [];
  late Stream<QuerySnapshot> _branchStream;
  DateTime _joiningDate = DateTime.now();

  // Email validation regex
  static final _emailRegex = RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$');

  final Map<String, bool> _permissions = {
    'canViewDashboard': false,
    'canManagePOS': false,
    'canViewKitchenDisplay': false,
    'canManageOrders': false,
    'canManageInventory': false,
    'canManagePurchases': false,
    'canMakePurchaseOrder': false,
    'canManageRiders': false,
    'canManageManualAssignment': false,
    'canManageSettings': false,
    'canManageStaff': false,
    'canManageAttendance': false,
    'canManagePayroll': false,
    'canManageCoupons': false,
  };

  @override
  void initState() {
    super.initState();
    _branchStream = FirebaseFirestore.instance.collection('Branch').snapshots();
    if (widget.isEditing && widget.currentData != null) {
      _nameController.text = widget.currentData!['name'] ?? '';
      _emailController.text = widget.currentData!['email'] ?? '';
      _phoneController.text = widget.currentData!['phone'] ?? '';
      _qidController.text = widget.currentData!['qid'] ?? '';
      _passportController.text = widget.currentData!['passportNumber'] ?? '';
      final sal = widget.currentData!['salary'];
      _salaryController.text = (sal != null && sal != 0) ? sal.toString() : '';

      String rawRole = (widget.currentData!['role'] ??
              widget.currentData!['roleNormalized'] ??
              widget.currentData!['staffType'] ??
              'branch_admin')
          .toString();
      rawRole =
          rawRole.trim().toLowerCase().replaceAll(RegExp(r'[\s\-/]+'), '_');
      if (rawRole == 'superadmin') rawRole = 'super_admin';
      if (rawRole == 'branchadmin' || rawRole == 'branch_manager') {
        rawRole = 'branch_admin';
      }
      if (rawRole == 'store_manager') rawRole = 'manager';
      if (rawRole == 'store_supervisor' || rawRole == 'trainee_supervisor') {
        rawRole = 'supervisor';
      }
      if (rawRole == 'teamleader') rawRole = 'team_leader';
      if (rawRole == 'pos_user' ||
          rawRole == 'pos_operator' ||
          rawRole == 'pos_cashier' ||
          rawRole == 'waiter_cashier') {
        rawRole = 'cashier';
      }
      if (rawRole == 'kitchenhelper') rawRole = 'kitchen_helper';
      if (rawRole == 'kitchen' ||
          rawRole == 'kitchen_staff' ||
          rawRole == 'kitchenstaff') {
        rawRole = 'chef';
      }
      _selectedRole = rawRole;

      _isActive = widget.currentData!['isActive'] ?? true;
      _selectedBranches = _branchIdsFromStaffData(widget.currentData!);

      // Load role-specific fields
      final rf =
          widget.currentData!['roleFields'] as Map<String, dynamic>? ?? {};
      if (_selectedRole == 'driver') {
        _licenseController.text = rf['licenseNumber'] ?? '';
        _vehicleType = rf['vehicleType'] ?? 'car';
        _vehiclePlateController.text = rf['vehiclePlateNumber'] ?? '';
      }

      final existingPerms =
          widget.currentData!['permissions'] as Map<String, dynamic>? ?? {};
      _permissions.forEach((key, _) {
        if (existingPerms.containsKey(key)) {
          _permissions[key] = existingPerms[key];
        }
      });
      _joiningDate = widget.currentData!['joiningDate'] is Timestamp
          ? (widget.currentData!['joiningDate'] as Timestamp).toDate()
          : (widget.currentData!['createdAt'] is Timestamp
              ? (widget.currentData!['createdAt'] as Timestamp).toDate()
              : DateTime.now());
    }

    // Set default permissions based on role if creating new user
    if (!widget.isEditing) {
      _joiningDate = DateTime.now();
      _updatePermissionsForRole(_selectedRole);
    }
  }

  void _updatePermissionsForRole(String role) {
    setState(() {
      _selectedRole = role;
      if (role == 'super_admin') {
        _permissions.updateAll((key, value) => true);
      } else if (role == 'branch_admin') {
        _permissions.updateAll((key, value) => true);
        _permissions['canManageSettings'] =
            false; // Branch admin can't change global settings
        _permissions['canManagePayroll'] = false;
      } else if (role == 'manager') {
        _permissions.updateAll((key, value) => false);
        _permissions['canViewDashboard'] = true;
        _permissions['canManagePOS'] = true;
        _permissions['canViewKitchenDisplay'] = true;
        _permissions['canManageOrders'] = true;
        _permissions['canManageInventory'] = true;
        _permissions['canManagePurchases'] = true;
        _permissions['canManageRiders'] = true;
        _permissions['canManageAttendance'] = true;
      } else if (role == 'supervisor' || role == 'team_leader') {
        _permissions.updateAll((key, value) => false);
        _permissions['canViewDashboard'] = true;
        _permissions['canManagePOS'] = true;
        _permissions['canViewKitchenDisplay'] = true;
        _permissions['canManageOrders'] = true;
        _permissions['canManageAttendance'] = true;
      } else if (role == 'cashier') {
        _permissions.updateAll((key, value) => false);
        _permissions['canManagePOS'] = true;
      } else if (role == 'chef' ||
          role == 'cook' ||
          role == 'kitchen_helper') {
        _permissions.updateAll((key, value) => false);
        _permissions['canViewKitchenDisplay'] = true;
      } else {
        // Driver, waiter, or server - no admin access by default
        _permissions.updateAll((key, value) => false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final features = context.watch<AppFeatureService>();
    final payrollEnabled = FeatureAccessMatrix.forTab(AppTab.payroll)
        .allows(features, isDevAdmin: false);
    final allowedPermissionKeys = _permissions.keys
        .where((key) => FeatureAccessMatrix.canAssignStaffPermission(
              features,
              key,
              isDevAdmin: false,
            ))
        .toSet();
    final dialogWidth =
        (MediaQuery.sizeOf(context).width - 32).clamp(280.0, 600.0);
    final dialogHeight =
        (MediaQuery.sizeOf(context).height * 0.78).clamp(360.0, 620.0);

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(widget.isEditing ? 'Edit Staff Member' : 'Add New Staff'),
      content: Container(
        width: dialogWidth,
        constraints: BoxConstraints(maxHeight: dialogHeight),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Info Section
                _buildSectionHeader('Basic Information', Icons.person),
                const SizedBox(height: 16),

                _responsiveFields(
                  [
                    TextFormField(
                      controller: _nameController,
                      decoration:
                          _buildInputDecoration('Full Name', Icons.badge),
                      validator: (v) => v!.isEmpty ? 'Name is required' : null,
                    ),
                    TextFormField(
                      controller: _emailController,
                      decoration:
                          _buildInputDecoration('Email Address', Icons.email),
                      enabled: !widget.isEditing, // Cannot change email
                      validator: (v) {
                        if (v == null || v.isEmpty) {
                          return 'Email is required';
                        }
                        if (!_emailRegex.hasMatch(v)) {
                          return 'Invalid email format';
                        }
                        return null;
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _phoneController,
                  decoration:
                      _buildInputDecoration('Phone Number', Icons.phone),
                  // ✅ Component 6: phone regex validator
                  validator: (v) {
                    if (v == null || v.trim().isEmpty)
                      return 'Phone number is required';
                    final phoneRegex = RegExp(r'^\+?[\d\s\-]{7,15}$');
                    if (!phoneRegex.hasMatch(v.trim()))
                      return 'Enter a valid phone number';
                    return null;
                  },
                  keyboardType: TextInputType.phone,
                ),
                const SizedBox(height: 16),
                if (!widget.isEditing) ...[
                  TextFormField(
                    controller: _passwordController,
                    obscureText: _obscurePassword,
                    decoration: _buildInputDecoration(
                      'Initial Password (optional if POS PIN set)',
                      Icons.lock_outline,
                    ).copyWith(
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        onPressed: () => setState(
                            () => _obscurePassword = !_obscurePassword),
                      ),
                    ),
                    validator: (v) {
                      final pwd = (v ?? '').trim();
                      final pin = _posPinController.text.trim();
                      if (pwd.isEmpty && pin.isEmpty) {
                        return 'Enter a password (min 6 chars) or a POS PIN';
                      }
                      if (pwd.isNotEmpty && pwd.length < 6) {
                        return 'Password must be at least 6 characters';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                ],
                TextFormField(
                  controller: _posPinController,
                  obscureText: _obscurePosPin,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  decoration: _buildInputDecoration(
                    widget.isEditing &&
                            (widget.currentData?['hasPosPin'] == true)
                        ? 'Reset POS Login PIN (optional, 4-6 digits)'
                        : 'POS Login PIN (4-6 digits, optional)',
                    Icons.pin_outlined,
                  ).copyWith(
                    helperText: widget.isEditing &&
                            (widget.currentData?['hasPosPin'] == true)
                        ? 'A POS PIN is already configured. Leave blank to keep it.'
                        : 'Used on touch POS login screen instead of email/password.',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePosPin
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                      onPressed: () =>
                          setState(() => _obscurePosPin = !_obscurePosPin),
                    ),
                  ),
                  validator: (v) {
                    final clean = (v ?? '').trim();
                    if (clean.isEmpty) return null;
                    if (!RegExp(r'^\d{4,6}$').hasMatch(clean)) {
                      return 'POS PIN must be 4 to 6 numeric digits';
                    }
                    return null;
                  },
                ),

                const SizedBox(height: 24),
                _buildSectionHeader(
                    'Identity & Compensation', Icons.credit_card),
                const SizedBox(height: 16),

                _responsiveFields(
                  [
                    TextFormField(
                      controller: _qidController,
                      decoration:
                          _buildInputDecoration('QID', Icons.credit_card),
                    ),
                    TextFormField(
                      controller: _passportController,
                      decoration:
                          _buildInputDecoration('Passport Number', Icons.book),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _responsiveFields([
                  if (payrollEnabled)
                    TextFormField(
                      controller: _salaryController,
                      decoration: _buildInputDecoration(
                        'Salary (${CurrencyFormatter.defaultSymbol.trim().isEmpty ? 'QAR' : CurrencyFormatter.defaultSymbol.trim()})',
                        Icons.payments,
                      ),
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                    ),
                  InkWell(
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _joiningDate,
                        firstDate: DateTime(2020),
                        lastDate: DateTime.now().add(const Duration(days: 365 * 10)),
                      );
                      if (picked != null) {
                        setState(() {
                          _joiningDate = picked;
                        });
                      }
                    },
                    child: InputDecorator(
                      decoration: _buildInputDecoration('Joining Date', Icons.calendar_month),
                      child: Text(
                        DateFormat('yyyy-MM-dd').format(_joiningDate),
                        style: TextStyle(
                          fontSize: 14,
                          color: Theme.of(context).brightness == Brightness.dark
                              ? Colors.white
                              : Colors.black,
                        ),
                      ),
                    ),
                  ),
                ]),

                const SizedBox(height: 24),
                _buildSectionHeader('Role & Access', Icons.security),
                const SizedBox(height: 16),

                Builder(builder: (context) {
                  final roleItems = SafeDropdown.uniqueItems(
                    const <DropdownMenuItem<String>>[
                      DropdownMenuItem(
                          value: 'super_admin', child: Text('Super Admin')),
                      DropdownMenuItem(
                          value: 'branch_admin', child: Text('Branch Admin')),
                      DropdownMenuItem(
                          value: 'manager', child: Text('Manager')),
                      DropdownMenuItem(
                          value: 'supervisor', child: Text('Supervisor')),
                      DropdownMenuItem(
                          value: 'team_leader', child: Text('Team Leader')),
                      DropdownMenuItem(
                          value: 'cashier',
                          child: Text('Cashier (POS Only)')),
                      DropdownMenuItem(
                          value: 'chef', child: Text('Chef (KDS Only)')),
                      DropdownMenuItem(
                          value: 'cook', child: Text('Cook (KDS Only)')),
                      DropdownMenuItem(
                          value: 'kitchen_helper',
                          child: Text('Kitchen Helper')),
                      DropdownMenuItem(value: 'waiter', child: Text('Waiter')),
                      DropdownMenuItem(value: 'server', child: Text('Server')),
                      DropdownMenuItem(value: 'driver', child: Text('Driver')),
                    ],
                  );
                  return DropdownButtonFormField<String>(
                    value: SafeDropdown.value(
                      _selectedRole,
                      roleItems,
                      fallback: 'server',
                    ),
                    decoration: _buildInputDecoration('Role', Icons.work),
                    items: roleItems,
                    onChanged: (widget.isSelf)
                        ? null
                        : (val) {
                            if (val != null) _updatePermissionsForRole(val);
                          },
                  );
                }),
                if (_selectedRole == 'cashier' ||
                    _selectedRole == 'chef' ||
                    _selectedRole == 'cook' ||
                    _selectedRole == 'kitchen_helper') ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: const Color(0xFF10B981).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.verified_user_outlined,
                            size: 18, color: Color(0xFF059669)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _selectedRole == 'cashier'
                                ? 'POS Ordering Only — No Admin Access. Opens directly in full-screen POS.'
                                : 'Kitchen Display (KDS) Only — No Admin Access. Opens directly in full-screen KDS.',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF065F46),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                // --- Driver-specific fields ---
                if (_selectedRole == 'driver') ...[
                  const SizedBox(height: 24),
                  _buildSectionHeader('Driver Details', Icons.directions_car),
                  const SizedBox(height: 16),
                  _responsiveFields(
                    [
                      TextFormField(
                        controller: _licenseController,
                        decoration: _buildInputDecoration(
                            'License Number', Icons.directions_car),
                        validator: (v) =>
                            v!.isEmpty ? 'Required for drivers' : null,
                      ),
                      DropdownButtonFormField<String>(
                        value: SafeDropdown.value(
                          _vehicleType,
                          SafeDropdown.uniqueItems(
                            const <DropdownMenuItem<String>>[
                              DropdownMenuItem(
                                  value: 'car', child: Text('Car')),
                              DropdownMenuItem(
                                  value: 'bike', child: Text('Bike')),
                              DropdownMenuItem(
                                  value: 'van', child: Text('Van')),
                            ],
                          ),
                          fallback: 'bike',
                        ),
                        decoration: _buildInputDecoration(
                            'Vehicle Type', Icons.local_shipping),
                        items: SafeDropdown.uniqueItems(
                          const <DropdownMenuItem<String>>[
                            DropdownMenuItem(value: 'car', child: Text('Car')),
                            DropdownMenuItem(
                                value: 'bike', child: Text('Bike')),
                            DropdownMenuItem(value: 'van', child: Text('Van')),
                          ],
                        ),
                        onChanged: (v) => setState(() => _vehicleType = v!),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _vehiclePlateController,
                    decoration: _buildInputDecoration(
                        'Vehicle Plate Number', Icons.confirmation_number),
                    validator: (v) =>
                        v!.isEmpty ? 'Required for drivers' : null,
                  ),
                ],
                if (!widget.isSelf) ...[
                  const SizedBox(height: 16),
                  SwitchListTile(
                    title: const Text('Active Account'),
                    subtitle: const Text('Allow this user to sign in'),
                    value: _isActive,
                    activeColor: Theme.of(context).colorScheme.primary,
                    contentPadding: EdgeInsets.zero,
                    onChanged: (val) => setState(() => _isActive = val),
                  ),
                ],

                const SizedBox(height: 24),
                _buildSectionHeader('Branch Assignment', Icons.store),
                const SizedBox(height: 8),
                const Text('Select branches this user can access:',
                    style: TextStyle(color: Colors.grey, fontSize: 13)),
                const SizedBox(height: 8),

                Container(
                  height: 150,
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey[300]!),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: StreamBuilder<QuerySnapshot>(
                    stream: _branchStream,
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final branches = snapshot.data!.docs;

                      return ListView(
                        shrinkWrap: true,
                        children: branches.map((doc) {
                          final name = doc['name'];
                          final id = doc.id;
                          final isSelected = _selectedBranches.contains(id);

                          return CheckboxListTile(
                            title: Text(name),
                            value: isSelected,
                            activeColor: Theme.of(context).colorScheme.primary,
                            dense: true,
                            onChanged: (val) {
                              setState(() {
                                if (val == true) {
                                  _selectedBranches.add(id);
                                } else {
                                  _selectedBranches.remove(id);
                                }
                              });
                            },
                          );
                        }).toList(),
                      );
                    },
                  ),
                ),

                // Permissions Section (Collapsible or just visible)
                const SizedBox(height: 24),
                ExpansionTile(
                  title: const Row(
                    children: [
                      Icon(Icons.lock_person,
                          color: Color(0xFF8AB4F8), size: 20),
                      SizedBox(width: 8),
                      Text('Fine-grained Permissions',
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: Color(0xFF8AB4F8))),
                    ],
                  ),
                  children: [
                    if (allowedPermissionKeys.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'No optional permissions are enabled for this tier.',
                        ),
                      )
                    else
                      ...allowedPermissionKeys.map((key) {
                        final isLockedPreset = !widget.isSelf &&
                            (_selectedRole == 'cashier' ||
                                _selectedRole == 'chef');
                        return CheckboxListTile(
                          title: Text(key
                              .replaceAll('can', '')
                              .replaceAll(RegExp(r'(?=[A-Z])'), ' ')),
                          value: _permissions[key],
                          activeColor: Theme.of(context).colorScheme.primary,
                          dense: true,
                          onChanged: (widget.isSelf || isLockedPreset)
                              ? null
                              : (val) {
                                  setState(
                                      () => _permissions[key] = val ?? false);
                                },
                        );
                      }),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
        ),
        ElevatedButton(
          onPressed: () {
            if (_formKey.currentState!.validate()) {
              if (_selectedBranches.isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Please select at least one branch')));
                return;
              }
              if (_selectedRole == 'driver' && _selectedBranches.length > 1) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Riders must be assigned to exactly one branch. To move a rider, deselect the old branch and select the new one.')));
                return;
              }

              final Map<String, dynamic> roleFields = {};
              if (_selectedRole == 'driver') {
                roleFields['licenseNumber'] = _licenseController.text.trim();
                roleFields['vehicleType'] = _vehicleType;
                roleFields['vehiclePlateNumber'] =
                    _vehiclePlateController.text.trim();
              }

              final sanitizedPermissions = <String, bool>{
                for (final key in _permissions.keys)
                  key: allowedPermissionKeys.contains(key)
                      ? (_permissions[key] ?? false)
                      : false,
              };
              final preservedSalary = widget.currentData?['salary'];

              widget.onSave({
                'name': _nameController.text.trim(),
                'email': _emailController.text.trim().toLowerCase(),
                'phone': _phoneController.text.trim(),
                'qid': _qidController.text.trim(),
                'passportNumber': _passportController.text.trim(),
                'salary': payrollEnabled
                    ? (double.tryParse(_salaryController.text.trim()) ?? 0)
                    : (widget.isEditing ? (preservedSalary ?? 0) : 0),
                'role': _selectedRole,
                'roleFields': roleFields,
                'isActive': _isActive,
                'branchIds': _selectedBranches,
                'permissions': sanitizedPermissions,
                'joiningDate': Timestamp.fromDate(_joiningDate),
                if (!widget.isEditing &&
                    _passwordController.text.trim().isNotEmpty)
                  'password': _passwordController.text.trim(),
                if (_posPinController.text.trim().isNotEmpty)
                  'posPin': _posPinController.text.trim(),
              });
              Navigator.pop(context);
            }
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF8AB4F8),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          ),
          child: const Text('Save Staff'),
        ),
      ],
    );
  }

  Widget _responsiveFields(List<Widget> fields) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final stack = constraints.maxWidth < 460;
        if (stack) {
          return Column(
            children: [
              for (var i = 0; i < fields.length; i++) ...[
                fields[i],
                if (i != fields.length - 1) const SizedBox(height: 12),
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < fields.length; i++) ...[
              Expanded(child: fields[i]),
              if (i != fields.length - 1) const SizedBox(width: 16),
            ],
          ],
        );
      },
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    final colors = context.appColors;
    return Row(
      children: [
        Icon(icon, size: 18, color: colors.primary),
        const SizedBox(width: 8),
        Text(title,
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: colors.primary)),
        Expanded(child: Divider(indent: 12, color: colors.border)),
      ],
    );
  }

  InputDecoration _buildInputDecoration(String label, IconData icon) {
    final colors = context.appColors;
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, size: 20, color: colors.textMuted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
      filled: true,
      fillColor: colors.surfaceSubtle,
      isDense: true,
    );
  }
}
