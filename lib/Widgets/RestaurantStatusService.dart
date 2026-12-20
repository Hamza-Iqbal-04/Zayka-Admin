import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tz_data;
import '../constants.dart';

/// Service to manage restaurant open/closed status based on manual override and schedule.
/// Uses lifecycle-aware timer to reduce resource usage when app is in background.
class RestaurantStatusService with ChangeNotifier, WidgetsBindingObserver {
  // Timer interval - set to 1 second for accurate countdown
  static const Duration _timerInterval = Duration(seconds: 15);
  static const Duration _closingWarningThreshold = Duration(minutes: 30);
  static const Duration _closingPopupThreshold = Duration(minutes: 2);

  bool _isActive = true; // Lifecycle tracking
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  StreamSubscription<DocumentSnapshot>? _branchSubscription;
  Timer? _timer;

  final _closingPopupController = StreamController<bool>.broadcast();
  Stream<bool> get closingPopupStream => _closingPopupController.stream;

  DateTime? _lastPopupShownTime;

  // --- STATE VARIABLES ---
  bool _dbIsOpen = false;
  bool _manuallyOpened = false;
  bool _manuallyClosed = false;
  bool _isScheduleOpen = false;
  bool _isLoading = false;
  Duration? _timeUntilClose;

  String? _restaurantId;
  String? _restaurantName;
  String _timezone = 'UTC';
  Map<String, dynamic> _workingHours = {};
  List<dynamic> _holidayClosures = [];
  DateTime? _nextStatusTransitionAt;
  bool? _nextStatusTransitionOpen;
  String? _statusReason;
  String? _streamError;

  // --- GETTERS ---
  bool get isLoading => _isLoading;
  String? get restaurantId => _restaurantId;
  String? get restaurantName => _restaurantName;
  String get timezone => _timezone;
  Map<String, dynamic> get workingHours => Map.unmodifiable(_workingHours);
  List<dynamic> get holidayClosures => List.unmodifiable(_holidayClosures);
  String? get streamError => _streamError;
  bool get isManualOpen => _manuallyOpened || (_dbIsOpen && !_isScheduleOpen);
  bool get isScheduleOpen => _isScheduleOpen;
  bool get isOpen {
    if (_manuallyClosed) return false;
    if (_manuallyOpened) return true;
    return _dbIsOpen || _isScheduleOpen;
  }
  Duration? get timeUntilClose => _timeUntilClose;
  DateTime? get nextStatusTransitionAt => _nextStatusTransitionAt;
  bool? get nextStatusTransitionOpen => _nextStatusTransitionOpen;
  String? get statusReason => _statusReason;

  String get statusText {
    return isOpen ? "Open" : "Closed";
  }

  void initialize(String restaurantId, {String restaurantName = "Restaurant"}) {
    if (_restaurantId == restaurantId && _branchSubscription != null) {
      return;
    }

    // Clear previous branch state so switching branches never flashes stale status
    final switchingBranch =
        _restaurantId != null && _restaurantId != restaurantId;
    if (switchingBranch) {
      _dbIsOpen = false;
      _manuallyOpened = false;
      _manuallyClosed = false;
      _isScheduleOpen = false;
      _workingHours = {};
      _holidayClosures = [];
      _nextStatusTransitionAt = null;
      _nextStatusTransitionOpen = null;
      _statusReason = null;
      _timeUntilClose = null;
      _lastPopupShownTime = null;
      _streamError = null;
    }

    _restaurantId = restaurantId;
    _restaurantName = restaurantName;

    tz_data.initializeTimeZones();

    _startListeningToRestaurantStatus();

    _timer?.cancel();
    // Timer runs every 15 seconds for timely transition awareness
    _timer = Timer.periodic(_timerInterval, (timer) {
      if (_isActive) {
        _recalculateScheduleStatus();
      }
    });

    // Avoid registering duplicate lifecycle observers on branch switch
    WidgetsBinding.instance.removeObserver(this);
    WidgetsBinding.instance.addObserver(this);
  }

