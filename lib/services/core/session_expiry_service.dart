import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// Reason a staff session ended or was rejected during validation.
enum SessionExpiryReason {
  none,
  manualLogout,
  operatingDayEnded,
  maxLifetimeExceeded,
  accountMismatch,
  clockTampered,
}

extension SessionExpiryReasonMessage on SessionExpiryReason {
  String? get userNotice {
    switch (this) {
      case SessionExpiryReason.none:
      case SessionExpiryReason.manualLogout:
        return null;
      case SessionExpiryReason.operatingDayEnded:
        return 'A new operating day has started. Please sign in again to continue.';
      case SessionExpiryReason.maxLifetimeExceeded:
        return 'Your daily session has expired for security. Please sign in again.';
      case SessionExpiryReason.accountMismatch:
        return 'Session changed accounts. Please sign in again.';
      case SessionExpiryReason.clockTampered:
        return 'Device clock changed unexpectedly. Please sign in again to verify your session.';
    }
  }
}

class SessionValidationResult {
  final bool isValid;
  final SessionExpiryReason reason;
  final bool needsLegacyMigration;

  const SessionValidationResult({
    required this.isValid,
    this.reason = SessionExpiryReason.none,
    this.needsLegacyMigration = false,
  });

  static const SessionValidationResult valid =
      SessionValidationResult(isValid: true);
}

class _OpenWindow {
  final tz.TZDateTime start;
  final tz.TZDateTime end;

  const _OpenWindow(this.start, this.end);
}

/// Pure, deterministic operating-day session policy.
///
/// Industry-standard rules for restaurants & QSRs:
/// - **Never** logs staff out the moment the restaurant closes (manual OR scheduled).
/// - Grants a generous post-close grace window (2h–6h, capped at 1h before next open)
///   so closing cashiers can finish checkout, settle tables, run Z-reports, and count cash.
/// - Handles split lunch/dinner shifts (breaks < 3h stay in the same operating day).
/// - Handles overnight shifts (e.g., 12:00 → 02:00 belongs to one operating day).
/// - Handles 24/7 operations, holiday closures, and branches with no schedule configured
///   via a predictable 04:00 AM branch-local cutoff.
/// - Enforces a hard 24h maximum session lifetime and detects clock rollbacks.
class SessionExpiryPolicy {
  static const Duration minPostCloseGrace = Duration(hours: 2);
  static const Duration maxPostCloseGrace = Duration(hours: 6);
  static const Duration preOpenBuffer = Duration(hours: 1);
  static const Duration minOperatingDayBreak = Duration(hours: 3);
  static const Duration minSessionAfterLogin = Duration(hours: 4);
  static const Duration maxSessionLifetime = Duration(hours: 24);
  static const Duration clockSkewTolerance = Duration(minutes: 15);
  static const int fallbackCutoffHour = 4;

  static tz.Location _safeLocation(String? tzName) {
    tz_data.initializeTimeZones();
    final trimmed = (tzName ?? '').trim();
    if (trimmed.isNotEmpty) {
      try {
        return tz.getLocation(trimmed);
      } catch (_) {}
    }
    try {
      return tz.getLocation('Asia/Qatar');
    } catch (_) {
      return tz.getLocation('UTC');
    }
  }

  /// Computes the next operating-day session expiry timestamp strictly after
  /// [loginTime] (respecting [minSessionAfterLogin] and [maxSessionLifetime]).
  static DateTime computeNextSessionExpiry({
    required DateTime loginTime,
    Map<String, dynamic>? workingHours,
    List<dynamic>? holidayClosures,
    String timeZoneName = 'Asia/Qatar',
  }) {
    final location = _safeLocation(timeZoneName);
    final loginLocal = tz.TZDateTime.from(loginTime.toUtc(), location);
    final minExpiry = loginLocal.add(minSessionAfterLogin);
    final hardCap = loginLocal.add(maxSessionLifetime);

    final hasSchedule = workingHours != null && workingHours.isNotEmpty;
    if (hasSchedule) {
      final windows = _buildMergedWindows(
        anchor: loginLocal,
        location: location,
        workingHours: workingHours,
        holidayClosures: holidayClosures ?? const [],
      );

      for (var i = 0; i < windows.length; i++) {
        final window = windows[i];
        // Continuous 24/7 operation (merged window >= 48h) has no real nightly close;
        // fall through to the predictable 04:00 AM branch-local cutoff.
        if (window.end.difference(window.start) >= const Duration(hours: 48)) {
          break;
        }
        final currentClose = window.end;
        final tz.TZDateTime? nextOpen =
            (i + 1 < windows.length) ? windows[i + 1].start : null;

        // If there is another shift soon (< 3h), it's a split-shift break
        // (e.g., lunch -> dinner) within the SAME operating day — skip it.
        if (nextOpen != null &&
            nextOpen.difference(currentClose) < minOperatingDayBreak) {
          continue;
        }

        final minGraceCutoff = currentClose.add(minPostCloseGrace);
        final maxGraceCutoff = currentClose.add(maxPostCloseGrace);
        tz.TZDateTime candidate;

        if (nextOpen != null) {
          final targetBeforeOpen = nextOpen.subtract(preOpenBuffer);
          if (targetBeforeOpen.isBefore(minGraceCutoff)) {
            candidate = minGraceCutoff;
          } else if (targetBeforeOpen.isAfter(maxGraceCutoff)) {
            candidate = maxGraceCutoff;
          } else {
            candidate = targetBeforeOpen;
          }
          // Never push the cutoff past next opening itself if a gap was short
          if (candidate.isAfter(nextOpen)) {
            candidate = nextOpen.subtract(const Duration(minutes: 15));
          }
        } else {
          // Multi-day closure ahead: grant full post-close grace window
          candidate = maxGraceCutoff;
        }

        if (!candidate.isBefore(minExpiry)) {
          return (candidate.isAfter(hardCap) ? hardCap : candidate).toUtc();
        }
      }
    }

    // Fallback: next 04:00 AM in branch timezone strictly >= minExpiry
    final fallback = _nextFallbackCutoff(
      minExpiry: minExpiry,
      location: location,
    );
    return (fallback.isAfter(hardCap) ? hardCap : fallback).toUtc();
  }

