import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../../constants.dart';
import '../../Models/IngredientModel.dart';
import '../../utils/perishable_batch_utils.dart';
import 'dart:math' as math;

class AIDataFetcher {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // These will be implemented fully during the respective phases

  // Phase 2: Order Summaries
  Future<Map<String, dynamic>> fetchOrderSummary(List<String> branchIds,
      {DateTime? date}) async {
    if (branchIds.isEmpty) return {'orders': 0, 'revenue': 0.0};

    // Calculate Business Day boundaries (6 AM to 6 AM Qatar Time)
    final targetDate = date ?? DateTime.now().subtract(const Duration(days: 1));

    // Start at 6:00 AM of the target day
    final startTime =
        DateTime(targetDate.year, targetDate.month, targetDate.day, 6, 0, 0);
    // End at 5:59 AM of the following day
    final endTime =
        startTime.add(const Duration(hours: 23, minutes: 59, seconds: 59));

    Query query = _db.collection(AppConstants.collectionOrders);

    // Filter by timestamp only for maximum safety (bypasses branch field index issues)
    query = query
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(startTime))
        .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endTime));

    final snapshot = await query.get();

    double totalRevenue = 0.0;
    int orderCount = 0;
    int cancelledCount = 0;
    Map<String, int> itemCounts = {};
    Map<String, int> channelCounts = {};

    for (var doc in snapshot.docs) {
      final data = doc.data() as Map<String, dynamic>;

      // 1. Success Check (Order must be successfully completed/paid)
      final rootStatus = (data['status'] ?? '').toString().toLowerCase();
      final paymentStatus =
          (data['paymentStatus'] ?? '').toString().toLowerCase();

      // EXCLUDE Cancelled and Refunded immediately
      if (rootStatus == 'cancelled' || rootStatus == 'refunded') {
        cancelledCount++;
        continue;
      }

      // ONLY count successful terminal states
      final isBillable = rootStatus == 'delivered' ||
          rootStatus == 'completed' ||
          rootStatus == 'paid' ||
          rootStatus == 'collected' ||
          rootStatus == 'served' ||
          paymentStatus == 'paid';

      if (!isBillable) continue;

      // 2. Branch Match (Extreme Case-Insensitive Check supporting both branchIds list and branchId string)
      final List<String> docBranchIds = [];
      if (data['branchIds'] is List) {
        docBranchIds.addAll((data['branchIds'] as List)
            .map((e) => e.toString().trim().toLowerCase())
            .where((e) => e.isNotEmpty));
      }
      final singleBranch =
          (data['branchId'] ?? data['assignedBranch'])?.toString().trim().toLowerCase();
      if (singleBranch != null &&
          singleBranch.isNotEmpty &&
          !docBranchIds.contains(singleBranch)) {
        docBranchIds.add(singleBranch);
      }

      final normalizedFilterIds = branchIds
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toList();

      bool branchMatch = normalizedFilterIds.isEmpty ||
          docBranchIds.any((id) => normalizedFilterIds.contains(id));

      if (!branchMatch) continue;

      // 3. Revenue Extraction (Check all possible field locations)
      double orderRevenue = 0.0;
      if (data.containsKey('totalAmount')) {
        orderRevenue = (data['totalAmount'] as num).toDouble();
      } else if (data['paymentDetails'] is Map &&
          data['paymentDetails']['amount'] != null) {
        orderRevenue = (data['paymentDetails']['amount'] as num).toDouble();
      } else if (data.containsKey('subtotal')) {
        orderRevenue = (data['subtotal'] as num).toDouble();
      } else if (data['timestamps'] is Map &&
          data['timestamps']['totalAmount'] != null) {
        orderRevenue = (data['timestamps']['totalAmount'] as num).toDouble();
      }

      orderCount++;
      totalRevenue += orderRevenue;

      // 4. Channel breakdown
      final orderType = (data['Order_type'] ?? data['orderType'] ?? 'Unknown')
          .toString()
          .toLowerCase();
      channelCounts[orderType] = (channelCounts[orderType] ?? 0) + 1;

      // 5. Item breakdown
      final items = data['items'] ?? data['cartItems'] ?? [];
      if (items is List) {
        for (var item in items) {
          if (item is Map) {
            String name = (item['name'] ?? 'Unknown Item').toString();
            int qty = (item['quantity'] as num?)?.toInt() ?? 1;
            itemCounts[name] = (itemCounts[name] ?? 0) + qty;
          }
        }
      }
    }

    // Sort top items
    var sortedItems = itemCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    var topItems =
        sortedItems.take(5).map((e) => '${e.key} (${e.value})').toList();

    return {
      'orders': orderCount,
      'cancelledOrders': cancelledCount,
      'revenue': totalRevenue,
      'topItems': topItems,
      'channels': channelCounts,
    };
  }

  // Phase 5: Expense Summaries
  Future<Map<String, dynamic>> fetchExpenseSummary(List<String> branchIds,
      {DateTime? startDate, DateTime? endDate}) async {
    if (branchIds.isEmpty) {
      return {'totalExpenses': 0.0, 'expenseCount': 0, 'categoryBreakdown': {}};
    }

    final targetStart =
        startDate ?? DateTime(DateTime.now().year, DateTime.now().month, 1);
    final targetEnd = endDate ?? DateTime.now();

    Query query = _db.collection(AppConstants.collectionExpenses);
    if (branchIds.isNotEmpty) {
      if (branchIds.length <= 10) {
        query = query.where('branchIds', arrayContainsAny: branchIds);
      }
    }

    final snapshot = await query.get();

    double totalExpenses = 0.0;
    int expenseCount = 0;
    Map<String, double> categoryBreakdown = {};

    for (var doc in snapshot.docs) {
      final data = doc.data() as Map<String, dynamic>;
      final payments = data['paymentHistory'] as List? ?? [];

      for (var payment in payments) {
        if (payment is Map) {
          final ts = payment['paidAt'];
          if (ts is Timestamp) {
            final d = ts.toDate();
            if (d.isAfter(targetStart) &&
                d.isBefore(targetEnd.add(const Duration(days: 1)))) {
              final amount = (payment['amount'] as num?)?.toDouble() ?? 0.0;
              final cat = (data['category'] ?? 'other').toString();

              totalExpenses += amount;
              expenseCount++;
              categoryBreakdown[cat] = (categoryBreakdown[cat] ?? 0) + amount;
            }
          }
        }
      }
    }

    return {
      'totalExpenses': totalExpenses,
      'expenseCount': expenseCount,
      'categoryBreakdown': categoryBreakdown,
      'periodStr':
          '${targetStart.toString().substring(0, 10)} to ${targetEnd.toString().substring(0, 10)}'
    };
  }

  // Phase 3: Smart Reorder & Stock Analyzer
  Future<List<Map<String, dynamic>>> fetchLowStockIngredients(
      List<String> branchIds) async {
    if (branchIds.isEmpty) return [];

    final snapshot =
        await _db.collection(AppConstants.collectionIngredients).get();

    List<Map<String, dynamic>> lowStock = [];
    for (var doc in snapshot.docs) {
      if (!doc.exists) continue;
      final data = doc.data();
      final ingredient = IngredientModel.fromFirestore(
          doc as DocumentSnapshot<Map<String, dynamic>>);

      if (!ingredient.isActive) continue;

      // Ensure we process requested branches where this ingredient exists
      final effectiveBranches = branchIds.where((bId) =>
          ingredient.branchIds.contains(bId) ||
          ingredient.branchStocks.containsKey(bId) ||
          ingredient.branchMinThresholds.containsKey(bId) ||
          ingredient.branchParLevels.containsKey(bId)).toList();

      if (effectiveBranches.isEmpty) continue;

      // Determine available stock, min threshold, and par level across effective branches
      final currentStock = ingredient.getAvailableForBranches(effectiveBranches);
      final minStock = ingredient.getMinThresholdForBranches(effectiveBranches);
      final parLevel = effectiveBranches.fold(0.0, (acc, bId) => acc + ingredient.getParLevel(bId));

      final isOut = currentStock <= 0 || ingredient.isOutOfStockInAnyBranch(effectiveBranches);
      final isLow = (minStock > 0 && currentStock <= minStock) || ingredient.isLowStockInAnyBranch(effectiveBranches);
      final isBelowPar = parLevel > 0 && currentStock < parLevel;

      final bool triggersReorder = isOut || isLow || isBelowPar;

      if (triggersReorder) {
        final Map<String, double> perBranchStock = {};
        for (final bId in effectiveBranches) {
          perBranchStock[bId] = ingredient.getAvailable(bId);
        }

        lowStock.add({
          'ingredientId': ingredient.id,
          'name': ingredient.name,
          'category': ingredient.category,
          'unit': ingredient.unit,
          'costPerUnit': ingredient.costPerUnit,
          'currentStock': currentStock,
          'minStock': minStock,
          'parLevel': parLevel,
          'defaultSupplierId': ingredient.supplierIds.isNotEmpty
              ? ingredient.supplierIds.first
              : data['defaultSupplierId'],
          'defaultSupplierName':
              data['defaultSupplierName'] ?? (ingredient.supplierIds.isNotEmpty ? 'Assigned Supplier' : 'No Supplier'),
          'branchStockBreakdown': perBranchStock,
        });
      }
    }

    return lowStock;
  }

  Future<Map<String, double>> fetchStockConsumptionRates(List<String> branchIds,
      {int days = 14}) async {
    if (branchIds.isEmpty) return {};

    final startTime = DateTime.now().subtract(Duration(days: days));

    Query query = _db.collection(AppConstants.collectionStockMovements);
    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        query = query.where('branchIds', arrayContains: branchIds.first);
      } else {
        query = query.where('branchIds',
            arrayContainsAny: branchIds.take(10).toList());
      }
    }

    QuerySnapshot snapshot;
    try {
      snapshot = await query
          .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(startTime))
          .get();
    } catch (e) {
      debugPrint('⚠️ [AI DATA FETCHER] Index/query fallback for stock movements: $e');
      // Resilient fallback: Query by createdAt only and filter branchIds client-side
      try {
        snapshot = await _db.collection(AppConstants.collectionStockMovements)
          .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(startTime))
          .orderBy('createdAt', descending: true)
          .get();
      } catch (e2) {
        debugPrint('❌ [AI DATA FETCHER] Stock movements query failed: $e2');
        return {};
      }
    }

    Map<String, double> totalConsumption = {};
    for (var doc in snapshot.docs) {
      final data = doc.data() as Map<String, dynamic>;
      final type = (data['movementType'] ?? data['type'] ?? '').toString();
      final ingName = data['ingredientName'];

      // Client-side date validation if fallback was used
      final ts = data['createdAt'];
      if (ts is Timestamp) {
        if (ts.toDate().isBefore(startTime)) continue;
      }

      // Client-side branch validation for fallback
      final docBranchIds = data['branchIds'] is List
          ? (data['branchIds'] as List).map((e) => e.toString().toLowerCase()).toList()
          : <String>[];
      final docBranchId = data['branchId']?.toString().toLowerCase();
      
      bool branchMatch = false;
      if (branchIds.isEmpty) {
        branchMatch = true;
      } else {
        final normalizedFilterIds = branchIds.map((e) => e.toLowerCase()).toList();
        if (docBranchIds.any((id) => normalizedFilterIds.contains(id))) {
          branchMatch = true;
        } else if (docBranchId != null && normalizedFilterIds.contains(docBranchId)) {
          branchMatch = true;
        }
      }
      
      if (!branchMatch) continue;


      // Deductions, order usage, or waste represent consumption
      if (['deduction', 'order_deduction', 'waste'].contains(type) &&
          ingName != null &&
          ingName.toString().isNotEmpty) {
        final qty = (data['quantity'] ?? 0.0).toDouble();
        totalConsumption[ingName.toString()] =
            (totalConsumption[ingName.toString()] ?? 0.0) + qty.abs();
      }
    }

    Map<String, double> avgDailyRates = {};
    totalConsumption.forEach((key, value) {
      avgDailyRates[key] = value / days;
    });

    return avgDailyRates;
  }

  // Phase 4: Ask Zayka
  Future<Map<String, dynamic>> fetchMenuAndPriceContext(
      List<String> branchIds) async {
    if (branchIds.isEmpty) return {};

    try {
      if (kDebugMode) {
        print("=== fetchMenuAndPriceContext DEBUG ===");
        print("Input branchIds: $branchIds");
      }

      // 1. Fetch Categories first to map categoryId to Name
      final categorySnapshot = await _db.collection('menu_categories').get();
      Map<String, String> categoryMap = {};
      for (var doc in categorySnapshot.docs) {
        final data = doc.data();
        categoryMap[doc.id] = (data['name'] ?? 'Uncategorized').toString();
      }

      if (kDebugMode) {
        print("Categories loaded: $categoryMap");
      }

      // 2. Fetch Menu Items
      final snapshot = await _db
          .collection('menu_items')
          .where('isAvailable', isEqualTo: true)
          .get();

      if (kDebugMode) {
        print("Raw Firestore query returned ${snapshot.docs.length} documents");
      }

      List<Map<String, dynamic>> minimalMenu = [];
      for (var doc in snapshot.docs) {
        final data = doc.data();

        // Only include items available in the requested branches
        final itemBranchIds = List<String>.from(data['branchIds'] ?? []);

        if (kDebugMode) {
          print(
              "Processing item: ${data['name']}, branchIds: ${data['branchIds']}, isAvailable: ${data['isAvailable']}");
          print("Item branchIds: $itemBranchIds, User branchIds: $branchIds");
        }

        if (itemBranchIds.any((id) => branchIds.contains(id))) {
          final categoryId = data['categoryId']?.toString();
          final categoryName = categoryMap[categoryId] ?? 'Uncategorized';

          if (kDebugMode) {
            print(
                "✅ Including item: ${data['name']}, categoryId: $categoryId, resolved to: $categoryName");
          }

          minimalMenu.add({
            'name': data['name'],
            'price': (data['price'] as num?)?.toDouble() ?? 0.0,
            'category': categoryName,
            'categoryId': categoryId,
          });
        } else {
          if (kDebugMode) {
            print("❌ Excluding item: ${data['name']} (branch mismatch)");
          }
        }
      }

      if (kDebugMode) {
        print("Final menu items: ${minimalMenu.length}");
        print("Sample items with resolved categories: ${minimalMenu.take(3)}");
        print("=====================================");
      }

      return {
        'menu': minimalMenu,
        'currency': 'QAR',
        'currencyDescription': 'Qatari Riyal',
      };
    } catch (e) {
      if (kDebugMode) print("Error fetching menu context: $e");
      return {'menu': [], 'currency': 'QAR'};
    }
  }

  Future<Map<String, dynamic>> fetchInventoryIngredientContext(
      List<String> branchIds) async {
    if (branchIds.isEmpty) return {'ingredients': [], 'currency': 'QAR'};

    try {
      if (kDebugMode) {
        print("=== fetchInventoryIngredientContext DEBUG ===");
        print("Input branchIds: $branchIds");
      }

      final snapshot =
          await _db.collection(AppConstants.collectionIngredients).get();

      final List<Map<String, dynamic>> ingredients = [];

      for (final doc in snapshot.docs) {
        final data = doc.data();
        final isActive = data['isActive'] as bool? ?? true;
        if (!isActive) {
          continue;
        }

        final ingredientBranchIds = <String>{
          ...List<String>.from(data['branchIds'] ?? const []),
          ...List<String>.from(data['branchids'] ?? const []),
          ...(data['branchStocks'] is Map
              ? (data['branchStocks'] as Map).keys.map((e) => e.toString())
              : const <String>[]),
        };

        if (!ingredientBranchIds.any(branchIds.contains)) {
          continue;
        }

        final branchStocks =
            data['branchStocks'] as Map<String, dynamic>? ?? {};
        double totalStock = 0.0;
        for (final branchId in branchIds) {
          totalStock += (branchStocks[branchId] as num?)?.toDouble() ?? 0.0;
        }

        if (totalStock <= 0) {
          totalStock = (data['currentStock'] as num?)?.toDouble() ?? 0.0;
        }

        if (totalStock <= 0) {
          continue;
        }

        ingredients.add({
          'id': doc.id,
          'name': (data['name'] ?? '').toString(),
          'category': (data['category'] ?? 'other').toString(),
          'unit': (data['unit'] ?? 'pcs').toString(),
          'costPerUnit': (data['costPerUnit'] as num?)?.toDouble() ?? 0.0,
          'stock': totalStock,
        });
      }

      ingredients.sort((a, b) {
        final stockCompare =
            ((b['stock'] as num?)?.toDouble() ?? 0.0).compareTo(
          (a['stock'] as num?)?.toDouble() ?? 0.0,
        );
        if (stockCompare != 0) {
          return stockCompare;
        }
        return (a['name'] as String).compareTo(b['name'] as String);
      });

      if (kDebugMode) {
        print("Final inventory ingredients: ${ingredients.length}");
        print("Sample inventory ingredients: ${ingredients.take(5).toList()}");
        print("==========================================");
      }

      return {
        'ingredients': ingredients,
        'currency': 'QAR',
        'currencyDescription': 'Qatari Riyal',
      };
    } catch (e) {
      if (kDebugMode) {
        print("Error fetching inventory ingredient context: $e");
      }
      return {'ingredients': [], 'currency': 'QAR'};
    }
  }

  // Phase 6: Anomaly Detection
  Future<Map<String, dynamic>> fetchRevenueHistory(List<String> branchIds,
      {int days = 7}) async {
    if (branchIds.isEmpty) return {};

    final now = DateTime.now();
    final startTime = DateTime(now.year, now.month, now.day - days, 0, 0, 0);

    final query = _db
        .collection(AppConstants.collectionOrders)
        .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startTime));

    final snapshot = await query.get();

    final normalizedFilterIds = branchIds
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();

    Map<String, Map<String, dynamic>> dailyStats = {};

    for (var doc in snapshot.docs) {
      final data = doc.data();

      // Branch matching for single-branch, multi-branch, and all-branch scenarios
      final List<String> docBranchIds = [];
      if (data['branchIds'] is List) {
        docBranchIds.addAll((data['branchIds'] as List)
            .map((e) => e.toString().trim().toLowerCase())
            .where((e) => e.isNotEmpty));
      }
      final singleBranch =
          (data['branchId'] ?? data['assignedBranch'])?.toString().trim().toLowerCase();
      if (singleBranch != null &&
          singleBranch.isNotEmpty &&
          !docBranchIds.contains(singleBranch)) {
        docBranchIds.add(singleBranch);
      }

      if (normalizedFilterIds.isNotEmpty &&
          !docBranchIds.any((id) => normalizedFilterIds.contains(id))) {
        continue;
      }
      final status = (data['status'] ?? '').toString().toLowerCase();
      final paymentStatus = (data['paymentStatus'] ?? '').toString().toLowerCase();

      // Look at completed/paid/delivered/served OR cancelled/refunded
      final isCompleted = [
        AppConstants.statusDelivered,
        'completed',
        AppConstants.statusPaid,
        AppConstants.statusCollected,
        'served',
        'closed',
      ].contains(status) || paymentStatus == 'paid';
      final isCancelled = ['cancelled', 'refunded', 'failed'].contains(status);

      if (!isCompleted && !isCancelled) continue;

      final tsData = data['timestamp'];
      if (tsData == null) continue;

      DateTime date;
      if (tsData is Timestamp) {
        date = tsData.toDate();
      } else if (tsData is int) {
        date = DateTime.fromMillisecondsSinceEpoch(tsData);
      } else {
        continue;
      }

      final dateStr =
          "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";

      if (!dailyStats.containsKey(dateStr)) {
        dailyStats[dateStr] = {'revenue': 0.0, 'orders': 0, 'cancelled': 0};
      }

      if (isCompleted) {
        double orderRevenue = 0.0;
        if (data['totalAmount'] != null) {
          orderRevenue = (data['totalAmount'] as num?)?.toDouble() ??
              double.tryParse(data['totalAmount'].toString()) ?? 0.0;
        } else if (data['grandTotal'] != null) {
          orderRevenue = (data['grandTotal'] as num?)?.toDouble() ??
              double.tryParse(data['grandTotal'].toString()) ?? 0.0;
        } else if (data['amount'] != null) {
          orderRevenue = (data['amount'] as num?)?.toDouble() ??
              double.tryParse(data['amount'].toString()) ?? 0.0;
        } else if (data['total'] != null) {
          orderRevenue = (data['total'] as num?)?.toDouble() ??
              double.tryParse(data['total'].toString()) ?? 0.0;
        }
        dailyStats[dateStr]!['revenue'] += orderRevenue;
        dailyStats[dateStr]!['orders'] += 1;
      } else if (isCancelled) {
        dailyStats[dateStr]!['cancelled'] += 1;
      }
    }

    return dailyStats;
  }

  /// Comprehensive Period Sales Analytics for Ask Qore business intelligence.
  /// Computes revenue, orders, AOV, top items, channel breakdown, peak hours, and branch breakdown.
  Future<Map<String, dynamic>> fetchPeriodSalesAnalytics(
    List<String> branchIds, {
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    if (branchIds.isEmpty) return {'error': 'No branches selected'};

    final query = _db
        .collection(AppConstants.collectionOrders)
        .where('timestamp', isGreaterThanOrEqualTo: Timestamp.fromDate(startDate))
        .where('timestamp', isLessThanOrEqualTo: Timestamp.fromDate(endDate));

    final snapshot = await query.get();

    final normalizedFilterIds = branchIds
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();

    double totalRevenue = 0.0;
    int totalOrders = 0;
    int totalCancelled = 0;
    final Map<String, int> itemCounts = {};
    final Map<String, double> itemRevenue = {};
    final Map<String, int> channelCounts = {};
    final Map<String, double> channelRevenue = {};
    final Map<String, int> hourCounts = {};
    final Map<String, Map<String, dynamic>> branchBreakdown = {};
    final Map<String, Map<String, dynamic>> dailyStats = {};

    for (var doc in snapshot.docs) {
      final data = doc.data();

      // Branch match
      final List<String> docBranchIds = [];
      if (data['branchIds'] is List) {
        docBranchIds.addAll((data['branchIds'] as List)
            .map((e) => e.toString().trim().toLowerCase())
            .where((e) => e.isNotEmpty));
      }
      final singleBranch =
          (data['branchId'] ?? data['assignedBranch'])?.toString().trim().toLowerCase();
      if (singleBranch != null &&
          singleBranch.isNotEmpty &&
          !docBranchIds.contains(singleBranch)) {
        docBranchIds.add(singleBranch);
      }

      if (normalizedFilterIds.isNotEmpty &&
          !docBranchIds.any((id) => normalizedFilterIds.contains(id))) {
        continue;
      }

      final status = (data['status'] ?? '').toString().toLowerCase();
      final paymentStatus = (data['paymentStatus'] ?? '').toString().toLowerCase();

      final isCancelled = ['cancelled', 'refunded', 'failed'].contains(status);
      if (isCancelled) {
        totalCancelled++;
        continue;
      }

      final isCompleted = [
        AppConstants.statusDelivered,
        'completed',
        AppConstants.statusPaid,
        AppConstants.statusCollected,
        'served',
        'closed',
      ].contains(status) || paymentStatus == 'paid';

      if (!isCompleted) continue;

      // Extract amount safely
      double orderRevenue = 0.0;
      if (data['totalAmount'] != null) {
        orderRevenue = (data['totalAmount'] as num?)?.toDouble() ??
            double.tryParse(data['totalAmount'].toString()) ?? 0.0;
      } else if (data['grandTotal'] != null) {
        orderRevenue = (data['grandTotal'] as num?)?.toDouble() ??
            double.tryParse(data['grandTotal'].toString()) ?? 0.0;
      } else if (data['amount'] != null) {
        orderRevenue = (data['amount'] as num?)?.toDouble() ??
            double.tryParse(data['amount'].toString()) ?? 0.0;
      } else if (data['total'] != null) {
        orderRevenue = (data['total'] as num?)?.toDouble() ??
            double.tryParse(data['total'].toString()) ?? 0.0;
      }

      totalRevenue += orderRevenue;
      totalOrders++;

      // Date / hour parsing
      final tsData = data['timestamp'];
      DateTime? orderTime;
      if (tsData is Timestamp) {
        orderTime = tsData.toDate();
      } else if (tsData is int) {
        orderTime = DateTime.fromMillisecondsSinceEpoch(tsData);
      }

      if (orderTime != null) {
        final dateStr =
            "${orderTime.year}-${orderTime.month.toString().padLeft(2, '0')}-${orderTime.day.toString().padLeft(2, '0')}";
        dailyStats.putIfAbsent(dateStr, () => {'revenue': 0.0, 'orders': 0});
        dailyStats[dateStr]!['revenue'] = (dailyStats[dateStr]!['revenue'] as double) + orderRevenue;
        dailyStats[dateStr]!['orders'] = (dailyStats[dateStr]!['orders'] as int) + 1;

        final hourKey = "${orderTime.hour.toString().padLeft(2, '0')}:00";
        hourCounts[hourKey] = (hourCounts[hourKey] ?? 0) + 1;
      }

      // Channel breakdown (Dine-in, Takeaway, Delivery, Talabat, etc.)
      final channel = (data['Order_type'] ?? data['orderType'] ?? data['source'] ?? 'General')
          .toString()
          .toLowerCase();
      channelCounts[channel] = (channelCounts[channel] ?? 0) + 1;
      channelRevenue[channel] = (channelRevenue[channel] ?? 0.0) + orderRevenue;

      // Branch breakdown
      final branchKey = singleBranch ?? (docBranchIds.isNotEmpty ? docBranchIds.first : 'default');
      branchBreakdown.putIfAbsent(branchKey, () => {'revenue': 0.0, 'orders': 0});
      branchBreakdown[branchKey]!['revenue'] =
          (branchBreakdown[branchKey]!['revenue'] as double) + orderRevenue;
      branchBreakdown[branchKey]!['orders'] =
          (branchBreakdown[branchKey]!['orders'] as int) + 1;

      // Item breakdown
      final items = data['items'] ?? data['cartItems'] ?? data['orderItems'] ?? [];
      if (items is List) {
        for (var item in items) {
          if (item is Map) {
            final name = (item['name'] ?? item['title'] ?? 'Unknown Item').toString();
            final qty = (item['quantity'] as num?)?.toInt() ?? 1;
            final price = (item['price'] as num?)?.toDouble() ?? 0.0;
            itemCounts[name] = (itemCounts[name] ?? 0) + qty;
            itemRevenue[name] = (itemRevenue[name] ?? 0.0) + (price * qty);
          }
        }
      }
    }

    // Top selling items
    final sortedItems = itemCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top5 = sortedItems.take(5).map((e) => {
      'name': e.key,
      'quantity': e.value,
      'revenue': (itemRevenue[e.key] ?? 0.0).toStringAsFixed(2),
    }).toList();

    // Slowest selling items
    final slowest5 = sortedItems.reversed.take(5).map((e) => {
      'name': e.key,
      'quantity': e.value,
    }).toList();

    // Best revenue day
    String? bestDayDate;
    double bestDayRevenue = 0.0;
    dailyStats.forEach((date, stats) {
      final rev = stats['revenue'] as double;
      if (rev > bestDayRevenue) {
        bestDayRevenue = rev;
        bestDayDate = date;
      }
    });

    final aov = totalOrders > 0 ? (totalRevenue / totalOrders) : 0.0;

    return {
      'totalRevenue': totalRevenue.toStringAsFixed(2),
      'totalOrders': totalOrders,
      'totalCancelled': totalCancelled,
      'averageOrderValue': aov.toStringAsFixed(2),
      'topItems': top5,
      'slowestItems': slowest5,
      'channelBreakdown': channelCounts.map((k, v) => MapEntry(k, {
        'orders': v,
        'revenue': (channelRevenue[k] ?? 0.0).toStringAsFixed(2),
      })),
      'branchBreakdown': branchBreakdown,
      'peakHours': hourCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value)),
      'bestDay': bestDayDate != null ? {'date': bestDayDate, 'revenue': bestDayRevenue.toStringAsFixed(2)} : null,
      'dailyStats': dailyStats,
    };
  }

  // --- OPTIMIZED MATH MIGRATION ---

  /// Calculates revenue trends and identifies outliers locally to save AI tokens.
  Map<String, dynamic> calculateBusinessHealthMetrics(
      Map<String, dynamic> yesterday, Map<String, dynamic> history) {
    final historyMap = history as Map<String, Map<String, dynamic>>;
    if (historyMap.isEmpty) {
      return {'trend': 'stable', 'change': 0.0, 'outliers': []};
    }

    double totalRevenue = 0.0;
    int days = historyMap.length;

    historyMap.forEach((date, stats) {
      totalRevenue += (stats['revenue'] as num).toDouble();
    });

    double avgRevenue = totalRevenue / days;
    double yesterdayRevenue = (yesterday['revenue'] as num).toDouble();
    double revenueChangePercent = avgRevenue > 0
        ? ((yesterdayRevenue - avgRevenue) / avgRevenue) * 100
        : 0.0;

    // Simple Outlier Detection (>30% deviation)
    List<Map<String, dynamic>> outliers = [];
    if (revenueChangePercent.abs() > 30) {
      outliers.add({
        'type': 'revenue',
        'metric': 'Total Revenue',
        'value': yesterdayRevenue,
        'deviation': revenueChangePercent,
        'severity': revenueChangePercent < 0 ? 'critical' : 'info',
      });
    }

    return {
      'avgRevenue': avgRevenue,
      'revenueChangePercent': revenueChangePercent,
      'outliers': outliers,
      'isHealthy': revenueChangePercent >= -10,
    };
  }

  /// Summarizes inventory status locally.
  Map<String, dynamic> summarizeInventoryStatus(
      List<Map<String, dynamic>> lowStock, Map<String, double> rates) {
    int criticalCount = 0;
    int warningCount = 0;
    List<String> criticalItems = [];

    for (var item in lowStock) {
      final current = item['currentStock'] as double;
      final rate = rates[item['name']] ?? 0.0;
      final daysLeft = rate > 0 ? (current / rate).floor() : 999;

      if (daysLeft <= 2) {
        criticalCount++;
        criticalItems.add("${item['name']} (${daysLeft}d left)");
      } else if (daysLeft <= 5) {
        warningCount++;
      }
    }

    return {
      'totalLowStock': lowStock.length,
      'criticalCount': criticalCount,
      'warningCount': warningCount,
      'criticalSummary': criticalItems.join(', '),
    };
  }

  int _levenshtein(String a, String b) {
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;

    List<int> v0 = List<int>.generate(b.length + 1, (i) => i);
    List<int> v1 = List<int>.filled(b.length + 1, 0);

    for (int i = 0; i < a.length; i++) {
      v1[0] = i + 1;
      for (int j = 0; j < b.length; j++) {
        int cost = (a[i] == b[j]) ? 0 : 1;
        v1[j + 1] = math.min(v1[j] + 1, math.min(v0[j + 1] + 1, v0[j] + cost));
      }
      for (int j = 0; j <= b.length; j++) {
        v0[j] = v1[j];
      }
    }
    return v1[b.length];
  }

  Future<Map<String, dynamic>> fetchTargetedMenuData(
      Map<String, dynamic> filters, List<String> branchIds) async {
    final contextData = await fetchMenuAndPriceContext(branchIds);
    List<Map<String, dynamic>> items =
        List<Map<String, dynamic>>.from(contextData['menu'] ?? []);

    final String? searchName = filters['search_name']?.toString().toLowerCase();
    final String? category = filters['category']?.toString().toLowerCase();
    final String? sortBy = filters['sort_by']?.toString().toLowerCase();
    final String? sortOrder = filters['sort_order']?.toString().toLowerCase();

    // ADD DEBUG SECTION
    if (kDebugMode) {
      print("=== fetchTargetedMenuData DEBUG ===");
      print("Looking for category: '$category'");
      print("Available categories in menu:");
      final uniqueCategories = items.map((item) => item['category']).toSet();
      for (var cat in uniqueCategories) {
        print("  - '$cat'");
      }
      print("Sample items with categories:");
      for (var item in items.take(5)) {
        print("  - ${item['name']}: '${item['category']}'");
      }
      print("Total items before filtering: ${items.length}");
      print("=====================================");
    }

    // Try finding by name (fuzzy) First
    if (searchName != null && searchName.isNotEmpty && searchName != 'null') {
      List<Map<String, dynamic>> scoredItems = [];
      for (var item in items) {
        final itemName = item['name'].toString().toLowerCase();

        // Exact substring
        if (itemName.contains(searchName)) {
          return {
            'items': [item],
            'total_found': 1
          };
        }

        // Fuzzy (levenshtein distance <= 3 usually means typo)
        final distance = _levenshtein(searchName, itemName);
        if (distance <= 3 ||
            itemName.split(' ').any((w) => _levenshtein(w, searchName) <= 2)) {
          item['_score'] = distance;
          scoredItems.add(item);
        }
      }

      if (scoredItems.isNotEmpty) {
        scoredItems
            .sort((a, b) => (a['_score'] as int).compareTo(b['_score'] as int));
        for (var i in scoredItems) {
          i.remove('_score');
        }
        return {
          'items': scoredItems.take(3).toList(),
          'total_found': scoredItems.length,
          'fuzzy_match': true
        };
      } else {
        return {
          'items': [],
          'total_found': 0,
          'error': "Item not found in menu"
        };
      }
    }

    // Filter by Category - IMPROVED VERSION
    if (category != null && category != 'null') {
      if (kDebugMode) {
        print("Filtering by category: '$category'");
      }

      final filtered = items.where((e) {
        final itemCategory = e['category']?.toString().toLowerCase();
        if (itemCategory == null ||
            itemCategory.isEmpty ||
            itemCategory == 'uncategorized') {
          return false;
        }

        if (kDebugMode) {
          print("Comparing '$category' with '$itemCategory'");
        }

        // Exact match
        if (itemCategory == category) return true;

        // Contains match (both directions)
        if (itemCategory.contains(category) ||
            category.contains(itemCategory)) {
          return true;
        }

        // Handle common category synonyms
        final categoryMappings = {
          'appetizer': ['starter', 'snack', 'appetizer', 'appetiser'],
          'starter': ['appetizer', 'snack', 'starter', 'appetiser'],
          'main course': [
            'main',
            'course',
            'entree',
            'curry',
            'biryani',
            'masala'
          ],
          'main': ['main course', 'entree', 'curry', 'biryani', 'masala'],
          'beverage': ['drink', 'beverage', 'juice', 'soda', 'beverages'],
          'drink': ['beverage', 'juice', 'soda', 'beverages'],
          'dessert': ['sweet', 'dessert', 'ice cream', 'desserts'],
          'sweet': ['dessert', 'ice cream', 'desserts'],
        };

        final synonyms = categoryMappings[category] ?? [];
        for (var synonym in synonyms) {
          if (itemCategory.contains(synonym)) return true;
        }

        // Check if any word in category matches any word in item category
        final categoryWords = category.split(' ');
        final itemWords = itemCategory.split(' ');
        for (var catWord in categoryWords) {
          if (catWord.length > 2) {
            // Skip very short words
            for (var itemWord in itemWords) {
              if (itemWord.contains(catWord) || catWord.contains(itemWord)) {
                return true;
              }
            }
          }
        }

        return false;
      }).toList();

      if (kDebugMode) {
        print("Found ${filtered.length} items in category '$category'");
        if (filtered.isNotEmpty) {
          print("Matching items:");
          for (var item in filtered.take(3)) {
            print("  - ${item['name']} (${item['category']})");
          }
        }
      }

      if (filtered.isNotEmpty) {
        items = filtered;
      } else {
        // Show available categories for better error message
        final availableCategories = items
            .map((item) => item['category'])
            .where((cat) =>
                cat != null &&
                cat.toString().isNotEmpty &&
                cat.toString().toLowerCase() != 'uncategorized')
            .toSet()
            .toList();

        if (kDebugMode) {
          print(
              "No items found for category '$category'. Available: $availableCategories");
        }

        return {
          'items': [],
          'total_found': 0,
          'error':
              "No '$category' items found. Available categories: ${availableCategories.join(', ')}"
        };
      }
    }

    // Sorting
    if (sortBy == 'price') {
      items.sort((a, b) {
        final pa = (a['price'] as num).toDouble();
        final pb = (b['price'] as num).toDouble();
        return sortOrder == 'lowest' ? pa.compareTo(pb) : pb.compareTo(pa);
      });
    }

    if (kDebugMode) {
      print("Final filtered and sorted items: ${items.length}");
      print(
          "Top 5 items: ${items.take(5).map((item) => '${item['name']} - QAR ${item['price']} (${item['category']})').toList()}");
    }

    // Limit returned items to save tokens (Top 5 is enough)
    return {
      'items': items.take(5).toList(),
      'total_found': items.length,
    };
  }

  /// Fetches perishable ingredients that are expired or expiring soon for the given branches
  Future<Map<String, dynamic>> fetchExpiringIngredients(List<String> branchIds,
      {int days = 7}) async {
    if (branchIds.isEmpty) return {'expired': [], 'expiringSoon': []};

    try {
      final snapshot =
          await _db.collection(AppConstants.collectionIngredients).get();

      final List<Map<String, dynamic>> expiredItems = [];
      final List<Map<String, dynamic>> expiringSoonItems = [];

      final now = DateTime.now();

      for (final doc in snapshot.docs) {
        if (!doc.exists) continue;
        final ingredient = IngredientModel.fromFirestore(
            doc as DocumentSnapshot<Map<String, dynamic>>);
        if (!ingredient.isActive || !ingredient.isPerishable) continue;

        // Check if ingredient belongs to user's branchIds
        final validRequestedBranches = branchIds
            .where((bId) => ingredient.branchIds.contains(bId))
            .toList();
        if (validRequestedBranches.isEmpty) continue;

        double expiredQty = 0.0;
        double soonQty = 0.0;
        DateTime? earliestSoonDate;

        for (final bId in validRequestedBranches) {
          final batches = ingredient.branchExpiryBatches[bId] ?? const [];
          final stats = PerishableBatchUtils.stats(batches,
              now: now, expiringSoonDays: days);

          expiredQty += stats.expiredQuantity;
          soonQty += stats.expiringSoonQuantity;
          if (stats.earliestExpiryDate != null) {
            if (earliestSoonDate == null ||
                stats.earliestExpiryDate!.isBefore(earliestSoonDate)) {
              earliestSoonDate = stats.earliestExpiryDate;
            }
          }
        }

        if (expiredQty > 0) {
          expiredItems.add({
            'name': ingredient.name,
            'unit': ingredient.unit,
            'quantity': expiredQty,
            'category': ingredient.category,
          });
        }

        if (soonQty > 0) {
          expiringSoonItems.add({
            'name': ingredient.name,
            'unit': ingredient.unit,
            'quantity': soonQty,
            'earliestExpiry':
                earliestSoonDate?.toIso8601String().split('T')[0],
            'daysRemaining': earliestSoonDate?.difference(now).inDays,
            'category': ingredient.category,
          });
        }
      }

      // Sort expiring soon items by days remaining
      expiringSoonItems.sort((a, b) {
        final da = a['daysRemaining'] as int? ?? 999;
        final db = b['daysRemaining'] as int? ?? 999;
        return da.compareTo(db);
      });

      return {
        'expired': expiredItems,
        'expiringSoon': expiringSoonItems,
      };
    } catch (e) {
      if (kDebugMode) {
        print("Error fetching expiring ingredients: $e");
      }
      return {'expired': [], 'expiringSoon': []};
    }
  }

  /// Fetches waste entries from the waste_entries collection for the given branchIds
  Future<Map<String, dynamic>> fetchWasteSummary(List<String> branchIds,
      {DateTime? startDate, DateTime? endDate}) async {
    if (branchIds.isEmpty) {
      return {'totalLoss': 0.0, 'wasteCount': 0, 'items': []};
    }

    try {
      final targetStart =
          startDate ?? DateTime(DateTime.now().year, DateTime.now().month, 1);
      final targetEnd = endDate ?? DateTime.now();

      Query query = _db.collection(AppConstants.collectionWasteEntries);
      if (branchIds.isNotEmpty) {
        if (branchIds.length <= 10) {
          query = query.where('branchIds', arrayContainsAny: branchIds);
        }
      }

      final snapshot = await query.get();

      double totalLoss = 0.0;
      int wasteCount = 0;
      Map<String, double> itemLosses = {};
      Map<String, double> itemQuantities = {};
      Map<String, String> itemUnits = {};
      List<Map<String, dynamic>> itemsList = [];

      for (var doc in snapshot.docs) {
        final data = doc.data() as Map<String, dynamic>;
        final ts = data['wasteDate'];
        if (ts is Timestamp) {
          final d = ts.toDate();
          if (d.isAfter(targetStart) &&
              d.isBefore(targetEnd.add(const Duration(days: 1)))) {
            final loss = (data['estimatedLoss'] as num?)?.toDouble() ?? 0.0;
            final qty = (data['quantity'] as num?)?.toDouble() ?? 0.0;
            final name = (data['itemName'] ?? 'Unknown Item').toString();
            final unit = (data['unit'] ?? '').toString();

            totalLoss += loss;
            wasteCount++;
            itemLosses[name] = (itemLosses[name] ?? 0.0) + loss;
            itemQuantities[name] = (itemQuantities[name] ?? 0.0) + qty;
            itemUnits[name] = unit;
          }
        }
      }

      itemLosses.forEach((name, loss) {
        itemsList.add({
          'name': name,
          'quantity': itemQuantities[name],
          'unit': itemUnits[name],
          'loss': loss,
        });
      });

      // Sort items by loss descending
      itemsList.sort((a, b) => (b['loss'] as double).compareTo(a['loss'] as double));

      return {
        'totalLoss': totalLoss,
        'wasteCount': wasteCount,
        'items': itemsList.take(5).toList(),
        'periodStr':
            '${targetStart.toString().substring(0, 10)} to ${targetEnd.toString().substring(0, 10)}'
      };
    } catch (e) {
      if (kDebugMode) {
        print("Error fetching waste summary: $e");
      }
      return {'totalLoss': 0.0, 'wasteCount': 0, 'items': []};
    }
  }
}

