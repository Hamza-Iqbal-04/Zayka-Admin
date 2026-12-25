import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

typedef BranchDocFilter = bool Function(
  QueryDocumentSnapshot<Map<String, dynamic>> doc,
);

typedef BranchDocComparator = int Function(
  QueryDocumentSnapshot<Map<String, dynamic>> a,
  QueryDocumentSnapshot<Map<String, dynamic>> b,
);

class BranchQuerySnapshotHelper {
  const BranchQuerySnapshotHelper._();

  /// Forces the Dart Web compiler to retain the type recipe for SafeQuerySnapshot.
  static void registerTypeRecipes() {
    final dynamic mock = const SafeQuerySnapshot.empty();
    final _ = mock is QuerySnapshot<Map<String, dynamic>>;
    final isSafe = mock is SafeQuerySnapshot;
    assert(isSafe || true);
  }

  static List<String> normalizeBranchIds(Iterable<dynamic> ids) {
    return ids
        .map((id) => id.toString().trim())
        .where((id) {
          if (id.isEmpty) return false;
          final lower = id.toLowerCase();
          return lower != 'all' &&
              lower != '*' &&
              lower != '__all_branches__';
        })
        .toSet()
        .toList()
      ..sort();
  }

  static List<List<T>> chunks<T>(List<T> values, [int size = 10]) {
    final safeSize = max(1, size);
    final output = <List<T>>[];
    for (var i = 0; i < values.length; i += safeSize) {
      output.add(values.sublist(i, min(i + safeSize, values.length)));
    }
    return output;
  }

  static bool branchMatches(
    dynamic recordBranchIds,
    Iterable<dynamic> filterBranchIds,
  ) {
    final record = recordBranchIds is Iterable
        ? normalizeBranchIds(recordBranchIds)
        : normalizeBranchIds([recordBranchIds]);
    final filter = normalizeBranchIds(filterBranchIds);
    if (filter.isEmpty) return true;
    if (record.isEmpty) return false;
    return record.any(filter.contains);
  }

  static Stream<QuerySnapshot<Map<String, dynamic>>> streamByBranches({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
    BranchDocFilter? filter,
    BranchDocComparator? sort,
    DocumentSnapshot? startAfter,
    String operation = 'branch query',
  }) {
    return Rx.defer<QuerySnapshot<Map<String, dynamic>>>(() {
      final normalized = normalizeBranchIds(branchIds);
      if (normalized.isEmpty && !isSuperAdmin) {
        return FirebaseFirestore.instance
            .collection('non_existent_placeholder')
            .snapshots();
      }
      if (normalized.isEmpty) {
        Query<Map<String, dynamic>> finalQuery = baseQuery;
        if (startAfter != null) {
          finalQuery = finalQuery.startAfterDocument(startAfter);
        }
        return finalQuery.snapshots().map((snap) {
          final docs = _filteredSortedDocs(
            snap.docs,
            normalized,
            field,
            filter,
            sort,
          );
          return SafeQuerySnapshot(docs, snap.metadata);
        }).onErrorReturnWith((error, stackTrace) {
          debugPrint('Branch query failed for $operation: $error');
          return const SafeQuerySnapshot.empty();
        });
      }

      final streams = chunks(normalized).map((chunk) {
        Query<Map<String, dynamic>> query = chunk.length == 1
            ? baseQuery.where(field, arrayContains: chunk.first)
            : baseQuery.where(field, arrayContainsAny: chunk);
        if (startAfter != null) {
          query = query.startAfterDocument(startAfter);
        }
        return query.snapshots().map((snap) {
          return _BranchChunkResult.ok(
            SafeQuerySnapshot(
              _filteredSortedDocs(
                snap.docs,
                normalized,
                field,
                filter,
                null,
              ),
              snap.metadata,
            ),
          );
        }).onErrorReturnWith((error, stackTrace) {
          debugPrint('Branch query chunk failed for $operation: $error');
          return _BranchChunkResult.failure(error, stackTrace);
        });
      }).toList();

      return Rx.combineLatestList<_BranchChunkResult>(
        streams,
      ).map((results) {
        final succeeded = results.where((r) => !r.hasError).toList();
        if (succeeded.isEmpty) {
          final firstFailure = results.first;
          throw firstFailure.error ??
              StateError('All branch query chunks failed for $operation');
        }
        final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
        SnapshotMetadata? metadata;
        for (final result in succeeded) {
          final snapshot = result.snapshot!;
          metadata ??= _metadataOrNull(snapshot);
          for (final doc in snapshot.docs) {
            byId[doc.id] = doc;
          }
        }
        final docs = _filteredSortedDocs(
          byId.values,
          normalized,
          field,
          filter,
          sort,
        );
        return SafeQuerySnapshot(docs, metadata);
      });
    }).asBroadcastStream();
  }

