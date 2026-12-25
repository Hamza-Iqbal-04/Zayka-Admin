import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import '../Widgets/AttendanceErrorDialog.dart';
import '../Widgets/Authorization.dart';
import '../Widgets/BranchFilterService.dart';
import '../Widgets/TimeUtils.dart';
import '../services/firestore_index_logger.dart';
import '../services/core/app_feature_service.dart';
import '../services/pos/pos_register_service.dart';
import '../services/staff/hr_safety.dart';
import '../services/staff/staff_service.dart';
import '../theme/app_theme_tokens.dart';
import '../main.dart'; // For UserScopeService

class MyTimeClockWidget extends StatefulWidget {
  final bool? compact;
  final Future<PosRegisterSession?> Function(String branchId)? openRegisterLookup;
  final Future<void> Function()? onSignedOut;

  const MyTimeClockWidget({
    super.key,
    this.compact,
    this.openRegisterLookup,
    this.onSignedOut,
  });

  @override
  State<MyTimeClockWidget> createState() => _MyTimeClockWidgetState();
}

class _MyTimeClockWidgetState extends State<MyTimeClockWidget> {
  Stream<QuerySnapshot>? _attendanceStream;
  StaffService? _streamService;
  String? _streamStaffId;
  String? _streamDateKey;
  bool _isSubmitting = false;
  bool _checkingRegister = false;

  Stream<QuerySnapshot> _ensureAttendanceStream(
    StaffService staffService,
    String staffId,
  ) {
    final nowQatar = TimeUtils.nowQatar();
    final dateKey =
        '${nowQatar.year}-${nowQatar.month.toString().padLeft(2, '0')}-${nowQatar.day.toString().padLeft(2, '0')}';
    if (_attendanceStream == null ||
        !identical(_streamService, staffService) ||
        _streamStaffId != staffId ||
        _streamDateKey != dateKey) {
      _streamService = staffService;
      _streamStaffId = staffId;
      _streamDateKey = dateKey;
      _attendanceStream = staffService.getTodayAttendanceStream(
        staffId: staffId,
      );
    }
    return _attendanceStream!;
  }

  List<String> _resolveClockInBranchIds(
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) {
    final selectedBranchId = branchFilter.selectedBranchId;
    if (selectedBranchId != null &&
        (userScope.isSuperAdmin || userScope.branchIds.contains(selectedBranchId))) {
      return [selectedBranchId];
    }
    // If staff has exactly one assigned branch, use it unambiguously
    if (userScope.branchIds.length == 1 &&
        userScope.branchIds.first != 'all' &&
        userScope.branchIds.first != '*') {
      return [userScope.branchIds.first];
    }
    // Multi-branch staff must explicitly select their branch
    return const [];
  }

