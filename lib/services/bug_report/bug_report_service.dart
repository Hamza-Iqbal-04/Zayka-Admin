import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

// Conditional imports for web device info
import 'bug_report_web_stub.dart'
    if (dart.library.js_interop) 'bug_report_web_impl.dart' as web_info;

/// Service for submitting and managing bug reports via Firestore.
class BugReportService {
  static const String _collection = 'bug_reports';
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ── Singleton ──
  static final BugReportService _instance = BugReportService._internal();
  factory BugReportService() => _instance;
  BugReportService._internal();

  /// Submits a new bug report to Firestore.
  ///
  /// Returns the document ID of the created report.
  Future<String> submitReport({
    required String title,
    required String description,
    required String priority,
    required String category,
    String? stepsToReproduce,
    required String reportedBy,
    required String role,
    required List<String> branchIds,
  }) async {
    // Gather device info
    final deviceInfo = _gatherDeviceInfo();
    final appVersion = await _getAppVersion();

    final docRef = await _db.collection(_collection).add({
      'title': title.trim(),
      'description': description.trim(),
      'priority': priority,
      'category': category,
      'stepsToReproduce': stepsToReproduce?.trim() ?? '',
      'reportedBy': reportedBy,
      'role': role,
      'branchIds': branchIds,
      'deviceInfo': deviceInfo,
      'appVersion': appVersion,
      'timestamp': FieldValue.serverTimestamp(),
      'status': 'open',
    });

    debugPrint('🐛 Bug report submitted: ${docRef.id}');
    return docRef.id;
  }

  /// Gathers browser/device information for diagnostics.
  Map<String, dynamic> _gatherDeviceInfo() {
    final info = <String, dynamic>{
      'platform': defaultTargetPlatform.toString(),
      'isWeb': kIsWeb,
    };

    if (kIsWeb) {
      try {
        final webData = web_info.getWebDeviceInfo();
        info.addAll(webData);
      } catch (e) {
        debugPrint('⚠️ Error gathering web device info: $e');
      }
    }

    return info;
  }

  /// Gets the app version from pubspec.
  Future<String> _getAppVersion() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      return '${packageInfo.version}+${packageInfo.buildNumber}';
    } catch (e) {
      return 'unknown';
    }
  }

  /// Fetches all bug reports (for admin review).
  Stream<QuerySnapshot> getReportsStream({String? statusFilter}) {
    Query query = _db
        .collection(_collection)
        .orderBy('timestamp', descending: true)
        .limit(100);

    if (statusFilter != null && statusFilter.isNotEmpty) {
      query = query.where('status', isEqualTo: statusFilter);
    }

    return query.snapshots();
  }

  /// Updates the status of a bug report.
  Future<void> updateReportStatus(String reportId, String newStatus) async {
    await _db.collection(_collection).doc(reportId).update({
      'status': newStatus,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }
}