  /// Evaluates whether a persisted session is still valid at [now].
  static SessionValidationResult evaluateSession({
    required String currentUid,
    required String? storedUid,
    required DateTime? startedAt,
    required DateTime? expiresAt,
    required DateTime? lastActivityAt,
    required DateTime now,
  }) {
    final cleanUid = currentUid.trim();
    if (cleanUid.isEmpty) {
      return const SessionValidationResult(
        isValid: false,
        reason: SessionExpiryReason.accountMismatch,
      );
    }

    // Account mismatch (e.g., stale prefs from another user on same browser)
    if (storedUid != null && storedUid.trim().isNotEmpty && storedUid.trim() != cleanUid) {
      return const SessionValidationResult(
        isValid: false,
        reason: SessionExpiryReason.accountMismatch,
      );
    }

    // Legacy session migration (users who logged in before operating-day expiry shipped)
    if (startedAt == null || expiresAt == null) {
      if (lastActivityAt != null) {
        final legacyAge = now.difference(lastActivityAt);
        if (legacyAge.isNegative && legacyAge.abs() > clockSkewTolerance) {
          return const SessionValidationResult(
            isValid: false,
            reason: SessionExpiryReason.clockTampered,
          );
        }
        if (legacyAge >= maxSessionLifetime) {
          return const SessionValidationResult(
            isValid: false,
            reason: SessionExpiryReason.operatingDayEnded,
          );
        }
      }
      return const SessionValidationResult(
        isValid: true,
        needsLegacyMigration: true,
      );
    }

    final nowUtc = now.toUtc();
    final startUtc = startedAt.toUtc();
    final expUtc = expiresAt.toUtc();

    // Detect significant backward clock tampering
    if (nowUtc.isBefore(startUtc.subtract(clockSkewTolerance))) {
      return const SessionValidationResult(
        isValid: false,
        reason: SessionExpiryReason.clockTampered,
      );
    }

    // Hard 24h ceiling regardless of schedule edits or timezone changes
    if (nowUtc.difference(startUtc) >= maxSessionLifetime) {
      return const SessionValidationResult(
        isValid: false,
        reason: SessionExpiryReason.maxLifetimeExceeded,
      );
    }

    // Operating-day boundary reached
    if (!nowUtc.isBefore(expUtc)) {
      return const SessionValidationResult(
        isValid: false,
        reason: SessionExpiryReason.operatingDayEnded,
      );
    }

    return SessionValidationResult.valid;
  }

  static tz.TZDateTime _nextFallbackCutoff({
    required tz.TZDateTime minExpiry,
    required tz.Location location,
  }) {
    var candidate = tz.TZDateTime(
      location,
      minExpiry.year,
      minExpiry.month,
      minExpiry.day,
      fallbackCutoffHour,
      0,
    );
    if (candidate.isBefore(minExpiry)) {
      candidate = tz.TZDateTime(
        location,
        minExpiry.year,
        minExpiry.month,
        minExpiry.day + 1,
        fallbackCutoffHour,
        0,
      );
    }
    return candidate;
  }