  /// Handle app lifecycle changes to pause timer in background
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isActive = state == AppLifecycleState.resumed;
    if (_isActive) {
      // Recalculate immediately when returning to foreground
      _recalculateScheduleStatus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _branchSubscription?.cancel();
    _timer?.cancel();
    _closingPopupController.close();
    super.dispose();
  }

  void resetForLogout() {
    WidgetsBinding.instance.removeObserver(this);
    _branchSubscription?.cancel();
    _branchSubscription = null;
    _timer?.cancel();
    _timer = null;
    _restaurantId = null;
    _restaurantName = null;
    _dbIsOpen = false;
    _manuallyOpened = false;
    _manuallyClosed = false;
    _isToggling = false;
    _workingHours = {};
    _holidayClosures = [];
    _timezone = 'UTC';
    _nextStatusTransitionAt = null;
    _nextStatusTransitionOpen = null;
    _statusReason = null;
    _streamError = null;
    _isScheduleOpen = false;
    _isLoading = false;
    _timeUntilClose = null;
    _lastPopupShownTime = null;
    notifyListeners();
  }

  void _startListeningToRestaurantStatus() {
    if (_restaurantId == null) return;
    _isLoading = true;
    _streamError = null;
    notifyListeners();

    _branchSubscription?.cancel();

    _branchSubscription = _db
        .collection(AppConstants.collectionBranch)
        .doc(_restaurantId)
        .snapshots()
        .listen((doc) {
      _streamError = null;
      if (doc.exists) {
        final data = doc.data()!;
        _dbIsOpen = data['isOpen'] == true;
        _manuallyOpened = data['manuallyOpened'] == true;
        _manuallyClosed = data['manuallyClosed'] == true;
        _isScheduleOpen = data['isScheduledOpen'] ?? _isScheduleOpen;
        _restaurantName = data['name'] ?? _restaurantName;
        _timezone = data['timezone'] ?? 'UTC';
        _workingHours = Map<String, dynamic>.from(data['workingHours'] ?? {});
        _holidayClosures = data['holidayClosures'] is List
            ? List<dynamic>.from(data['holidayClosures'] as List)
            : [];
        _nextStatusTransitionAt = _readDateTime(data['nextStatusTransitionAt']);
        _nextStatusTransitionOpen = data['nextStatusTransitionOpen'] is bool
            ? data['nextStatusTransitionOpen'] as bool
            : null;
        _statusReason = (data['statusReason'] as String?)?.trim();
      } else {
        _dbIsOpen = false;
        _manuallyOpened = false;
        _manuallyClosed = false;
        _holidayClosures = [];
        _nextStatusTransitionAt = null;
        _nextStatusTransitionOpen = null;
      }

      _recalculateScheduleStatus();
      _isLoading = false;
      notifyListeners();
    }, onError: (Object error) {
      debugPrint('⚠️ Branch status stream error: $error');
      _streamError = displayError(error);
      _isLoading = false;
      notifyListeners();
    });
  }

  void _recalculateScheduleStatus() {
    // 1. Evaluate schedule (including holidayClosures) in branch timezone
    if (_workingHours.isNotEmpty || _holidayClosures.isNotEmpty) {
      try {
        final openNow = checkDayScheduleStatic(
          workingHours: _workingHours,
          timeZoneName: _timezone,
          holidayClosures: _holidayClosures,
        );

        if (_isScheduleOpen != openNow) {
          _isScheduleOpen = openNow;
          if (openNow) {
            _lastPopupShownTime = null;
          }
          notifyListeners();
        }
      } catch (e) {
        debugPrint("⚠️ Schedule Error: $e");
      }
    }

    // 2. Only show closing countdown/popup when transitioning OPEN -> CLOSED
    // (never fire "Restaurant is Closing" before a scheduled OPENING transition
    // while the restaurant is manually open off-hours).
    final isClosingTransition = _nextStatusTransitionOpen != true;
    if (isOpen && _nextStatusTransitionAt != null && isClosingTransition) {
      final difference = _nextStatusTransitionAt!.difference(DateTime.now());

      // Reset popup logic: If user extended time (difference > 5 mins), allow popup again later
      if (difference.inMinutes > 5) {
        _lastPopupShownTime = null;
      }

      if (difference.inSeconds > 0 && difference <= _closingWarningThreshold) {
        _timeUntilClose = difference;
        if (difference <= _closingPopupThreshold &&
            _lastPopupShownTime != _nextStatusTransitionAt) {
          _lastPopupShownTime = _nextStatusTransitionAt;
          _closingPopupController.add(true);
        }
      } else {
        _timeUntilClose = null;
      }
      notifyListeners();
    } else {
      if (_timeUntilClose != null) {
        _timeUntilClose = null;
        notifyListeners();
      }
    }
  }

