// lib/Widgets/BusinessPerformancePanel.dart
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../constants.dart';
import '../Models/IngredientModel.dart';
import '../utils/currency_formatter.dart';
import '../theme/app_theme_tokens.dart';

class BusinessPerformancePanel extends StatelessWidget {
  final List<String> branchIds;
  final bool isMobile;
  final Color? primaryColor;
  final Color surfaceColor;
  final Color textColor;

  const BusinessPerformancePanel({
    super.key,
    required this.branchIds,
    this.isMobile = false,
    this.primaryColor,
    this.surfaceColor = Colors.white,
    this.textColor = Colors.black87,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final accent = primaryColor ?? colors.primary;
    final today = DateTime.now();
    final startOfDay = DateTime(today.year, today.month, today.day);

    Query<Map<String, dynamic>> ordersQuery = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
        .orderBy('timestamp', descending: true);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        ordersQuery =
            ordersQuery.where('branchIds', arrayContains: branchIds.first);
      } else {
        ordersQuery = ordersQuery.where('branchIds',
            arrayContainsAny: branchIds.take(10).toList());
      }
    }

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: ordersQuery.limit(500).snapshots(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return Center(child: CircularProgressIndicator(color: accent));
        }

        final orders = snapshot.data!.docs;

        double totalRevenue = 0;
        int completed = 0;
        int cancelled = 0;
        Map<int, int> ordersByHour = {};

        for (var doc in orders) {
          final data = doc.data();
          final status = (data['status']?.toString() ?? '').toLowerCase();
          final amount = (data['totalAmount'] as num?)?.toDouble() ?? 0;
          final ts = data['timestamp'] as Timestamp?;

          if (status == 'cancelled' || status == 'refunded') {
            cancelled++;
          } else {
            totalRevenue += amount;
            completed++;
          }

          if (ts != null) {
            final h = ts.toDate().hour;
            ordersByHour[h] = (ordersByHour[h] ?? 0) + 1;
          }
        }

        final totalOrders = orders.length;
        final avgOrderValue = completed > 0 ? (totalRevenue / completed) : 0.0;
        final cancelRate =
            totalOrders > 0 ? (cancelled / totalOrders * 100) : 0.0;

