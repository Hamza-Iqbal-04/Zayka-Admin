import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:file_saver/file_saver.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterSelector.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';

class CustomerOutreachScreenLarge extends StatefulWidget {
  const CustomerOutreachScreenLarge({super.key});

  @override
  State<CustomerOutreachScreenLarge> createState() =>
      _CustomerOutreachScreenLargeState();
}

class _CustomerOutreachScreenLargeState
    extends State<CustomerOutreachScreenLarge> {
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _campaignNameController = TextEditingController();
  final TextEditingController _emailSubjectController =
      TextEditingController(text: 'A special offer from Zayka');
  final TextEditingController _mediaUrlController = TextEditingController();
  final TextEditingController _messageController = TextEditingController(
    text:
        'Hi {name}, enjoy {offer} at Zayka. Use {code} on your next order. Reply STOP to opt out.',
  );

  DateTimeRange _range = DateTimeRange(
    start: TimeUtils.startOfRestaurantDay(
      TimeUtils.nowQatar().subtract(const Duration(days: 90)),
    ),
    end: TimeUtils.endOfRestaurantDay(TimeUtils.nowQatar()),
  );
  String _segment = 'All';
  String _recipientScope = 'filtered';
  String? _selectedOfferId;
  int _orderLimit = 2000;
  bool _isQueuing = false;
  Future<_AudienceData>? _audienceFuture;
  String _audienceFutureKey = '';
  Uint8List? _selectedMediaBytes;
  String? _selectedMediaName;
  String? _selectedMediaMimeType;
  int? _selectedMediaSize;
  final Set<String> _selectedChannels = {'whatsapp'};
  final Set<String> _selectedCustomerKeys = {};

  static const int _maxOfferImageBytes = 5 * 1024 * 1024;

  static const List<String> _segments = [
    'All',
    'Reachable',
    'WhatsApp',
    'Email',
    'VIP',
    'At Risk',
    'Coupon Users',
    'No Contact',
  ];

  @override
  void dispose() {
    _searchController.dispose();
    _campaignNameController.dispose();
    _emailSubjectController.dispose();
    _mediaUrlController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<_AudienceData> _getAudienceFuture(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final normalized = _normalizeBranchIds(branchIds);
    final key = [
      normalized.join('|'),
      isSuperAdmin,
      _range.start.millisecondsSinceEpoch,
      _range.end.millisecondsSinceEpoch,
      _orderLimit,
    ].join('::');

    if (_audienceFuture == null || _audienceFutureKey != key) {
      _audienceFutureKey = key;
      _audienceFuture = _loadAudienceData(normalized, isSuperAdmin);
    }
    return _audienceFuture!;
  }

  Future<_AudienceData> _loadAudienceData(
    List<String> branchIds,
    bool isSuperAdmin,
  ) async {
    final ordersFuture = _fetchOrders(branchIds, isSuperAdmin);
    final customerDocsFuture = _fetchCustomerDocuments(branchIds, isSuperAdmin);
    final offersFuture = _fetchOffers(branchIds);
    final campaignFuture = _fetchRecentCampaigns(branchIds, isSuperAdmin);
    final results = await Future.wait([
      ordersFuture,
      customerDocsFuture,
      offersFuture,
      campaignFuture,
    ]);
    final orders = results[0] as List<Map<String, dynamic>>;
    final customerDocs = results[1] as List<Map<String, dynamic>>;
    final offers = results[2] as List<_PromoOffer>;
    final campaigns = results[3] as List<Map<String, dynamic>>;

    final profilesByKey = <String, _CustomerProfile>{};
    for (final order in orders) {
      final name = _cleanName(_firstString(order, const [
        'customerName',
        'customer_name',
        'name',
        'customer',
      ]));
      final phone = _cleanPhone(_firstString(order, const [
        'customerPhone',
        'phone',
        'mobile',
        'phoneNumber',
      ]));
      final email = _cleanEmail(_firstString(order, const [
        'customerEmail',
        'email',
        'userEmail',
      ]));
      final key = _customerKey(
        name: name,
        phone: phone,
        email: email,
        fallbackId: 'order:${order['docId'] ?? ''}',
      );
      final profile = profilesByKey.putIfAbsent(
        key,
        () => _CustomerProfile(
          key: key,
          name: name,
          phone: phone,
          email: email,
        ),
      );
      profile.absorbOrder(order);
    }

    for (final doc in customerDocs) {
      final name = _cleanName(_firstString(doc, const [
        'name',
        'customerName',
        'customer_name',
        'displayName',
        'fullName',
      ]));
      final phone = _cleanPhone(_firstString(doc, const [
        'phone',
        'customerPhone',
        'mobile',
        'phoneNumber',
        'whatsapp',
      ]));
      final email = _cleanEmail(_firstString(doc, const [
        'email',
        'customerEmail',
        'userEmail',
      ]));
      final key = _customerKey(
        name: name,
        phone: phone,
        email: email,
        fallbackId:
            '${doc['sourceCollection'] ?? 'customer'}:${doc['docId'] ?? ''}',
      );
      final profile = profilesByKey.putIfAbsent(
        key,
        () => _CustomerProfile(
          key: key,
          name: name,
          phone: phone,
          email: email,
        ),
      );
      profile.absorbCustomerDocument(doc);
    }

    final profiles = profilesByKey.values.toList()
      ..sort((a, b) => b.totalSpend.compareTo(a.totalSpend));
    return _AudienceData(
      customers: profiles,
      offers: offers,
      recentCampaigns: campaigns,
      orderCount: orders.length,
      customerRecordCount: customerDocs.length,
    );
  }

  Future<List<Map<String, dynamic>>> _fetchOrders(
    List<String> branchIds,
    bool isSuperAdmin,
  ) async {
    if (!isSuperAdmin && branchIds.isEmpty) return [];
    final base = FirebaseFirestore.instance
        .collection(AppConstants.collectionOrders)
        .where(
          'timestamp',
          isGreaterThanOrEqualTo: Timestamp.fromDate(_range.start),
        )
        .where(
          'timestamp',
          isLessThanOrEqualTo: Timestamp.fromDate(_range.end),
        )
        .orderBy('timestamp', descending: true)
        .limit(_orderLimit);

    final docsById = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
    if (branchIds.isEmpty) {
      final snap = await base.get();
      for (final doc in snap.docs) {
        docsById[doc.id] = doc;
      }
    } else {
      try {
        for (var i = 0; i < branchIds.length; i += 10) {
          final chunk =
              branchIds.sublist(i, (i + 10).clamp(0, branchIds.length));
          final snap =
              await base.where('branchIds', arrayContainsAny: chunk).get();
          for (final doc in snap.docs) {
            docsById[doc.id] = doc;
          }
        }
      } catch (e) {
        debugPrint('Unable to load branch-filtered outreach orders: $e');
      }
    }

    return docsById.values.map((doc) {
      final data = Map<String, dynamic>.from(doc.data());
      data['docId'] = doc.id;
      return data;
    }).toList();
  }

  Future<List<Map<String, dynamic>>> _fetchCustomerDocuments(
    List<String> branchIds,
    bool isSuperAdmin,
  ) async {
    final docsBySourceId = <String, Map<String, dynamic>>{};
    await Future.wait([
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'Users',
        branchIds: branchIds,
        isSuperAdmin: isSuperAdmin,
      ),
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'customers',
        branchIds: branchIds,
        isSuperAdmin: isSuperAdmin,
      ),
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'customer_profiles',
        branchIds: branchIds,
        isSuperAdmin: isSuperAdmin,
      ),
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'recipients',
        branchIds: branchIds,
        isSuperAdmin: isSuperAdmin,
      ),
    ]);
    return docsBySourceId.values.toList();
  }

  Future<void> _appendCustomerDocuments(
    Map<String, Map<String, dynamic>> docsBySourceId, {
    required String collection,
    required List<String> branchIds,
    required bool isSuperAdmin,
  }) async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection(collection)
          .limit(5000)
          .get();
      for (final doc in snap.docs) {
        final data = <String, dynamic>{
          'docId': doc.id,
          'sourceCollection': collection,
          ...doc.data(),
        };
        if (!_looksLikeCustomerProfile(data)) continue;
        if (!isSuperAdmin &&
            !_matchesBranchScope(data, branchIds, includeGlobal: true)) {
          continue;
        }
        docsBySourceId['$collection/${doc.id}'] = data;
      }
    } catch (e) {
      debugPrint('Unable to load $collection customer documents: $e');
    }
  }

  Future<List<_PromoOffer>> _fetchOffers(List<String> branchIds) async {
    final offers = <_PromoOffer>[];
    await Future.wait([
      _appendOffers(
        offers,
        collection: AppConstants.collectionCoupons,
        type: 'Coupon',
        activeField: 'active',
        branchIds: branchIds,
      ),
      _appendOffers(
        offers,
        collection: 'promoSales',
        type: 'Sale',
        activeField: 'isActive',
        branchIds: branchIds,
      ),
      _appendOffers(
        offers,
        collection: 'combos',
        type: 'Combo',
        activeField: 'isActive',
        branchIds: branchIds,
      ),
    ]);
    offers.sort((a, b) => a.label.compareTo(b.label));
    return offers;
  }

  Future<void> _appendOffers(
    List<_PromoOffer> offers, {
    required String collection,
    required String type,
    required String activeField,
    required List<String> branchIds,
  }) async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection(collection)
          .where(activeField, isEqualTo: true)
          .limit(200)
          .get();
      for (final doc in snap.docs) {
        final data = doc.data();
        if (!_matchesBranchScope(data, branchIds, includeGlobal: true)) {
          continue;
        }
        if (!_isCurrentlyValidOffer(data)) continue;
        offers.add(_PromoOffer.fromDoc(doc.id, type, data));
      }
    } catch (e) {
      debugPrint('Unable to load $type offers for outreach: $e');
    }
  }

  Future<List<Map<String, dynamic>>> _fetchRecentCampaigns(
    List<String> branchIds,
    bool isSuperAdmin,
  ) async {
    try {
      Query<Map<String, dynamic>> query = FirebaseFirestore.instance
          .collection(AppConstants.collectionMarketingCampaigns)
          .orderBy('createdAt', descending: true)
          .limit(12);
      final docs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: query,
        branchIds: branchIds,
        isSuperAdmin: isSuperAdmin && branchIds.isEmpty,
        operation: 'Customer outreach recent campaigns',
      );
      return docs
          .map((doc) => {'id': doc.id, ...doc.data()})
          .where((data) => isSuperAdmin || _matchesBranchScope(data, branchIds))
          .toList();
    } catch (e) {
      debugPrint('Unable to load recent outreach campaigns: $e');
      return [];
    }
  }

  List<_CustomerProfile> _filteredCustomers(_AudienceData data) {
    final query = _searchController.text.trim().toLowerCase();
    return data.customers.where((customer) {
      if (!_matchesSegment(customer)) return false;
      if (query.isEmpty) return true;
      return customer.name.toLowerCase().contains(query) ||
          customer.phone.contains(query) ||
          customer.email.toLowerCase().contains(query) ||
          customer.couponCodes
              .any((code) => code.toLowerCase().contains(query));
    }).toList();
  }

  String get _effectiveRecipientScope =>
      _selectedCustomerKeys.isNotEmpty ? 'selected' : _recipientScope;

  List<_CustomerProfile> _selectedCustomersFrom(List<_CustomerProfile> all) {
    if (_selectedCustomerKeys.isEmpty) return <_CustomerProfile>[];
    return all.where((c) => _selectedCustomerKeys.contains(c.key)).toList();
  }

  List<_CustomerProfile> _campaignSource({
    required List<_CustomerProfile> allCustomers,
    required List<_CustomerProfile> filteredCustomers,
  }) {
    if (_effectiveRecipientScope == 'selected') {
      return _selectedCustomersFrom(allCustomers);
    }
    return filteredCustomers;
  }

  bool _matchesSegment(_CustomerProfile c) {
    switch (_segment) {
      case 'Reachable':
        return c.canReceiveAny;
      case 'WhatsApp':
        return c.canReceiveWhatsapp;
      case 'Email':
        return c.canReceiveEmail;
      case 'VIP':
        return c.orderCount >= 5 || c.totalSpend >= 1000;
      case 'At Risk':
        final last = c.lastOrderAt;
        return last != null &&
            TimeUtils.nowQatar().difference(last).inDays >= 30;
      case 'Coupon Users':
        return c.couponCodes.isNotEmpty;
      case 'No Contact':
        return !c.canReceiveAny;
      case 'All':
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final colors = context.appColors;
    final future = _getAudienceFuture(branchIds, userScope.isSuperAdmin);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: FutureBuilder<_AudienceData>(
        future: future,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            debugPrint(
                'Customer outreach audience load failed: ${snapshot.error}');
            return _errorState(
              'Refresh Customer Outreach. If audience data still does not load, contact an admin.',
              colors,
            );
          }
          if (!snapshot.hasData) {
            return Center(
                child: CircularProgressIndicator(color: colors.primary));
          }

          final data = snapshot.data!;
          final filtered = _filteredCustomers(data);
          final selected = data.customers
              .where((c) => _selectedCustomerKeys.contains(c.key))
              .toList();

          return LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 1200;
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(32, 24, 32, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildHeader(colors, data, filtered),
                    const SizedBox(height: 20),
                    _buildFilters(colors),
                    const SizedBox(height: 20),
                    _buildKpis(colors, data, filtered),
                    const SizedBox(height: 20),
                    if (compact) ...[
                      _buildCampaignBuilder(colors, data, filtered, selected),
                      const SizedBox(height: 20),
                      _buildAudienceTable(colors, filtered),
                    ] else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              child: _buildAudienceTable(colors, filtered)),
                          const SizedBox(width: 20),
                          SizedBox(
                            width: 420,
                            child: _buildCampaignBuilder(
                                colors, data, filtered, selected),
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
    );
  }

  Widget _buildHeader(
    AppThemeColors colors,
    _AudienceData data,
    List<_CustomerProfile> filtered,
  ) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        OutlinedButton.icon(
          onPressed: () => _exportAudienceCsv(filtered),
          icon: const Icon(Icons.download_outlined, size: 18),
          label: const Text('Export Audience in CSV'),
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.primary,
            side: BorderSide(color: colors.borderStrong),
          ),
        ),
        const SizedBox(width: 12),
        ElevatedButton.icon(
          onPressed: () {
            setState(() {
              _audienceFuture = null;
              _selectedCustomerKeys.clear();
            });
          },
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Refresh'),
          style: ElevatedButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: colors.onPrimary,
          ),
        ),
      ],
    );
  }

  Widget _buildFilters(AppThemeColors colors) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _panelDecoration(colors),
      child: Row(
        children: [
          const BranchFilterSelector(),
          const SizedBox(width: 14),
          OutlinedButton.icon(
            onPressed: _pickRange,
            icon: const Icon(Icons.date_range_rounded, size: 18),
            label: Text(
              '${DateFormat('dd MMM').format(_range.start)} - ${DateFormat('dd MMM').format(_range.end)}',
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: colors.textPrimary,
              side: BorderSide(color: colors.border),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: TextField(
              controller: _searchController,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Search customers, phone, email, coupon...',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                filled: true,
                fillColor: colors.surfaceSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.border),
                ),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 14),
          DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: _orderLimit,
              items: const [500, 1000, 2000, 5000]
                  .map((value) => DropdownMenuItem<int>(
                        value: value,
                        child: Text('$value orders'),
                      ))
                  .toList(),
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _orderLimit = value;
                  _audienceFuture = null;
                });
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpis(
    AppThemeColors colors,
    _AudienceData data,
    List<_CustomerProfile> filtered,
  ) {
    final reachable = filtered.where((c) => c.canReceiveAny).length;
    final whatsapp = filtered.where((c) => c.canReceiveWhatsapp).length;
    final email = filtered.where((c) => c.canReceiveEmail).length;
    final revenue =
        filtered.fold<double>(0, (total, c) => total + c.totalSpend);
    return Row(
      children: [
        _kpi(
            colors,
            'Customers',
            filtered.length.toString(),
            '${data.orderCount} orders · ${data.customerRecordCount} profiles',
            Icons.groups_2_outlined),
        const SizedBox(width: 16),
        _kpi(
            colors,
            'Reachable',
            reachable.toString(),
            '$whatsapp WhatsApp / $email email',
            Icons.mark_chat_unread_outlined),
        const SizedBox(width: 16),
        _kpi(colors, 'Customer Revenue', CurrencyFormatter.format(revenue),
            'From selected range', Icons.payments_outlined),
        const SizedBox(width: 16),
        _kpi(colors, 'Selected', _selectedCustomerKeys.length.toString(),
            'Ready for individual/bulk sends', Icons.check_circle_outline),
      ],
    );
  }

  Widget _kpi(AppThemeColors colors, String label, String value, String subtext,
      IconData icon) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: _panelDecoration(colors),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: colors.primary, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label.toUpperCase(),
                      style: TextStyle(
                        color: colors.textMuted,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                      )),
                  const SizedBox(height: 4),
                  Text(value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                      )),
                  Text(subtext,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.textMuted, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAudienceTable(
    AppThemeColors colors,
    List<_CustomerProfile> customers,
  ) {
    final allVisibleSelected = customers.isNotEmpty &&
        customers.every((c) => _selectedCustomerKeys.contains(c.key));
    return Container(
      decoration: _panelDecoration(colors),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Audience',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  children: _segments
                      .map((segment) => ChoiceChip(
                            label: Text(segment),
                            selected: _segment == segment,
                            onSelected: (_) => setState(() {
                              _segment = segment;
                              _selectedCustomerKeys.clear();
                            }),
                            selectedColor: colors.primary,
                            labelStyle: TextStyle(
                              color: _segment == segment
                                  ? colors.onPrimary
                                  : colors.textSecondary,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ))
                      .toList(),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.border),
          if (customers.isEmpty)
            _emptyState(colors)
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingTextStyle: TextStyle(
                  color: colors.textMuted,
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                ),
                dataTextStyle: TextStyle(color: colors.textPrimary),
                columns: [
                  DataColumn(
                    label: Checkbox(
                      value: allVisibleSelected,
                      onChanged: (value) {
                        setState(() {
                          if (value == true) {
                            _selectedCustomerKeys
                                .addAll(customers.map((c) => c.key));
                            _recipientScope = 'selected';
                          } else {
                            _selectedCustomerKeys
                                .removeAll(customers.map((c) => c.key));
                            if (_selectedCustomerKeys.isEmpty) {
                              _recipientScope = 'filtered';
                            }
                          }
                        });
                      },
                    ),
                  ),
                  const DataColumn(label: Text('CUSTOMER')),
                  const DataColumn(label: Text('CONTACT')),
                  const DataColumn(label: Text('ORDERS')),
                  const DataColumn(label: Text('SPEND')),
                  const DataColumn(label: Text('LAST ORDER')),
                  const DataColumn(label: Text('COUPONS')),
                  const DataColumn(label: Text('STATUS')),
                ],
                rows: customers.take(250).map((customer) {
                  final selected = _selectedCustomerKeys.contains(customer.key);
                  return DataRow(
                    selected: selected,
                    cells: [
                      DataCell(Checkbox(
                        value: selected,
                        onChanged: (value) => setState(() {
                          if (value == true) {
                            _selectedCustomerKeys.add(customer.key);
                            _recipientScope = 'selected';
                          } else {
                            _selectedCustomerKeys.remove(customer.key);
                            if (_selectedCustomerKeys.isEmpty) {
                              _recipientScope = 'filtered';
                            }
                          }
                        }),
                      )),
                      DataCell(_customerCell(colors, customer)),
                      DataCell(_contactCell(colors, customer)),
                      DataCell(Text(customer.orderCount.toString())),
                      DataCell(
                          Text(CurrencyFormatter.format(customer.totalSpend))),
                      DataCell(Text(customer.lastOrderLabel)),
                      DataCell(Text(
                        customer.couponCodes.isEmpty
                            ? '-'
                            : customer.couponCodes.take(3).join(', '),
                        overflow: TextOverflow.ellipsis,
                      )),
                      DataCell(_statusChip(colors, customer)),
                    ],
                  );
                }).toList(),
              ),
            ),
          if (customers.length > 250)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Showing first 250 filtered customers. Use export for full audience.',
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  Widget _customerCell(AppThemeColors colors, _CustomerProfile customer) {
    return SizedBox(
      width: 220,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            customer.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            customer.branchIds.isEmpty
                ? 'No branch recorded'
                : customer.branchIds.take(3).join(', '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _contactCell(AppThemeColors colors, _CustomerProfile customer) {
    return SizedBox(
      width: 230,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(customer.phone.isEmpty ? 'No phone' : customer.phone,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.textPrimary)),
          Text(customer.email.isEmpty ? 'No email' : customer.email,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.textMuted, fontSize: 11)),
        ],
      ),
    );
  }

  Widget _statusChip(AppThemeColors colors, _CustomerProfile customer) {
    final text = customer.optedOut
        ? 'Opted out'
        : (customer.canReceiveAny ? 'Reachable' : 'Missing contact');
    final color = customer.optedOut
        ? colors.danger
        : (customer.canReceiveAny ? colors.success : colors.warning);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildCampaignBuilder(
    AppThemeColors colors,
    _AudienceData data,
    List<_CustomerProfile> filtered,
    List<_CustomerProfile> selected,
  ) {
    final effectiveScope = _effectiveRecipientScope;
    final recipients = effectiveScope == 'selected'
        ? selected
        : filtered.where((c) => c.canReceiveAny).toList();
    final reachable = recipients
        .where((c) => c.canReceiveChannels(_selectedChannels))
        .toList();
    final offer = _selectedOffer(data);
    final safeOfferId = data.offers.any((offer) => offer.id == _selectedOfferId)
        ? _selectedOfferId
        : null;
    final previewMessage = _personalizeMessage(
      _messageController.text,
      reachable.isNotEmpty ? reachable.first : null,
      offer,
    );

    return Container(
      decoration: _panelDecoration(colors),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Campaign Builder',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            effectiveScope == 'selected'
                ? '${reachable.length} selected reachable recipient${reachable.length == 1 ? '' : 's'}'
                : '${reachable.length} filtered reachable recipients',
            style: TextStyle(color: colors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          _buildProviderStatusCard(colors),
          const SizedBox(height: 18),
          _textField(
            colors,
            controller: _campaignNameController,
            label: 'Campaign name',
            hint: 'Weekend biryani push',
          ),
          const SizedBox(height: 14),
          Text('Channels',
              style: TextStyle(
                  color: colors.textMuted,
                  fontWeight: FontWeight.w900,
                  fontSize: 11)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              _channelChip(colors, 'whatsapp', 'WhatsApp', Icons.chat_outlined),
              _channelChip(colors, 'sms', 'SMS', Icons.sms_outlined),
              _channelChip(colors, 'email', 'Email', Icons.email_outlined),
            ],
          ),
          if (_selectedChannels.contains('email')) ...[
            const SizedBox(height: 14),
            _textField(
              colors,
              controller: _emailSubjectController,
              label: 'Email subject',
              hint: 'A special offer from Zayka',
            ),
          ],
          const SizedBox(height: 14),
          DropdownButtonFormField<String>(
            value: safeOfferId,
            decoration: _inputDecoration(colors, 'Coupon / offer'),
            items: [
              const DropdownMenuItem<String>(
                  value: null, child: Text('No attached offer')),
              ...data.offers.map(
                (offer) => DropdownMenuItem<String>(
                  value: offer.id,
                  child: Text(
                    offer.label,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            onChanged: (value) => _onOfferChanged(value, data),
          ),
          const SizedBox(height: 14),
          _buildOfferMediaSection(colors, offer),
          const SizedBox(height: 14),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                  value: 'filtered',
                  icon: Icon(Icons.filter_alt_outlined),
                  label: Text('Filtered')),
              ButtonSegment(
                  value: 'selected',
                  icon: Icon(Icons.checklist_rounded),
                  label: Text('Selected')),
            ],
            selected: {effectiveScope},
            onSelectionChanged: (value) => setState(() {
              _recipientScope = value.first;
              if (_recipientScope == 'filtered') {
                _selectedCustomerKeys.clear();
              }
            }),
          ),
          const SizedBox(height: 14),
          _textField(
            colors,
            controller: _messageController,
            label: 'Message template',
            hint: 'Use {name}, {offer}, {code}',
            maxLines: 5,
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.border),
            ),
            child: Text(
              previewMessage.isEmpty
                  ? 'Message preview will appear here.'
                  : previewMessage,
              style: TextStyle(color: colors.textSecondary, height: 1.4),
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: _isQueuing
                ? null
                : () => _queueCampaign(
                      allCustomers: data.customers,
                      filteredCustomers: filtered,
                      selectedOffer: offer,
                    ),
            icon: _isQueuing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_rounded, size: 18),
            label: Text(_isQueuing
                ? 'Queuing...'
                : 'Queue ${reachable.length} Recipient${reachable.length == 1 ? '' : 's'}'),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          const SizedBox(height: 18),
          _buildRecentCampaigns(colors, data.recentCampaigns),
        ],
      ),
    );
  }

  void _onOfferChanged(String? value, _AudienceData data) {
    final offer = _findOfferById(data.offers, value);
    setState(() {
      _selectedOfferId = value;
      if (_selectedMediaBytes == null &&
          _mediaUrlController.text.trim().isEmpty &&
          offer != null &&
          offer.imageUrl.isNotEmpty) {
        _mediaUrlController.text = offer.imageUrl;
        _selectedMediaName = 'Offer image';
        _selectedMediaMimeType = _contentTypeForFileName(offer.imageUrl);
        _selectedMediaSize = null;
      }
    });
  }

  Widget _buildOfferMediaSection(AppThemeColors colors, _PromoOffer? offer) {
    final mediaUrl = _mediaUrlController.text.trim();
    final hasUploadedBytes = _selectedMediaBytes != null;
    final hasMedia = hasUploadedBytes || mediaUrl.isNotEmpty;
    final offerImageAvailable = offer?.imageUrl.isNotEmpty == true;
    final statusText = hasUploadedBytes
        ? '${_selectedMediaName ?? 'Selected image'} · ${_formatBytes(_selectedMediaSize ?? _selectedMediaBytes!.length)}'
        : (mediaUrl.isNotEmpty ? 'Image link attached' : 'No image attached');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.image_outlined, size: 18, color: colors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Offer image',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              if (offerImageAvailable)
                TextButton(
                  onPressed: () {
                    setState(() {
                      _selectedMediaBytes = null;
                      _selectedMediaName = 'Offer image';
                      _selectedMediaMimeType =
                          _contentTypeForFileName(offer!.imageUrl);
                      _selectedMediaSize = null;
                      _mediaUrlController.text = offer.imageUrl;
                    });
                  },
                  child: const Text('Use offer image'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _mediaUrlController,
            onChanged: (_) => setState(() {
              _selectedMediaBytes = null;
              _selectedMediaName = null;
              _selectedMediaMimeType = null;
              _selectedMediaSize = null;
            }),
            decoration: _inputDecoration(colors, 'Image URL').copyWith(
              hintText: 'https://...',
              prefixIcon: const Icon(Icons.link_rounded, size: 18),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _pickOfferMedia,
                icon: const Icon(Icons.upload_file_rounded, size: 18),
                label: Text(hasUploadedBytes ? 'Change Image' : 'Upload Image'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.primary,
                  side: BorderSide(color: colors.borderStrong),
                ),
              ),
              const SizedBox(width: 8),
              if (hasMedia)
                TextButton.icon(
                  onPressed: _clearOfferMedia,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  label: const Text('Remove'),
                  style: TextButton.styleFrom(foregroundColor: colors.danger),
                ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: double.infinity,
              height: 118,
              color: colors.surface,
              child: hasUploadedBytes
                  ? Image.memory(
                      _selectedMediaBytes!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) =>
                          _mediaPlaceholder(colors, 'Unable to preview image'),
                    )
                  : mediaUrl.isNotEmpty
                      ? Image.network(
                          mediaUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              _mediaPlaceholder(colors, 'Invalid image link'),
                        )
                      : _mediaPlaceholder(
                          colors,
                          'Attach an image for email and WhatsApp media templates. SMS sends the image link.',
                        ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            statusText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _mediaPlaceholder(AppThemeColors colors, String text) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.photo_size_select_actual_outlined,
              color: colors.textMuted, size: 24),
          const SizedBox(height: 6),
          Text(
            text,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Future<void> _pickOfferMedia() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      final bytes = file.bytes;
      final extension = _extensionForName(file.name, file.extension);
      final size = file.size > 0 ? file.size : (bytes?.length ?? 0);

      if (!const ['jpg', 'jpeg', 'png', 'webp'].contains(extension)) {
        _snack('Upload a JPG, PNG, or WebP offer image.', isError: true);
        return;
      }
      if (bytes == null || bytes.isEmpty) {
        _snack('Unable to read selected image. Try a smaller image.',
            isError: true);
        return;
      }
      if (size > _maxOfferImageBytes) {
        _snack(
          'Offer image is too large. Maximum size is ${_formatBytes(_maxOfferImageBytes)}.',
          isError: true,
        );
        return;
      }

      setState(() {
        _selectedMediaBytes = bytes;
        _selectedMediaName = file.name;
        _selectedMediaMimeType = _contentTypeForExtension(extension);
        _selectedMediaSize = size;
        _mediaUrlController.clear();
      });
    } catch (e) {
      _snack('Unable to pick offer image: $e', isError: true);
    }
  }

  void _clearOfferMedia() {
    setState(() {
      _resetOfferMediaFields();
    });
  }

  void _resetOfferMediaFields() {
    _mediaUrlController.clear();
    _selectedMediaBytes = null;
    _selectedMediaName = null;
    _selectedMediaMimeType = null;
    _selectedMediaSize = null;
  }

  Widget _channelChip(
      AppThemeColors colors, String value, String label, IconData icon) {
    final selected = _selectedChannels.contains(value);
    return FilterChip(
      avatar: Icon(icon,
          size: 16, color: selected ? colors.onPrimary : colors.textMuted),
      label: Text(label),
      selected: selected,
      selectedColor: colors.primary,
      checkmarkColor: colors.onPrimary,
      labelStyle: TextStyle(
        color: selected ? colors.onPrimary : colors.textSecondary,
        fontWeight: FontWeight.w700,
      ),
      onSelected: (enabled) => setState(() {
        if (enabled) {
          _selectedChannels.add(value);
        } else {
          _selectedChannels.remove(value);
        }
      }),
    );
  }

  Widget _buildProviderStatusCard(AppThemeColors colors) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.settings_suggest_outlined,
              color: colors.warning, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Campaigns are sent by the Firebase worker. Email uses the configured Firebase Trigger Email mail queue; WhatsApp and SMS still require their provider environment variables. Offer images are embedded in email, sent through WhatsApp media templates, and linked in SMS.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentCampaigns(
    AppThemeColors colors,
    List<Map<String, dynamic>> campaigns,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Recent Campaigns',
            style: TextStyle(
                color: colors.textMuted,
                fontSize: 11,
                fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        if (campaigns.isEmpty)
          Text('No campaigns queued yet.',
              style: TextStyle(color: colors.textMuted, fontSize: 12))
        else
          ...campaigns.take(5).map((campaign) {
            final createdAt = _safeDate(campaign['createdAt']);
            final sent = _safeInt(campaign['sentCount']);
            final skipped = _safeInt(campaign['skippedCount']);
            final failed = _safeInt(campaign['failedCount']);
            final recipientCount = _safeInt(campaign['recipientCount']);
            final progressText = sent > 0 || skipped > 0 || failed > 0
                ? '$recipientCount recipients · $sent sent · $skipped skipped · $failed failed'
                : '$recipientCount recipients';
            return Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _showCampaignDetails(campaign),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.border),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.campaign_outlined,
                          color: colors.primary, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              (campaign['name'] ?? 'Campaign').toString(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '$progressText · ${createdAt == null ? '' : DateFormat('dd MMM HH:mm').format(createdAt)}',
                              style: TextStyle(
                                  color: colors.textMuted, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      if (_campaignMediaUrl(campaign).isNotEmpty) ...[
                        Icon(Icons.image_outlined,
                            color: colors.textMuted, size: 16),
                        const SizedBox(width: 8),
                      ],
                      _smallStatus(
                          colors, (campaign['status'] ?? 'queued').toString()),
                      if (_canCancelCampaign(campaign)) ...[
                        const SizedBox(width: 6),
                        Tooltip(
                          message: 'Cancel unsent recipients',
                          child: IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: Icon(Icons.cancel_outlined,
                                color: colors.danger, size: 20),
                            onPressed: () => _cancelCampaign(campaign),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _smallStatus(AppThemeColors colors, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        value.toUpperCase(),
        style: TextStyle(
          color: colors.primary,
          fontSize: 10,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  Future<void> _showCampaignDetails(Map<String, dynamic> campaign) async {
    final campaignId = (campaign['id'] ?? '').toString();
    if (campaignId.isEmpty) {
      _snack('Campaign record is missing its id.', isError: true);
      return;
    }

    final colors = context.appColors;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final width =
            (MediaQuery.sizeOf(dialogContext).width * 0.82).clamp(520.0, 920.0);
        return AlertDialog(
          backgroundColor: colors.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          titlePadding: const EdgeInsets.fromLTRB(22, 18, 12, 8),
          contentPadding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          title: Row(
            children: [
              Icon(Icons.campaign_outlined, color: colors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Campaign Details',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(dialogContext),
                icon: const Icon(Icons.close_rounded),
                color: colors.textMuted,
              ),
            ],
          ),
          content: SizedBox(
            width: width.toDouble(),
            child: FutureBuilder<_CampaignDetail>(
              future: _loadCampaignDetail(campaignId, campaign),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  debugPrint(
                      'Customer outreach campaign detail failed: ${snapshot.error}');
                  return Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Unable to load campaign detail. Refresh this campaign and try again.',
                      style: TextStyle(color: colors.danger),
                    ),
                  );
                }
                if (!snapshot.hasData) {
                  return SizedBox(
                    height: 260,
                    child: Center(
                      child: CircularProgressIndicator(color: colors.primary),
                    ),
                  );
                }
                return _buildCampaignDetailBody(colors, snapshot.data!);
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  Future<_CampaignDetail> _loadCampaignDetail(
    String campaignId,
    Map<String, dynamic> fallback,
  ) async {
    final campaignRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionMarketingCampaigns)
        .doc(campaignId);
    final campaignSnap = await campaignRef.get();
    final campaign = <String, dynamic>{
      'id': campaignId,
      ...fallback,
      if (campaignSnap.exists) ...campaignSnap.data()!,
    };

    final sampleRecipients = <Map<String, dynamic>>[];
    final statusCounts = <String, int>{};
    final channelCounts = <String, Map<String, int>>{};
    QueryDocumentSnapshot<Map<String, dynamic>>? lastDoc;
    var totalRecipients = 0;

    while (true) {
      var query = campaignRef
          .collection('recipients')
          .orderBy(FieldPath.documentId)
          .limit(500);
      if (lastDoc != null) {
        query = query.startAfterDocument(lastDoc);
      }
      final snap = await query.get();
      if (snap.docs.isEmpty) break;

      for (final doc in snap.docs) {
        final data = doc.data();
        totalRecipients++;
        if (sampleRecipients.length < 100) {
          sampleRecipients.add({'id': doc.id, ...data});
        }

        final status = (data['status'] ?? 'unknown').toString();
        statusCounts.update(status, (value) => value + 1, ifAbsent: () => 1);

        final channels = _mapFrom(data['channels']);
        for (final entry in channels.entries) {
          final channel = entry.key.trim().isEmpty ? 'unknown' : entry.key;
          final state = (entry.value ?? 'unknown').toString();
          final counts = channelCounts.putIfAbsent(channel, () => {});
          counts.update(state, (value) => value + 1, ifAbsent: () => 1);
        }
      }

      lastDoc = snap.docs.last;
      if (snap.docs.length < 500) break;
    }

    return _CampaignDetail(
      campaign: campaign,
      recipients: sampleRecipients,
      statusCounts: statusCounts,
      channelCounts: channelCounts,
      recipientTotal: totalRecipients,
    );
  }

  Widget _buildCampaignDetailBody(
    AppThemeColors colors,
    _CampaignDetail detail,
  ) {
    final campaign = detail.campaign;
    final createdAt = _safeDate(campaign['createdAt']);
    final updatedAt = _safeDate(campaign['updatedAt']);
    final completedAt = _safeDate(campaign['completedAt']);
    final mediaUrl = _campaignMediaUrl(campaign);
    final offer = _mapFrom(campaign['offer']);
    final channels = _stringList(campaign['channels']);
    final branchIds = _stringList(campaign['branchIds']);
    final recipientCount = _safeInt(
      campaign['recipientCount'],
      fallback: detail.recipientTotal,
    );
    final sent = _safeInt(campaign['sentCount']);
    final skipped = _safeInt(campaign['skippedCount']);
    final failed = _safeInt(campaign['failedCount']);
    final cancelled = _safeInt(campaign['cancelledRecipientCount']);
    final processed = _safeInt(campaign['processedRecipientCount']);
    final pending = (recipientCount - processed - cancelled).clamp(0, 1 << 31);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  (campaign['name'] ?? 'Campaign').toString(),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _smallStatus(colors, (campaign['status'] ?? 'queued').toString()),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _detailMetric(colors, 'Recipients', recipientCount.toString(),
                  Icons.groups_2_outlined),
              _detailMetric(
                  colors, 'Sent', sent.toString(), Icons.check_circle_outline),
              _detailMetric(
                  colors, 'Skipped', skipped.toString(), Icons.block_outlined),
              _detailMetric(
                  colors, 'Failed', failed.toString(), Icons.error_outline),
              _detailMetric(colors, 'Pending', pending.toString(),
                  Icons.hourglass_empty_rounded),
            ],
          ),
          const SizedBox(height: 14),
          _detailSection(colors, 'Campaign Record', [
            _detailRow(colors, 'Campaign ID', (campaign['id'] ?? '').toString(),
                selectable: true),
            _detailRow(colors, 'Channels',
                channels.isEmpty ? '-' : channels.join(', ').toUpperCase()),
            _detailRow(colors, 'Scope',
                (campaign['recipientScope'] ?? '-').toString()),
            _detailRow(
                colors,
                'Branches',
                branchIds.isEmpty
                    ? 'All / not recorded'
                    : branchIds.join(', ')),
            _detailRow(
                colors,
                'Created by',
                (campaign['createdByEmail'] ?? campaign['createdBy'] ?? '-')
                    .toString()),
            _detailRow(colors, 'Created', _formatDateTime(createdAt)),
            _detailRow(colors, 'Updated', _formatDateTime(updatedAt)),
            if (completedAt != null)
              _detailRow(colors, 'Completed', _formatDateTime(completedAt)),
          ]),
          const SizedBox(height: 12),
          _detailSection(colors, 'Message', [
            SelectableText(
              (campaign['messageTemplate'] ?? '').toString().isEmpty
                  ? '-'
                  : (campaign['messageTemplate'] ?? '').toString(),
              style: TextStyle(color: colors.textSecondary, height: 1.45),
            ),
          ]),
          if (offer.isNotEmpty) ...[
            const SizedBox(height: 12),
            _detailSection(colors, 'Attached Offer', [
              _detailRow(colors, 'Name', (offer['name'] ?? '-').toString()),
              _detailRow(colors, 'Type', (offer['type'] ?? '-').toString()),
              _detailRow(
                  colors,
                  'Code',
                  (offer['code'] ?? '').toString().isEmpty
                      ? '-'
                      : offer['code'].toString()),
              _detailRow(
                colors,
                'Description',
                (offer['shortDescription'] ?? '-').toString(),
              ),
            ]),
          ],
          if (mediaUrl.isNotEmpty) ...[
            const SizedBox(height: 12),
            _detailSection(colors, 'Offer Image', [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  height: 220,
                  width: double.infinity,
                  color: colors.surfaceSubtle,
                  child: Image.network(
                    mediaUrl,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        _mediaPlaceholder(colors, 'Unable to load image'),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SelectableText(
                mediaUrl,
                style: TextStyle(color: colors.textMuted, fontSize: 11),
              ),
            ]),
          ],
          const SizedBox(height: 12),
          _detailSection(colors, 'Delivery Status', [
            _countChips(colors, detail.statusCounts),
            if (detail.channelCounts.isNotEmpty) ...[
              const SizedBox(height: 12),
              ...detail.channelCounts.entries.map((entry) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.key.toUpperCase(),
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _countChips(colors, entry.value),
                    ],
                  ),
                );
              }),
            ],
          ]),
          const SizedBox(height: 12),
          _buildRecipientPreview(colors, detail),
        ],
      ),
    );
  }

  Widget _detailMetric(
    AppThemeColors colors,
    String label,
    String value,
    IconData icon,
  ) {
    return SizedBox(
      width: 156,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.border),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: colors.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textMuted,
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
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

  Widget _detailSection(
    AppThemeColors colors,
    String title,
    List<Widget> children,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }

  Widget _detailRow(
    AppThemeColors colors,
    String label,
    String value, {
    bool selectable = false,
  }) {
    final textStyle = TextStyle(color: colors.textSecondary, fontSize: 13);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textMuted,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Expanded(
            child: selectable
                ? SelectableText(value, style: textStyle)
                : Text(value, style: textStyle),
          ),
        ],
      ),
    );
  }

  Widget _countChips(AppThemeColors colors, Map<String, int> counts) {
    if (counts.isEmpty) {
      return Text(
        'No delivery records yet.',
        style: TextStyle(color: colors.textMuted, fontSize: 12),
      );
    }
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: entries.map((entry) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: colors.primary.withValues(alpha: 0.22)),
          ),
          child: Text(
            '${entry.key}: ${entry.value}',
            style: TextStyle(
              color: colors.primary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildRecipientPreview(
    AppThemeColors colors,
    _CampaignDetail detail,
  ) {
    if (detail.recipients.isEmpty) {
      return _detailSection(colors, 'Recipients', [
        Text('No recipient records found.',
            style: TextStyle(color: colors.textMuted, fontSize: 12)),
      ]);
    }

    return _detailSection(colors, 'Recipients', [
      Text(
        'Showing ${detail.recipients.length} of ${detail.recipientTotal} recipient records.',
        style: TextStyle(color: colors.textMuted, fontSize: 12),
      ),
      const SizedBox(height: 10),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingTextStyle: TextStyle(
            color: colors.textMuted,
            fontSize: 11,
            fontWeight: FontWeight.w900,
          ),
          dataTextStyle: TextStyle(color: colors.textPrimary, fontSize: 12),
          columns: const [
            DataColumn(label: Text('CUSTOMER')),
            DataColumn(label: Text('CONTACT')),
            DataColumn(label: Text('STATUS')),
            DataColumn(label: Text('CHANNELS')),
            DataColumn(label: Text('SPEND')),
          ],
          rows: detail.recipients.take(25).map((recipient) {
            final channels = _mapFrom(recipient['channels']);
            final channelText = channels.isEmpty
                ? '-'
                : channels.entries
                    .map((entry) => '${entry.key}: ${entry.value}')
                    .join(' / ');
            return DataRow(cells: [
              DataCell(Text(
                (recipient['name'] ?? 'Guest').toString(),
                overflow: TextOverflow.ellipsis,
              )),
              DataCell(Text(
                _recipientContact(recipient),
                overflow: TextOverflow.ellipsis,
              )),
              DataCell(Text((recipient['status'] ?? '-').toString())),
              DataCell(Text(channelText, overflow: TextOverflow.ellipsis)),
              DataCell(Text(CurrencyFormatter.format(
                  _safeDouble(recipient['totalSpend'])))),
            ]);
          }).toList(),
        ),
      ),
    ]);
  }

  bool _canCancelCampaign(Map<String, dynamic> campaign) {
    final status = (campaign['status'] ?? 'queued').toString();
    return status == 'queued' ||
        status == 'processing' ||
        status == 'cancel_requested';
  }

  Future<void> _cancelCampaign(Map<String, dynamic> campaign) async {
    final campaignId = (campaign['id'] ?? '').toString();
    if (campaignId.isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel Campaign Queue?'),
        content: const Text(
          'This stops recipients that have not been sent yet. Messages already sent by the provider cannot be recalled.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep Sending'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Cancel Queue'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await ConnectionUtils.requireOnline(action: 'cancel campaign queues');
      if (!mounted) return;
      final userScope = context.read<UserScopeService>();
      final campaignRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionMarketingCampaigns)
          .doc(campaignId);
      await campaignRef.update({
        'status': 'cancel_requested',
        'cancelRequestedAt': FieldValue.serverTimestamp(),
        'cancelRequestedBy': userScope.userIdentifier,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      var cancelled = 0;
      while (true) {
        final snap = await campaignRef
            .collection('recipients')
            .where('status', isEqualTo: 'queued')
            .limit(450)
            .get();
        if (snap.docs.isEmpty) break;
        final batch = FirebaseFirestore.instance.batch();
        for (final doc in snap.docs) {
          final data = doc.data();
          final channels = Map<String, dynamic>.from(data['channels'] ?? {});
          channels
              .updateAll((_, value) => value == 'queued' ? 'cancelled' : value);
          batch.update(doc.reference, {
            'status': 'cancelled',
            'channels': channels,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          cancelled++;
        }
        await batch.commit();
        if (snap.docs.length < 450) break;
      }

      await campaignRef.update({
        'status': 'cancelled',
        'cancelledRecipientCount': cancelled,
        'cancelledAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      if (!mounted) return;
      setState(() => _audienceFuture = null);
      _snack('Campaign queue cancelled for $cancelled unsent recipient(s).');
    } catch (e) {
      _snack('Unable to cancel campaign: $e', isError: true);
    }
  }

  Widget _textField(
    AppThemeColors colors, {
    required TextEditingController controller,
    required String label,
    required String hint,
    int maxLines = 1,
  }) {
    return TextField(
      controller: controller,
      maxLines: maxLines,
      decoration: _inputDecoration(colors, label).copyWith(hintText: hint),
    );
  }

  InputDecoration _inputDecoration(AppThemeColors colors, String label) {
    return InputDecoration(
      labelText: label,
      filled: true,
      fillColor: colors.surfaceSubtle,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
    );
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: DateTimeRange(
        start: _range.start,
        end: _range.end,
      ),
      firstDate: DateTime(2020),
      lastDate: TimeUtils.nowQatar().add(const Duration(days: 1)),
    );
    if (picked == null) return;
    setState(() {
      _range = DateTimeRange(
        start: TimeUtils.startOfRestaurantDay(picked.start),
        end: TimeUtils.endOfRestaurantDay(picked.end),
      );
      _audienceFuture = null;
      _selectedCustomerKeys.clear();
    });
  }

  Future<void> _queueCampaign({
    required List<_CustomerProfile> allCustomers,
    required List<_CustomerProfile> filteredCustomers,
    required _PromoOffer? selectedOffer,
  }) async {
    final name = _campaignNameController.text.trim();
    final template = _messageController.text.trim();
    if (name.isEmpty) {
      _snack('Campaign name is required.', isError: true);
      return;
    }
    if (template.isEmpty) {
      _snack('Message template is required.', isError: true);
      return;
    }
    if (_selectedChannels.contains('email') &&
        _emailSubjectController.text.trim().isEmpty) {
      _snack('Email subject is required for email campaigns.', isError: true);
      return;
    }
    if (_selectedChannels.isEmpty) {
      _snack('Select at least one delivery channel.', isError: true);
      return;
    }

    final effectiveScope = _effectiveRecipientScope;
    final source = _campaignSource(
      allCustomers: allCustomers,
      filteredCustomers: filteredCustomers,
    );
    if (source.isEmpty && _effectiveRecipientScope == 'selected') {
      _snack('Select at least one customer or switch to Filtered.',
          isError: true);
      return;
    }
    final recipients =
        source.where((c) => c.canReceiveChannels(_selectedChannels)).toList();

    if (recipients.isEmpty) {
      _snack('No reachable customers for selected channel/scope.',
          isError: true);
      return;
    }
    if (recipients.length > 5000) {
      _snack('Campaign is too large. Narrow the audience below 5,000 contacts.',
          isError: true);
      return;
    }

    final userScope = context.read<UserScopeService>();
    setState(() => _isQueuing = true);
    try {
      await ConnectionUtils.requireOnline(action: 'queue marketing campaigns');
      if (!mounted) return;
      final campaignRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionMarketingCampaigns)
          .doc();
      final media = await _prepareCampaignMedia(campaignRef.id);
      final now = FieldValue.serverTimestamp();
      final branchIds = _normalizeBranchIds(
        recipients.expand((c) => c.branchIds).toSet().toList(),
      );
      final campaignData = {
        'name': name,
        'status': 'queued',
        'source': 'customer_outreach',
        'channels': _selectedChannels.toList()..sort(),
        'recipientScope': effectiveScope,
        'recipientCount': recipients.length,
        'messageTemplate': template,
        if (_selectedChannels.contains('email'))
          'emailSubject': _emailSubjectController.text.trim(),
        'offer': selectedOffer?.toMap(),
        if (media != null) ...{
          'media': media,
          'mediaUrl': media['url'],
          'mediaType': media['type'],
        },
        'branchIds': branchIds,
        'createdBy': userScope.userIdentifier,
        'createdByEmail': userScope.userEmail,
        'skippedCount': source.length - recipients.length,
        'createdAt': now,
        'updatedAt': now,
      };

      var batch = FirebaseFirestore.instance.batch();
      var operations = 1;
      batch.set(campaignRef, campaignData);
      for (final customer in recipients) {
        if (operations >= 450) {
          await batch.commit();
          batch = FirebaseFirestore.instance.batch();
          operations = 0;
        }
        final channels = <String, String>{};
        for (final channel in _selectedChannels) {
          channels[channel] = customer.canReceiveChannel(channel)
              ? 'queued'
              : 'skipped_no_contact';
        }
        batch.set(
            campaignRef
                .collection('recipients')
                .doc(_recipientDocId(customer.key)),
            {
              'customerKey': customer.key,
              'name': customer.name,
              'phone': customer.phone,
              'email': customer.email,
              'channels': channels,
              'message': _personalizeMessage(template, customer, selectedOffer),
              if (media != null) ...{
                'media': media,
                'mediaUrl': media['url'],
                'mediaType': media['type'],
              },
              'orderCount': customer.orderCount,
              'totalSpend': customer.totalSpend,
              'lastOrderAt': customer.lastOrderAt == null
                  ? null
                  : Timestamp.fromDate(customer.lastOrderAt!),
              'branchIds': customer.branchIds.toList()..sort(),
              'couponCodes': customer.couponCodes.toList()..sort(),
              'marketingOptOut': customer.optedOut,
              'status': 'queued',
              'createdAt': now,
              'updatedAt': now,
            });
        operations++;
      }
      await batch.commit();

      if (!mounted) return;
      setState(() {
        _isQueuing = false;
        _audienceFuture = null;
        _resetOfferMediaFields();
      });
      _snack('Campaign queued for ${recipients.length} customer(s).');
    } catch (e) {
      if (!mounted) return;
      setState(() => _isQueuing = false);
      _snack('Unable to queue campaign: $e', isError: true);
    }
  }

  Future<Map<String, dynamic>?> _prepareCampaignMedia(String campaignId) async {
    final url = _mediaUrlController.text.trim();
    if (_selectedMediaBytes == null) {
      if (url.isEmpty) return null;
      if (!_isValidHttpUrl(url)) {
        throw Exception('Offer image URL must start with http:// or https://');
      }
      return {
        'type': 'image',
        'source': 'url',
        'url': url,
        'name': _selectedMediaName ?? _fileNameFromUrl(url),
        'contentType': _selectedMediaMimeType ?? _contentTypeForFileName(url),
      };
    }

    final bytes = _selectedMediaBytes!;
    if (bytes.isEmpty) {
      throw Exception('Selected offer image is empty.');
    }
    if (bytes.length > _maxOfferImageBytes) {
      throw Exception(
        'Offer image is too large. Maximum size is ${_formatBytes(_maxOfferImageBytes)}.',
      );
    }

    final safeName = _safeStorageName(_selectedMediaName ?? 'offer_image.jpg');
    final storagePath = 'marketing_campaigns/$campaignId/$safeName';
    final ref = FirebaseStorage.instance.ref().child(storagePath);
    final contentType = _selectedMediaMimeType ??
        _contentTypeForFileName(_selectedMediaName ?? safeName);
    final snapshot = await ref.putData(
      bytes,
      SettableMetadata(
        contentType: contentType,
        customMetadata: {
          'campaignId': campaignId,
          'source': 'customer_outreach',
        },
      ),
    );
    final downloadUrl = await snapshot.ref.getDownloadURL();
    if (mounted) {
      setState(() => _mediaUrlController.text = downloadUrl);
    }
    return {
      'type': 'image',
      'source': 'upload',
      'url': downloadUrl,
      'storagePath': storagePath,
      'name': _selectedMediaName ?? safeName,
      'contentType': contentType,
      'sizeBytes': bytes.length,
    };
  }

  _PromoOffer? _selectedOffer(_AudienceData data) {
    if (_selectedOfferId == null) return null;
    return _findOfferById(data.offers, _selectedOfferId);
  }

  String _recipientDocId(String key) => Uri.encodeComponent(key);

  String _personalizeMessage(
    String template,
    _CustomerProfile? customer,
    _PromoOffer? offer,
  ) {
    final name = customer?.firstName ?? 'there';
    final offerText = offer?.shortDescription ?? 'our latest offer';
    final code = offer?.code ?? '';
    return template
        .replaceAll('{name}', name)
        .replaceAll('{offer}', offerText)
        .replaceAll('{code}', code.isEmpty ? 'today' : code);
  }

  Future<void> _exportAudienceCsv(List<_CustomerProfile> customers) async {
    final rows = <List<dynamic>>[
      [
        'Name',
        'Phone',
        'Email',
        'Orders',
        'Total Spend',
        'Last Order',
        'Coupons',
        'Branches',
        'Reachable',
        'Opted Out',
      ],
      ...customers.map((customer) => [
            customer.name,
            customer.phone,
            customer.email,
            customer.orderCount,
            customer.totalSpend.toStringAsFixed(2),
            customer.lastOrderAt == null
                ? ''
                : DateFormat('yyyy-MM-dd HH:mm').format(customer.lastOrderAt!),
            customer.couponCodes.join('|'),
            customer.branchIds.join('|'),
            customer.canReceiveAny ? 'Yes' : 'No',
            customer.optedOut ? 'Yes' : 'No',
          ]),
    ];
    final csv = const ListToCsvConverter().convert(rows);
    await FileSaver.instance.saveFile(
      name:
          'customer_outreach_${DateFormat('yyyyMMdd_HHmm').format(TimeUtils.nowQatar())}.csv',
      bytes: Uint8List.fromList(csv.codeUnits),
      mimeType: MimeType.csv,
    );
  }

  Widget _emptyState(AppThemeColors colors) {
    return Padding(
      padding: const EdgeInsets.all(48),
      child: Column(
        children: [
          Icon(Icons.people_outline, size: 56, color: colors.textMuted),
          const SizedBox(height: 12),
          Text('No customers found',
              style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text('Adjust date range, branch, or segment filters.',
              style: TextStyle(color: colors.textMuted)),
        ],
      ),
    );
  }

  Widget _errorState(String error, AppThemeColors colors) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.all(24),
        decoration: _panelDecoration(colors),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, color: colors.danger, size: 42),
            const SizedBox(height: 12),
            Text('Unable to load customer outreach data',
                style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            Text(error,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.textMuted)),
          ],
        ),
      ),
    );
  }

  BoxDecoration _panelDecoration(AppThemeColors colors) {
    return BoxDecoration(
      color: colors.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: colors.border),
      boxShadow: colors.panelShadow(blur: 28, y: 12),
    );
  }

  void _snack(String message, {bool isError = false}) {
    if (!mounted) return;
    if (isError) {
      showAppErrorDialog(context, Exception(message));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: context.appColors.success,
      ),
    );
  }

  static _PromoOffer? _findOfferById(
    List<_PromoOffer> offers,
    String? offerId,
  ) {
    if (offerId == null) return null;
    for (final offer in offers) {
      if (offer.id == offerId) return offer;
    }
    return null;
  }

  static Map<String, dynamic> _mapFrom(dynamic value) {
    if (value is Map) {
      return value.map((key, val) => MapEntry(key.toString(), val));
    }
    return <String, dynamic>{};
  }

  static String _campaignMediaUrl(Map<String, dynamic> data) {
    final media = _mapFrom(data['media']);
    final url =
        (data['mediaUrl'] ?? media['url'] ?? data['imageUrl'] ?? '').toString();
    final trimmed = url.trim();
    return _isValidHttpUrl(trimmed) ? trimmed : '';
  }

  static String _recipientContact(Map<String, dynamic> recipient) {
    final phone = (recipient['phone'] ?? '').toString().trim();
    final email = (recipient['email'] ?? '').toString().trim();
    if (phone.isNotEmpty && email.isNotEmpty) return '$phone / $email';
    if (phone.isNotEmpty) return phone;
    if (email.isNotEmpty) return email;
    return '-';
  }

  static String _formatDateTime(DateTime? value) {
    if (value == null) return '-';
    return DateFormat('dd MMM yyyy HH:mm').format(value);
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  static String _extensionForName(String name, String? extension) {
    final ext = (extension ?? '').trim().toLowerCase().replaceFirst('.', '');
    if (ext.isNotEmpty) return ext;
    final index = name.lastIndexOf('.');
    if (index == -1 || index == name.length - 1) return '';
    return name.substring(index + 1).trim().toLowerCase();
  }

  static String _contentTypeForFileName(String name) {
    final extension = _extensionForName(name, null);
    return _contentTypeForExtension(extension);
  }

  static String _contentTypeForExtension(String extension) {
    switch (extension.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      default:
        return 'image/jpeg';
    }
  }

  static String _safeStorageName(String name) {
    final cleaned = name
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    final base =
        cleaned.isEmpty || cleaned == '.' ? 'offer_image.jpg' : cleaned;
    return '${TimeUtils.nowQatar().millisecondsSinceEpoch}_$base';
  }

  static String _fileNameFromUrl(String url) {
    final uri = Uri.tryParse(url);
    final segments = uri?.pathSegments ?? const <String>[];
    if (segments.isEmpty || segments.last.trim().isEmpty) return 'Offer image';
    return Uri.decodeComponent(segments.last.trim());
  }

  static bool _isValidHttpUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  static List<String> _normalizeBranchIds(Iterable<String> ids) {
    final set = <String>{};
    for (final id in ids) {
      final trimmed = id.trim();
      if (trimmed.isNotEmpty) set.add(trimmed);
    }
    return set.toList()..sort();
  }

  static String _branchMatchKey(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');

  static bool _matchesBranchScope(
    Map<String, dynamic> data,
    List<String> branchIds, {
    bool includeGlobal = false,
  }) {
    if (branchIds.isEmpty) return true;
    final branchKeys = branchIds.map(_branchMatchKey).toSet();
    final docBranches = <String>{
      ..._stringList(data['branchIds']),
    };
    if (docBranches.isEmpty) return includeGlobal;
    return docBranches.any((branchId) => branchKeys.contains(
          _branchMatchKey(branchId),
        ));
  }

  static bool _isCurrentlyValidOffer(Map<String, dynamic> data) {
    final now = TimeUtils.nowQatar();
    final start = _safeDate(data['valid_from'] ?? data['startDate']);
    final end = _safeDate(data['valid_until'] ?? data['endDate']);
    if (start != null && start.isAfter(now)) return false;
    if (end != null && end.isBefore(now)) return false;
    return true;
  }

  static DateTime? _safeDate(dynamic value) {
    if (value is Timestamp) return TimeUtils.getRestaurantTime(value.toDate());
    if (value is DateTime) return TimeUtils.getRestaurantTime(value);
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      return parsed == null ? null : TimeUtils.getRestaurantTime(parsed);
    }
    return null;
  }

  static double _safeDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }

  static int _safeInt(dynamic value, {int fallback = 0}) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  static bool _safeBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      return normalized == 'true' || normalized == 'yes' || normalized == '1';
    }
    return false;
  }

  static bool _looksLikeCustomerProfile(Map<String, dynamic> data) {
    final name = _firstString(data, const [
      'name',
      'customerName',
      'customer_name',
      'displayName',
      'fullName',
    ]);
    final phone = _cleanPhone(_firstString(data, const [
      'phone',
      'customerPhone',
      'mobile',
      'phoneNumber',
      'whatsapp',
    ]));
    final email = _cleanEmail(_firstString(data, const [
      'email',
      'customerEmail',
      'userEmail',
    ]));
    final hasIdentity =
        name.trim().isNotEmpty || phone.isNotEmpty || email.isNotEmpty;
    if (!hasIdentity) return false;

    final role = (data['role'] ?? '').toString().toLowerCase();
    final hasCustomerMarkers = data.containsKey('orderIds') ||
        data.containsKey('orderCount') ||
        data.containsKey('totalSpent') ||
        data.containsKey('totalSpend') ||
        data.containsKey('customerName') ||
        data.containsKey('customerPhone') ||
        role == 'customer';
    final hasStaffMarkers = data.containsKey('permissions') ||
        data.containsKey('staffType') ||
        data.containsKey('employmentType') ||
        data.containsKey('salary') ||
        data.containsKey('shiftStart') ||
        data.containsKey('shiftEnd') ||
        role.contains('admin') ||
        role.contains('manager') ||
        role.contains('staff');
    return hasCustomerMarkers || !hasStaffMarkers;
  }

  static List<String> _stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((id) => id.toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static String _firstString(Map<String, dynamic> data, List<String> keys) {
    for (final key in keys) {
      final value = data[key];
      if (value == null) continue;
      if (value is Map) {
        for (final nestedKey in const ['name', 'phone', 'email']) {
          final nested = value[nestedKey]?.toString().trim() ?? '';
          if (nested.isNotEmpty) return nested;
        }
      }
      final text = value.toString().trim();
      if (text.isNotEmpty && text.toLowerCase() != 'null') return text;
    }
    return '';
  }

  static String _customerKey({
    required String name,
    required String phone,
    required String email,
    required String fallbackId,
  }) {
    if (phone.isNotEmpty) return 'phone:$phone';
    if (email.isNotEmpty) return 'email:$email';
    final fallback = fallbackId.trim().isEmpty
        ? 'guest:${name.toLowerCase()}'
        : fallbackId.trim();
    return 'guest:${name.toLowerCase()}:$fallback';
  }

  static String _cleanName(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'guest') return 'Guest';
    if (trimmed.contains('@')) return trimmed.split('@').first;
    return trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed;
  }

  static String _cleanPhone(String value) {
    final cleaned = value.replaceAll(RegExp(r'[^0-9+]'), '');
    if (cleaned.length < 7) return '';
    return cleaned;
  }

  static String _cleanEmail(String value) {
    final email = value.trim().toLowerCase();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) return '';
    return email;
  }
}