  bool _isToggling = false;
  bool get isToggling => _isToggling;

  /// Manually toggles the restaurant status.
  /// This should only be called by User Interaction (e.g. Tapping the Switch in Settings),
  /// NEVER by the automatic timer.
  Future<void> toggleRestaurantStatus(bool newStatus, {String? actorName}) async {
    if (_restaurantId == null) return;

    _isToggling = true;
    notifyListeners();

    try {
      final result = await setBranchOpenStatus(
        branchId: _restaurantId!,
        isOpen: newStatus,
        actorName: actorName,
      );
      _dbIsOpen = result['isOpen'] == true;
      if (result.containsKey('isScheduledOpen')) {
        _isScheduleOpen = result['isScheduledOpen'] == true;
      }
      if (newStatus == true && !_isScheduleOpen) {
        _manuallyOpened = true;
        _manuallyClosed = false;
      } else if (newStatus == false && _isScheduleOpen) {
        _manuallyClosed = true;
        _manuallyOpened = false;
      } else {
        _manuallyOpened = false;
        _manuallyClosed = false;
      }
      _statusReason = result['statusReason']?.toString();
      _nextStatusTransitionAt =
          _readDateTime(result['nextStatusTransitionAt']);
      _recalculateScheduleStatus();
    } catch (e) {
      _recalculateScheduleStatus();
      rethrow;
    } finally {
      _isToggling = false;
      notifyListeners();
    }
  }

  /// Static helper to check if a branch is within schedule hours.
  /// Can be used by any screen without needing an initialized service instance.
  /// Returns a Map with:
  /// - 'isScheduleOpen': bool - whether the branch is within schedule hours
  /// - 'isManuallyOverridden': bool - whether the status is manually overridden
  /// - 'currentIsOpen': bool - the current isOpen status
  static Future<Map<String, dynamic>> checkBranchScheduleStatus(
      String branchId) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(branchId)
          .get();

      if (!doc.exists) {
        return {
          'isScheduleOpen': false,
          'isManuallyOverridden': false,
          'currentIsOpen': false,
          'error': 'Branch not found',
        };
      }

      final data = doc.data()!;
      final currentIsOpen = data['isOpen'] ?? false;
      final timezone = data['timezone'] ?? 'UTC';
      final workingHours =
          Map<String, dynamic>.from(data['workingHours'] ?? {});
      final holidayClosures = data['holidayClosures'] is List
          ? List<dynamic>.from(data['holidayClosures'] as List)
          : const <dynamic>[];

      // If neither working hours nor holiday closures configured, treat as always open
      if (workingHours.isEmpty && holidayClosures.isEmpty) {
        return {
          'isScheduleOpen': true,
          'isManuallyOverridden': false,
          'currentIsOpen': currentIsOpen,
        };
      }

      // Check schedule (including holiday closures) using branch timezone
      final isScheduleOpen = checkDayScheduleStatic(
        workingHours: workingHours,
        timeZoneName: timezone,
        holidayClosures: holidayClosures,
      );

      // Determine if manually overridden
      bool isManuallyOverridden = false;
      if (isScheduleOpen && !currentIsOpen) {
        isManuallyOverridden = true; // Closed during scheduled hours
      } else if (!isScheduleOpen && currentIsOpen) {
        isManuallyOverridden = true; // Open outside scheduled hours
      }

