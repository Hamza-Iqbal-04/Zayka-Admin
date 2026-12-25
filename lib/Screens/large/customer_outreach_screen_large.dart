import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:file_saver/file_saver.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterSelector.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../Screens/core/ConnectionUtils.dart';
import '../../Widgets/TimeUtils.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/outreach/customer_outreach_helpers.dart';
import '../../services/wallet/wallet_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../../Widgets/large_kpi_card.dart';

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
      TextEditingController(text: 'A special offer for you');
  final TextEditingController _mediaUrlController = TextEditingController();
  final TextEditingController _messageController = TextEditingController(
    text:
        'Hi {name}, enjoy {offer} at {branch}. Use {code} on your next order. Reply STOP to opt out.',
  );

  Timer? _searchDebounce;
  String _debouncedSearchQuery = '';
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
  int _visibleAudienceLimit = 250;
  bool _isQueuing = false;
  bool _isExporting = false;
  Future<_AudienceData>? _audienceFuture;
  String _audienceFutureKey = '';
  Future<WalletSettings>? _walletSettingsFuture;
  String _walletSettingsFutureKey = '';
  Uint8List? _selectedMediaBytes;
  String? _selectedMediaName;
  String? _selectedMediaMimeType;
  int? _selectedMediaSize;
  final Set<String> _selectedChannels = {'whatsapp'};
  final Set<String> _selectedCustomerKeys = {};
  final Set<String> _cancellingCampaignIds = {};
  final WalletService _walletService = WalletService();

  static const int _maxOfferImageBytes = 5 * 1024 * 1024;
  static const int _audiencePageSize = 250;

  static const List<String> _segments = [
    'All',
    'Reachable',
    'WhatsApp',
    'SMS',
    'Email',
    'VIP',
    'At Risk',
    'Coupon Users',
    'Opted Out',
    'No Contact',
  ];

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _campaignNameController.dispose();
    _emailSubjectController.dispose();
    _mediaUrlController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<_AudienceData> _getAudienceFuture(
    List<String> branchIds,
    bool isPrivilegedAdmin,
  ) {
    final normalized = _normalizeBranchIds(branchIds);
    final key = [
      normalized.join('|'),
      isPrivilegedAdmin,
      _range.start.millisecondsSinceEpoch,
      _range.end.millisecondsSinceEpoch,
      _orderLimit,
    ].join('::');

    if (_audienceFuture == null || _audienceFutureKey != key) {
      _audienceFutureKey = key;
      _audienceFuture = _loadAudienceData(normalized, isPrivilegedAdmin);
    }
    return _audienceFuture!;
  }

  Future<WalletSettings> _getWalletSettingsFuture(
    List<String> branchIds,
    String userIdentifier,
  ) {
    final normalized = _normalizeBranchIds(branchIds);
    final key = '${normalized.join('|')}::${userIdentifier.trim()}';
    if (_walletSettingsFuture == null || _walletSettingsFutureKey != key) {
      _walletSettingsFutureKey = key;
      _walletSettingsFuture = _walletService.getSettings();
    }
    return _walletSettingsFuture!;
  }

  void _refreshWalletSettings({bool refreshAudience = false}) {
    if (!mounted) return;
    setState(() {
      _walletSettingsFuture = null;
      _walletSettingsFutureKey = '';
      if (refreshAudience) {
        _audienceFuture = null;
      }
    });
  }

  Future<_AudienceData> _loadAudienceData(
    List<String> branchIds,
    bool isPrivilegedAdmin,
  ) async {
    final warnings = <String>[];
    final ordersFuture = _fetchOrders(branchIds, isPrivilegedAdmin, warnings);
    final customerDocsFuture =
        _fetchCustomerDocuments(branchIds, isPrivilegedAdmin, warnings);
    final offersFuture = _fetchOffers(branchIds, isPrivilegedAdmin, warnings);
    final campaignFuture =
        _fetchRecentCampaigns(branchIds, isPrivilegedAdmin, warnings);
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
    final phoneToKey = <String, String>{};
    final emailToKey = <String, String>{};

    _CustomerProfile resolveProfile({
      required String name,
      required String phone,
      required String email,
      required String fallbackId,
    }) {
      final resolution = CustomerOutreachHelpers.resolveAndUnifyKey(
        name: name,
        phone: phone,
        email: email,
        fallbackId: fallbackId,
        phoneToKey: phoneToKey,
        emailToKey: emailToKey,
      );
      final target = profilesByKey.putIfAbsent(
        resolution.canonicalKey,
        () => _CustomerProfile(
          key: resolution.canonicalKey,
          name: name,
          phone: phone,
          email: email,
        ),
      );
      for (final mergedKey in resolution.mergedFromKeys) {
        final merged = profilesByKey.remove(mergedKey);
        if (merged != null) {
          target.mergeFrom(merged);
        }
      }
      return target;
    }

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
      final nameLower = name.toLowerCase();
      if ((nameLower == 'guest' ||
              nameLower == 'walk-in customer' ||
              nameLower.contains('walk-in')) &&
          phone.isEmpty &&
          email.isEmpty) {
        continue;
      }
      final profile = resolveProfile(
        name: name,
        phone: phone,
        email: email,
        fallbackId: 'order:${order['docId'] ?? ''}',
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
      final nameLower = name.toLowerCase();
      if ((nameLower == 'guest' ||
              nameLower == 'walk-in customer' ||
              nameLower.contains('walk-in')) &&
          phone.isEmpty &&
          email.isEmpty) {
        continue;
      }
      final profile = resolveProfile(
        name: name,
        phone: phone,
        email: email,
        fallbackId:
            '${doc['sourceCollection'] ?? 'customer'}:${doc['docId'] ?? ''}',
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
      warnings: warnings,
    );
  }

  Future<List<Map<String, dynamic>>> _fetchOrders(
    List<String> branchIds,
    bool isPrivilegedAdmin,
    List<String> warnings,
  ) async {
    if (!isPrivilegedAdmin && branchIds.isEmpty) {
      warnings.add('No branch assigned. Order audience was skipped.');
      return [];
    }
    try {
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

      final docs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: base,
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin && branchIds.isEmpty,
        operation: 'Customer outreach orders',
      );

      return docs.map((doc) {
        final data = Map<String, dynamic>.from(doc.data());
        data['docId'] = doc.id;
        return data;
      }).toList();
    } catch (e) {
      debugPrint('Unable to load outreach orders: $e');
      warnings.add('Orders could not be loaded.');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> _fetchCustomerDocuments(
    List<String> branchIds,
    bool isPrivilegedAdmin,
    List<String> warnings,
  ) async {
    if (!isPrivilegedAdmin && branchIds.isEmpty) {
      warnings.add('No branch assigned. Customer directory records were skipped.');
      return [];
    }
    final docsBySourceId = <String, Map<String, dynamic>>{};
    await Future.wait([
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'Users',
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin,
        warnings: warnings,
      ),
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'customers',
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin,
        warnings: warnings,
      ),
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'customer_profiles',
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin,
        warnings: warnings,
      ),
      _appendCustomerDocuments(
        docsBySourceId,
        collection: 'recipients',
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin,
        warnings: warnings,
      ),
    ]);
    return docsBySourceId.values.toList();
  }

  Future<void> _appendCustomerDocuments(
    Map<String, Map<String, dynamic>> docsBySourceId, {
    required String collection,
    required List<String> branchIds,
    required bool isSuperAdmin,
    required List<String> warnings,
  }) async {
    if (!isSuperAdmin && branchIds.isEmpty) return;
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
        if (!CustomerOutreachHelpers.matchesBranchScope(
          data,
          branchIds,
          isSuperAdmin: isSuperAdmin,
          includeGlobal: true,
        )) {
          continue;
        }
        docsBySourceId['$collection/${doc.id}'] = data;
      }
    } catch (e) {
      debugPrint('Unable to load $collection customer documents: $e');
      warnings.add('Customer records from "$collection" could not be loaded.');
    }
  }

  Future<List<_PromoOffer>> _fetchOffers(
    List<String> branchIds,
    bool isPrivilegedAdmin,
    List<String> warnings,
  ) async {
    if (!isPrivilegedAdmin && branchIds.isEmpty) return [];
    final currencyCode = CurrencyFormatter.defaultSymbol.trim();
    final offers = <_PromoOffer>[];
    await Future.wait([
      _appendOffers(
        offers,
        collection: AppConstants.collectionCoupons,
        type: 'Coupon',
        activeField: 'active',
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin,
        currencyCode: currencyCode,
        warnings: warnings,
      ),
      _appendOffers(
        offers,
        collection: 'promoSales',
        type: 'Sale',
        activeField: 'isActive',
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin,
        currencyCode: currencyCode,
        warnings: warnings,
      ),
      _appendOffers(
        offers,
        collection: 'combos',
        type: 'Combo',
        activeField: 'isActive',
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin,
        currencyCode: currencyCode,
        warnings: warnings,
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
    required bool isSuperAdmin,
    required String currencyCode,
    required List<String> warnings,
  }) async {
    if (!isSuperAdmin && branchIds.isEmpty) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection(collection)
          .where(activeField, isEqualTo: true)
          .limit(200)
          .get();
      for (final doc in snap.docs) {
        final data = doc.data();
        if (!CustomerOutreachHelpers.matchesBranchScope(
          data,
          branchIds,
          isSuperAdmin: isSuperAdmin,
          includeGlobal: true,
        )) {
          continue;
        }
        if (!_isCurrentlyValidOffer(data)) continue;
        offers.add(
          _PromoOffer.fromDoc(doc.id, type, data, currencyCode: currencyCode),
        );
      }
    } catch (e) {
      debugPrint('Unable to load $type offers for outreach: $e');
      warnings.add('$type offers could not be loaded.');
    }
  }

  Future<List<Map<String, dynamic>>> _fetchRecentCampaigns(
    List<String> branchIds,
    bool isPrivilegedAdmin,
    List<String> warnings,
  ) async {
    if (!isPrivilegedAdmin && branchIds.isEmpty) return [];
    try {
      Query<Map<String, dynamic>> query = FirebaseFirestore.instance
          .collection(AppConstants.collectionMarketingCampaigns)
          .orderBy('createdAt', descending: true)
          .limit(12);
      final docs = await BranchQuerySnapshotHelper.getByBranches(
        baseQuery: query,
        branchIds: branchIds,
        isSuperAdmin: isPrivilegedAdmin && branchIds.isEmpty,
        operation: 'Customer outreach recent campaigns',
      );
      return docs
          .map((doc) => {'id': doc.id, ...doc.data()})
          .where(
            (data) => CustomerOutreachHelpers.matchesBranchScope(
              data,
              branchIds,
              isSuperAdmin: isPrivilegedAdmin,
            ),
          )
          .toList();
    } catch (e) {
      debugPrint('Unable to load recent outreach campaigns: $e');
      warnings.add('Recent campaigns could not be loaded.');
      return [];
    }
  }

  List<_CustomerProfile> _filteredCustomers(_AudienceData data) {
    final rawQuery = _debouncedSearchQuery.trim();
    final query = _normalizeSearchText(rawQuery);
    final digitQuery = rawQuery.replaceAll(RegExp(r'[^0-9]'), '');
    return data.customers.where((customer) {
      if (!_matchesSegment(customer)) return false;
      if (query.isEmpty) return true;
      final haystack = _customerSearchText(customer);
      final phoneDigits = customer.phone.replaceAll(RegExp(r'[^0-9]'), '');
      return haystack.contains(query) ||
          (digitQuery.isNotEmpty && phoneDigits.contains(digitQuery));
    }).toList();
  }

  String _customerSearchText(_CustomerProfile customer) {
    final status = customer.optedOut
        ? 'opted out'
        : (customer.canReceiveAny ? 'reachable' : 'missing contact');
    return _normalizeSearchText([
      customer.key,
      customer.name,
      customer.phone,
      customer.email,
      customer.lastOrderLabel,
      status,
      ...customer.branchIds,
      ...customer.couponCodes,
    ].join(' '));
  }

  String _normalizeSearchText(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9@+._ -]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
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
      case 'SMS':
        return c.canReceiveSms;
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
      case 'Opted Out':
        return c.optedOut;
      case 'No Contact':
        return !c.canReceiveAny;
      case 'All':
      default:
        return true;
    }
  }

  bool _canManageWallet(UserScopeService scope) {
    final role =
        scope.role.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    return scope.isDevAdmin ||
        scope.isSuperAdmin ||
        role == 'branch_admin' ||
        role == 'branchadmin' ||
        role == 'branch_manager' ||
        role == 'branchmanager' ||
        role == 'manager' ||
        scope.can(Permissions.canManageWallet) ||
        scope.permissions['wallet'] == true;
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final features = context.watch<AppFeatureService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final colors = context.appColors;
    final isPrivilegedAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;

    final canOutreach = isPrivilegedAdmin ||
        userScope.can(Permissions.canManageCustomerOutreach) ||
        userScope.can(Permissions.canManagePromotions);
    final outreachEnabled = const FeatureAccessRequirement(
      label: 'Customer Outreach',
      anyOf: [FeatureKey('promotions', 'customer_outreach')],
    ).allowsOperational(features);
    if (!canOutreach || !outreachEnabled) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: _unauthorizedState(colors, featureDisabled: !outreachEnabled),
      );
    }

    final walletEnabled = const FeatureAccessRequirement(
      label: 'Wallet',
      anyOf: [FeatureKey('finance', 'wallet')],
    ).allowsOperational(features);
    final walletCanManage = _canManageWallet(userScope);
    final future = _getAudienceFuture(branchIds, isPrivilegedAdmin);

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
                padding: EdgeInsets.fromLTRB(
                  compact ? 18 : 28,
                  compact ? 14 : 22,
                  compact ? 18 : 28,
                  28,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildHeader(
                      colors,
                      data,
                      filtered,
                      walletEnabled,
                      walletCanManage,
                    ),
                    if (data.warnings.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      _buildAudienceWarningsBanner(colors, data.warnings),
                    ],
                    if (walletEnabled && walletCanManage) ...[
                      const SizedBox(height: 14),
                      _buildWalletSetupStatusCard(
                        colors,
                        branchIds,
                        userScope.userIdentifier,
                      ),
                    ],
                    const SizedBox(height: 20),
                    _buildFilters(colors),
                    const SizedBox(height: 20),
                    _buildKpis(colors, data, filtered),
                    const SizedBox(height: 20),
                    if (compact) ...[
                      _buildCampaignBuilder(
                        colors,
                        data,
                        filtered,
                        selected,
                        branchFilter,
                        branchIds,
                      ),
                      const SizedBox(height: 20),
                      _buildAudienceTable(colors, filtered, walletEnabled),
                    ] else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              child: _buildAudienceTable(
                            colors,
                            filtered,
                            walletEnabled,
                          )),
                          const SizedBox(width: 20),
                          SizedBox(
                            width: 420,
                            child: _buildCampaignBuilder(
                              colors,
                              data,
                              filtered,
                              selected,
                              branchFilter,
                              branchIds,
                            ),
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

  Widget _buildAudienceWarningsBanner(
    AppThemeColors colors,
    List<String> warnings,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: colors.warning, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Some outreach sources could not be loaded',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  warnings.join(' · '),
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: () => setState(() => _audienceFuture = null),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    AppThemeColors colors,
    _AudienceData data,
    List<_CustomerProfile> filtered,
    bool walletEnabled,
    bool walletCanManage,
  ) {
    return Align(
      alignment: Alignment.centerRight,
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        alignment: WrapAlignment.end,
        children: [
          OutlinedButton.icon(
            onPressed: _isExporting ? null : () => _exportAudienceCsv(filtered),
            icon: _isExporting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_outlined, size: 18),
            label: Text(_isExporting ? 'Exporting...' : 'Export CSV'),
            style: OutlinedButton.styleFrom(
              foregroundColor: colors.primary,
              side: BorderSide(color: colors.borderStrong),
            ),
          ),
          if (walletEnabled && walletCanManage)
            OutlinedButton.icon(
              onPressed: () => _openWalletSettingsDialog(colors),
              icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
              label: const Text('Wallet Settings'),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.primary,
                side: BorderSide(color: colors.borderStrong),
              ),
            ),
          ElevatedButton.icon(
            onPressed: () {
              setState(() {
                _audienceFuture = null;
                _visibleAudienceLimit = _audiencePageSize;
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
      ),
    );
  }

  Widget _buildWalletSetupStatusCard(
    AppThemeColors colors,
    List<String> branchIds,
    String userIdentifier,
  ) {
    return FutureBuilder<WalletSettings>(
      future: _getWalletSettingsFuture(branchIds, userIdentifier),
      builder: (context, snapshot) {
        final settings = snapshot.data;
        final isReady =
            settings != null && settings.configured && settings.enabled;
        if (isReady) return const SizedBox.shrink();

        final isLoading = snapshot.connectionState == ConnectionState.waiting &&
            settings == null;
        final hasError = snapshot.hasError && settings == null;
        final accent = hasError ? colors.danger : colors.warning;
        final title = hasError
            ? 'Wallet setup could not refresh'
            : isLoading
                ? 'Checking wallet setup'
                : 'Wallet setup required';
        final message = hasError
            ? 'Wallet tools are still available, but setup status could not be refreshed. Retry or reopen settings.'
            : isLoading
                ? 'Reading wallet settings for this branch.'
                : settings?.configured == false
                    ? 'Configure point value, redemption limits, and hold timing before staff can add or redeem points.'
                    : 'Wallet is configured but currently disabled. Enable it before staff can add or redeem points.';

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: accent.withValues(alpha: 0.24)),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: isLoading
                    ? Padding(
                        padding: const EdgeInsets.all(10),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: accent,
                        ),
                      )
                    : Icon(
                        hasError
                            ? Icons.error_outline_rounded
                            : Icons.account_balance_wallet_outlined,
                        color: accent,
                        size: 20,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      message,
                      style: TextStyle(color: colors.textMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (hasError)
                TextButton.icon(
                  onPressed: () => _refreshWalletSettings(),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Retry'),
                ),
              OutlinedButton.icon(
                onPressed: () => _openWalletSettingsDialog(colors),
                icon: const Icon(Icons.tune_rounded, size: 16),
                label: const Text('Settings'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.primary,
                  side: BorderSide(color: colors.borderStrong),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFilters(AppThemeColors colors) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: _panelDecoration(colors),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 980;
          final double searchWidth = compact
              ? constraints.maxWidth
              : (constraints.maxWidth * 0.42).clamp(280.0, 520.0).toDouble();
          return Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: compact ? constraints.maxWidth : 220,
                  maxWidth: compact ? constraints.maxWidth : 280,
                ),
                child: const BranchFilterSelector(),
              ),
              OutlinedButton.icon(
                onPressed: _pickRange,
                icon: const Icon(Icons.date_range_rounded, size: 18),
                label: Text(
                  '${DateFormat('dd MMM').format(_range.start)} - ${DateFormat('dd MMM').format(_range.end)}',
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.textPrimary,
                  side: BorderSide(color: colors.border),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                ),
              ),
              SizedBox(
                width: searchWidth,
                child: TextField(
                  controller: _searchController,
                  onChanged: (value) {
                    _searchDebounce?.cancel();
                    _searchDebounce = Timer(
                      const Duration(milliseconds: 250),
                      () {
                        if (!mounted) return;
                        setState(() {
                          _debouncedSearchQuery = value;
                          _visibleAudienceLimit = _audiencePageSize;
                        });
                      },
                    );
                  },
                  decoration: InputDecoration(
                    hintText: 'Search name, phone, email, coupon...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _searchController.text.trim().isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _searchDebounce?.cancel();
                              _searchController.clear();
                              setState(() {
                                _debouncedSearchQuery = '';
                                _visibleAudienceLimit = _audiencePageSize;
                              });
                            },
                          ),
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
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: colors.surfaceSubtle,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.border),
                ),
                child: DropdownButtonHideUnderline(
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
              ),
            ],
          );
        },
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
    final totalAudienceRevenue =
        data.customers.fold<double>(0, (total, c) => total + c.totalSpend);
    final revenueProgress = totalAudienceRevenue <= 0
        ? 0.0
        : (revenue / totalAudienceRevenue).clamp(0.0, 1.0).toDouble();

    final appText =
        Theme.of(context).textTheme.bodyLarge?.color ?? colors.textPrimary;
    final appTextVariant = Theme.of(context).hintColor;

    return LargeKpiGrid(
      cardBg: colors.surface,
      glassBorder: colors.border,
      premiumShadow: colors.panelShadow(blur: 32, y: 12),
      appTextVariant: appTextVariant,
      appText: appText,
      metrics: [
        LargeKpiMetric(
          label: 'Customers',
          value: filtered.length.toString(),
          trend: '${data.customerRecordCount} profiles',
          icon: Icons.groups_2_outlined,
          color: colors.primary,
          progress: (filtered.length / (data.customers.isEmpty ? 1 : data.customers.length)).clamp(0.0, 1.0).toDouble(),
          tooltip: 'Total active audience in range',
        ),
        LargeKpiMetric(
          label: 'Reachable',
          value: reachable.toString(),
          trend: '$whatsapp WA / $email Email',
          icon: Icons.mark_chat_unread_outlined,
          color: colors.info,
          progress: (reachable / (filtered.isEmpty ? 1 : filtered.length)).clamp(0.0, 1.0).toDouble(),
          tooltip: 'Customers with opt-in status',
        ),
        LargeKpiMetric(
          label: 'Customer Revenue',
          value: CurrencyFormatter.format(revenue),
          trend: 'Share of audience spend',
          icon: Icons.payments_outlined,
          color: colors.success,
          progress: revenueProgress,
          tooltip: 'Total spend by filtered customers',
        ),
        LargeKpiMetric(
          label: 'Selected',
          value: _selectedCustomerKeys.length.toString(),
          trend: 'Ready to send',
          icon: Icons.check_circle_outline,
          color: colors.warning,
          progress: (_selectedCustomerKeys.length / (filtered.isEmpty ? 1 : filtered.length)).clamp(0.0, 1.0).toDouble(),
          tooltip: 'Customers selected for campaign',
        ),
      ],
    );
  }

  Widget _buildAudienceTable(
    AppThemeColors colors,
    List<_CustomerProfile> customers,
    bool walletEnabled,
  ) {
    final visibleCustomers =
        customers.take(_visibleAudienceLimit).toList(growable: false);
    final filteredKeys = customers.map((c) => c.key).toSet();
    final hiddenSelectedCount = _selectedCustomerKeys
        .where((key) => !filteredKeys.contains(key))
        .length;
    final allVisibleSelected = visibleCustomers.isNotEmpty &&
        visibleCustomers.every((c) => _selectedCustomerKeys.contains(c.key));
    return Container(
      decoration: _panelDecoration(colors),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 860;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Audience',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        Checkbox(
                          value: allVisibleSelected,
                          onChanged: visibleCustomers.isEmpty
                              ? null
                              : (value) => _toggleVisibleSelection(
                                  visibleCustomers, value),
                        ),
                        Text(
                          allVisibleSelected
                              ? 'Unselect visible'
                              : 'Select visible',
                          style:
                              TextStyle(color: colors.textMuted, fontSize: 12),
                        ),
                      ],
                    ),
                    if (hiddenSelectedCount > 0) ...[
                      const SizedBox(height: 8),
                      Chip(
                        avatar: Icon(
                          Icons.visibility_off_outlined,
                          size: 16,
                          color: colors.warning,
                        ),
                        backgroundColor: colors.warning.withValues(alpha: 0.12),
                        side: BorderSide(
                          color: colors.warning.withValues(alpha: 0.35),
                        ),
                        label: Text(
                          '$hiddenSelectedCount selected recipient${hiddenSelectedCount == 1 ? '' : 's'} hidden by current filter/search',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        deleteIcon: const Icon(Icons.close_rounded, size: 16),
                        onDeleted: () => setState(() {
                          _selectedCustomerKeys.removeWhere(
                            (key) => !filteredKeys.contains(key),
                          );
                          if (_selectedCustomerKeys.isEmpty) {
                            _recipientScope = 'filtered';
                          }
                        }),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _segments
                          .map((segment) => ChoiceChip(
                                label: Text(segment),
                                selected: _segment == segment,
                                onSelected: (_) => setState(() {
                                  _segment = segment;
                                  _visibleAudienceLimit = _audiencePageSize;
                                  _selectedCustomerKeys.clear();
                                }),
                                selectedColor: colors.primary,
                                labelStyle: TextStyle(
                                  color: _segment == segment
                                      ? colors.onPrimary
                                      : colors.textSecondary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: compact ? 11 : 12,
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                );
              },
            ),
          ),
          Divider(height: 1, color: colors.border),
          if (customers.isEmpty)
            _emptyState(colors)
          else
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: visibleCustomers
                    .map((customer) => _audienceCustomerRow(
                          colors,
                          customer,
                          walletEnabled: walletEnabled,
                        ))
                    .toList(growable: false),
              ),
            ),
          if (customers.length > visibleCustomers.length)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text(
                    'Showing ${visibleCustomers.length} of ${customers.length} filtered customers.',
                    style: TextStyle(color: colors.textMuted, fontSize: 12),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => setState(() {
                      _visibleAudienceLimit += _audiencePageSize;
                    }),
                    icon: const Icon(Icons.expand_more_rounded, size: 18),
                    label: Text(
                      'Load more (${(customers.length - visibleCustomers.length).clamp(0, _audiencePageSize)} more)',
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.primary,
                      side: BorderSide(color: colors.borderStrong),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _toggleVisibleSelection(
    List<_CustomerProfile> visibleCustomers,
    bool? value,
  ) {
    setState(() {
      if (value == true) {
        _selectedCustomerKeys.addAll(visibleCustomers.map((c) => c.key));
        _recipientScope = 'selected';
      } else {
        _selectedCustomerKeys.removeAll(visibleCustomers.map((c) => c.key));
        if (_selectedCustomerKeys.isEmpty) {
          _recipientScope = 'filtered';
        }
      }
    });
  }

  void _toggleCustomerSelection(_CustomerProfile customer, bool? value) {
    setState(() {
      if (value == true) {
        _selectedCustomerKeys.add(customer.key);
        _recipientScope = 'selected';
      } else {
        _selectedCustomerKeys.remove(customer.key);
        if (_selectedCustomerKeys.isEmpty) {
          _recipientScope = 'filtered';
        }
      }
    });
  }

  Widget _audienceCustomerRow(
    AppThemeColors colors,
    _CustomerProfile customer, {
    required bool walletEnabled,
  }) {
    final selected = _selectedCustomerKeys.contains(customer.key);
    final coupons = customer.couponCodes.isEmpty
        ? 'No coupons'
        : customer.couponCodes.take(3).join(', ');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: selected
            ? colors.primary.withValues(alpha: 0.08)
            : colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color:
              selected ? colors.primary.withValues(alpha: 0.35) : colors.border,
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 760;
          final metrics = [
            _audienceMetric(colors, 'Orders', customer.orderCount.toString()),
            _audienceMetric(
                colors, 'Spend', CurrencyFormatter.format(customer.totalSpend)),
            _audienceMetric(colors, 'Last order', customer.lastOrderLabel),
            _audienceMetric(colors, 'Coupons', coupons),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Checkbox(
                    value: selected,
                    onChanged: (value) =>
                        _toggleCustomerSelection(customer, value),
                  ),
                  Expanded(child: _customerCell(colors, customer)),
                  const SizedBox(width: 8),
                  _statusChip(colors, customer),
                  if (walletEnabled) ...[
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: customer.phone.isEmpty
                          ? 'Add a phone number before opening wallet'
                          : 'Open wallet',
                      icon: const Icon(
                        Icons.account_balance_wallet_outlined,
                        size: 20,
                      ),
                      onPressed: customer.phone.isEmpty
                          ? null
                          : () => _openCustomerWalletDialog(customer),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              if (compact) ...[
                _contactCell(colors, customer),
                const SizedBox(height: 8),
              ] else
                Row(
                  children: [
                    Expanded(child: _contactCell(colors, customer)),
                  ],
                ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: metrics,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _audienceMetric(
    AppThemeColors colors,
    String label,
    String value,
  ) {
    return Container(
      constraints: const BoxConstraints(minWidth: 112, maxWidth: 190),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 9,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.7,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openCustomerWalletDialog(_CustomerProfile customer) async {
    final colors = context.appColors;
    final walletCanManage = _canManageWallet(context.read<UserScopeService>());
    final pointsController = TextEditingController();
    final reasonController = TextEditingController();
    final reversalReasonController = TextEditingController();
    WalletBalance? balance;
    List<WalletTransaction> transactions = const <WalletTransaction>[];
    String transactionFilter = 'all';
    bool loading = true;
    bool loadStarted = false;
    bool saving = false;
    bool reversing = false;
    String? pendingAdjustmentOperationId;
    String? error;
    final sortedBranchIds = _normalizeBranchIds(customer.branchIds);
    final branchId = sortedBranchIds.isNotEmpty ? sortedBranchIds.first : '';

    Future<void> load(
      StateSetter setDialogState, [
      BuildContext? ownerContext,
    ]) async {
      if (ownerContext != null && !ownerContext.mounted) return;
      setDialogState(() {
        loading = true;
        error = null;
      });
      try {
        final nextBalance = await _walletService.getBalance(
          phone: customer.phone,
          email: customer.email,
          name: customer.name,
        );
        final nextTransactions = await _walletService.listTransactions(
          phone: customer.phone,
          email: customer.email,
          name: customer.name,
          limit: 80,
        );
        if (ownerContext != null && !ownerContext.mounted) return;
        setDialogState(() {
          balance = nextBalance;
          transactions = nextTransactions;
        });
      } catch (e) {
        if (ownerContext != null && !ownerContext.mounted) return;
        setDialogState(
            () => error = e.toString().replaceFirst('Exception: ', ''));
      } finally {
        if (ownerContext == null || ownerContext.mounted) {
          setDialogState(() => loading = false);
        }
      }
    }

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            if (!loadStarted && loading && balance == null && error == null) {
              loadStarted = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (dialogContext.mounted) {
                  load(setDialogState, dialogContext);
                }
              });
            }
            final current = balance;
            final points = int.tryParse(pointsController.text.trim()) ?? 0;
            final creditPoints = points < 0 ? 0 : points;
            final creditValue = current == null
                ? 0.0
                : current.settings.pointsToCurrency(creditPoints);
            final settingsUsable = current?.settings.configured == true &&
                current?.settings.enabled == true;
            final accountActive = current?.isActive == true;
            final canAddPoints =
                walletCanManage && settingsUsable && accountActive && !saving;
            final filteredTransactions = transactionFilter == 'all'
                ? transactions
                : transactions
                    .where((row) => row.type == transactionFilter)
                    .toList(growable: false);
            return Dialog(
              backgroundColor: colors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: colors.border),
              ),
              child: ConstrainedBox(
                constraints: ResponsiveHelper.dialogConstraints(
                  context,
                  maxWidth: 760,
                  maxHeight: 740,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.account_balance_wallet_outlined,
                                color: colors.primary),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${customer.name} Wallet',
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    customer.phone.isEmpty
                                        ? 'No phone number'
                                        : customer.phone,
                                    style: TextStyle(
                                      color: colors.textMuted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              onPressed: () =>
                                  load(setDialogState, dialogContext),
                              tooltip: 'Refresh wallet',
                              icon: const Icon(Icons.refresh_rounded),
                            ),
                            IconButton(
                              onPressed: () => Navigator.pop(dialogContext),
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        if (loading)
                          Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: CircularProgressIndicator(
                                color: colors.primary,
                              ),
                            ),
                          )
                        else if (error != null)
                          _walletInlineError(
                            colors,
                            error!,
                            () => load(setDialogState, dialogContext),
                          )
                        else if (current != null) ...[
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final statCards = [
                                _walletStat(
                                  colors,
                                  'Available',
                                  '${current.availablePoints} pts',
                                  CurrencyFormatter.format(
                                      current.availableValue),
                                ),
                                _walletStat(
                                  colors,
                                  'Held',
                                  '${current.heldPoints} pts',
                                  'Pending payments',
                                ),
                                _walletStat(
                                  colors,
                                  'Rate',
                                  CurrencyFormatter.format(
                                    current.settings.pointsToCurrency(1),
                                  ),
                                  'Per point · v${current.rateVersion}',
                                ),
                              ];
                              if (constraints.maxWidth < 520) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (var i = 0; i < statCards.length; i++) ...[
                                      if (i > 0) const SizedBox(height: 10),
                                      statCards[i],
                                    ],
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: statCards[0]),
                                  const SizedBox(width: 12),
                                  Expanded(child: statCards[1]),
                                  const SizedBox(width: 12),
                                  Expanded(child: statCards[2]),
                                ],
                              );
                            },
                          ),
                          if (!settingsUsable) ...[
                            const SizedBox(height: 12),
                            _walletInlineError(
                              colors,
                              'Wallet settings are not enabled yet. Open Wallet Settings to finish setup.',
                              null,
                            ),
                          ],
                          if (!accountActive) ...[
                            const SizedBox(height: 12),
                            _walletInlineError(
                              colors,
                              'This wallet is ${current.status}. It cannot receive or spend points.',
                              null,
                            ),
                          ],
                          if (walletCanManage) ...[
                            const SizedBox(height: 18),
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: colors.surfaceSubtle,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: colors.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Add Points',
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: pointsController,
                                          enabled: canAddPoints,
                                          keyboardType: TextInputType.number,
                                          decoration: const InputDecoration(
                                            labelText: 'Points',
                                            hintText: 'Example: 100',
                                            isDense: true,
                                          ),
                                          onChanged: (_) {
                                            pendingAdjustmentOperationId = null;
                                            if (dialogContext.mounted) {
                                              setDialogState(() {});
                                            }
                                          },
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Container(
                                        constraints:
                                            const BoxConstraints(minWidth: 130),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 11,
                                        ),
                                        decoration: BoxDecoration(
                                          color: colors.surface,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border:
                                              Border.all(color: colors.border),
                                        ),
                                        child: Text(
                                          CurrencyFormatter.format(creditValue),
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            color: colors.textPrimary,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (current.settings.expiryEnabled &&
                                      current.settings.expiryDays > 0) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      'New points expire after ${current.settings.expiryDays} days.',
                                      style: TextStyle(
                                        color: colors.textMuted,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 10),
                                  TextField(
                                    controller: reasonController,
                                    enabled: canAddPoints,
                                    minLines: 2,
                                    maxLines: 3,
                                    decoration: const InputDecoration(
                                      labelText: 'Reason',
                                      hintText: 'Required for audit history',
                                      isDense: true,
                                    ),
                                    onChanged: (_) {
                                      pendingAdjustmentOperationId = null;
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      onPressed: !canAddPoints
                                          ? null
                                          : () async {
                                              final points = int.tryParse(
                                                      pointsController.text
                                                          .trim()) ??
                                                  0;
                                              final reason =
                                                  reasonController.text.trim();
                                              if (points <= 0 ||
                                                  reason.length < 3) {
                                                if (!dialogContext.mounted) {
                                                  return;
                                                }
                                                setDialogState(() {
                                                  error =
                                                      'Enter positive points and an audit reason.';
                                                });
                                                return;
                                              }
                                              if (points >= 5000 ||
                                                  creditValue >= 500) {
                                                final confirm =
                                                    await _confirmWalletAction(
                                                  dialogContext,
                                                  colors,
                                                  'Add ${NumberFormat.decimalPattern().format(points)} points?',
                                                  'This will credit ${CurrencyFormatter.format(creditValue)} to ${customer.name}.',
                                                );
                                                if (confirm != true ||
                                                    !dialogContext.mounted) {
                                                  return;
                                                }
                                              }
                                              pendingAdjustmentOperationId ??=
                                                  'wallet_admin_${DateTime.now().microsecondsSinceEpoch}_${customer.key.hashCode.abs()}';
                                              if (!dialogContext.mounted) {
                                                return;
                                              }
                                              setDialogState(() {
                                                saving = true;
                                                error = null;
                                              });
                                              try {
                                                await _walletService
                                                    .adminAdjustPoints(
                                                  operationId:
                                                      pendingAdjustmentOperationId!,
                                                  phone: customer.phone,
                                                  email: customer.email,
                                                  name: customer.name,
                                                  pointsDelta: points,
                                                  reason: reason,
                                                  branchId: branchId,
                                                );
                                                pendingAdjustmentOperationId =
                                                    null;
                                                pointsController.clear();
                                                reasonController.clear();
                                                if (!dialogContext.mounted) {
                                                  return;
                                                }
                                                await load(
                                                  setDialogState,
                                                  dialogContext,
                                                );
                                              } catch (e) {
                                                if (dialogContext.mounted) {
                                                  setDialogState(() {
                                                    error = e
                                                        .toString()
                                                        .replaceFirst(
                                                            'Exception: ', '');
                                                  });
                                                }
                                              } finally {
                                                if (dialogContext.mounted) {
                                                  setDialogState(
                                                      () => saving = false);
                                                }
                                              }
                                            },
                                      icon: saving
                                          ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Icon(Icons.add_rounded),
                                      label: const Text('Add Points'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Ledger',
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                              DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  value: transactionFilter,
                                  items: const [
                                    DropdownMenuItem(
                                      value: 'all',
                                      child: Text('All'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'admin_credit',
                                      child: Text('Credits'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'hold',
                                      child: Text('Holds'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'capture',
                                      child: Text('Captures'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'release',
                                      child: Text('Releases'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'refund',
                                      child: Text('Refunds'),
                                    ),
                                    DropdownMenuItem(
                                      value: 'adjustment_reversal',
                                      child: Text('Reversals'),
                                    ),
                                  ],
                                  onChanged: (value) => setDialogState(
                                    () => transactionFilter = value ?? 'all',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (filteredTransactions.isEmpty)
                            Text(
                              'No wallet activity yet.',
                              style: TextStyle(color: colors.textMuted),
                            )
                          else
                            ...filteredTransactions.map(
                              (tx) => _walletTransactionRow(
                                colors,
                                tx,
                                canReverse: walletCanManage &&
                                    tx.canReverse &&
                                    settingsUsable &&
                                    accountActive &&
                                    !reversing,
                                onReverse: () async {
                                  reversalReasonController.clear();
                                  final reason = await _askWalletReversalReason(
                                    dialogContext,
                                    colors,
                                    reversalReasonController,
                                    tx,
                                  );
                                  if (reason == null ||
                                      reason.trim().length < 3) {
                                    return;
                                  }
                                  if (!dialogContext.mounted) return;
                                  final confirmed = await _confirmWalletAction(
                                    dialogContext,
                                    colors,
                                    'Reverse this credit?',
                                    'This will remove ${NumberFormat.decimalPattern().format(tx.pointsDelta)} points from ${customer.name}.',
                                  );
                                  if (confirmed != true) return;
                                  if (!dialogContext.mounted) return;
                                  setDialogState(() {
                                    reversing = true;
                                    error = null;
                                  });
                                  try {
                                    await _walletService.reverseAdjustment(
                                      transactionId: tx.transactionId,
                                      operationId:
                                          'wallet_reverse_${DateTime.now().microsecondsSinceEpoch}_${tx.transactionId.hashCode.abs()}',
                                      reason: reason,
                                      branchId: tx.branchId.isNotEmpty
                                          ? tx.branchId
                                          : branchId,
                                    );
                                    if (!dialogContext.mounted) return;
                                    await load(
                                      setDialogState,
                                      dialogContext,
                                    );
                                  } catch (e) {
                                    if (dialogContext.mounted) {
                                      setDialogState(() {
                                        error = e
                                            .toString()
                                            .replaceFirst('Exception: ', '');
                                      });
                                    }
                                  } finally {
                                    if (dialogContext.mounted) {
                                      setDialogState(() => reversing = false);
                                    }
                                  }
                                },
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );

    pointsController.dispose();
    reasonController.dispose();
    reversalReasonController.dispose();
  }

  Future<void> _openWalletSettingsDialog(AppThemeColors colors) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _WalletSettingsDialog(walletService: _walletService),
    );
    if (saved == true) {
      _refreshWalletSettings(refreshAudience: true);
    }
  }

  Widget _walletStat(
    AppThemeColors colors,
    String label,
    String value,
    String subtext,
  ) {
    return Container(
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
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          Text(
            subtext,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _walletInlineError(
    AppThemeColors colors,
    String message,
    VoidCallback? onRetry,
  ) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.danger.withValues(alpha: 0.24)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: colors.danger, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: colors.danger, fontSize: 12),
            ),
          ),
          if (onRetry != null)
            TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }

  Widget _walletTransactionRow(
    AppThemeColors colors,
    WalletTransaction tx, {
    required bool canReverse,
    required VoidCallback onReverse,
  }) {
    final isPositive = tx.pointsDelta > 0 || tx.heldDelta < 0;
    final pointsText = tx.pointsDelta != 0
        ? '${tx.pointsDelta > 0 ? '+' : ''}${NumberFormat.decimalPattern().format(tx.pointsDelta)} pts'
        : '${tx.heldDelta > 0 ? 'Held' : 'Released'} ${NumberFormat.decimalPattern().format(tx.heldDelta.abs())} pts';
    final tint = isPositive ? colors.success : colors.warning;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              _walletTransactionIcon(tx.type),
              color: tint,
              size: 18,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _walletTransactionLabel(tx.type),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (tx.reason.isNotEmpty) tx.reason,
                    if (tx.actorName.isNotEmpty) 'by ${tx.actorName}',
                    if (tx.createdAt != null)
                      DateFormat('dd MMM HH:mm').format(tx.createdAt!),
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textMuted, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                pointsText,
                style: TextStyle(
                  color: tx.pointsDelta >= 0 ? colors.success : colors.warning,
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                ),
              ),
              Text(
                CurrencyFormatter.format(tx.value),
                style: TextStyle(color: colors.textMuted, fontSize: 11),
              ),
            ],
          ),
          if (canReverse) ...[
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Reverse credit',
              onPressed: onReverse,
              icon: Icon(Icons.undo_rounded, color: colors.warning, size: 18),
            ),
          ],
        ],
      ),
    );
  }

  IconData _walletTransactionIcon(String type) {
    switch (type) {
      case 'admin_credit':
        return Icons.add_circle_outline_rounded;
      case 'adjustment_reversal':
        return Icons.undo_rounded;
      case 'hold':
        return Icons.lock_clock_rounded;
      case 'capture':
        return Icons.payments_outlined;
      case 'release':
        return Icons.lock_open_rounded;
      case 'refund':
        return Icons.reply_rounded;
      case 'expiry':
        return Icons.hourglass_empty_rounded;
      default:
        return Icons.receipt_long_rounded;
    }
  }

  String _walletTransactionLabel(String type) {
    switch (type) {
      case 'admin_credit':
        return 'Points added';
      case 'adjustment_reversal':
        return 'Credit reversed';
      case 'hold':
        return 'Redemption hold';
      case 'capture':
        return 'Points redeemed';
      case 'release':
        return 'Hold released';
      case 'refund':
        return 'Points refunded';
      case 'expiry':
        return 'Points expired';
      default:
        return 'Wallet activity';
    }
  }

  Future<bool?> _confirmWalletAction(
    BuildContext dialogContext,
    AppThemeColors colors,
    String title,
    String message,
  ) {
    return showDialog<bool>(
      context: dialogContext,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: colors.primary),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
  }

  Future<String?> _askWalletReversalReason(
    BuildContext dialogContext,
    AppThemeColors colors,
    TextEditingController controller,
    WalletTransaction tx,
  ) {
    return showDialog<String>(
      context: dialogContext,
      builder: (context) => AlertDialog(
        title: const Text('Reverse Wallet Credit'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Credit: ${NumberFormat.decimalPattern().format(tx.pointsDelta)} points',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              minLines: 2,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Reversal reason',
                hintText: 'Required for audit history',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            style: ElevatedButton.styleFrom(backgroundColor: colors.warning),
            child: const Text('Reverse'),
          ),
        ],
      ),
    );
  }

  Widget _customerCell(AppThemeColors colors, _CustomerProfile customer) {
    return Column(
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
    );
  }

  Widget _contactCell(AppThemeColors colors, _CustomerProfile customer) {
    return Column(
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
    BranchFilterService branchFilter,
    List<String> activeBranchIds,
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
    final previewCustomer = reachable.isNotEmpty ? reachable.first : null;
    final previewMessage = _personalizeMessage(
      _messageController.text,
      previewCustomer,
      offer,
      branchFilter: branchFilter,
      activeBranchIds: activeBranchIds,
    );
    final unknownTokens =
        CustomerOutreachHelpers.findUnknownTokens(_messageController.text);
    final smsEstimate =
        CustomerOutreachHelpers.estimateSmsSegments(previewMessage);
    final mediaUrl = _mediaUrlController.text.trim();
    final hasInvalidMediaUrl =
        _selectedMediaBytes == null &&
            mediaUrl.isNotEmpty &&
            !CustomerOutreachHelpers.isHttpsMediaUrl(mediaUrl);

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
            hint: 'Weekend offer push',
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
              hint: 'A special offer for you',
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
            hint: 'Use {name}, {firstName}, {offer}, {code}, {branch}',
            maxLines: 5,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: (_selectedChannels.contains('sms') &&
                          smsEstimate.segments > 1
                      ? colors.warning
                      : colors.primary)
                      .withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: (_selectedChannels.contains('sms') &&
                            smsEstimate.segments > 1
                        ? colors.warning
                        : colors.primary)
                        .withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  '${smsEstimate.encoding} · ${smsEstimate.charCount} chars · ${smsEstimate.segments} SMS segment${smsEstimate.segments == 1 ? '' : 's'} (${smsEstimate.charsPerSegment}/seg)',
                  style: TextStyle(
                    color: _selectedChannels.contains('sms') &&
                            smsEstimate.segments > 1
                        ? colors.warning
                        : colors.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (unknownTokens.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: colors.danger.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: colors.danger.withValues(alpha: 0.30),
                    ),
                  ),
                  child: Text(
                    'Unknown token${unknownTokens.length == 1 ? '' : 's'}: ${unknownTokens.map((t) => '{$t}').join(', ')}',
                    style: TextStyle(
                      color: colors.danger,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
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
            onPressed: _isQueuing || hasInvalidMediaUrl
                ? null
                : () => _queueCampaign(
                      allCustomers: data.customers,
                      filteredCustomers: filtered,
                      selectedOffer: offer,
                      branchFilter: branchFilter,
                      activeBranchIds: activeBranchIds,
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
              errorText: !hasUploadedBytes &&
                      mediaUrl.isNotEmpty &&
                      !CustomerOutreachHelpers.isHttpsMediaUrl(mediaUrl)
                  ? 'Media URL must start with https://'
                  : null,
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
              'Campaigns are sent by the Firebase worker. Email uses SendGrid; WhatsApp and SMS require their provider environment variables. Offer images are embedded in email, sent through WhatsApp media templates, and linked in SMS.',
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
            final campaignId = (campaign['id'] ?? '').toString();
            final createdAt = _safeDate(campaign['createdAt']);
            final sent = _safeInt(campaign['sentCount']);
            final skipped = _safeInt(campaign['skippedCount']);
            final preFilteredSkipped =
                _safeInt(campaign['preFilteredSkippedCount']);
            final failed = _safeInt(campaign['failedCount']);
            final recipientCount = _safeInt(campaign['recipientCount']);
            final progressParts = <String>[
              '$recipientCount queued',
              if (preFilteredSkipped > 0) '$preFilteredSkipped pre-filtered',
              if (sent > 0 || skipped > 0 || failed > 0) ...[
                '$sent sent',
                '$skipped delivery-skipped',
                '$failed failed',
              ],
            ];
            final progressText = progressParts.join(' · ');
            final isCancelling = _cancellingCampaignIds.contains(campaignId);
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
                              '$progressText${createdAt == null ? '' : ' · ${DateFormat('dd MMM HH:mm').format(createdAt)}'}',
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
                          message: isCancelling
                              ? 'Cancellation in progress'
                              : 'Cancel unsent recipients',
                          child: IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: isCancelling
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: colors.danger,
                                    ),
                                  )
                                : Icon(Icons.cancel_outlined,
                                    color: colors.danger, size: 20),
                            onPressed: isCancelling
                                ? null
                                : () => _cancelCampaign(campaign),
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
        return _CampaignDetailDialog(
          campaignId: campaignId,
          fallbackCampaign: campaign,
          colors: colors,
        );
      },
    );
  }

  bool _canCancelCampaign(Map<String, dynamic> campaign) {
    final status = (campaign['status'] ?? 'queued').toString();
    return status == 'queued' || status == 'processing';
  }

  Future<void> _cancelCampaign(Map<String, dynamic> campaign) async {
    final campaignId = (campaign['id'] ?? '').toString();
    if (campaignId.isEmpty || _cancellingCampaignIds.contains(campaignId)) {
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel Campaign Queue?'),
        content: const Text(
          'This requests cancellation for recipients that have not been sent yet. Messages already sent by the provider cannot be recalled.',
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
    if (confirm != true || !mounted) return;

    setState(() => _cancellingCampaignIds.add(campaignId));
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

      if (!mounted) return;
      setState(() => _audienceFuture = null);
      _snack(
        'Cancellation requested. $cancelled queued recipient(s) marked cancelled; worker will reconcile final totals.',
      );
    } catch (e) {
      _snack('Unable to cancel campaign: $e', isError: true);
    } finally {
      if (mounted) {
        setState(() => _cancellingCampaignIds.remove(campaignId));
      }
    }
  }

  Widget _textField(
    AppThemeColors colors, {
    required TextEditingController controller,
    required String label,
    required String hint,
    int maxLines = 1,
    ValueChanged<String>? onChanged,
  }) {
    return TextField(
      controller: controller,
      maxLines: maxLines,
      onChanged: onChanged,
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
      _visibleAudienceLimit = _audiencePageSize;
      _audienceFuture = null;
      _selectedCustomerKeys.clear();
    });
  }

  Future<void> _queueCampaign({
    required List<_CustomerProfile> allCustomers,
    required List<_CustomerProfile> filteredCustomers,
    required _PromoOffer? selectedOffer,
    required BranchFilterService branchFilter,
    required List<String> activeBranchIds,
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
    if (_selectedMediaBytes == null &&
        _mediaUrlController.text.trim().isNotEmpty &&
        !CustomerOutreachHelpers.isHttpsMediaUrl(
            _mediaUrlController.text.trim())) {
      _snack('Offer image URL must start with https://', isError: true);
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

    final perChannelCounts = <String, int>{
      for (final channel in (_selectedChannels.toList()..sort()))
        channel: recipients.where((c) => c.canReceiveChannel(channel)).length,
    };
    final preFilteredSkipped = source.length - recipients.length;
    final unknownTokens = CustomerOutreachHelpers.findUnknownTokens(template);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = context.appColors;
        return AlertDialog(
          backgroundColor: colors.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Text(
            'Queue Bulk Campaign?',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w900,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Campaign: $name',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Scope: ${effectiveScope == 'selected' ? 'Selected' : 'Filtered'} · ${recipients.length} unique recipient${recipients.length == 1 ? '' : 's'}',
                style: TextStyle(color: colors.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 10),
              ...perChannelCounts.entries.map(
                (entry) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '• ${entry.key.toUpperCase()}: ${entry.value} reachable recipient${entry.value == 1 ? '' : 's'}',
                    style: TextStyle(color: colors.textSecondary, fontSize: 13),
                  ),
                ),
              ),
              if (preFilteredSkipped > 0) ...[
                const SizedBox(height: 8),
                Text(
                  '$preFilteredSkipped customer(s) skipped pre-queue (opted out or missing contact for selected channels).',
                  style: TextStyle(color: colors.textMuted, fontSize: 12),
                ),
              ],
              if (unknownTokens.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Warning: Unknown token(s) will be sent literally: ${unknownTokens.map((t) => '{$t}').join(', ')}',
                  style: TextStyle(color: colors.danger, fontSize: 12),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
              ),
              child: const Text('Confirm & Queue'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    final userScope = context.read<UserScopeService>();
    String? uploadedStoragePath;
    setState(() => _isQueuing = true);
    try {
      await ConnectionUtils.requireOnline(action: 'queue marketing campaigns');
      if (!mounted) return;
      final campaignRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionMarketingCampaigns)
          .doc();
      final media = await _prepareCampaignMedia(campaignRef.id);
      if (media != null && media['source'] == 'upload') {
        uploadedStoragePath = (media['storagePath'] ?? '').toString();
      }
      final now = FieldValue.serverTimestamp();
      final recipientBranches =
          _normalizeBranchIds(recipients.expand((c) => c.branchIds));
      final branchIds = recipientBranches.isNotEmpty
          ? recipientBranches
          : _normalizeBranchIds(
              activeBranchIds.isNotEmpty ? activeBranchIds : userScope.branchIds,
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
        'preFilteredSkippedCount': preFilteredSkipped,
        'skippedCount': 0,
        'createdAt': now,
        'updatedAt': now,
      };

      var batch = FirebaseFirestore.instance.batch();
      var operations = 0;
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
              'message': _personalizeMessage(
                template,
                customer,
                selectedOffer,
                branchFilter: branchFilter,
                activeBranchIds: activeBranchIds,
              ),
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
      if (operations >= 450) {
        await batch.commit();
        batch = FirebaseFirestore.instance.batch();
        operations = 0;
      }
      // Commit parent campaign in final batch so Cloud Functions'
      // onDocumentCreated trigger only fires AFTER all recipient documents are written.
      batch.set(campaignRef, campaignData);
      await batch.commit();

      if (!mounted) return;
      _campaignNameController.clear();
      _messageController.clear();
      _emailSubjectController.clear();
      _mediaUrlController.clear();
      setState(() {
        _isQueuing = false;
        _audienceFuture = null;
        _selectedCustomerKeys.clear();
        _selectedOfferId = null;
        _recipientScope = 'filtered';
        _resetOfferMediaFields();
      });
      _snack('Campaign queued for ${recipients.length} customer(s).');
    } catch (e) {
      if (uploadedStoragePath != null && uploadedStoragePath.isNotEmpty) {
        try {
          await FirebaseStorage.instance
              .ref()
              .child(uploadedStoragePath)
              .delete();
        } catch (cleanupError) {
          debugPrint(
            'Best-effort media cleanup failed for $uploadedStoragePath: $cleanupError',
          );
        }
      }
      if (!mounted) return;
      setState(() => _isQueuing = false);
      _snack('Unable to queue campaign: $e', isError: true);
    }
  }

  Future<Map<String, dynamic>?> _prepareCampaignMedia(String campaignId) async {
    final url = _mediaUrlController.text.trim();
    if (_selectedMediaBytes == null) {
      if (url.isEmpty) return null;
      if (!CustomerOutreachHelpers.isHttpsMediaUrl(url)) {
        throw Exception('Offer image URL must start with https://');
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
    _PromoOffer? offer, {
    BranchFilterService? branchFilter,
    List<String> activeBranchIds = const [],
  }) {
    final name = customer?.name.isNotEmpty == true ? customer!.name : 'Customer';
    final firstName = customer?.firstName ?? 'there';
    final offerText = offer?.shortDescription ?? 'our latest offer';
    final code = offer?.code ?? '';
    var branchName = '';
    if (customer != null && customer.branchIds.isNotEmpty) {
      final sorted = _normalizeBranchIds(customer.branchIds);
      final id = sorted.first;
      branchName = branchFilter?.getBranchName(id) ?? id;
    } else if (activeBranchIds.length == 1) {
      final id = activeBranchIds.first;
      branchName = branchFilter?.getBranchName(id) ?? id;
    }
    return CustomerOutreachHelpers.personalizeMessage(
      template,
      name: name,
      firstName: firstName,
      offerText: offerText,
      code: code,
      branch: branchName,
      points: '',
    );
  }

  static String _sanitizeCsvCell(dynamic value) =>
      CustomerOutreachHelpers.sanitizeCsvCell(value);

  Future<void> _exportAudienceCsv(List<_CustomerProfile> customers) async {
    if (_isExporting) return;
    if (customers.isEmpty) {
      _snack('No customers available to export for the current filters.');
      return;
    }
    setState(() => _isExporting = true);
    try {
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
              _sanitizeCsvCell(customer.name),
              _sanitizeCsvCell(customer.phone),
              _sanitizeCsvCell(customer.email),
              customer.orderCount,
              customer.totalSpend.toStringAsFixed(2),
              customer.lastOrderAt == null
                  ? ''
                  : DateFormat('yyyy-MM-dd HH:mm')
                      .format(customer.lastOrderAt!),
              _sanitizeCsvCell(customer.couponCodes.join('|')),
              _sanitizeCsvCell(customer.branchIds.join('|')),
              customer.canReceiveAny ? 'Yes' : 'No',
              customer.optedOut ? 'Yes' : 'No',
            ]),
      ];
      final csv = const ListToCsvConverter().convert(rows);
      final bytes = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]);
      await FileSaver.instance.saveFile(
        name:
            'customer_outreach_${DateFormat('yyyyMMdd_HHmm').format(TimeUtils.nowQatar())}.csv',
        bytes: bytes,
        mimeType: MimeType.csv,
      );
      if (mounted) {
        _snack('Exported ${customers.length} customer record(s) to CSV.');
      }
    } catch (e) {
      _snack('Unable to export CSV: $e', isError: true);
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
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

  Widget _unauthorizedState(
    AppThemeColors colors, {
    bool featureDisabled = false,
  }) {
    final compact = ResponsiveHelper.isCompactWithinLarge(context);
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: EdgeInsets.all(compact ? 20 : 32),
        decoration: _panelDecoration(colors),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: colors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(Icons.lock_person_outlined,
                  color: colors.warning, size: 28),
            ),
            const SizedBox(height: 16),
            Text(
              featureDisabled
                  ? 'Customer Outreach Disabled'
                  : 'Access Restricted',
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              featureDisabled
                  ? 'Customer Outreach is disabled for this workspace. Contact an administrator to enable it.'
                  : 'You do not have permission to manage Customer Outreach or inspect audience contact information. Contact an administrator to request access.',
              textAlign: TextAlign.center,
              style:
                  TextStyle(color: colors.textMuted, fontSize: 13, height: 1.4),
            ),
          ],
        ),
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

  static DateTime? _firestoreTimestampParser(dynamic value) =>
      value is Timestamp ? TimeUtils.getRestaurantTime(value.toDate()) : null;

  static String _campaignMediaUrl(Map<String, dynamic> data) {
    final media = _mapFrom(data['media']);
    final url =
        (data['mediaUrl'] ?? media['url'] ?? data['imageUrl'] ?? '').toString();
    final trimmed = url.trim();
    return CustomerOutreachHelpers.isHttpsMediaUrl(trimmed) ? trimmed : '';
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
      return '${(bytes / (1024 * 1024)).toStringAsFixed(3)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(3)} KB';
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

  static List<String> _normalizeBranchIds(Iterable<String> ids) =>
      CustomerOutreachHelpers.normalizeBranchIds(ids);

  static bool _isCurrentlyValidOffer(Map<String, dynamic> data) =>
      CustomerOutreachHelpers.isOfferCurrentlyValid(
        data,
        now: TimeUtils.nowQatar(),
        timestampParser: _firestoreTimestampParser,
        normalize: TimeUtils.getRestaurantTime,
      );

  static DateTime? _safeDate(dynamic value) => CustomerOutreachHelpers.safeDate(
        value,
        timestampParser: _firestoreTimestampParser,
        normalize: TimeUtils.getRestaurantTime,
      );

  static DateTime? _extractOrderDate(Map<String, dynamic> data) =>
      CustomerOutreachHelpers.extractOrderDate(
        data,
        timestampParser: _firestoreTimestampParser,
        normalize: TimeUtils.getRestaurantTime,
      );

  static List<String> _extractBranchIds(Map<String, dynamic> data) =>
      CustomerOutreachHelpers.extractBranchIds(data);

  static double _safeDouble(dynamic value) =>
      CustomerOutreachHelpers.safeDouble(value);

  static int _safeInt(dynamic value, {int fallback = 0}) =>
      CustomerOutreachHelpers.safeInt(value, fallback: fallback);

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

  static List<String> _stringList(dynamic value) =>
      CustomerOutreachHelpers.stringList(value);

  static String _firstString(Map<String, dynamic> data, List<String> keys) =>
      CustomerOutreachHelpers.firstString(data, keys);

  static String _cleanName(String value) =>
      CustomerOutreachHelpers.cleanName(value);

  static String _cleanPhone(String value) =>
      CustomerOutreachHelpers.cleanPhone(value);

  static String _cleanEmail(String value) =>
      CustomerOutreachHelpers.cleanEmail(value);
}

class _CampaignDetailDialog extends StatefulWidget {
  const _CampaignDetailDialog({
    required this.campaignId,
    required this.fallbackCampaign,
    required this.colors,
  });

  final String campaignId;
  final Map<String, dynamic> fallbackCampaign;
  final AppThemeColors colors;

  @override
  State<_CampaignDetailDialog> createState() => _CampaignDetailDialogState();
}

class _CampaignDetailDialogState extends State<_CampaignDetailDialog> {
  static const int _pageSize = 50;

  late Future<void> _initialLoadFuture;
  Map<String, dynamic> _campaign = const {};
  final List<Map<String, dynamic>> _recipients = [];
  QueryDocumentSnapshot<Map<String, dynamic>>? _lastDoc;
  bool _hasMore = false;
  bool _loadingMore = false;
  String? _loadMoreError;

  @override
  void initState() {
    super.initState();
    _initialLoadFuture = _loadInitial();
  }

  Future<void> _loadInitial() async {
    final campaignRef = FirebaseFirestore.instance
        .collection(AppConstants.collectionMarketingCampaigns)
        .doc(widget.campaignId);
    final results = await Future.wait([
      campaignRef.get(),
      campaignRef
          .collection('recipients')
          .orderBy(FieldPath.documentId)
          .limit(_pageSize)
          .get(),
    ]);
    final campaignSnap = results[0] as DocumentSnapshot<Map<String, dynamic>>;
    final recipientsSnap = results[1] as QuerySnapshot<Map<String, dynamic>>;
    if (!mounted) return;
    _campaign = <String, dynamic>{
      'id': widget.campaignId,
      ...widget.fallbackCampaign,
      if (campaignSnap.exists && campaignSnap.data() != null)
        ...campaignSnap.data()!,
    };
    _recipients
      ..clear()
      ..addAll(recipientsSnap.docs.map((doc) => {'id': doc.id, ...doc.data()}));
    _lastDoc =
        recipientsSnap.docs.isNotEmpty ? recipientsSnap.docs.last : null;
    _hasMore = recipientsSnap.docs.length == _pageSize;
    _loadMoreError = null;
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _lastDoc == null) return;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionMarketingCampaigns)
          .doc(widget.campaignId)
          .collection('recipients')
          .orderBy(FieldPath.documentId)
          .startAfterDocument(_lastDoc!)
          .limit(_pageSize)
          .get();
      if (!mounted) return;
      setState(() {
        _recipients.addAll(snap.docs.map((doc) => {'id': doc.id, ...doc.data()}));
        if (snap.docs.isNotEmpty) {
          _lastDoc = snap.docs.last;
        }
        _hasMore = snap.docs.length == _pageSize;
      });
    } catch (e) {
      debugPrint('Failed loading more campaign recipients: $e');
      if (!mounted) return;
      setState(() {
        _loadMoreError = 'Unable to load more recipients. Please retry.';
      });
    } finally {
      if (mounted) {
        setState(() => _loadingMore = false);
      }
    }
  }

  void _retryInitial() {
    setState(() {
      _initialLoadFuture = _loadInitial();
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    final constraints = ResponsiveHelper.dialogConstraints(
      context,
      maxWidth: 920,
      maxHeight: 760,
    );
    return Dialog(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: constraints,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 12, 8),
              child: Row(
                children: [
                  Icon(Icons.campaign_outlined, color: colors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Campaign Details',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                    color: colors.textMuted,
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.border),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 12, 22, 8),
                child: FutureBuilder<void>(
                  future: _initialLoadFuture,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      debugPrint(
                          'Customer outreach campaign detail failed: ${snapshot.error}');
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.error_outline_rounded,
                                  color: colors.danger, size: 36),
                              const SizedBox(height: 10),
                              Text(
                                'Unable to load campaign detail. Please retry.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: colors.danger),
                              ),
                              const SizedBox(height: 12),
                              OutlinedButton.icon(
                                onPressed: _retryInitial,
                                icon: const Icon(Icons.refresh_rounded, size: 16),
                                label: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    if (snapshot.connectionState != ConnectionState.done) {
                      return SizedBox(
                        height: 240,
                        child: Center(
                          child:
                              CircularProgressIndicator(color: colors.primary),
                        ),
                      );
                    }
                    return _buildBody(colors);
                  },
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(AppThemeColors colors) {
    final campaign = _campaign;
    final createdAt = _CustomerOutreachScreenLargeState._safeDate(
      campaign['createdAt'],
    );
    final updatedAt = _CustomerOutreachScreenLargeState._safeDate(
      campaign['updatedAt'],
    );
    final completedAt = _CustomerOutreachScreenLargeState._safeDate(
      campaign['completedAt'],
    );
    final mediaUrl = _CustomerOutreachScreenLargeState._campaignMediaUrl(
      campaign,
    );
    final offer = _CustomerOutreachScreenLargeState._mapFrom(campaign['offer']);
    final channels =
        _CustomerOutreachScreenLargeState._stringList(campaign['channels']);
    final branchIds =
        _CustomerOutreachScreenLargeState._stringList(campaign['branchIds']);
    final recipientCount = _CustomerOutreachScreenLargeState._safeInt(
      campaign['recipientCount'],
      fallback: _recipients.length,
    );
    final preFilteredSkipped = _CustomerOutreachScreenLargeState._safeInt(
      campaign['preFilteredSkippedCount'],
    );
    final sent = _CustomerOutreachScreenLargeState._safeInt(campaign['sentCount']);
    final skipped =
        _CustomerOutreachScreenLargeState._safeInt(campaign['skippedCount']);
    final failed =
        _CustomerOutreachScreenLargeState._safeInt(campaign['failedCount']);
    final cancelled = _CustomerOutreachScreenLargeState._safeInt(
      campaign['cancelledRecipientCount'],
    );
    final processed = _CustomerOutreachScreenLargeState._safeInt(
      campaign['processedRecipientCount'],
    );
    final pending = (recipientCount - processed - cancelled).clamp(0, 1 << 31);

    final statusCounts = <String, int>{};
    final channelCounts = <String, Map<String, int>>{};
    for (final data in _recipients) {
      final status = (data['status'] ?? 'unknown').toString();
      statusCounts.update(status, (v) => v + 1, ifAbsent: () => 1);
      final chMap = _CustomerOutreachScreenLargeState._mapFrom(data['channels']);
      for (final entry in chMap.entries) {
        final channel = entry.key.trim().isEmpty ? 'unknown' : entry.key;
        final state = (entry.value ?? 'unknown').toString();
        final counts = channelCounts.putIfAbsent(channel, () => {});
        counts.update(state, (v) => v + 1, ifAbsent: () => 1);
      }
    }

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
              _statusPill(colors, (campaign['status'] ?? 'queued').toString()),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _detailMetric(colors, 'Queued', recipientCount.toString(),
                  Icons.groups_2_outlined),
              if (preFilteredSkipped > 0)
                _detailMetric(
                  colors,
                  'Pre-filtered',
                  preFilteredSkipped.toString(),
                  Icons.filter_alt_off_outlined,
                ),
              _detailMetric(
                  colors, 'Sent', sent.toString(), Icons.check_circle_outline),
              _detailMetric(colors, 'Delivery Skip', skipped.toString(),
                  Icons.block_outlined),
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
              branchIds.isEmpty ? 'All / not recorded' : branchIds.join(', '),
            ),
            _detailRow(
              colors,
              'Created by',
              (campaign['createdByEmail'] ?? campaign['createdBy'] ?? '-')
                  .toString(),
            ),
            _detailRow(
              colors,
              'Created',
              _CustomerOutreachScreenLargeState._formatDateTime(createdAt),
            ),
            _detailRow(
              colors,
              'Updated',
              _CustomerOutreachScreenLargeState._formatDateTime(updatedAt),
            ),
            if (completedAt != null)
              _detailRow(
                colors,
                'Completed',
                _CustomerOutreachScreenLargeState._formatDateTime(completedAt),
              ),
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
                    : offer['code'].toString(),
              ),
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
                    errorBuilder: (_, __, ___) => Center(
                      child: Text(
                        'Unable to load image',
                        style: TextStyle(color: colors.textMuted, fontSize: 12),
                      ),
                    ),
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
          _detailSection(
            colors,
            _hasMore
                ? 'Loaded Recipients Status (${_recipients.length} loaded)'
                : 'Delivery Status',
            [
              _countChips(colors, statusCounts),
              if (channelCounts.isNotEmpty) ...[
                const SizedBox(height: 12),
                ...channelCounts.entries.map((entry) {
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
            ],
          ),
          const SizedBox(height: 12),
          _buildRecipientTable(colors, recipientCount),
        ],
      ),
    );
  }

  Widget _buildRecipientTable(AppThemeColors colors, int recipientCount) {
    if (_recipients.isEmpty) {
      return _detailSection(colors, 'Recipients', [
        Text('No recipient records found.',
            style: TextStyle(color: colors.textMuted, fontSize: 12)),
      ]);
    }

    return _detailSection(colors, 'Recipients', [
      Text(
        'Showing ${_recipients.length} of $recipientCount recipient records.',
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
          rows: _recipients.map((recipient) {
            final channels =
                _CustomerOutreachScreenLargeState._mapFrom(recipient['channels']);
            final channelText = channels.isEmpty
                ? '-'
                : channels.entries
                    .map((entry) => '${entry.key}: ${entry.value}')
                    .join(' / ');
            return DataRow(cells: [
              DataCell(
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(
                    (recipient['name'] ?? 'Guest').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              DataCell(
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 200),
                  child: Text(
                    _CustomerOutreachScreenLargeState._recipientContact(
                      recipient,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              DataCell(
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 120),
                  child: Text(
                    (recipient['status'] ?? '-').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              DataCell(
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    channelText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              DataCell(
                Text(
                  CurrencyFormatter.format(
                    _CustomerOutreachScreenLargeState._safeDouble(
                      recipient['totalSpend'],
                    ),
                  ),
                ),
              ),
            ]);
          }).toList(),
        ),
      ),
      if (_loadMoreError != null) ...[
        const SizedBox(height: 8),
        Text(
          _loadMoreError!,
          style: TextStyle(color: colors.danger, fontSize: 12),
        ),
      ],
      if (_hasMore) ...[
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _loadingMore ? null : _loadMore,
            icon: _loadingMore
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.expand_more_rounded, size: 18),
            label: Text(_loadingMore ? 'Loading...' : 'Load more'),
          ),
        ),
      ],
    ]);
  }

  Widget _statusPill(AppThemeColors colors, String value) {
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
}

class _WalletSettingsDialog extends StatefulWidget {
  const _WalletSettingsDialog({required this.walletService});

  final WalletService walletService;

  @override
  State<_WalletSettingsDialog> createState() => _WalletSettingsDialogState();
}

class _WalletSettingsDialogState extends State<_WalletSettingsDialog> {
  final TextEditingController _pointValueController = TextEditingController();
  final TextEditingController _maxPercentController = TextEditingController();
  final TextEditingController _dailyController = TextEditingController();
  final TextEditingController _minController = TextEditingController();
  final TextEditingController _maxOrderController = TextEditingController();
  final TextEditingController _holdController = TextEditingController();
  final TextEditingController _expiryController = TextEditingController();
  final Map<String, String> _fieldErrors = {};

  WalletSettings? _settings;
  bool _enabled = true;
  bool _expiryEnabled = false;
  bool _loading = true;
  bool _saving = false;
  bool _saved = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final controller in _controllers) {
      controller.addListener(_handleInputChanged);
    }
    _load();
  }

  Iterable<TextEditingController> get _controllers => [
        _pointValueController,
        _maxPercentController,
        _dailyController,
        _minController,
        _maxOrderController,
        _holdController,
        _expiryController,
      ];

  void _handleInputChanged() {
    if (!_loading && mounted) {
      setState(() => _saved = false);
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _fieldErrors.clear();
    });
    try {
      final settings = await widget.walletService.getSettings();
      if (!mounted) return;
      _applySettings(settings);
      setState(() {
        _settings = settings;
        _enabled = settings.enabled;
        _expiryEnabled = settings.expiryEnabled;
        _loading = false;
        _saved = false;
      });
    } catch (e, st) {
      debugPrint('Wallet settings load failed: $e\n$st');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Wallet settings could not be loaded. Please retry.';
      });
    }
  }

  void _applySettings(WalletSettings settings) {
    _pointValueController.text = _formatPointValue(settings.pointValueMinor);
    _maxPercentController.text = settings.maxRedeemPercent.toString();
    _dailyController.text = settings.maxDailyRedeemPoints.toString();
    _minController.text = settings.minRedeemPoints.toString();
    _maxOrderController.text = settings.maxRedeemPointsPerOrder.toString();
    _holdController.text = settings.holdTtlMinutes.toString();
    _expiryController.text =
        (settings.expiryDays <= 0 ? 365 : settings.expiryDays).toString();
  }

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.removeListener(_handleInputChanged);
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final values = _validatedValues();
    if (values == null) return;
    setState(() {
      _saving = true;
      _error = null;
      _saved = false;
    });
    try {
      final settings = await widget.walletService.updateSettings(
        enabled: _enabled,
        pointValueMinor: values['pointValueMinor']!,
        maxRedeemPercent: values['maxRedeemPercent']!,
        maxDailyRedeemPoints: values['maxDailyRedeemPoints']!,
        minRedeemPoints: values['minRedeemPoints']!,
        maxRedeemPointsPerOrder: values['maxRedeemPointsPerOrder']!,
        holdTtlMinutes: values['holdTtlMinutes']!,
        expiryEnabled: _expiryEnabled,
        expiryDays: values['expiryDays']!,
      );
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _enabled = settings.enabled;
        _expiryEnabled = settings.expiryEnabled;
        _saving = false;
        _saved = true;
        _fieldErrors.clear();
      });
    } catch (e, st) {
      debugPrint('Wallet settings save failed: $e\n$st');
      if (!mounted) return;
      final message = e.toString().replaceFirst('Exception: ', '').trim();
      setState(() {
        _saving = false;
        _error = message.isEmpty
            ? 'Wallet settings could not be saved. Please retry.'
            : message;
      });
    }
  }

  Map<String, int>? _validatedValues() {
    final errors = <String, String>{};
    final pointValue = _parsePointValueMinor(errors);
    final maxPercent = _parseField(
      'maxRedeemPercent',
      _maxPercentController,
      errors,
      label: 'Max percent',
      min: 1,
      max: 100,
    );
    final dailyCap = _parseField(
      'maxDailyRedeemPoints',
      _dailyController,
      errors,
      label: 'Daily cap',
      min: 0,
      max: 100000000,
    );
    final minRedeem = _parseField(
      'minRedeemPoints',
      _minController,
      errors,
      label: 'Minimum redeem',
      min: 1,
      max: 100000000,
    );
    final maxOrder = _parseField(
      'maxRedeemPointsPerOrder',
      _maxOrderController,
      errors,
      label: 'Order cap',
      min: 0,
      max: 100000000,
    );
    final holdMinutes = _parseField(
      'holdTtlMinutes',
      _holdController,
      errors,
      label: 'Hold minutes',
      min: 1,
      max: 60,
    );
    final expiryDays = _expiryEnabled
        ? _parseField(
            'expiryDays',
            _expiryController,
            errors,
            label: 'Expiry days',
            min: 1,
            max: 3650,
          )
        : (int.tryParse(_expiryController.text.trim()) ?? 0);

    if (maxOrder != null &&
        maxOrder > 0 &&
        minRedeem != null &&
        minRedeem > maxOrder) {
      errors['maxRedeemPointsPerOrder'] =
          'Order cap must be at least the minimum redeem points.';
    }

    setState(() {
      _fieldErrors
        ..clear()
        ..addAll(errors);
    });
    if (errors.isNotEmpty) return null;
    return {
      'pointValueMinor': pointValue!,
      'maxRedeemPercent': maxPercent!,
      'maxDailyRedeemPoints': dailyCap!,
      'minRedeemPoints': minRedeem!,
      'maxRedeemPointsPerOrder': maxOrder!,
      'holdTtlMinutes': holdMinutes!,
      'expiryDays': _expiryEnabled ? expiryDays! : 0,
    };
  }

  int? _parseField(
    String key,
    TextEditingController controller,
    Map<String, String> errors, {
    required String label,
    required int min,
    required int max,
  }) {
    final value = int.tryParse(controller.text.trim());
    if (value == null) {
      errors[key] = '$label must be a whole number.';
      return null;
    }
    if (value < min || value > max) {
      errors[key] = min == 0
          ? '$label must be between 0 and $max.'
          : '$label must be between $min and $max.';
      return null;
    }
    return value;
  }

  int? _parsePointValueMinor(Map<String, String> errors) {
    final raw = _pointValueController.text.trim().replaceAll(',', '.');
    final value = double.tryParse(raw);
    if (value == null) {
      errors['pointValueMinor'] = 'Enter the currency value of 1 point.';
      return null;
    }
    final minor = (value * 100).round();
    if (minor < 1 || minor > 100000) {
      final currency = CurrencyFormatter.defaultSymbol.trim();
      errors['pointValueMinor'] =
          'Point value must be between $currency 0.01 and $currency 1,000.00.';
      return null;
    }
    return minor;
  }

  int _previewPointValueMinor() {
    final decimal = double.tryParse(
      _pointValueController.text.trim().replaceAll(',', '.'),
    );
    if (decimal != null && decimal > 0) {
      return (decimal * 100).round();
    }
    return _settings?.pointValueMinor ??
        100;
  }

  String _formatPointValue(int pointValueMinor) {
    final amount = pointValueMinor / 100.0;
    return amount % 1 == 0
        ? amount.toStringAsFixed(0)
        : amount.toStringAsFixed(2);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final size = MediaQuery.sizeOf(context);
    final maxHeight = (size.height - 40).clamp(420.0, 760.0).toDouble();
    final pointValueMinor = _previewPointValueMinor();

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(
        horizontal: size.width < 760 ? 14 : 32,
        vertical: 20,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 760, maxHeight: maxHeight),
        child: Container(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: colors.border),
            boxShadow: colors.panelShadow(blur: 32, y: 14),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(colors),
              Divider(height: 1, color: colors.border),
              Flexible(
                child: _loading
                    ? _loadingBody(colors)
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _statusCard(colors),
                            const SizedBox(height: 14),
                            if (_saved) _successBanner(colors),
                            if (_error != null) _errorBanner(colors),
                            _sectionTitle(colors, 'Point Value'),
                            _pointValueCard(colors, pointValueMinor),
                            const SizedBox(height: 18),
                            _sectionTitle(colors, 'Redemption Limits'),
                            _fieldGrid(colors, [
                              _numberField(
                                colors,
                                keyName: 'maxRedeemPercent',
                                controller: _maxPercentController,
                                label: 'Max discount per bill',
                                helper: '1-100% of the bill can be paid by wallet',
                              ),
                              _numberField(
                                colors,
                                keyName: 'minRedeemPoints',
                                controller: _minController,
                                label: 'Minimum redeem points',
                                helper: 'At least 1 point',
                              ),
                              _numberField(
                                colors,
                                keyName: 'maxRedeemPointsPerOrder',
                                controller: _maxOrderController,
                                label: 'Max points per bill',
                                helper: '0 means unlimited',
                              ),
                              _numberField(
                                colors,
                                keyName: 'maxDailyRedeemPoints',
                                controller: _dailyController,
                                label: 'Daily redeem cap',
                                helper: '0 means unlimited',
                              ),
                            ]),
                            const SizedBox(height: 18),
                            _sectionTitle(colors, 'Safety'),
                            _safetyPanel(colors),
                          ],
                        ),
                      ),
              ),
              Divider(height: 1, color: colors.border),
              _footer(colors),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(AppThemeColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 14, 16),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              Icons.account_balance_wallet_outlined,
              color: colors.primary,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Wallet Settings',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _settings == null
                      ? 'Configure points as a currency-safe payment method'
                      : _enabled
                          ? 'Wallet redemption is enabled'
                          : 'Wallet redemption is currently disabled',
                  style: TextStyle(color: colors.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: _saving ? null : () => Navigator.pop(context, _saved),
            icon: Icon(Icons.close_rounded, color: colors.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _loadingBody(AppThemeColors colors) {
    return SizedBox(
      height: 280,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: colors.primary),
            const SizedBox(height: 14),
            Text(
              'Loading wallet settings',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'POS staff can read readiness; only managers can save changes.',
              style: TextStyle(color: colors.textMuted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusCard(AppThemeColors colors) {
    final configured = _settings?.configured == true;
    final accent = _enabled ? colors.success : colors.warning;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Icon(
            configured
                ? Icons.verified_rounded
                : Icons.settings_suggest_outlined,
            color: accent,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  configured
                      ? (_enabled ? 'Wallet ready' : 'Wallet disabled')
                      : 'Wallet needs setup',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  configured
                      ? 'Rate version ${_settings?.rateVersion ?? 1}. Existing ledger transactions keep their historical rate.'
                      : 'Save settings once to enable points, holds, and POS wallet payments.',
                  style: TextStyle(color: colors.textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          Switch.adaptive(
            value: _enabled,
            thumbColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? colors.success
                  : null,
            ),
            trackColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? colors.success.withValues(alpha: 0.45)
                  : null,
            ),
            onChanged: _saving
                ? null
                : (value) => setState(() {
                      _enabled = value;
                      _saved = false;
                    }),
          ),
        ],
      ),
    );
  }

  Widget _pointValueCard(AppThemeColors colors, int pointValueMinor) {
    final onePoint = pointValueMinor / 100.0;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.stars_rounded,
                  color: colors.primary,
                  size: 19,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'How much is 1 point worth?',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'This rate is saved with every wallet transaction.',
                      style: TextStyle(color: colors.textMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pointValueController,
            enabled: !_saving,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              LengthLimitingTextInputFormatter(10),
            ],
            decoration: InputDecoration(
              labelText: '1 point equals',
              prefixText: CurrencyFormatter.defaultSymbol,
              helperText:
                  'Example: ${CurrencyFormatter.format(onePoint)} per point',
              errorText: _fieldErrors['pointValueMinor'],
              filled: true,
              fillColor: colors.surface,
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
            ),
          ),
          const SizedBox(height: 12),
          _ratePreview(colors, pointValueMinor),
        ],
      ),
    );
  }

  Widget _ratePreview(AppThemeColors colors, int pointValueMinor) {
    final onePoint = pointValueMinor / 100.0;
    final hundredPoints = pointValueMinor.toDouble();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(Icons.calculate_outlined, color: colors.primary, size: 20),
          Text(
            'Rate preview',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w900,
              fontSize: 13,
            ),
          ),
          Text(
            '1 pt = ${CurrencyFormatter.format(onePoint)}',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w900,
              fontSize: 13,
            ),
          ),
          Text(
            '100 pts = ${CurrencyFormatter.format(hundredPoints.toDouble())}',
            style: TextStyle(color: colors.textMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _successBanner(AppThemeColors colors) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.success.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.success.withValues(alpha: 0.24)),
      ),
      child: Row(
        children: [
          Icon(Icons.check_circle_rounded, color: colors.success, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Wallet settings saved. POS wallet readiness can refresh now.',
              style: TextStyle(
                color: colors.success,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorBanner(AppThemeColors colors) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.danger.withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: colors.danger, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(color: colors.danger, fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: _saving ? null : _load,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(AppThemeColors colors, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: colors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w900,
          letterSpacing: 0,
        ),
      ),
    );
  }

  Widget _fieldGrid(AppThemeColors colors, List<Widget> fields) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoColumns = constraints.maxWidth >= 560;
        final fieldWidth = twoColumns
            ? ((constraints.maxWidth - 12) / 2).floorToDouble()
            : constraints.maxWidth;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: fields
              .map((field) => SizedBox(width: fieldWidth, child: field))
              .toList(growable: false),
        );
      },
    );
  }

  Widget _numberField(
    AppThemeColors colors, {
    required String keyName,
    required TextEditingController controller,
    required String label,
    required String helper,
  }) {
    return TextField(
      controller: controller,
      enabled: !_saving,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(9),
      ],
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        errorText: _fieldErrors[keyName],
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
      ),
    );
  }

  Widget _safetyPanel(AppThemeColors colors) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          _numberField(
            colors,
            keyName: 'holdTtlMinutes',
            controller: _holdController,
            label: 'Wallet hold time',
            helper: '1-60 minutes before an unpaid hold expires',
          ),
          const SizedBox(height: 12),
          _expiryPanel(colors, embedded: true),
        ],
      ),
    );
  }

  Widget _expiryPanel(AppThemeColors colors, {bool embedded = false}) {
    return Container(
      padding: EdgeInsets.all(embedded ? 0 : 14),
      decoration: BoxDecoration(
        color: embedded ? Colors.transparent : colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: embedded ? null : Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            value: _expiryEnabled,
            thumbColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? colors.primary
                  : null,
            ),
            trackColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? colors.primary.withValues(alpha: 0.45)
                  : null,
            ),
            title: Text(
              'Enable point expiry',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
              ),
            ),
            subtitle: Text(
              'Expiry applies to future wallet credits according to the saved policy.',
              style: TextStyle(color: colors.textMuted, fontSize: 12),
            ),
            onChanged: _saving
                ? null
                : (value) => setState(() {
                      _expiryEnabled = value;
                      _saved = false;
                    }),
          ),
          if (_expiryEnabled) ...[
            const SizedBox(height: 12),
            _numberField(
              colors,
              keyName: 'expiryDays',
              controller: _expiryController,
              label: 'Expiry days',
              helper: 'Required when expiry is enabled',
            ),
          ],
        ],
      ),
    );
  }

  Widget _footer(AppThemeColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
      child: Row(
        children: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, _saved),
            child: Text(_saved ? 'Close' : 'Cancel'),
          ),
          const Spacer(),
          if (!_loading)
            ElevatedButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.onPrimary,
                      ),
                    )
                  : const Icon(Icons.save_rounded, size: 18),
              label: Text(_saving ? 'Saving...' : 'Save Settings'),
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
              ),
            ),
        ],
      ),
    );
  }
}

