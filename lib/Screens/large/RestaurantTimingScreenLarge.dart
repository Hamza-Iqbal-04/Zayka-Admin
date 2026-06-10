import 'dart:convert';
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/timings/TimingKpiRow.dart';
import '../../Widgets/timings/KitchenLoadCard.dart';
import '../../Widgets/timings/HolidayClosuresCard.dart';
import '../../Widgets/timings/WeeklyScheduleGrid.dart';
import '../../Widgets/timings/working_hours_utils.dart';
import '../../Models/timing_template.dart';
import '../../services/templates/timing_template_service.dart';
import '../operations/TimingTemplatesManagement.dart';
import '../../constants.dart';
import '../../Widgets/SafeDropdown.dart';

class RestaurantTimingScreenLarge extends StatefulWidget {
  final String branchId;

  const RestaurantTimingScreenLarge({super.key, required this.branchId});

  @override
  State<RestaurantTimingScreenLarge> createState() =>
      _RestaurantTimingScreenLargeState();
}

class _RestaurantTimingScreenLargeState
    extends State<RestaurantTimingScreenLarge> {
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isTogglingRushMode = false;
  late String _currentBranchId;
  Map<String, dynamic> _branchData = {};
  StreamSubscription<DocumentSnapshot>? _subscription;
  final _templateService = TimingTemplateService();

  // Constants for calculations
  static const double _avgHourlyRate = 25.0; // QAR
  static const double _avgDailyRevenue = 5000.0; // QAR

  @override
  void initState() {
    super.initState();
    _currentBranchId = widget.branchId;
    unawaited(_templateService.seedDefaultTemplates().catchError((error) {
      debugPrint('Timing template seed skipped: $error');
    }));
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

  Future<void> _updateFirestore(
      Map<String, dynamic> data, String description) async {
    await RestaurantStatusService.updateTimingConfig(
      branchId: _currentBranchId,
      updates: data,
      description: description,
    );
  }

  // --- Calculations ---

  double _calculateLaborCost() {
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
      includeStaffingDefaults: true,
    );
    double totalCost = 0;
    workingHours.forEach((day, data) {
      final slots = (data['slots'] as List?) ?? [];
      for (var slot in slots) {
        final duration = WorkingHoursUtils.calculateSlotDurationMinutes(
              Map<String, dynamic>.from(slot),
            ) /
            60;
        final staffCount = (slot['staffCount'] as int?) ?? 4;
        totalCost += duration * staffCount * _avgHourlyRate;
      }
    });
    return totalCost / 7; // Average daily cost
  }

  double _calculateEfficiency() {
    final laborCost = _calculateLaborCost();
    if (laborCost == 0) return 0;
    return (_avgDailyRevenue / laborCost) * 10; // Simple ratio for display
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

    var loadingOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => Center(
          child: CircularProgressIndicator(
              color: Theme.of(context).colorScheme.primary)),
    );

    try {
      await _updateFirestore({
        'workingHours': validation.normalizedWorkingHours,
        'activeTemplate': template.name
      }, 'Applied template: ${template.name}');

      if (mounted) {
        if (loadingOpen) {
          loadingOpen = false;
          Navigator.of(context, rootNavigator: true).pop();
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Applied "${template.name}" template')),
        );
      }
    } catch (e) {
      if (mounted) {
        if (loadingOpen) {
          loadingOpen = false;
          Navigator.of(context, rootNavigator: true).pop();
        }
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
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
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
    var draft = Map<String, dynamic>.from(
      initialData ??
          WorkingHoursUtils.createDefaultSlot(includeStaffingDefaults: true),
    );

    while (mounted) {
      final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => _ShiftEditDialog(initialData: draft),
      );

      if (result == null) {
        return;
      }

      draft = Map<String, dynamic>.from(result);

      final dayKey = day.toLowerCase();
      final workingHours = WorkingHoursUtils.cloneWorkingHours(
        Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
        includeStaffingDefaults: true,
      );
      final dayData = Map<String, dynamic>.from(
        workingHours[dayKey] ??
            <String, dynamic>{
              'isOpen': true,
              'slots': <Map<String, dynamic>>[]
            },
      );
      final slots =
          List<Map<String, dynamic>>.from(dayData['slots'] ?? const []);

      if (index != null && index >= 0 && index < slots.length) {
        slots[index] = draft;
      } else {
        slots.add(draft);
      }

      dayData['isOpen'] = true;
      dayData['slots'] = slots;
      workingHours[dayKey] = dayData;

      final validation = WorkingHoursUtils.validateWorkingHours(
        workingHours,
        includeStaffingDefaults: true,
      );

      if (!validation.isValid) {
        _showSnackBar(
          validation.firstErrorMessage ??
              'This shift overlaps with another shift.',
          backgroundColor: Colors.red,
        );
        continue;
      }

      final action = index == null ? 'Added' : 'Updated';
      await _saveWorkingHours(
        validation.normalizedWorkingHours,
        description: '$action shift on $day',
        successMessage: '$action shift on $day',
      );
      return;
    }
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
    final holidays =
        List<Map<String, dynamic>>.from(_branchData['holidayClosures'] ?? []);
    final initialData = index != null && index >= 0 && index < holidays.length
        ? holidays[index]
        : <String, dynamic>{
            'name': '',
            'date': Timestamp.fromDate(
              TimeUtils.nowQatar().add(const Duration(days: 7)),
            ),
            'type': 'Fully Closed',
          };

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _HolidayEditDialog(initialData: initialData),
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

    final hasDuplicate = holidays.asMap().entries.any((entry) {
      if (index != null && entry.key == index) {
        return false;
      }

      final existing = entry.value;
      final existingDate = _safeDate(existing['date']);
      if (existingDate == null) return false;

      return existingDate.year == normalizedDate.year &&
          existingDate.month == normalizedDate.month &&
          existingDate.day == normalizedDate.day &&
          (existing['type'] ?? '') == normalizedHoliday['type'] &&
          (existing['name'] ?? '').toString().trim().toLowerCase() ==
              normalizedName.toLowerCase();
    });

    if (hasDuplicate) {
      _showSnackBar(
        'A matching holiday exception already exists for that date.',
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
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
      includeStaffingDefaults: true,
    );

    return validation.issues
        .where((issue) =>
            issue.code == 'same_day_overlap' ||
            issue.code == 'cross_day_overlap')
        .length;
  }

  int _calculateCoverage() {
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
      includeStaffingDefaults: true,
    );
    int totalMinutes = 0;
    workingHours.forEach((day, data) {
      final slots = (data['slots'] as List?) ?? [];
      for (var slot in slots) {
        totalMinutes += WorkingHoursUtils.calculateSlotDurationMinutes(
          Map<String, dynamic>.from(slot),
        );
      }
    });

    // Average daily coverage against a 15-hour operating target.
    final avgDailyMins = totalMinutes / 7;
    return ((avgDailyMins / 900) * 100).clamp(0, 100).toInt();
  }

  // --- Actions ---

  Future<void> _updatePrepTime(int value) async {
    setState(() => _isSaving = true);
    await _updateFirestore({
      'estimatedTime': value,
      'estimatedTimeUpdatedAt': FieldValue.serverTimestamp(),
    }, 'Updated estimated prep time to $value mins');
    setState(() => _isSaving = false);
  }

  Future<void> _showThrottleRuleDialog([int? index]) async {
    final rules =
        List<Map<String, dynamic>>.from(_branchData['throttleRules'] ?? []);
    int orderCount = index != null
        ? (rules[index]['orderCount'] as num?)?.toInt() ?? 10
        : 10;
    int extraTime =
        index != null ? (rules[index]['extraTime'] as num?)?.toInt() ?? 5 : 5;

    final countController = TextEditingController(text: orderCount.toString());
    final timeController = TextEditingController(text: extraTime.toString());
    final formKey = GlobalKey<FormState>();

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    final result = await showDialog<Map<String, int>>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: cardBg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Text(index == null ? 'Add Throttle Rule' : 'Edit Throttle Rule'),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: countController,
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
                  final parsed = int.tryParse(v ?? '');
                  if (parsed == null) return 'Enter a whole number';
                  if (parsed < 1 || parsed > 999) return 'Use 1 to 999';
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: timeController,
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
                  final parsed = int.tryParse(v ?? '');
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
              if (formKey.currentState!.validate()) {
                final parsedOrderCount = int.tryParse(countController.text);
                final parsedExtraTime = int.tryParse(timeController.text);
                if (parsedOrderCount == null ||
                    parsedOrderCount < 1 ||
                    parsedOrderCount > 999 ||
                    parsedExtraTime == null ||
                    parsedExtraTime < 0 ||
                    parsedExtraTime > 240) {
                  return;
                }
                Navigator.pop(context, {
                  'orderCount': parsedOrderCount,
                  'extraTime': parsedExtraTime,
                });
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('Save'),
          ),
        ],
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
    final rules =
        List<Map<String, dynamic>>.from(_branchData['throttleRules'] ?? []);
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

    if (_isLoading) {
      return Center(child: CircularProgressIndicator(color: primary));
    }

    final prepTime = (_branchData['estimatedTime'] as num?)?.toInt() ?? 20;

    // ✅ Premium Layout Box Config (Google Palette Support)
    final isDark = theme.brightness == Brightness.dark;
    final Color scaffoldBg = Colors.transparent; // Let parent handle background
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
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
    final compactLarge = MediaQuery.sizeOf(context).width < 1100;
    final pagePadding = compactLarge ? 20.0 : 32.0;
    final sectionGap = compactLarge ? 20.0 : 32.0;

    return Scaffold(
      backgroundColor: scaffoldBg,
      body: SingleChildScrollView(
        padding: EdgeInsets.all(pagePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildMasterHeaderCard(context, userScope, branchFilter, isDark,
                cardBg, innerBoxBg, glassBorder, premiumShadow),
            SizedBox(height: sectionGap),

            // KPI Row
            TimingKpiRow(
              projectedLaborCost: _calculateLaborCost().toStringAsFixed(0),
              laborEfficiency: _calculateEfficiency().toStringAsFixed(0),
              shiftConflicts: _calculateConflicts(),
              scheduleCoverage: _calculateCoverage(),
            ),
            SizedBox(height: sectionGap),

            // Main Content Area
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Left Column (Schedule)
                Expanded(
                  flex: 3,
                  child: Column(
                    children: [
                      WeeklyScheduleGrid(
                        schedule: _prepareScheduleData(),
                        dayStatus: _prepareDayStatus(),
                        onAddShift: (day) => _addShift(day),
                        onDeleteShift: (day, index) => _deleteShift(day, index),
                        onUpdateShift: (day, index, data) =>
                            _updateShift(day, index, data, existing: data),
                        onToggleDay: (day, isOpen) => _toggleDay(day, isOpen),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: sectionGap),
                // Right Column (Kitchen Load & Holidays)
                Expanded(
                  flex: 2,
                  child: Column(
                    children: [
                      KitchenLoadCard(
                        preparationTime: prepTime,
                        onPreparationTimeChanged: (v) => _updatePrepTime(v),
                        isUpdatingPrepTime: _isSaving,
                        rushModeOverride:
                            _branchData['rushModeEnabled'] ?? false,
                        onRushModeChanged: (v) => _toggleRushMode(v),
                        isTogglingRushMode: _isTogglingRushMode,
                        throttleRules: List<Map<String, dynamic>>.from(
                            _branchData['throttleRules'] ?? []),
                        onAddRule: () => _showThrottleRuleDialog(),
                        onDeleteRule: _deleteThrottleRule,
                        onEditRule: (idx) => _showThrottleRuleDialog(idx),
                      ),
                      SizedBox(height: sectionGap),
                      HolidayClosuresCard(
                        holidays: _prepareHolidayData(),
                        onAddHoliday: _addHoliday,
                        onDeleteHoliday: (i) => _deleteHoliday(i),
                        onEditHoliday: (i) => _editHoliday(i),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMasterHeaderCard(
      BuildContext context,
      UserScopeService userScope,
      BranchFilterService branchFilter,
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
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(iconPadding),
                decoration: BoxDecoration(
                  color: primary.withOpacity(isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(Icons.dashboard_customize,
                    color: primary, size: iconSize),
              ),
              SizedBox(width: compactLarge ? 10 : 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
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
              SizedBox(width: compactLarge ? 8 : 14),
              StreamBuilder<List<TimingTemplate>>(
                stream: _templateService.getTemplates(),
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
                        color: primary.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: primary.withOpacity(0.5)),
                      ),
                      child: Row(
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
              SizedBox(width: compactLarge ? 8 : 12),
              IconButton(
                constraints: BoxConstraints.tightFor(
                  width: compactLarge ? 36 : 42,
                  height: compactLarge ? 36 : 42,
                ),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (context) =>
                            const TimingTemplatesManagement()),
                  );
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
              SizedBox(width: compactLarge ? 8 : 12),
              if (userScope.isSuperAdmin) ...[
                _buildBranchSelector(userScope, branchFilter, innerBoxBg,
                    glassBorder, isDark, primary),
                SizedBox(width: compactLarge ? 8 : 12),
              ],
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
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
      includeStaffingDefaults: true,
    );
    final conflictKeys = WorkingHoursUtils.validateWorkingHours(
      workingHours,
      includeStaffingDefaults: true,
    ).conflictSlotKeys;

    for (var day in days) {
      final dayKey = day.toLowerCase();
      final dayData = workingHours[dayKey] as Map? ?? {};
      final slots =
          List<Map<String, dynamic>>.from(dayData['slots'] ?? const []);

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
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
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
    if (value is Timestamp) return TimeUtils.getRestaurantTime(value.toDate());
    if (value is DateTime) return TimeUtils.getRestaurantTime(value);
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      return parsed == null ? null : TimeUtils.getRestaurantTime(parsed);
    }
    return null;
  }

  List<Map<String, dynamic>> _prepareHolidayData() {
    final raw = _branchData['holidayClosures'] as List? ?? [];
    return raw.map((h) {
      final map = Map<String, dynamic>.from(h);
      map['date'] = _safeDate(map['date']) ?? TimeUtils.nowQatar();
      return map;
    }).toList();
  }

  // --- CRUD Methods ---

  Future<void> _addShift(String day) async {
    await _showShiftEditor(day);
  }

  Future<void> _deleteShift(String day, int index) async {
    final dayKey = day.toLowerCase();
    final workingHours = WorkingHoursUtils.cloneWorkingHours(
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
      includeStaffingDefaults: true,
    );
    final dayData = Map<String, dynamic>.from(workingHours[dayKey] ?? {});
    final slots = List<Map<String, dynamic>>.from(dayData['slots'] ?? []);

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
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
      includeStaffingDefaults: true,
    );
    final dayData = Map<String, dynamic>.from(workingHours[dayKey] ?? {});
    final slots = List<Map<String, dynamic>>.from(dayData['slots'] ?? const []);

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
      Map<String, dynamic>.from(_branchData['workingHours'] ?? {}),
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
          Exception('Failed to toggle rush mode: $e'),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isTogglingRushMode = false);
      }
    }
  }

  Future<void> _deleteHoliday(int index) async {
    final holidays =
        List<Map<String, dynamic>>.from(_branchData['holidayClosures'] ?? []);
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
      Color innerBoxBg,
      Color glassBorder,
      bool isDark,
      Color primary) {
    final branchIds = userScope.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final safeCurrentBranchId = branchIds.contains(_currentBranchId)
        ? _currentBranchId
        : (branchIds.isNotEmpty ? branchIds.first : null);
    if (safeCurrentBranchId != null &&
        safeCurrentBranchId != _currentBranchId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || safeCurrentBranchId == _currentBranchId) return;
        setState(() {
          _currentBranchId = safeCurrentBranchId;
          _isLoading = true;
        });
        _startSubscription();
      });
    }

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glassBorder),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: safeCurrentBranchId,
          icon: Icon(Icons.keyboard_arrow_down, color: primary),
          style: TextStyle(
              color: primary, fontWeight: FontWeight.bold, fontSize: 13),
          onChanged: (String? newValue) {
            if (newValue != null && newValue != _currentBranchId) {
              setState(() {
                _currentBranchId = newValue;
                _isLoading = true;
              });
              _startSubscription();
            }
          },
          items: branchIds.map<DropdownMenuItem<String>>((String id) {
            return DropdownMenuItem<String>(
              value: id,
              child: Text(
                branchFilter.getBranchName(id),
                style: TextStyle(
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 13,
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}

class _ShiftEditDialog extends StatefulWidget {
  final Map<String, dynamic> initialData;

  const _ShiftEditDialog({required this.initialData});

  @override
  State<_ShiftEditDialog> createState() => _ShiftEditDialogState();
}

class _ShiftEditDialogState extends State<_ShiftEditDialog> {
  late String _open;
  late String _close;
  late int _staff;
  late int _required;

  @override
  void initState() {
    super.initState();
    _open = widget.initialData['open'] ??
        widget.initialData['startTime'] ??
        '09:00';
    _close =
        widget.initialData['close'] ?? widget.initialData['endTime'] ?? '22:00';
    _staff = widget.initialData['staffCount'] ?? 4;
    _required = widget.initialData['requiredStaff'] ?? 4;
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

    return Dialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: 400,
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'EDIT SHIFT',
              style: TextStyle(
                  color: theme.textTheme.bodyLarge?.color,
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5),
            ),
            const SizedBox(height: 24),
            _buildTimePicker(
                'START TIME',
                _open,
                (v) => setState(() => _open = v),
                innerBoxBg,
                glassBorder,
                primary,
                theme),
            const SizedBox(height: 16),
            _buildTimePicker(
                'END TIME',
                _close,
                (v) => setState(() => _close = v),
                innerBoxBg,
                glassBorder,
                primary,
                theme),
            const SizedBox(height: 24),
            _buildCounter('STAFF ON DUTY', _staff,
                (v) => setState(() => _staff = v), primary, theme, isDark),
            const SizedBox(height: 16),
            _buildCounter('REQUIRED STAFF', _required,
                (v) => setState(() => _required = v), primary, theme, isDark),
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
                    onPressed: () => Navigator.pop(context, {
                      'open': _open,
                      'close': _close,
                      'staffCount': _staff,
                      'requiredStaff': _required,
                    }),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                    child: const Text('SAVE CHANGES',
                        style: TextStyle(fontWeight: FontWeight.w900)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimePicker(
      String label,
      String value,
      ValueChanged<String> onChanged,
      Color innerBoxBg,
      Color glassBorder,
      Color primary,
      ThemeData theme) {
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
            final time = TimeOfDay(
                hour: int.parse(value.split(':')[0]),
                minute: int.parse(value.split(':')[1]));
            final picked =
                await showTimePicker(context: context, initialTime: time);
            if (picked != null) {
              onChanged(
                  '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}');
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
                Text(value,
                    style: TextStyle(
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.bold)),
                Icon(Icons.access_time, color: primary, size: 18),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCounter(String label, int value, ValueChanged<int> onChanged,
      Color primary, ThemeData theme, bool isDark) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label,
            style: TextStyle(
                color: theme.hintColor,
                fontSize: 10,
                fontWeight: FontWeight.bold)),
        Row(
          children: [
            _counterButton(Icons.remove,
                () => onChanged(value > 0 ? value - 1 : 0), primary, isDark),
            const SizedBox(width: 16),
            Text(value.toString().padLeft(2, '0'),
                style: TextStyle(
                    color: theme.textTheme.bodyLarge?.color,
                    fontWeight: FontWeight.bold,
                    fontSize: 16)),
            const SizedBox(width: 16),
            _counterButton(
                Icons.add, () => onChanged(value + 1), primary, isDark),
          ],
        ),
      ],
    );
  }

  Widget _counterButton(
      IconData icon, VoidCallback onTap, Color primary, bool isDark) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: primary.withOpacity(isDark ? 0.2 : 0.1),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(icon, color: primary, size: 16),
      ),
    );
  }
}

class _HolidayEditDialog extends StatefulWidget {
  final Map<String, dynamic> initialData;

  const _HolidayEditDialog({required this.initialData});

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

  @override
  void initState() {
    super.initState();
    _name = widget.initialData['name'] ?? '';
    final rawDate = widget.initialData['date'];
    _date = rawDate is DateTime
        ? TimeUtils.getRestaurantTime(rawDate)
        : rawDate is Timestamp
            ? TimeUtils.getRestaurantTime(rawDate.toDate())
            : TimeUtils.nowQatar();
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

    return Dialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: 400,
        padding: const EdgeInsets.all(32),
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
                      (value) => setState(() => _open = value),
                      innerBoxBg,
                      glassBorder,
                      primary,
                      isDark),
                  const SizedBox(height: 16),
                  _buildTimePicker(
                      'END TIME',
                      _close,
                      (value) => setState(() => _close = value),
                      innerBoxBg,
                      glassBorder,
                      primary,
                      isDark),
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
                        final payload = <String, dynamic>{
                          'name': _name.trim(),
                          'date': Timestamp.fromDate(_date),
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
            final picked = await showDatePicker(
              context: context,
              initialDate: value,
              firstDate: TimeUtils.nowQatar(),
              lastDate: TimeUtils.nowQatar().add(const Duration(days: 365)),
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
    _logStream = FirebaseFirestore.instance
        .collection(AppConstants.collectionBranch)
        .doc(widget.branchId)
        .collection('changeLogs')
        .orderBy('timestamp', descending: true)
        .limit(50)
        .snapshots();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return Dialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Container(
        width: 600,
        height: 500,
        padding: const EdgeInsets.all(32),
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
                  if (snapshot.connectionState == ConnectionState.waiting)
                    return Center(
                        child: CircularProgressIndicator(color: primary));
                  if (snapshot.hasError) {
                    return Center(
                        child: Text('Change logs could not be loaded.',
                            style: TextStyle(color: theme.hintColor)));
                  }
                  if (!snapshot.hasData || snapshot.data!.docs.isEmpty)
                    return Center(
                        child: Text('No change logs found.',
                            style: TextStyle(color: theme.hintColor)));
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
