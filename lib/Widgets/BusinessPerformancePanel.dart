// lib/Widgets/BusinessPerformancePanel.dart
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../constants.dart';
import '../Models/IngredientModel.dart';
import '../Widgets/OrderService.dart';
import '../Widgets/TimeUtils.dart';
import '../services/inventory/inventory_branch_query_helper.dart';
import '../utils/currency_formatter.dart';
import '../utils/safe_firestore_value.dart';
import '../theme/app_theme_tokens.dart';

class BusinessPerformancePanel extends StatelessWidget {
  final List<String> branchIds;
  final bool isMobile;
  final Color? primaryColor;
  final Color surfaceColor;
  final Color textColor;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>>? ordersOverride;
  final bool isOrdersLoading;
  final Object? ordersError;
  final bool showSalesStats;
  final bool showInventoryAlerts;
  final bool showMarginStats;
  final String? periodLabel;

  const BusinessPerformancePanel({
    super.key,
    required this.branchIds,
    this.isMobile = false,
    this.primaryColor,
    this.surfaceColor = Colors.white,
    this.textColor = Colors.black87,
    this.ordersOverride,
    this.isOrdersLoading = false,
    this.ordersError,
    this.showSalesStats = true,
    this.showInventoryAlerts = true,
    this.showMarginStats = true,
    this.periodLabel,
  });