class _AudienceData {
  const _AudienceData({
    required this.customers,
    required this.offers,
    required this.recentCampaigns,
    required this.orderCount,
    required this.customerRecordCount,
    this.warnings = const [],
  });

  final List<_CustomerProfile> customers;
  final List<_PromoOffer> offers;
  final List<Map<String, dynamic>> recentCampaigns;
  final int orderCount;
  final int customerRecordCount;
  final List<String> warnings;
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
  int _docOrderCount = 0;
  double _docSpend = 0;
  int _ordersCount = 0;
  double _ordersSpend = 0;
  final Set<String> _seenOrderIds = {};
  DateTime? lastOrderAt;
  final Set<String> branchIds = {};
  final Set<String> couponCodes = {};
  bool optedOut = false;
  bool whatsappOptedOut = false;
  bool smsOptedOut = false;
  bool emailOptedOut = false;

  int get orderCount =>
      _docOrderCount > _ordersCount ? _docOrderCount : _ordersCount;
  double get totalSpend => _docSpend > _ordersSpend ? _docSpend : _ordersSpend;

  bool get canReceiveWhatsapp =>
      !optedOut && !whatsappOptedOut && phone.isNotEmpty;
  bool get canReceiveSms => !optedOut && !smsOptedOut && phone.isNotEmpty;
  bool get canReceiveEmail => !optedOut && !emailOptedOut && email.isNotEmpty;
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

