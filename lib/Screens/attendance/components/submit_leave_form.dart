import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../Widgets/AttendanceErrorDialog.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../services/core/branch_query_snapshot_helper.dart';
import '../../../services/staff/leave_management_service.dart';
import '../helpers/attendance_helpers.dart';

/// Form enabling managers to submit a leave request on behalf of a staff member
/// with dynamic balance preview, working day calculations, and responsive layouts.
class SubmitLeaveForm extends StatefulWidget {
  final List<String> branchIds;
  final String submitterEmail;
  final LeaveManagementService leaveService;
  final Color primaryColor;
  final VoidCallback onSubmitted;
  final double horizontalPadding;

  const SubmitLeaveForm({
    super.key,
    required this.branchIds,
    required this.submitterEmail,
    required this.leaveService,
    required this.primaryColor,
    required this.onSubmitted,
    this.horizontalPadding = 32.0,
  });

  @override
  State<SubmitLeaveForm> createState() => _SubmitLeaveFormState();
}

class _SubmitLeaveFormState extends State<SubmitLeaveForm> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _reasonCtrl = TextEditingController();
  late Stream<QuerySnapshot> _activeStaffStream;
  LeaveType _leaveType = LeaveType.annual;
  bool _isPaid = true;
  DateTime _startDate = TimeUtils.nowQatar();
  DateTime _endDate = TimeUtils.nowQatar().add(const Duration(days: 1));
  bool _saving = false;
  String? _staffId;

  List<int> _weekendDays = const [DateTime.friday, DateTime.saturday];
  LeaveBalance? _leaveBalance;
  bool _loadingBalance = false;
  int? _lastFetchedYear;
  String? _lastFetchedStaffId;

  int _workingDays = 0;

  @override
  void initState() {
    super.initState();
    _initStaffStream();
    _loadWeekendDays();
    _calculateWorkingDays();
  }

  void _calculateWorkingDays() {
    final count = calculateWorkingDays(
      _startDate,
      _endDate,
      weekendDays: _weekendDays,
    );
    if (mounted) {
      setState(() => _workingDays = count);
    } else {
      _workingDays = count;
    }
  }

  void _initStaffStream() {
    final baseQuery = FirebaseFirestore.instance
        .collection('staff')
        .where('isActive', isEqualTo: true)
        .orderBy('name');

    final stream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: baseQuery,
      branchIds: widget.branchIds,
      isSuperAdmin: widget.branchIds.isEmpty,
      field: 'branchIds',
      operation: 'SubmitLeaveForm.staffStream',
    );

    _activeStaffStream = shareAttendanceStream(stream);
  }

  @override
  void didUpdateWidget(covariant SubmitLeaveForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!sameBranchScope(oldWidget.branchIds, widget.branchIds)) {
      _staffId = null;
      _nameCtrl.clear();
      _emailCtrl.clear();
      _leaveBalance = null;
      _loadingBalance = false;
      _lastFetchedStaffId = null;
      _lastFetchedYear = null;
      _initStaffStream();
      _loadWeekendDays();
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _reasonCtrl.dispose();
    super.dispose();
  }

  void _loadWeekendDays() async {
    // Safe weekend days resolution (fixes A-EC-3)
    final configDoc = widget.branchIds.isNotEmpty ? widget.branchIds.first : 'default';
    try {
      var doc = await FirebaseFirestore.instance
          .collection('payroll_config')
          .doc(configDoc)
          .get();
      if (!doc.exists && configDoc != 'default') {
        doc = await FirebaseFirestore.instance
            .collection('payroll_config')
            .doc('default')
            .get();
      }
      if (doc.exists) {
        final data = doc.data();
        if (data != null && data['weekend_days'] is List) {
          final days = (data['weekend_days'] as List)
              .map((e) => (e as num).toInt())
              .toList();
          if (days.isNotEmpty && mounted) {
            setState(() {
              _weekendDays = days;
              _lastFetchedStaffId = null;
              _lastFetchedYear = null;
            });
            _calculateWorkingDays();
            _fetchBalance();
          }
        }
      }
    } catch (e) {
      debugPrint('Failed to load weekend days: $e');
    }
  }

  Future<void> _fetchBalance() async {
    final sid = _staffId;
    final year = _startDate.year;
    if (sid == null) {
      setState(() {
        _leaveBalance = null;
        _loadingBalance = false;
      });
      return;
    }
    if (_lastFetchedStaffId == sid && _lastFetchedYear == year) {
      return;
    }

    setState(() => _loadingBalance = true);
    try {
      final balance = await widget.leaveService.getStaffLeaveBalance(
        sid,
        year,
        weekendDays: _weekendDays,
      );
      if (mounted && _staffId == sid && _startDate.year == year) {
        setState(() {
          _lastFetchedStaffId = sid;
          _lastFetchedYear = year;
          _leaveBalance = balance;
          _loadingBalance = false;
        });
      }
    } catch (e) {
      if (mounted && _staffId == sid && _startDate.year == year) {
        setState(() => _loadingBalance = false);
      }
    }
  }

  Future<void> _selectStartDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null && mounted) {
      final newEnd = _endDate.isBefore(picked)
          ? picked.add(const Duration(days: 1))
          : _endDate;
      final yearChanged = picked.year != _startDate.year;
      setState(() {
        _startDate = picked;
        _endDate = newEnd;
      });
      _calculateWorkingDays();
      if (yearChanged) {
        _lastFetchedYear = null;
        _fetchBalance();
      }
    }
  }

  Future<void> _selectEndDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _endDate.isAfter(_startDate) ? _endDate : _startDate,
      firstDate: _startDate,
      lastDate: DateTime(2035),
    );
    if (picked != null && mounted) {
      setState(() => _endDate = picked);
      _calculateWorkingDays();
    }
  }

  Widget _buildBalancePreview(ThemeData theme) {
    if (_staffId == null) return const SizedBox.shrink();

    if (_loadingBalance) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    final bal = _leaveBalance;
    if (bal == null) return const SizedBox.shrink();

    final isDark = theme.brightness == Brightness.dark;

    Widget cell(String title, int used, int? remaining, Color color) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withValues(alpha: 0.2)),
          ),
          child: Column(
            children: [
              Text(
                title.toUpperCase(),
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  color: color,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$used used',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
              Text(
                remaining != null ? '$remaining left' : 'Unlimited',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: remaining != null && remaining <= 2 ? Colors.red : color,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Check quota breach
    bool quotaBreached = false;
    String breachWarning = '';
    if (_leaveType == LeaveType.annual && _workingDays > bal.annualRemaining) {
      quotaBreached = true;
      breachWarning =
          'Requested $_workingDays day(s) exceeds remaining Annual leave quota (${bal.annualRemaining} days remaining).';
    } else if (_leaveType == LeaveType.sick && _workingDays > bal.sickRemaining) {
      quotaBreached = true;
      breachWarning =
          'Requested $_workingDays day(s) exceeds remaining Sick leave quota (${bal.sickRemaining} days remaining).';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF28292B) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.pie_chart_outline_rounded, size: 16, color: widget.primaryColor),
              const SizedBox(width: 8),
              Text(
                'LEAVE BALANCE SUMMARY (${_startDate.year})',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.0,
                  color: theme.hintColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              cell('Annual', bal.annualUsed, bal.annualRemaining, Colors.blue),
              const SizedBox(width: 8),
              cell('Sick', bal.sickUsed, bal.sickRemaining, Colors.orange),
              const SizedBox(width: 8),
              cell('Unpaid', bal.unpaidUsed, null, Colors.red),
              const SizedBox(width: 8),
              cell('Emerg.', bal.emergencyUsed, null, Colors.teal),
            ],
          ),
          if (quotaBreached) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber_rounded, size: 16, color: Colors.amber),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      breachWarning,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFD97706),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Total Approved: ${bal.totalApproved} days',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: theme.hintColor,
                ),
              ),
              if (bal.totalPending > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${bal.totalPending} pending request${bal.totalPending != 1 ? 's' : ''}',
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Colors.orange,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDurationIndicator(ThemeData theme) {
    final days = _workingDays;
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: widget.primaryColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: widget.primaryColor.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.timelapse_rounded, color: widget.primaryColor, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Calculated Duration: $days working day${days != 1 ? 's' : ''}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Excludes configured branch weekend days (${_weekendDays.map((d) => const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d - 1]).join(', ')}).',
                  style: TextStyle(
                    fontSize: 10,
                    color: theme.hintColor,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submit() async {
    if (_saving) return;
    if (_staffId == null || _staffId!.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select an active staff member from the dropdown'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final finalStaffId = _staffId!;
    final finalStaffName = _nameCtrl.text.trim();
    final finalStaffEmail = _emailCtrl.text.trim();

    if (finalStaffName.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Staff name is required'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    if (_reasonCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Reason/Notes are required'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    if (_reasonCtrl.text.trim().length > 500) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Reason cannot exceed 500 characters'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    if (_endDate.isBefore(_startDate)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('End date cannot be before start date'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    if (_workingDays == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The selected dates contain no working days. Adjust the date range or review weekend settings.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    // Leave quota breach guard (fixes A-EC-2)
    final bal = _leaveBalance;
    if (bal != null) {
      bool isBreached = false;
      String quotaDetails = '';
      if (_leaveType == LeaveType.annual && _workingDays > bal.annualRemaining) {
        isBreached = true;
        quotaDetails = 'Annual leave remaining: ${bal.annualRemaining} days';
      } else if (_leaveType == LeaveType.sick && _workingDays > bal.sickRemaining) {
        isBreached = true;
        quotaDetails = 'Sick leave remaining: ${bal.sickRemaining} days';
      }

      if (isBreached) {
        final switchToUnpaid = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.amber),
                SizedBox(width: 8),
                Expanded(child: Text('Leave Quota Exceeded')),
              ],
            ),
            content: Text(
              'This request for $_workingDays day(s) exceeds the available staff quota.\n'
              '$quotaDetails.\n\n'
              'Please switch to Unpaid Leave or adjust the requested dates.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Adjust Dates'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber[800],
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Switch to Unpaid Leave'),
              ),
            ],
          ),
        );
        if (switchToUnpaid == true && mounted) {
          setState(() {
            _leaveType = LeaveType.unpaid;
            _isPaid = false;
          });
        }
        return;
      }
    }

    setState(() => _saving = true);
    try {
      await widget.leaveService.submitLeaveRequest(
        staffId: finalStaffId,
        staffName: finalStaffName,
        staffEmail: finalStaffEmail,
        branchIds: widget.branchIds,
        startDate: _startDate,
        endDate: _endDate,
        leaveType: _leaveType,
        reason: _reasonCtrl.text.trim(),
        isPaid: _isPaid,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Leave request submitted'),
            backgroundColor: Color(0xFF22C55E),
          ),
        );
        _nameCtrl.clear();
        _emailCtrl.clear();
        _reasonCtrl.clear();
        setState(() {
          _staffId = null;
          _leaveBalance = null;
          _lastFetchedStaffId = null;
          _lastFetchedYear = null;
          _startDate = TimeUtils.nowQatar();
          _endDate = TimeUtils.nowQatar().add(const Duration(days: 1));
        });
        _calculateWorkingDays();
        widget.onSubmitted();
      }
    } catch (e) {
      if (mounted) {
        await showAttendanceErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildDatePickerButton({
    required BuildContext context,
    required String label,
    required DateTime date,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(
          border: Border.all(color: theme.dividerColor),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(Icons.calendar_today, size: 16, color: widget.primaryColor),
            const SizedBox(width: 8),
            Text(
              '$label: ${fmtAttendanceDate(date)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = widget.primaryColor;
    final pad = widget.horizontalPadding;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(pad, 0, pad, 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF303134) : Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: theme.dividerColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'SUBMIT LEAVE REQUEST',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    color: theme.hintColor,
                  ),
                ),
                const SizedBox(height: 20),

                // Staff member dropdown
                StreamBuilder<QuerySnapshot>(
                  stream: _activeStaffStream,
                  builder: (context, snap) {
                    if (snap.hasError) {
                      return Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: Colors.red.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.error_outline,
                                color: Colors.red, size: 18),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Could not load active staff list. Please retry or change branch.',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
                      return DropdownButtonFormField<String>(
                        decoration: const InputDecoration(
                          labelText: 'Select Staff Member *',
                          border: OutlineInputBorder(),
                          prefixIcon: SizedBox(
                            width: 20,
                            height: 20,
                            child: Padding(
                              padding: EdgeInsets.all(12),
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        ),
                        items: const [],
                        onChanged: null,
                        hint: const Text('Loading staff list...'),
                      );
                    }

                    final staffList = (snap.data?.docs ?? []).where((doc) {
                      final data = doc.data();
                      if (data is! Map<String, dynamic>) return false;
                      final isActive = data['isActive'] as bool? ?? false;
                      if (!isActive) return false;

                      final role = (data['role'] ?? '')
                          .toString()
                          .trim()
                          .toLowerCase()
                          .replaceAll(RegExp(r'[\s\-]+'), '_');
                      // Filter non-staff developers and devadmins (fixes A-EC-4)
                      if (role == 'dev_admin' ||
                          role == 'devadmin' ||
                          role == 'developer_admin') {
                        return false;
                      }

                      // Branch filtering
                      if (widget.branchIds.isNotEmpty) {
                        final staffBranches = (data['branchIds'] as List? ?? [])
                            .map((id) => id.toString().trim())
                            .where((id) => id.isNotEmpty)
                            .toSet();
                        final hasOverlap =
                            widget.branchIds.any((bid) => staffBranches.contains(bid));
                        if (!hasOverlap) return false;
                      }

                      return true;
                    }).toList();

                    final safeValue = staffList.any((doc) => doc.id == _staffId)
                        ? _staffId
                        : null;

                    if (_staffId != null && safeValue == null) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && _staffId != null) {
                          setState(() {
                            _staffId = null;
                            _nameCtrl.clear();
                            _emailCtrl.clear();
                          });
                          _fetchBalance();
                        }
                      });
                    }

                    if (staffList.isEmpty) {
                      return DropdownButtonFormField<String>(
                        decoration: const InputDecoration(
                          labelText: 'Select Staff Member *',
                          border: OutlineInputBorder(),
                        ),
                        items: const [],
                        onChanged: null,
                        hint: const Text('No active staff found for this branch'),
                      );
                    }

                    return DropdownButtonFormField<String>(
                      value: safeValue,
                      decoration: const InputDecoration(
                        labelText: 'Select Staff Member *',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                      items: staffList.map((doc) {
                        final d = doc.data() as Map<String, dynamic>;
                        final sName = d['name'] as String? ?? 'Unnamed';
                        final sRole = d['role'] as String? ?? '';
                        return DropdownMenuItem<String>(
                          value: doc.id,
                          child: Text(
                            sRole.isNotEmpty ? '$sName ($sRole)' : sName,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: (id) {
                        if (id == null) return;
                        final doc = staffList.firstWhere((d) => d.id == id);
                        final d = doc.data() as Map<String, dynamic>;
                        setState(() {
                          _staffId = id;
                          _nameCtrl.text = d['name'] as String? ?? '';
                          _emailCtrl.text = d['email'] as String? ?? '';
                        });
                        _fetchBalance();
                      },
                    );
                  },
                ),
                const SizedBox(height: 16),

                // Balance preview
                _buildBalancePreview(theme),

                // Leave type selection
                DropdownButtonFormField<LeaveType>(
                  value: _leaveType,
                  decoration: const InputDecoration(
                    labelText: 'Leave Type *',
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.category_outlined),
                  ),
                  items: LeaveType.values
                      .map(
                        (t) => DropdownMenuItem(
                          value: t,
                          child: Text(t.label),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val != null) {
                      setState(() {
                        final wasUnpaid = _leaveType == LeaveType.unpaid;
                        _leaveType = val;
                        if (val == LeaveType.unpaid) {
                          _isPaid = false;
                        } else if (wasUnpaid) {
                          _isPaid = true;
                        }
                      });
                    }
                  },
                ),
                const SizedBox(height: 16),

                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Payment Status',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          _isPaid ? 'Salary will be credited' : 'Salary will be deducted',
                          style: TextStyle(fontSize: 11, color: theme.hintColor),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Text('Paid Leave',
                            style: TextStyle(fontSize: 12, color: theme.hintColor)),
                        Switch(
                          value: _isPaid,
                          onChanged: _leaveType == LeaveType.unpaid
                              ? null
                              : (v) => setState(() => _isPaid = v),
                          activeColor: primary,
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Responsive Date Range Row/Column (fixes A-UI-4)
                LayoutBuilder(
                  builder: (context, dateConstraints) {
                    final isNarrow = dateConstraints.maxWidth < 520;
                    if (isNarrow) {
                      return Column(
                        children: [
                          _buildDatePickerButton(
                            context: context,
                            label: 'Start',
                            date: _startDate,
                            onTap: _selectStartDate,
                          ),
                          const SizedBox(height: 12),
                          _buildDatePickerButton(
                            context: context,
                            label: 'End',
                            date: _endDate,
                            onTap: _selectEndDate,
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(
                          child: _buildDatePickerButton(
                            context: context,
                            label: 'Start',
                            date: _startDate,
                            onTap: _selectStartDate,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildDatePickerButton(
                            context: context,
                            label: 'End',
                            date: _endDate,
                            onTap: _selectEndDate,
                          ),
                        ),
                      ],
                    );
                  },
                ),

                _buildDurationIndicator(theme),

                TextField(
                  controller: _reasonCtrl,
                  maxLength: 500,
                  decoration: const InputDecoration(
                    labelText: 'Reason / Notes (required, max 500 chars)',
                    border: OutlineInputBorder(),
                    hintText: 'e.g. Medical appointment, annual vacation',
                  ),
                  maxLines: 3,
                ),
                const SizedBox(height: 20),

                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _saving ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text(
                            'SUBMIT LEAVE REQUEST',
                            style: TextStyle(fontWeight: FontWeight.w900),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
