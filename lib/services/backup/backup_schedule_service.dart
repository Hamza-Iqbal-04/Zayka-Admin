// lib/services/backup/backup_schedule_service.dart
//
// Manages automatic scheduled backups using SharedPreferences + periodic check.

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backup_manifest.dart';
import 'backup_service.dart';

/// Possible schedule frequencies.
enum BackupScheduleFrequency {
  disabled,
  daily,
  weekly,
  monthly,
}

extension BackupScheduleFrequencyX on BackupScheduleFrequency {
  String get label {
    switch (this) {
      case BackupScheduleFrequency.disabled:
        return 'Disabled';
      case BackupScheduleFrequency.daily:
        return 'Every day';
      case BackupScheduleFrequency.weekly:
        return 'Every week';
      case BackupScheduleFrequency.monthly:
        return 'Every month';
    }
  }

  String get key {
    switch (this) {
      case BackupScheduleFrequency.disabled:
        return 'disabled';
      case BackupScheduleFrequency.daily:
        return 'daily';
      case BackupScheduleFrequency.weekly:
        return 'weekly';
      case BackupScheduleFrequency.monthly:
        return 'monthly';
    }
  }

  Duration? get interval {
    switch (this) {
      case BackupScheduleFrequency.disabled:
        return null;
      case BackupScheduleFrequency.daily:
        return const Duration(hours: 24);
      case BackupScheduleFrequency.weekly:
        return const Duration(days: 7);
      case BackupScheduleFrequency.monthly:
        return const Duration(days: 30);
    }
  }

  static BackupScheduleFrequency fromKey(String key) {
    return BackupScheduleFrequency.values.firstWhere(
      (f) => f.key == key,
      orElse: () => BackupScheduleFrequency.disabled,
    );
  }
}

const _kFrequencyKey = 'backup_schedule_frequency';
const _kAutoPasswordKey = 'backup_auto_password';
const _kAutoDateRangeKey = 'backup_auto_date_range';
const _kAutoBranchIdKey = 'backup_auto_branch_id';

class BackupScheduleService {
  static Future<BackupScheduleFrequency> loadFrequency() async {
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getString(_kFrequencyKey) ?? 'disabled';
    return BackupScheduleFrequencyX.fromKey(key);
  }

  static Future<void> saveFrequency(BackupScheduleFrequency freq) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kFrequencyKey, freq.key);
  }

  static Future<void> saveAutoConfig({
    required String? password,
    required String dateRangeKey,
    String? branchId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (password != null) {
      await prefs.setString(_kAutoPasswordKey, password);
    } else {
      await prefs.remove(_kAutoPasswordKey);
    }
    await prefs.setString(_kAutoDateRangeKey, dateRangeKey);
    if (branchId != null) {
      await prefs.setString(_kAutoBranchIdKey, branchId);
    } else {
      await prefs.remove(_kAutoBranchIdKey);
    }
  }

  static Future<Map<String, String?>> loadAutoConfig() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      'password': prefs.getString(_kAutoPasswordKey),
      'dateRange': prefs.getString(_kAutoDateRangeKey) ?? 'all',
      'branchId': prefs.getString(_kAutoBranchIdKey),
    };
  }

  /// Check and run backup if due.
  static Future<void> checkAndRunIfDue() async {
    try {
      final freq = await loadFrequency();
      if (freq == BackupScheduleFrequency.disabled) return;

      final lastInfo = await BackupService.lastBackupInfo();
      final lastTime = lastInfo?['time'] as DateTime?;
      final interval = freq.interval!;

      final isDue = lastTime == null ||
          DateTime.now().difference(lastTime) >= interval;

      if (!isDue) return;

      debugPrint('[BackupSchedule] Scheduled backup is due — running…');

      final config = await loadAutoConfig();
      final password = config['password'];
      final dateRangeKey = config['dateRange'] ?? 'all';
      final branchId = config['branchId'];

      final dateRange = _dateRangeFromKey(dateRangeKey);
      final service = BackupService();
      await service.createBackup(
        dateRangeConfig: dateRange,
        password: password?.isNotEmpty == true ? password : null,
        branchId: branchId,
      );
      service.dispose();

      debugPrint('[BackupSchedule] Scheduled backup completed.');
    } catch (e) {
      debugPrint('[BackupSchedule] Auto-backup failed: $e');
    }
  }

  static BackupDateRangeConfig _dateRangeFromKey(String key) {
    switch (key) {
      case '30':
        return BackupDateRangeConfig.last30Days();
      case '90':
        return BackupDateRangeConfig.last90Days();
      default:
        return BackupDateRangeConfig.allTime;
    }
  }
}
