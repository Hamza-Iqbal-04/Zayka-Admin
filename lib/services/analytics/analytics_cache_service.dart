import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class AnalyticsCacheService extends ChangeNotifier {
  List<QueryDocumentSnapshot<Map<String, dynamic>>>? cachedOrders;
  DateTime? lastFetchedAt;
  DateTimeRange? cachedDateRange;
  List<String>? cachedBranchIds;
  bool isSuperAdminCached = false;
  
  bool isLoading = false;
  String? error;

  static const Duration cacheTtl = Duration(minutes: 5);

  Future<void> fetchOrders({
    required DateTimeRange dateRange,
    required List<String> branchIds,
    required bool isSuperAdmin,
    bool forceRefresh = false,
  }) async {
    bool dateMatches = false;
    if (cachedDateRange != null) {
      dateMatches = cachedDateRange!.start.isAtSameMomentAs(dateRange.start) &&
                    cachedDateRange!.end.isAtSameMomentAs(dateRange.end);
    }

    final isNotExpired = lastFetchedAt != null &&
        DateTime.now().difference(lastFetchedAt!) < cacheTtl;

    // Check if cache is perfectly valid and within TTL (5 minutes)
    if (!forceRefresh &&
        cachedOrders != null &&
        dateMatches &&
        isNotExpired &&
        isSuperAdminCached == isSuperAdmin &&
        listEquals(cachedBranchIds, branchIds)) {
      debugPrint('✅ [AnalyticsCacheService] Cache HIT! Returning instantly.');
      return; // Use existing cache
    }
    
    debugPrint('⚠️ [AnalyticsCacheService] Cache MISS. Fetching... forceRefresh: $forceRefresh, dateMatches: $dateMatches');

    isLoading = true;
    error = null;
    notifyListeners();

    try {
      final queryStart = dateRange.start;
      final queryEndExclusive = dateRange.end; // Already +1 day bounded by caller
          
      Query<Map<String, dynamic>> ordersQuery = FirebaseFirestore.instance
          .collection('Orders')
          .where('timestamp', isGreaterThanOrEqualTo: queryStart)
          .where('timestamp', isLessThan: queryEndExclusive);
          
      if (!isSuperAdmin && branchIds.isNotEmpty && branchIds.length <= 10) {
        ordersQuery = ordersQuery.where(
          'branchIds',
          arrayContainsAny: branchIds,
        );
      }

      final snapshot = await ordersQuery.get();
      
      cachedOrders = snapshot.docs;
      cachedDateRange = dateRange;
      cachedBranchIds = List.from(branchIds);
      isSuperAdminCached = isSuperAdmin;
      lastFetchedAt = DateTime.now();
    } catch (e) {
      error = e.toString();
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  void clearCache() {
    cachedOrders = null;
    lastFetchedAt = null;
    cachedDateRange = null;
    cachedBranchIds = null;
    notifyListeners();
  }
}
