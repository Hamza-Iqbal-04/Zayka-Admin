import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/qore_shimmer.dart';
import '../../../services/staff/attendance_action_guard.dart';
import '../../../services/staff/leave_management_service.dart';
import '../helpers/attendance_helpers.dart';
import 'attendance_state_view.dart';

/// List displaying leave requests with search, type filter, status badges,
/// responsive card layout (fixing A-UI-3), and threaded padding (fixing A-UI-1).
class LeaveRequestList extends StatefulWidget {
  final Stream<List<LeaveRequest>> stream;
  final LeaveManagementService leaveService;
  final String managerEmail;
  final List<String> branchIds;
  final bool isSuperAdmin;
  final Color primaryColor;
  final bool showActions;
  final String emptyMessage;
  final double horizontalPadding;

  const LeaveRequestList({
    super.key,
    required this.stream,
    required this.leaveService,
    required this.managerEmail,
    this.branchIds = const [],
    this.isSuperAdmin = false,
    required this.primaryColor,
    required this.showActions,
    required this.emptyMessage,
    this.horizontalPadding = 32.0,
  });

  @override
  State<LeaveRequestList> createState() => _LeaveRequestListState();
}

class _LeaveRequestListState extends State<LeaveRequestList> {
  final Set<String> _busyActions = <String>{};
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  LeaveType? _filterType;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Color _statusColor(LeaveStatus s) {
    switch (s) {
      case LeaveStatus.pending:
        return const Color(0xFFF59E0B);
      case LeaveStatus.approved:
        return const Color(0xFF22C55E);
      case LeaveStatus.rejected:
        return const Color(0xFFEF4444);
      case LeaveStatus.cancelled:
        return Colors.grey;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pad = widget.horizontalPadding;

    return StreamBuilder<List<LeaveRequest>>(
      stream: widget.stream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: pad, vertical: 12),
            child: const QoreShimmer(
              child: Column(
                children: [
                  QoreSkeletonBox(height: 84, radius: 14),
                  SizedBox(height: 12),
                  QoreSkeletonBox(height: 84, radius: 14),
                  SizedBox(height: 12),
                  QoreSkeletonBox(height: 84, radius: 14),
                ],
              ),
            ),
          );
        }
        if (snapshot.hasError) {
          debugPrint('Leave request stream failed: ${snapshot.error}');
          return const AttendanceStateView(
            icon: Icons.event_busy_rounded,
            title: 'Leave requests unavailable',
            message:
                'Leave requests could not refresh safely. Please retry or change filters.',
          );
        }
        final allRequests = snapshot.data ?? [];
        if (allRequests.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.event_available,
                  size: 48,
                  color: widget.primaryColor.withValues(alpha: 0.3),
                ),
                const SizedBox(height: 12),
                Text(
                  widget.emptyMessage,
                  style: TextStyle(color: theme.hintColor),
                ),
              ],
            ),
          );
        }

        // Apply search & type filters
        final requests = allRequests.where((req) {
          if (_filterType != null && req.leaveType != _filterType) {
            return false;
          }
          if (_searchQuery.isNotEmpty) {
            final q = _searchQuery.toLowerCase();
            final matchesName = req.staffName.toLowerCase().contains(q);
            final matchesEmail = req.staffEmail.toLowerCase().contains(q);
            final matchesReason = req.reason.toLowerCase().contains(q);
            final matchesType = req.leaveType.label.toLowerCase().contains(q);
            if (!matchesName && !matchesEmail && !matchesReason && !matchesType) {
              return false;
            }
          }
          return true;
        }).toList();

        return Column(
          children: [
            // Search and Filter Bar with responsive horizontal padding (fixes A-UI-1)
            Padding(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        hintText: 'Search by staff name, reason, or leave type...',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 16),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: theme.dividerColor),
                        ),
                        isDense: true,
                      ),
                      onChanged: (val) => setState(() => _searchQuery = val.trim()),
                    ),
                  ),
                  const SizedBox(width: 10),
                  PopupMenuButton<LeaveType?>(
                    tooltip: 'Filter by Leave Type',
                    onSelected: (t) => setState(() => _filterType = t),
                    itemBuilder: (ctx) => [
                      const PopupMenuItem<LeaveType?>(
                        value: null,
                        child: Text('All Types'),
                      ),
                      ...LeaveType.values.map(
                        (t) => PopupMenuItem<LeaveType?>(
                          value: t,
                          child: Text(t.label),
                        ),
                      ),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: _filterType != null
                            ? widget.primaryColor.withValues(alpha: 0.1)
                            : theme.cardColor,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _filterType != null
                              ? widget.primaryColor
                              : theme.dividerColor,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.filter_list,
                            size: 16,
                            color: _filterType != null
                                ? widget.primaryColor
                                : theme.hintColor,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _filterType?.label ?? 'Type',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: _filterType != null
                                  ? widget.primaryColor
                                  : theme.hintColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ValueListenableBuilder<int>(
              valueListenable: widget.leaveService.malformedRowCount,
              builder: (context, malformedCount, _) {
                if (malformedCount <= 0) return const SizedBox.shrink();
                return Container(
                  margin: EdgeInsets.fromLTRB(pad, 0, pad, 12),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.amber.withValues(alpha: 0.25)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.info_outline, color: Colors.amber, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '$malformedCount leave record${malformedCount == 1 ? '' : 's'} could not be shown because the saved data is incomplete.',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            if (requests.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'No matching leave requests found for this filter.',
                  style: TextStyle(color: theme.hintColor),
                ),
              )
            else
              Expanded(
                child: ListView.builder(
                  padding: EdgeInsets.fromLTRB(pad, 0, pad, 32),
                  itemCount: requests.length,
                  itemBuilder: (_, i) {
                    final req = requests[i];
                    final sc = _statusColor(req.status);
                    final approveBusy = _busyActions.contains('${req.id}:approve');
                    final rejectBusy = _busyActions.contains('${req.id}:reject');
                    final cancelBusy = _busyActions.contains('${req.id}:cancel');
                    final busy = approveBusy || rejectBusy || cancelBusy;

                    return LayoutBuilder(
                      builder: (context, cardConstraints) {
                        final isNarrow = cardConstraints.maxWidth < 460;

                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: theme.brightness == Brightness.dark
                                ? const Color(0xFF303134)
                                : Colors.white,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: sc.withValues(alpha: 0.3)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                alignment: WrapAlignment.spaceBetween,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: sc.withValues(alpha: 0.1),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          req.status.key.toUpperCase(),
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w900,
                                            color: sc,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: widget.primaryColor.withValues(alpha: 0.08),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          req.leaveType.label,
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: widget.primaryColor,
                                          ),
                                        ),
                                      ),
                                      if (!req.isPaid)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.red.withValues(alpha: 0.1),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: const Text(
                                            'UNPAID',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w900,
                                              color: Colors.red,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  Text(
                                    '${req.totalDays} day${req.totalDays != 1 ? 's' : ''}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      color: theme.textTheme.bodyLarge?.color,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              // Responsive Name & Date Row (fixes A-UI-3)
                              if (isNarrow) ...[
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      req.staffName,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                      ),
                                    ),
                                    Text(
                                      req.staffEmail,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: theme.hintColor,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      '${fmtAttendanceDate(req.startDate)} → ${fmtAttendanceDate(req.endDate)}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12,
                                      ),
                                    ),
                                    Text(
                                      'Requested ${fmtAttendanceDate(req.requestedAt)}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: theme.hintColor,
                                      ),
                                    ),
                                  ],
                                ),
                              ] else ...[
                                Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            req.staffName,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 15,
                                            ),
                                          ),
                                          Text(
                                            req.staffEmail,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: theme.hintColor,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        Text(
                                          '${fmtAttendanceDate(req.startDate)} → ${fmtAttendanceDate(req.endDate)}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13,
                                          ),
                                        ),
                                        Text(
                                          'Requested ${fmtAttendanceDate(req.requestedAt)}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: theme.hintColor,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ],
                              if (req.reason.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  req.reason,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: theme.hintColor,
                                    height: 1.4,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                              if (widget.showActions &&
                                  req.status == LeaveStatus.pending) ...[
                                const SizedBox(height: 12),
                                const Divider(),
                                const SizedBox(height: 8),
                                Builder(builder: (context) {
                                  final reqEmail =
                                      req.staffEmail.trim().toLowerCase();
                                  final mgrEmail =
                                      widget.managerEmail.trim().toLowerCase();
                                  final isOwnRequest = reqEmail.isNotEmpty &&
                                      mgrEmail.isNotEmpty &&
                                      reqEmail == mgrEmail;
                                  final selfActionBlocked =
                                      isOwnRequest && !widget.isSuperAdmin;
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (selfActionBlocked)
                                        Container(
                                          margin:
                                              const EdgeInsets.only(bottom: 8),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.orange
                                                .withValues(alpha: 0.1),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: const Text(
                                            'Self-approval is disabled. Another manager must review your leave request.',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Colors.orange,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: OutlinedButton.icon(
                                              icon: rejectBusy
                                                  ? const SizedBox(
                                                      width: 14,
                                                      height: 14,
                                                      child:
                                                          CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                      ),
                                                    )
                                                  : const Icon(Icons.close,
                                                      size: 14),
                                              label: Text(
                                                rejectBusy
                                                    ? 'REJECTING'
                                                    : 'REJECT',
                                              ),
                                              style: OutlinedButton.styleFrom(
                                                foregroundColor: Colors.red,
                                                side: const BorderSide(
                                                    color: Colors.red),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        vertical: 10),
                                              ),
                                              onPressed:
                                                  (busy || selfActionBlocked)
                                                      ? null
                                                      : () => _showRejectDialog(
                                                          context, req),
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: ElevatedButton.icon(
                                              icon: approveBusy
                                                  ? const SizedBox(
                                                      width: 14,
                                                      height: 14,
                                                      child:
                                                          CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        color: Colors.white,
                                                      ),
                                                    )
                                                  : const Icon(Icons.check,
                                                      size: 14),
                                              label: Text(
                                                approveBusy
                                                    ? 'APPROVING'
                                                    : 'APPROVE',
                                              ),
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor:
                                                    const Color(0xFF22C55E),
                                                foregroundColor: Colors.white,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        vertical: 10),
                                              ),
                                              onPressed:
                                                  (busy || selfActionBlocked)
                                                      ? null
                                                      : () =>
                                                          _showApproveDialog(
                                                              context, req),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  );
                                }),
                              ],
                              if (!widget.showActions &&
                                  (req.status == LeaveStatus.pending ||
                                      req.status == LeaveStatus.approved)) ...[
                                const SizedBox(height: 12),
                                const Divider(),
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: OutlinedButton.icon(
                                    icon: cancelBusy
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(Icons.event_busy_rounded, size: 14),
                                    label: Text(
                                      cancelBusy ? 'CANCELLING' : 'CANCEL LEAVE',
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.orange,
                                      side: const BorderSide(color: Colors.orange),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 10,
                                      ),
                                    ),
                                    onPressed: busy
                                        ? null
                                        : () => _showCancelDialog(context, req),
                                  ),
                                ),
                              ],
                              if (req.reviewNote != null &&
                                  req.reviewNote!.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: sc.withValues(alpha: 0.06),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    'Note: ${req.reviewNote}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: sc,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  void _showApproveDialog(BuildContext context, LeaveRequest req) {
    final reqEmail = req.staffEmail.trim().toLowerCase();
    final mgrEmail = widget.managerEmail.trim().toLowerCase();
    if (!widget.isSuperAdmin &&
        reqEmail.isNotEmpty &&
        mgrEmail.isNotEmpty &&
        reqEmail == mgrEmail) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You cannot approve your own leave request.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ApproveLeaveDialog(
        req: req,
        managerEmail: widget.managerEmail,
        branchIds: widget.branchIds,
        leaveService: widget.leaveService,
        onBusyChanged: (busy) {
          final key = '${req.id}:approve';
          if (mounted) {
            setState(() {
              if (busy) {
                _busyActions.add(key);
              } else {
                _busyActions.remove(key);
              }
            });
          }
        },
      ),
    );
  }

  void _showRejectDialog(BuildContext context, LeaveRequest req) {
    final reqEmail = req.staffEmail.trim().toLowerCase();
    final mgrEmail = widget.managerEmail.trim().toLowerCase();
    if (!widget.isSuperAdmin &&
        reqEmail.isNotEmpty &&
        mgrEmail.isNotEmpty &&
        reqEmail == mgrEmail) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You cannot reject your own leave request.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => RejectLeaveDialog(
        req: req,
        managerEmail: widget.managerEmail,
        branchIds: widget.branchIds,
        leaveService: widget.leaveService,
        onBusyChanged: (busy) {
          final key = '${req.id}:reject';
          if (mounted) {
            setState(() {
              if (busy) {
                _busyActions.add(key);
              } else {
                _busyActions.remove(key);
              }
            });
          }
        },
      ),
    );
  }

  void _showCancelDialog(BuildContext context, LeaveRequest req) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => CancelLeaveDialog(
        req: req,
        managerEmail: widget.managerEmail,
        branchIds: widget.branchIds,
        leaveService: widget.leaveService,
        onBusyChanged: (busy) {
          final key = '${req.id}:cancel';
          if (mounted) {
            setState(() {
              if (busy) {
                _busyActions.add(key);
              } else {
                _busyActions.remove(key);
              }
            });
          }
        },
      ),
    );
  }
}

