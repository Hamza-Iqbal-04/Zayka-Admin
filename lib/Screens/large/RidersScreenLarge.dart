import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../Widgets/Authorization.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_map_cancellable_tile_provider/flutter_map_cancellable_tile_provider.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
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

class RidersScreenLarge extends StatefulWidget {
  const RidersScreenLarge({super.key});

  @override
  State<RidersScreenLarge> createState() => _RidersScreenLargeState();
}

class _RidersScreenLargeState extends State<RidersScreenLarge> {
  String _filterStatus = 'all';
  final String _searchQuery = '';
  String? _selectedDriverId;
  DocumentSnapshot? _selectedDriverDoc;
  final Set<String> _loggedFirestoreErrors = <String>{};

  final MapController _mapController = MapController();
  final GlobalKey _mapKey = GlobalKey();
  bool _isMapFullscreen = false;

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
  Stream<QuerySnapshot<Map<String, dynamic>>>? _directoryStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _mapStream;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _trackingStream;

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

  void _updateStableStreams(
      List<String> filterBranchIds, List<String> userBranchIds) {
    final bool branchIdsChanged = _lastFilterBranchIds == null ||
        _lastFilterBranchIds!.length != filterBranchIds.length ||
        !_lastFilterBranchIds!.every((id) => filterBranchIds.contains(id));

    final bool statusChanged = _lastFilterStatus != _filterStatus;

    if (branchIdsChanged || statusChanged) {
      // 1. Directory Query
      Query<Map<String, dynamic>> query = FirebaseFirestore.instance
          .collection('staff')
          .where('staffType', isEqualTo: 'driver')
          .orderBy('name');
      if (filterBranchIds.isNotEmpty) {
        if (filterBranchIds.length == 1) {
          query =
              query.where('branchIds', arrayContains: filterBranchIds.first);
        } else {
          query = query.where('branchIds',
              arrayContainsAny: filterBranchIds.take(10).toList());
        }
      } else if (userBranchIds.isNotEmpty) {
        if (userBranchIds.length == 1) {
          query = query.where('branchIds', arrayContainsAny: userBranchIds);
        } else {
          query = query.where('branchIds',
              arrayContainsAny: userBranchIds.take(10).toList());
        }
      }

      _directoryStream = query.snapshots();

      // 2. Map Query
      Query<Map<String, dynamic>> mapQuery = FirebaseFirestore.instance
          .collection('staff')
          .where('staffType', isEqualTo: 'driver')
          .where('status', whereIn: ['online', 'on_delivery']);

      if (filterBranchIds.isNotEmpty) {
        if (filterBranchIds.length == 1) {
          mapQuery =
              mapQuery.where('branchIds', arrayContains: filterBranchIds.first);
        } else {
          mapQuery = mapQuery.where('branchIds',
              arrayContainsAny: filterBranchIds.take(10).toList());
        }
      }
      _mapStream = mapQuery.snapshots();

      // 3. Tracking Query
      Query<Map<String, dynamic>> trackingQuery = FirebaseFirestore.instance
          .collection('staff')
          .where('staffType', isEqualTo: 'driver')
          .where('status', whereIn: ['online', 'on_delivery']);

      if (filterBranchIds.isNotEmpty) {
        if (filterBranchIds.length == 1) {
          trackingQuery = trackingQuery.where('branchIds',
              arrayContains: filterBranchIds.first);
        } else {
          trackingQuery = trackingQuery.where('branchIds',
              arrayContainsAny: filterBranchIds.take(10).toList());
        }
      }
      _trackingStream = trackingQuery.limit(5).snapshots();

      if (branchIdsChanged) {
        _fetchMetrics(filterBranchIds);
      }

      _lastFilterBranchIds = List.from(filterBranchIds);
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

    // 1. Active riders
    Query<Map<String, dynamic>> ridersQuery = FirebaseFirestore.instance
        .collection('staff')
        .where('staffType', isEqualTo: 'driver')
        .where('status', whereIn: ['online', 'on_delivery']);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        ridersQuery =
            ridersQuery.where('branchIds', arrayContains: branchIds.first);
      } else {
        ridersQuery = ridersQuery.where('branchIds',
            arrayContainsAny: branchIds.take(10).toList());
      }
    }

