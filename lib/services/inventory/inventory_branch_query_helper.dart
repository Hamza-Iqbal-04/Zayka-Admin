import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

enum InventoryBranchQueryStatus {
  ok,
  partialFailure,
  totalFailure,
}

class InventoryBranchQueryException implements Exception {
  final InventoryBranchQueryStatus status;
  final List<Object> errors;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> partialDocs;

  const InventoryBranchQueryException({
    required this.status,
    required this.errors,
    this.partialDocs = const [],
  });

  @override
  String toString() =>
      'Inventory query failed (${status.name}): ${errors.isNotEmpty ? errors.first : 'unknown error'}';
}

class InventoryBranchQueryResult {
  final InventoryBranchQueryStatus status;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
  final List<Object> errors;

  const InventoryBranchQueryResult({
    required this.status,
    required this.docs,
    this.errors = const [],
  });

  bool get hasError => status != InventoryBranchQueryStatus.ok;
  bool get isPartialFailure => status == InventoryBranchQueryStatus.partialFailure;
  bool get isTotalFailure => status == InventoryBranchQueryStatus.totalFailure;
}

class _ChunkStreamSnapshot {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
  final Object? error;
  final StackTrace? stackTrace;

  const _ChunkStreamSnapshot.ok(this.docs)
      : error = null,
        stackTrace = null;

  const _ChunkStreamSnapshot.err(this.error, this.stackTrace)
      : docs = const [];
}

class InventoryBranchQueryHelper {
  const InventoryBranchQueryHelper._();

