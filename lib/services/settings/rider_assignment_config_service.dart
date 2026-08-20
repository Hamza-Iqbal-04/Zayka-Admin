import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

class RiderAssignmentConfig {
  final int maxTriedRiders;
  final int assignmentTimeoutSeconds;
  final bool useRafeeqPrimary;

  RiderAssignmentConfig({
    required this.maxTriedRiders,
    required this.assignmentTimeoutSeconds,
    required this.useRafeeqPrimary,
  });

  factory RiderAssignmentConfig.fromJson(Map<String, dynamic> json) {
    return RiderAssignmentConfig(
      maxTriedRiders: json['maxTriedRiders'] ?? 5,
      assignmentTimeoutSeconds: json['assignmentTimeoutSeconds'] ?? 30,
      useRafeeqPrimary: json['useRafeeqPrimary'] ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'maxTriedRiders': maxTriedRiders,
      'assignmentTimeoutSeconds': assignmentTimeoutSeconds,
      'useRafeeqPrimary': useRafeeqPrimary,
    };
  }

  factory RiderAssignmentConfig.defaultConfig() {
    return RiderAssignmentConfig(
      maxTriedRiders: 5,
      assignmentTimeoutSeconds: 30,
      useRafeeqPrimary: false,
    );
  }
}

class RiderAssignmentConfigService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  static const String _docPath = 'config/rider_assignment_settings';

  Future<RiderAssignmentConfig> getConfig() async {
    try {
      final doc = await _db.doc(_docPath).get();
      if (doc.exists && doc.data() != null) {
        return RiderAssignmentConfig.fromJson(doc.data()!);
      }
    } catch (e) {
      debugPrint('Error loading RiderAssignmentConfig: $e');
    }
    return RiderAssignmentConfig.defaultConfig();
  }

  Future<void> saveConfig(RiderAssignmentConfig config) async {
    try {
      await _db.doc(_docPath).set(config.toJson(), SetOptions(merge: true));
    } catch (e) {
      debugPrint('Error saving RiderAssignmentConfig: $e');
      rethrow;
    }
  }

  Stream<RiderAssignmentConfig> streamConfig() {
    return _db.doc(_docPath).snapshots().map((doc) {
      if (doc.exists && doc.data() != null) {
        return RiderAssignmentConfig.fromJson(doc.data()!);
      }
      return RiderAssignmentConfig.defaultConfig();
    });
  }
}