class _AudienceData {
  const _AudienceData({
    required this.customers,
    required this.offers,
    required this.recentCampaigns,
    required this.orderCount,
    required this.customerRecordCount,
  });

  final List<_CustomerProfile> customers;
  final List<_PromoOffer> offers;
  final List<Map<String, dynamic>> recentCampaigns;
  final int orderCount;
  final int customerRecordCount;
}

class _CampaignDetail {
  const _CampaignDetail({
    required this.campaign,
    required this.recipients,
    required this.statusCounts,
    required this.channelCounts,
    required this.recipientTotal,
  });

  final Map<String, dynamic> campaign;
  final List<Map<String, dynamic>> recipients;
  final Map<String, int> statusCounts;
  final Map<String, Map<String, int>> channelCounts;
  final int recipientTotal;
}

class _CustomerProfile {
  _CustomerProfile({
    required this.key,
    required this.name,
    required this.phone,
    required this.email,
  });

  final String key;
  String name;
  String phone;
  String email;
  int orderCount = 0;
  double totalSpend = 0;
  DateTime? lastOrderAt;
  final Set<String> branchIds = {};
  final Set<String> couponCodes = {};
  bool optedOut = false;

  bool get canReceiveWhatsapp => !optedOut && phone.isNotEmpty;
  bool get canReceiveSms => !optedOut && phone.isNotEmpty;
  bool get canReceiveEmail => !optedOut && email.isNotEmpty;
  bool get canReceiveAny =>
      canReceiveWhatsapp || canReceiveSms || canReceiveEmail;
  String get firstName {
    final parts = name.trim().split(RegExp(r'\s+'));
    return parts.isEmpty || parts.first.isEmpty ? 'there' : parts.first;
  }