    _activeRidersSub = ridersQuery.snapshots().listen((snapshot) {
      if (mounted) {
        setState(() => _activeRiderCount = snapshot.docs.length);
      }
    });

    // 2. Today's orders — scoped to business day with safety limit
    Query<Map<String, dynamic>> ordersQuery = FirebaseFirestore.instance
        .collection('Orders')
        .where('timestamp', isGreaterThanOrEqualTo: startOfBusinessDay)
        .where('timestamp', isLessThan: endOfBusinessDay);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        ordersQuery =
            ordersQuery.where('branchIds', arrayContains: branchIds.first);
      } else {
        ordersQuery = ordersQuery.where('branchIds',
            arrayContainsAny: branchIds.take(10).toList());
      }
    }

    _todayOrdersSub = ordersQuery.limit(500).snapshots().listen((snapshot) {
      if (mounted) {
        setState(() => _totalOrdersToday = snapshot.docs.length);
      }
    });

    // 3. Delivered orders — SCOPED TO TODAY (was unbounded ALL-TIME listener)
    Query<Map<String, dynamic>> deliveredQuery = FirebaseFirestore.instance
        .collection('Orders')
        .where('status', isEqualTo: 'delivered')
        .where('timestamp', isGreaterThanOrEqualTo: startOfBusinessDay)
        .where('timestamp', isLessThan: endOfBusinessDay);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        deliveredQuery =
            deliveredQuery.where('branchIds', arrayContains: branchIds.first);
      } else {
        deliveredQuery = deliveredQuery.where('branchIds',
            arrayContainsAny: branchIds.take(10).toList());
      }
    }

    _deliveredOrdersSub =
        deliveredQuery.limit(500).snapshots().listen((snapshot) {
      double totalRating = 0;
      int ratedCount = 0;
      double totalDuration = 0;
      int durationCount = 0;

      for (var doc in snapshot.docs) {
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
    });

    // 4. Active incidents — SCOPED TO TODAY (was unbounded ALL-TIME listener)
    Query<Map<String, dynamic>> incidentsQuery = FirebaseFirestore.instance
        .collection('Orders')
        .where('status', whereIn: ['issue', 'cancelled'])
        .where('timestamp', isGreaterThanOrEqualTo: startOfBusinessDay)
        .where('timestamp', isLessThan: endOfBusinessDay);

    if (branchIds.isNotEmpty) {
      if (branchIds.length == 1) {
        incidentsQuery =
            incidentsQuery.where('branchIds', arrayContains: branchIds.first);
      } else {
        incidentsQuery = incidentsQuery.where('branchIds',
            arrayContainsAny: branchIds.take(10).toList());
      }
    }

    _incidentsSub = incidentsQuery.limit(200).snapshots().listen((snapshot) {
      if (mounted) {
        setState(() => _activeIncidents = snapshot.docs.length);
      }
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
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          'Monitoring $_activeRiderCount active riders across delivery zones.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: theme.textTheme.bodyMedium?.color
                                  ?.withOpacity(0.6),
                              fontSize: 16),
                        ),
                        const SizedBox(height: 24),

                        // Performance Metrics Row
                        _buildMetricsRow(
                            theme.primaryColor, isDark, cardBg, premiumShadow),
                        const SizedBox(height: 32),

                        // Three‑column grid
                        SizedBox(
                          height: 800,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // LEFT COLUMN: Rider list
                              Container(
                                width: 320,
                                margin: const EdgeInsets.only(right: 20),
                                child: _directoryStream == null
                                    ? const Center(
                                        child: CircularProgressIndicator())
                                    : _buildRiderList(
                                        _directoryStream!,
                                        theme.primaryColor,
                                        currentSearchQuery,
                                        cardBg,
                                        glassBorder,
                                        premiumShadow,
                                        isDark),
                              ),

                              // MIDDLE COLUMN: Map + Active tracking
                              Expanded(
                                flex: 5,
                                child: Column(
                                  children: [
                                    Expanded(
                                      flex: 3,
                                      child: _isMapFullscreen
                                          ? Container(
                                              decoration: BoxDecoration(
                                                color: cardBg,
                                                borderRadius:
                                                    BorderRadius.circular(24),
                                                border: Border.all(
                                                    color: glassBorder),
                                                boxShadow: premiumShadow,
                                              ),
                                              child: Center(
                                                child: Text('Map is Fullscreen',
                                                    style: TextStyle(
                                                        color: theme.textTheme
                                                            .bodyMedium?.color
                                                            ?.withOpacity(0.5),
                                                        fontWeight:
                                                            FontWeight.bold)),
                                              ),
                                            )
                                          : _buildMapSection(
                                              theme,
                                              theme.primaryColor,
                                              cardBg,
                                              glassBorder,
                                              premiumShadow),
                                    ),
                                    const SizedBox(height: 20),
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
                                ),
                              ),
                              const SizedBox(width: 20),

                              // RIGHT COLUMN: Rider details
                              Expanded(
                                flex: 3,
                                child: _selectedDriverDoc != null
                                    ? _DriverDetailPaneNew(
                                        driverDoc: _selectedDriverDoc!,
                                        userScope: userScope,
                                        onClose: () => setState(() {
                                          _selectedDriverId = null;
                                          _selectedDriverDoc = null;
                                        }),
                                        cardBg: cardBg,
                                        glassBorder: glassBorder,
                                        premiumShadow: premiumShadow,
                                      )
                                    : Container(
                                        decoration: BoxDecoration(
                                          color: cardBg,
                                          borderRadius:
                                              BorderRadius.circular(24),
                                          border: Border.all(
                                              color: glassBorder, width: 1),
                                          boxShadow: premiumShadow,
                                        ),
                                        child: Center(
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.two_wheeler,
                                                  size: 64,
                                                  color: theme.dividerColor),
                                              const SizedBox(height: 16),
                                              Text(
                                                'Select a rider to view details',
                                                style: TextStyle(
                                                    color: theme.textTheme
                                                        .bodyMedium?.color
                                                        ?.withOpacity(0.5),
                                                    fontSize: 16),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_isMapFullscreen)
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Container(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: _buildMapSection(
                          Theme.of(context),
                          Theme.of(context).primaryColor,
                          cardBg,
                          glassBorder,
                          premiumShadow,
                          isFullscreen: true),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMetricsRow(
      Color primary, bool isDark, Color cardBg, List<BoxShadow> premiumShadow) {
    final deliveryTarget = 30.0;
    final deliveryProgress = _avgDeliveryTime > 0
        ? (1.0 - ((_avgDeliveryTime - deliveryTarget) / deliveryTarget))
            .clamp(0.0, 1.0)
        : 0.0;

    final ordersTarget = 50;
    final ordersProgress = (_totalOrdersToday / ordersTarget).clamp(0.0, 1.0);
    final incidentProgress = (_activeIncidents / 10).clamp(0.0, 1.0);

    return SizedBox(
      width: double.infinity,
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _MetricCard(
                title: 'Avg. Delivery Time',
                value: '${_avgDeliveryTime.toStringAsFixed(1)} min',
                change:
                    _avgDeliveryTime <= deliveryTarget ? 'On Target' : 'Slow',
                progress: deliveryProgress,
                color: primary,
                icon: Icons.timer_outlined,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
              const SizedBox(width: 16),
              _MetricCard(
                title: 'Total Orders Today',
                value: '$_totalOrdersToday',
                change: 'Live',
                progress: ordersProgress,
                color: Colors.blueAccent,
                icon: Icons.delivery_dining_outlined,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
              const SizedBox(width: 16),
              _MetricCard(
                title: 'Customer Rating',
                value: _avgRating.toStringAsFixed(2),
                change: _avgRating >= 4.0
                    ? 'Good'
                    : (_avgRating >= 3.0 ? 'Fair' : 'Low'),
                progress: _avgRating / 5,
                color: Colors.orangeAccent,
                icon: Icons.stars_outlined,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
              const SizedBox(width: 16),
              _MetricCard(
                title: 'Active Incidents',
                value: '$_activeIncidents',
                change: _activeIncidents == 0
                    ? 'None'
                    : (_activeIncidents <= 2 ? 'Low' : 'High'),
                progress: incidentProgress,
                color: Colors.redAccent,
                isIncident: true,
                icon: Icons.report_problem_outlined,
                cardBg: cardBg,
                premiumShadow: premiumShadow,
                isDark: isDark,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRiderList(
      Stream<QuerySnapshot<Map<String, dynamic>>> stream,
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
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: stream,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  _logFirestoreQueryError('Rider Directory', snapshot.error);
                  return ProfessionalErrorWidget(
                    title: 'Error',
                    message: snapshot.error.toString(),
                    icon: Icons.error_outline,
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                var docs = snapshot.data!.docs;

                // Apply search filter
                if (currentSearchQuery.isNotEmpty) {
                  final q = currentSearchQuery.toLowerCase();
                  docs = docs.where((doc) {
                    final data = doc.data();
                    final name = (data['name'] as String? ?? '').toLowerCase();
                    final email =
                        (data['email'] as String? ?? '').toLowerCase();
                    return name.contains(q) || email.contains(q);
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
                            final latLng = _driverLatLng(doc.data());
                            if (latLng != null) {
                              _mapController.move(latLng, 14.0);
                            }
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

  LatLng? _driverLatLng(Map<String, dynamic> data) {
    final rawLocation = data['currentLocation'] ??
        data['location'] ??
        data['lastLocation'] ??
        data['liveLocation'];

    if (rawLocation is GeoPoint) {
      return _validLatLng(rawLocation.latitude, rawLocation.longitude);
    }

    if (rawLocation is Map) {
      final location = rawLocation.cast<dynamic, dynamic>();
      final lat = _asDouble(location['lat'] ?? location['latitude']);
      final lng = _asDouble(
          location['lng'] ?? location['lon'] ?? location['longitude']);
      if (lat != null && lng != null) {
        return _validLatLng(lat, lng);
      }
    }

    final lat = _asDouble(data['lat'] ?? data['latitude']);
    final lng = _asDouble(data['lng'] ?? data['lon'] ?? data['longitude']);
    if (lat != null && lng != null) {
      return _validLatLng(lat, lng);
    }
    return null;
  }

  LatLng? _validLatLng(double lat, double lng) {
    if (lat == 0 && lng == 0) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return LatLng(lat, lng);
  }

  double? _asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  Marker _buildDriverMarker(
    QueryDocumentSnapshot<Map<String, dynamic>> doc, {
    VoidCallback? onTap,
  }) {
    final data = doc.data();
    final point = _driverLatLng(data)!;
    final imageUrl = (data['profileImageUrl'] ?? '').toString();
    final stateColor =
        RiderStatusUtils.color(data, primary: Theme.of(context).primaryColor);
    final marker = Tooltip(
      message: (data['name'] ?? 'Rider').toString(),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF303134)
                  : Colors.white,
              shape: BoxShape.circle,
              border: Border.all(
                color: stateColor,
                width: 2,
              ),
            ),
            child: SafeNetworkAvatar(
              imageUrl: imageUrl,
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
                color: stateColor,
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
    );

    return Marker(
      point: point,
      width: 60,
      height: 60,
      child: onTap == null
          ? marker
          : GestureDetector(
              onTap: onTap,
              child: marker,
            ),
    );
  }

  Widget _buildMapEmptyState(String message, ThemeData theme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_off_outlined,
              size: 40, color: theme.dividerColor),
          const SizedBox(height: 8),
          Text(message,
              style: TextStyle(
                  color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5))),
        ],
      ),
    );
  }

  Widget _buildMapErrorState(Object? error) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Could not load live rider locations: $error',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.red),
        ),
      ),
    );
  }

  Widget _buildMapSection(ThemeData theme, Color primary, Color cardBg,
      Color glassBorder, List<BoxShadow> premiumShadow,
      {bool isFullscreen = false}) {
    return Container(
      key: _mapKey,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius:
            isFullscreen ? BorderRadius.zero : BorderRadius.circular(24),
        border: isFullscreen ? null : Border.all(color: glassBorder, width: 1),
        boxShadow: isFullscreen ? [] : premiumShadow,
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
                      color: Colors.green, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Text(
                  'Live View',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: theme.textTheme.bodyLarge?.color),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _mapStream == null
                      ? null
                      : () {
                          setState(() {
                            _isMapFullscreen = !_isMapFullscreen;
                          });
                        },
                  icon: Icon(
                      isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                      size: 18),
                  label: Text(
                      isFullscreen ? 'Exit Full Screen' : 'Full Screen Map',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  style: TextButton.styleFrom(foregroundColor: primary),
                ),
              ],
            ),
          ),
          Divider(
              height: 1,
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF5F6368)
                  : Colors.grey.shade200),
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _mapStream,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return _buildMapErrorState(snapshot.error);
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final docs = snapshot.data!.docs;

                final markers = <Marker>[];
                for (final doc in docs) {
                  if (_driverLatLng(doc.data()) == null) continue;

                  if (_selectedDriverId != null &&
                      doc.id != _selectedDriverId) {
                    continue; // Isolate the selected rider
                  }

                  markers.add(_buildDriverMarker(
                    doc,
                    onTap: () {
                      setState(() {
                        if (doc.id == _selectedDriverId) {
                          _selectedDriverId = null;
                          _selectedDriverDoc = null;
                        } else {
                          _selectedDriverId = doc.id;
                          _selectedDriverDoc = doc;

                          final latLng = _driverLatLng(doc.data());
                          if (latLng != null) {
                            _mapController.move(latLng, 14.0);
                          }
                        }
                      });
                    },
                  ));
                }

                if (markers.isEmpty) {
                  return _buildMapEmptyState(
                      'No live rider locations yet.', theme);
                }

                return FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: markers.isNotEmpty
                        ? markers.first.point
                        : const LatLng(25.2854, 51.5310),
                    initialZoom: 12,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.example.app',
                      tileProvider: CancellableNetworkTileProvider(
                          silenceExceptions: true),
                      errorTileCallback: (tile, error, stackTrace) {
                        debugPrint('Rider map tile failed: $error');
                      },
                    ),
                    MarkerLayer(markers: markers),
                  ],
                );
              },
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            decoration: const BoxDecoration(
              color: Colors.transparent, // Let cardBg show through
            ),
            child: Row(
              children: [
                Row(
                  children: [
                    Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                            color: primary, shape: BoxShape.circle)),
                    const SizedBox(width: 8),
                    Text('On Delivery',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: theme.textTheme.bodyMedium?.color)),
                  ],
                ),
                const SizedBox(width: 24),
                Row(
                  children: [
                    Container(
                        width: 10,
                        height: 10,
                        decoration: const BoxDecoration(
                            color: Colors.green, shape: BoxShape.circle)),
                    const SizedBox(width: 8),
                    Text('Available',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: theme.textTheme.bodyMedium?.color)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              'Active Delivery Tracking',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
          ),
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _trackingStream,
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final docs = snapshot.data!.docs
                    .where((doc) => RiderStatusUtils.isBusy(doc.data()))
                    .toList();
                if (docs.isEmpty) {
                  return Center(
                    child: Text('No active deliveries',
                        style: TextStyle(
                            color: theme.textTheme.bodyMedium?.color
                                ?.withOpacity(0.5))),
                  );
                }
                return ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: docs.length,
                  itemBuilder: (context, index) {
                    final doc = docs[index];
                    final data = doc.data();
                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(16),
                      // Subtle contrast for inner boxes without breaking the clean look
                      decoration: BoxDecoration(
                        color: isDark
                            ? const Color(0xFF202124)
                            : const Color(0xFFF9FAFB),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: glassBorder),
                      ),
                      child: Row(
                        children: [
                          SafeNetworkAvatar(
                            imageUrl: data['profileImageUrl']?.toString(),
                            radius: 20,
                            iconColor: theme.dividerColor,
                            backgroundColor: Colors.transparent,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  data['name'] ?? 'Unknown',
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                      color: theme.textTheme.bodyLarge?.color),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Order: ${data['assignedOrderId'] ?? 'N/A'}',
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: theme.textTheme.bodyMedium?.color
                                          ?.withOpacity(0.5)),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                '${(data['distanceToNext'] ?? '?')} km',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                    color: Colors.orange),
                              ),
                              Text(
                                'ETA: ${(data['eta'] ?? '?')} min',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.grey[600]),
                              ),
                            ],
                          ),
                        ],
                      ),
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

  void _showDriverDialog(BuildContext context, UserScopeService userScope,
      {DocumentSnapshot<Map<String, dynamic>>? driverDoc}) {
    showDialog(
      context: context,
      builder: (context) =>
          _DriverDialog(userScope: userScope, driverDoc: driverDoc),
    );
  }

  void _showTrackingDialog(BuildContext context, DocumentSnapshot driverDoc) {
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
                    'Live Tracking: ${(driverDoc.data() as Map)['name'] ?? 'Driver'}',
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
                  child: StreamBuilder<DocumentSnapshot>(
                    stream: driverDoc.reference.snapshots(),
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }

                      final data =
                          snapshot.data!.data() as Map<String, dynamic>? ?? {};
                      final geoPoint = data['currentLocation'] as GeoPoint?;
                      final status = data['status'] ?? 'offline';

                      if (geoPoint == null ||
                          (geoPoint.latitude == 0 && geoPoint.longitude == 0)) {
                        return const Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.location_off,
                                  size: 64, color: Colors.grey),
                              SizedBox(height: 16),
                              Text('No GPS data available for this driver'),
                            ],
                          ),
                        );
                      }

                      final position =
                          LatLng(geoPoint.latitude, geoPoint.longitude);

                      return FlutterMap(
                        options: MapOptions(
                          initialCenter: position,
                          initialZoom: 15,
                        ),
                        children: [
                          TileLayer(
                            urlTemplate:
                                'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            userAgentPackageName: 'com.example.app',
                            tileProvider: CancellableNetworkTileProvider(
                                silenceExceptions: true),
                            errorTileCallback: (tile, error, stackTrace) {
                              debugPrint('Rider tracking tile failed: $error');
                            },
                          ),
                          MarkerLayer(
                            markers: [
                              Marker(
                                point: position,
                                width:
                                    120, // Increased to avoid clipping labels
                                height: 80,

                                child: Column(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: status == 'online'
                                            ? Colors.green
                                            : Theme.of(context).primaryColor,
                                        borderRadius: BorderRadius.circular(8),
                                        boxShadow: [
                                          BoxShadow(
                                            color:
                                                Colors.black.withOpacity(0.1),
                                            blurRadius: 4,
                                          )
                                        ],
                                      ),
                                      child: Text(
                                        data['name'] ?? 'Driver',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: Theme.of(context).brightness ==
                                                  Brightness.dark
                                              ? const Color(0xFF303134)
                                              : Colors.white,
                                        ),
                                      ),
                                    ),
                                    Icon(
                                      Icons.location_on,
                                      color: status == 'online'
                                          ? Colors.green
                                          : (status == 'on_delivery'
                                              ? Colors.orange
                                              : Colors.grey),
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
                  ),
                ),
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

class _DriverListTile extends StatelessWidget {
  final DocumentSnapshot doc;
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
    final data = doc.data() as Map<String, dynamic>;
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

// ✅ 3. THE FIX: Perfectly Clean Premium KPI Cards (No Gradients)
class _MetricCard extends StatelessWidget {
  final String title;
  final String value;
  final String change;
  final double progress; // 0..1
  final Color color;
  final bool isIncident;
  final IconData? icon;
  final Color cardBg;
  final List<BoxShadow> premiumShadow;
  final bool isDark;

  const _MetricCard({
    required this.title,
    required this.value,
    required this.change,
    required this.progress,
    required this.color,
    this.isIncident = false,
    this.icon,
    required this.cardBg,
    required this.premiumShadow,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = isIncident ? Colors.red : color;

    return Container(
      width: 220,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cardBg, // ✅ Clean white floating background
        borderRadius: BorderRadius.circular(24), // Matches all wrappers
        border: Border.all(
          color: isDark
              ? const Color(0xFF3C4043).withOpacity(0.15)
              : statusColor.withOpacity(0.15), // ✅ Hint of color on the border
          width: 1,
        ),
        boxShadow: premiumShadow, // ✅ Deep elevated shadow
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: theme.textTheme.bodyMedium?.color
                        ?.withOpacity(isDark ? 0.8 : 0.5),
                  ),
                ),
              ),
              if (icon != null)
                Icon(
                  icon,
                  color: statusColor.withOpacity(isDark
                      ? 0.8
                      : 0.6), // ✅ Subtle hint of color for the icon
                  size: 20,
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w900,
                    color: theme.textTheme.bodyLarge?.color,
                    letterSpacing: -1.0,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  change.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              minHeight: 6,
              value: progress.clamp(0.0, 1.0),
              backgroundColor: isDark
                  ? Colors.white.withOpacity(0.08)
                  : Colors.grey[200]!.withOpacity(0.5),
              valueColor: AlwaysStoppedAnimation<Color>(statusColor),
            ),
          ),
        ],
      ),
    );
  }
}

