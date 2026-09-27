import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

class RiderAssignmentConfig {
  final int maxTriedRiders;
  final int assignmentTimeoutSeconds;
  final bool useRafeeqPrimary;
  final bool autoAssignEnabled;
  final String triggerPoint; // 'on_accept' or 'on_prepared'
  final bool fallbackToManual;

  RiderAssignmentConfig({
    required this.maxTriedRiders,
    required this.assignmentTimeoutSeconds,
    required this.useRafeeqPrimary,
    this.autoAssignEnabled = true,
    this.triggerPoint = 'on_accept',
    this.fallbackToManual = true,
  });

  factory RiderAssignmentConfig.fromJson(Map<String, dynamic> json) {
    return RiderAssignmentConfig(
      maxTriedRiders: (json['maxTriedRiders'] as num? ??
              json['maxRiders'] as num? ??
              json['maxAttempts'] as num? ??
              json['max_tried_riders'] as num?)
          ?.toInt() ??
          5,
      assignmentTimeoutSeconds: (json['assignmentTimeoutSeconds'] as num? ??
              json['timeoutSeconds'] as num? ??
              json['timeout'] as num? ??
              json['assignment_timeout_seconds'] as num?)
          ?.toInt() ??
          45,
      useRafeeqPrimary: json['useRafeeqPrimary'] == true ||
          json['use_rafeeq_primary'] == true,
      autoAssignEnabled: json['autoAssignEnabled'] != false &&
          json['auto_assign_enabled'] != false,
      triggerPoint:
          (json['triggerPoint'] ?? json['trigger_point'] ?? '')
                  .toString()
                  .trim()
                  .isNotEmpty
              ? (json['triggerPoint'] ?? json['trigger_point'])
                  .toString()
                  .trim()
              : 'on_accept',
      fallbackToManual: json['fallbackToManual'] != false &&
          json['fallback_to_manual'] != false,
    );
  }

