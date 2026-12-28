// lib/Widgets/TimeUtils.dart
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest.dart' as tz_data;

class TimeUtils {
  static const String _defaultQatarLocation = 'Asia/Qatar';
  static String _activeTimeZoneLocation = _defaultQatarLocation;
  static bool _isInitialized = false;

  /// Ensures timezones are loaded. Call this in main.dart
  static void initialize([String? initialLocation]) {
    if (initialLocation != null && initialLocation.trim().isNotEmpty) {
      _activeTimeZoneLocation = initialLocation.trim();
    }
    if (!_isInitialized) {
      tz_data.initializeTimeZones();
      _isInitialized = true;
    }
  }

  /// Sets the dynamic timezone location (e.g., 'Asia/Qatar', 'Asia/Riyadh').
  static void setTimeZoneLocation(String location) {
    if (location.trim().isEmpty) return;
    _activeTimeZoneLocation = location.trim();
  }

  /// Gets the currently configured timezone location string.
  static String get timeZoneLocation => _activeTimeZoneLocation;

  static tz.Location _getEffectiveLocation() {
    if (!_isInitialized) initialize();
    try {
      return tz.getLocation(_activeTimeZoneLocation);
    } catch (_) {
      return tz.getLocation(_defaultQatarLocation);
    }
  }

  /// Gets current time in configured restaurant timezone
  static tz.TZDateTime nowQatar() {
    return tz.TZDateTime.now(_getEffectiveLocation());
  }

  /// Canonical restaurant operating-day cutoff hour (6:00 AM Restaurant Time).
  /// Matches `functions/analytics/dashboardLedger.js` and `dashboardSummary.js`.
  static const int operatingDayCutoffHour = 6;

  /// Calculates the start of the current "Business Day" (6:00 AM Restaurant Time).
  /// If now is 2 AM, it returns 6 AM of the *previous* day.
  static DateTime getBusinessStartDateTime() {
    return operatingDayStart(nowQatar());
  }

  /// Start of the operating day (6:00 AM Restaurant Time) containing [date].
  /// If [date] is before 6:00 AM in the restaurant timezone, returns 6:00 AM of the previous day.
  static DateTime operatingDayStart([DateTime? date]) {
    final location = _getEffectiveLocation();
    final tzDate = date == null
        ? tz.TZDateTime.now(location)
        : tz.TZDateTime.from(date, location);
    final effectiveDate = tzDate.hour < operatingDayCutoffHour
        ? tzDate.subtract(const Duration(days: 1))
        : tzDate;
    return tz.TZDateTime(
      location,
      effectiveDate.year,
      effectiveDate.month,
      effectiveDate.day,
      operatingDayCutoffHour,
      0,
      0,
    );
  }

  /// Start of the operating day for a selected calendar date `[year, month, day]` (6:00 AM Restaurant Time).
  static DateTime operatingDayStartForCalendarDate(DateTime date) {
    final location = _getEffectiveLocation();
    final tzDate = tz.TZDateTime.from(date, location);
    return tz.TZDateTime(
      location,
      tzDate.year,
      tzDate.month,
      tzDate.day,
      operatingDayCutoffHour,
      0,
      0,
    );
  }

  /// Exclusive end of the operating day for a selected calendar date (next day 6:00 AM Restaurant Time).
  static DateTime operatingDayEndExclusiveForCalendarDate(DateTime date) {
    return operatingDayStartForCalendarDate(date).add(const Duration(days: 1));
  }

  /// Inclusive end of the operating day for a selected calendar date (next day 05:59:59.999 Restaurant Time).
  static DateTime operatingDayEndInclusiveForCalendarDate(DateTime date) {
    return operatingDayEndExclusiveForCalendarDate(date)
        .subtract(const Duration(milliseconds: 1));
  }

  static Timestamp getBusinessStartTimestamp() {
    return Timestamp.fromDate(getBusinessStartDateTime());
  }

  /// Calculates the end of the "Business Day" (Tomorrow 6:00 AM)
  static DateTime getBusinessEndDateTime() {
    return getBusinessStartDateTime().add(const Duration(hours: 24));
  }

  static Timestamp getBusinessEndTimestamp() {
    return Timestamp.fromDate(getBusinessEndDateTime());
  }

  /// Start of the restaurant calendar day in configured timezone.
  static DateTime restaurantDateTime(
    int year, [
    int month = 1,
    int day = 1,
    int hour = 0,
    int minute = 0,
    int second = 0,
    int millisecond = 0,
  ]) {
    final location = _getEffectiveLocation();
    return tz.TZDateTime(
      location,
      year,
      month,
      day,
      hour,
      minute,
      second,
      millisecond,
    );
  }

  /// Start of the restaurant calendar day in configured timezone.
  static DateTime startOfRestaurantDay([DateTime? date]) {
    final location = _getEffectiveLocation();
    final tzDate = date == null
        ? tz.TZDateTime.now(location)
        : tz.TZDateTime.from(date, location);
    return tz.TZDateTime(
      location,
      tzDate.year,
      tzDate.month,
      tzDate.day,
    );
  }

  /// End of the restaurant calendar day in configured timezone.
  static DateTime endOfRestaurantDay([DateTime? date]) {
    return startOfRestaurantDay(date)
        .add(const Duration(days: 1))
        .subtract(const Duration(milliseconds: 1));
  }

  /// Converts any Date (Server/Device) to configured restaurant time for display
  static DateTime getRestaurantTime(DateTime date) {
    return tz.TZDateTime.from(date, _getEffectiveLocation());
  }
}
