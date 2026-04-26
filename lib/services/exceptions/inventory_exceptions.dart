class InsufficientStockException implements Exception {
  final String message;
  final String? ingredientId;
  final double requested;
  final double available;

  InsufficientStockException(this.message, {this.ingredientId, this.requested = 0, this.available = 0});

  @override
  String toString() => 'InsufficientStockException: $message';
}

class BranchNotSyncedException implements Exception {
  final String message;
  final String branchId;
  final String? ingredientId;

  BranchNotSyncedException(this.message, {required this.branchId, this.ingredientId});

  @override
  String toString() => 'BranchNotSyncedException: $message';
}