  static List<_OpenWindow> _buildMergedWindows({
    required tz.TZDateTime anchor,
    required tz.Location location,
    required Map<String, dynamic> workingHours,
    required List<dynamic> holidayClosures,
  }) {
    const days = {
      1: 'monday',
      2: 'tuesday',
      3: 'wednesday',
      4: 'thursday',
      5: 'friday',
      6: 'saturday',
      7: 'sunday',
    };

    final rawWindows = <_OpenWindow>[];
    for (var dayOffset = -1; dayOffset <= 5; dayOffset++) {
      final date = tz.TZDateTime(
        location,
        anchor.year,
        anchor.month,
        anchor.day + dayOffset,
      );
      final dayKey = _isoDateKey(date);
      final holidayWindows = _holidayWindowsForDay(
        date: date,
        dayKey: dayKey,
        location: location,
        holidayClosures: holidayClosures,
      );

      if (holidayWindows != null) {
        rawWindows.addAll(holidayWindows);
        continue;
      }

      final dayName = days[date.weekday] ?? 'monday';
      final dayData = workingHours[dayName];
      if (dayData is! Map || dayData['isOpen'] != true) continue;
      final rawSlots = dayData['slots'];
      if (rawSlots is! List) continue;
      for (final rawSlot in rawSlots) {
        if (rawSlot is! Map) continue;
        final w = _slotToWindow(date, location, rawSlot);
        if (w != null) rawWindows.add(w);
      }
    }

    if (rawWindows.isEmpty) return const [];
    rawWindows.sort((a, b) => a.start.compareTo(b.start));

    final merged = <_OpenWindow>[rawWindows.first];
    for (var i = 1; i < rawWindows.length; i++) {
      final last = merged.last;
      final curr = rawWindows[i];
      if (!curr.start.isAfter(last.end)) {
        if (curr.end.isAfter(last.end)) {
          merged[merged.length - 1] = _OpenWindow(last.start, curr.end);
        }
      } else {
        merged.add(curr);
      }
    }
    return merged;
  }

  /// Returns:
  /// - `null` if no holiday applies to [dayKey] (use regular workingHours),
  /// - `[]` if holiday fully closes the day,
  /// - non-empty list if holiday specifies custom slots or open-all-day.
  static List<_OpenWindow>? _holidayWindowsForDay({
    required tz.TZDateTime date,
    required String dayKey,
    required tz.Location location,
    required List<dynamic> holidayClosures,
  }) {
    if (holidayClosures.isEmpty) return null;
    final active = <Map<String, dynamic>>[];
    for (final raw in holidayClosures) {
      if (raw is! Map) continue;
      final h = Map<String, dynamic>.from(raw);
      final start = _parseHolidayDay(h['date'] ?? h['startDate'], location);
      final end = _parseHolidayDay(
            h['endDate'] ?? h['untilDate'] ?? h['date'] ?? h['startDate'],
            location,
          ) ??
          start;
      if (start == null || end == null) continue;
      if (dayKey.compareTo(_isoDateKey(start)) >= 0 &&
          dayKey.compareTo(_isoDateKey(end)) <= 0) {
        active.add(h);
      }
    }
    if (active.isEmpty) return null;

    final hasClosed = active.any((h) {
      final type = _normalizeHolidayType(h['type']);
      final hasSlots =
          (h['slots'] is List && (h['slots'] as List).isNotEmpty) ||
              (h['open'] != null && h['close'] != null);
      final isSpecialOpen = h['forceOpen'] == true ||
          (type == 'special_event' && h['isOpenAllDay'] == true);
      return h['forceClosed'] == true ||
          type == 'fully_closed' ||
          (!hasSlots && !isSpecialOpen && type == 'custom');
    });
    if (hasClosed) return const [];

    final customSlots = <_OpenWindow>[];
    for (final h in active) {
      if (h['slots'] is List) {
        for (final s in (h['slots'] as List)) {
          if (s is Map) {
            final w = _slotToWindow(date, location, s);
            if (w != null) customSlots.add(w);
          }
        }
      } else if (h['open'] != null && h['close'] != null) {
        final w = _slotToWindow(date, location, h);
        if (w != null) customSlots.add(w);
      }
    }
    if (customSlots.isNotEmpty) return customSlots;

    final hasForceOpen = active.any((h) {
      final type = _normalizeHolidayType(h['type']);
      return h['forceOpen'] == true ||
          (type == 'special_event' && h['isOpenAllDay'] == true);
    });
    if (hasForceOpen) {
      final start =
          tz.TZDateTime(location, date.year, date.month, date.day, 0, 0);
      final end =
          tz.TZDateTime(location, date.year, date.month, date.day + 1, 0, 0);
      return [_OpenWindow(start, end)];
    }
    return null;
  }

  static _OpenWindow? _slotToWindow(
    tz.TZDateTime date,
    tz.Location location,
    Map<dynamic, dynamic> slot,
  ) {
    final openStr = (slot['open'] ?? slot['startTime'])?.toString();
    final closeStr = (slot['close'] ?? slot['endTime'])?.toString();
    if (openStr == null || closeStr == null) return null;

    final openParts = openStr.split(':');
    final closeParts = closeStr.split(':');
    if (openParts.length != 2 || closeParts.length != 2) return null;

    final oh = int.tryParse(openParts[0].trim());
    final om = int.tryParse(openParts[1].trim());
    final ch = int.tryParse(closeParts[0].trim());
    final cm = int.tryParse(closeParts[1].trim());
    if (oh == null || om == null || ch == null || cm == null) return null;
    if (oh < 0 || oh > 23 || om < 0 || om > 59) return null;
    if (ch < 0 || ch > 23 || cm < 0 || cm > 59) return null;

    final start = tz.TZDateTime(location, date.year, date.month, date.day, oh, om);
    var end = tz.TZDateTime(location, date.year, date.month, date.day, ch, cm);
    if (!end.isAfter(start)) {
      end = end.add(const Duration(days: 1));
    }
    return _OpenWindow(start, end);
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
}