      return {
        'isScheduleOpen': isScheduleOpen,
        'isManuallyOverridden': isManuallyOverridden,
        'currentIsOpen': currentIsOpen,
      };
    } catch (e) {
      debugPrint('Error checking branch schedule: $e');
      return {
        'isScheduleOpen': true, // Fail-open to allow toggling
        'isManuallyOverridden': false,
        'currentIsOpen': false,
        'error': e.toString(),
      };
    }
  }

  /// Safe timezone resolver with UTC fallback
  static tz.Location _safeGetLocation(String? tzName) {
    try {
      tz_data.initializeTimeZones();
      if (tzName != null && tzName.trim().isNotEmpty) {
        return tz.getLocation(tzName.trim());
      }
    } catch (_) {}
    try {
      return tz.getLocation('UTC');
    } catch (_) {
      return tz.local;
    }
  }

  /// Public static helper to evaluate whether workingHours + holidayClosures
  /// indicate open at targetTime in timeZone (aligned with server scheduleUtils.js).
  static bool checkDayScheduleStatic({
    required Map<String, dynamic> workingHours,
    DateTime? targetTime,
    String timeZoneName = 'UTC',
    List<dynamic>? holidayClosures,
  }) {
    tz_data.initializeTimeZones();
    final location = _safeGetLocation(timeZoneName);
    final now = targetTime != null
        ? tz.TZDateTime.from(targetTime, location)
        : tz.TZDateTime.now(location);

    if (holidayClosures != null && holidayClosures.isNotEmpty) {
      final todayKey = _isoDateKey(now);
      final activeHolidays = <Map<String, dynamic>>[];
      for (final raw in holidayClosures) {
        if (raw is! Map) continue;
        final holiday = Map<String, dynamic>.from(raw);
        final start = _parseHolidayDay(
          holiday['date'] ?? holiday['startDate'],
          location,
        );
        final end = _parseHolidayDay(
              holiday['endDate'] ??
                  holiday['untilDate'] ??
                  holiday['date'] ??
                  holiday['startDate'],
              location,
            ) ??
            start;
        if (start == null || end == null) continue;
        final startKey = _isoDateKey(start);
        final endKey = _isoDateKey(end);
        if (todayKey.compareTo(startKey) >= 0 &&
            todayKey.compareTo(endKey) <= 0) {
          activeHolidays.add(holiday);
        }
      }

      if (activeHolidays.isNotEmpty) {
        // Priority 1: Fully closed holiday overrides everything.
        // Also treat legacy closure entries without type/slots/forceOpen as closed.
        final hasFullyClosed = activeHolidays.any((h) {
          final type = _normalizeHolidayType(h['type']);
          final hasSlots = (h['slots'] is List && (h['slots'] as List).isNotEmpty) ||
              (h['open'] != null && h['close'] != null);
          final isSpecialOpen = h['forceOpen'] == true ||
              (type == 'special_event' && h['isOpenAllDay'] == true);
          return h['forceClosed'] == true ||
              type == 'fully_closed' ||
              (!hasSlots && !isSpecialOpen && type == 'custom');
        });
        if (hasFullyClosed) return false;

        // Priority 2: Custom holiday slots / short hours
        final holidaySlots = <Map<String, dynamic>>[];
        for (final h in activeHolidays) {
          if (h['slots'] is List) {
            for (final s in (h['slots'] as List)) {
              if (s is Map) holidaySlots.add(Map<String, dynamic>.from(s));
            }
          } else if (h['open'] != null && h['close'] != null) {
            holidaySlots.add({'open': h['open'], 'close': h['close']});
          }
        }
        if (holidaySlots.isNotEmpty) {
          return _isNowWithinAnySlot(now, now, holidaySlots);
        }

        // Priority 3: Special event open all day
        final hasForceOpen = activeHolidays.any((h) {
          final type = _normalizeHolidayType(h['type']);
          return h['forceOpen'] == true ||
              (type == 'special_event' && h['isOpenAllDay'] == true);
        });
        if (hasForceOpen) return true;
      }
    }

    return _checkDayScheduleStatic(now, 0, workingHours) ||
        _checkDayScheduleStatic(now, -1, workingHours);
  }

  static String _isoDateKey(tz.TZDateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  static String _normalizeHolidayType(dynamic rawType) {
    final normalized = (rawType?.toString() ?? '')
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[_-]+'), ' ');
    if (normalized.contains('fully') || normalized.contains('closed')) {
      return 'fully_closed';
    }
    if (normalized.contains('short')) return 'short_hours';
    if (normalized.contains('special')) return 'special_event';
    return 'custom';
  }

  static tz.TZDateTime? _parseHolidayDay(dynamic candidate, tz.Location loc) {
    if (candidate == null) return null;
    DateTime? parsed;
    if (candidate is Timestamp) {
      parsed = candidate.toDate();
    } else if (candidate is DateTime) {
      parsed = candidate;
    } else if (candidate is int) {
      parsed = DateTime.fromMillisecondsSinceEpoch(candidate);
    } else if (candidate is String) {
      parsed = DateTime.tryParse(candidate.trim());
    }
    if (parsed == null) return null;
    final inZone = tz.TZDateTime.from(parsed, loc);
    return tz.TZDateTime(loc, inZone.year, inZone.month, inZone.day);
  }

  static bool _isNowWithinAnySlot(
    tz.TZDateTime now,
    tz.TZDateTime checkDate,
    List<dynamic> slots,
  ) {
    for (var slot in slots) {
      if (slot is! Map) continue;
      try {
        final openStr = slot['open'] as String?;
        final closeStr = slot['close'] as String?;
        if (openStr == null || closeStr == null) continue;

        final openParts = openStr.split(':').map(int.parse).toList();
        final closeParts = closeStr.split(':').map(int.parse).toList();

        final openTime = tz.TZDateTime(now.location, checkDate.year,
            checkDate.month, checkDate.day, openParts[0], openParts[1]);
        var closeTime = tz.TZDateTime(now.location, checkDate.year,
            checkDate.month, checkDate.day, closeParts[0], closeParts[1]);

        if (closeTime.isBefore(openTime) ||
            closeTime.isAtSameMomentAs(openTime)) {
          closeTime = closeTime.add(const Duration(days: 1));
        }

        // Inclusive open boundary, exclusive close boundary (matches server scheduleUtils.js)
        if (!now.isBefore(openTime) && now.isBefore(closeTime)) {
          return true;
        }
      } catch (e) {
        debugPrint('Error parsing slot times: $e');
      }
    }
    return false;
  }

  /// Static version of schedule check for a specific day
  static bool _checkDayScheduleStatic(
      tz.TZDateTime now, int dayOffset, Map<String, dynamic> workingHours) {
    final checkDate = now.add(Duration(days: dayOffset));
    const days = {
      1: 'monday',
      2: 'tuesday',
      3: 'wednesday',
      4: 'thursday',
      5: 'friday',
      6: 'saturday',
      7: 'sunday'
    };
    final dayName = days[checkDate.weekday] ?? 'monday';

    final dayData = workingHours[dayName];
    if (dayData == null || dayData['isOpen'] != true) return false;

    final List slots = dayData['slots'] ?? [];
    if (slots.isEmpty) return false;

    return _isNowWithinAnySlot(now, checkDate, slots);
  }

  /// Static helper to build the correct update data for toggling branch status
  static Map<String, dynamic> buildStatusUpdateData(
      bool newStatus, bool isScheduleOpen) {
    Map<String, dynamic> updateData = {
      'isOpen': newStatus,
      'lastStatusUpdate': FieldValue.serverTimestamp(),
    };

    if (isScheduleOpen) {
      if (!newStatus) {
        // Closing during scheduled hours → manual override
        updateData['manuallyClosed'] = true;
        updateData['manuallyOpened'] = false;
      } else {
        // Opening during scheduled hours → following schedule
        updateData['manuallyClosed'] = false;
        updateData['manuallyOpened'] = false;
      }
    } else {
      if (newStatus) {
        // Opening during off-hours → manual override
        updateData['manuallyOpened'] = true;
        updateData['manuallyClosed'] = false;
      } else {
        // Closing during off-hours → following schedule
        updateData['manuallyClosed'] = false;
        updateData['manuallyOpened'] = false;
      }
    }

    return updateData;
  }

  static final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'us-central1');

  static DateTime? _readDateTime(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value)?.toLocal();
    return null;
  }

  static String displayError(Object error) {
    if (error is FirebaseFunctionsException) {
      final details = error.details;
      final reason = details is Map ? details['reason']?.toString() : null;
      switch (reason) {
        case 'timing_management_disabled':
          return 'Timing Management is not enabled for this tier.';
        case 'branch_denied':
          return 'You can only manage timings for assigned branches.';
        case 'feature_config_unavailable':
        case 'feature_config_missing':
          return 'Feature configuration is temporarily unavailable. Please retry.';
        case 'branch_not_found':
          return 'Branch was not found. Please refresh and try again.';
      }
      if (error.code == 'unavailable') {
        return 'Server is temporarily unavailable. Please retry.';
      }
      if (error.code == 'permission-denied') {
        return error.message ?? 'You do not have access to change this branch.';
      }
      if (error.code == 'unauthenticated') {
        return 'You must be signed in as staff to change branch status.';
      }
      final msg = error.message;
      if (msg != null &&
          msg.isNotEmpty &&
          !msg.contains('is not defined') &&
          !msg.contains('ReferenceError') &&
          !msg.contains('TypeError') &&
          !msg.contains('SyntaxError')) {
        return msg;
      }
      return 'Branch status could not be updated. Please retry.';
    }
    final text = error.toString();
    if (text.contains('is not defined') ||
        text.contains('ReferenceError') ||
        text.contains('TypeError') ||
        text.contains('SyntaxError')) {
      return 'Branch timing details are temporarily unavailable. Please select a valid branch and retry.';
    }
    if (text.contains('network') || text.contains('unavailable')) {
      return 'Network is unavailable. Reconnect and try again.';
    }
    return 'Timing action could not be completed. Please retry.';
  }

  static bool _shouldAllowDirectFallback(Object error) {
    // Only fall back to direct Firestore writes when the callable itself is not deployed.
    // NEVER bypass permission-denied, feature gates, branch access, or validation errors.
    if (error is FirebaseFunctionsException) {
      return error.code == 'unimplemented';
    }
    return false;
  }

  static Future<Map<String, dynamic>> setBranchOpenStatus({
    required String branchId,
    required bool isOpen,
    String? actorName,
  }) async {
    try {
      final callable = _functions.httpsCallable('branchSetOpenStatus');
      final result = await callable.call({
        'branchId': branchId,
        'isOpen': isOpen,
        'operationId':
            'manual_${branchId}_${isOpen ? 'open' : 'close'}_${DateTime.now().millisecondsSinceEpoch}',
      });
      if (result.data is Map) {
        return Map<String, dynamic>.from(result.data as Map);
      }
      return <String, dynamic>{'isOpen': isOpen};
    } catch (e) {
      if (!_shouldAllowDirectFallback(e)) rethrow;
      debugPrint('branchSetOpenStatus unimplemented, using direct write: $e');
      final branchRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(branchId);
      final scheduleStatus = await checkBranchScheduleStatus(branchId);
      final isScheduleOpen = scheduleStatus['isScheduleOpen'] == true;
      final updateData = buildStatusUpdateData(isOpen, isScheduleOpen);
      if (actorName != null && actorName.isNotEmpty) {
        updateData['statusUpdatedBy'] = actorName;
      }
      final actionDesc =
          isOpen ? 'Manually Opened Restaurant' : 'Manually Closed Restaurant';
      updateData['statusReason'] = updateData['statusReason'] ?? actionDesc;
      await branchRef.set(updateData, SetOptions(merge: true));

      try {
        await branchRef.collection('changeLogs').add({
          'description': actionDesc,
          'user': actorName ?? 'Staff',
          'usedBy': actorName ?? 'Staff',
          'timestamp': FieldValue.serverTimestamp(),
          'isOpen': isOpen,
          'isScheduledOpen': isScheduleOpen,
          'statusReason': updateData['statusReason'],
        });
        await branchRef.collection('statusHistory').add({
          'fromStatus': !isOpen,
          'toStatus': isOpen,
          'reason': updateData['statusReason'],
          'triggeredBy': actorName ?? 'Staff',
          'timestamp': FieldValue.serverTimestamp(),
        });
      } catch (_) {}

      return <String, dynamic>{
        'branchId': branchId,
        'isOpen': isOpen,
        'isScheduledOpen': isScheduleOpen,
        'statusReason': updateData['statusReason'],
      };
    }
  }

  static Future<Map<String, dynamic>> updateTimingConfig({
    required String branchId,
    required Map<String, dynamic> updates,
    required String description,
    String? actorName,
  }) async {
    try {
      final callable = _functions.httpsCallable('branchUpdateTimingConfig');
      final result = await callable.call({
        'branchId': branchId,
        'updates': updates,
        'description': description,
      });
      if (result.data is Map) {
        // Server callable already writes changeLogs & statusHistory — do not double-log.
        return Map<String, dynamic>.from(result.data as Map);
      }
      return <String, dynamic>{'branchId': branchId, 'updated': true};
    } catch (e) {
      if (!_shouldAllowDirectFallback(e)) rethrow;
      debugPrint('branchUpdateTimingConfig unimplemented, using direct write: $e');
    }

    final branchRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionBranch)
        .doc(branchId);

    final docSnap = await branchRef.get();
    final docData = docSnap.data() ?? {};
    final oldWorkingHours = docData['workingHours'] is Map
        ? Map<String, dynamic>.from(docData['workingHours'] as Map)
        : <String, dynamic>{};
    final oldHolidays = docData['holidayClosures'] is List
        ? List<dynamic>.from(docData['holidayClosures'] as List)
        : <dynamic>[];
    final oldTimezone = (docData['timezone'] ?? 'Asia/Qatar').toString();

    final mergedWorkingHours = updates['workingHours'] is Map
        ? Map<String, dynamic>.from(updates['workingHours'] as Map)
        : oldWorkingHours;
    final mergedHolidays = updates['holidayClosures'] is List
        ? List<dynamic>.from(updates['holidayClosures'] as List)
        : oldHolidays;
    final timezone = (updates['timezone'] ?? oldTimezone).toString();

    final wasScheduleOpen = checkDayScheduleStatic(
      workingHours: oldWorkingHours,
      timeZoneName: oldTimezone,
      holidayClosures: oldHolidays,
    );
    final isScheduleOpen = checkDayScheduleStatic(
      workingHours: mergedWorkingHours,
      timeZoneName: timezone,
      holidayClosures: mergedHolidays,
    );

    final directPayload = Map<String, dynamic>.from(updates);
    if (updates.containsKey('estimatedTime')) {
      directPayload['prepTimeMinutes'] = updates['estimatedTime'];
    }
    if (updates.containsKey('rushModeEnabled')) {
      directPayload['rushMode'] = updates['rushModeEnabled'];
    }
    directPayload['timingUpdatedAt'] = FieldValue.serverTimestamp();
    directPayload['updatedAt'] = FieldValue.serverTimestamp();
    if (actorName != null && actorName.isNotEmpty) {
      directPayload['timingUpdatedBy'] = actorName;
    }

    final scheduleInputsChanged = updates.containsKey('workingHours') ||
        updates.containsKey('holidayClosures') ||
        updates.containsKey('timezone');
    if (scheduleInputsChanged) {
      directPayload['isScheduledOpen'] = isScheduleOpen;
      if (wasScheduleOpen != isScheduleOpen) {
        directPayload['isOpen'] = isScheduleOpen;
        directPayload['manuallyOpened'] = false;
        directPayload['manuallyClosed'] = false;
        directPayload['statusReason'] = isScheduleOpen
            ? 'Opened (Schedule Active)'
            : 'Closed (Schedule Active)';
        directPayload['lastStatusUpdate'] = FieldValue.serverTimestamp();
      }
    }

    await branchRef.set(directPayload, SetOptions(merge: true));

    try {
      await branchRef.collection('changeLogs').add({
        'description': description,
        'user': actorName ?? 'Staff',
        'usedBy': actorName ?? 'Staff',
        'timestamp': FieldValue.serverTimestamp(),
        'updates': updates,
        'isOpen': directPayload['isOpen'] ?? (docData['isOpen'] == true),
        'isScheduledOpen': isScheduleOpen,
      });
    } catch (_) {}

    return <String, dynamic>{
      'branchId': branchId,
      'updated': true,
      'isOpen': directPayload['isOpen'] ?? (docData['isOpen'] == true),
      'isScheduledOpen': isScheduleOpen,
    };
  }
}
