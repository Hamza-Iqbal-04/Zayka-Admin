import 'dart:convert';
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/timings/TimingKpiRow.dart';
import '../../Widgets/timings/KitchenLoadCard.dart';
import '../../Widgets/timings/HolidayClosuresCard.dart';
import '../../Widgets/timings/WeeklyScheduleGrid.dart';
import '../../Widgets/timings/working_hours_utils.dart';
import '../../Widgets/timings/ShiftEditDialog.dart';
import '../../Models/timing_template.dart';
import '../../services/templates/timing_template_service.dart';
import '../operations/TimingTemplatesManagement.dart';
import '../../constants.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/timings/TimingLogsCard.dart';

class RestaurantTimingScreenLarge extends StatefulWidget {
  final String branchId;
  final VoidCallback? onChangeBranch;

  const RestaurantTimingScreenLarge({
    super.key, 
    required this.branchId,
    this.onChangeBranch,
  });

  @override
  State<RestaurantTimingScreenLarge> createState() =>
      _RestaurantTimingScreenLargeState();
}

class _RestaurantTimingScreenLargeState
    extends State<RestaurantTimingScreenLarge> {
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isTogglingRushMode = false;
  bool _isTogglingBranchStatus = false;
  late String _currentBranchId;
  Map<String, dynamic> _branchData = {};
  StreamSubscription<DocumentSnapshot>? _subscription;
  final _templateService = TimingTemplateService();
  Future<List<TimingTemplate>>? _templatesFuture;

  // Constants for calculations
  static const double _avgHourlyRate = 25.0; // QAR

  @override
  void initState() {
    super.initState();
    _currentBranchId = widget.branchId;
    unawaited(_templateService.seedDefaultTemplates().catchError((error) {
      debugPrint('Timing template seed skipped: $error');
    }));
    _templatesFuture = _templateService.fetchTemplates();
    _startSubscription();
  }

  void _refreshTemplates() {
    setState(() {
      _templatesFuture = _templateService.fetchTemplates();
    });
  }

  @override
  void didUpdateWidget(RestaurantTimingScreenLarge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.branchId != oldWidget.branchId && widget.branchId.isNotEmpty) {
      setState(() {
        _currentBranchId = widget.branchId;
        _isLoading = true;
        _branchData = {};
      });
      _startSubscription();
    }
  }

  void _switchBranch(String newBranchId) {
    if (newBranchId.isEmpty || newBranchId == _currentBranchId) return;
    setState(() {
      _currentBranchId = newBranchId;
      _isLoading = true;
      _branchData = {};
    });
    try {
      final branchFilter = context.read<BranchFilterService>();
      branchFilter.selectBranch(newBranchId);
      final statusService = context.read<RestaurantStatusService>();
      statusService.initialize(
        newBranchId,
        restaurantName: branchFilter.getBranchName(newBranchId),
      );
    } catch (_) {}
    _startSubscription();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _startSubscription() {
    _subscription?.cancel();
    _subscription = FirebaseFirestore.instance
        .collection(AppConstants.collectionBranch)
        .doc(_currentBranchId)
        .snapshots()
        .listen((snapshot) {
      if (!mounted) return;
      if (snapshot.exists) {
        setState(() {
          _branchData = snapshot.data() ?? {};
          _isLoading = false;
        });
      } else {
        setState(() {
          _branchData = {};
          _isLoading = false;
        });
      }
    }, onError: (Object error) {
      debugPrint('Timing branch subscription failed: $error');
      if (!mounted) return;
      setState(() {
        _branchData = {};
        _isLoading = false;
      });
      showAppErrorDialog(
        context,
        Exception('Timing settings could not be loaded. Please try again.'),
      );
    });
  }

  tz.Location _branchLocation() {
    tz_data.initializeTimeZones();
    final rawTz = (_branchData['timezone'] ?? 'Asia/Qatar').toString().trim();
    try {
      return tz.getLocation(rawTz.isEmpty ? 'Asia/Qatar' : rawTz);
    } catch (_) {
      return tz.getLocation('UTC');
    }
  }

  tz.TZDateTime _branchNow() => tz.TZDateTime.now(_branchLocation());

  String _currentBranchDayTitle() =>
      DateFormat('EEEE').format(_branchNow());

  String _actorName() {
    try {
      final userScope = context.read<UserScopeService>();
      if (userScope.displayName.trim().isNotEmpty) {
        return userScope.displayName.trim();
      }
      if (userScope.userEmail.trim().isNotEmpty) {
        return userScope.userEmail.trim();
      }
    } catch (_) {}
    return 'Admin';
  }

  Future<void> _updateFirestore(
      Map<String, dynamic> data, String description) async {
    await RestaurantStatusService.updateTimingConfig(
      branchId: _currentBranchId,
      updates: data,
      description: description,
      actorName: _actorName(),
    );
  }

  // --- Safe Data Extractors ---

  int _getPrepTime() {
    final raw = _branchData['estimatedTime'];
    if (raw is int) return raw;
    if (raw is double) return raw.round();
    if (raw is String) return int.tryParse(raw) ?? 20;
    return 20;
  }

  List<Map<String, dynamic>> _getThrottleRules() {
    final raw = _branchData['throttleRules'];
    if (raw is! List) return <Map<String, dynamic>>[];
    return raw
        .map((e) => e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{})
        .toList();
  }

  List<Map<String, dynamic>> _getHolidayClosures() {
    final raw = _branchData['holidayClosures'];
    if (raw is! List) return <Map<String, dynamic>>[];
    return raw
        .map((e) => e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{})
        .toList();
  }

  Map<String, dynamic> _getWorkingHours() {
    final raw = _branchData['workingHours'];
    if (raw is! Map) return <String, dynamic>{};
    return raw.map((k, v) => MapEntry(
          k.toString(),
          v is Map ? Map<String, dynamic>.from(v) : v,
        ));
  }

  List<Map<String, dynamic>> _safeSlotsList(dynamic rawSlots) {
    if (rawSlots is! List) return <Map<String, dynamic>>[];
    return rawSlots
        .map((e) => e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{})
        .toList();
  }

  // --- Calculations ---

  String _getDayName(int weekday) {
    const days = {
      1: 'monday',
      2: 'tuesday',
      3: 'wednesday',
      4: 'thursday',
      5: 'friday',
      6: 'saturday',
      7: 'sunday'
    };
    return days[weekday] ?? 'monday';
  }

  Map<String, dynamic> _calculateLaborMetrics() {
    final workingHoursMap = _getWorkingHours();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      workingHoursMap,
      includeStaffingDefaults: true,
    );

    final double hourlyRate =
        (_branchData['avgHourlyRate'] as num?)?.toDouble() ??
        (_branchData['hourlyRate'] as num?)?.toDouble() ??
        _avgHourlyRate;

    final todayKey = _getDayName(_branchNow().weekday);
    final todayData = workingHours[todayKey] as Map? ?? {};
    final bool isTodayOpen = todayData['isOpen'] == true;

    double todayCost = 0.0;
    if (isTodayOpen) {
      final slots = (todayData['slots'] as List?) ?? [];
      for (var slot in slots) {
        if (slot is! Map) continue;
        final durationHours = WorkingHoursUtils.calculateSlotDurationMinutes(
              Map<String, dynamic>.from(slot),
            ) /
            60.0;
        final staffCount = (slot['staffCount'] as int?) ?? 4;
        todayCost += durationHours * staffCount * hourlyRate;
      }
    }

    double totalWeekCost = 0.0;
    int openDaysCount = 0;
    workingHours.forEach((day, data) {
      if (data['isOpen'] != true) return;
      openDaysCount++;
      final slots = (data['slots'] as List?) ?? [];
      for (var slot in slots) {
        if (slot is! Map) continue;
        final durationHours = WorkingHoursUtils.calculateSlotDurationMinutes(
              Map<String, dynamic>.from(slot),
            ) /
            60.0;
        final staffCount = (slot['staffCount'] as int?) ?? 4;
        totalWeekCost += durationHours * staffCount * hourlyRate;
      }
    });

    final currency = _branchData['currency']?.toString() ?? 'QAR';
    final formattedWeekly = totalWeekCost.toStringAsFixed(0);
    final todayName = todayKey[0].toUpperCase() + todayKey.substring(1);

    final double costToShow;
    final String subtitle;
    if (isTodayOpen) {
      costToShow = todayCost;
      subtitle = 'Today ($todayName) · $currency $formattedWeekly/wk';
    } else {
      costToShow = 0.0;
      subtitle = 'Closed today · $currency $formattedWeekly/wk total';
    }

    return {
      'cost': costToShow,
      'subtitle': subtitle,
      'isTodayOpen': isTodayOpen,
      'totalWeekCost': totalWeekCost,
      'openDaysCount': openDaysCount,
    };
  }

  Map<String, dynamic> _calculateStaffingFulfillment() {
    final workingHoursMap = _getWorkingHours();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      workingHoursMap,
      includeStaffingDefaults: true,
    );

    double totalScheduledStaffHours = 0.0;
    double totalRequiredStaffHours = 0.0;

    workingHours.forEach((day, data) {
      if (data['isOpen'] != true) return;
      final slots = (data['slots'] as List?) ?? [];
      for (var slot in slots) {
        if (slot is! Map) continue;
        final durationHours = WorkingHoursUtils.calculateSlotDurationMinutes(
              Map<String, dynamic>.from(slot),
            ) /
            60.0;
        final staffCount = (slot['staffCount'] as int?) ?? 4;
        final requiredStaff = (slot['requiredStaff'] as int?) ?? staffCount;

        totalScheduledStaffHours += durationHours * staffCount;
        totalRequiredStaffHours += durationHours * requiredStaff;
      }
    });

    if (totalRequiredStaffHours == 0) {
      return {'percentage': 100, 'subtitle': 'No active shifts'};
    }

    final fulfillmentPercent =
        ((totalScheduledStaffHours / totalRequiredStaffHours) * 100).round();

    final String subtitle;
    if (totalScheduledStaffHours >= totalRequiredStaffHours) {
      if (totalScheduledStaffHours > totalRequiredStaffHours * 1.05) {
        final diff = (totalScheduledStaffHours - totalRequiredStaffHours).toStringAsFixed(0);
        subtitle = 'Overstaffed (+${diff}h/wk)';
      } else {
        subtitle = 'Optimal staffing coverage';
      }
    } else {
      final deficit = (totalRequiredStaffHours - totalScheduledStaffHours).toStringAsFixed(0);
      subtitle = 'Understaffed (-${deficit}h/wk)';
    }

    return {
      'percentage': fulfillmentPercent.clamp(0, 200),
      'subtitle': subtitle,
      'scheduledHours': totalScheduledStaffHours,
      'requiredHours': totalRequiredStaffHours,
    };
  }

  Future<void> _applyTemplate(TimingTemplate template) async {
    final validation = WorkingHoursUtils.validateWorkingHours(
      template.workingHours,
      includeStaffingDefaults: true,
    );

    if (!validation.isValid) {
      _showSnackBar(
        validation.firstErrorMessage ??
            'Template contains an invalid schedule.',
        backgroundColor: Colors.red,
      );
      return;
    }

    setState(() => _isSaving = true);

    try {
      await _updateFirestore({
        'workingHours': validation.normalizedWorkingHours,
        'activeTemplate': template.name
      }, 'Applied template: ${template.name}');

      if (mounted) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Applied "${template.name}" template')),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
      }
    }
  }

  void _showSnackBar(
    String message, {
    Color backgroundColor = Colors.black87,
  }) {
    if (!mounted) {
      return;
    }

    if (backgroundColor != Colors.green) {
      showAppErrorDialog(context, Exception(message));
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _saveWorkingHours(
    Map<String, dynamic> candidateWorkingHours, {
    required String description,
    String? successMessage,
  }) async {
    if (_isSaving) {
      return;
    }

    final validation = WorkingHoursUtils.validateWorkingHours(
      candidateWorkingHours,
      includeStaffingDefaults: true,
    );

    if (!validation.isValid) {
      _showSnackBar(
        validation.firstErrorMessage ?? 'The schedule contains invalid shifts.',
        backgroundColor: Colors.red,
      );
      return;
    }

    final existingNormalized = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );

    if (jsonEncode(existingNormalized) ==
        jsonEncode(validation.normalizedWorkingHours)) {
      return;
    }

    setState(() => _isSaving = true);
    try {
      await _updateFirestore(
        {'workingHours': validation.normalizedWorkingHours},
        description,
      );
      if (successMessage != null) {
        _showSnackBar(successMessage, backgroundColor: Colors.green);
      }
    } catch (error) {
      _showSnackBar(RestaurantStatusService.displayError(error),
          backgroundColor: Colors.red);
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _showShiftEditor(
    String day, {
    int? index,
    Map<String, dynamic>? initialData,
  }) async {
    final defaultSlot =
        WorkingHoursUtils.createDefaultSlot(includeStaffingDefaults: true);
    final raw = initialData ?? defaultSlot;
    final draft = <String, dynamic>{
      'open': raw['open'] ?? raw['startTime'] ?? '09:00',
      'close': raw['close'] ?? raw['endTime'] ?? '22:00',
      'startTime': raw['startTime'] ?? raw['open'] ?? '09:00',
      'endTime': raw['endTime'] ?? raw['close'] ?? '22:00',
      'staffCount': raw['staffCount'] ?? 4,
      'requiredStaff': raw['requiredStaff'] ?? 4,
      if (raw['is24Hours'] == true) 'is24Hours': true,
    };

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => ShiftEditDialog(
        initialData: draft,
        onValidate: (candidateDraft) async {
          final normalizedCandidate = <String, dynamic>{
            'open': candidateDraft['open'] ?? candidateDraft['startTime'] ?? '09:00',
            'close': candidateDraft['close'] ?? candidateDraft['endTime'] ?? '22:00',
            'staffCount': candidateDraft['staffCount'] ?? 4,
            'requiredStaff': candidateDraft['requiredStaff'] ?? 4,
            if (candidateDraft['is24Hours'] == true) 'is24Hours': true,
          };
          final dayKey = day.toLowerCase();
          final workingHours = WorkingHoursUtils.cloneWorkingHours(
            _getWorkingHours(),
            includeStaffingDefaults: true,
          );
          final dayData = Map<String, dynamic>.from(
            workingHours[dayKey] ??
                <String, dynamic>{
                  'isOpen': true,
                  'slots': <Map<String, dynamic>>[]
                },
          );
          final slots = _safeSlotsList(dayData['slots']);

          if (index != null && index >= 0 && index < slots.length) {
            slots[index] = normalizedCandidate;
          } else {
            slots.add(normalizedCandidate);
          }

          dayData['isOpen'] = true;
          dayData['slots'] = slots;
          workingHours[dayKey] = dayData;

          final validation = WorkingHoursUtils.validateWorkingHours(
            workingHours,
            includeStaffingDefaults: true,
          );

          if (!validation.isValid) {
            return validation.firstErrorMessage ??
                'This shift overlaps with another shift.';
          }
          return null;
        },
      ),
    );

    if (result == null) {
      return;
    }

    final normalizedResult = <String, dynamic>{
      'open': result['open'] ?? result['startTime'] ?? '09:00',
      'close': result['close'] ?? result['endTime'] ?? '22:00',
      'staffCount': result['staffCount'] ?? 4,
      'requiredStaff': result['requiredStaff'] ?? 4,
      if (result['is24Hours'] == true) 'is24Hours': true,
    };

    final dayKey = day.toLowerCase();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );
    final dayData = Map<String, dynamic>.from(
      workingHours[dayKey] ??
          <String, dynamic>{
            'isOpen': true,
            'slots': <Map<String, dynamic>>[]
          },
    );
    final slots = _safeSlotsList(dayData['slots']);

    if (index != null && index >= 0 && index < slots.length) {
      slots[index] = normalizedResult;
    } else {
      slots.add(normalizedResult);
    }

    dayData['isOpen'] = true;
    dayData['slots'] = slots;
    workingHours[dayKey] = dayData;

    final validation = WorkingHoursUtils.validateWorkingHours(
      workingHours,
      includeStaffingDefaults: true,
    );

    final action = index == null ? 'Added' : 'Updated';
    await _saveWorkingHours(
      validation.normalizedWorkingHours,
      description: '$action shift on $day',
      successMessage: '$action shift on $day',
    );
  }

  Future<void> _saveHolidayList(
    List<Map<String, dynamic>> holidays, {
    required String description,
    String? successMessage,
  }) async {
    if (_isSaving) {
      return;
    }

    setState(() => _isSaving = true);
    try {
      await _updateFirestore({'holidayClosures': holidays}, description);
      if (successMessage != null) {
        _showSnackBar(successMessage, backgroundColor: Colors.green);
      }
    } catch (error) {
      _showSnackBar(RestaurantStatusService.displayError(error),
          backgroundColor: Colors.red);
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _showHolidayEditor({int? index}) async {
    final holidays = _getHolidayClosures();
    final branchNow = _branchNow();
    final branchTimezone =
        (_branchData['timezone'] ?? 'Asia/Qatar').toString().trim();
    Map<String, dynamic> initialData;
    if (index != null && index >= 0 && index < holidays.length) {
      initialData = Map<String, dynamic>.from(holidays[index]);
      final date = _safeDate(initialData['date']) ?? branchNow;
      initialData['date'] = date.toIso8601String();
    } else {
      initialData = <String, dynamic>{
        'name': '',
        'date': branchNow.add(const Duration(days: 7)).toIso8601String(),
        'type': 'Fully Closed',
      };
    }

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _HolidayEditDialog(
        initialData: initialData,
        timezoneName: branchTimezone.isEmpty ? 'Asia/Qatar' : branchTimezone,
      ),
    );

    if (result == null) {
      return;
    }

    final normalizedName = (result['name'] as String? ?? '').trim();
    if (normalizedName.isEmpty) {
      _showSnackBar(
        'Holiday exception name is required.',
        backgroundColor: Colors.red,
      );
      return;
    }

    final normalizedHoliday = <String, dynamic>{
      ...result,
      'name': normalizedName,
    };
    final normalizedDate = _safeDate(normalizedHoliday['date']);
    if (normalizedDate == null) {
      _showSnackBar(
        'Holiday date is invalid.',
        backgroundColor: Colors.red,
      );
      return;
    }

    final hasSameDayConflict = holidays.asMap().entries.any((entry) {
      if (index != null && entry.key == index) {
        return false;
      }

      final existing = entry.value;
      final existingDate = _safeDate(existing['date']);
      if (existingDate == null) return false;

      return existingDate.year == normalizedDate.year &&
          existingDate.month == normalizedDate.month &&
          existingDate.day == normalizedDate.day;
    });

    if (hasSameDayConflict) {
      _showSnackBar(
        'A holiday or special-hours exception already exists on that date. Edit or remove it first to avoid conflicts.',
        backgroundColor: Colors.red,
      );
      return;
    }

    if (index != null && index >= 0 && index < holidays.length) {
      holidays[index] = normalizedHoliday;
      await _saveHolidayList(
        holidays,
        description: 'Updated holiday exception',
        successMessage: 'Updated holiday exception',
      );
    } else {
      holidays.add(normalizedHoliday);
      await _saveHolidayList(
        holidays,
        description: 'Added a new holiday exception',
        successMessage: 'Added holiday exception',
      );
    }
  }

  int _calculateConflicts() {
    final validation = WorkingHoursUtils.validateWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );

    return validation.issues
        .where((issue) =>
            issue.code == 'same_day_overlap' ||
            issue.code == 'cross_day_overlap')
        .length;
  }

  Map<String, dynamic> _calculateCoverageMetrics() {
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );
    int totalMinutes = 0;
    int openDaysCount = 0;

    workingHours.forEach((day, data) {
      if (data['isOpen'] != true) return;
      openDaysCount++;
      final slots = (data['slots'] as List?) ?? [];
      for (var slot in slots) {
        if (slot is! Map) continue;
        totalMinutes += WorkingHoursUtils.calculateSlotDurationMinutes(
          Map<String, dynamic>.from(slot),
        );
      }
    });

    final coveragePercent = ((openDaysCount / 7.0) * 100).round();
    final weeklyHours = (totalMinutes / 60.0).toStringAsFixed(1);
    final subtitle = '$openDaysCount/7 days open · ${weeklyHours}h/wk';

    return {
      'percentage': coveragePercent,
      'subtitle': subtitle,
      'weeklyHours': weeklyHours,
      'openDays': openDaysCount,
    };
  }

  // --- Actions ---

  Future<void> _updatePrepTime(int value) async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      await _updateFirestore({
        'estimatedTime': value,
        'estimatedTimeUpdatedAt': FieldValue.serverTimestamp(),
      }, 'Updated kitchen preparation time');
      _showSnackBar('Updated preparation time to $value mins',
          backgroundColor: Colors.green);
    } catch (e) {
      if (mounted) {
        _showSnackBar(RestaurantStatusService.displayError(e), backgroundColor: Colors.red);
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _showThrottleRuleDialog([int? index]) async {
    final rules = _getThrottleRules();

    if (index != null && (index < 0 || index >= rules.length)) {
      _showSnackBar('Invalid rule selected.', backgroundColor: Colors.red);
      return;
    }

    final rawRule = index != null ? rules[index] : <String, dynamic>{};
    final existingThresholds = <int>{};
    for (var i = 0; i < rules.length; i++) {
      if (index != null && i == index) continue;
      final t = ((rules[i]['orderCount'] ?? rules[i]['threshold']) as num?)
          ?.toInt();
      if (t != null) existingThresholds.add(t);
    }

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _ThrottleRuleDialog(
        isEditing: index != null,
        initialOrderCount:
            ((rawRule['orderCount'] ?? rawRule['threshold']) as num?)?.toInt() ??
                10,
        initialExtraTime: ((rawRule['extraTime'] ??
                    rawRule['extraMinutes'] ??
                    rawRule['prepTimeMinutes']) as num?)
                ?.toInt() ??
            5,
        existingThresholds: existingThresholds,
      ),
    );

    if (result != null) {
      if (index != null) {
        rules[index] = result;
        try {
          await _updateFirestore(
              {'throttleRules': rules}, 'Updated throttle rule');
        } catch (e) {
          _showSnackBar(RestaurantStatusService.displayError(e),
              backgroundColor: Colors.red);
        }
      } else {
        rules.add(result);
        try {
          await _updateFirestore(
              {'throttleRules': rules}, 'Added throttle rule');
        } catch (e) {
          _showSnackBar(RestaurantStatusService.displayError(e),
              backgroundColor: Colors.red);
        }
      }
    }
  }

  Future<void> _deleteThrottleRule(int index) async {
    final rules = _getThrottleRules();
    if (index < 0 || index >= rules.length) {
      _showSnackBar('Invalid rule selected.', backgroundColor: Colors.red);
      return;
    }
    rules.removeAt(index);
    try {
      await _updateFirestore(
          {'throttleRules': rules}, 'Deleted a throttle rule');
    } catch (e) {
      _showSnackBar(RestaurantStatusService.displayError(e),
          backgroundColor: Colors.red);
    }
  }

  Future<void> _addHoliday() async {
    await _showHolidayEditor();
  }

  // --- UI ---

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    final availableBranchIds = (userScope.isSuperAdmin && branchFilter.branchNames.isNotEmpty
            ? branchFilter.branchNames.keys.toList()
            : userScope.branchIds)
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    // Reactively update branch if changed in top appbar
    final externalSelectedBranch =
        branchFilter.effectiveSelectedBranchId(availableBranchIds);
    if (externalSelectedBranch != null &&
        externalSelectedBranch.isNotEmpty &&
        externalSelectedBranch != _currentBranchId &&
        availableBranchIds.contains(externalSelectedBranch)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || externalSelectedBranch == _currentBranchId) return;
        _switchBranch(externalSelectedBranch);
      });
    }

    if (_isLoading) {
      return Center(child: CircularProgressIndicator(color: primary));
    }

    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    if (_branchData.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.store_mall_directory_outlined, size: 64, color: theme.hintColor),
            const SizedBox(height: 16),
            Text(
              'No Branch Selected',
              style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Please select an operating branch to view and manage its timings.',
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.hintColor),
              textAlign: TextAlign.center,
            ),
            if (availableBranchIds.isNotEmpty) ...[
              const SizedBox(height: 16),
              _buildBranchSelector(userScope, branchFilter, availableBranchIds, innerBoxBg, glassBorder, isDark, primary),
            ],
          ],
        ),
      );
    }

    final prepTime = _getPrepTime();

    // ✅ Premium Layout Box Config (Google Palette Support)
    final Color scaffoldBg = Colors.transparent; // Let parent handle background
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];
    final body = Scaffold(
      backgroundColor: scaffoldBg,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final innerWidth = constraints.maxWidth;
          final compactInner = innerWidth < 1100;
          final stackPanes = innerWidth < 960;
          final innerPagePadding = compactInner ? 16.0 : 32.0;
          final innerSectionGap = compactInner ? 16.0 : 32.0;

          final scheduleGrid = WeeklyScheduleGrid(
            schedule: _prepareScheduleData(),
            dayStatus: _prepareDayStatus(),
            currentDayName: _currentBranchDayTitle(),
            onAddShift: (day) => _addShift(day),
            onDeleteShift: (day, index) => _deleteShift(day, index),
            onUpdateShift: (day, index, data) =>
                _updateShift(day, index, data, existing: data),
            onToggleDay: (day, isOpen) => _toggleDay(day, isOpen),
            onResetDay: (day) => _resetDayToDefault(day),
          );

          final rightCards = <Widget>[
            KitchenLoadCard(
              preparationTime: prepTime,
              onPreparationTimeChanged: (v) => _updatePrepTime(v),
              isUpdatingPrepTime: _isSaving,
              rushModeOverride: _branchData['rushModeEnabled'] ?? false,
              onRushModeChanged: (v) => _toggleRushMode(v),
              isTogglingRushMode: _isTogglingRushMode,
              throttleRules: _getThrottleRules(),
              onAddRule: () => _showThrottleRuleDialog(),
              onDeleteRule: _deleteThrottleRule,
              onEditRule: (idx) => _showThrottleRuleDialog(idx),
            ),
            SizedBox(height: innerSectionGap),
            HolidayClosuresCard(
              holidays: _prepareHolidayData(),
              onAddHoliday: _addHoliday,
              onDeleteHoliday: (i) => _deleteHoliday(i),
              onEditHoliday: (i) => _editHoliday(i),
            ),
            SizedBox(height: innerSectionGap),
            TimingLogsCard(
              branchId: _currentBranchId,
              onViewAll: () {
                showDialog(
                  context: context,
                  builder: (_) => ChangeLogDialog(branchId: _currentBranchId),
                );
              },
            ),
          ];

          return SingleChildScrollView(
            padding: EdgeInsets.all(innerPagePadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildMasterHeaderCard(
                    context,
                    userScope,
                    branchFilter,
                    availableBranchIds,
                    isDark,
                    cardBg,
                    innerBoxBg,
                    glassBorder,
                    premiumShadow),
                SizedBox(height: innerSectionGap),

                // KPI Row
                Builder(
                  builder: (context) {
                    final laborMetrics = _calculateLaborMetrics();
                    final fulfillmentMetrics = _calculateStaffingFulfillment();
                    final coverageMetrics = _calculateCoverageMetrics();
                    final conflictsCount = _calculateConflicts();
                    final branchCurrency =
                        _branchData['currency']?.toString() ?? 'QAR';

                    return TimingKpiRow(
                      projectedLaborCost:
                          (laborMetrics['cost'] as double).toStringAsFixed(0),
                      laborCostSubtitle: laborMetrics['subtitle'] as String?,
                      laborEfficiency:
                          (fulfillmentMetrics['percentage'] as int).toString(),
                      efficiencySubtitle:
                          fulfillmentMetrics['subtitle'] as String?,
                      shiftConflicts: conflictsCount,
                      conflictsSubtitle: conflictsCount > 0
                          ? '$conflictsCount overlap(s) detected'
                          : 'All shifts conflict-free',
                      scheduleCoverage: coverageMetrics['percentage'] as int,
                      coverageSubtitle: coverageMetrics['subtitle'] as String?,
                      currency: branchCurrency,
                    );
                  },
                ),
                SizedBox(height: innerSectionGap),

                // Main Content Area
                if (stackPanes)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      scheduleGrid,
                      SizedBox(height: innerSectionGap),
                      ...rightCards,
                    ],
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: scheduleGrid),
                      SizedBox(width: innerSectionGap),
                      Expanded(
                        flex: 2,
                        child: Column(children: rightCards),
                      ),
                    ],
                  ),
              ],
            ),
          );
        },
      ),
    );
    
    if (_isSaving) {
      return Stack(
        children: [
          body,
          Container(
            color: Colors.black.withOpacity(0.3),
            child: Center(
              child: CircularProgressIndicator(color: primary),
            ),
          ),
        ],
      );
    }
    
    return body;
  }

  Widget _buildMasterHeaderCard(
      BuildContext context,
      UserScopeService userScope,
      BranchFilterService branchFilter,
      List<String> availableBranchIds,
      bool isDark,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow) {
    final activeTemplate = _branchData['activeTemplate'] ?? 'Standard Ops';
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final primary = theme.colorScheme.primary;
    final compactLarge = MediaQuery.sizeOf(context).width < 1100;
    final cardPadding = compactLarge ? 14.0 : 26.0;
    final rowGap = compactLarge ? 8.0 : 18.0;
    final iconPadding = compactLarge ? 7.0 : 11.0;
    final iconSize = compactLarge ? 18.0 : 22.0;

    return Container(
      padding: EdgeInsets.all(cardPadding),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'TIMING MANAGEMENT',
                      style: textTheme.labelSmall?.copyWith(
                        color: primary,
                        fontWeight: FontWeight.w900,
                        letterSpacing: compactLarge ? 1.0 : 1.6,
                      ),
                    ),
                    SizedBox(height: compactLarge ? 3 : 6),
                    Text(
                      _branchData['name'] ?? 'Branch Schedule',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: (compactLarge
                              ? textTheme.titleLarge
                              : textTheme.headlineSmall)
                          ?.copyWith(
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: compactLarge ? 10 : 16),
              _buildSyncStatus(context, primary, isDark),
            ],
          ),
          SizedBox(height: rowGap),
          Divider(color: glassBorder, height: 1),
          SizedBox(height: rowGap),
          Wrap(
            spacing: compactLarge ? 8 : 12,
            runSpacing: compactLarge ? 8 : 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: EdgeInsets.all(iconPadding),
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: isDark ? 0.2 : 0.1),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(Icons.dashboard_customize,
                        color: primary, size: iconSize),
                  ),
                  SizedBox(width: compactLarge ? 10 : 14),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'ACTIVE TIMING TEMPLATE',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelSmall?.copyWith(
                            color: theme.hintColor,
                            fontWeight: FontWeight.bold,
                            letterSpacing: compactLarge ? 0.8 : 1.2,
                          ),
                        ),
                        SizedBox(height: compactLarge ? 2 : 4),
                        Text(
                          activeTemplate,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w900,
                            color: primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              _buildLiveBranchStatusButton(compactLarge, isDark, primary),
              FutureBuilder<List<TimingTemplate>>(
                future: _templatesFuture,
                builder: (context, snapshot) {
                  final templates = snapshot.data ?? [];
                  return PopupMenuButton<TimingTemplate>(
                    onSelected: _applyTemplate,
                    offset: Offset(0, compactLarge ? 42 : 48),
                    itemBuilder: (context) => templates
                        .map((t) => _buildTemplateItem(t, primary))
                        .toList(),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: compactLarge ? 10 : 14,
                        vertical: compactLarge ? 7 : 10,
                      ),
                      decoration: BoxDecoration(
                        color: primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: primary.withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Change Template',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: primary,
                                fontWeight: FontWeight.bold,
                                fontSize: compactLarge ? 12 : 13),
                          ),
                          SizedBox(width: compactLarge ? 4 : 8),
                          Icon(Icons.arrow_drop_down,
                              color: primary, size: compactLarge ? 18 : 24),
                        ],
                      ),
                    ),
                  );
                },
              ),
              IconButton(
                constraints: BoxConstraints.tightFor(
                  width: compactLarge ? 36 : 42,
                  height: compactLarge ? 36 : 42,
                ),
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (context) => const TimingTemplatesManagement()),
                  );
                  if (mounted) _refreshTemplates();
                },
                icon: Container(
                  padding: EdgeInsets.all(compactLarge ? 5 : 8),
                  decoration: BoxDecoration(
                    border: Border.all(color: glassBorder),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.settings,
                      color: theme.hintColor, size: compactLarge ? 17 : 20),
                ),
                tooltip: 'Manage Templates',
              ),
              _buildTimezoneSelector(innerBoxBg, glassBorder, isDark, primary),
              if (availableBranchIds.length > 1)
                _buildBranchSelector(userScope, branchFilter, availableBranchIds,
                    innerBoxBg, glassBorder, isDark, primary),
              OutlinedButton.icon(
                onPressed: () {
                  showDialog(
                      context: context,
                      builder: (_) =>
                          ChangeLogDialog(branchId: _currentBranchId));
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: primary,
                  side: BorderSide(color: glassBorder),
                  padding: EdgeInsets.symmetric(
                    horizontal: compactLarge ? 10 : 14,
                    vertical: compactLarge ? 7 : 10,
                  ),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                icon: Icon(Icons.history, size: compactLarge ? 16 : 18),
                label: Text('View Log',
                    style: TextStyle(
                        fontSize: compactLarge ? 11 : 12,
                        fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSyncStatus(BuildContext context, Color primary, bool isDark) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: primary.withOpacity(isDark ? 0.2 : 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(Icons.cloud_done, color: primary, size: 20),
        ),
        const SizedBox(width: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'DATA SYNC STATUS',
              style: textTheme.labelSmall?.copyWith(
                  color: theme.hintColor, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 2),
            Text(
              'Synchronized Live',
              style: textTheme.bodySmall?.copyWith(
                  color: textTheme.bodyLarge?.color,
                  fontWeight: FontWeight.w900),
            ),
          ],
        ),
      ],
    );
  }

  // --- Data Transformation Helpers ---

  Map<String, List<Map<String, dynamic>>> _prepareScheduleData() {
    final Map<String, List<Map<String, dynamic>>> schedule = {};
    final days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday'
    ];
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );
    final conflictKeys = WorkingHoursUtils.validateWorkingHours(
      workingHours,
      includeStaffingDefaults: true,
    ).conflictSlotKeys;

    for (var day in days) {
      final dayKey = day.toLowerCase();
      final dayData = workingHours[dayKey] as Map? ?? {};
      final slots = _safeSlotsList(dayData['slots']);

      schedule[day] = slots.asMap().entries.map((entry) {
        final index = entry.key;
        final slot = entry.value;
        return <String, dynamic>{
          'startTime': (slot['open'] as String?) ?? '09:00',
          'endTime': (slot['close'] as String?) ?? '22:00',
          'staffCount': (slot['staffCount'] as int?) ?? 4,
          'requiredStaff': (slot['requiredStaff'] as int?) ?? 4,
          'hasConflict': conflictKeys.contains(
            WorkingHoursUtils.slotKey(dayKey, index),
          ),
          if (slot['is24Hours'] == true) 'is24Hours': true,
        };
      }).toList();
    }
    return schedule;
  }

  Map<String, bool> _prepareDayStatus() {
    final Map<String, bool> status = {};
    final days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday'
    ];
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );

    for (var day in days) {
      final dayKey = day.toLowerCase();
      final dayData = workingHours[dayKey] as Map? ?? {};
      status[day] = (dayData['isOpen'] as bool?) ?? false;
    }
    return status;
  }

  DateTime? _safeDate(dynamic value) {
    final loc = _branchLocation();
    if (value is Timestamp) return tz.TZDateTime.from(value.toDate(), loc);
    if (value is DateTime) return tz.TZDateTime.from(value, loc);
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      return parsed == null ? null : tz.TZDateTime.from(parsed, loc);
    }
    return null;
  }

  List<Map<String, dynamic>> _prepareHolidayData() {
    final raw = _getHolidayClosures();
    final now = _branchNow();
    return raw.map((h) {
      final map = Map<String, dynamic>.from(h);
      final date = _safeDate(map['date']) ?? now;
      map['date'] = date.toIso8601String();
      return map;
    }).toList();
  }

  Future<void> _toggleBranchOpenFromHeader() async {
    if (_isTogglingBranchStatus || _currentBranchId.isEmpty) return;
    final currentlyOpen = _branchData['isOpen'] == true;
    final targetOpen = !currentlyOpen;
    final scheduledOpen = RestaurantStatusService.checkDayScheduleStatic(
      workingHours: _getWorkingHours(),
      timeZoneName: (_branchData['timezone'] ?? 'Asia/Qatar').toString(),
      holidayClosures: _getHolidayClosures(),
    );
    final isOverride =
        (targetOpen && !scheduledOpen) || (!targetOpen && scheduledOpen);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(
              isOverride ? Icons.warning_amber_rounded : Icons.storefront,
              color: targetOpen ? Colors.green : Colors.red,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isOverride
                    ? (targetOpen ? 'Open Outside Schedule?' : 'Close During Schedule?')
                    : (targetOpen ? 'Open Restaurant?' : 'Close Restaurant?'),
              ),
            ),
          ],
        ),
        content: Text(
          isOverride
              ? 'This will create a manual override until the next scheduled transition.'
              : 'This updates live order acceptance immediately for this branch.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: targetOpen ? Colors.green : Colors.red,
              foregroundColor: Colors.white,
            ),
            child: Text(targetOpen ? 'Open Now' : 'Close Now'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isTogglingBranchStatus = true);
    try {
      await RestaurantStatusService.setBranchOpenStatus(
        branchId: _currentBranchId,
        isOpen: targetOpen,
        actorName: _actorName(),
      );
      _showSnackBar(
        targetOpen ? 'Branch is now OPEN' : 'Branch is now CLOSED',
        backgroundColor: Colors.green,
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _isTogglingBranchStatus = false);
    }
  }

  Widget _buildLiveBranchStatusButton(
      bool compactLarge, bool isDark, Color primary) {
    final isOpen = _branchData['isOpen'] == true;
    final color = isOpen ? Colors.green : Colors.red;
    return InkWell(
      onTap: _isTogglingBranchStatus ? null : _toggleBranchOpenFromHeader,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compactLarge ? 10 : 14,
          vertical: compactLarge ? 7 : 10,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.18 : 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isTogglingBranchStatus)
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: color),
              )
            else
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
            const SizedBox(width: 8),
            Text(
              isOpen ? 'OPEN NOW' : 'CLOSED',
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w900,
                fontSize: compactLarge ? 11 : 12,
                letterSpacing: 0.6,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resetDayToDefault(String day) async {
    final dayKey = day.toLowerCase();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );
    workingHours[dayKey] = {
      'isOpen': true,
      'slots': [
        WorkingHoursUtils.createDefaultSlot(includeStaffingDefaults: true),
      ],
    };
    await _saveWorkingHours(
      workingHours,
      description: 'Reset $day to default hours (09:00 - 22:00)',
      successMessage: 'Reset $day to default hours',
    );
  }

  // --- CRUD Methods ---

  Future<void> _addShift(String day) async {
    await _showShiftEditor(day);
  }

  Future<void> _deleteShift(String day, int index) async {
    final dayKey = day.toLowerCase();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );
    final dayData = Map<String, dynamic>.from(workingHours[dayKey] ?? {});
    final slots = _safeSlotsList(dayData['slots']);

    if (index < 0 || index >= slots.length) {
      _showSnackBar(
        'Unable to remove shift: invalid selection.',
        backgroundColor: Colors.red,
      );
      return;
    }

    slots.removeAt(index);
    dayData['slots'] = slots;
    if (slots.isEmpty) {
      dayData['isOpen'] = false;
    }
    workingHours[dayKey] = dayData;

    await _saveWorkingHours(
      workingHours,
      description: slots.isEmpty
          ? 'Removed last shift and closed $day'
          : 'Deleted shift on $day',
      successMessage: slots.isEmpty
          ? 'Removed last shift and closed $day'
          : 'Deleted shift on $day',
    );
  }

  Future<void> _updateShift(String day, int index, Map<String, dynamic> data,
      {Map<String, dynamic>? existing}) async {
    final dayKey = day.toLowerCase();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );
    final dayData = Map<String, dynamic>.from(workingHours[dayKey] ?? {});
    final slots = _safeSlotsList(dayData['slots']);

    if (index < 0 || index >= slots.length) {
      _showSnackBar(
        'Unable to edit shift: invalid selection.',
        backgroundColor: Colors.red,
      );
      return;
    }

    await _showShiftEditor(
      day,
      index: index,
      initialData: existing ?? slots[index],
    );
  }

  Future<void> _toggleDay(String day, bool isOpen) async {
    final dayKey = day.toLowerCase();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      _getWorkingHours(),
      includeStaffingDefaults: true,
    );
    final dayData = Map<String, dynamic>.from(
      workingHours[dayKey] ?? <String, dynamic>{'isOpen': false, 'slots': []},
    );

    dayData['isOpen'] = isOpen;
    if (isOpen && (dayData['slots'] as List? ?? const []).isEmpty) {
      dayData['slots'] = <Map<String, dynamic>>[
        WorkingHoursUtils.createDefaultSlot(includeStaffingDefaults: true),
      ];
    }
    workingHours[dayKey] = dayData;

    await _saveWorkingHours(
      workingHours,
      description: isOpen ? 'Opened on $day' : 'Closed on $day',
      successMessage: isOpen ? 'Opened $day' : 'Closed $day',
    );
  }

  Future<void> _toggleRushMode(bool value) async {
    // Guard: prevent double-tap
    if (_isTogglingRushMode) return;

    // Guard: ensure branch is selected
    if (_currentBranchId.isEmpty) {
      _showSnackBar('Please select a branch first.',
          backgroundColor: Colors.orange);
      return;
    }

    // Guard: ensure branch data is loaded
    if (_branchData.isEmpty) {
      _showSnackBar('Branch data not loaded yet.',
          backgroundColor: Colors.orange);
      return;
    }

    setState(() {
      _isTogglingRushMode = true;
      _branchData['rushModeEnabled'] = value;
    });

    try {
      await _updateFirestore(
          {'rushModeEnabled': value}, 'Toggled Rush Mode: $value');
    } catch (e) {
      if (mounted) {
        setState(() {
          _branchData['rushModeEnabled'] = !value;
        });
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isTogglingRushMode = false);
      }
    }
  }

  Future<void> _deleteHoliday(int index) async {
    final holidays = _getHolidayClosures();
    if (index < 0 || index >= holidays.length) {
      _showSnackBar(
        'Unable to delete holiday exception.',
        backgroundColor: Colors.red,
      );
      return;
    }
    holidays.removeAt(index);
    await _saveHolidayList(
      holidays,
      description: 'Deleted a holiday condition',
      successMessage: 'Deleted holiday exception',
    );
  }

  Future<void> _editHoliday(int index) async {
    await _showHolidayEditor(index: index);
  }

  PopupMenuItem<TimingTemplate> _buildTemplateItem(
      TimingTemplate template, Color primary) {
    IconData icon;
    switch (template.icon) {
      case 'wb_sunny':
        icon = Icons.wb_sunny;
        break;
      case 'ac_unit':
        icon = Icons.ac_unit;
        break;
      default:
        icon = Icons.auto_awesome;
    }
    return PopupMenuItem(
      value: template,
      child: Row(
        children: [
          Icon(icon, color: primary, size: 18),
          const SizedBox(width: 12),
          Text(template.name,
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 13,
                  fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _buildBranchSelector(
      UserScopeService userScope,
      BranchFilterService branchFilter,
      List<String> branchIds,
      Color innerBoxBg,
      Color glassBorder,
      bool isDark,
      Color primary) {
    final safeCurrentBranchId = branchIds.contains(_currentBranchId)
        ? _currentBranchId
        : (branchIds.isNotEmpty ? branchIds.first : null);
    if (safeCurrentBranchId != null &&
        safeCurrentBranchId != _currentBranchId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || safeCurrentBranchId == _currentBranchId) return;
        _switchBranch(safeCurrentBranchId);
      });
    }

    final isBranchOpen = _branchData['isOpen'] == true;

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glassBorder),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: safeCurrentBranchId,
          icon: Icon(Icons.keyboard_arrow_down, color: primary, size: 18),
          style: TextStyle(
              color: primary, fontWeight: FontWeight.bold, fontSize: 13),
          onChanged: (String? newValue) {
            if (newValue != null && newValue != _currentBranchId) {
              _switchBranch(newValue);
            }
          },
          items: branchIds.map<DropdownMenuItem<String>>((String id) {
            final isSelected = id == _currentBranchId;
            return DropdownMenuItem<String>(
              value: id,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? (isBranchOpen ? Colors.green : Colors.red)
                          : Colors.grey.shade400,
                    ),
                  ),
                  Flexible(
                    child: Text(
                      branchFilter.getBranchName(id),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                        fontSize: 13,
                        fontWeight:
                            isSelected ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildTimezoneSelector(
      Color innerBoxBg, Color glassBorder, bool isDark, Color primary) {
    final currentTimezone = _branchData['timezone']?.toString() ?? 'Asia/Qatar';
    final timezones = [
      'Asia/Qatar',
      'Asia/Dubai',
      'Asia/Riyadh',
      'Asia/Kuwait',
      'Asia/Bahrain',
      'Asia/Muscat',
      'UTC',
    ];
    final safeTimezone =
        timezones.contains(currentTimezone) ? currentTimezone : 'Asia/Qatar';

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glassBorder),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: safeTimezone,
          icon: Icon(Icons.public, color: primary, size: 16),
          style: TextStyle(
              color: primary, fontWeight: FontWeight.bold, fontSize: 12),
          onChanged: _isSaving
              ? null
              : (String? newValue) async {
                  if (newValue == null || newValue == _branchData['timezone']) {
                    return;
                  }
                  setState(() => _isSaving = true);
                  try {
                    await _updateFirestore(
                      {'timezone': newValue},
                      'Updated branch timezone to $newValue',
                    );
                    _showSnackBar('Updated timezone to $newValue',
                        backgroundColor: Colors.green);
                  } catch (e) {
                    if (mounted) {
                      showAppErrorDialog(
                        context,
                        Exception(RestaurantStatusService.displayError(e)),
                      );
                    }
                  } finally {
                    if (mounted) setState(() => _isSaving = false);
                  }
                },
          items: timezones.map<DropdownMenuItem<String>>((String tz) {
            return DropdownMenuItem<String>(
              value: tz,
              child: Text(
                tz,
                style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 12,
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}


class _HolidayEditDialog extends StatefulWidget {
  final Map<String, dynamic> initialData;
  final String timezoneName;

  const _HolidayEditDialog({
    required this.initialData,
    this.timezoneName = 'Asia/Qatar',
  });

  @override
  State<_HolidayEditDialog> createState() => _HolidayEditDialogState();
}

class _HolidayEditDialogState extends State<_HolidayEditDialog> {
  final _formKey = GlobalKey<FormState>();
  late String _name;
  late DateTime _date;
  late String _type;
  late String _open;
  late String _close;
  late bool _openAllDay;
  String? _slotError;

  tz.Location get _location {
    tz_data.initializeTimeZones();
    try {
      return tz.getLocation(widget.timezoneName);
    } catch (_) {
      return tz.getLocation('UTC');
    }
  }

  @override
  void initState() {
    super.initState();
    final loc = _location;
    _name = widget.initialData['name'] ?? '';
    final rawDate = widget.initialData['date'];
    _date = rawDate is DateTime
        ? tz.TZDateTime.from(rawDate, loc)
        : rawDate is Timestamp
            ? tz.TZDateTime.from(rawDate.toDate(), loc)
            : (rawDate is String
                ? (DateTime.tryParse(rawDate) != null
                    ? tz.TZDateTime.from(DateTime.parse(rawDate), loc)
                    : tz.TZDateTime.now(loc))
                : tz.TZDateTime.now(loc));
    _type = widget.initialData['type'] ?? 'Fully Closed';
    final initialSlots = List<Map<String, dynamic>>.from(
        widget.initialData['slots'] ?? const []);
    final initialOpen = widget.initialData['open'] as String?;
    final initialClose = widget.initialData['close'] as String?;
    _open = (initialSlots.isNotEmpty ? initialSlots.first['open'] : initialOpen)
            as String? ??
        '09:00';
    _close = (initialSlots.isNotEmpty
            ? initialSlots.first['close']
            : initialClose) as String? ??
        '22:00';
    _openAllDay = widget.initialData['forceOpen'] == true ||
        widget.initialData['isOpenAllDay'] == true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final primary = theme.colorScheme.primary;

    final media = MediaQuery.sizeOf(context);
    final isCompact = media.width < 1100;
    return Dialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: (media.width - 48).clamp(280.0, 400.0).toDouble(),
        padding: EdgeInsets.all(isCompact ? 20 : 32),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'HOLIDAY EXCEPTION',
                style: TextStyle(
                    color: theme.textTheme.bodyLarge?.color,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5),
              ),
              const SizedBox(height: 24),
              _buildTextField('EXCEPTION NAME', _name, (v) => _name = v,
                  innerBoxBg, glassBorder, primary),
              const SizedBox(height: 16),
              _buildDatePicker('DATE', _date, (v) => setState(() => _date = v),
                  innerBoxBg, glassBorder, primary, isDark),
              const SizedBox(height: 16),
              _buildDropdown(
                  'TYPE',
                  _type,
                  ['Fully Closed', 'Short Hours', 'Special Event'],
                  (v) => setState(() => _type = v!),
                  innerBoxBg,
                  glassBorder),
              if (_type != 'Fully Closed') ...[
                const SizedBox(height: 16),
                if (_type == 'Special Event')
                  SwitchListTile.adaptive(
                    value: _openAllDay,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Open all day',
                      style: TextStyle(
                          color: theme.textTheme.bodyLarge?.color,
                          fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      'Disable to set a custom event window',
                      style: TextStyle(fontSize: 12, color: theme.hintColor),
                    ),
                    onChanged: (value) => setState(() => _openAllDay = value),
                    activeColor: primary,
                  ),
                if (!(_type == 'Special Event' && _openAllDay)) ...[
                  const SizedBox(height: 8),
                  _buildTimePicker(
                      'START TIME',
                      _open,
                      (value) => setState(() {
                            _open = value;
                            _slotError = null;
                          }),
                      innerBoxBg,
                      glassBorder,
                      primary,
                      isDark),
                  const SizedBox(height: 16),
                  _buildTimePicker(
                      'END TIME',
                      _close,
                      (value) => setState(() {
                            _close = value;
                            _slotError = null;
                          }),
                      innerBoxBg,
                      glassBorder,
                      primary,
                      isDark),
                  if (_slotError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _slotError!,
                      style: const TextStyle(color: Colors.red, fontSize: 12),
                    ),
                  ],
                ],
              ],
              const SizedBox(height: 32),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text('CANCEL',
                          style: TextStyle(
                              color: theme.hintColor,
                              fontWeight: FontWeight.bold)),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () {
                        if (_formKey.currentState?.validate() != true) {
                          return;
                        }
                        final needsSlots = _type == 'Short Hours' ||
                            (_type == 'Special Event' && !_openAllDay);
                        if (needsSlots && _open == _close) {
                          setState(() {
                            _slotError =
                                'Start time and end time cannot be identical.';
                          });
                          return;
                        }
                        final payload = <String, dynamic>{
                          'name': _name.trim(),
                          'date': _date.toIso8601String(),
                          'type': _type,
                        };

                        if (_type == 'Short Hours') {
                          payload['slots'] = [
                            {'open': _open, 'close': _close}
                          ];
                        } else if (_type == 'Special Event') {
                          if (_openAllDay) {
                            payload['forceOpen'] = true;
                            payload['isOpenAllDay'] = true;
                          } else {
                            payload['slots'] = [
                              {'open': _open, 'close': _close}
                            ];
                          }
                        }

                        Navigator.pop(context, {
                          ...payload,
                        });
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      child: const Text('SAVE EXCEPTION',
                          style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Widget _buildTextField(
      String label,
      String initialValue,
      ValueChanged<String> onChanged,
      Color innerBoxBg,
      Color glassBorder,
      Color primary) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: theme.hintColor,
                fontSize: 10,
                fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        TextFormField(
          initialValue: initialValue,
          onChanged: onChanged,
          style: TextStyle(
              color: theme.textTheme.bodyLarge?.color,
              fontWeight: FontWeight.bold),
          validator: (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Name is required';
            }
            return null;
          },
          decoration: InputDecoration(
            filled: true,
            fillColor: innerBoxBg,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: glassBorder)),
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: glassBorder)),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: primary, width: 2)),
            contentPadding: const EdgeInsets.all(16),
          ),
        ),
      ],
    );
  }

  Widget _buildDatePicker(
      String label,
      DateTime value,
      ValueChanged<DateTime> onChanged,
      Color innerBoxBg,
      Color glassBorder,
      Color primary,
      bool isDark) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: theme.hintColor,
                fontSize: 10,
                fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        InkWell(
          onTap: () async {
            final nowInZone = tz.TZDateTime.now(_location);
            final firstDate =
                DateTime(nowInZone.year, nowInZone.month, nowInZone.day);
            final safeInitial =
                _date.isBefore(firstDate) ? firstDate : _date;
            final picked = await showDatePicker(
              context: context,
              initialDate: safeInitial,
              firstDate: firstDate,
              lastDate: firstDate.add(const Duration(days: 365)),
              builder: (context, child) {
                return Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: isDark
                        ? ColorScheme.dark(
                            primary: primary,
                            onPrimary: Colors.white,
                            surface: const Color(0xFF303134),
                            onSurface: const Color(0xFFE8EAED),
                          )
                        : ColorScheme.light(
                            primary: primary,
                          ),
                  ),
                  child: child!,
                );
              },
            );
            if (picked != null) onChanged(picked);
          },
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
                color: innerBoxBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: glassBorder)),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(DateFormat('MMM dd, yyyy').format(value),
                    style: TextStyle(
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.bold)),
                Icon(Icons.calendar_today, color: primary, size: 18),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDropdown(String label, String value, List<String> options,
      ValueChanged<String?> onChanged, Color innerBoxBg, Color glassBorder) {
    final theme = Theme.of(context);
    final safeItems = SafeDropdown.uniqueItems<String>(
      options.map((o) => DropdownMenuItem(
          value: o,
          child: Text(o,
              style: TextStyle(
                  color: theme.textTheme.bodyLarge?.color,
                  fontWeight: FontWeight.bold)))),
    );
    final safeValue = SafeDropdown.value<String>(value, safeItems) ??
        SafeDropdown.fallbackValue(safeItems);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: theme.hintColor,
                fontSize: 10,
                fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
              color: innerBoxBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: glassBorder)),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              isExpanded: true,
              dropdownColor: theme.cardColor,
              items: safeItems,
              onChanged: safeItems.isEmpty ? null : onChanged,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTimePicker(
      String label,
      String value,
      ValueChanged<String> onChanged,
      Color innerBoxBg,
      Color glassBorder,
      Color primary,
      bool isDark) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: theme.hintColor,
                fontSize: 10,
                fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        InkWell(
          onTap: () async {
            final parts = value.split(':');
            final initialTime = TimeOfDay(
              hour: int.tryParse(parts.first) ?? 9,
              minute: int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0,
            );
            final picked = await showTimePicker(
              context: context,
              initialTime: initialTime,
              builder: (context, child) {
                return Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: isDark
                        ? ColorScheme.dark(
                            primary: primary,
                            onPrimary: Colors.white,
                            surface: const Color(0xFF303134),
                            onSurface: const Color(0xFFE8EAED),
                          )
                        : ColorScheme.light(
                            primary: primary,
                          ),
                  ),
                  child: child!,
                );
              },
            );
            if (picked != null) {
              onChanged(
                '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}',
              );
            }
          },
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: innerBoxBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: glassBorder),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  value,
                  style: TextStyle(
                      color: theme.textTheme.bodyLarge?.color,
                      fontWeight: FontWeight.bold),
                ),
                Icon(Icons.access_time, color: primary, size: 18),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class ChangeLogDialog extends StatefulWidget {
  final String branchId;
  const ChangeLogDialog({super.key, required this.branchId});

  @override
  State<ChangeLogDialog> createState() => _ChangeLogDialogState();
}