class ApproveLeaveDialog extends StatefulWidget {
  final LeaveRequest req;
  final String managerEmail;
  final List<String> branchIds;
  final LeaveManagementService leaveService;
  final ValueChanged<bool> onBusyChanged;

  const ApproveLeaveDialog({
    super.key,
    required this.req,
    required this.managerEmail,
    this.branchIds = const [],
    required this.leaveService,
    required this.onBusyChanged,
  });

  @override
  State<ApproveLeaveDialog> createState() => _ApproveLeaveDialogState();
}

class _ApproveLeaveDialogState extends State<ApproveLeaveDialog> {
  final TextEditingController _ctrl = TextEditingController();
  bool _saving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final reqEmail = widget.req.staffEmail.trim().toLowerCase();
    final mgrEmail = widget.managerEmail.trim().toLowerCase();
    if (reqEmail.isNotEmpty && mgrEmail.isNotEmpty && reqEmail == mgrEmail) {
      setState(() {
        _errorMessage = 'You cannot approve your own leave request.';
      });
      return;
    }
    setState(() {
      _saving = true;
      _errorMessage = null;
    });
    widget.onBusyChanged(true);
    try {
      final guard = await AttendanceActionGuard.validateLatestLeaveRequest(
        db: FirebaseFirestore.instance,
        requestId: widget.req.id,
        actionLabel: 'approve leave',
        branchIds: widget.branchIds,
        allowedStatuses: const {'pending'},
        blockIfAttendancePayrollLocked: true,
      );
      guard.throwIfBlocked();
      await widget.leaveService.approveLeave(
        requestId: widget.req.id,
        reviewedBy: widget.managerEmail,
        reviewNote: _ctrl.text.trim().isNotEmpty ? _ctrl.text.trim() : null,
        operationId: 'approve_leave_${widget.req.id}_${widget.managerEmail}',
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Leave approved and attendance records created'),
            backgroundColor: Color(0xFF22C55E),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = AttendanceActionGuard.friendlyError(e);
        });
      }
    } finally {
      widget.onBusyChanged(false);
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('Approve Leave Request'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Approve ${widget.req.totalDays} day(s) ${widget.req.leaveType.label} for ${widget.req.staffName}?',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              'Dates: ${fmtAttendanceDate(widget.req.startDate)} → ${fmtAttendanceDate(widget.req.endDate)}',
              style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _ctrl,
              decoration: const InputDecoration(
                labelText: 'Approval note (optional)',
                border: OutlineInputBorder(),
                hintText: 'e.g. Covered by John / Handover completed',
              ),
              maxLines: 2,
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline, size: 16, color: Colors.red),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.red,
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
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF22C55E),
          ),
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  'APPROVE',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                ),
        ),
      ],
      ),
    );
  }
}