  String get lastOrderLabel {
    if (lastOrderAt == null) return '-';
    return DateFormat('dd MMM yyyy').format(lastOrderAt!);
  }

  bool canReceiveChannel(String channel) {
    switch (channel) {
      case 'whatsapp':
        return canReceiveWhatsapp;
      case 'sms':
        return canReceiveSms;
      case 'email':
        return canReceiveEmail;
      default:
        return false;
    }
  }

  bool canReceiveChannels(Set<String> channels) =>
      channels.any(canReceiveChannel);

  void absorbCustomerDocument(Map<String, dynamic> data) {
    final docName = _CustomerOutreachScreenLargeState._cleanName(
      _CustomerOutreachScreenLargeState._firstString(data, const [
        'name',
        'customerName',
        'customer_name',
        'displayName',
        'fullName',
      ]),
    );
    if ((name == 'Guest' || name.trim().isEmpty) && docName != 'Guest') {
      name = docName;
    }

    if (phone.isEmpty) {
      phone = _CustomerOutreachScreenLargeState._cleanPhone(
        _CustomerOutreachScreenLargeState._firstString(data, const [
          'phone',
          'customerPhone',
          'mobile',
          'phoneNumber',
          'whatsapp',
        ]),
      );
    }
    if (email.isEmpty) {
      email = _CustomerOutreachScreenLargeState._cleanEmail(
        _CustomerOutreachScreenLargeState._firstString(data, const [
          'email',
          'customerEmail',
          'userEmail',
        ]),
      );
    }

    final docOrderIds =
        _CustomerOutreachScreenLargeState._stringList(data['orderIds']);
    final docOrderCount = [
      _CustomerOutreachScreenLargeState._safeInt(data['orderCount']),
      _CustomerOutreachScreenLargeState._safeInt(data['orders']),
      docOrderIds.length,
    ].fold<int>(0, (best, value) => value > best ? value : best);
    if (docOrderCount > orderCount) orderCount = docOrderCount;

    final docSpend = [
      _CustomerOutreachScreenLargeState._safeDouble(data['totalSpent']),
      _CustomerOutreachScreenLargeState._safeDouble(data['totalSpend']),
      _CustomerOutreachScreenLargeState._safeDouble(data['lifetimeSpend']),
      _CustomerOutreachScreenLargeState._safeDouble(data['revenue']),
    ].fold<double>(0, (best, value) => value > best ? value : best);
    if (docSpend > totalSpend) totalSpend = docSpend;

    for (final field in const [
      'lastOrderAt',
      'lastActivityAt',
      'updatedAt',
      'createdAt',
    ]) {
      final date = _CustomerOutreachScreenLargeState._safeDate(data[field]);
      if (date != null && (lastOrderAt == null || date.isAfter(lastOrderAt!))) {
        lastOrderAt = date;
      }
    }

    branchIds.addAll(
      _CustomerOutreachScreenLargeState._stringList(data['branchIds']),
    );

    couponCodes.addAll(
      _CustomerOutreachScreenLargeState._stringList(data['couponCodes'])
          .map((code) => code.toUpperCase()),
    );
    final coupon =
        (data['couponCode'] ?? data['coupon_code'] ?? '').toString().trim();
    if (coupon.isNotEmpty) couponCodes.add(coupon.toUpperCase());

    optedOut = optedOut ||
        _CustomerOutreachScreenLargeState._safeBool(data['marketingOptOut'] ??
            data['promoOptOut'] ??
            data['optOutMarketing'] ??
            data['doNotContact']);
  }