class _ChangeLogDialogState extends State<ChangeLogDialog> {
  late Stream<QuerySnapshot> _logStream;

  @override
  void initState() {
    super.initState();
    _initStream();
  }

  void _initStream() {
    _logStream = FirebaseFirestore.instance
        .collection(AppConstants.collectionBranch)
        .doc(widget.branchId)
        .collection('changeLogs')
        .orderBy('timestamp', descending: true)
        .limit(50)
        .snapshots();
  }

  @override
  void didUpdateWidget(ChangeLogDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      setState(() {
        _initStream();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    final media = MediaQuery.sizeOf(context);
    final isCompact = media.width < 1100;
    return Dialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: (media.width - 48).clamp(280.0, 600.0).toDouble(),
        height: (media.height - 64).clamp(320.0, 500.0).toDouble(),
        padding: EdgeInsets.all(isCompact ? 20 : 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Timing Change Logs',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: primary)),
                IconButton(
                    icon: Icon(Icons.close, color: theme.disabledColor),
                    onPressed: () => Navigator.pop(context)),
              ],
            ),
            Divider(color: glassBorder),
            Expanded(
              child: StreamBuilder<QuerySnapshot>(
                stream: _logStream,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return Center(
                        child: CircularProgressIndicator(color: primary));
                  }
                  if (snapshot.hasError) {
                    return Center(
                        child: Text('Change logs could not be loaded.',
                            style: TextStyle(color: theme.hintColor)));
                  }
                  if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                    return Center(
                        child: Text('No change logs found.',
                            style: TextStyle(color: theme.hintColor)));
                  }
                  return ListView.separated(
                    itemCount: snapshot.data!.docs.length,
                    separatorBuilder: (_, __) =>
                        Divider(color: glassBorder, height: 1),
                    itemBuilder: (context, index) {
                      final rawData = snapshot.data!.docs[index].data();
                      final data = rawData is Map
                          ? Map<String, dynamic>.from(rawData)
                          : <String, dynamic>{};
                      final desc =
                          data['description'] ?? 'System configuration updated';
                      final user = data['usedBy'] ?? data['user'] ?? 'System';
                      final ts = data['timestamp'] as Timestamp?;
                      final dateStr = ts != null
                          ? DateFormat('MMM dd, yyyy HH:mm').format(ts.toDate())
                          : 'Unknown Date';
                      final isOpenVal = data['isOpen'];
                      Widget? trailingBadge;
                      if (isOpenVal is bool) {
                        trailingBadge = Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: isOpenVal
                                ? Colors.green.withOpacity(0.12)
                                : Colors.red.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isOpenVal
                                  ? Colors.green.withOpacity(0.4)
                                  : Colors.red.withOpacity(0.4),
                              width: 1,
                            ),
                          ),
                          child: Text(
                            isOpenVal ? 'OPEN' : 'CLOSED',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: isOpenVal ? Colors.green : Colors.red,
                            ),
                          ),
                        );
                      }
                      return ListTile(
                        leading: CircleAvatar(
                            backgroundColor: primary.withOpacity(0.1),
                            child:
                                Icon(Icons.history, color: primary, size: 18)),
                        title: Text(desc,
                            style: TextStyle(
                                fontSize: 14,
                                color: theme.textTheme.bodyLarge?.color,
                                fontWeight: FontWeight.w600)),
                        subtitle: Text('By $user on $dateStr',
                            style: TextStyle(
                                fontSize: 12, color: theme.hintColor)),
                        trailing: trailingBadge,
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThrottleRuleDialog extends StatefulWidget {
  final bool isEditing;
  final int initialOrderCount;
  final int initialExtraTime;
  final Set<int> existingThresholds;

  const _ThrottleRuleDialog({
    required this.isEditing,
    required this.initialOrderCount,
    required this.initialExtraTime,
    required this.existingThresholds,
  });

  @override
  State<_ThrottleRuleDialog> createState() => _ThrottleRuleDialogState();
}

class _ThrottleRuleDialogState extends State<_ThrottleRuleDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _countController;
  late final TextEditingController _timeController;

  @override
  void initState() {
    super.initState();
    _countController =
        TextEditingController(text: widget.initialOrderCount.toString());
    _timeController =
        TextEditingController(text: widget.initialExtraTime.toString());
  }

  @override
  void dispose() {
    _countController.dispose();
    _timeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withValues(alpha: 0.06);

    return AlertDialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Text(widget.isEditing ? 'Edit Throttle Rule' : 'Add Throttle Rule'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _countController,
              decoration: InputDecoration(
                labelText: 'If orders >',
                filled: true,
                fillColor: innerBoxBg,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: glassBorder)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: glassBorder)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: primary, width: 2)),
              ),
              keyboardType: TextInputType.number,
              validator: (v) {
                final parsed = int.tryParse((v ?? '').trim());
                if (parsed == null) return 'Enter a whole number';
                if (parsed < 1 || parsed > 999) return 'Use 1 to 999';
                if (widget.existingThresholds.contains(parsed)) {
                  return 'A rule for $parsed orders already exists';
                }
                return null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _timeController,
              decoration: InputDecoration(
                labelText: 'Add extra time (mins)',
                filled: true,
                fillColor: innerBoxBg,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: glassBorder)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: glassBorder)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: primary, width: 2)),
              ),
              keyboardType: TextInputType.number,
              validator: (v) {
                final parsed = int.tryParse((v ?? '').trim());
                if (parsed == null) return 'Enter a whole number';
                if (parsed < 0 || parsed > 240) return 'Use 0 to 240';
                return null;
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('Cancel', style: TextStyle(color: theme.hintColor))),
        ElevatedButton(
          onPressed: () {
            if (_formKey.currentState?.validate() != true) return;
            final parsedOrderCount = int.parse(_countController.text.trim());
            final parsedExtraTime = int.parse(_timeController.text.trim());
            Navigator.pop(context, {
              'orderCount': parsedOrderCount,
              'threshold': parsedOrderCount,
              'extraTime': parsedExtraTime,
              'extraMinutes': parsedExtraTime,
              'prepTimeMinutes': parsedExtraTime,
            });
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: primary,
            foregroundColor: Colors.white,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
