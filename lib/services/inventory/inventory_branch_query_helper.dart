import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:rxdart/rxdart.dart';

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

  static Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      streamBranchDocs({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
  }) {
    return Rx.defer<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(() {
      final normalized = normalizeBranchIds(branchIds);
      if (normalized.isEmpty && !isSuperAdmin) {
        return Stream.value(<QueryDocumentSnapshot<Map<String, dynamic>>>[]);
      }
      if (normalized.isEmpty) {
        return baseQuery.snapshots().map((snap) => snap.docs).onErrorReturnWith(
          (error, stackTrace) {
            debugPrint('Inventory branch query failed: $error');
            return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
          },
        );
      }
      if (normalized.length <= 10) {
        return applyBranchFilter(baseQuery, normalized, field: field)
            .snapshots()
            .map((snap) => snap.docs)
            .onErrorReturnWith((error, stackTrace) {
          debugPrint('Inventory branch query failed: $error');
          return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
        });
      }

      final streams = chunks(normalized)
          .map(
            (chunk) => applyBranchFilter(baseQuery, chunk, field: field)
                .snapshots()
                .map((snap) => snap.docs)
                .onErrorReturnWith((error, stackTrace) {
              debugPrint('Inventory branch query chunk failed: $error');
              return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
            }),
          )
          .toList();

      return Rx.combineLatestList(streams).map((docLists) {
        final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
        for (final docs in docLists) {
          for (final doc in docs) {
            final data = doc.data();
            if (branchMatches(
              data[field] is Iterable ? data[field] as Iterable : const [],
              normalized,
            )) {
              byId[doc.id] = doc;
            }
          }
        }
        return byId.values.toList();
      });
    }).asBroadcastStream();
  }

  static Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      getBranchDocs({
    required Query<Map<String, dynamic>> baseQuery,
    required List<String> branchIds,
    bool isSuperAdmin = false,
    String field = 'branchIds',
  }) async {
    final normalized = normalizeBranchIds(branchIds);
    if (normalized.isEmpty && !isSuperAdmin) {
      return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    }
    if (normalized.isEmpty) {
      try {
        final snap = await baseQuery.get();
        return snap.docs;
      } catch (error) {
        debugPrint('Inventory branch query failed: $error');
        return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
      }
    }
    if (normalized.length <= 10) {
      try {
        final snap =
            await applyBranchFilter(baseQuery, normalized, field: field).get();
        return snap.docs;
      } catch (error) {
        debugPrint('Inventory branch query failed: $error');
        return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
      }
    }

    final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    for (final chunk in chunks(normalized)) {
      QuerySnapshot<Map<String, dynamic>> snap;
      try {
        snap = await applyBranchFilter(baseQuery, chunk, field: field).get();
      } catch (error) {
        debugPrint('Inventory branch query chunk failed: $error');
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
    return byId.values.toList();
  }
}