  void mergeFrom(_CustomerProfile other) {
    if ((name == 'Guest' || name.trim().isEmpty) && other.name != 'Guest') {
      name = other.name;
    }
    if (phone.isEmpty && other.phone.isNotEmpty) phone = other.phone;
    if (email.isEmpty && other.email.isNotEmpty) email = other.email;
    if (other._docOrderCount > _docOrderCount) {
      _docOrderCount = other._docOrderCount;
    }
    if (other._docSpend > _docSpend) _docSpend = other._docSpend;
    if (other._seenOrderIds.isNotEmpty) {
      final hasNew = other._seenOrderIds.any((id) => !_seenOrderIds.contains(id));
      if (hasNew) {
        _ordersCount += other._ordersCount;
        _ordersSpend += other._ordersSpend;
        _seenOrderIds.addAll(other._seenOrderIds);
      }
    } else if (other._ordersCount > 0 || other._ordersSpend > 0) {
      _ordersCount += other._ordersCount;
      _ordersSpend += other._ordersSpend;
    }
    if (other.lastOrderAt != null &&
        (lastOrderAt == null || other.lastOrderAt!.isAfter(lastOrderAt!))) {
      lastOrderAt = other.lastOrderAt;
    }
    branchIds.addAll(other.branchIds);
    couponCodes.addAll(other.couponCodes);
    optedOut = optedOut || other.optedOut;
    whatsappOptedOut = whatsappOptedOut || other.whatsappOptedOut;
    smsOptedOut = smsOptedOut || other.smsOptedOut;
    emailOptedOut = emailOptedOut || other.emailOptedOut;
  }

