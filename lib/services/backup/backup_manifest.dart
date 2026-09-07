// lib/services/backup/backup_manifest.dart
// Metadata that identifies and validates a .zayka_backup file.

class BackupManifest {
  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final String appVersion;
  final DateTime createdAt;

  /// Firestore project ID — used to prevent cross-tenant restores.
  final String projectId;

  final int totalDocuments;
  final int totalCollections;

  /// Branch scope of the backup (null or 'all' = full network).
  final String? branchId;
  final String? branchName;

  /// The date range used when filtering orders.
  final DateTime? ordersFrom;
  final DateTime? ordersTo;

  /// True when the file body is AES-256-CBC encrypted.
  final bool isEncrypted;

  const BackupManifest({
    required this.schemaVersion,
    required this.appVersion,
    required this.createdAt,
    required this.projectId,
    required this.totalDocuments,
    required this.totalCollections,
    required this.isEncrypted,
    this.branchId,
    this.branchName,
    this.ordersFrom,
    this.ordersTo,
  });

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'appVersion': appVersion,
        'createdAt': createdAt.toIso8601String(),
        'projectId': projectId,
        'totalDocuments': totalDocuments,
        'totalCollections': totalCollections,
        'isEncrypted': isEncrypted,
        if (branchId != null) 'branchId': branchId,
        if (branchName != null) 'branchName': branchName,
        if (ordersFrom != null) 'ordersFrom': ordersFrom!.toIso8601String(),
        if (ordersTo != null) 'ordersTo': ordersTo!.toIso8601String(),
      };

  factory BackupManifest.fromJson(Map<String, dynamic> json) => BackupManifest(
        schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
        appVersion: json['appVersion'] as String? ?? '',
        createdAt: DateTime.parse(json['createdAt'] as String),
        projectId: json['projectId'] as String? ?? '',
        totalDocuments: (json['totalDocuments'] as num?)?.toInt() ?? 0,
        totalCollections: (json['totalCollections'] as num?)?.toInt() ?? 0,
        isEncrypted: json['isEncrypted'] as bool? ?? false,
        branchId: json['branchId'] as String?,
        branchName: json['branchName'] as String?,
        ordersFrom: json['ordersFrom'] != null
            ? DateTime.tryParse(json['ordersFrom'] as String)
            : null,
        ordersTo: json['ordersTo'] != null
            ? DateTime.tryParse(json['ordersTo'] as String)
            : null,
      );
}

/// Immutable value returned by BackupService.createBackup().
class BackupResult {
  final bool success;
  final String? filePath;
  final int docCount;
  final int collectionCount;
  final String? error;

  const BackupResult.success({
    required this.filePath,
    required this.docCount,
    required this.collectionCount,
  })  : success = true,
        error = null;

  const BackupResult.failure(this.error)
      : success = false,
        filePath = null,
        docCount = 0,
        collectionCount = 0;
}

/// Immutable progress event streamed during backup / restore.
class BackupProgress {
  final String currentCollection;
  final int documentsProcessed;
  final int totalEstimated;
  final String phase; // 'reading' | 'writing' | 'encrypting' | 'saving'

  const BackupProgress({
    required this.currentCollection,
    required this.documentsProcessed,
    required this.totalEstimated,
    required this.phase,
  });

  double get fraction =>
      totalEstimated > 0 ? (documentsProcessed / totalEstimated).clamp(0, 1) : 0;
}

/// Config for date-range filtering of high-volume collections (orders).
class BackupDateRangeConfig {
  /// null = include everything.
  final DateTime? from;
  final DateTime? to;

  const BackupDateRangeConfig({this.from, this.to});

  static BackupDateRangeConfig last30Days() {
    final now = DateTime.now();
    return BackupDateRangeConfig(from: now.subtract(const Duration(days: 30)));
  }

  static BackupDateRangeConfig last90Days() {
    final now = DateTime.now();
    return BackupDateRangeConfig(from: now.subtract(const Duration(days: 90)));
  }

  static const BackupDateRangeConfig allTime = BackupDateRangeConfig();
}
