import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class _CachedOrdersEntry {
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> orders;
  final DateTimeRange range;
  final DateTimeRange displayRange;
  final List<String> branchIds;
  final bool isSuperAdmin;
  final DateTime fetchedAt;
  final bool isTruncated;

  const _CachedOrdersEntry({
    required this.orders,
    required this.range,
    required this.displayRange,
    required this.branchIds,
    required this.isSuperAdmin,
    required this.fetchedAt,
    this.isTruncated = false,
  });

  bool coversRange(DateTimeRange target) {
    // Never slice a truncated superset cache entry as if it were complete.
    if (isTruncated) return false;
    return !range.start.isAfter(target.start) &&
        !range.end.isBefore(target.end);
  }
}

class AnalyticsCacheService extends ChangeNotifier {
  List<QueryDocumentSnapshot<Map<String, dynamic>>>? cachedOrders;
  DateTime? lastFetchedAt;
  DateTimeRange? cachedDateRange;
  DateTimeRange? cachedDisplayDateRange;
  List<String>? cachedBranchIds;
  bool isSuperAdminCached = false;
  bool isTruncated = false;

  bool isLoading = false;
  String? error;

  static const Duration cacheTtl = Duration(minutes: 5);
  static const int _maxLruEntries = 5;
  static const int _pageSize = 2000;
  static const int _maxTotalOrders = 20000;

  final Map<String, _CachedOrdersEntry> _lruCache = {};
  Future<void>? _inFlightFetch;
  String? _inFlightKey;
  int _activeSeq = 0;

  static List<String> _normalizeBranches(List<String> branchIds) {
    final normalized = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    return normalized;
  }

  static String _buildScopeKey(List<String> sortedBranches, bool isSuperAdmin) {
    return '${sortedBranches.join('|')}::$isSuperAdmin';
  }

  static String _buildEntryKey(
    DateTimeRange range,
    List<String> sortedBranches,
    bool isSuperAdmin,
  ) {
    return '${_buildScopeKey(sortedBranches, isSuperAdmin)}::'
        '${range.start.millisecondsSinceEpoch}_${range.end.millisecondsSinceEpoch}';
  }