class RejectLeaveDialog extends StatefulWidget {
  final LeaveRequest req;
  final String managerEmail;
  final List<String> branchIds;
  final LeaveManagementService leaveService;
  final ValueChanged<bool> onBusyChanged;

  const RejectLeaveDialog({
    super.key,
    required this.req,
    required this.managerEmail,
    this.branchIds = const [],
    required this.leaveService,
    required this.onBusyChanged,
  });

  @override
  State<RejectLeaveDialog> createState() => _RejectLeaveDialogState();
}

class _RejectLeaveDialogState extends State<RejectLeaveDialog> {
  final TextEditingController _ctrl = TextEditingController();
  bool _saving = false;
  String? _errorMessage;
  bool _validationFailed = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _ctrl.text.trim();
    if (reason.isEmpty) {
      setState(() => _validationFailed = true);
      return;
    }
    if (_saving) return;
    setState(() {
      _saving = true;
      _errorMessage = null;
      _validationFailed = false;
    });
    widget.onBusyChanged(true);
    try {
      final guard = await AttendanceActionGuard.validateLatestLeaveRequest(
        db: FirebaseFirestore.instance,
        requestId: widget.req.id,
        actionLabel: 'reject leave',
        branchIds: widget.branchIds,
        allowedStatuses: const {'pending'},
      );
      guard.throwIfBlocked();
      await widget.leaveService.rejectLeave(
        requestId: widget.req.id,
        reviewedBy: widget.managerEmail,
        reviewNote: reason,
        operationId: 'reject_leave_${widget.req.id}_${widget.managerEmail}',
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Leave rejected'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = AttendanceActionGuard.friendlyError(e);
        });
      }
    } finally {
      widget.onBusyChanged(false);
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('Reject Leave Request'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Reject leave request for ${widget.req.staffName} (${fmtAttendanceDate(widget.req.startDate)} → ${fmtAttendanceDate(widget.req.endDate)})?',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _ctrl,
              decoration: InputDecoration(
                labelText: 'Reason for rejection (required)',
                border: const OutlineInputBorder(),
                errorText: _validationFailed ? 'Please provide a rejection reason' : null,
              ),
              maxLines: 3,
              onChanged: (_) {
                if (_validationFailed) {
                  setState(() => _validationFailed = false);
                }
              },
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline, size: 16, color: Colors.red),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.red,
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
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  'REJECT',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                ),
        ),
      ],
      ),
    );
  }
}