  void absorbOrder(Map<String, dynamic> order) {
    final orderName = _CustomerOutreachScreenLargeState._cleanName(
      _CustomerOutreachScreenLargeState._firstString(order, const [
        'customerName',
        'customer_name',
        'name',
      ]),
    );
    if (name == 'Guest' && orderName != 'Guest') name = orderName;
    if (phone.isEmpty) {
      phone = _CustomerOutreachScreenLargeState._cleanPhone(
        _CustomerOutreachScreenLargeState._firstString(order, const [
          'customerPhone',
          'phone',
          'mobile',
          'phoneNumber',
        ]),
      );
    }
    if (email.isEmpty) {
      email = _CustomerOutreachScreenLargeState._cleanEmail(
        _CustomerOutreachScreenLargeState._firstString(order, const [
          'customerEmail',
          'email',
          'userEmail',
        ]),
      );
    }

    orderCount++;
    final status = (order['status'] ?? '').toString().toLowerCase();
    if (status != AppConstants.statusCancelled &&
        status != AppConstants.statusRefunded) {
      totalSpend += _CustomerOutreachScreenLargeState._safeDouble(
        order['totalAmount'] ?? order['grandTotal'] ?? order['amount'],
      );
    }
    final ts = _CustomerOutreachScreenLargeState._safeDate(order['timestamp']);
    if (ts != null && (lastOrderAt == null || ts.isAfter(lastOrderAt!))) {
      lastOrderAt = ts;
    }
    branchIds.addAll(
      _CustomerOutreachScreenLargeState._stringList(order['branchIds']),
    );
    final coupon =
        (order['couponCode'] ?? order['coupon_code'] ?? '').toString().trim();
    if (coupon.isNotEmpty) couponCodes.add(coupon.toUpperCase());
    optedOut = optedOut ||
        _CustomerOutreachScreenLargeState._safeBool(order['marketingOptOut'] ??
            order['promoOptOut'] ??
            order['optOutMarketing'] ??
            order['doNotContact']);
  }
}