  static DateTime? _extractOrderDate(Map<String, dynamic> data) {
    final raw = data['timestamp'] ?? data['createdAt'] ?? data['orderDate'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  void _touchLru(String key, _CachedOrdersEntry entry) {
    _lruCache.remove(key);
    _lruCache[key] = entry;
    while (_lruCache.length > _maxLruEntries) {
      _lruCache.remove(_lruCache.keys.first);
    }
  }

  void _activateEntry(
    _CachedOrdersEntry entry,
    DateTimeRange activeRange,
    DateTimeRange activeDisplayRange,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> orders,
  ) {
    cachedOrders = orders;
    cachedDateRange = activeRange;
    cachedDisplayDateRange = activeDisplayRange;
    cachedBranchIds = List<String>.from(entry.branchIds);
    isSuperAdminCached = entry.isSuperAdmin;
    lastFetchedAt = entry.fetchedAt;
    isTruncated = entry.isTruncated;
  }

  Future<void> fetchOrders({
    required DateTimeRange dateRange,
    DateTimeRange? displayDateRange,
    required List<String> branchIds,
    required bool isSuperAdmin,
    bool forceRefresh = false,
  }) async {
    final sortedBranches = _normalizeBranches(branchIds);
    final entryKey = _buildEntryKey(dateRange, sortedBranches, isSuperAdmin);
    final effectiveDisplayRange = displayDateRange ??
        DateTimeRange(
          start: dateRange.start,
          end: dateRange.end.isAfter(dateRange.start)
              ? dateRange.end.subtract(const Duration(milliseconds: 1))
              : dateRange.end,
        );
    final now = DateTime.now();

    if (!forceRefresh) {
      // 1. Exact LRU cache hit (order-independent branch comparison)
      final exact = _lruCache[entryKey];
      if (exact != null && now.difference(exact.fetchedAt) < cacheTtl) {
        _activeSeq++;
        _touchLru(entryKey, exact);
        _activateEntry(exact, dateRange, effectiveDisplayRange, exact.orders);
        error = null;
        isLoading = false;
        debugPrint('✅ [AnalyticsCacheService] Exact LRU HIT ($entryKey)');
        notifyListeners();
        return;
      }

      // 2. Superset range slicing hit (only when cached superset is NOT truncated)
      final scopePrefix = '${_buildScopeKey(sortedBranches, isSuperAdmin)}::';
      for (final entry in _lruCache.entries.toList().reversed) {
        if (!entry.key.startsWith(scopePrefix)) continue;
        final cached = entry.value;
        if (now.difference(cached.fetchedAt) >= cacheTtl) continue;
        if (cached.coversRange(dateRange)) {
          final sliced = cached.orders.where((doc) {
            final dt = _extractOrderDate(doc.data());
            if (dt == null) return false;
            return !dt.isBefore(dateRange.start) && dt.isBefore(dateRange.end);
          }).toList(growable: false);
          _activeSeq++;
          _touchLru(entry.key, cached);
          _activateEntry(cached, dateRange, effectiveDisplayRange, sliced);
          error = null;
          isLoading = false;
          debugPrint('⚡ [AnalyticsCacheService] Superset SLICE HIT for $entryKey');
          notifyListeners();
          return;
        }
      }

      // 3. Deduplicate concurrent identical in-flight fetch
      if (_inFlightFetch != null && _inFlightKey == entryKey) {
        return _inFlightFetch;
      }
    }

    debugPrint(
      '⚠️ [AnalyticsCacheService] Cache MISS. Fetching... forceRefresh: $forceRefresh, key: $entryKey',
    );

    final seq = ++_activeSeq;
    isLoading = true;
    error = null;
    notifyListeners();

    final future = _executeFetch(
      seq: seq,
      entryKey: entryKey,
      dateRange: dateRange,
      displayRange: effectiveDisplayRange,
      sortedBranches: sortedBranches,
      isSuperAdmin: isSuperAdmin,
    );
    _inFlightKey = entryKey;
    _inFlightFetch = future;
    try {
      await future;
    } finally {
      if (_inFlightKey == entryKey) {
        _inFlightFetch = null;
        _inFlightKey = null;
      }
    }
  }

  Future<void> _executeFetch({
    required int seq,
    required String entryKey,
    required DateTimeRange dateRange,
    required DateTimeRange displayRange,
    required List<String> sortedBranches,
    required bool isSuperAdmin,
  }) async {
    try {
      final queryStart = dateRange.start;
      final queryEndExclusive = dateRange.end; // Already exclusive end bounded by caller

      if (!isSuperAdmin && sortedBranches.isEmpty) {
        final fetchedAt = DateTime.now();
        final entry = _CachedOrdersEntry(
          orders: const [],
          range: dateRange,
          displayRange: displayRange,
          branchIds: sortedBranches,
          isSuperAdmin: isSuperAdmin,
          fetchedAt: fetchedAt,
          isTruncated: false,
        );
        _touchLru(entryKey, entry);
        if (seq == _activeSeq) {
          _activateEntry(entry, dateRange, displayRange, const []);
          error = null;
        }
        return;
      }

      final baseQuery = FirebaseFirestore.instance
          .collection('Orders')
          .where('timestamp', isGreaterThanOrEqualTo: queryStart)
          .where('timestamp', isLessThan: queryEndExclusive)
          .orderBy('timestamp', descending: true);

      final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      bool truncated = false;

      Future<void> fetchPaginated(Query<Map<String, dynamic>> query) async {
        DocumentSnapshot<Map<String, dynamic>>? lastDoc;
        int fetchedCount = 0;
        while (fetchedCount < _maxTotalOrders) {
          final remaining = _maxTotalOrders - fetchedCount;
          final pageLimit = remaining < _pageSize ? remaining : _pageSize;
          var pageQuery = query.limit(pageLimit);
          if (lastDoc != null) {
            pageQuery = pageQuery.startAfterDocument(lastDoc);
          }
          final snapshot = await pageQuery.get();
          if (snapshot.docs.isEmpty) break;
          for (final doc in snapshot.docs) {
            docsById[doc.id] = doc;
          }
          fetchedCount += snapshot.docs.length;
          lastDoc = snapshot.docs.last;
          if (snapshot.docs.length < pageLimit) break;
          if (fetchedCount >= _maxTotalOrders) {
            truncated = true;
            break;
          }
        }
      }

      if (sortedBranches.isEmpty) {
        await fetchPaginated(baseQuery);
      } else {
        for (var i = 0; i < sortedBranches.length; i += 10) {
          final chunk = sortedBranches.sublist(
            i,
            (i + 10).clamp(0, sortedBranches.length),
          );
          final chunkQuery = chunk.length == 1
              ? baseQuery.where('branchIds', arrayContains: chunk.first)
              : baseQuery.where('branchIds', arrayContainsAny: chunk);
          await fetchPaginated(chunkQuery);
        }
      }

      final docs = docsById.values.toList()
        ..sort((a, b) {
          final dtA = _extractOrderDate(a.data());
          final dtB = _extractOrderDate(b.data());
          if (dtA == null && dtB == null) return 0;
          if (dtA == null) return 1;
          if (dtB == null) return -1;
          return dtB.compareTo(dtA);
        });
      final fetchedAt = DateTime.now();
      final entry = _CachedOrdersEntry(
        orders: docs,
        range: dateRange,
        displayRange: displayRange,
        branchIds: sortedBranches,
        isSuperAdmin: isSuperAdmin,
        fetchedAt: fetchedAt,
        isTruncated: truncated,
      );
      _touchLru(entryKey, entry);
      if (seq == _activeSeq) {
        _activateEntry(entry, dateRange, displayRange, docs);
        error = null;
      }
    } catch (e) {
      if (seq == _activeSeq) {
        error = e.toString();
      }
    } finally {
      if (seq == _activeSeq) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  void clearCache() {
    _lruCache.clear();
    _activeSeq++;
    cachedOrders = null;
    lastFetchedAt = null;
    cachedDateRange = null;
    cachedDisplayDateRange = null;
    cachedBranchIds = null;
    isSuperAdminCached = false;
    isTruncated = false;
    error = null;
    notifyListeners();
  }
}