        int peakHour = 0;
        int maxOrders = 0;
        ordersByHour.forEach((h, c) {
          if (c > maxOrders) {
            maxOrders = c;
            peakHour = h;
          }
        });

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 16),
              child: Text(
                'Business Performance (Today)',
                style: TextStyle(
                    fontSize: isMobile ? 18 : 20,
                    fontWeight: FontWeight.bold,
                    color: textColor),
              ),
            ),
            Container(
              padding: EdgeInsets.all(isMobile ? 16 : 24),
              decoration: BoxDecoration(
                color: surfaceColor,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? Colors.white.withOpacity(0.08)
                        : Colors.black.withOpacity(0.07)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.06),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isMobile)
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _buildStatCard(
                            'Avg Order',
                            CurrencyFormatter.format(avgOrderValue),
                            Icons.receipt_long,
                            Colors.blue),
                        _buildStatCard(
                            'Cancel Rate',
                            '${cancelRate.toStringAsFixed(1)}%',
                            Icons.cancel_outlined,
                            Colors.red),
                        _buildStatCard('Peak Hour', '$peakHour:00',
                            Icons.access_time, Colors.orange),
                      ]
                          .map((c) => SizedBox(
                              width:
                                  (MediaQuery.of(context).size.width - 60) / 2,
                              child: c))
                          .toList(),
                    )
                  else
                    Row(
                      children: [
                        Expanded(
                            child: _buildStatCard(
                                'Avg Order Value',
                                CurrencyFormatter.format(avgOrderValue),
                                Icons.receipt_long,
                                Colors.blue)),
                        const SizedBox(width: 16),
                        Expanded(
                            child: _buildStatCard(
                                'Cancel Rate',
                                '${cancelRate.toStringAsFixed(1)}%',
                                Icons.cancel_outlined,
                                Colors.red)),
                        const SizedBox(width: 16),
                        Expanded(
                            child: _buildStatCard(
                                'Peak Hour',
                                '$peakHour:00 ($maxOrders orders)',
                                Icons.access_time,
                                Colors.orange)),
                      ],
                    ),
                  const SizedBox(height: 20),
                  // ✅ FIX: Pass today's orders for accurate COGS-based margin
                  _buildInventoryAndMarginPanel(orders),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildStatCard(
      String title, String value, IconData icon, Color iconColor) {
    return Container(
      padding: EdgeInsets.all(isMobile ? 12 : 16),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.withOpacity(0.2)),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.02),
              blurRadius: 4,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                    color: iconColor.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8)),
                child: Icon(icon, size: 16, color: iconColor),
              ),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(title,
                      style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey[600],
                          fontWeight: FontWeight.w600))),
            ],
          ),
          const SizedBox(height: 12),
          Text(value,
              style: TextStyle(
                  fontSize: isMobile ? 18 : 22,
                  fontWeight: FontWeight.bold,
                  color: textColor)),
        ],
      ),
    );
  }

  /// ✅ FIXED: Pass today's orders to compute real-time COGS + gross margin.
  Widget _buildInventoryAndMarginPanel(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> orders) {
    return FutureBuilder<List<dynamic>>(
      future: Future.wait([
        _fetchOutAndLowStock(),
        _fetchTodayMargin(orders),
      ]),
      builder: (context, snapshot) {
        final accent = primaryColor ?? context.appColors.primary;
        if (!snapshot.hasData) {
          return const SizedBox(
              height: 60, child: Center(child: CircularProgressIndicator()));
        }

        final stockInfo = snapshot.data![0] as Map<String, int>;
        final marginData = snapshot.data![1] as _MarginData;
        final outStock = stockInfo['out'] ?? 0;
        final lowStock = stockInfo['low'] ?? 0;

        return Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: EdgeInsets.all(isMobile ? 12 : 16),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: accent.withValues(alpha: 0.2)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.inventory_2,
                            color: accent, size: isMobile ? 24 : 32),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Inventory Alerts',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: accent)),
                              const SizedBox(height: 4),
                              Text(
                                  '$outStock Out of Stock • $lowStock Low Stock',
                                  style: TextStyle(
                                      fontSize: isMobile ? 13 : 15,
                                      fontWeight: FontWeight.w600,
                                      color: textColor)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Container(
                    padding: EdgeInsets.all(isMobile ? 12 : 16),
                    decoration: BoxDecoration(
                      color: Colors.green.withOpacity(0.05),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.green.withOpacity(0.2)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.trending_up,
                            color: Colors.green, size: isMobile ? 24 : 32),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Gross Margin (Today)',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.green)),
                              const SizedBox(height: 4),
                              Text(
                                marginData.hasData
                                    ? '${marginData.grossMarginPct.toStringAsFixed(1)}%'
                                    : 'N/A',
                                style: TextStyle(
                                    fontSize: isMobile ? 13 : 15,
                                    fontWeight: FontWeight.w600,
                                    color: textColor),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (marginData.hasData) ...[
              const SizedBox(height: 12),
              Container(
                padding: EdgeInsets.all(isMobile ? 10 : 14),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accent.withValues(alpha: 0.15)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _buildMiniStat(
                          'Revenue',
                          CurrencyFormatter.format(marginData.totalRevenue),
                          Colors.blue),
                    ),
                    _buildDivider(),
                    Expanded(
                      child: _buildMiniStat(
                          'COGS',
                          CurrencyFormatter.format(marginData.totalCogs),
                          Colors.orange),
                    ),
                    _buildDivider(),
                    Expanded(
                      child: _buildMiniStat(
                          'Gross Profit',
                          CurrencyFormatter.format(marginData.grossProfit),
                          marginData.grossProfit >= 0
                              ? Colors.green
                              : Colors.red),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildDivider() => Container(
        width: 1,
        height: 40,
        margin: const EdgeInsets.symmetric(horizontal: 8),
        color: Colors.grey.withOpacity(0.2),
      );

  Widget _buildMiniStat(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(label,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: color.withOpacity(0.8),
                letterSpacing: 0.5)),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value,
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w900, color: color)),
        ),
      ],
    );
  }

  Future<Map<String, int>> _fetchOutAndLowStock() async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionIngredients)
          .get();

      int outStock = 0;
      int lowStock = 0;
      final effectiveBranchIds = branchIds.isNotEmpty ? branchIds : ['default'];

      for (var doc in snap.docs) {
        final ingredient = IngredientModel.fromFirestore(
            doc as DocumentSnapshot<Map<String, dynamic>>);

        if (ingredient.isOutOfStockInAnyBranch(effectiveBranchIds)) {
          outStock++;
        } else if (ingredient.isLowStockInAnyBranch(effectiveBranchIds)) {
          lowStock++;
        }
      }
      return {'out': outStock, 'low': lowStock};
    } catch (_) {
      return {'out': 0, 'low': 0};
    }
  }

  /// ✅ FIX: Compute real COGS from dishCost on menu_items for today's orders.
  /// Uses the already-streamed orders to avoid an extra Firestore read.
  Future<_MarginData> _fetchTodayMargin(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> orders) async {
    try {
      if (orders.isEmpty) return _MarginData.empty();

      // Collect all unique menuItemIds from completed orders
      const completedStatuses = {
        'delivered',
        'paid',
        'completed',
        'collected',
        'done',
        'served'
      };
      final Map<String, int> itemQtyMap = {};
      double totalRevenue = 0;

      for (final doc in orders) {
        final data = doc.data();
        final status = (data['status']?.toString() ?? '').toLowerCase();
        if (!completedStatuses.contains(status)) continue;

        totalRevenue += (data['totalAmount'] as num?)?.toDouble() ?? 0.0;

        final rawItems = data['items'] ?? data['orderItems'] ?? [];
        final items = rawItems is List ? rawItems : [];
        for (final rawItem in items) {
          if (rawItem is! Map) continue;
          final item = Map<String, dynamic>.from(rawItem);
          final menuItemId =
              (item['menuItemId'] ?? item['itemId'] ?? '').toString();
          if (menuItemId.isEmpty) continue;
          final qty = (item['quantity'] as num?)?.toInt() ?? 1;
          itemQtyMap[menuItemId] = (itemQtyMap[menuItemId] ?? 0) + qty;
        }
      }

      if (itemQtyMap.isEmpty) return _MarginData.empty();

      // ✅ Fetch dishCost from menu_items (in batches of 30 — Firestore 'in' limit)
      final menuItemIds = itemQtyMap.keys.toList();
      final Map<String, double> dishCostMap = {};

      const chunkSize = 30;
      for (int i = 0; i < menuItemIds.length; i += chunkSize) {
        final chunk = menuItemIds.sublist(
            i,
            i + chunkSize > menuItemIds.length
                ? menuItemIds.length
                : i + chunkSize);
        final snaps = await Future.wait(
          chunk.map((id) => FirebaseFirestore.instance
              .collection(AppConstants.collectionMenuItems)
              .doc(id)
              .get()),
        );
        for (final s in snaps) {
          if (s.exists) {
            dishCostMap[s.id] =
                (s.data()?['dishCost'] as num?)?.toDouble() ?? 0.0;
          }
        }
      }

      double totalCogs = 0;
      itemQtyMap.forEach((menuItemId, qty) {
        totalCogs += (dishCostMap[menuItemId] ?? 0.0) * qty;
      });

      if (totalRevenue <= 0 && totalCogs <= 0) return _MarginData.empty();

      return _MarginData(
        totalRevenue: totalRevenue,
        totalCogs: totalCogs,
        grossProfit: totalRevenue - totalCogs,
        grossMarginPct: totalRevenue > 0
            ? ((totalRevenue - totalCogs) / totalRevenue) * 100
            : 0,
        hasData: true,
      );
    } catch (_) {
      return _MarginData.empty();
    }
  }
}

class _MarginData {
  final double totalRevenue;
  final double totalCogs;
  final double grossProfit;
  final double grossMarginPct;
  final bool hasData;

  const _MarginData({
    required this.totalRevenue,
    required this.totalCogs,
    required this.grossProfit,
    required this.grossMarginPct,
    required this.hasData,
  });

  factory _MarginData.empty() => const _MarginData(
        totalRevenue: 0,
        totalCogs: 0,
        grossProfit: 0,
        grossMarginPct: 0,
        hasData: false,
      );
}
