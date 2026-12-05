import 'dart:typed_data';

enum BulkImportEntityType {
  ingredients,
  recipes,
  menuItems,
  staff,
}

extension BulkImportEntityTypeExtension on BulkImportEntityType {
  String get displayName {
    switch (this) {
      case BulkImportEntityType.ingredients:
        return 'Ingredients';
      case BulkImportEntityType.recipes:
        return 'Recipes';
      case BulkImportEntityType.menuItems:
        return 'Menu Items';
      case BulkImportEntityType.staff:
        return 'Staff / Employees';
    }
  }
}

enum BulkImportIssueSeverity {
  info,
  warning,
  error,
}

class BulkImportIssue {
  final int rowNumber;
  final String field;
  final String message;
  final BulkImportIssueSeverity severity;
  final String? suggestedFix;

  const BulkImportIssue({
    required this.rowNumber,
    required this.field,
    required this.message,
    required this.severity,
    this.suggestedFix,
  });

  bool get isError => severity == BulkImportIssueSeverity.error;
  bool get isWarning => severity == BulkImportIssueSeverity.warning;
}

class BulkImportPickedImage {
  final String fileName;
  final String cleanName;
  final Uint8List bytes;

  const BulkImportPickedImage({
    required this.fileName,
    required this.cleanName,
    required this.bytes,
  });
}

class BulkImportRowResult {
  final int rowNumber;
  final BulkImportEntityType entityType;
  final String action; // 'create', 'update', 'skip', 'blocked'
  final String displayName;
  final String? existingId;
  final List<BulkImportIssue> issues;
  final String? pendingImageFileName;
  final Uint8List? pendingImageBytes;
  final Object? draft;

  const BulkImportRowResult({
    required this.rowNumber,
    required this.entityType,
    required this.action,
    required this.displayName,
    this.existingId,
    required this.issues,
    this.pendingImageFileName,
    this.pendingImageBytes,
    this.draft,
  });

  bool get hasBlockingErrors => issues.any((issue) => issue.isError);
  bool get hasWarnings => issues.any((issue) => issue.isWarning);
  bool get canCommit => !hasBlockingErrors && draft != null;

  BulkImportRowResult copyWith({
    String? action,
    List<BulkImportIssue>? issues,
    String? pendingImageFileName,
    Uint8List? pendingImageBytes,
    Object? draft,
  }) {
    return BulkImportRowResult(
      rowNumber: rowNumber,
      entityType: entityType,
      action: action ?? this.action,
      displayName: displayName,
      existingId: existingId,
      issues: issues ?? this.issues,
      pendingImageFileName: pendingImageFileName ?? this.pendingImageFileName,
      pendingImageBytes: pendingImageBytes ?? this.pendingImageBytes,
      draft: draft ?? this.draft,
    );
  }
}

class BulkImportEntityPreview {
  final BulkImportEntityType entityType;
  final int totalRows;
  final List<BulkImportRowResult> rows;

  const BulkImportEntityPreview({
    required this.entityType,
    required this.totalRows,
    required this.rows,
  });

  Iterable<BulkImportIssue> get issues => rows.expand((row) => row.issues);
  int get validRows => rows.where((row) => row.canCommit).length;
  int get errorRows => rows.where((row) => row.hasBlockingErrors).length;
  int get warningRows => rows.where((row) => row.hasWarnings).length;
  int get createCount => rows.where((row) => row.canCommit && row.action == 'create').length;
  int get updateCount => rows.where((row) => row.canCommit && row.action == 'update').length;
  bool get canCommit => errorRows == 0 && validRows > 0;
  bool get canCommitAny => validRows > 0;
}

class BulkImportSessionPreview {
  final String sessionId;
  final List<String> branchIds;
  final String fileName;
  final Map<BulkImportEntityType, BulkImportEntityPreview> entityPreviews;
  final List<BulkImportPickedImage> uploadedImages;

  const BulkImportSessionPreview({
    required this.sessionId,
    required this.branchIds,
    required this.fileName,
    required this.entityPreviews,
    this.uploadedImages = const [],
  });

  bool get canCommit =>
      entityPreviews.values.any((e) => e.validRows > 0) &&
      !entityPreviews.values.any((e) => e.errorRows > 0);

  bool get canCommitAny =>
      entityPreviews.values.any((e) => e.validRows > 0);

  bool get hasErrors => totalErrorRows > 0;

  int get totalValidRows =>
      entityPreviews.values.fold(0, (sum, e) => sum + e.validRows);
  int get totalCreateRows =>
      entityPreviews.values.fold(0, (sum, e) => sum + e.createCount);
  int get totalUpdateRows =>
      entityPreviews.values.fold(0, (sum, e) => sum + e.updateCount);
  int get totalErrorRows =>
      entityPreviews.values.fold(0, (sum, e) => sum + e.errorRows);
  int get totalWarningRows =>
      entityPreviews.values.fold(0, (sum, e) => sum + e.warningRows);
}

class BulkImportCommitResult {
  final String sessionId;
  final int staffCreated;
  final int staffUpdated;
  final int ingredientsCreated;
  final int ingredientsUpdated;
  final int recipesCreated;
  final int recipesUpdated;
  final int menuItemsCreated;
  final int menuItemsUpdated;
  final int categoriesCreated;
  final int imagesUploaded;
  final int stockMovementsCreated;
  final int totalSkipped;
  final int totalFailed;
  final List<String> warnings;

  const BulkImportCommitResult({
    required this.sessionId,
    this.staffCreated = 0,
    this.staffUpdated = 0,
    required this.ingredientsCreated,
    required this.ingredientsUpdated,
    required this.recipesCreated,
    required this.recipesUpdated,
    required this.menuItemsCreated,
    required this.menuItemsUpdated,
    required this.categoriesCreated,
    required this.imagesUploaded,
    this.stockMovementsCreated = 0,
    required this.totalSkipped,
    required this.totalFailed,
    this.warnings = const [],
  });
}