  void _applyOptOuts(Map<String, dynamic> data) {
    optedOut = optedOut || CustomerOutreachHelpers.isOptedOut(data);
    whatsappOptedOut = whatsappOptedOut ||
        CustomerOutreachHelpers.isOptedOut(data, channel: 'whatsapp');
    smsOptedOut =
        smsOptedOut || CustomerOutreachHelpers.isOptedOut(data, channel: 'sms');
    emailOptedOut = emailOptedOut ||
        CustomerOutreachHelpers.isOptedOut(data, channel: 'email');
  }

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
    if (docOrderCount > _docOrderCount) _docOrderCount = docOrderCount;

    final docSpend = [
      _CustomerOutreachScreenLargeState._safeDouble(data['totalSpent']),
      _CustomerOutreachScreenLargeState._safeDouble(data['totalSpend']),
      _CustomerOutreachScreenLargeState._safeDouble(data['lifetimeSpend']),
      _CustomerOutreachScreenLargeState._safeDouble(data['revenue']),
    ].fold<double>(0, (best, value) => value > best ? value : best);
    if (docSpend > _docSpend) _docSpend = docSpend;

    final date = CustomerOutreachHelpers.resolveLastOrderAt(
      data,
      timestampParser:
          _CustomerOutreachScreenLargeState._firestoreTimestampParser,
      normalize: TimeUtils.getRestaurantTime,
    );
    if (date != null && (lastOrderAt == null || date.isAfter(lastOrderAt!))) {
      lastOrderAt = date;
    }