class CancelLeaveDialog extends StatefulWidget {
  final LeaveRequest req;
  final String managerEmail;
  final List<String> branchIds;
  final LeaveManagementService leaveService;
  final ValueChanged<bool> onBusyChanged;

  const CancelLeaveDialog({
    super.key,
    required this.req,
    required this.managerEmail,
    this.branchIds = const [],
    required this.leaveService,
    required this.onBusyChanged,
  });

  @override
  State<CancelLeaveDialog> createState() => _CancelLeaveDialogState();
}

class _CancelLeaveDialogState extends State<CancelLeaveDialog> {
  final TextEditingController _ctrl = TextEditingController();
  bool _saving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _errorMessage = null;
    });
    widget.onBusyChanged(true);
    try {
      final guard = await AttendanceActionGuard.validateLatestLeaveRequest(
        db: FirebaseFirestore.instance,
        requestId: widget.req.id,
        actionLabel: 'cancel leave',
        branchIds: widget.branchIds,
        allowedStatuses: const {'pending', 'approved'},
        blockIfAttendancePayrollLocked: true,
      );
      guard.throwIfBlocked();
      await widget.leaveService.cancelLeave(
        requestId: widget.req.id,
        cancelledBy: widget.managerEmail,
        reason: _ctrl.text.trim(),
        operationId: 'cancel_leave_${widget.req.id}_${widget.managerEmail}',
      );
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Leave cancelled safely'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = AttendanceActionGuard.friendlyError(e);
        });
      }
    } finally {
      widget.onBusyChanged(false);
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: const Text('Cancel Leave Request'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Cancel leave for ${widget.req.staffName} (${fmtAttendanceDate(widget.req.startDate)} → ${fmtAttendanceDate(widget.req.endDate)})?',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              'Any generated attendance records for these dates will be automatically cleaned.',
              style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _ctrl,
              decoration: const InputDecoration(
                labelText: 'Reason for cancellation (optional)',
                border: OutlineInputBorder(),
              ),
              maxLines: 3,
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline, size: 16, color: Colors.red),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.red,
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
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Keep Leave'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  'CANCEL LEAVE',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                ),
        ),
      ],
      ),
    );
  }
}
