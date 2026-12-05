import 'package:cloud_firestore/cloud_firestore.dart';

/// Reusable cursor-based pagination helper to prevent unbounded reads and memory bloat.
class PaginatedQuery<T> {
  final Query<Map<String, dynamic>> _baseQuery;
  final T Function(Map<String, dynamic> data, String docId) _fromMap;
  final int pageSize;

  DocumentSnapshot? _lastDoc;
  bool _hasMore = true;
  bool _isLoading = false;

  PaginatedQuery({
    required Query<Map<String, dynamic>> query,
    required T Function(Map<String, dynamic> data, String docId) fromMap,
    this.pageSize = 25,
  })  : _baseQuery = query,
        _fromMap = fromMap;

  bool get hasMore => _hasMore;
  bool get isLoading => _isLoading;
  DocumentSnapshot? get lastDoc => _lastDoc;

  Future<List<T>> loadNextPage() async {
    if (!_hasMore || _isLoading) return const [];

    _isLoading = true;
    try {
      var query = _baseQuery.limit(pageSize);
      if (_lastDoc != null) {
        query = query.startAfterDocument(_lastDoc!);
      }

      final snap = await query.get();
      if (snap.docs.length < pageSize) {
        _hasMore = false;
      }
      if (snap.docs.isNotEmpty) {
        _lastDoc = snap.docs.last;
      }

      return snap.docs
          .map((doc) => _fromMap(doc.data(), doc.id))
          .toList(growable: false);
    } finally {
      _isLoading = false;
    }
  }

  void reset() {
    _lastDoc = null;
    _hasMore = true;
    _isLoading = false;
  }
}
