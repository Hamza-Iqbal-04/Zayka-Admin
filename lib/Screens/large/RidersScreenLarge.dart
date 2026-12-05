import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../Widgets/Authorization.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/app_form_components.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/large_kpi_card.dart';
import '../../Widgets/ProfessionalErrorWidget.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/SafeNetworkAvatar.dart';
import '../../main.dart'; // UserScopeService
import '../management/BranchManagement.dart'; // MultiBranchSelector
import '../../constants.dart'; // OrderNumberHelper
import '../../utils/currency_formatter.dart';
import '../../utils/order_address_formatter.dart';
import '../../utils/rider_status_utils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/core/global_search_service.dart';
import '../../services/core/screen_action_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';

Map<String, dynamic> _riderScreenMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return <String, dynamic>{};
}

class RidersScreenLarge extends StatefulWidget {
  const RidersScreenLarge({super.key});

  @override
  State<RidersScreenLarge> createState() => _RidersScreenLargeState();
}

class _RidersScreenLargeState extends State<RidersScreenLarge> {
  String _filterStatus = 'all';
  final String _searchQuery = '';
  String? _selectedDriverId;
  DocumentSnapshot<Map<String, dynamic>>? _selectedDriverDoc;
  final Set<String> _loggedFirestoreErrors = <String>{};

  bool _openingFullscreenMap = false;

  // For metrics
  int _activeRiderCount = 0;
  double _avgDeliveryTime = 0; // in minutes
  int _totalOrdersToday = 0;
  double _avgRating = 0;
  int _activeIncidents = 0;

  // Stream subscriptions
  StreamSubscription? _activeRidersSub;
  StreamSubscription? _todayOrdersSub;
  StreamSubscription? _deliveredOrdersSub;
  StreamSubscription? _incidentsSub;

  // Stable stream references
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _directoryStream;
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _mapStream;
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _trackingStream;
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _cachedMapDocs = const [];

  List<String>? _lastFilterBranchIds;
  String? _lastFilterStatus;

  void _logFirestoreQueryError(String queryName, Object? error) {
    if (error == null) return;

    final message = error.toString();
    final cacheKey = '$queryName::$message';
    if (_loggedFirestoreErrors.contains(cacheKey)) return;
    _loggedFirestoreErrors.add(cacheKey);

    debugPrint('Firestore query failed for $queryName');
    debugPrint(message);
  }

  List<String> _uniqueBranchIds(List<String> ids) =>
      ids.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet().toList();

  List<List<String>> _branchChunks(List<String> ids) {
    final cleanIds = _uniqueBranchIds(ids);
    if (cleanIds.isEmpty) return const [];
    final chunks = <List<String>>[];
    for (var i = 0; i < cleanIds.length; i += 10) {
      chunks.add(cleanIds.sublist(
        i,
        i + 10 > cleanIds.length ? cleanIds.length : i + 10,
      ));
    }
    return chunks;
  }

  List<Query<Map<String, dynamic>>> _branchScopedQueries(
    Query<Map<String, dynamic>> baseQuery,
    List<String> branchIds,
  ) {
    final cleanIds = _uniqueBranchIds(branchIds);
    if (cleanIds.isEmpty) return [baseQuery];
    if (cleanIds.length == 1) {
      return [baseQuery.where('branchIds', arrayContains: cleanIds.first)];
    }
    return _branchChunks(cleanIds)
        .map((chunk) => baseQuery.where('branchIds', arrayContainsAny: chunk))
        .toList();
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _mergeQueryStreams(
    List<Query<Map<String, dynamic>>> queries, {
    int? limit,
    int Function(
      QueryDocumentSnapshot<Map<String, dynamic>> a,
      QueryDocumentSnapshot<Map<String, dynamic>> b,
    )? sorter,
  }) {
    if (queries.length == 1) {
      return queries.first.snapshots().map((snapshot) {
        final docs = List<QueryDocumentSnapshot<Map<String, dynamic>>>.from(
            snapshot.docs);
        if (sorter != null) docs.sort(sorter);
        return limit == null ? docs : docs.take(limit).toList();
      });
    }

    return Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>.multi(
      (controller) {
        final latest =
            <int, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
        final failed = <int>{};
        final subscriptions =
            <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];

        void emitMerged() {
          final deduped =
              <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
          for (final docs in latest.values) {
            for (final doc in docs) {
              deduped[doc.id] = doc;
            }
          }
          final docs = deduped.values.toList();
          if (sorter != null) docs.sort(sorter);
          controller.add(limit == null ? docs : docs.take(limit).toList());
        }

        for (var i = 0; i < queries.length; i++) {
          final index = i;
          subscriptions.add(
            queries[index].snapshots().listen(
              (snapshot) {
                latest[index] = snapshot.docs;
                failed.remove(index);
                emitMerged();
              },
              onError: (error, stackTrace) {
                failed.add(index);
                _logFirestoreQueryError('rider branch stream $index', error);
                if (latest.isNotEmpty) {
                  emitMerged();
                  return;
                }
                if (failed.length == queries.length && !controller.isClosed) {
                  controller.add(
                      const <QueryDocumentSnapshot<Map<String, dynamic>>>[]);
                }
              },
            ),
          );
        }

        controller.onCancel = () async {
          for (final subscription in subscriptions) {
            await subscription.cancel();
          }
        };
      },
    );
  }

  int _sortDriversByName(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    final aName = (a.data()['name'] ?? '').toString().toLowerCase();
    final bName = (b.data()['name'] ?? '').toString().toLowerCase();
    final byName = aName.compareTo(bName);
    return byName != 0 ? byName : a.id.compareTo(b.id);
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> _driverDocsStream({
    required List<String> branchIds,
    bool liveOnly = false,
    bool orderByName = false,
    int? limit,
  }) {
    Query<Map<String, dynamic>> query = FirebaseFirestore.instance
        .collection('staff')
        .where('staffType', isEqualTo: 'driver');

    if (orderByName) {
      query = query.orderBy('name');
    }

    var stream = _mergeQueryStreams(
      _branchScopedQueries(query, branchIds),
      limit: limit,
      sorter: _sortDriversByName,
    );

    if (liveOnly) {
      stream = stream.map((docs) => docs.where((doc) {
            final data = doc.data();
            if (!RiderStatusUtils.isActive(data)) return false;
            final status = RiderStatusUtils.status(data);
            return status == 'online' ||
                status == 'on_delivery' ||
                status == 'busy' ||
                status == 'assigned' ||
                RiderStatusUtils.isBusy(data);
          }).toList());
    }

    return stream;
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _activeDeliveryOrdersStream({
    required List<String> branchIds,
  }) {
    final cleanBranchIds = _uniqueBranchIds(branchIds);
    return FirebaseFirestore.instance
        .collection('Orders')
        .where('status', whereIn: [
          AppConstants.statusRiderAssigned,
          AppConstants.statusPickedUp,
          'on_delivery',
        ])
        .snapshots()
        .map((snapshot) {
          var docs = snapshot.docs;
          if (cleanBranchIds.isNotEmpty) {
            docs = docs.where((doc) {
              final data = doc.data();
              final orderBranchId = (data['branchId'] ?? '').toString();
              if (orderBranchId.isNotEmpty &&
                  cleanBranchIds.contains(orderBranchId)) {
                return true;
              }
              final orderBranchIds = data['branchIds'];
              if (orderBranchIds is List) {
                return orderBranchIds
                    .any((b) => cleanBranchIds.contains(b.toString()));
              }
              return false;
            }).toList();
          }
          docs.sort((a, b) {
            final aTime = a.data()['timestamp'] ?? a.data()['createdAt'];
            final bTime = b.data()['timestamp'] ?? b.data()['createdAt'];
            if (aTime is Timestamp && bTime is Timestamp) {
              return bTime.compareTo(aTime);
            }
            return b.id.compareTo(a.id);
          });
          return docs;
        });
  }

  void _updateStableStreams(
      List<String> filterBranchIds, List<String> userBranchIds) {
    final effectiveBranchIds = _uniqueBranchIds(
        filterBranchIds.isNotEmpty ? filterBranchIds : userBranchIds);
    final bool branchIdsChanged = _lastFilterBranchIds == null ||
        _lastFilterBranchIds!.length != effectiveBranchIds.length ||
        !_lastFilterBranchIds!.every((id) => effectiveBranchIds.contains(id));

    final bool statusChanged = _lastFilterStatus != _filterStatus;

    if (branchIdsChanged || statusChanged) {
      _directoryStream = _driverDocsStream(
        branchIds: effectiveBranchIds,
        orderByName: true,
      );
      _mapStream = _driverDocsStream(
        branchIds: effectiveBranchIds,
        liveOnly: true,
      );
      _cachedMapDocs = const [];
      _trackingStream = _activeDeliveryOrdersStream(
        branchIds: effectiveBranchIds,
      );

      if (branchIdsChanged) {
        _fetchMetrics(effectiveBranchIds);
      }

      _lastFilterBranchIds = List.from(effectiveBranchIds);
      _lastFilterStatus = _filterStatus;
    }
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _activeRidersSub?.cancel();
    _todayOrdersSub?.cancel();
    _deliveredOrdersSub?.cancel();
    _incidentsSub?.cancel();
    super.dispose();
  }

  void _fetchMetrics(List<String> branchIds) {
    _activeRidersSub?.cancel();
    _todayOrdersSub?.cancel();
    _deliveredOrdersSub?.cancel();
    _incidentsSub?.cancel();

    // Business day boundaries — consistent with the rest of the app
    final startOfBusinessDay = TimeUtils.getBusinessStartTimestamp();
    final endOfBusinessDay = TimeUtils.getBusinessEndTimestamp();

    _activeRidersSub = _driverDocsStream(
      branchIds: branchIds,
      liveOnly: true,
    ).listen((docs) {
      if (mounted) {
        setState(() => _activeRiderCount = docs.length);
      }
    }, onError: (Object error) {
      _logFirestoreQueryError('Active Riders Metric', error);
      if (mounted) setState(() => _activeRiderCount = 0);
    });

    // 2. Today's orders — scoped to business day with safety limit
    Query<Map<String, dynamic>> ordersQuery = FirebaseFirestore.instance
        .collection('Orders')
        .where('timestamp', isGreaterThanOrEqualTo: startOfBusinessDay)
        .where('timestamp', isLessThan: endOfBusinessDay);

    _todayOrdersSub = _mergeQueryStreams(
      _branchScopedQueries(ordersQuery, branchIds),
      limit: 500,
    ).listen((docs) {
      if (mounted) {
        setState(() => _totalOrdersToday = docs.length);
      }
    }, onError: (Object error) {
      _logFirestoreQueryError('Today Orders Metric', error);
      if (mounted) setState(() => _totalOrdersToday = 0);
    });

    // 3. Delivered orders — SCOPED TO TODAY (was unbounded ALL-TIME listener)
    Query<Map<String, dynamic>> deliveredQuery = FirebaseFirestore.instance
        .collection('Orders')
        .where('status', isEqualTo: 'delivered')
        .where('timestamp', isGreaterThanOrEqualTo: startOfBusinessDay)
        .where('timestamp', isLessThan: endOfBusinessDay);

    _deliveredOrdersSub = _mergeQueryStreams(
      _branchScopedQueries(deliveredQuery, branchIds),
      limit: 500,
    ).listen((docs) {
      double totalRating = 0;
      int ratedCount = 0;
      double totalDuration = 0;
      int durationCount = 0;

      for (var doc in docs) {
        final data = doc.data();
        final rawRating = data['driverRating'] ?? data['riderRating'];
        double? ratingVal;
        if (rawRating is num) {
          ratingVal = rawRating.toDouble();
        } else if (rawRating is String) {
          ratingVal = double.tryParse(rawRating);
        }
        if (ratingVal != null && ratingVal > 0) {
          totalRating += ratingVal;
          ratedCount++;
        }

        final duration = data['deliveryDuration'];
        if (duration is num) {
          totalDuration += duration.toDouble();
          durationCount++;
        }
      }

      if (mounted) {
        setState(() {
          _avgRating = ratedCount > 0 ? totalRating / ratedCount : 0;
          _avgDeliveryTime =
              durationCount > 0 ? totalDuration / durationCount : 0;
        });
      }
    }, onError: (Object error) {
      _logFirestoreQueryError('Delivered Orders Metric', error);
      if (mounted) {
        setState(() {
          _avgRating = 0;
          _avgDeliveryTime = 0;
        });
      }
    });

    // 4. Active incidents — SCOPED TO TODAY (was unbounded ALL-TIME listener)
    Query<Map<String, dynamic>> incidentsQuery = FirebaseFirestore.instance
        .collection('Orders')
        .where('status', whereIn: ['issue', 'cancelled'])
        .where('timestamp', isGreaterThanOrEqualTo: startOfBusinessDay)
        .where('timestamp', isLessThan: endOfBusinessDay);

    _incidentsSub = _mergeQueryStreams(
      _branchScopedQueries(incidentsQuery, branchIds),
      limit: 200,
    ).listen((docs) {
      if (mounted) {
        setState(() => _activeIncidents = docs.length);
      }
    }, onError: (Object error) {
      _logFirestoreQueryError('Active Incidents Metric', error);
      if (mounted) setState(() => _activeIncidents = 0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final theme = Theme.of(context);

    // ✅ 1. THE FIX: Set scaffold background to transparent so MainScreen's white container shows through
    final Color scaffoldBg = Colors.transparent;

    // ✅ 2. PREMIUM BOX STYLES: Match MainScreen's floating circular containers
    final bool isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.25)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    _updateStableStreams(filterBranchIds, userScope.branchIds);

    final searchService = context.watch<GlobalSearchService>();
    final actionService = context.watch<ScreenActionService>();
    final currentSearchQuery = searchService.query;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (actionService.pendingAction == ScreenAction.addRider) {
        actionService.clearAction();
        _showDriverDialog(context, userScope);
      }
    });

    return Scaffold(
      backgroundColor: scaffoldBg,
      body: LayoutBuilder(
        builder: (context, bodyConstraints) {
          final innerWidth = bodyConstraints.maxWidth;
          final double pagePadding =
              ResponsiveHelper.contentPaddingValue(innerWidth);
          final double sectionGap = innerWidth < 1050 ? 20.0 : 32.0;
          final double viewportHeight =
              ResponsiveHelper.viewportSizeOf(context).height;
          final double splitHeight = innerWidth < 1050
              ? (viewportHeight * 0.62).clamp(420.0, 580.0)
              : math.min(800.0, math.max(540.0, viewportHeight - 190.0));

          Widget buildRiderListPane() => _directoryStream == null
              ? const Center(child: CircularProgressIndicator())
              : _buildRiderList(
                  _directoryStream!,
                  theme.primaryColor,
                  currentSearchQuery,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                  isDark);

          Widget buildMapTrackingColumn() => Column(
                children: [
                  Expanded(
                    flex: 3,
                    child: _buildMapSection(
                      theme,
                      theme.primaryColor,
                      cardBg,
                      glassBorder,
                      premiumShadow,
                    ),
                  ),
                  SizedBox(height: innerWidth < 1050 ? 14 : 20),
                  Expanded(
                    flex: 2,
                    child: _buildActiveTracking(
                        theme,
                        theme.primaryColor,
                        cardBg,
                        glassBorder,
                        premiumShadow,
                        isDark),
                  ),
                ],
              );

          Widget buildDetailsOrEmptyPane() => _selectedDriverId != null
              ? _buildSelectedDriverPane(
                  userScope,
                  cardBg,
                  glassBorder,
                  premiumShadow,
                )
              : Container(
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: glassBorder, width: 1),
                    boxShadow: premiumShadow,
                  ),
                  child: Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.two_wheeler,
                            size: 56, color: theme.dividerColor),
                        const SizedBox(height: 12),
                        Text(
                          'Select a rider to view details',
                          style: TextStyle(
                              color: theme.textTheme.bodyMedium?.color
                                  ?.withOpacity(0.5),
                              fontSize: 15),
                        ),
                      ],
                    ),
                  ),
                );