  static List<String> normalizeBranchIds(Iterable<dynamic> branchIds) {
    return branchIds
        .map((id) => id.toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
  }

  static String requireSingleBranchId(
    Iterable<dynamic> branchIds, {
    required String action,
  }) {
    final normalized = normalizeBranchIds(branchIds);
    if (normalized.isEmpty) {
      throw StateError('Select a branch before $action.');
    }
    if (normalized.length > 1) {
      throw StateError('$action works on one branch at a time.');
    }
    return normalized.first;
  }

  static bool branchMatches(
    Iterable<dynamic> recordBranchIds,
    Iterable<dynamic> filterBranchIds,
  ) {
    final record = normalizeBranchIds(recordBranchIds);
    final filter = normalizeBranchIds(filterBranchIds);
    if (record.isEmpty || filter.isEmpty) return false;
    return record.any(filter.contains);
  }

  static List<List<T>> chunks<T>(List<T> values, [int size = 10]) {
    final normalizedSize = max(1, size);
    final chunks = <List<T>>[];
    for (var i = 0; i < values.length; i += normalizedSize) {
      chunks.add(values.sublist(i, min(i + normalizedSize, values.length)));
    }
    return chunks;
  }

  static Query<Map<String, dynamic>> applyBranchFilter(
    Query<Map<String, dynamic>> query,
    List<String> branchIds, {
    String field = 'branchIds',
  }) {
    final normalized = normalizeBranchIds(branchIds);
    if (normalized.isEmpty) return query;
    if (normalized.length == 1) {
      return query.where(field, arrayContains: normalized.first);
    }
    if (normalized.length > 10) {
      throw ArgumentError(
        'applyBranchFilter supports at most 10 branch ids. Use the chunked '
        'streamBranchDocs/getBranchDocs helpers for larger branch scopes.',
      );
    }
    return query.where(field, arrayContainsAny: normalized);
  }

  static Stream<InventoryBranchQueryResult> streamBranchDocsWithResult({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
  }) {
    return Rx.defer<InventoryBranchQueryResult>(() {
      final normalized = normalizeBranchIds(branchIds);
      if (normalized.isEmpty && !isSuperAdmin) {
        return Stream.value(const InventoryBranchQueryResult(
          status: InventoryBranchQueryStatus.ok,
          docs: [],
        ));
      }
      if (normalized.isEmpty) {
        return baseQuery
            .snapshots()
            .map((snap) => InventoryBranchQueryResult(
                  status: InventoryBranchQueryStatus.ok,
                  docs: snap.docs,
                ))
            .onErrorReturnWith((error, stackTrace) {
          debugPrint('Inventory branch query failed: $error');
          return InventoryBranchQueryResult(
            status: InventoryBranchQueryStatus.totalFailure,
            docs: const [],
            errors: [error],
          );
        });
      }
      if (normalized.length <= 10) {
        return applyBranchFilter(baseQuery, normalized, field: field)
            .snapshots()
            .map((snap) => InventoryBranchQueryResult(
                  status: InventoryBranchQueryStatus.ok,
                  docs: snap.docs,
                ))
            .onErrorReturnWith((error, stackTrace) {
          debugPrint('Inventory branch query failed: $error');
          return InventoryBranchQueryResult(
            status: InventoryBranchQueryStatus.totalFailure,
            docs: const [],
            errors: [error],
          );
        });
      }

      final streams = chunks(normalized)
          .map(
            (chunk) => applyBranchFilter(baseQuery, chunk, field: field)
                .snapshots()
                .map((snap) => _ChunkStreamSnapshot.ok(snap.docs))
                .onErrorReturnWith((error, stackTrace) {
              debugPrint('Inventory branch query chunk failed: $error');
              return _ChunkStreamSnapshot.err(error, stackTrace);
            }),
          )
          .toList();

      return Rx.combineLatestList<_ChunkStreamSnapshot>(streams).map((results) {
        final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
        final errors = <Object>[];
        var okChunks = 0;

        for (final res in results) {
          if (res.error != null) {
            errors.add(res.error!);
            continue;
          }
          okChunks++;
          for (final doc in res.docs) {
            final data = doc.data();
            if (branchMatches(
              data[field] is Iterable ? data[field] as Iterable : const [],
              normalized,
            )) {
              byId[doc.id] = doc;
            }
          }
        }

        final status = errors.isEmpty
            ? InventoryBranchQueryStatus.ok
            : (okChunks == 0
                ? InventoryBranchQueryStatus.totalFailure
                : InventoryBranchQueryStatus.partialFailure);

        return InventoryBranchQueryResult(
          status: status,
          docs: byId.values.toList(),
          errors: errors,
        );
      });
    }).asBroadcastStream();
  }

  /// Streams branch-filtered docs while propagating query failures cleanly so
  /// StreamBuilders show error/retry UI instead of rendering an empty inventory (INV-08).
  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      streamBranchDocs({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
  }) {
    return streamBranchDocsWithResult(
      baseQuery: baseQuery,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      field: field,
    ).map((res) {
      if (res.hasError) {
        throw InventoryBranchQueryException(
          status: res.status,
          errors: res.errors,
          partialDocs: res.docs,
        );
      }
      return res.docs;
    });
  }

  static Future<InventoryBranchQueryResult> getBranchDocsWithResult({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
  }) async {
    final normalized = normalizeBranchIds(branchIds);
    if (normalized.isEmpty && !isSuperAdmin) {
      return const InventoryBranchQueryResult(
        status: InventoryBranchQueryStatus.ok,
        docs: [],
      );
    }
    if (normalized.isEmpty) {
      try {
        final snap = await baseQuery.get();
        return InventoryBranchQueryResult(
          status: InventoryBranchQueryStatus.ok,
          docs: snap.docs,
        );
      } catch (error) {
        debugPrint('Inventory branch query failed: $error');
        return InventoryBranchQueryResult(
          status: InventoryBranchQueryStatus.totalFailure,
          docs: const [],
          errors: [error],
        );
      }
    }
    if (normalized.length <= 10) {
      try {
        final snap =
            await applyBranchFilter(baseQuery, normalized, field: field).get();
        return InventoryBranchQueryResult(
          status: InventoryBranchQueryStatus.ok,
          docs: snap.docs,
        );
      } catch (error) {
        debugPrint('Inventory branch query failed: $error');
        return InventoryBranchQueryResult(
          status: InventoryBranchQueryStatus.totalFailure,
          docs: const [],
          errors: [error],
        );
      }
    }

    final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    final errors = <Object>[];
    var okChunks = 0;

    for (final chunk in chunks(normalized)) {
      QuerySnapshot<Map<String, dynamic>> snap;
      try {
        snap = await applyBranchFilter(baseQuery, chunk, field: field).get();
        okChunks++;
      } catch (error) {
        debugPrint('Inventory branch query chunk failed: $error');
        errors.add(error);
        continue;
      }
      for (final doc in snap.docs) {
        final data = doc.data();
        if (branchMatches(
          data[field] is Iterable ? data[field] as Iterable : const [],
          normalized,
        )) {
          byId[doc.id] = doc;
        }
      }
    }

    final status = errors.isEmpty
        ? InventoryBranchQueryStatus.ok
        : (okChunks == 0
            ? InventoryBranchQueryStatus.totalFailure
            : InventoryBranchQueryStatus.partialFailure);

    return InventoryBranchQueryResult(
      status: status,
      docs: byId.values.toList(),
      errors: errors,
    );
  }

  /// Fetches branch-filtered docs and throws [InventoryBranchQueryException]
  /// if any chunk or total query failed rather than converting errors to `[]` (INV-08).
  static Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      getBranchDocs({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
  }) async {
    final res = await getBranchDocsWithResult(
      baseQuery: baseQuery,
      branchIds: branchIds,
      isSuperAdmin: isSuperAdmin,
      field: field,
    );
    if (res.hasError) {
      throw InventoryBranchQueryException(
        status: res.status,
        errors: res.errors,
        partialDocs: res.docs,
      );
    }
    return res.docs;
  }
}
