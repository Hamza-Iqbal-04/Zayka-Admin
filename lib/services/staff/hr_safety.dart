import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../../Widgets/Permissions.dart';
import '../../Widgets/TimeUtils.dart';
import '../../utils/safe_firestore_value.dart';
import '../core/app_feature_service.dart';
import '../core/feature_access_matrix.dart';

class HrFeatureDisabledException implements Exception {
  final String message;
  final String reason;

  const HrFeatureDisabledException(this.message, {required this.reason});

  @override
  String toString() => message;
}

class HrSafety {
  const HrSafety._();

  static const attendanceUnavailableMessage =
      'Attendance is not available for the current tier or configuration.';
  static const payrollUnavailableMessage =
      'Payroll requires both Payroll and Attendance to be enabled.';

  static DateTime? date(dynamic value) => SafeFirestoreValue.timestamp(value);

  static DateTime dateOrNow(dynamic value) =>
      date(value) ?? TimeUtils.nowQatar();

  static double number(dynamic value, {double fallback = 0}) =>
      SafeFirestoreValue.number(value, fallback: fallback);

  static int integer(dynamic value, {int fallback = 0}) {
    final parsed = number(value, fallback: fallback.toDouble());
    if (!parsed.isFinite) return fallback;
    return parsed.toInt();
  }

  static String text(dynamic value, {String fallback = ''}) =>
      SafeFirestoreValue.text(value, fallback: fallback);

  static List<String> stringList(dynamic value) =>
      SafeFirestoreValue.stringList(value);

  static Map<String, dynamic> map(dynamic value) =>
      SafeFirestoreValue.stringMap(value);

  static String normalizeStatus(dynamic value, {String fallback = ''}) {
    final status = text(value, fallback: fallback)
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-]+'), '_');
    return status.isEmpty ? fallback : status;
  }

  static bool isPayrollLocked(Map<String, dynamic> data) {
    if (data['payrollLocked'] == true) return true;
    final runId = text(data['payrollRunId']).trim();
    final periodKey = text(data['payrollPeriodKey']).trim();
    return runId.isNotEmpty || periodKey.isNotEmpty;
  }

  static bool attendanceOperational(AppFeatureService features) {
    return FeatureAccessMatrix.forTab(AppTab.attendance)
        .allowsOperational(features);
  }

  static bool payrollOperational(AppFeatureService features) {
    return FeatureAccessMatrix.forTab(AppTab.payroll)
        .allowsOperational(features);
  }

  static bool attendanceOperationalRaw(Map<String, dynamic> rawFeatures) {
    return FeatureAccessMatrix.forTab(AppTab.attendance)
        .allowsRawOperational(rawFeatures);
  }

  static bool payrollOperationalRaw(Map<String, dynamic> rawFeatures) {
    return FeatureAccessMatrix.forTab(AppTab.payroll)
        .allowsRawOperational(rawFeatures);
  }

  static Future<void> requireAttendanceEnabled(
    FirebaseFirestore db, {
    String action = 'update attendance',
  }) async {
    final raw = await _loadFeatureConfig(db);
    if (!attendanceOperationalRaw(raw)) {
      throw HrFeatureDisabledException(
        '$attendanceUnavailableMessage Please enable Attendance before you $action.',
        reason: 'attendance_feature_disabled',
      );
    }
  }

  static Future<void> requirePayrollEnabled(
    FirebaseFirestore db, {
    String action = 'update payroll',
  }) async {
    final raw = await _loadFeatureConfig(db);
    if (!payrollOperationalRaw(raw)) {
      throw HrFeatureDisabledException(
        '$payrollUnavailableMessage Please enable Payroll and Attendance before you $action.',
        reason: 'payroll_feature_disabled',
      );
    }
  }

  static Future<Map<String, dynamic>> _loadFeatureConfig(
    FirebaseFirestore db,
  ) async {
    try {
      final snap = await db
          .collection(AppFeatureService.configCollection)
          .doc(AppFeatureService.configDocument)
          .get();
      final data = snap.data();
      if (!snap.exists || data == null) {
        throw const HrFeatureDisabledException(
          'Feature configuration is unavailable. Please refresh and try again.',
          reason: 'feature_config_missing',
        );
      }
      return data;
    } on HrFeatureDisabledException {
      rethrow;
    } catch (e, stack) {
      debugPrint('HR feature config read failed: $e\n$stack');
      throw const HrFeatureDisabledException(
        'Feature configuration could not be verified. Please refresh and try again.',
        reason: 'feature_config_unavailable',
      );
    }
  }
}