class _PromoOffer {
  const _PromoOffer({
    required this.id,
    required this.type,
    required this.name,
    required this.code,
    required this.shortDescription,
    this.imageUrl = '',
  });

  final String id;
  final String type;
  final String name;
  final String code;
  final String shortDescription;
  final String imageUrl;

  String get label => '$type · ${code.isEmpty ? name : '$name ($code)'}';

  Map<String, dynamic> toMap() {
    final data = {
      'id': id,
      'type': type,
      'name': name,
      'code': code,
      'shortDescription': shortDescription,
    };
    if (imageUrl.isNotEmpty) data['imageUrl'] = imageUrl;
    return data;
  }

  static _PromoOffer fromDoc(
    String id,
    String type,
    Map<String, dynamic> data,
  ) {
    final name = (data['name'] ?? data['title'] ?? data['code'] ?? type)
        .toString()
        .trim();
    final code = (data['code'] ?? '').toString().trim();
    final discountType =
        (data['type'] ?? data['discountType'] ?? '').toString().trim();
    final value = data['value'] ?? data['discountValue'] ?? data['comboPrice'];
    final imageUrl =
        (data['imageUrl'] ?? data['bannerUrl'] ?? data['photoUrl'] ?? '')
            .toString()
            .trim();
    final description = value == null
        ? name
        : discountType == 'percentage'
            ? '$value% off'
            : '$value QAR offer';
    return _PromoOffer(
      id: id,
      type: type,
      name: name.isEmpty ? type : name,
      code: code,
      shortDescription: description,
      imageUrl: imageUrl,
    );
  }
}