    branchIds.addAll(
      _CustomerOutreachScreenLargeState._extractBranchIds(data),
    );

    couponCodes.addAll(
      _CustomerOutreachScreenLargeState._stringList(data['couponCodes'])
          .map((code) => code.toUpperCase()),
    );
    final coupon =
        (data['couponCode'] ?? data['coupon_code'] ?? '').toString().trim();
    if (coupon.isNotEmpty) couponCodes.add(coupon.toUpperCase());

    _applyOptOuts(data);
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

    final docId = (order['docId'] ?? '').toString().trim();
    final isNewOrder = docId.isEmpty || _seenOrderIds.add(docId);
    final isRevenue = AppConstants.isRevenueOrder(order);
    if (isNewOrder && isRevenue) {
      _ordersCount++;
      _ordersSpend += _CustomerOutreachScreenLargeState._safeDouble(
        order['totalAmount'] ??
            order['grandTotal'] ??
            order['total'] ??
            order['finalAmount'] ??
            order['amount'],
      );
    }
    final ts = _CustomerOutreachScreenLargeState._extractOrderDate(order);
    if (ts != null && (lastOrderAt == null || ts.isAfter(lastOrderAt!))) {
      lastOrderAt = ts;
    }
    branchIds.addAll(
      _CustomerOutreachScreenLargeState._extractBranchIds(order),
    );
    final coupon =
        (order['couponCode'] ?? order['coupon_code'] ?? '').toString().trim();
    if (coupon.isNotEmpty) couponCodes.add(coupon.toUpperCase());
    _applyOptOuts(order);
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
    Map<String, dynamic> data, {
    String currencyCode = 'QAR',
  }) {
    final name = (data['name'] ?? data['title'] ?? data['code'] ?? type)
        .toString()
        .trim();
    final code = (data['code'] ?? '').toString().trim();
    final imageUrl =
        (data['imageUrl'] ?? data['bannerUrl'] ?? data['photoUrl'] ?? '')
            .toString()
            .trim();
    final description = CustomerOutreachHelpers.formatOfferDescription(
      data,
      fallbackName: name.isEmpty ? type : name,
      currencyCode: currencyCode,
    );
    return _PromoOffer(
      id: id,
      type: type,
      name: name.isEmpty ? type : name,
      code: code,
      shortDescription: description,
      imageUrl: CustomerOutreachHelpers.isHttpsMediaUrl(imageUrl)
          ? imageUrl
          : '',
    );
  }
}