  static Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      getByBranches({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
    BranchDocFilter? filter,
    BranchDocComparator? sort,
    DocumentSnapshot? startAfter,
    String operation = 'branch query',
  }) async {
    final normalized = normalizeBranchIds(branchIds);
    if (normalized.isEmpty && !isSuperAdmin) {
      return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    }

    final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    final branchChunks = normalized.isEmpty ? <List<String>>[const []] : chunks(normalized);
    for (final chunk in branchChunks) {
      Query<Map<String, dynamic>> query = baseQuery;
      if (chunk.isNotEmpty) {
        query = chunk.length == 1
            ? query.where(field, arrayContains: chunk.first)
            : query.where(field, arrayContainsAny: chunk);
      }
      if (startAfter != null) {
        query = query.startAfterDocument(startAfter);
      }
      try {
        final snap = await query.get();
        for (final doc in snap.docs) {
          if (!branchMatches(doc.data()[field], normalized)) continue;
          if (filter != null && !filter(doc)) continue;
          byId[doc.id] = doc;
        }
      } catch (error) {
        // Launch-safe behavior: one bad branch chunk/index should not redscreen
        // the whole large-screen surface. Callers still get any successful docs.
        debugPrint('Branch query failed for $operation: $error');
        continue;
      }
    }

    final docs = byId.values.toList();
    if (sort != null) docs.sort(sort);
    return docs;
  }

  static List<QueryDocumentSnapshot<Map<String, dynamic>>> _filteredSortedDocs(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    List<String> branchIds,
    String field,
    BranchDocFilter? filter,
    BranchDocComparator? sort,
  ) {
    final output = docs.where((doc) {
      final data = doc.data();
      if (!branchMatches(data[field], branchIds)) return false;
      return filter == null || filter(doc);
    }).toList();
    if (sort != null) output.sort(sort);
    return output;
  }

  static SnapshotMetadata? _metadataOrNull(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) {
    try {
      return snapshot.metadata;
    } catch (_) {
      return null;
    }
  }
}

class _BranchChunkResult {
  final QuerySnapshot<Map<String, dynamic>>? snapshot;
  final Object? error;
  final StackTrace? stackTrace;

  const _BranchChunkResult._({this.snapshot, this.error, this.stackTrace});

  factory _BranchChunkResult.ok(QuerySnapshot<Map<String, dynamic>> snapshot) =>
      _BranchChunkResult._(snapshot: snapshot);

  factory _BranchChunkResult.failure(Object error, StackTrace stackTrace) =>
      _BranchChunkResult._(error: error, stackTrace: stackTrace);

  bool get hasError => error != null;
}

class SafeQuerySnapshot implements QuerySnapshot<Map<String, dynamic>> {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _docs;
  final SnapshotMetadata? _metadata;

  const SafeQuerySnapshot(this._docs, this._metadata);
  const SafeQuerySnapshot.empty()
      : _docs = const [],
        _metadata = null;

  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => _docs;

  @override
  List<DocumentChange<Map<String, dynamic>>> get docChanges =>
      <DocumentChange<Map<String, dynamic>>>[];

  /// Returns metadata if available. Accessing metadata on an empty/placeholder
  /// snapshot will NOT throw — callers that depend on metadata should check
  /// [hasMetadata] first, or use a null-safe access pattern.
  /// This prevents uncaught StateErrors from reaching Flutter's ErrorWidget.
  @override
  SnapshotMetadata get metadata {
    return _metadata ?? const SafeSnapshotMetadata();
  }

  /// Whether this snapshot has real Firestore metadata available.
  bool get hasMetadata => _metadata != null;

  @override
  int get size => _docs.length;
}

class SafeSnapshotMetadata implements SnapshotMetadata {
  @override
  final bool hasPendingWrites;
  @override
  final bool isFromCache;

  const SafeSnapshotMetadata({
    this.hasPendingWrites = false,
    this.isFromCache = false,
  });
}