          final Widget workspaceSection;
          if (innerWidth < 800) {
            workspaceSection = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: 340, child: buildRiderListPane()),
                const SizedBox(height: 16),
                SizedBox(height: 460, child: buildMapTrackingColumn()),
                const SizedBox(height: 16),
                SizedBox(
                  height: _selectedDriverId != null ? 420 : 180,
                  child: buildDetailsOrEmptyPane(),
                ),
              ],
            );
          } else if (innerWidth < 1050) {
            workspaceSection = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: splitHeight,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        width: 265,
                        margin: const EdgeInsets.only(right: 16),
                        child: buildRiderListPane(),
                      ),
                      Expanded(child: buildMapTrackingColumn()),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: _selectedDriverId != null ? 380 : 160,
                  child: buildDetailsOrEmptyPane(),
                ),
              ],
            );
          } else {
            workspaceSection = SizedBox(
              height: splitHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // LEFT COLUMN: Rider list
                  Container(
                    width: innerWidth < 1200 ? 280 : 320,
                    margin: const EdgeInsets.only(right: 20),
                    child: buildRiderListPane(),
                  ),
                  // MIDDLE COLUMN: Map + Active tracking
                  Expanded(
                    flex: 5,
                    child: buildMapTrackingColumn(),
                  ),
                  const SizedBox(width: 20),
                  // RIGHT COLUMN: Rider details
                  Expanded(
                    flex: 3,
                    child: buildDetailsOrEmptyPane(),
                  ),
                ],
              ),
            );
          }

          return Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: EdgeInsets.all(pagePadding),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          'Monitoring $_activeRiderCount active riders across delivery zones.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: theme.textTheme.bodyMedium?.color
                                  ?.withOpacity(0.6),
                              fontSize: innerWidth < 1050 ? 14 : 16),
                        ),
                        SizedBox(height: innerWidth < 1050 ? 16 : 24),

                        // Performance Metrics Row
                        _buildMetricsRow(
                          theme.primaryColor,
                          cardBg,
                          glassBorder,
                          premiumShadow,
                        ),
                        SizedBox(height: sectionGap),

                        workspaceSection,
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSelectedDriverPane(
    UserScopeService userScope,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final driverId = _selectedDriverId;
    if (driverId == null) return const SizedBox.shrink();

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('staff')
          .doc(driverId)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          _logFirestoreQueryError('Selected Rider Detail', snapshot.error);
          return ProfessionalErrorWidget(
            title: 'Rider unavailable',
            message: 'Could not load this rider right now.',
            icon: Icons.person_off_outlined,
          );
        }

        final doc = snapshot.data ?? _selectedDriverDoc;
        if (doc == null && !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        if (doc == null || !doc.exists || doc.data() == null) {
          return _SelectedDriverMissingPane(
            cardBg: cardBg,
            glassBorder: glassBorder,
            premiumShadow: premiumShadow,
            onClear: () => setState(() {
              _selectedDriverId = null;
              _selectedDriverDoc = null;
            }),
          );
        }

        _selectedDriverDoc = doc;
        return _DriverDetailPaneNew(
          driverDoc: doc,
          userScope: userScope,
          onClose: () => setState(() {
            _selectedDriverId = null;
            _selectedDriverDoc = null;
          }),
          cardBg: cardBg,
          glassBorder: glassBorder,
          premiumShadow: premiumShadow,
        );
      },
    );
  }

  Widget _buildMetricsRow(
    Color primary,
    Color cardBg,
    Color glassBorder,
    List<BoxShadow> premiumShadow,
  ) {
    final deliveryTarget = 30.0;
    final deliveryProgress = _avgDeliveryTime > 0
        ? (1.0 - ((_avgDeliveryTime - deliveryTarget) / deliveryTarget))
            .clamp(0.0, 1.0)
        : 0.0;

    final ordersTarget = 50;
    final ordersProgress = (_totalOrdersToday / ordersTarget).clamp(0.0, 1.0);
    final incidentProgress = (_activeIncidents / 10).clamp(0.0, 1.0);
    final appText =
        Theme.of(context).textTheme.bodyLarge?.color ?? Colors.black87;
    final appTextVariant = Theme.of(context).hintColor;

    return LargeKpiGrid(
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      appTextVariant: appTextVariant,
      appText: appText,
      metrics: [
        LargeKpiMetric(
          label: 'Avg. Delivery Time',
          value: '${_avgDeliveryTime.toStringAsFixed(3)} min',
          trend: _avgDeliveryTime <= deliveryTarget ? 'On Target' : 'Slow',
          progress: deliveryProgress.toDouble(),
          color: primary,
          icon: Icons.timer_outlined,
        ),
        LargeKpiMetric(
          label: 'Total Orders Today',
          value: '$_totalOrdersToday',
          trend: 'Live',
          progress: ordersProgress.toDouble(),
          color: Colors.blueAccent,
          icon: Icons.delivery_dining_outlined,
        ),
        LargeKpiMetric(
          label: 'Customer Rating',
          value: _avgRating.toStringAsFixed(2),
          trend:
              _avgRating >= 4.0 ? 'Good' : (_avgRating >= 3.0 ? 'Fair' : 'Low'),
          progress: (_avgRating / 5).clamp(0.0, 1.0).toDouble(),
          color: Colors.orangeAccent,
          icon: Icons.stars_outlined,
        ),
        LargeKpiMetric(
          label: 'Active Incidents',
          value: '$_activeIncidents',
          trend: _activeIncidents == 0
              ? 'None'
              : (_activeIncidents <= 2 ? 'Low' : 'High'),
          progress: incidentProgress.toDouble(),
          color: Colors.redAccent,
          icon: Icons.report_problem_outlined,
        ),
      ],
    );
  }

  Widget _buildRiderList(
      Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>> stream,
      Color primary,
      String currentSearchQuery,
      Color cardBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      bool isDark) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Rider Directory',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: theme.textTheme.bodyLarge?.color)),
                const SizedBox(height: 16),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _FilterChip(
                        label: 'All',
                        selected: _filterStatus == 'all',
                        onTap: () => setState(() => _filterStatus = 'all'),
                        primary: primary,
                        theme: theme,
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: 'Active',
                        selected: _filterStatus == 'online',
                        onTap: () => setState(() => _filterStatus = 'online'),
                        primary: primary,
                        theme: theme,
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: 'On Delivery',
                        selected: _filterStatus == 'busy',
                        onTap: () => setState(() => _filterStatus = 'busy'),
                        primary: primary,
                        theme: theme,
                      ),
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: 'Offline',
                        selected: _filterStatus == 'offline',
                        onTap: () => setState(() => _filterStatus = 'offline'),
                        primary: primary,
                        theme: theme,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
              ],
            ),
          ),
          Divider(
              height: 1,
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF5F6368)
                  : Colors.grey.shade200),
          Expanded(
            child: StreamBuilder<
                List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
              stream: stream,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  _logFirestoreQueryError('Rider Directory', snapshot.error);
                  return const LargeScreenErrorState(
                    title: 'Rider directory unavailable',
                    message:
                        'Refresh this screen. If riders still do not load, contact an admin.',
                    source: 'RidersScreenLarge.directory',
                    icon: Icons.delivery_dining_outlined,
                    compact: true,
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                var docs = snapshot.data ?? [];

                // Apply search filter
                if (currentSearchQuery.isNotEmpty) {
                  final q = currentSearchQuery.toLowerCase();
                  docs = docs.where((doc) {
                    final data = doc.data();
                    final name = (data['name'] as String? ?? '').toLowerCase();
                    final email =
                        (data['email'] as String? ?? '').toLowerCase();
                    final phone =
                        (data['phone'] as String? ?? '').toLowerCase();
                    final assignedOrderId =
                        RiderStatusUtils.assignedOrderId(data).toLowerCase();
                    final vehicle = data['vehicle'];
                    final vehicleText = vehicle is Map
                        ? '${vehicle['type'] ?? ''} ${vehicle['number'] ?? ''}'
                            .toLowerCase()
                        : (vehicle?.toString().toLowerCase() ?? '');
                    final roleFields = data['roleFields'] is Map
                        ? data['roleFields'] as Map
                        : {};
                    final plate = (roleFields['vehiclePlateNumber'] ?? '')
                        .toString()
                        .toLowerCase();
                    return name.contains(q) ||
                        email.contains(q) ||
                        phone.contains(q) ||
                        assignedOrderId.contains(q) ||
                        vehicleText.contains(q) ||
                        plate.contains(q);
                  }).toList();
                }

                docs = docs
                    .where((doc) => RiderStatusUtils.matchesFilter(
                        doc.data(), _filterStatus))
                    .toList();

                if (docs.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.person_outline,
                            size: 48, color: theme.dividerColor),
                        const SizedBox(height: 16),
                        Text('No drivers found',
                            style: TextStyle(
                                color: theme.textTheme.bodyMedium?.color
                                    ?.withOpacity(0.5))),
                      ],
                    ),
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: docs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final doc = docs[index];
                    final isSelected = doc.id == _selectedDriverId;
                    return _DriverListTile(
                      doc: doc,
                      isSelected: isSelected,
                      onTap: () {
                        setState(() {
                          if (doc.id == _selectedDriverId) {
                            _selectedDriverId = null;
                            _selectedDriverDoc = null;
                          } else {
                            _selectedDriverId = doc.id;
                            _selectedDriverDoc = doc;
                          }
                        });
                      },
                      primaryColor: primary,
                      theme: theme,
                      isDark: isDark,
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showFullscreenMap(
    ThemeData theme,
    Color primary,
    Color cardBg,
    Color glassBorder,
  ) async {
    if (_mapStream == null || _openingFullscreenMap) return;
    setState(() => _openingFullscreenMap = true);
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) {
          return Dialog.fullscreen(
            backgroundColor: theme.scaffoldBackgroundColor,
            child: SafeArea(
              child: _RiderLiveMap(
                stream: _mapStream,
                initialDocs: _cachedMapDocs,
                selectedDriverId: _selectedDriverId,
                isFullscreen: true,
                isOpeningFullscreen: false,
                primary: primary,
                cardBg: cardBg,
                glassBorder: glassBorder,
                premiumShadow: const [],
                onFullscreenPressed: () => Navigator.of(dialogContext).pop(),
                onDocsChanged: (docs) => _cachedMapDocs = docs,
                onDriverSelected: (doc) {
                  if (!mounted) return;
                  setState(() {
                    if (doc.id == _selectedDriverId) {
                      _selectedDriverId = null;
                      _selectedDriverDoc = null;
                    } else {
                      _selectedDriverId = doc.id;
                      _selectedDriverDoc = doc;
                    }
                  });
                },
              ),
            ),
          );
        },
      );
    } finally {
      if (mounted) setState(() => _openingFullscreenMap = false);
    }
  }

  Widget _buildMapSection(ThemeData theme, Color primary, Color cardBg,
      Color glassBorder, List<BoxShadow> premiumShadow,
      {bool isFullscreen = false, VoidCallback? onFullscreenPressed}) {
    return _RiderLiveMap(
      stream: _mapStream,
      initialDocs: _cachedMapDocs,
      selectedDriverId: _selectedDriverId,
      isFullscreen: isFullscreen,
      isOpeningFullscreen: _openingFullscreenMap,
      primary: primary,
      cardBg: cardBg,
      glassBorder: glassBorder,
      premiumShadow: premiumShadow,
      onFullscreenPressed: onFullscreenPressed ??
          () => _showFullscreenMap(theme, primary, cardBg, glassBorder),
      onDocsChanged: (docs) => _cachedMapDocs = docs,
      onDriverSelected: (doc) {
        setState(() {
          if (doc.id == _selectedDriverId) {
            _selectedDriverId = null;
            _selectedDriverDoc = null;
          } else {
            _selectedDriverId = doc.id;
            _selectedDriverDoc = doc;
          }
        });
      },
    );
  }

  Widget _buildActiveTracking(ThemeData theme, Color primary, Color cardBg,
      Color glassBorder, List<BoxShadow> premiumShadow, bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
        stream: _trackingStream,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            _logFirestoreQueryError('Active Tracking', snapshot.error);
            return ProfessionalErrorWidget(
              title: 'Tracking unavailable',
              message: 'Could not load active delivery tracking.',
              icon: Icons.location_off_outlined,
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final docs = snapshot.data ?? const [];

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                child: Row(
                  children: [
                    Text(
                      'Active Delivery Tracking',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: primary.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: primary.withOpacity(0.3)),
                      ),
                      child: Text(
                        '${docs.length} In Transit',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: primary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: docs.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.delivery_dining_outlined,
                                size: 48,
                                color: theme.textTheme.bodyMedium?.color
                                    ?.withOpacity(0.3),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'No active deliveries',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                  color: theme.textTheme.bodyMedium?.color
                                      ?.withOpacity(0.7),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Orders assigned to riders or out for delivery will appear here.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.textTheme.bodyMedium?.color
                                      ?.withOpacity(0.4),
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: docs.length,
                        itemBuilder: (context, index) {
                          final doc = docs[index];
                          final data = doc.data();
                          final orderId = doc.id;
                          final orderNumber =
                              OrderNumberHelper.getDisplayNumber(data,
                                  orderId: orderId);
                          final status = (data['status'] ?? '').toString();
                          final isPickedUp =
                              status == AppConstants.statusPickedUp ||
                                  status == 'on_delivery';

                          final riderName = (data['riderName'] ??
                                  data['rider_name'] ??
                                  data['driverName'] ??
                                  data['driver_name'] ??
                                  (data['rider_info'] is Map
                                      ? data['rider_info']['name']
                                      : null) ??
                                  'Assigned Rider')
                              .toString();
                          final riderId = (data['riderId'] ??
                                  data['driverId'] ??
                                  '')
                              .toString();
                          final riderPhone = (data['riderPhone'] ??
                                  data['driverPhone'] ??
                                  '')
                              .toString();

                          final customerName = (data['customerName'] ??
                                  data['customer_name'] ??
                                  data['name'] ??
                                  'Customer')
                              .toString();
                          final deliveryAddress = (data['deliveryAddress'] ??
                                  data['customerAddress'] ??
                                  data['address'] ??
                                  data['deliveryLocation'] ??
                                  'Delivery address')
                              .toString();

                          final rawTotal = data['total'] ??
                              data['finalAmount'] ??
                              data['totalAmount'] ??
                              data['grandTotal'] ??
                              0;
                          final total = rawTotal is num
                              ? rawTotal.toDouble()
                              : (double.tryParse(rawTotal.toString()) ?? 0.0);
                          final items = data['items'] is List
                              ? (data['items'] as List)
                              : const [];

                          final rawTs = data['timestamps'] is Map
                              ? (data['timestamps']['picked_up'] ??
                                  data['timestamps']['rider_assigned'])
                              : null;
                          final orderTs =
                              rawTs ?? data['timestamp'] ?? data['createdAt'];
                          String timeAgo = '';
                          if (orderTs is Timestamp) {
                            final diff =
                                DateTime.now().difference(orderTs.toDate());
                            if (diff.inMinutes < 1) {
                              timeAgo = 'Just now';
                            } else if (diff.inMinutes < 60) {
                              timeAgo = '${diff.inMinutes}m ago';
                            } else {
                              timeAgo =
                                  '${diff.inHours}h ${diff.inMinutes % 60}m ago';
                            }
                          }

                          final bool isSelected = riderId.isNotEmpty &&
                              riderId == _selectedDriverId;

                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? (isSelected
                                      ? primary.withOpacity(0.12)
                                      : const Color(0xFF202124))
                                  : (isSelected
                                      ? primary.withOpacity(0.06)
                                      : const Color(0xFFF9FAFB)),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isSelected
                                    ? primary
                                    : glassBorder,
                                width: isSelected ? 1.5 : 1,
                              ),
                            ),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () {
                                if (riderId.isNotEmpty) {
                                  setState(() {
                                    if (_selectedDriverId == riderId) {
                                      _selectedDriverId = null;
                                      _selectedDriverDoc = null;
                                    } else {
                                      _selectedDriverId = riderId;
                                    }
                                  });
                                }
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // Row 1: Order # + Status badge + Amount
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: primary.withOpacity(0.1),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            '#$orderNumber',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold,
                                              fontFamily: 'monospace',
                                              color: primary,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: isPickedUp
                                                ? Colors.orange.withOpacity(0.15)
                                                : Colors.blue.withOpacity(0.15),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                isPickedUp
                                                    ? Icons.two_wheeler
                                                    : Icons.assignment_ind,
                                                size: 13,
                                                color: isPickedUp
                                                    ? Colors.orange.shade700
                                                    : Colors.blue.shade700,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                isPickedUp
                                                    ? 'OUT FOR DELIVERY'
                                                    : 'RIDER ASSIGNED',
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.bold,
                                                  color: isPickedUp
                                                      ? Colors.orange.shade700
                                                      : Colors.blue.shade700,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const Spacer(),
                                        Text(
                                          CurrencyFormatter.format(total),
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.green,
                                          ),
                                        ),
                                        if (riderId.isNotEmpty) ...[
                                          const SizedBox(width: 8),
                                          Tooltip(
                                            message: 'Live GPS Tracking Dialog',
                                            child: InkWell(
                                              borderRadius: BorderRadius.circular(8),
                                              onTap: () async {
                                                final staffDoc = await FirebaseFirestore.instance
                                                    .collection('staff')
                                                    .doc(riderId)
                                                    .get();
                                                if (context.mounted && staffDoc.exists) {
                                                  _showTrackingDialog(context, staffDoc);
                                                }
                                              },
                                              child: Container(
                                                padding: const EdgeInsets.all(4),
                                                decoration: BoxDecoration(
                                                  color: primary.withOpacity(0.1),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Icon(
                                                  Icons.my_location,
                                                  size: 14,
                                                  color: primary,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 10),

                                    // Row 2: Rider details
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(6),
                                          decoration: BoxDecoration(
                                            color: primary.withOpacity(0.08),
                                            shape: BoxShape.circle,
                                          ),
                                          child: Icon(
                                            Icons.delivery_dining,
                                            size: 16,
                                            color: primary,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                riderName,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13,
                                                  color: theme
                                                      .textTheme.bodyLarge?.color,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                              if (riderPhone.isNotEmpty)
                                                Text(
                                                  riderPhone,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: theme
                                                        .textTheme.bodyMedium?.color
                                                        ?.withOpacity(0.5),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        if (timeAgo.isNotEmpty)
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.access_time,
                                                size: 12,
                                                color: Colors.grey.shade500,
                                              ),
                                              const SizedBox(width: 3),
                                              Text(
                                                timeAgo,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w500,
                                                  color: Colors.grey.shade500,
                                                ),
                                              ),
                                            ],
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),

                                    // Row 3: Destination / Customer
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.location_on_outlined,
                                          size: 14,
                                          color: Colors.red.shade400,
                                        ),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            '$deliveryAddress ($customerName)',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: theme
                                                  .textTheme.bodyMedium?.color
                                                  ?.withOpacity(0.7),
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (items.isNotEmpty) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.grey.withOpacity(0.12),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              '${items.length} items',
                                              style: TextStyle(
                                                fontSize: 10,
                                                color: theme
                                                    .textTheme.bodyMedium?.color
                                                    ?.withOpacity(0.6),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showDriverDialog(BuildContext context, UserScopeService userScope,
      {DocumentSnapshot<Map<String, dynamic>>? driverDoc}) {
    showDialog(
      context: context,
      builder: (context) =>
          _DriverDialog(userScope: userScope, driverDoc: driverDoc),
    );
  }

  void _showTrackingDialog(
      BuildContext context, DocumentSnapshot<Map<String, dynamic>> driverDoc) {
    final theme = Theme.of(context);
    showDialog(
      context: context,
      builder: (context) {
        return Dialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800, maxHeight: 600),
            child: Column(
              children: [
                AppBar(
                  title: Text(
                    'Live Tracking: ${driverDoc.data()?['name'] ?? 'Driver'}',
                    style: const TextStyle(color: Colors.white),
                  ),
                  backgroundColor: Theme.of(context).primaryColor,
                  foregroundColor: Colors.white,
                  shape: const RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.vertical(top: Radius.circular(20)),
                  ),
                  leading: const Icon(Icons.location_on, color: Colors.white),
                  actions: [
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
                Expanded(
                    child: _RiderTrackingMap(driverRef: driverDoc.reference)),
                Container(
                  padding: const EdgeInsets.all(16),
                  color: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFF303134)
                      : Colors.white,
                  child: Row(
                    children: [
                      Icon(Icons.info_outline,
                          size: 16,
                          color: theme.textTheme.bodyMedium?.color
                              ?.withOpacity(0.5)),
                      const SizedBox(width: 8),
                      Text(
                        'Updates live as the driver moves.',
                        style: TextStyle(
                            color: theme.textTheme.bodyMedium?.color
                                ?.withOpacity(0.5),
                            fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RiderLiveMap extends StatefulWidget {
  final Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? stream;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> initialDocs;
  final String? selectedDriverId;
  final bool isFullscreen;
  final bool isOpeningFullscreen;
  final Color primary;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;
  final VoidCallback onFullscreenPressed;
  final ValueChanged<List<QueryDocumentSnapshot<Map<String, dynamic>>>>?
      onDocsChanged;
  final ValueChanged<QueryDocumentSnapshot<Map<String, dynamic>>>
      onDriverSelected;

  const _RiderLiveMap({
    required this.stream,
    this.initialDocs = const [],
    required this.selectedDriverId,
    required this.isFullscreen,
    required this.isOpeningFullscreen,
    required this.primary,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
    required this.onFullscreenPressed,
    this.onDocsChanged,
    required this.onDriverSelected,
  });

  @override
  State<_RiderLiveMap> createState() => _RiderLiveMapState();
}

class _RiderLiveMapState extends State<_RiderLiveMap> {
  final MapController _controller = MapController();
  NetworkTileProvider? _tileProvider;
  Timer? _moveDebounce;
  bool _mapReady = false;
  bool _centeredInitialMarkers = false;
  String? _centeredSelectionId;
  List<_RiderMapMarkerData> _latestMarkers = const [];
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _latestDocs = const [];

  NetworkTileProvider get _stableTileProvider =>
      _tileProvider ??= NetworkTileProvider();

  @override
  void initState() {
    super.initState();
    _latestDocs = widget.initialDocs;
  }

  @override
  void didUpdateWidget(covariant _RiderLiveMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.initialDocs, widget.initialDocs) &&
        widget.initialDocs.isNotEmpty) {
      _latestDocs = widget.initialDocs;
    }
    if (oldWidget.selectedDriverId != widget.selectedDriverId) {
      _centeredSelectionId = null;
      if (widget.selectedDriverId == null) {
        _centeredInitialMarkers = false;
      }
      _maybeCenterMarkers(_latestMarkers);
    }
  }

  @override
  void dispose() {
    _moveDebounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _maybeCenterMarkers(List<_RiderMapMarkerData> markers) {
    if (!_mapReady || markers.isEmpty) return;

    final selectedId = widget.selectedDriverId;
    if (selectedId != null) {
      _RiderMapMarkerData? selected;
      for (final marker in markers) {
        if (marker.doc.id == selectedId) {
          selected = marker;
          break;
        }
      }
      if (selected != null && _centeredSelectionId != selectedId) {
        _centeredSelectionId = selectedId;
        _scheduleMove([selected.point], zoom: 14);
      }
      return;
    }

    if (!_centeredInitialMarkers) {
      _centeredInitialMarkers = true;
      _scheduleMove(markers.map((marker) => marker.point).toList());
    }
  }

  void _scheduleMove(List<LatLng> points, {double? zoom}) {
    if (points.isEmpty) return;
    _moveDebounce?.cancel();
    _moveDebounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || !_mapReady) return;
      final target = points.length == 1
          ? points.first
          : LatLng(
              points.map((point) => point.latitude).reduce((a, b) => a + b) /
                  points.length,
              points.map((point) => point.longitude).reduce((a, b) => a + b) /
                  points.length,
            );
      try {
        _controller.move(target, zoom ?? (points.length == 1 ? 14 : 12));
      } catch (error) {
        debugPrint('Rider live map recenter skipped: $error');
      }
    });
  }

  List<_RiderMapMarkerData> _markerDataFromDocs(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    Color primary,
  ) {
    final selectedId = widget.selectedDriverId;
    final markers = <_RiderMapMarkerData>[];
    for (final doc in docs) {
      if (selectedId != null && doc.id != selectedId) continue;
      final data = doc.data();
      final point = _RiderLocationParser.fromData(data);
      if (point == null) continue;
      markers.add(_RiderMapMarkerData(
        doc: doc,
        point: point,
        name: (data['name'] ?? 'Rider').toString(),
        imageUrl: data['profileImageUrl']?.toString() ?? '',
        statusColor: RiderStatusUtils.color(data, primary: primary),
      ));
    }
    return markers;
  }

  Marker _buildMarker(_RiderMapMarkerData marker, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final isSelected = marker.doc.id == widget.selectedDriverId;
    final shellColor = isDark ? const Color(0xFF303134) : Colors.white;
    final markerChild = Tooltip(
      message: marker.name,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: shellColor,
              shape: BoxShape.circle,
              border: Border.all(
                color: isSelected ? widget.primary : marker.statusColor,
                width: isSelected ? 3 : 2,
              ),
            ),
            child: SafeNetworkAvatar(
              imageUrl: marker.imageUrl,
              radius: 16,
              icon: Icons.person,
            ),
          ),
          Positioned(
            bottom: 0,
            right: 0,
            child: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: marker.statusColor,
                shape: BoxShape.circle,
                border: Border.all(color: shellColor, width: 2),
              ),
            ),
          ),
        ],
      ),
    );

    return Marker(
      point: marker.point,
      width: 64,
      height: 64,
      child: GestureDetector(
        onTap: () => widget.onDriverSelected(marker.doc),
        child: markerChild,
      ),
    );
  }

  Widget _emptyState(String message, ThemeData theme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_off_outlined,
              size: 40, color: theme.dividerColor),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: theme.textTheme.bodyMedium?.color?.withOpacity(0.55),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final stream = widget.stream;
    final fullscreenDisabled =
        stream == null || (!widget.isFullscreen && widget.isOpeningFullscreen);

    return Container(
      decoration: BoxDecoration(
        color: widget.cardBg,
        borderRadius:
            widget.isFullscreen ? BorderRadius.zero : BorderRadius.circular(24),
        border: widget.isFullscreen
            ? null
            : Border.all(color: widget.glassBorder, width: 1),
        boxShadow: widget.isFullscreen ? [] : widget.premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: const BoxDecoration(
                    color: Colors.green,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Live View',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: theme.textTheme.bodyLarge?.color,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed:
                      fullscreenDisabled ? null : widget.onFullscreenPressed,
                  icon: widget.isOpeningFullscreen && !widget.isFullscreen
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: widget.primary,
                          ),
                        )
                      : Icon(
                          widget.isFullscreen
                              ? Icons.fullscreen_exit
                              : Icons.fullscreen,
                          size: 18,
                        ),
                  label: Text(
                    widget.isFullscreen
                        ? 'Exit Full Screen'
                        : 'Full Screen Map',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  style: TextButton.styleFrom(foregroundColor: widget.primary),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: isDark ? const Color(0xFF5F6368) : Colors.grey.shade200,
          ),
          Expanded(
            child: StreamBuilder<
                List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
              stream: stream,
              initialData: widget.initialDocs,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return ProfessionalErrorWidget(
                    title: 'Live map unavailable',
                    message: 'Could not load live rider locations right now.',
                    icon: Icons.location_off_outlined,
                  );
                }

                final docs = snapshot.hasData ? snapshot.data! : _latestDocs;
                if (docs.isNotEmpty && !identical(docs, _latestDocs)) {
                  _latestDocs = docs;
                  widget.onDocsChanged?.call(docs);
                }

                if (stream == null && docs.isEmpty) {
                  return _emptyState('No live rider locations yet.', theme);
                }

                if (!snapshot.hasData && docs.isEmpty) {
                  return const Center(child: CircularProgressIndicator());
                }

                final markerData = _markerDataFromDocs(docs, widget.primary);
                _latestMarkers = markerData;

                if (markerData.isEmpty) {
                  return _emptyState('No live rider locations yet.', theme);
                }

                _maybeCenterMarkers(markerData);
                final markers = markerData
                    .map((marker) => _buildMarker(marker, theme))
                    .toList();

                return Stack(
                  children: [
                    FlutterMap(
                      mapController: _controller,
                      options: MapOptions(
                        initialCenter: markerData.first.point,
                        initialZoom: markerData.length == 1 ? 14 : 12,
                        onMapReady: () {
                          _mapReady = true;
                          _maybeCenterMarkers(_latestMarkers);
                        },
                      ),
                      children: [
                        TileLayer(
                          urlTemplate:
                              'https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',
                          subdomains: const ['a', 'b', 'c'],
                          tileProvider: _stableTileProvider,
                          errorTileCallback: (tile, error, stackTrace) {
                            debugPrint('Rider live map tile failed: $error');
                          },
                        ),
                        MarkerLayer(markers: markers),
                      ],
                    ),
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Material(
                        color: widget.cardBg,
                        elevation: 2,
                        borderRadius: BorderRadius.circular(12),
                        child: IconButton(
                          tooltip: 'Recenter riders',
                          onPressed: () => _scheduleMove(
                            markerData.map((marker) => marker.point).toList(),
                          ),
                          icon: Icon(Icons.my_location, color: widget.primary),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              children: [
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: widget.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'On Delivery',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: theme.textTheme.bodyMedium?.color,
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 24),
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: const BoxDecoration(
                        color: Colors.green,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Available',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: theme.textTheme.bodyMedium?.color,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RiderTrackingMap extends StatefulWidget {
  final DocumentReference<Map<String, dynamic>> driverRef;

  const _RiderTrackingMap({required this.driverRef});

  @override
  State<_RiderTrackingMap> createState() => _RiderTrackingMapState();
}

class _RiderTrackingMapState extends State<_RiderTrackingMap> {
  final MapController _controller = MapController();
  NetworkTileProvider? _tileProvider;
  Timer? _moveDebounce;
  bool _mapReady = false;
  String? _lastFollowedPositionKey;
  LatLng? _latestPosition;

  NetworkTileProvider get _stableTileProvider =>
      _tileProvider ??= NetworkTileProvider();

  @override
  void dispose() {
    _moveDebounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _followPosition(LatLng position) {
    final key =
        '${position.latitude.toStringAsFixed(5)},${position.longitude.toStringAsFixed(5)}';
    if (!_mapReady || _lastFollowedPositionKey == key) return;
    _lastFollowedPositionKey = key;
    _moveDebounce?.cancel();
    _moveDebounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || !_mapReady) return;
      try {
        _controller.move(position, 15);
      } catch (error) {
        debugPrint('Rider tracking map move skipped: $error');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: widget.driverRef.snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ProfessionalErrorWidget(
            title: 'Tracking unavailable',
            message: 'Could not load this rider location.',
            icon: Icons.location_off_outlined,
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final doc = snapshot.data;
        final data = doc?.data();
        if (doc == null || !doc.exists || data == null) {
          _tileProvider = null;
          _mapReady = false;
          _lastFollowedPositionKey = null;
          return _TrackingEmptyState(
            icon: Icons.person_off_outlined,
            title: 'Rider unavailable',
            message: 'This rider was removed or is no longer accessible.',
          );
        }

        final position = _RiderLocationParser.fromData(data);
        if (position == null) {
          _tileProvider = null;
          _mapReady = false;
          _lastFollowedPositionKey = null;
          return _TrackingEmptyState(
            icon: Icons.location_off,
            title: 'No GPS data available',
            message: 'The rider has not shared a valid live location yet.',
          );
        }

        _latestPosition = position;
        _followPosition(position);
        final statusColor =
            RiderStatusUtils.color(data, primary: theme.primaryColor);

        return FlutterMap(
          mapController: _controller,
          options: MapOptions(
            initialCenter: position,
            initialZoom: 15,
            onMapReady: () {
              _mapReady = true;
              final latest = _latestPosition;
              if (latest != null) _followPosition(latest);
            },
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',
              subdomains: const ['a', 'b', 'c'],
              tileProvider: _stableTileProvider,
              errorTileCallback: (tile, error, stackTrace) {
                debugPrint('Rider tracking map tile failed: $error');
              },
            ),
            MarkerLayer(
              markers: [
                Marker(
                  point: position,
                  width: 120,
                  height: 80,
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: statusColor,
                          borderRadius: BorderRadius.circular(8),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.1),
                              blurRadius: 4,
                            )
                          ],
                        ),
                        child: Text(
                          (data['name'] ?? 'Driver').toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.location_on,
                        color: statusColor,
                        size: 40,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _TrackingEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;

  const _TrackingEmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 64, color: theme.dividerColor),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.textTheme.bodyLarge?.color,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RiderMapMarkerData {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final LatLng point;
  final String name;
  final String imageUrl;
  final Color statusColor;

  const _RiderMapMarkerData({
    required this.doc,
    required this.point,
    required this.name,
    required this.imageUrl,
    required this.statusColor,
  });
}

class _RiderLocationParser {
  static LatLng? fromData(Map<String, dynamic> data) {
    final rawLocation = data['currentLocation'] ??
        data['location'] ??
        data['lastLocation'] ??
        data['liveLocation'];

    if (rawLocation is GeoPoint) {
      return _validLatLng(rawLocation.latitude, rawLocation.longitude);
    }

    if (rawLocation is Map) {
      final lat = _asDouble(rawLocation['lat'] ?? rawLocation['latitude']);
      final lng = _asDouble(
          rawLocation['lng'] ?? rawLocation['lon'] ?? rawLocation['longitude']);
      if (lat != null && lng != null) return _validLatLng(lat, lng);
    }

    final lat = _asDouble(data['lat'] ?? data['latitude']);
    final lng = _asDouble(data['lng'] ?? data['lon'] ?? data['longitude']);
    if (lat != null && lng != null) return _validLatLng(lat, lng);
    return null;
  }

  static LatLng? _validLatLng(double lat, double lng) {
    if (!lat.isFinite || !lng.isFinite) return null;
    if (lat == 0 && lng == 0) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return LatLng(lat, lng);
  }

  static double? _asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim());
    return null;
  }
}

// ========== HELPER WIDGETS ==========

class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color primary;
  final ThemeData theme;

  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.primary,
    required this.theme,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? primary
              : (theme.brightness == Brightness.dark
                  ? const Color(0xFF5F6368)
                  : Colors.transparent),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: selected
                  ? primary
                  : (theme.brightness == Brightness.dark
                      ? theme.dividerColor
                      : const Color(0xFF5F6368))),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected
                ? Colors.white
                : theme.textTheme.bodyLarge?.color?.withOpacity(0.7),
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

class _SelectedDriverMissingPane extends StatelessWidget {
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;
  final VoidCallback onClear;

  const _SelectedDriverMissingPane({
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder, width: 1),
        boxShadow: premiumShadow,
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.person_off_outlined,
                  size: 56, color: theme.dividerColor),
              const SizedBox(height: 16),
              Text(
                'Rider no longer available',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: theme.textTheme.bodyLarge?.color,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'The selected rider was removed or is outside your branch scope.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
                ),
              ),
              const SizedBox(height: 16),
              TextButton.icon(
                onPressed: onClear,
                icon: const Icon(Icons.clear),
                label: const Text('Clear selection'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DriverListTile extends StatelessWidget {
  final DocumentSnapshot<Map<String, dynamic>> doc;
  final bool isSelected;
  final VoidCallback onTap;
  final Color primaryColor;
  final ThemeData theme;
  final bool isDark;

  const _DriverListTile({
    required this.doc,
    required this.isSelected,
    required this.onTap,
    required this.primaryColor,
    required this.theme,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final data = doc.data() ?? {};
    final name = data['name'] ?? 'Unknown';
    final status = RiderStatusUtils.label(data);

    // Safely extract vehicle type
    String vehicleType = 'Bike';
    if (data['vehicle'] != null) {
      if (data['vehicle'] is Map) {
        vehicleType = (data['vehicle'] as Map)['type']?.toString() ?? 'Bike';
      } else {
        vehicleType = data['vehicle'].toString();
      }
    }

    final statusColor = RiderStatusUtils.color(data, primary: primaryColor);
    final statusLabel = status;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected
              ? primaryColor.withOpacity(isDark ? 0.15 : 0.08)
              : Colors.transparent, // ✅ Removed grey backgrounds completely
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: isSelected
                  ? primaryColor
                  : (isDark
                      ? const Color(0xFF3C4043).withOpacity(0.15)
                      : Colors.black.withOpacity(0.04))),
        ),
        child: Row(
          children: [
            Stack(
              children: [
                SafeNetworkAvatar(
                  imageUrl: data['profileImageUrl']?.toString(),
                  radius: 22,
                  iconColor: theme.dividerColor,
                  backgroundColor: Colors.transparent,
                ),
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: statusColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF303134)
                              : Colors.white,
                          width: 2),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: isSelected
                          ? primaryColor
                          : theme.textTheme.bodyLarge?.color,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    vehicleType,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: TextStyle(
                        fontSize: 12,
                        color: isSelected
                            ? primaryColor.withOpacity(0.8)
                            : theme.textTheme.bodyMedium?.color
                                ?.withOpacity(0.6)),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: statusColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                statusLabel,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: statusColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ========== DETAIL PANE ==========
class _DriverDetailPaneNew extends StatefulWidget {
  final DocumentSnapshot<Map<String, dynamic>> driverDoc;
  final UserScopeService userScope;
  final VoidCallback onClose;
  final Color cardBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;

  const _DriverDetailPaneNew({
    required this.driverDoc,
    required this.userScope,
    required this.onClose,
    required this.cardBg,
    required this.glassBorder,
    required this.premiumShadow,
  });

  @override
  State<_DriverDetailPaneNew> createState() => _DriverDetailPaneNewState();
}

class _DriverDetailPaneNewState extends State<_DriverDetailPaneNew> {
  int? _realDeliveryCount;
  double? _realAverageRating;
  StreamSubscription? _statsSub;

  @override
  void initState() {
    super.initState();
    _fetchRealStats();
  }

  @override
  void dispose() {
    _statsSub?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _DriverDetailPaneNew oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.driverDoc.id != widget.driverDoc.id) {
      _fetchRealStats();
    }
  }

  void _fetchRealStats() {
    _statsSub?.cancel();
    _statsSub = FirebaseFirestore.instance
        .collection('Orders')
        .where('riderId', isEqualTo: widget.driverDoc.id)
        .where('status', isEqualTo: 'delivered')
        .snapshots()
        .listen((snapshot) {
      double totalRating = 0.0;
      int ratedOrdersCount = 0;

      for (final doc in snapshot.docs) {
        final data = doc.data();
        final rawRating = data['driverRating'] ?? data['riderRating'];
        double? ratingVal;

        if (rawRating is num) {
          ratingVal = rawRating.toDouble();
        } else if (rawRating is String) {
          ratingVal = double.tryParse(rawRating);
        }

        if (ratingVal != null && ratingVal > 0) {
          totalRating += ratingVal;
          ratedOrdersCount++;
        }
      }

      if (mounted) {
        setState(() {
          _realDeliveryCount = snapshot.docs.length;
          _realAverageRating =
              ratedOrdersCount > 0 ? totalRating / ratedOrdersCount : 0.0;
        });
      }
    }, onError: (Object error) {
      debugPrint('Rider stats query failed: $error');
      if (mounted) {
        setState(() {
          _realDeliveryCount = 0;
          _realAverageRating = 0.0;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = widget.driverDoc.data() ?? {};
    final name = data['name'] ?? 'Unknown';
    final vehicle = data['vehicle'] ?? {};

    return Container(
      decoration: BoxDecoration(
        color: widget.cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: widget.glassBorder, width: 1),
        boxShadow: widget.premiumShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        child: Column(
          children: [
            // Header with avatar and edit button
            Container(
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: theme.primaryColor.withOpacity(
                    0.05), // ✅ Subtle hint of color for detail header
              ),
              child: Stack(
                children: [
                  Center(
                    child: Column(
                      children: [
                        SafeNetworkAvatar(
                          imageUrl: data['profileImageUrl']?.toString(),
                          radius: 54,
                          icon: Icons.person,
                          iconColor: theme.dividerColor,
                          backgroundColor: Colors.transparent,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          name,
                          style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: theme.textTheme.bodyLarge?.color),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: IconButton(
                      icon: Icon(Icons.edit, color: theme.primaryColor),
                      onPressed: () {
                        showDialog(
                          context: context,
                          builder: (context) => _DriverDialog(
                            userScope: widget.userScope,
                            driverDoc: widget.driverDoc,
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            // Contact and vehicle info
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DetailRow(icon: Icons.phone, label: data['phone'] ?? 'N/A'),
                  _DetailRow(
                      icon: Icons.motorcycle,
                      label:
                          '${vehicle['type'] ?? 'Unknown'} • ${vehicle['number'] ?? ''}'),
                  _DetailRow(icon: Icons.email, label: data['email'] ?? 'N/A'),
                  const SizedBox(height: 24),
                  // Stats row
                  Row(
                    children: [
                      Expanded(
                        child: _StatBox(
                          label: 'Deliveries',
                          value: '${_realDeliveryCount ?? 0}',
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _StatBox(
                          label: 'Rating',
                          value:
                              _realAverageRating?.toStringAsFixed(3) ?? '0.0',
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 24),
                  // History button
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => _DriverOrderHistoryScreen(
                              driverId: widget.driverDoc.id,
                              driverName: name,
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.history),
                      label: const Text('View Full History',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: theme.primaryColor,
                        side: BorderSide(
                            color: theme.primaryColor.withOpacity(0.5)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;

  const _DetailRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFF5F6368),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 18, color: Theme.of(context).primaryColor),
          ),
          const SizedBox(width: 16),
          Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).textTheme.bodyLarge?.color))),
        ],
      ),
    );
  }
}

class _StatBox extends StatelessWidget {
  final String label;
  final String value;

  const _StatBox({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF5F6368)),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                color: theme.textTheme.bodyLarge?.color),
          ),
          const SizedBox(height: 6),
          Text(
            label.toUpperCase(),
            style: TextStyle(
              fontSize: 10,
              color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

// ========== DRIVER DIALOG (ADD/EDIT) ==========
class _DriverDialog extends StatefulWidget {
  final UserScopeService userScope;
  final DocumentSnapshot<Map<String, dynamic>>? driverDoc;

  const _DriverDialog({required this.userScope, this.driverDoc});

  @override
  State<_DriverDialog> createState() => _DriverDialogState();
}

class _DriverDialogState extends State<_DriverDialog> {
  final _formKey = GlobalKey<FormState>();
  late bool _isEdit;
  bool _isLoading = false;

  late TextEditingController _nameCtrl;
  late TextEditingController _emailCtrl;
  late TextEditingController _phoneCtrl;
  late TextEditingController _profileImgCtrl;
  late TextEditingController _vehicleTypeCtrl;
  late TextEditingController _vehicleNumCtrl;

  // New Fields
  late TextEditingController _passportNumberCtrl;
  late TextEditingController _qidCtrl;
  late TextEditingController _salaryCtrl;
  late TextEditingController _licenseNumberCtrl;
  late TextEditingController _vehiclePlateNumberCtrl;
  late TextEditingController _vehicleTypeRoleCtrl;
  late TextEditingController _passwordCtrl;
  bool _obscurePassword = true;

  String _status = 'offline';
  bool _isAvailable = false;
  bool _isActive = true;
  List<String> _selectedBranchIds = [];
  final Map<String, bool> _permissions = {
    'canManageCoupons': false,
    'canManageInventory': false,
    'canManageOrders': true,
    'canManageRiders': false,
    'canManageSettings': false,
    'canManageStaff': false,
    'canViewDashboard': true,
  };

  int _totalDeliveries = 0;
  int _totalRatings = 0;
  int _ratingCount = 0;
  String _rating = '0';
  Timestamp? _createdAt;
  String? _createdBy;

  Map<String, dynamic> get _existingDriverData =>
      widget.driverDoc?.data() ?? <String, dynamic>{};

  @override
  void initState() {
    super.initState();
    _isEdit = widget.driverDoc != null;
    final data = _existingDriverData;

    _nameCtrl = TextEditingController(text: data['name']?.toString() ?? '');
    _emailCtrl = TextEditingController(text: data['email']?.toString() ?? '');
    _phoneCtrl = TextEditingController(text: data['phone']?.toString() ?? '');
    _profileImgCtrl =
        TextEditingController(text: data['profileImageUrl']?.toString() ?? '');
    _status = data['status']?.toString() ?? 'offline';
    _isAvailable = data['isAvailable'] ?? false;
    _isActive = data['isActive'] ?? true;
    _selectedBranchIds = List<String>.from(data['branchIds'] ?? []);

    // New Fields initialization
    _passportNumberCtrl =
        TextEditingController(text: data['passportNumber']?.toString() ?? '');
    _qidCtrl = TextEditingController(text: data['qid']?.toString() ?? '');
    _salaryCtrl =
        TextEditingController(text: data['salary']?.toString() ?? '0');

    _totalDeliveries = (data['totalDeliveries'] as num?)?.toInt() ?? 0;
    _totalRatings = (data['totalRatings'] as num?)?.toInt() ?? 0;
    _ratingCount = (data['ratingCount'] as num?)?.toInt() ?? 0;
    _rating = data['rating']?.toString() ?? '0';

    _createdAt = data['createdAt'] as Timestamp?;
    _createdBy = data['createdBy']?.toString();

    // Permissions map parsing
    if (data['permissions'] is Map) {
      final p = Map<String, dynamic>.from(data['permissions'] as Map);
      _permissions.forEach((key, value) {
        if (p.containsKey(key)) {
          _permissions[key] = p[key] ?? false;
        }
      });
    }

    // Role Fields map parsing
    final roleFields = data['roleFields'] is Map
        ? Map<String, dynamic>.from(data['roleFields'] as Map)
        : <String, dynamic>{};
    _licenseNumberCtrl = TextEditingController(
        text: roleFields['licenseNumber']?.toString() ?? '');
    _vehiclePlateNumberCtrl = TextEditingController(
        text: roleFields['vehiclePlateNumber']?.toString() ?? '');
    _vehicleTypeRoleCtrl = TextEditingController(
        text: roleFields['vehicleType']?.toString() ?? '');

    // Robust vehicle parsing
    String vType = 'bike';
    String vNum = '';
    try {
      if (data['vehicle'] is Map) {
        final v = Map<String, dynamic>.from(data['vehicle'] as Map);
        vType = v['type']?.toString() ?? 'bike';
        vNum = v['number']?.toString() ?? '';
      } else if (data['vehicle'] != null) {
        vType = data['vehicle'].toString();
      }
    } catch (e) {
      debugPrint('Error parsing vehicle data: $e');
    }
    _vehicleTypeCtrl = TextEditingController(text: vType);
    _vehicleNumCtrl = TextEditingController(text: vNum);

    // Sync vehicle type and number with roleFields if they were empty
    if (_vehicleTypeRoleCtrl.text.isEmpty) _vehicleTypeRoleCtrl.text = vType;
    if (_vehiclePlateNumberCtrl.text.isEmpty) {
      _vehiclePlateNumberCtrl.text = vNum;
    }

    _passwordCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    _profileImgCtrl.dispose();
    _vehicleTypeCtrl.dispose();
    _vehicleNumCtrl.dispose();
    _passportNumberCtrl.dispose();
    _qidCtrl.dispose();
    _salaryCtrl.dispose();
    _licenseNumberCtrl.dispose();
    _vehiclePlateNumberCtrl.dispose();
    _vehicleTypeRoleCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _onSave() async {
    if (!_formKey.currentState!.validate()) return;
    if (_isLoading) return;

    setState(() => _isLoading = true);
    bool authCreated = false;
    final String email = _emailCtrl.text.trim();
    final String password = _passwordCtrl.text.trim();
    final authService = context.read<AuthService>();

    if (!widget.userScope.isSuperAdmin) {
      _selectedBranchIds = widget.userScope.branchIds;
    }

    if (_selectedBranchIds.isEmpty) {
      showAppErrorDialog(
        context,
        Exception('Assign the rider to at least one branch before saving.'),
      );
      setState(() => _isLoading = false);
      return;
    }
    final salary = int.tryParse(_salaryCtrl.text.trim()) ?? 0;
    if (salary < 0) {
      showAppErrorDialog(context, Exception('Salary cannot be negative.'));
      setState(() => _isLoading = false);
      return;
    }

    try {
      final now = Timestamp.now();
      final currentUserEmail = widget.userScope.userEmail;

      final existingData = _existingDriverData;
      final existingAssignedOrderId =
          _isEdit ? (existingData['assignedOrderId'] ?? '') : '';
      final driverData = {
        'name': _nameCtrl.text.trim(),
        'email': email,
        'phone': _phoneCtrl.text.trim(),
        'profileImageUrl': _profileImgCtrl.text.trim(),
        'status': _status,
        'isAvailable':
            existingAssignedOrderId.toString().isEmpty ? _isAvailable : false,
        'isActive': _isActive,
        'branchIds': _selectedBranchIds,
        'passportNumber': _passportNumberCtrl.text.trim(),
        'qid': _qidCtrl.text.trim(),
        'salary': salary,
        'role': 'driver',
        'staffType': 'driver',
        'vehicle': {
          'type': _vehicleTypeCtrl.text.trim(),
          'number': _vehicleNumCtrl.text.trim(),
        },
        'roleFields': {
          'licenseNumber': _licenseNumberCtrl.text.trim(),
          'vehiclePlateNumber': _vehiclePlateNumberCtrl.text.trim(),
          'vehicleType': _vehicleTypeRoleCtrl.text.trim(),
        },
        'permissions': _permissions,
        'lastUpdated': now,
        'lastUpdatedBy': currentUserEmail,

        // Preserved fields
        'assignedOrderId': existingAssignedOrderId,
        'fcmToken': _isEdit ? existingData['fcmToken'] ?? '' : '',
        'rating': _rating,
        'ratingCount': _ratingCount,
        'totalDeliveries': _totalDeliveries,
        'totalRatings': _totalRatings,
        'currentLocation': _isEdit
            ? existingData['currentLocation'] ?? const GeoPoint(0, 0)
            : const GeoPoint(0, 0),
      };

      if (_isEdit) {
        // Preserving createdAt/createdBy
        driverData['createdAt'] = _createdAt ?? now;
        driverData['createdBy'] = _createdBy ?? currentUserEmail;
        await widget.driverDoc!.reference.update(driverData);
      } else {
        // ✅ ATOMIC STEP 1: Create Firebase Auth account
        await authService.createStaffAuth(email, password);
        authCreated = true;

        // ✅ ATOMIC STEP 2: Create Firestore record
        driverData['createdAt'] = now;
        driverData['createdBy'] = currentUserEmail;
        final docId = email;
        if (docId.isEmpty) {
          throw Exception('Email is required to create a new driver.');
        }
        await FirebaseFirestore.instance
            .collection('staff')
            .doc(docId)
            .set(driverData);
      }

      if (mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content:
                  Text('Driver ${_isEdit ? 'updated' : 'added'} successfully!'),
              backgroundColor: Theme.of(context).primaryColor),
        );
      }
    } catch (e) {
      if (authCreated && !_isEdit) {
        debugPrint(
            '⚠️ Firestore save failed, rolling back Auth account for $email');
        try {
          await authService.deleteStaffAuth(email, password);
        } catch (rollbackError) {
          debugPrint('❌ Critical: Rollback failed: $rollbackError');
        }
      }

      String errorMsg = e.toString();
      if (e is FirebaseAuthException) {
        switch (e.code) {
          case 'email-already-in-use':
            errorMsg = 'This email is already registered in Authentication.';
            break;
          case 'weak-password':
            errorMsg = 'The password is too weak.';
            break;
          case 'invalid-email':
            errorMsg = 'The email address is invalid.';
            break;
          case 'operation-not-allowed':
            errorMsg = 'Email/Password sign-in is not enabled in Firebase.';
            break;
        }
      }

      if (mounted) {
        showAppErrorDialog(context, Exception(errorMsg));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    final primary = colors.primary;
    final onPrimary = AppThemeColors.readableOn(primary);

    final inputDecoration = AppFormStyles.inputDecoration(context, label: '');

    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.border),
      ),
      child: ConstrainedBox(
        constraints: ResponsiveHelper.dialogConstraints(
          context,
          maxWidth: 520,
          maxHeight: 740,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header with theme color
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: primary,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                        color: onPrimary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12)),
                    child: Icon(
                      _isEdit ? Icons.edit : Icons.person_add,
                      color: onPrimary,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isEdit ? 'Edit Rider' : 'Add New Rider',
                        style: TextStyle(
                            color: onPrimary,
                            fontSize: 22,
                            fontWeight: FontWeight.bold),
                      ),
                      Text(
                        _isEdit
                            ? 'Update rider information'
                            : 'Fill in rider details below',
                        style: TextStyle(
                            color: onPrimary.withValues(alpha: 0.78),
                            fontSize: 13),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Form body
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _nameCtrl,
                        decoration: inputDecoration.copyWith(
                          labelText: 'Full Name',
                          prefixIcon:
                              Icon(Icons.person_outline, color: primary),
                        ),
                        validator: (v) =>
                            v!.isEmpty ? 'Name is required' : null,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _emailCtrl,
                        enabled: !_isEdit,
                        decoration: inputDecoration.copyWith(
                          labelText: 'Email (Login ID)',
                          prefixIcon:
                              Icon(Icons.email_outlined, color: primary),
                          helperText:
                              _isEdit ? 'Email cannot be changed' : null,
                        ),
                        validator: (v) {
                          final value = v?.trim() ?? '';
                          if (value.isEmpty) return 'Email is required';
                          final valid = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                              .hasMatch(value);
                          return valid ? null : 'Enter a valid email address';
                        },
                      ),
                      if (!_isEdit) ...[
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _passwordCtrl,
                          obscureText: _obscurePassword,
                          decoration: inputDecoration.copyWith(
                            labelText: 'Password',
                            prefixIcon:
                                Icon(Icons.lock_outline, color: primary),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                                color: primary,
                              ),
                              onPressed: () => setState(
                                  () => _obscurePassword = !_obscurePassword),
                            ),
                          ),
                          validator: (v) => (v == null || v.length < 6)
                              ? 'Password must be at least 6 characters'
                              : null,
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _phoneCtrl,
                              decoration: inputDecoration.copyWith(
                                labelText: 'Phone Number',
                                prefixIcon:
                                    Icon(Icons.phone_outlined, color: primary),
                              ),
                              keyboardType: TextInputType.phone,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              controller: _salaryCtrl,
                              decoration: inputDecoration.copyWith(
                                labelText: 'Salary',
                                prefixIcon: Icon(Icons.money, color: primary),
                              ),
                              keyboardType: TextInputType.number,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _qidCtrl,
                              decoration: inputDecoration.copyWith(
                                labelText: 'QID',
                                prefixIcon:
                                    Icon(Icons.badge_outlined, color: primary),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              controller: _passportNumberCtrl,
                              decoration: inputDecoration.copyWith(
                                labelText: 'Passport Number',
                                prefixIcon: Icon(
                                    Icons.contact_emergency_outlined,
                                    color: primary),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      _SectionTitle('Vehicle Information'),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _vehicleTypeCtrl,
                              onChanged: (v) => _vehicleTypeRoleCtrl.text = v,
                              decoration: inputDecoration.copyWith(
                                labelText: 'Vehicle Type',
                                prefixIcon:
                                    Icon(Icons.two_wheeler, color: primary),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              controller: _vehicleNumCtrl,
                              onChanged: (v) =>
                                  _vehiclePlateNumberCtrl.text = v,
                              decoration: inputDecoration.copyWith(
                                labelText: 'Plate Number',
                                prefixIcon: Icon(Icons.pin, color: primary),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _licenseNumberCtrl,
                        decoration: inputDecoration.copyWith(
                          labelText: 'License Number',
                          prefixIcon:
                              Icon(Icons.card_membership, color: primary),
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SectionTitle('Status & Availability'),
                      const SizedBox(height: 12),
                      Builder(builder: (context) {
                        final statusItems = SafeDropdown.uniqueItems(
                          ['online', 'offline', 'on_delivery'].map((s) {
                            IconData icon;
                            Color color;
                            switch (s) {
                              case 'online':
                                icon = Icons.check_circle;
                                color = primary;
                                break;
                              case 'offline':
                                icon = Icons.cancel;
                                color = Colors.red;
                                break;
                              default:
                                icon = Icons.delivery_dining;
                                color = Colors.orange;
                            }
                            return DropdownMenuItem<String>(
                                value: s,
                                child: Row(
                                  children: [
                                    Icon(icon, color: color, size: 18),
                                    const SizedBox(width: 8),
                                    Text(s.replaceAll('_', ' ').toUpperCase()),
                                  ],
                                ));
                          }),
                        );
                        return DropdownButtonFormField<String>(
                          value: SafeDropdown.value(
                            _status,
                            statusItems,
                            fallback: 'offline',
                          ),
                          decoration: inputDecoration.copyWith(
                            labelText: 'Status',
                            prefixIcon:
                                Icon(Icons.signal_wifi_4_bar, color: primary),
                          ),
                          items: statusItems,
                          onChanged: (v) => setState(() => _status = v!),
                        );
                      }),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                          color: colors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: colors.border),
                        ),
                        child: Column(
                          children: [
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text('Is Active Account',
                                  style: TextStyle(
                                      color: theme.textTheme.bodyLarge?.color)),
                              value: _isActive,
                              thumbColor: WidgetStateProperty.resolveWith((s) =>
                                  s.contains(WidgetState.selected)
                                      ? Theme.of(context).colorScheme.primary
                                      : null),
                              onChanged: (v) => setState(() => _isActive = v),
                            ),
                            const Divider(height: 1),
                            Builder(builder: (context) {
                              final assignedOrderId = _isEdit
                                  ? (_existingDriverData['assignedOrderId'] ??
                                          '')
                                      .toString()
                                  : '';
                              final lockedByOrder = assignedOrderId.isNotEmpty;
                              return SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text('Available for Orders',
                                    style: TextStyle(
                                        color:
                                            theme.textTheme.bodyLarge?.color)),
                                subtitle: Text(
                                    lockedByOrder
                                        ? 'Locked to active order $assignedOrderId'
                                        : (_isAvailable
                                            ? 'Can receive new orders'
                                            : 'Not accepting orders'),
                                    style: TextStyle(
                                        color: theme.textTheme.bodyMedium?.color
                                            ?.withOpacity(0.5),
                                        fontSize: 12)),
                                value: lockedByOrder ? false : _isAvailable,
                                thumbColor: WidgetStateProperty.resolveWith(
                                    (s) => s.contains(WidgetState.selected)
                                        ? Theme.of(context).colorScheme.primary
                                        : null),
                                onChanged: lockedByOrder
                                    ? null
                                    : (v) => setState(() => _isAvailable = v),
                              );
                            }),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SectionTitle('Rider Permissions'),
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: colors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: colors.border),
                        ),
                        child: ExpansionTile(
                          title: Text('Configure Permissions',
                              style: TextStyle(
                                  fontSize: 14,
                                  color: theme.textTheme.bodyLarge?.color)),
                          iconColor: theme.primaryColor,
                          collapsedIconColor: theme.textTheme.bodyMedium?.color
                              ?.withOpacity(0.5),
                          children: _permissions.keys.map((perm) {
                            return CheckboxListTile(
                              title: Text(
                                  perm
                                      .replaceAll('can', '')
                                      .replaceAllMapped(RegExp(r'([A-Z])'),
                                          (match) => ' ${match.group(1)}')
                                      .trim(),
                                  style: TextStyle(
                                      color: theme.textTheme.bodyLarge?.color)),
                              value: _permissions[perm],
                              activeColor: theme.primaryColor,
                              checkColor: Colors.white,
                              onChanged: (v) => setState(
                                  () => _permissions[perm] = v ?? false),
                            );
                          }).toList(),
                        ),
                      ),
                      const SizedBox(height: 20),
                      if (widget.userScope.isSuperAdmin) ...[
                        _SectionTitle('Branch Assignment'),
                        const SizedBox(height: 12),
                        MultiBranchSelector(
                          selectedIds: _selectedBranchIds,
                          onChanged: (selected) =>
                              setState(() => _selectedBranchIds = selected),
                        ),
                      ] else ...[
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                              color: primary.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(12)),
                          child: Row(
                            children: [
                              Icon(Icons.store, color: primary),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('Branch Assignment',
                                        style: TextStyle(
                                            fontWeight: FontWeight.bold)),
                                    Text(
                                        '${widget.userScope.branchIds.length} branch(es) assigned',
                                        style: TextStyle(
                                            color: colors.textSecondary,
                                            fontSize: 12)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            ),
            // Footer buttons
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.surfaceRaised,
                border: Border(top: BorderSide(color: colors.border)),
                borderRadius:
                    const BorderRadius.vertical(bottom: Radius.circular(20)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed:
                          _isLoading ? null : () => Navigator.of(context).pop(),
                      style: AppFormStyles.outlineButton(context),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _onSave,
                      style: AppFormStyles.primaryButton(context),
                      child: _isLoading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : Text(_isEdit ? 'Update Rider' : 'Add Rider'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String title;
  const _SectionTitle(this.title);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      title,
      style: TextStyle(
        fontWeight: FontWeight.bold,
        fontSize: 14,
        color: theme.textTheme.bodyLarge?.color?.withOpacity(0.7),
      ),
    );
  }
}

// ========== ORDER HISTORY SCREEN ==========
class _DriverOrderHistoryScreen extends StatefulWidget {
  final String driverId;
  final String driverName;

  const _DriverOrderHistoryScreen({
    required this.driverId,
    required this.driverName,
  });

  @override
  State<_DriverOrderHistoryScreen> createState() =>
      _DriverOrderHistoryScreenState();
}

class _DriverOrderHistoryScreenState extends State<_DriverOrderHistoryScreen> {
  String _filterStatus = 'all';
  final List<String> _statusFilters = ['all', 'delivered', 'cancelled'];
  final int _ordersPerPage = 6;
  final List<DocumentSnapshot> _orders = [];
  bool _isLoading = false;
  bool _hasMore = true;
  DocumentSnapshot? _lastDocument;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _fetchOrders();
  }

  Future<void> _fetchOrders() async {
    if (_isLoading) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      Query query = FirebaseFirestore.instance.collection('Orders');
      query = query.where('riderId', isEqualTo: widget.driverId);
      query = query.orderBy('timestamp', descending: true);
      if (_filterStatus != 'all') {
        query = query.where('status', isEqualTo: _filterStatus);
      }
      query = query.limit(_ordersPerPage);
      if (_lastDocument != null) {
        query = query.startAfterDocument(_lastDocument!);
      }
      final snapshot = await query.get();
      setState(() {
        if (snapshot.docs.isNotEmpty) {
          _orders.addAll(snapshot.docs);
          _lastDocument = snapshot.docs.last;
        }
        if (snapshot.docs.length < _ordersPerPage) {
          _hasMore = false;
        }
      });
    } catch (e) {
      debugPrint("Error fetching history: $e");
      setState(() => _errorMessage = "Could not load orders. Check indexes.");
    } finally {
      setState(() => _isLoading = false);
    }
  }

  void _onFilterChanged(String selected) {
    if (_filterStatus == selected) return;
    setState(() {
      _filterStatus = selected;
      _orders.clear();
      _lastDocument = null;
      _hasMore = true;
    });
    _fetchOrders();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.primaryColor;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Order History',
              style: TextStyle(
                  fontWeight: FontWeight.bold, color: primary, fontSize: 20),
            ),
            Text(
              widget.driverName,
              style: TextStyle(
                  fontSize: 14,
                  color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5)),
            ),
          ],
        ),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: primary),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: Column(
        children: [
          _buildStatusFilter(primary),
          const SizedBox(height: 8),
          Expanded(child: _buildOrderList(primary)),
        ],
      ),
    );
  }

  Widget _buildStatusFilter(Color primary) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: _statusFilters.map((status) {
            final isSelected = _filterStatus == status;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                label: Text(status.toUpperCase()),
                selected: isSelected,
                onSelected: (val) => _onFilterChanged(val ? status : 'all'),
                selectedColor: primary,
                labelStyle: TextStyle(
                  color: isSelected ? Colors.white : primary,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
                backgroundColor: theme.brightness == Brightness.dark
                    ? Colors.white.withOpacity(0.05)
                    : primary.withOpacity(0.1),
                checkmarkColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20)),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildOrderList(Color primary) {
    final theme = Theme.of(context);
    if (_errorMessage != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: 10),
            Text(_errorMessage!, style: const TextStyle(color: Colors.red)),
            TextButton(
              onPressed: () {
                setState(() {
                  _orders.clear();
                  _lastDocument = null;
                  _hasMore = true;
                });
                _fetchOrders();
              },
              child: Text("Retry", style: TextStyle(color: primary)),
            )
          ],
        ),
      );
    }
    if (_orders.isEmpty && _isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_orders.isEmpty && !_isLoading) {
      return Center(
        child: Text("No orders found.",
            style: TextStyle(
                color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5),
                fontSize: 16)),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _orders.length + 1,
      itemBuilder: (context, index) {
        if (index == _orders.length) {
          if (_hasMore) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: ElevatedButton(
                  onPressed: _fetchOrders,
                  style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      elevation: 0),
                  child: _isLoading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text("Load More (6 Orders)"),
                ),
              ),
            );
          } else {
            return Center(
                child: Text("No more orders",
                    style: TextStyle(
                        color: theme.textTheme.bodyMedium?.color
                            ?.withOpacity(0.5))));
          }
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _OrderHistoryCard(order: _orders[index]),
        );
      },
    );
  }
}

class _OrderHistoryCard extends StatelessWidget {
  final DocumentSnapshot order;
  const _OrderHistoryCard({required this.order});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = _riderScreenMap(order.data());
    final orderId = order.id;
    final status = data['status']?.toString() ?? 'unknown';
    final timestamp = data['timestamp'] as Timestamp?;
    final totalAmount =
        double.tryParse(data['totalAmount']?.toString() ?? '0') ?? 0.0;
    final orderType = data['Order_type']?.toString() ?? 'delivery';
    double rating = 0.0;
    // driverRating is canonical, fallback to riderRating
    final rawRating = data['driverRating'] ?? data['riderRating'];
    if (rawRating is num) {
      rating = rawRating.toDouble();
    } else if (rawRating is String) {
      rating = double.tryParse(rawRating) ?? 0.0;
    }
    final address =
        OrderAddressFormatter.fromOrder(data, emptyFallback: 'No address');
    final dateStr = timestamp != null
        ? "${timestamp.toDate().day}/${timestamp.toDate().month}/${timestamp.toDate().year}"
        : "N/A";

    final statusHistory = data['statusHistory'] as List<dynamic>? ?? [];
    Timestamp? placedTs = timestamp;
    Timestamp? pickedTs;
    Timestamp? deliveredTs;

    final timestampsMap = _riderScreenMap(data['timestamps']);

    for (var entry in statusHistory) {
      if (entry is Map) {
        final st = entry['status'];
        final ts = entry['timestamp'] as Timestamp?;
        if (st == 'dispatched' || st == 'picked_up' || st == 'pickedUp') {
          pickedTs = ts;
        }
        if (st == 'delivered') deliveredTs = ts;
      }
    }

    // Comprehensive Fallbacks
    pickedTs ??= timestampsMap['pickedUp'] as Timestamp?;
    pickedTs ??= timestampsMap['picked_up'] as Timestamp?;
    pickedTs ??= data['dispatchedTimestamp'] as Timestamp?;

    deliveredTs ??= timestampsMap['delivered'] as Timestamp?;
    deliveredTs ??= data['deliveredTimestamp'] as Timestamp?;

    Color statusColor;
    switch (status) {
      case 'delivered':
        statusColor = theme.primaryColor;
        break;
      case 'cancelled':
        statusColor = Colors.red;
        break;
      default:
        statusColor = Colors.grey;
    }

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(
                  theme.brightness == Brightness.dark ? 0.3 : 0.02),
              blurRadius: 8,
              offset: const Offset(0, 2))
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Order Number',
                          style: TextStyle(
                              fontSize: 11,
                              color: theme.textTheme.bodyMedium?.color
                                  ?.withOpacity(0.5),
                              fontWeight: FontWeight.w500)),
                      const SizedBox(height: 2),
                      SelectableText(
                          OrderNumberHelper.getDisplayNumber(data,
                              orderId: orderId),
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              fontFamily: 'monospace',
                              color: theme.primaryColor)),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                          color: statusColor.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(8)),
                      child: Text(status.toUpperCase(),
                          style: TextStyle(
                              color: statusColor,
                              fontSize: 10,
                              fontWeight: FontWeight.bold)),
                    ),
                    if (rating > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.star_rounded,
                                color: Colors.amber, size: 16),
                            const SizedBox(width: 4),
                            Text(rating.toStringAsFixed(3),
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                    color: Colors.amber)),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                  color: theme.primaryColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(6)),
              child: Text(orderType.toUpperCase().replaceAll('_', ' '),
                  style: TextStyle(
                      fontSize: 10,
                      color: theme.primaryColor,
                      fontWeight: FontWeight.w600)),
            ),
            const SizedBox(height: 8),
            Text('📅 $dateStr',
                style: TextStyle(
                    fontSize: 12, color: theme.textTheme.bodyLarge?.color)),
            if (address != 'No address')
              Text('📍 $address',
                  style: TextStyle(
                      fontSize: 12, color: theme.textTheme.bodyLarge?.color),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white,
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _buildTimelineNode(context, 'Placed', _formatTime(placedTs),
                      Colors.blue, true),
                  _buildTimelineDivider(pickedTs != null),
                  _buildTimelineNode(context, 'Picked', _formatTime(pickedTs),
                      Colors.orange, pickedTs != null),
                  _buildTimelineDivider(deliveredTs != null),
                  _buildTimelineNode(
                      context,
                      'Delivered',
                      _formatTime(deliveredTs),
                      Colors.green,
                      deliveredTs != null),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(CurrencyFormatter.format(totalAmount),
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: theme.primaryColor,
                    fontSize: 16)),
          ],
        ),
      ),
    );
  }

  String _formatTime(Timestamp? ts) {
    if (ts == null) return '--:--';
    final dt = ts.toDate();
    return "${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}";
  }

  Widget _buildTimelineNode(BuildContext context, String label, String time,
      Color color, bool active) {
    return Column(
      children: [
        Icon(Icons.access_time_filled,
            size: 16, color: active ? color : Colors.grey[300]),
        const SizedBox(height: 4),
        Text(time,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: active
                    ? Theme.of(context).textTheme.bodyLarge?.color
                    : Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.color
                        ?.withOpacity(0.3))),
        Text(label,
            style: TextStyle(
                fontSize: 10,
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withOpacity(0.5))),
      ],
    );
  }

  Widget _buildTimelineDivider(bool active) {
    return Expanded(
      child: Container(
        height: 2,
        margin: const EdgeInsets.symmetric(horizontal: 8),
        color: active ? Colors.grey[200]! : Colors.grey[200]!.withOpacity(0.2),
      ),
    );
  }
}