// ========== DETAIL PANE ==========
class _DriverDetailPaneNew extends StatefulWidget {
  final DocumentSnapshot driverDoc;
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
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = widget.driverDoc.data() as Map<String, dynamic>;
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
                            driverDoc: widget.driverDoc
                                as DocumentSnapshot<Map<String, dynamic>>,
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
                              _realAverageRating?.toStringAsFixed(1) ?? '0.0',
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

  @override
  void initState() {
    super.initState();
    _isEdit = widget.driverDoc != null;
    final data = widget.driverDoc?.data();

    _nameCtrl = TextEditingController(text: data?['name']?.toString() ?? '');
    _emailCtrl = TextEditingController(text: data?['email']?.toString() ?? '');
    _phoneCtrl = TextEditingController(text: data?['phone']?.toString() ?? '');
    _profileImgCtrl =
        TextEditingController(text: data?['profileImageUrl']?.toString() ?? '');
    _status = data?['status']?.toString() ?? 'offline';
    _isAvailable = data?['isAvailable'] ?? false;
    _isActive = data?['isActive'] ?? true;
    _selectedBranchIds = List<String>.from(data?['branchIds'] ?? []);

    // New Fields initialization
    _passportNumberCtrl =
        TextEditingController(text: data?['passportNumber']?.toString() ?? '');
    _qidCtrl = TextEditingController(text: data?['qid']?.toString() ?? '');
    _salaryCtrl =
        TextEditingController(text: data?['salary']?.toString() ?? '0');

    _totalDeliveries = (data?['totalDeliveries'] as num?)?.toInt() ?? 0;
    _totalRatings = (data?['totalRatings'] as num?)?.toInt() ?? 0;
    _ratingCount = (data?['ratingCount'] as num?)?.toInt() ?? 0;
    _rating = data?['rating']?.toString() ?? '0';

    _createdAt = data?['createdAt'] as Timestamp?;
    _createdBy = data?['createdBy']?.toString();

    // Permissions map parsing
    if (data?['permissions'] is Map) {
      final p = data!['permissions'] as Map<String, dynamic>;
      _permissions.forEach((key, value) {
        if (p.containsKey(key)) {
          _permissions[key] = p[key] ?? false;
        }
      });
    }

    // Role Fields map parsing
    final roleFields = data?['roleFields'] as Map<String, dynamic>? ?? {};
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
      if (data?['vehicle'] is Map) {
        final v = data!['vehicle'] as Map<String, dynamic>;
        vType = v['type']?.toString() ?? 'bike';
        vNum = v['number']?.toString() ?? '';
      } else if (data?['vehicle'] != null) {
        vType = data?['vehicle'].toString() ?? 'bike';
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

    if (!widget.userScope.isSuperAdmin) {
      _selectedBranchIds = widget.userScope.branchIds;
    }

    if (_selectedBranchIds.isEmpty && !widget.userScope.isSuperAdmin) {
      showAppErrorDialog(
        context,
        Exception('You are not assigned to any branch.'),
      );
      setState(() => _isLoading = false);
      return;
    }

    try {
      final now = Timestamp.now();
      final currentUserEmail = widget.userScope.userEmail;

      final existingAssignedOrderId =
          _isEdit ? (widget.driverDoc!.data()!['assignedOrderId'] ?? '') : '';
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
        'salary': int.tryParse(_salaryCtrl.text.trim()) ?? 0,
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
        'fcmToken': _isEdit ? widget.driverDoc!.data()!['fcmToken'] ?? '' : '',
        'rating': _rating,
        'ratingCount': _ratingCount,
        'totalDeliveries': _totalDeliveries,
        'totalRatings': _totalRatings,
        'currentLocation': _isEdit
            ? widget.driverDoc!.data()!['currentLocation'] ??
                const GeoPoint(0, 0)
            : const GeoPoint(0, 0),
      };

      if (_isEdit) {
        // Preserving createdAt/createdBy
        driverData['createdAt'] = _createdAt ?? now;
        driverData['createdBy'] = _createdBy ?? currentUserEmail;
        await widget.driverDoc!.reference.update(driverData);
      } else {
        // ✅ ATOMIC STEP 1: Create Firebase Auth account
        final authService = context.read<AuthService>();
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
          await context.read<AuthService>().deleteStaffAuth(email, password);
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
    final primary = theme.primaryColor;

    final inputDecoration = InputDecoration(
      filled: true,
      fillColor: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF303134)
          : Colors.white,
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: theme.dividerColor)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: theme.dividerColor)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: primary, width: 2)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      labelStyle:
          TextStyle(color: theme.textTheme.bodyMedium?.color?.withOpacity(0.7)),
      hintStyle:
          TextStyle(color: theme.textTheme.bodyMedium?.color?.withOpacity(0.4)),
    );

    return Dialog(
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF303134)
          : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 850),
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
                        color: Colors.white.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(12)),
                    child: Icon(
                      _isEdit ? Icons.edit : Icons.person_add,
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF303134)
                          : Colors.white,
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
                            color:
                                Theme.of(context).brightness == Brightness.dark
                                    ? const Color(0xFF303134)
                                    : Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.bold),
                      ),
                      Text(
                        _isEdit
                            ? 'Update rider information'
                            : 'Fill in rider details below',
                        style: TextStyle(
                            color: Colors.white.withOpacity(0.8), fontSize: 13),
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
                        validator: (v) =>
                            v!.isEmpty ? 'Email is required' : null,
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
                          color: Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF303134)
                              : Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: theme.dividerColor),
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
                                  ? (widget.driverDoc!
                                              .data()!['assignedOrderId'] ??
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
                          color: Theme.of(context).scaffoldBackgroundColor,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.grey[300]!),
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
                                            fontWeight: FontWeight.bold,
                                            color: Colors.white)),
                                    Text(
                                        '${widget.userScope.branchIds.length} branch(es) assigned',
                                        style: TextStyle(
                                            color:
                                                Colors.white.withOpacity(0.7),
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
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white,
                border: Border(top: BorderSide(color: theme.dividerColor)),
                borderRadius:
                    const BorderRadius.vertical(bottom: Radius.circular(20)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: OutlinedButton.styleFrom(
                        foregroundColor:
                            theme.textTheme.bodyLarge?.color?.withOpacity(0.7),
                        side: BorderSide(color: theme.dividerColor),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _onSave,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      ),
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
    final data = order.data() as Map<String, dynamic>? ?? {};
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

    final timestampsMap = data['timestamps'] as Map<String, dynamic>? ?? {};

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
                            Text(rating.toStringAsFixed(1),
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