  @override
  Widget build(BuildContext context) {
    final startOfDay = TimeUtils.getBusinessStartDateTime();

    if (ordersOverride != null || isOrdersLoading || ordersError != null) {
      return _buildContent(
        context,
        ordersOverride ?? const <QueryDocumentSnapshot<Map<String, dynamic>>>[],
        isLoading: isOrdersLoading,
        error: ordersError,
      );
    }

    final ordersQuery = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where('timestamp',
            isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
        .orderBy('timestamp', descending: true);

    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream: _ordersStream(ordersQuery, branchIds),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildContent(
            context,
            const <QueryDocumentSnapshot<Map<String, dynamic>>>[],
            error: snapshot.error,
          );
        }
        if (!snapshot.hasData || snapshot.data == null) {
          return _buildContent(
            context,
            const <QueryDocumentSnapshot<Map<String, dynamic>>>[],
            isLoading: true,
          );
        }

        return _buildContent(context, snapshot.data ?? const []);
      },
    );
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _ordersStream(
    Query<Map<String, dynamic>> base,
    List<String> rawBranchIds,
  ) {
    final scoped = rawBranchIds
        .map((id) => id.trim())
        .where((id) {
          if (id.isEmpty) return false;
          final lower = id.toLowerCase();
          return lower != 'all' &&
              lower != '*' &&
              lower != '__all_branches__';
        })
        .toSet()
        .toList(growable: false)
      ..sort();

    if (scoped.isEmpty) {
      return base.limit(500).snapshots().map((snapshot) => snapshot.docs);
    }

    final queries = <Query<Map<String, dynamic>>>[];
    for (var i = 0; i < scoped.length; i += 10) {
      final end = i + 10 > scoped.length ? scoped.length : i + 10;
      final chunk = scoped.sublist(i, end);
      queries.add(
        (chunk.length == 1
                ? base.where('branchIds', arrayContains: chunk.first)
                : base.where('branchIds', arrayContainsAny: chunk))
            .limit(500),
      );
    }

    if (queries.length == 1) {
      return queries.first.snapshots().map((snapshot) => snapshot.docs);
    }

    final controller =
        StreamController<List<QueryDocumentSnapshot<Map<String, dynamic>>>>();
    final latest = <int, QuerySnapshot<Map<String, dynamic>>>{};
    final subscriptions =
        <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];

    void emit() {
      final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
      for (final snapshot in latest.values) {
        for (final doc in snapshot.docs) {
          byId[doc.id] = doc;
        }
      }
      final docs = byId.values.toList(growable: false)
        ..sort((a, b) {
          final aTs = _timestampMillis(a.data()['timestamp']);
          final bTs = _timestampMillis(b.data()['timestamp']);
          return bTs.compareTo(aTs);
        });
      if (!controller.isClosed) controller.add(docs);
    }

    for (var i = 0; i < queries.length; i++) {
      subscriptions.add(
        queries[i].snapshots().listen(
          (snapshot) {
            latest[i] = snapshot;
            emit();
          },
          onError: (error, stackTrace) {
            if (!controller.isClosed) controller.addError(error, stackTrace);
          },
        ),
      );
    }

    controller.onCancel = () async {
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    };

    return controller.stream;
  }

  int _timestampMillis(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num) return value.toInt();
    return DateTime.tryParse(value?.toString() ?? '')?.millisecondsSinceEpoch ??
        0;
  }

  Widget _buildContent(
    BuildContext context,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> orders, {
    bool isLoading = false,
    Object? error,
  }) {
    final colors = context.appColors;
    final accent = primaryColor ?? colors.primary;

    double totalRevenue = 0;
    int completed = 0;
    int cancelled = 0;
    Map<int, int> ordersByHour = {};

    if (!isLoading && error == null) {
      for (var doc in orders) {
        final data = doc.data();
        final status = AppConstants.normalizeStatus(
          (data['status'] ?? data['orderStatus'] ?? '').toString(),
        ).toLowerCase().trim();
        final tsDate =
            SafeFirestoreValue.timestamp(data['timestamp'] ?? data['createdAt']);

        if (const {
          'cancelled',
          'canceled',
          'refunded',
          'void',
          'voided',
          'rejected',
        }.contains(status)) {
          cancelled++;
        } else if (AppConstants.isRevenueOrder(data)) {
          totalRevenue += OrderService.orderRevenueAmount(data);
          completed++;
        }

        if (tsDate != null) {
          final h = TimeUtils.getRestaurantTime(tsDate).hour;
          ordersByHour[h] = (ordersByHour[h] ?? 0) + 1;
        }
      }
    }

    final totalOrders = orders.length;
    final avgOrderValue = completed > 0 ? (totalRevenue / completed) : 0.0;
    final cancelRate = totalOrders > 0 ? (cancelled / totalOrders * 100) : 0.0;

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
            'Business Performance (${periodLabel ?? 'Today'})',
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
              if (error != null) ...[
                _buildPanelNotice(
                  context,
                  'Business performance could not refresh. Showing safe defaults.',
                  Colors.orange,
                ),
                const SizedBox(height: 14),
              ] else if (isLoading) ...[
                SizedBox(
                  height: 28,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: accent,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Loading performance...',
                        style: TextStyle(
                          color: textColor.withValues(alpha: 0.7),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],
              if (showSalesStats && isMobile)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final available = constraints.maxWidth;
                    final cardWidth = available >= 360
                        ? ((available - 12) / 2).floorToDouble()
                        : available;
                    return Wrap(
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
                            '${cancelRate.toStringAsFixed(3)}%',
                            Icons.cancel_outlined,
                            Colors.red),
                        _buildStatCard('Peak Hour', '$peakHour:00',
                            Icons.access_time, Colors.orange),
                      ]
                          .map((card) => SizedBox(
                                width: cardWidth,
                                child: card,
                              ))
                          .toList(),
                    );
                  },
                )
              else if (showSalesStats)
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
                            '${cancelRate.toStringAsFixed(3)}%',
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
              if (showInventoryAlerts || showMarginStats) ...[
                if (showSalesStats) const SizedBox(height: 20),
                // ✅ FIX: Pass today's orders for accurate COGS-based margin
                _buildInventoryAndMarginPanel(
                  error == null && !isLoading
                      ? orders
                      : const <QueryDocumentSnapshot<Map<String, dynamic>>>[],
                ),
              ],
            ],
          ),
        ),
      ],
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
    if (!showInventoryAlerts && !showMarginStats) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<List<dynamic>>(
      future: Future.wait([
        showInventoryAlerts
            ? _fetchOutAndLowStock()
            : Future<Map<String, int>>.value(const {'out': 0, 'low': 0}),
        showMarginStats
            ? _fetchTodayMargin(orders)
            : Future<_MarginData>.value(_MarginData.empty()),
      ]),
      builder: (context, snapshot) {
        final accent = primaryColor ?? context.appColors.primary;
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
              height: 60, child: Center(child: CircularProgressIndicator()));
        }

        final raw = snapshot.data;
        final hasError = snapshot.hasError || raw == null || raw.length < 2;
        final stockInfo = !hasError && raw[0] is Map
            ? Map<String, int>.from(raw[0] as Map)
            : const <String, int>{'out': 0, 'low': 0};
        final marginData = !hasError && raw[1] is _MarginData
            ? raw[1] as _MarginData
            : _MarginData.empty();
        final outStock = stockInfo['out'] ?? 0;
        final lowStock = stockInfo['low'] ?? 0;

        return Column(
          children: [
            if (hasError) ...[
              _buildPanelNotice(
                context,
                'Inventory and margin details are temporarily unavailable.',
                Colors.orange,
              ),
              const SizedBox(height: 12),
            ],
            if (isMobile)
              Column(
                children: [
                  if (showInventoryAlerts)
                    Container(
                      width: double.infinity,
                      padding: EdgeInsets.all(isMobile ? 12 : 16),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(12),
                        border:
                            Border.all(color: accent.withValues(alpha: 0.2)),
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
                  if (showInventoryAlerts && showMarginStats)
                    const SizedBox(height: 12),
                  if (showMarginStats)
                    Container(
                      width: double.infinity,
                      padding: EdgeInsets.all(isMobile ? 12 : 16),
                      decoration: BoxDecoration(
                        color: Colors.green.withOpacity(0.05),
                        borderRadius: BorderRadius.circular(12),
                        border:
                            Border.all(color: Colors.green.withOpacity(0.2)),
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
                                      ? '${marginData.grossMarginPct.toStringAsFixed(3)}%'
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
                ],
              )
            else
              Row(
                children: [
                  if (showInventoryAlerts)
                    Expanded(
                      child: Container(
                        padding: EdgeInsets.all(isMobile ? 12 : 16),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: accent.withValues(alpha: 0.2)),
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
                  if (showInventoryAlerts && showMarginStats)
                    const SizedBox(width: 16),
                  if (showMarginStats)
                    Expanded(
                      child: Container(
                        padding: EdgeInsets.all(isMobile ? 12 : 16),
                        decoration: BoxDecoration(
                          color: Colors.green.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: Colors.green.withOpacity(0.2)),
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
                                        ? '${marginData.grossMarginPct.toStringAsFixed(3)}%'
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
            if (showMarginStats && marginData.hasData) ...[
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

  Widget _buildPanelNotice(BuildContext context, String text, Color color) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, color: color, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: textColor.withValues(alpha: 0.78),
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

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
      final effectiveBranchIds = branchIds;
      final docs = await InventoryBranchQueryHelper.getBranchDocs(
        baseQuery: FirebaseFirestore.instance
            .collection(AppConstants.collectionIngredients),
        branchIds: effectiveBranchIds,
        isSuperAdmin: effectiveBranchIds.isEmpty,
      );

      int outStock = 0;
      int lowStock = 0;

      for (var doc in docs) {
        final ingredient = IngredientModel.fromFirestore(doc);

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
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day);
      final end = DateTime(now.year, now.month, now.day, 23, 59, 59);

      // 1. Fetch Today's Waste Loss (branch-scoped)
      double wasteLoss = 0.0;
      try {
        final wasteBase = FirebaseFirestore.instance
            .collection(AppConstants.collectionWasteEntries);
        List<QueryDocumentSnapshot<Map<String, dynamic>>> wasteDocs;
        try {
          wasteDocs = await InventoryBranchQueryHelper.getBranchDocs(
            baseQuery: wasteBase
                .where('wasteDate',
                    isGreaterThanOrEqualTo: Timestamp.fromDate(start))
                .where('wasteDate', isLessThanOrEqualTo: Timestamp.fromDate(end)),
            branchIds: branchIds,
            isSuperAdmin: branchIds.isEmpty,
          );
        } catch (_) {
          wasteDocs = await InventoryBranchQueryHelper.getBranchDocs(
            baseQuery: wasteBase,
            branchIds: branchIds,
            isSuperAdmin: branchIds.isEmpty,
          );
        }

        for (final doc in wasteDocs) {
          final wData = doc.data();
          final ts = wData['wasteDate'];
          if (ts is Timestamp) {
            final dt = ts.toDate();
            if (dt.isBefore(start) || dt.isAfter(end)) continue;
          }
          if (branchIds.isNotEmpty) {
            final wasteBranches = (wData['branchIds'] as List? ?? const [])
                .map((id) => id.toString().trim())
                .toSet();
            if (wasteBranches.isEmpty ||
                !wasteBranches.any(branchIds.contains)) {
              continue;
            }
          }
          final loss = (wData['estimatedLoss'] ??
              wData['totalCost'] ??
              wData['lossAmount'] ??
              0.0) as num;
          wasteLoss += loss.toDouble();
        }
      } catch (_) {}

      if (orders.isEmpty) {
        if (wasteLoss > 0) {
          return _MarginData(
            totalRevenue: 0.0,
            totalCogs: wasteLoss,
            grossProfit: -wasteLoss,
            grossMarginPct: 0.0,
            hasData: true,
          );
        }
        return _MarginData.empty();
      }

      // Collect all unique menuItemIds from completed orders
      const completedStatuses = {
        'delivered',
        'paid',
        'completed',
        'collected',
        'done',
        'served',
        'pickedup'
      };
      final Map<String, double> itemQtyMap = {};
      double totalRevenue = 0;
      double totalCogs = 0;

      for (final doc in orders) {
        final data = doc.data();
        final status = (data['status']?.toString() ?? '').toLowerCase();
        final isExchange = data['isExchange'] == true;
        final isBillable = completedStatuses.contains(status) ||
            (isExchange && status == 'preparing');
        if (!isBillable) continue;

        totalRevenue += _safeDouble(data['totalAmount'] ?? data['grandTotal'] ?? data['amount']);

        final rawItems = data['items'] ?? data['orderItems'] ?? [];
        final items = rawItems is List ? rawItems : [];
        for (final rawItem in items) {
          if (rawItem is! Map) continue;
          final item = Map<String, dynamic>.from(rawItem);
          final menuItemId =
              (item['menuItemId'] ?? item['itemId'] ?? item['productId'] ?? item['id'] ?? '').toString().trim();
          final qty = _safeDouble(item['quantity']);
          final safeQty = qty > 0 ? qty : 1.0;

          // Check if order item has snapshotted cost
          double itemCostSnapshot = 0.0;
          final snapshotFields = [
            'dishCost',
            'recipeCost',
            'costOfDish',
            'foodCost',
            'unitCost',
            'costPerUnit',
            'cost',
          ];
          for (final field in snapshotFields) {
            if (item.containsKey(field)) {
              final val = _safeDouble(item[field]);
              if (val > 0) {
                itemCostSnapshot = val;
                break;
              }
            }
          }

          if (itemCostSnapshot > 0) {
            totalCogs += itemCostSnapshot * safeQty;
          } else if (menuItemId.isNotEmpty) {
            itemQtyMap[menuItemId] = (itemQtyMap[menuItemId] ?? 0.0) + safeQty;
          }
        }
      }

      // 2. Fetch missing dishCosts from database fallback
      if (itemQtyMap.isNotEmpty) {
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
              final mData = s.data();
              double c = 0.0;
              final mCostFields = ['dishCost', 'recipeCost', 'costOfDish', 'foodCost', 'cost'];
              for (final f in mCostFields) {
                if (mData != null && mData.containsKey(f)) {
                  final val = _safeDouble(mData[f]);
                  if (val > 0) {
                    c = val;
                    break;
                  }
                }
              }

              if (c > 0) {
                dishCostMap[s.id] = c;
              } else {
                // Fetch recipe fallback
                try {
                  final rSnap = await FirebaseFirestore.instance
                      .collection(AppConstants.collectionRecipes)
                      .where('linkedMenuItemId', isEqualTo: s.id)
                      .limit(1)
                      .get();
                  if (rSnap.docs.isNotEmpty) {
                    final rData = rSnap.docs.first.data();
                    final rCostFields = ['totalCost', 'dishCost', 'cost'];
                    for (final rf in rCostFields) {
                      if (rData.containsKey(rf)) {
                        final rVal = _safeDouble(rData[rf]);
                        if (rVal > 0) {
                          dishCostMap[s.id] = rVal;
                          break;
                        }
                      }
                    }
                  }
                } catch (_) {}
              }
            }
          }
        }

        itemQtyMap.forEach((menuItemId, qty) {
          totalCogs += (dishCostMap[menuItemId] ?? 0.0) * qty;
        });
      }

      // Fetch Today's Inter-Branch Transfer Out Credit
      double transferOutCredit = 0.0;
      if (branchIds.isNotEmpty) {
        try {
          final trfSnap = await FirebaseFirestore.instance
              .collection(AppConstants.collectionStockTransfers)
              .where('createdAt', isGreaterThanOrEqualTo: Timestamp.fromDate(start))
              .where('createdAt', isLessThanOrEqualTo: Timestamp.fromDate(end))
              .get();
          for (final doc in trfSnap.docs) {
            final data = doc.data();
            final status = (data['status'] ?? '').toString().toLowerCase();
            if (status == 'cancelled' || status == 'rejected' || status == 'draft') continue;
            final src = (data['sourceBranchId'] ?? '').toString().trim();
            final dest = (data['destinationBranchId'] ?? '').toString().trim();
            if (branchIds.contains(src) && !branchIds.contains(dest)) {
              final rawItems = data['items'];
              final items = rawItems is List ? rawItems : [];
              for (final rawItem in items) {
                if (rawItem is! Map) continue;
                final item = Map<String, dynamic>.from(rawItem);
                final itemType = (item['itemType'] ?? 'ingredient').toString();
                if (itemType == 'dish') continue; // Skip dish transfers from COGS credit
                final qty = _safeDouble(item['quantity']);
                final cost = _safeDouble(item['costPerUnit'] ?? item['unitCost'] ?? item['cost'] ?? item['pricePerUnit']);
                transferOutCredit += qty * cost;
              }
            }
          }
        } catch (_) {}
      }

      totalCogs = (totalCogs + wasteLoss - transferOutCredit).clamp(0.0, double.infinity).toDouble();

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

  double _safeDouble(dynamic value) {
    if (value == null) return 0.0;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? 0.0;
    return 0.0;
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
