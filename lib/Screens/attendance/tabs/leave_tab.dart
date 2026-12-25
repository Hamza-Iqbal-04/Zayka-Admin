import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

import '../../../services/staff/leave_management_service.dart';
import '../components/leave_request_list.dart';
import '../components/submit_leave_form.dart';
import '../helpers/attendance_helpers.dart';

/// Leave tab managing sub-tabs (Pending, All Requests, Submit Request),
/// with lazy stream loading (fixing A-FQ-3) and adaptive horizontal padding (fixing A-UI-1).
class LeaveTab extends StatefulWidget {
  final Color primaryColor;
  final List<String> branchIds;
  final String managerEmail;
  final bool isSuperAdmin;
  final double horizontalPadding;

  const LeaveTab({
    super.key,
    required this.primaryColor,
    required this.branchIds,
    required this.managerEmail,
    required this.isSuperAdmin,
    this.horizontalPadding = 32.0,
  });

  @override
  State<LeaveTab> createState() => _LeaveTabState();
}

class _LeaveTabState extends State<LeaveTab>
    with AutomaticKeepAliveClientMixin {
  late final LeaveManagementService _leaveService;
  // 0=Pending, 1=All Requests, 2=Submit
  int _subTab = 0;

  @override
  bool get wantKeepAlive => true;

  final _pendingLeavesCtrl = BehaviorSubject<List<LeaveRequest>>();
  final _allLeavesCtrl = BehaviorSubject<List<LeaveRequest>>();

  StreamSubscription<List<LeaveRequest>>? _pendingLeavesSub;
  StreamSubscription<List<LeaveRequest>>? _allLeavesSub;
  Timer? _preloadTimer;
  List<String>? _lastLeaveBranchIds;

  @override
  void initState() {
    super.initState();
    _leaveService = context.read<LeaveManagementService>();
    // Preload "All Requests" stream in background after 2 seconds to warm up cache (resolves UI-06)
    _preloadTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      final branchIds = normalizeBranchIds(widget.branchIds);
      if (_allLeavesSub == null) {
        _allLeavesSub = _leaveService
            .getLeaveRequestsStream(
              branchIds: branchIds,
              isSuperAdmin: widget.isSuperAdmin,
            )
            .listen(
              (data) {
                if (!_allLeavesCtrl.isClosed) _allLeavesCtrl.add(data);
              },
              onError: (Object err, StackTrace st) {
                if (!_allLeavesCtrl.isClosed) _allLeavesCtrl.addError(err, st);
              },
              cancelOnError: false,
            );
      }
    });
  }

  @override
  void didUpdateWidget(covariant LeaveTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!sameBranchScope(oldWidget.branchIds, widget.branchIds) ||
        oldWidget.isSuperAdmin != widget.isSuperAdmin) {
      _lastLeaveBranchIds = null;
    }
  }

  @override
  void dispose() {
    _preloadTimer?.cancel();
    _pendingLeavesSub?.cancel();
    _allLeavesSub?.cancel();
    _pendingLeavesCtrl.close();
    _allLeavesCtrl.close();
    super.dispose();
  }

  void _ensureLeaveStreams() {
    final branchIds = normalizeBranchIds(widget.branchIds);
    final scopeMatches = sameBranchScope(_lastLeaveBranchIds, branchIds);

    // Pending stream: needed on tab 0 (and keeps badge accurate)
    if (_pendingLeavesSub == null || !scopeMatches) {
      _pendingLeavesSub?.cancel();
      _pendingLeavesSub = _leaveService
          .getPendingLeavesStream(
            branchIds: branchIds,
            isSuperAdmin: widget.isSuperAdmin,
          )
          .listen(
            (data) {
              if (!_pendingLeavesCtrl.isClosed) _pendingLeavesCtrl.add(data);
            },
            onError: (Object err, StackTrace st) {
              if (!_pendingLeavesCtrl.isClosed) {
                _pendingLeavesCtrl.addError(err, st);
              }
            },
            cancelOnError: false,
          );
    }

    // "All Requests" stream: maintain if active or preloaded (resolves UI-06)
    if ((_subTab == 1 || _allLeavesSub != null) && !scopeMatches) {
      _allLeavesSub?.cancel();
      _allLeavesSub = _leaveService
          .getLeaveRequestsStream(
            branchIds: branchIds,
            isSuperAdmin: widget.isSuperAdmin,
          )
          .listen(
            (data) {
              if (!_allLeavesCtrl.isClosed) _allLeavesCtrl.add(data);
            },
            onError: (Object err, StackTrace st) {
              if (!_allLeavesCtrl.isClosed) _allLeavesCtrl.addError(err, st);
            },
            cancelOnError: false,
          );
    } else if (_subTab == 1 && _allLeavesSub == null) {
      _allLeavesSub = _leaveService
          .getLeaveRequestsStream(
            branchIds: branchIds,
            isSuperAdmin: widget.isSuperAdmin,
          )
          .listen(
            (data) {
              if (!_allLeavesCtrl.isClosed) _allLeavesCtrl.add(data);
            },
            onError: (Object err, StackTrace st) {
              if (!_allLeavesCtrl.isClosed) _allLeavesCtrl.addError(err, st);
            },
            cancelOnError: false,
          );
    }

    _lastLeaveBranchIds = List<String>.from(branchIds);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final primary = widget.primaryColor;
    final pad = widget.horizontalPadding;
    _ensureLeaveStreams();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Sub-tab bar with responsive padding (fixes A-UI-1)
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 0, pad, 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SubTabChip(
                label: 'Pending',
                icon: Icons.pending_actions,
                selected: _subTab == 0,
                color: primary,
                onTap: () => setState(() => _subTab = 0),
              ),
              SubTabChip(
                label: 'All Requests',
                icon: Icons.list_alt,
                selected: _subTab == 1,
                color: primary,
                onTap: () {
                  setState(() => _subTab = 1);
                  _ensureLeaveStreams();
                },
              ),
              SubTabChip(
                label: 'Submit Request',
                icon: Icons.add_circle_outline,
                selected: _subTab == 2,
                color: primary,
                onTap: () => setState(() => _subTab = 2),
              ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _subTab,
            children: [
              // Pending Requests
              LeaveRequestList(
                stream: _pendingLeavesCtrl.stream,
                leaveService: _leaveService,
                managerEmail: widget.managerEmail,
                branchIds: widget.branchIds,
                isSuperAdmin: widget.isSuperAdmin,
                primaryColor: primary,
                showActions: true,
                emptyMessage: 'No pending leave requests.',
                horizontalPadding: pad,
              ),
              // All Requests
              LeaveRequestList(
                stream: _allLeavesCtrl.stream,
                leaveService: _leaveService,
                managerEmail: widget.managerEmail,
                branchIds: widget.branchIds,
                isSuperAdmin: widget.isSuperAdmin,
                primaryColor: primary,
                showActions: false,
                emptyMessage: 'No leave requests found.',
                horizontalPadding: pad,
              ),
              // Submit Request
              SubmitLeaveForm(
                branchIds: widget.branchIds,
                submitterEmail: widget.managerEmail,
                leaveService: _leaveService,
                primaryColor: primary,
                onSubmitted: () => setState(() => _subTab = 0),
                horizontalPadding: pad,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class SubTabChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final Color color;
  final VoidCallback onTap;

  const SubTabChip({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: 'Leave tab: $label',
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? color : color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? color : color.withValues(alpha: 0.2),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: selected ? Colors.white : color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