  Map<String, dynamic> toJson({String? branchId}) {
    final cleanBranchId = branchId?.trim();
    return {
      if (cleanBranchId != null && cleanBranchId.isNotEmpty) 'branchId': cleanBranchId,
      if (cleanBranchId != null && cleanBranchId.isNotEmpty) 'branchIds': [cleanBranchId],
      'maxTriedRiders': maxTriedRiders,
      'maxRiders': maxTriedRiders,
      'maxAttempts': maxTriedRiders,
      'max_tried_riders': maxTriedRiders,
      'assignmentTimeoutSeconds': assignmentTimeoutSeconds,
      'timeoutSeconds': assignmentTimeoutSeconds,
      'timeout': assignmentTimeoutSeconds,
      'assignment_timeout_seconds': assignmentTimeoutSeconds,
      'useRafeeqPrimary': useRafeeqPrimary,
      'use_rafeeq_primary': useRafeeqPrimary,
      'autoAssignEnabled': autoAssignEnabled,
      'auto_assign_enabled': autoAssignEnabled,
      'triggerPoint': triggerPoint,
      'trigger_point': triggerPoint,
      'fallbackToManual': fallbackToManual,
      'fallback_to_manual': fallbackToManual,
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  factory RiderAssignmentConfig.defaultConfig() {
    return RiderAssignmentConfig(
      maxTriedRiders: 5,
      assignmentTimeoutSeconds: 45,
      useRafeeqPrimary: false,
      autoAssignEnabled: true,
      triggerPoint: 'on_accept',
      fallbackToManual: true,
    );
  }
}

class RiderAssignmentConfigService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  static const String _globalDocPath = 'config/rider_assignment_settings';

  String _getBranchDocPath(String branchId) =>
      'config/rider_assignment_settings_branch_$branchId';

  Future<RiderAssignmentConfig> getConfig({String? branchId}) async {
    try {
      final cleanBranchId = branchId?.trim();
      if (cleanBranchId != null && cleanBranchId.isNotEmpty) {
        // 1. Try branch specific doc
        final branchDoc = await _db.doc(_getBranchDocPath(cleanBranchId)).get();
        if (branchDoc.exists && branchDoc.data() != null) {
          return RiderAssignmentConfig.fromJson(branchDoc.data()!);
        }

        // 2. Try global doc branchOverrides map
        final globalDoc = await _db.doc(_globalDocPath).get();
        if (globalDoc.exists && globalDoc.data() != null) {
          final data = globalDoc.data()!;
          final overrides = data['branchOverrides'] as Map<String, dynamic>?;
          if (overrides != null && overrides.containsKey(cleanBranchId)) {
            final branchMap = overrides[cleanBranchId] as Map<String, dynamic>;
            return RiderAssignmentConfig.fromJson({
              ...data,
              ...branchMap,
            });
          }
          return RiderAssignmentConfig.fromJson(data);
        }
      } else {
        final doc = await _db.doc(_globalDocPath).get();
        if (doc.exists && doc.data() != null) {
          return RiderAssignmentConfig.fromJson(doc.data()!);
        }
      }
    } catch (e) {
      debugPrint('Error loading RiderAssignmentConfig: $e');
    }
    return RiderAssignmentConfig.defaultConfig();
  }

  Future<void> saveConfig(RiderAssignmentConfig config, {String? branchId}) async {
    try {
      final cleanBranchId = branchId?.trim();
      final data = config.toJson(branchId: cleanBranchId);
      final batch = _db.batch();

      if (cleanBranchId != null && cleanBranchId.isNotEmpty) {
        // Save branch specific override with branchIds (array)
        batch.set(_db.doc(_getBranchDocPath(cleanBranchId)), data, SetOptions(merge: true));
        batch.set(_db.doc('settings/rider_assignment_$cleanBranchId'), data, SetOptions(merge: true));
        batch.set(
          _db.doc(_globalDocPath),
          {
            'branchOverrides': {cleanBranchId: data}
          },
          SetOptions(merge: true),
        );
      } else {
        // Save global defaults across all docs
        batch.set(_db.doc('config/rider_assignment_settings'), data, SetOptions(merge: true));
        batch.set(_db.doc('config/rider_assignment'), data, SetOptions(merge: true));
        batch.set(_db.doc('settings/rider_assignment'), data, SetOptions(merge: true));
        batch.set(_db.doc('settings/rider_assignment_config'), data, SetOptions(merge: true));
      }

      await batch.commit();
    } catch (e) {
      debugPrint('Error saving RiderAssignmentConfig: $e');
      rethrow;
    }
  }

  Future<void> deleteBranchOverride(String branchId) async {
    try {
      final cleanBranchId = branchId.trim();
      if (cleanBranchId.isEmpty) return;

      final batch = _db.batch();
      batch.delete(_db.doc(_getBranchDocPath(cleanBranchId)));
      batch.delete(_db.doc('settings/rider_assignment_$cleanBranchId'));
      batch.set(
        _db.doc(_globalDocPath),
        {
          'branchOverrides': {cleanBranchId: FieldValue.delete()}
        },
        SetOptions(merge: true),
      );
      await batch.commit();
    } catch (e) {
      debugPrint('Error deleting branch override for $branchId: $e');
      rethrow;
    }
  }

  Future<bool> hasBranchOverride(String branchId) async {
    try {
      final cleanBranchId = branchId.trim();
      if (cleanBranchId.isEmpty) return false;

      final doc = await _db.doc(_getBranchDocPath(cleanBranchId)).get();
      if (doc.exists) return true;

      final globalDoc = await _db.doc(_globalDocPath).get();
      if (globalDoc.exists && globalDoc.data() != null) {
        final overrides = globalDoc.data()!['branchOverrides'] as Map<String, dynamic>?;
        return overrides?.containsKey(cleanBranchId) ?? false;
      }
    } catch (e) {
      debugPrint('Error checking branch override: $e');
    }
    return false;
  }

  Stream<RiderAssignmentConfig> streamConfig({String? branchId}) {
    final cleanBranchId = branchId?.trim();
    if (cleanBranchId != null && cleanBranchId.isNotEmpty) {
      return _db.doc(_getBranchDocPath(cleanBranchId)).snapshots().asyncMap((branchSnap) async {
        if (branchSnap.exists && branchSnap.data() != null) {
          return RiderAssignmentConfig.fromJson(branchSnap.data()!);
        }
        // Fallback to global stream
        return getConfig(branchId: cleanBranchId);
      });
    }

    return _db.doc(_globalDocPath).snapshots().map((doc) {
      if (doc.exists && doc.data() != null) {
        return RiderAssignmentConfig.fromJson(doc.data()!);
      }
      return RiderAssignmentConfig.defaultConfig();
    });
  }
}