  Future<void> _handleClockIn(
    BuildContext context,
    StaffService staffService,
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) async {
    if (_isSubmitting) return;

    final clockInBranchIds = _resolveClockInBranchIds(userScope, branchFilter);
    if (clockInBranchIds.isEmpty) {
      final msg = userScope.branchIds.length > 1
          ? 'You are assigned to multiple branches. Please select your branch filter before clocking in.'
          : 'No branch is assigned or selected for this attendance action.';
      await showAttendanceErrorDialog(
        context,
        Exception(msg),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      double? lat;
      double? lng;
      double? acc;
      try {
        final pos = await Geolocator.getCurrentPosition(
          timeLimit: const Duration(seconds: 4),
        );
        lat = pos.latitude;
        lng = pos.longitude;
        acc = pos.accuracy;
      } catch (_) {}

      await staffService.clockIn(
        staffId: userScope.userIdentifier,
        staffEmail: userScope.userEmail,
        staffName: userScope.isSuperAdmin
            ? 'Super Admin'
            : userScope.userEmail.isNotEmpty
                ? userScope.userEmail.split('@').first
                : userScope.userIdentifier,
        branchIds: clockInBranchIds,
        latitude: lat,
        longitude: lng,
        accuracy: acc,
      );
    } catch (e, stackTrace) {
      FirestoreIndexLogger.logIfMissingIndex(
        e,
        operation: 'MyTimeClockWidget.clockIn',
        stackTrace: stackTrace,
      );
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _handleStartBreak(
    BuildContext context,
    StaffService staffService,
    String docId, {
    String breakType = 'meal',
  }) async {
    if (_isSubmitting) return;

    setState(() => _isSubmitting = true);
    try {
      await staffService.startBreak(docId, breakType: breakType);
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _handleEndBreak(
    BuildContext context,
    StaffService staffService,
    String docId,
  ) async {
    if (_isSubmitting) return;

    setState(() => _isSubmitting = true);
    try {
      await staffService.endBreak(docId);
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Future<void> _handleClockOut(
    BuildContext context,
    StaffService staffService,
    String docId, {
    AuthService? authService,
  }) async {
    if (_isSubmitting) return;

    setState(() => _isSubmitting = true);
    try {
      await staffService.clockOut(docId);
      if (widget.onSignedOut != null) {
        await widget.onSignedOut!();
      } else {
        final effectiveAuth =
            authService ?? (context.mounted ? context.read<AuthService>() : null);
        if (context.mounted) {
          final colors = context.appColors;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Clocked out — signing out of terminal...'),
              backgroundColor: colors.info,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
            ),
          );
        }
        await effectiveAuth?.signOut();
      }
    } catch (e) {
      if (context.mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  Widget _buildLoadingIndicator() {
    return const Padding(
      key: ValueKey('time-clock-loading'),
      padding: EdgeInsets.symmetric(horizontal: 16),
      child: SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    );
  }

  Widget _buildClockOutChip(
    BuildContext context,
    StaffService staffService,
    String docId,
    DateTime clockIn, {
    bool isCompact = false,
  }) {
    final colors = context.appColors;
    final errorColor = colors.danger;
    final warningColor = colors.warning;
    final busy = _isSubmitting || _checkingRegister;

    if (isCompact) {
      return Container(
        key: const ValueKey('time-clock-active-compact'),
        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: errorColor.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: errorColor.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.timer, color: errorColor, size: 14),
            const SizedBox(width: 4),
            _ElapsedClockText(
              clockIn: clockIn,
              style: TextStyle(
                color: errorColor,
                fontWeight: FontWeight.bold,
                fontSize: 11,
              ),
            ),
            const SizedBox(width: 5),
            // Break button (compact)
            InkWell(
              onTap: busy
                  ? null
                  : () => _handleStartBreak(context, staffService, docId),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                decoration: BoxDecoration(
                  color: warningColor.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: warningColor.withValues(alpha: 0.4)),
                ),
                child: Icon(Icons.coffee, color: warningColor, size: 11),
              ),
            ),
            const SizedBox(width: 5),
            InkWell(
              onTap: busy
                  ? null
                  : () => _confirmClockOut(context, staffService, docId),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: errorColor,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: busy
                    ? const SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.logout, color: Colors.white, size: 11),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: const ValueKey('time-clock-active'),
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: errorColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: errorColor.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer, color: errorColor, size: 16),
          const SizedBox(width: 6),
          _ElapsedClockText(
            clockIn: clockIn,
            style: TextStyle(
              color: errorColor,
              fontWeight: FontWeight.bold,
              fontSize: 13,
            ),
          ),
          const SizedBox(width: 6),
          // Take break button
          InkWell(
            onTap: busy
                ? null
                : () => _handleStartBreak(context, staffService, docId),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              decoration: BoxDecoration(
                color: warningColor.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: warningColor.withValues(alpha: 0.45)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.coffee, size: 12, color: warningColor),
                  const SizedBox(width: 3),
                  Text(
                    'BREAK',
                    style: TextStyle(
                      color: warningColor,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: busy
                ? null
                : () => _confirmClockOut(context, staffService, docId),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: errorColor,
                borderRadius: BorderRadius.circular(12),
              ),
              child: busy
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      'CLOCK OUT',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOnBreakChip(
    BuildContext context,
    StaffService staffService,
    String docId,
    Map<String, dynamic> data, {
    bool isCompact = false,
  }) {
    final colors = context.appColors;
    final warningColor = colors.warning;
    final breakType =
        (data['currentBreakType'] as String? ?? 'meal').toUpperCase();

    if (isCompact) {
      return Container(
        key: const ValueKey('time-clock-break-compact'),
        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: warningColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: warningColor.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.coffee, color: warningColor, size: 14),
            const SizedBox(width: 4),
            Text(
              'BREAK',
              style: TextStyle(
                color: warningColor,
                fontWeight: FontWeight.bold,
                fontSize: 10,
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: _isSubmitting
                  ? null
                  : () => _handleEndBreak(context, staffService, docId),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: warningColor,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'RESUME',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: const ValueKey('time-clock-break'),
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: warningColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: warningColor.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.coffee, color: warningColor, size: 16),
          const SizedBox(width: 6),
          Text(
            'ON $breakType',
            style: TextStyle(
              color: warningColor,
              fontWeight: FontWeight.bold,
              fontSize: 12,
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            onTap: _isSubmitting
                ? null
                : () => _handleEndBreak(context, staffService, docId),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: warningColor,
                borderRadius: BorderRadius.circular(12),
              ),
              child: _isSubmitting
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      'RESUME',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildClockInButton(
    BuildContext context,
    StaffService staffService,
    UserScopeService userScope,
    BranchFilterService branchFilter, {
    bool isCompact = false,
  }) {
    final colors = context.appColors;
    final successColor = colors.success;

    if (isCompact) {
      return Tooltip(
        message: 'Clock In for Today',
        child: Container(
          key: const ValueKey('time-clock-idle-compact'),
          margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: ElevatedButton(
            onPressed: _isSubmitting
                ? null
                : () => _handleClockIn(
                      context,
                      staffService,
                      userScope,
                      branchFilter,
                    ),
            style: ElevatedButton.styleFrom(
              backgroundColor: successColor,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
              minimumSize: const Size(36, 32),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              textStyle: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
            child: _isSubmitting
                ? const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: Colors.white,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: const [
                      Icon(Icons.login, size: 14),
                      SizedBox(width: 4),
                      Text('IN'),
                    ],
                  ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('time-clock-idle'),
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: ElevatedButton.icon(
        onPressed: _isSubmitting
            ? null
            : () => _handleClockIn(
                  context,
                  staffService,
                  userScope,
                  branchFilter,
                ),
        icon: _isSubmitting
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.login, size: 16),
        label: Text(_isSubmitting ? 'CLOCKING IN...' : 'CLOCK IN'),
        style: ElevatedButton.styleFrom(
          backgroundColor: successColor,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          textStyle: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _buildCompletedTodayChip(
    BuildContext context,
    Map<String, dynamic> data,
    StaffService staffService,
    UserScopeService userScope,
    BranchFilterService branchFilter, {
    bool isCompact = false,
  }) {
    final clockOut = HrSafety.date(data['clockOut']);
    final formattedTime = clockOut != null ? _formatClockTime(clockOut) : '';
    final label = isCompact
        ? 'DONE'
        : clockOut == null
            ? 'CLOCKED OUT TODAY'
            : 'CLOCKED OUT $formattedTime';
    final colors = context.appColors;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: Colors.transparent,
          child: Tooltip(
            message: clockOut == null
                ? 'Attendance completed for today.'
                : 'Attendance completed at $formattedTime.',
            child: Container(
              key: ValueKey(isCompact
                  ? 'time-clock-completed-compact'
                  : 'time-clock-completed'),
              margin: EdgeInsets.symmetric(
                horizontal: isCompact ? 2 : 4,
                vertical: 8,
              ),
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 8 : 10,
                vertical: isCompact ? 5 : 6,
              ),
              decoration: BoxDecoration(
                color: colors.textMuted.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
                border:
                    Border.all(color: colors.textMuted.withValues(alpha: 0.28)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    color: colors.textMuted,
                    size: isCompact ? 13 : 15,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: TextStyle(
                      color: colors.textMuted,
                      fontWeight: FontWeight.bold,
                      fontSize: isCompact ? 10 : 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // Split-shift clock in button
        Tooltip(
          message: 'Clock in for your next shift session today',
          child: InkWell(
            onTap: _isSubmitting
                ? null
                : () => _handleClockIn(
                      context,
                      staffService,
                      userScope,
                      branchFilter,
                    ),
            borderRadius: BorderRadius.circular(16),
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 7 : 9,
                vertical: isCompact ? 5 : 6,
              ),
              decoration: BoxDecoration(
                color: colors.success.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(16),
                border:
                    Border.all(color: colors.success.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.login,
                      size: isCompact ? 11 : 13, color: colors.success),
                  const SizedBox(width: 3),
                  Text(
                    isCompact ? 'NEXT' : 'NEXT SHIFT',
                    style: TextStyle(
                      fontSize: isCompact ? 9 : 10,
                      fontWeight: FontWeight.w800,
                      color: colors.success,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  String _formatClockTime(DateTime value) {
    final qatarTime = TimeUtils.getRestaurantTime(value);
    final hour = qatarTime.hour % 12 == 0 ? 12 : qatarTime.hour % 12;
    final minute = qatarTime.minute.toString().padLeft(2, '0');
    final suffix = qatarTime.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $suffix';
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final staffService = context.watch<StaffService>();
    final branchFilter = context.watch<BranchFilterService>();

    if (!userScope.isLoaded) return const SizedBox.shrink();
    if (!HrSafety.attendanceOperational(features)) return const SizedBox.shrink();

    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompact = widget.compact ?? (screenWidth < 520);

    final attendanceStream = _ensureAttendanceStream(
      staffService,
      userScope.userIdentifier,
    );

    return StreamBuilder<QuerySnapshot>(
      stream: attendanceStream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          FirestoreIndexLogger.logIfMissingIndex(
            snapshot.error,
            operation: 'MyTimeClockWidget.todayAttendanceStream',
            stackTrace: snapshot.stackTrace,
          );
          return Tooltip(
            message: 'Attendance could not refresh. Tap to view details or retry.',
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => _showStreamErrorDialog(context, snapshot.error),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Icon(
                  Icons.warning_amber_rounded,
                  color: Theme.of(context).colorScheme.error,
                  size: 20,
                ),
              ),
            ),
          );
        }

        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return _buildLoadingIndicator();
        }

        final docs = snapshot.data?.docs ?? const [];
        DocumentSnapshot? activeRecord;
        DocumentSnapshot? completedTodayRecord;
        for (final doc in docs) {
          final data = doc.data() as Map<String, dynamic>;
          if (data['clockIn'] != null && data['clockOut'] == null) {
            activeRecord = doc;
            break;
          }
          if (data['clockIn'] != null &&
              data['clockOut'] != null &&
              data['status'] != 'rejected') {
            completedTodayRecord ??= doc;
          }
        }

        if (activeRecord != null) {
          final data = activeRecord.data() as Map<String, dynamic>;
          final clockIn = HrSafety.date(data['clockIn']);
          if (clockIn != null) {
            if (data['isOnBreak'] == true) {
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: _buildOnBreakChip(
                  context,
                  staffService,
                  activeRecord.id,
                  data,
                  isCompact: isCompact,
                ),
              );
            }

            return AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: _buildClockOutChip(
                context,
                staffService,
                activeRecord.id,
                clockIn,
                isCompact: isCompact,
              ),
            );
          }
        }

        if (completedTodayRecord != null) {
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: _buildCompletedTodayChip(
              context,
              completedTodayRecord.data() as Map<String, dynamic>,
              staffService,
              userScope,
              branchFilter,
              isCompact: isCompact,
            ),
          );
        }

        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          child: _buildClockInButton(
            context,
            staffService,
            userScope,
            branchFilter,
            isCompact: isCompact,
          ),
        );
      },
    );
  }

  Future<void> _showStreamErrorDialog(BuildContext context, Object? error) async {
    final colors = context.appColors;
    final message = StaffService.displayError(error);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: colors.danger),
            const SizedBox(width: 10),
            const Expanded(child: Text('Time Clock Unavailable')),
          ],
        ),
        content: Text(
          message.isNotEmpty
              ? message
              : 'Attendance could not refresh. Please check your connection and retry.',
          style: TextStyle(color: colors.textSecondary, height: 1.35),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Close', style: TextStyle(color: colors.textMuted)),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              if (mounted) {
                setState(() {
                  _attendanceStream = null;
                  _streamDateKey = null;
                });
              }
            },
            icon: const Icon(Icons.refresh, size: 16),
            label: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmClockOut(
      BuildContext context, StaffService staffService, String docId) async {
    if (_checkingRegister || _isSubmitting) return;
    setState(() => _checkingRegister = true);
    try {
      final colors = context.appColors;
      final authService = context.read<AuthService>();
      final branchFilter = context.read<BranchFilterService>();
      final userScope = context.read<UserScopeService>();

      final String? activeBranchId = branchFilter.selectedBranchId ??
          (userScope.branchIds.length == 1 &&
                  userScope.branchIds.first != 'all' &&
                  userScope.branchIds.first != '*'
              ? userScope.branchIds.first
              : null);

      PosRegisterSession? openSession;
      if (activeBranchId != null && activeBranchId.isNotEmpty) {
        try {
          final lookup =
              widget.openRegisterLookup ?? PosRegisterService().getOpenSession;
          openSession =
              await lookup(activeBranchId).timeout(const Duration(seconds: 2));
        } catch (_) {}
      }

      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: colors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Row(
            children: [
              Icon(Icons.logout_rounded, color: colors.danger),
              const SizedBox(width: 10),
              const Text('Clock Out & Sign Out?'),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Clocking out will end your shift and automatically sign you out of this POS terminal.',
                  style: TextStyle(color: colors.textSecondary, height: 1.35),
                ),
                if (openSession != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: colors.warning.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: colors.warning.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: colors.warning,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'POS cash register is still open (${openSession.openedBy}). Consider closing the register before clocking out if your cash shift is ending.',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancel', style: TextStyle(color: colors.textMuted)),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await _handleClockOut(
                  context,
                  staffService,
                  docId,
                  authService: authService,
                );
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.danger,
                foregroundColor: Colors.white,
              ),
              child: const Text('Clock Out & Logout'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _checkingRegister = false);
    }
  }
}

class _ElapsedClockText extends StatefulWidget {
  final DateTime clockIn;
  final TextStyle style;

  const _ElapsedClockText({
    required this.clockIn,
    required this.style,
  });

  @override
  State<_ElapsedClockText> createState() => _ElapsedClockTextState();
}

class _ElapsedClockTextState extends State<_ElapsedClockText> {
  Timer? _timer;
  late Duration _elapsed;

  @override
  void initState() {
    super.initState();
    _elapsed = _computeElapsed();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _elapsed = _computeElapsed();
      });
    });
  }

  @override
  void didUpdateWidget(covariant _ElapsedClockText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clockIn != widget.clockIn) {
      _elapsed = _computeElapsed();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Duration _computeElapsed() {
    final diff = TimeUtils.nowQatar().difference(widget.clockIn);
    return diff.isNegative ? Duration.zero : diff;
  }

  String _formatDuration(Duration d) {
    final safe = d.isNegative ? Duration.zero : d;
    final hours = safe.inHours;
    final minutes = safe.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = safe.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) return '$hours:$minutes:$seconds';
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    return Text(_formatDuration(_elapsed), style: widget.style);
  }
}
