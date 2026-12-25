import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../../Models/promo_models.dart';
import '../../Widgets/AccessDeniedWidget.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../main.dart';
import '../../services/aggregators/aggregator_controls_service.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../large/promotions_screen_large.dart';

const FeatureAccessRequirement _kCouponsFeature = FeatureAccessRequirement(
  label: 'Coupons',
  anyOf: [FeatureKey('promotions', 'coupons')],
);

bool _canManageCoupons(UserScopeService scope) =>
    scope.can(Permissions.canManagePromotions) ||
    scope.can(Permissions.canManageCoupons);

String _currentActor(UserScopeService scope) {
  if (scope.userIdentifier.trim().isNotEmpty) {
    return scope.userIdentifier.trim();
  }
  if (scope.userEmail.trim().isNotEmpty) return scope.userEmail.trim();
  if (scope.displayName.trim().isNotEmpty) return scope.displayName.trim();
  return 'unknown';
}

String _formatDateTime(DateTime date) {
  final qt = TimeUtils.getRestaurantTime(date);
  final day = qt.day.toString().padLeft(2, '0');
  final month = qt.month.toString().padLeft(2, '0');
  final hour = qt.hour.toString().padLeft(2, '0');
  final minute = qt.minute.toString().padLeft(2, '0');
  return '$day/$month/${qt.year} $hour:$minute';
}

bool _isValidFiniteDouble(String raw, {required bool allowZero, double? max}) {
  final parsed = double.tryParse(raw.trim());
  if (parsed == null || !parsed.isFinite) return false;
  if (allowZero ? parsed < 0 : parsed <= 0) return false;
  if (max != null && parsed > max) return false;
  return true;
}

bool _isValidNonNegativeInt(String raw) {
  final parsed = int.tryParse(raw.trim());
  return parsed != null && parsed >= 0;
}

enum _CouponStatusFilter { all, active, scheduled, expired, inactive }

class CouponManagementScreen extends StatefulWidget {
  const CouponManagementScreen({super.key});

  @override
  State<CouponManagementScreen> createState() => _CouponManagementScreenState();
}

class _CouponManagementScreenState extends State<CouponManagementScreen> {
  final CollectionReference<Map<String, dynamic>> _couponCollection =
      FirebaseFirestore.instance.collection('coupons');
  final TextEditingController _searchCtrl = TextEditingController();

  Stream<QuerySnapshot<Map<String, dynamic>>>? _couponStream;
  String _streamKey = '';
  String _searchQuery = '';
  _CouponStatusFilter _statusFilter = _CouponStatusFilter.all;
  int _displayLimit = 20;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final isSuperQuery = userScope.isSuperAdmin && filterBranchIds.isEmpty;
    final normalized =
        BranchQuerySnapshotHelper.normalizeBranchIds(filterBranchIds);
    final nextKey = '${isSuperQuery ? '1' : '0'}:${normalized.join(',')}';

    if (_couponStream == null || _streamKey != nextKey) {
      _streamKey = nextKey;
      if (!userScope.isSuperAdmin && normalized.isEmpty) {
        _couponStream = null;
      } else {
        _couponStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: _couponCollection,
          branchIds: normalized,
          isSuperAdmin: isSuperQuery,
          sort: _couponCreatedDesc,
          operation: 'CouponManagementScreen.coupons',
        );
      }
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  _CouponStatusFilter _resolveStatus(CouponModel coupon, DateTime now) {
    if (!coupon.active) return _CouponStatusFilter.inactive;
    if (coupon.validUntil != null && coupon.validUntil!.isBefore(now)) {
      return _CouponStatusFilter.expired;
    }
    if (coupon.validFrom != null && coupon.validFrom!.isAfter(now)) {
      return _CouponStatusFilter.scheduled;
    }
    return _CouponStatusFilter.active;
  }

  void _ensureBranchNamesLoaded(List<CouponModel> coupons) {
    final ids = <String>{};
    for (final c in coupons) {
      ids.addAll(c.branchIds);
    }
    if (ids.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<BranchFilterService>().loadBranchNames(ids.toList());
    });
  }

  @override
  Widget build(BuildContext context) {
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return const PromotionsScreenLarge(initialCategory: 'coupons');
    }

    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final colors = context.appColors;

    if (!_kCouponsFeature.allows(features, isDevAdmin: userScope.isDevAdmin)) {
      return QoreMobileScaffold(
        appBar: AppBar(title: const Text('Coupons')),
        child: const QoreMobileAsyncState(
          title: 'Coupons disabled',
          message: 'This feature is not enabled for your organization.',
          icon: Icons.block_rounded,
        ),
      );
    }

    if (!_canManageCoupons(userScope)) {
      return Scaffold(
        appBar: AppBar(title: const Text('Coupons')),
        body: const AccessDeniedWidget(
          permission: Permissions.canManagePromotions,
        ),
      );
    }

    final canManage = _canManageCoupons(userScope);
    final stream = _couponStream;

    return QoreMobileScaffold(
      appBar: AppBar(
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: colors.surface,
        foregroundColor: colors.textPrimary,
        title: const Text(
          'Coupons',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          if (canManage)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: IconButton.filledTonal(
                icon: const Icon(Icons.add_rounded),
                tooltip: 'Add coupon',
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const CouponAddEditScreen(),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
      child: stream == null
          ? const QoreMobileAsyncState(
              title: 'No branch access',
              message:
                  'Your account is not assigned to any branch. Contact an administrator.',
              icon: Icons.lock_outline_rounded,
            )
          : Column(
              children: [
                _buildFilterBar(context),
                Expanded(
                  child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: stream,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        debugPrint('Coupons stream error: ${snapshot.error}');
                        return const _CouponNotice(
                          message: 'Coupons could not be loaded right now.',
                          detail:
                              'Refresh Promotions. If coupons still do not load, contact an admin.',
                        );
                      }
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const QoreMobileAsyncState(
                          title: 'Loading coupons',
                          message: 'Preparing discount codes.',
                          isLoading: true,
                        );
                      }

                      final rawDocs = snapshot.data?.docs ?? const [];
                      final coupons = <CouponModel>[];
                      for (final doc in rawDocs) {
                        final map = doc.data();
                        if (map['archived'] == true) continue;
                        coupons.add(CouponModel.fromMap(map, doc.id));
                      }
                      _ensureBranchNamesLoaded(coupons);

                      final now = TimeUtils.nowQatar();
                      final q = _searchQuery.trim().toLowerCase();
                      final filtered = coupons.where((c) {
                        if (_statusFilter != _CouponStatusFilter.all &&
                            _resolveStatus(c, now) != _statusFilter) {
                          return false;
                        }
                        if (q.isNotEmpty) {
                          final hay = [
                            c.code,
                            c.title,
                            c.titleAr,
                            c.description,
                          ].join(' ').toLowerCase();
                          if (!hay.contains(q)) return false;
                        }
                        return true;
                      }).toList();

                      if (filtered.isEmpty) {
                        return QoreMobileAsyncState(
                          title: coupons.isEmpty
                              ? 'No coupons found'
                              : 'No matching coupons',
                          message: coupons.isEmpty
                              ? 'Add your first coupon code.'
                              : 'Try adjusting your search or status filter.',
                          icon: Icons.card_giftcard_outlined,
                        );
                      }

                      final visible = filtered.take(_displayLimit).toList();
                      final hasMore = filtered.length > visible.length;
                      final isGrid = ResponsiveHelper.isTablet(context) ||
                          ResponsiveHelper.isDesktop(context);

                      if (isGrid) {
                        return Column(
                          children: [
                            Expanded(
                              child: GridView.builder(
                                padding: const EdgeInsets.all(20),
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount:
                                      ResponsiveHelper.isDesktop(context)
                                          ? 3
                                          : 2,
                                  crossAxisSpacing: 16,
                                  mainAxisSpacing: 16,
                                  childAspectRatio: 0.78,
                                ),
                                itemCount: visible.length,
                                itemBuilder: (context, index) {
                                  final coupon = visible[index];
                                  return _CouponCard(
                                    coupon: coupon,
                                    status: _resolveStatus(coupon, now),
                                    couponCollection: _couponCollection,
                                    canManage: canManage,
                                    isGrid: true,
                                  );
                                },
                              ),
                            ),
                            if (hasMore)
                              _buildLoadMoreButton(filtered.length),
                          ],
                        );
                      }

                      return ListView.builder(
                        padding: qoreMobileScreenPadding,
                        itemCount: visible.length + (hasMore ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index >= visible.length) {
                            return _buildLoadMoreButton(filtered.length);
                          }
                          final coupon = visible[index];
                          return _CouponCard(
                            coupon: coupon,
                            status: _resolveStatus(coupon, now),
                            couponCollection: _couponCollection,
                            canManage: canManage,
                            isGrid: false,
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

  Widget _buildFilterBar(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.surface,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        children: [
          TextField(
            controller: _searchCtrl,
            onChanged: (value) => setState(() {
              _searchQuery = value;
              _displayLimit = 20;
            }),
            decoration: InputDecoration(
              hintText: 'Search by code or title...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _searchQuery = '');
                      },
                    ),
              isDense: true,
              filled: true,
              fillColor: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.45),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.dividerColor),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.dividerColor),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _CouponStatusFilter.values.map((status) {
                final label = switch (status) {
                  _CouponStatusFilter.all => 'All',
                  _CouponStatusFilter.active => 'Active',
                  _CouponStatusFilter.scheduled => 'Scheduled',
                  _CouponStatusFilter.expired => 'Expired',
                  _CouponStatusFilter.inactive => 'Inactive',
                };
                final selected = _statusFilter == status;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FilterChip(
                    label: Text(label),
                    selected: selected,
                    onSelected: (_) => setState(() {
                      _statusFilter = status;
                      _displayLimit = 20;
                    }),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadMoreButton(int totalCount) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: OutlinedButton.icon(
          icon: const Icon(Icons.expand_more_rounded),
          label: Text('Load more ($totalCount total)'),
          onPressed: () => setState(() => _displayLimit += 20),
        ),
      ),
    );
  }
}

int _couponCreatedDesc(
  QueryDocumentSnapshot<Map<String, dynamic>> a,
  QueryDocumentSnapshot<Map<String, dynamic>> b,
) {
  int timestampMs(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is num && value.isFinite) return value.toInt();
    if (value is String) {
      return DateTime.tryParse(value)?.millisecondsSinceEpoch ?? 0;
    }
    return 0;
  }

  final bData = b.data();
  final aData = a.data();
  return timestampMs(bData['created_at'] ?? bData['createdAt'])
      .compareTo(timestampMs(aData['created_at'] ?? aData['createdAt']));
}

class _CouponNotice extends StatelessWidget {
  final String message;
  final String? detail;

  const _CouponNotice({required this.message, this.detail});

  @override
  Widget build(BuildContext context) {
    return QoreMobileAsyncState(
      title: message,
      message: detail ?? 'Refresh coupons and try again.',
      icon: Icons.info_outline_rounded,
    );
  }
}

class _CouponCard extends StatefulWidget {
  final CouponModel coupon;
  final _CouponStatusFilter status;
  final CollectionReference<Map<String, dynamic>> couponCollection;
  final bool canManage;
  final bool isGrid;

  const _CouponCard({
    required this.coupon,
    required this.status,
    required this.couponCollection,
    required this.canManage,
    required this.isGrid,
  });

  @override
  State<_CouponCard> createState() => _CouponCardState();
}

class _CouponCardState extends State<_CouponCard> {
  bool _busy = false;

  Future<void> _toggleActive(bool next) async {
    if (_busy || !widget.canManage) return;
    setState(() => _busy = true);
    try {
      final scope = context.read<UserScopeService>();
      await widget.couponCollection.doc(widget.coupon.id).update({
        'active': next,
        'updated_at': FieldValue.serverTimestamp(),
        'updated_by': _currentActor(scope),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            next ? 'Coupon activated.' : 'Coupon deactivated.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Failed to update coupon status. Please try again.'),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _archiveCoupon() async {
    if (_busy || !widget.canManage) return;
    final confirmed = await _confirmArchive(context);
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    try {
      final scope = context.read<UserScopeService>();
      await widget.couponCollection.doc(widget.coupon.id).update({
        'active': false,
        'archived': true,
        'archived_at': FieldValue.serverTimestamp(),
        'updated_at': FieldValue.serverTimestamp(),
        'updated_by': _currentActor(scope),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Coupon archived. Historical order records are preserved.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Failed to archive coupon. Please try again.'),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<bool> _confirmArchive(BuildContext context) async {
    final colorScheme = Theme.of(context).colorScheme;
    final res = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.archive_outlined,
                color: colorScheme.onErrorContainer,
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Archive Coupon?',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: const Text(
          'This coupon will be deactivated and hidden from active lists. Historical orders and analytics referencing this coupon will be preserved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: colorScheme.error,
              foregroundColor: colorScheme.onError,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            child: const Text(
              'Archive',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    return res ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final coupon = widget.coupon;
    final branchFilter = context.watch<BranchFilterService>();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textColor = theme.textTheme.bodyLarge?.color ?? colorScheme.onSurface;
    final mutedColor = theme.hintColor;

    final (statusLabel, statusColor, statusIcon) = switch (widget.status) {
      _CouponStatusFilter.active => (
          'ACTIVE',
          Colors.green,
          Icons.check_circle,
        ),
      _CouponStatusFilter.scheduled => (
          'SCHEDULED',
          Colors.blue,
          Icons.schedule_rounded,
        ),
      _CouponStatusFilter.expired => (
          'EXPIRED',
          Colors.orange,
          Icons.history_rounded,
        ),
      _CouponStatusFilter.inactive || _CouponStatusFilter.all => (
          'INACTIVE',
          colorScheme.error,
          Icons.cancel,
        ),
    };

    final branchesText = coupon.branchIds.isNotEmpty
        ? coupon.branchIds.map(branchFilter.getBranchName).join(', ')
        : 'No branches';

    final valueLabel = coupon.type == 'percentage'
        ? '${coupon.value}% off'
        : 'QAR ${coupon.value.toStringAsFixed(coupon.value == coupon.value.roundToDouble() ? 0 : 2)} off';
    final restriction = coupon.minSubtotal > 0
        ? 'Min: QAR ${coupon.minSubtotal.toStringAsFixed(0)}'
        : 'No minimum';
    final capLabel = coupon.maxDiscount > 0
        ? 'Cap: QAR ${coupon.maxDiscount.toStringAsFixed(0)}'
        : null;
    final usageLabel = coupon.maxUses > 0
        ? 'Uses: ${coupon.usageCount}/${coupon.maxUses}'
        : 'Uses: ${coupon.usageCount}/∞';
    final perUserLabel = coupon.maxUsesPerUser > 0
        ? 'Per user: ${coupon.maxUsesPerUser}'
        : 'Per user: ∞';

    final cardContent = Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(statusIcon, size: 13, color: statusColor),
                    const SizedBox(width: 4),
                    Text(
                      statusLabel,
                      style: TextStyle(
                        color: statusColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (widget.canManage)
                Transform.scale(
                  scale: 0.8,
                  child: Switch(
                    value: coupon.active,
                    onChanged: _busy ? null : _toggleActive,
                  ),
                ),
              const Spacer(),
              Flexible(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    coupon.code,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.outfit(
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.2,
                      color: colorScheme.onPrimaryContainer,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (coupon.title.isNotEmpty || coupon.titleAr.isNotEmpty) ...[
            if (coupon.title.isNotEmpty)
              Text(
                coupon.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                  color: textColor,
                ),
              ),
            if (coupon.titleAr.isNotEmpty)
              Text(
                coupon.titleAr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontWeight: FontWeight.w500,
                  fontSize: 13,
                  color: mutedColor,
                ),
                textDirection: TextDirection.rtl,
              ),
            const SizedBox(height: 8),
          ],
          Divider(height: 1, color: theme.dividerColor),
          const SizedBox(height: 12),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  coupon.type == 'percentage'
                      ? Icons.percent_rounded
                      : Icons.payments_outlined,
                  color: colorScheme.onSecondaryContainer,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      valueLabel,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 19,
                        color: textColor,
                      ),
                    ),
                    Text(
                      [restriction, if (capLabel != null) capLabel]
                          .join(' • '),
                      style: TextStyle(fontSize: 12, color: mutedColor),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _InfoChip(
                icon: Icons.bar_chart_rounded,
                label: usageLabel,
                color: colorScheme.primary,
              ),
              _InfoChip(
                icon: Icons.person_outline_rounded,
                label: perUserLabel,
                color: Colors.teal,
              ),
            ],
          ),
          if (coupon.validFrom != null || coupon.validUntil != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(Icons.event_rounded, size: 14, color: mutedColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${coupon.validFrom != null ? _formatDateTime(coupon.validFrom!) : 'Any'} → ${coupon.validUntil != null ? _formatDateTime(coupon.validUntil!) : 'No expiry'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: mutedColor),
                  ),
                ),
              ],
            ),
          ],
          if (coupon.channelScope.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 5,
              runSpacing: 4,
              children: coupon.channelScope
                  .map((ch) => _CouponChannelBadge(channel: ch))
                  .toList(),
            ),
          ],
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(Icons.location_on_outlined, size: 15, color: mutedColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    branchesText,
                    style: TextStyle(
                      fontSize: 12,
                      color: mutedColor,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          if (widget.isGrid) const Spacer() else const SizedBox(height: 12),
          if (widget.canManage)
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.edit_outlined, size: 17),
                    label: const Text('Edit'),
                    onPressed: _busy
                        ? null
                        : () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => CouponAddEditScreen(
                                  docId: coupon.id,
                                  initialData: coupon.toMap(),
                                ),
                              ),
                            );
                          },
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    icon: const Icon(Icons.archive_outlined, size: 17),
                    label: const Text('Archive'),
                    onPressed: _busy ? null : _archiveCoupon,
                    style: FilledButton.styleFrom(
                      backgroundColor: colorScheme.errorContainer,
                      foregroundColor: colorScheme.onErrorContainer,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );

    return Container(
      margin: widget.isGrid ? EdgeInsets.zero : const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: cardContent,
    );
  }
}

class _CouponChannelBadge extends StatelessWidget {
  final String channel;
  const _CouponChannelBadge({required this.channel});

  @override
  Widget build(BuildContext context) {
    final (label, color, icon) = switch (channel) {
      'direct_web' => ('Web & App', Colors.blue, Icons.language_rounded),
      'pos' => ('POS', Colors.purple, Icons.point_of_sale_rounded),
      'kiosk' => ('Kiosk', Colors.indigo, Icons.touch_app_rounded),
      'talabat' => ('Talabat', Colors.orange, Icons.delivery_dining_rounded),
      'keeta' => ('Keeta', Colors.amber.shade800, Icons.shopping_bag_outlined),
      'snoonu' => ('Snoonu', Colors.red, Icons.storefront_rounded),
      _ => (channel, Colors.teal, Icons.hub_outlined),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _InfoChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 14),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: color,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------------------------------
// ADD / EDIT SCREEN
// --------------------------------------------------------------------------

class CouponAddEditScreen extends StatefulWidget {
  final String? docId;
  final Map? initialData;

  const CouponAddEditScreen({this.docId, this.initialData, super.key});

  @override
  State<CouponAddEditScreen> createState() => _CouponAddEditScreenState();
}

class _CouponAddEditScreenState extends State<CouponAddEditScreen> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _codeCtrl;
  late TextEditingController _valueCtrl;
  late TextEditingController _minSubtotalCtrl;
  late TextEditingController _maxDiscountCtrl;
  late TextEditingController _maxUsesCtrl;
  late TextEditingController _maxUsesPerUserCtrl;
  late TextEditingController _titleEnCtrl;
  late TextEditingController _titleArCtrl;
  late TextEditingController _descEnCtrl;
  late TextEditingController _descArCtrl;

  String _discountType = 'percentage';
  DateTime? _validFrom;
  DateTime? _validUntil;
  bool _loading = false;
  bool _isActive = true;
  int _existingUsageCount = 0;

  List<String> _selectedBranchIds = [];
  Map<String, String> _allBranches = {};
  List<String> _channelScope = ['direct_web', 'pos'];
  bool _isPushingToTalabat = false;
  bool _branchesLoaded = false;

  static final RegExp _codeRegex = RegExp(r'^[A-Za-z0-9_-]+$');

  @override
  void initState() {
    super.initState();
    final raw = widget.initialData != null
        ? Map<String, dynamic>.from(widget.initialData!)
        : <String, dynamic>{};
    final parsed = widget.docId != null
        ? CouponModel.fromMap(raw, widget.docId!)
        : null;
    final now = TimeUtils.nowQatar();

    _codeCtrl = TextEditingController(
      text: parsed?.code ?? (raw['code']?.toString().trim().toUpperCase() ?? ''),
    );
    _discountType = parsed?.type ?? 'percentage';
    _valueCtrl = TextEditingController(
      text: parsed != null ? parsed.value.toString() : '',
    );
    _minSubtotalCtrl = TextEditingController(
      text: parsed != null ? parsed.minSubtotal.toString() : '0',
    );
    _maxDiscountCtrl = TextEditingController(
      text: parsed != null ? parsed.maxDiscount.toString() : '0',
    );
    _maxUsesCtrl = TextEditingController(
      text: parsed != null ? parsed.maxUses.toString() : '0',
    );
    _maxUsesPerUserCtrl = TextEditingController(
      text: parsed != null ? parsed.maxUsesPerUser.toString() : '0',
    );
    _existingUsageCount = parsed?.usageCount ?? 0;
    _isActive = parsed?.active ?? true;

    _titleEnCtrl = TextEditingController(text: parsed?.title ?? '');
    _titleArCtrl = TextEditingController(text: parsed?.titleAr ?? '');
    _descEnCtrl = TextEditingController(text: parsed?.description ?? '');
    _descArCtrl = TextEditingController(text: parsed?.descriptionAr ?? '');

    _validFrom = parsed?.validFrom ?? now;
    _validUntil = parsed?.validUntil ?? now.add(const Duration(days: 7));

    _selectedBranchIds = parsed != null
        ? List<String>.from(parsed.branchIds)
        : <String>[];
    _channelScope = parsed != null && parsed.channelScope.isNotEmpty
        ? List<String>.from(parsed.channelScope)
        : ['direct_web', 'pos'];
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_branchesLoaded) {
      _branchesLoaded = true;
      _fetchBranches();
    }
  }

  Future<void> _fetchBranches() async {
    final userScope = context.read<UserScopeService>();
    final allowed = userScope.isSuperAdmin
        ? null
        : userScope.branchIds
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toSet();
    try {
      final snapshot =
          await FirebaseFirestore.instance.collection('Branch').get();
      final branches = <String, String>{};
      for (final doc in snapshot.docs) {
        if (allowed != null && !allowed.contains(doc.id)) continue;
        branches[doc.id] = doc.data()['name'] as String? ?? doc.id;
      }
      if (!mounted) return;
      setState(() {
        _allBranches = branches;
        if (allowed != null) {
          _selectedBranchIds.retainWhere(branches.containsKey);
        }
        if (widget.docId == null &&
            _selectedBranchIds.isEmpty &&
            branches.length == 1) {
          _selectedBranchIds = [branches.keys.first];
        }
      });
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Unable to load branches. Please try again.'),
        );
      }
    }
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    _valueCtrl.dispose();
    _minSubtotalCtrl.dispose();
    _maxDiscountCtrl.dispose();
    _maxUsesCtrl.dispose();
    _maxUsesPerUserCtrl.dispose();
    _titleEnCtrl.dispose();
    _titleArCtrl.dispose();
    _descEnCtrl.dispose();
    _descArCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final isEdit = widget.docId != null;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (!_kCouponsFeature.allows(features, isDevAdmin: userScope.isDevAdmin)) {
      return Scaffold(
        appBar: AppBar(title: Text(isEdit ? 'Edit Coupon' : 'Create Coupon')),
        body: const QoreMobileAsyncState(
          title: 'Coupons disabled',
          message: 'This feature is not enabled for your organization.',
          icon: Icons.block_rounded,
        ),
      );
    }

    if (!_canManageCoupons(userScope)) {
      return Scaffold(
        appBar: AppBar(title: Text(isEdit ? 'Edit Coupon' : 'Create Coupon')),
        body: const AccessDeniedWidget(
          permission: Permissions.canManagePromotions,
        ),
      );
    }

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: colorScheme.surface,
        centerTitle: true,
        title: Text(
          isEdit ? 'Edit Coupon' : 'Create Coupon',
          style: GoogleFonts.outfit(
            color: theme.textTheme.bodyLarge?.color,
            fontWeight: FontWeight.bold,
          ),
        ),
        iconTheme: IconThemeData(color: theme.textTheme.bodyLarge?.color),
        actions: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth > 950;
          final compactForm = constraints.maxWidth < 960;
          if (isWide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(compactForm ? 16 : 32),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 800),
                        child: Form(key: _formKey, child: _buildMainForm()),
                      ),
                    ),
                  ),
                ),
                Container(
                  width: constraints.maxWidth < 1100 ? 330 : 380,
                  height: double.infinity,
                  decoration: BoxDecoration(
                    color: colorScheme.surface,
                    border: Border(left: BorderSide(color: theme.dividerColor)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.02),
                        blurRadius: 10,
                        offset: const Offset(-4, 0),
                      ),
                    ],
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: _buildSidebar(),
                  ),
                ),
              ],
            );
          }

          return SingleChildScrollView(
            padding: EdgeInsets.all(compactForm ? 16 : 24),
            child: Form(
              key: _formKey,
              child: Column(
                children: [
                  _buildMainForm(),
                  const SizedBox(height: 24),
                  _buildSidebar(),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMainForm() {
    final isEdit = widget.docId != null;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Identification', Icons.badge_outlined),
        _buildTextInput(
          controller: _codeCtrl,
          label: isEdit ? 'Coupon Code (Read-only)' : 'Coupon Code (Unique)',
          hint: 'e.g. WELCOME10',
          icon: Icons.vpn_key_outlined,
          readOnly: isEdit,
          validator: (v) {
            if (isEdit) return null;
            final trimmed = (v ?? '').trim().toUpperCase();
            if (trimmed.isEmpty) return 'Coupon code is required';
            if (!_codeRegex.hasMatch(trimmed)) {
              return 'Only letters, numbers, _ and - allowed';
            }
            return null;
          },
        ),
        if (isEdit) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.bar_chart_rounded,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Text(
                  'Recorded redemptions: $_existingUsageCount (preserved on edit)',
                  style: TextStyle(fontSize: 12, color: theme.hintColor),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 24),
        _sectionHeader('Localization', Icons.translate),
        Row(
          children: [
            Expanded(
              child: _buildTextInput(
                controller: _titleEnCtrl,
                label: 'Title (English)',
                icon: Icons.title,
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Title is required' : null,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: _buildTextInput(
                controller: _titleArCtrl,
                label: 'Title (Arabic)',
                icon: Icons.translate,
                textDirection: TextDirection.rtl,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _buildTextInput(
          controller: _descEnCtrl,
          label: 'Description (English)',
          icon: Icons.description_outlined,
          maxLines: 2,
        ),
        const SizedBox(height: 16),
        _buildTextInput(
          controller: _descArCtrl,
          label: 'Description (Arabic)',
          icon: Icons.description_outlined,
          maxLines: 2,
          textDirection: TextDirection.rtl,
        ),
        const SizedBox(height: 32),
        _sectionHeader('Usage Limits', Icons.rule_outlined),
        Row(
          children: [
            Expanded(
              child: _buildTextInput(
                controller: _minSubtotalCtrl,
                label: 'Min Subtotal (QAR)',
                icon: Icons.shopping_bag_outlined,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                validator: (v) {
                  final text = (v ?? '').trim();
                  if (text.isEmpty) return null;
                  if (!_isValidFiniteDouble(text, allowZero: true)) {
                    return 'Must be ≥ 0';
                  }
                  return null;
                },
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: _buildTextInput(
                controller: _maxUsesPerUserCtrl,
                label: 'Max Uses Per User (0 = ∞)',
                icon: Icons.person_outline,
                keyboardType: TextInputType.number,
                validator: (v) {
                  final text = (v ?? '').trim();
                  if (text.isEmpty) return null;
                  if (!_isValidNonNegativeInt(text)) return 'Must be integer ≥ 0';
                  return null;
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _buildTextInput(
          controller: _maxUsesCtrl,
          label: 'Global Max Uses (0 = unlimited)',
          icon: Icons.groups_outlined,
          keyboardType: TextInputType.number,
          validator: (v) {
            final text = (v ?? '').trim();
            if (text.isEmpty) return null;
            if (!_isValidNonNegativeInt(text)) return 'Must be integer ≥ 0';
            return null;
          },
        ),
      ],
    );
  }

  Widget _buildSidebar() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Status', Icons.toggle_on_outlined),
        Card(
          elevation: 0,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: theme.dividerColor),
          ),
          child: SwitchListTile(
            title: Text(
              'Active',
              style: GoogleFonts.inter(
                fontWeight: FontWeight.w600,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            value: _isActive,
            onChanged: (v) => setState(() => _isActive = v),
            activeColor: colorScheme.primary,
          ),
        ),
        const SizedBox(height: 24),
        _sectionHeader('Branch Access', Icons.business_outlined),
        _buildBranchSelector(),
        const SizedBox(height: 24),
        _sectionHeader('Channel Scope', Icons.alt_route_rounded),
        _buildChannelScopeSelector(),
        const SizedBox(height: 24),
        _sectionHeader('Discount Value', Icons.sell_outlined),
        DropdownButtonFormField<String>(
          value: _discountType,
          dropdownColor: colorScheme.surface,
          style: GoogleFonts.inter(
            color: theme.textTheme.bodyLarge?.color,
            fontSize: 14,
          ),
          decoration: InputDecoration(
            labelText: 'Type',
            filled: true,
            fillColor: colorScheme.surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: theme.dividerColor),
            ),
          ),
          items: const [
            DropdownMenuItem(
              value: 'percentage',
              child: Text('Percentage (%)'),
            ),
            DropdownMenuItem(
              value: 'fixed',
              child: Text('Fixed Amount (QAR)'),
            ),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _discountType = v);
          },
        ),
        const SizedBox(height: 12),
        _buildTextInput(
          controller: _valueCtrl,
          label: _discountType == 'percentage' ? 'Percentage (%)' : 'Amount (QAR)',
          icon: _discountType == 'percentage'
              ? Icons.percent_rounded
              : Icons.payments_outlined,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) {
            final text = (v ?? '').trim();
            if (text.isEmpty) return 'Value is required';
            if (_discountType == 'percentage') {
              if (!_isValidFiniteDouble(text, allowZero: false, max: 100)) {
                return 'Enter a percentage between 0 and 100';
              }
            } else {
              if (!_isValidFiniteDouble(text, allowZero: false)) {
                return 'Enter a valid positive number';
              }
            }
            return null;
          },
        ),
        const SizedBox(height: 12),
        _buildTextInput(
          controller: _maxDiscountCtrl,
          label: 'Max Discount (QAR, 0 = none)',
          icon: Icons.money_off,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) {
            final text = (v ?? '').trim();
            if (text.isEmpty) return null;
            if (!_isValidFiniteDouble(text, allowZero: true)) {
              return 'Must be ≥ 0';
            }
            return null;
          },
        ),
        const SizedBox(height: 24),
        _sectionHeader('Validity Period', Icons.calendar_month_outlined),
        _dateRow('Valid From', _validFrom, true),
        const SizedBox(height: 8),
        _dateRow('Valid Until', _validUntil, false),
        const SizedBox(height: 40),
        SizedBox(
          width: double.infinity,
          height: 54,
          child: FilledButton(
            onPressed: _loading
                ? null
                : (widget.docId != null ? _editCoupon : _addCoupon),
            style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: _loading
                ? SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.onPrimary,
                    ),
                  )
                : Text(
                    widget.docId != null ? 'Update Coupon' : 'Create Coupon',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: GoogleFonts.outfit(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: theme.textTheme.bodyLarge?.color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextInput({
    required TextEditingController controller,
    required String label,
    String? hint,
    IconData? icon,
    int maxLines = 1,
    bool readOnly = false,
    TextInputType keyboardType = TextInputType.text,
    TextDirection? textDirection,
    String? Function(String?)? validator,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      readOnly: readOnly,
      keyboardType: keyboardType,
      textDirection: textDirection,
      style: GoogleFonts.inter(
        fontSize: 14,
        color: readOnly ? theme.hintColor : theme.textTheme.bodyLarge?.color,
      ),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null ? Icon(icon, size: 20) : null,
        filled: true,
        fillColor: readOnly
            ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.5)
            : colorScheme.surface,
        labelStyle: TextStyle(color: theme.hintColor),
        hintStyle: TextStyle(color: theme.hintColor),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: theme.dividerColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: theme.dividerColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colorScheme.primary, width: 2),
        ),
      ),
      validator: validator,
    );
  }

  Widget _buildBranchSelector() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_allBranches.isEmpty)
          Text(
            'Loading accessible branches...',
            style: TextStyle(fontSize: 12, color: theme.hintColor),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: _allBranches.entries.map((entry) {
              final isSelected = _selectedBranchIds.contains(entry.key);
              return FilterChip(
                label: Text(
                  entry.value,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: isSelected
                        ? colorScheme.onPrimary
                        : theme.textTheme.bodyMedium?.color,
                  ),
                ),
                selected: isSelected,
                selectedColor: colorScheme.primary,
                backgroundColor: colorScheme.surface,
                checkmarkColor: colorScheme.onPrimary,
                side: BorderSide(color: theme.dividerColor),
                onSelected: (val) => setState(() {
                  if (val) {
                    if (!_selectedBranchIds.contains(entry.key)) {
                      _selectedBranchIds.add(entry.key);
                    }
                  } else {
                    _selectedBranchIds.remove(entry.key);
                  }
                }),
              );
            }).toList(),
          ),
        if (_selectedBranchIds.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Please select at least one branch *',
              style: GoogleFonts.inter(
                color: colorScheme.error,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
      ],
    );
  }

  Widget _dateRow(String label, DateTime? date, bool isStart) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () async {
        final initial = date != null
            ? TimeUtils.getRestaurantTime(date)
            : TimeUtils.nowQatar();
        final d = await showDatePicker(
          context: context,
          initialDate: DateTime(initial.year, initial.month, initial.day),
          firstDate: DateTime(2022),
          lastDate: DateTime(2100),
        );
        if (d == null || !mounted) return;
        final t = await showTimePicker(
          context: context,
          initialTime: TimeOfDay(hour: initial.hour, minute: initial.minute),
        );
        if (t == null || !mounted) return;
        setState(() {
          final next = TimeUtils.restaurantDateTime(
            d.year,
            d.month,
            d.day,
            t.hour,
            t.minute,
          );
          if (isStart) {
            _validFrom = next;
          } else {
            _validUntil = next;
          }
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Row(
          children: [
            Icon(Icons.calendar_today, size: 16, color: colorScheme.primary),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: theme.textTheme.bodyMedium?.color,
              ),
            ),
            const Spacer(),
            Text(
              date != null ? _formatDateTime(date) : 'Select',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12.5,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _validateBeforeSave() {
    if (!_formKey.currentState!.validate()) return false;
    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one branch.')),
      );
      return false;
    }
    if (_channelScope.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one channel.')),
      );
      return false;
    }
    if (_validFrom == null || _validUntil == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please set both Valid From and Valid Until dates.'),
        ),
      );
      return false;
    }
    if (!_validUntil!.isAfter(_validFrom!)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Valid Until must be after Valid From.'),
        ),
      );
      return false;
    }
    return true;
  }

  Future<void> _addCoupon() async {
    if (_loading || !_validateBeforeSave()) return;
    final scope = context.read<UserScopeService>();
    if (!_canManageCoupons(scope)) return;

    setState(() => _loading = true);
    final code = _codeCtrl.text.trim().toUpperCase();
    final actor = _currentActor(scope);

    try {
      final db = FirebaseFirestore.instance;
      final docRef = db.collection('coupons').doc(code);
      await db.runTransaction((tx) async {
        final existing = await tx.get(docRef);
        if (existing.exists) {
          throw _CouponExistsException(code);
        }
        tx.set(docRef, _formData(newCoupon: true, actor: actor, code: code));
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Coupon $code created.')),
      );
      Navigator.pop(context);
    } on _CouponExistsException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Coupon ${e.code} already exists.')),
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to save coupon. Please try again.'),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _editCoupon() async {
    if (_loading || !_validateBeforeSave()) return;
    final scope = context.read<UserScopeService>();
    if (!_canManageCoupons(scope)) return;

    setState(() => _loading = true);
    final actor = _currentActor(scope);
    try {
      await FirebaseFirestore.instance
          .collection('coupons')
          .doc(widget.docId)
          .update(_formData(newCoupon: false, actor: actor));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Coupon updated.')),
      );
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to update coupon. Please try again.'),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _buildChannelScopeSelector() {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _buildChannelChip(
              'direct_web',
              'Direct Web & App',
              Icons.language_rounded,
            ),
            _buildChannelChip(
              'pos',
              'POS In-Store',
              Icons.point_of_sale_rounded,
            ),
            _buildChannelChip(
              'kiosk',
              'Self-Service Kiosk',
              Icons.touch_app_rounded,
            ),
            _buildChannelChip(
              'talabat',
              'Talabat Aggregator',
              Icons.delivery_dining_rounded,
            ),
            _buildChannelChip(
              'keeta',
              'Keeta Aggregator',
              Icons.shopping_bag_outlined,
            ),
            _buildChannelChip(
              'snoonu',
              'Snoonu Aggregator',
              Icons.storefront_rounded,
            ),
          ],
        ),
        if (_channelScope.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Select at least one channel *',
              style: GoogleFonts.inter(
                color: colorScheme.error,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        if (_channelScope.contains('talabat') && widget.docId != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.orange,
              side: const BorderSide(color: Colors.orange),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
            icon: _isPushingToTalabat
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.orange,
                    ),
                  )
                : const Icon(Icons.cloud_upload_outlined, size: 18),
            label: Text(
              _selectedBranchIds.length > 1
                  ? 'Push to Talabat (${_selectedBranchIds.length} branches)'
                  : 'Push Promotion to Talabat API',
            ),
            onPressed: _isPushingToTalabat ? null : _pushPromotionToTalabat,
          ),
        ],
        if ((_channelScope.contains('keeta') ||
                _channelScope.contains('snoonu')) &&
            widget.docId != null) ...[
          const SizedBox(height: 8),
          Text(
            'Note: Keeta and Snoonu promo discounts apply to matching orders ingested via partner channels.',
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).hintColor,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildChannelChip(String channelKey, String label, IconData icon) {
    final colorScheme = Theme.of(context).colorScheme;
    final isSelected = _channelScope.contains(channelKey);
    return FilterChip(
      selected: isSelected,
      avatar: Icon(
        icon,
        size: 16,
        color: isSelected ? colorScheme.onPrimary : Theme.of(context).hintColor,
      ),
      label: Text(
        label,
        style: TextStyle(
          color: isSelected ? colorScheme.onPrimary : null,
          fontSize: 12,
        ),
      ),
      selectedColor: colorScheme.primary,
      checkmarkColor: colorScheme.onPrimary,
      onSelected: (selected) {
        setState(() {
          if (selected) {
            if (!_channelScope.contains(channelKey)) {
              _channelScope.add(channelKey);
            }
          } else {
            _channelScope.remove(channelKey);
          }
        });
      },
    );
  }

  Future<void> _pushPromotionToTalabat() async {
    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one branch first')),
      );
      return;
    }
    setState(() => _isPushingToTalabat = true);
    final service = AggregatorControlsService();
    final lines = <String>[];
    int succeeded = 0;
    try {
      for (final branchId in _selectedBranchIds) {
        final branchName = _allBranches[branchId] ?? branchId;
        try {
          final result = await service.pushCoupon(
            couponId: widget.docId!,
            branchId: branchId,
            aggregatorId: 'talabat',
          );
          if (result['success'] == true) {
            succeeded++;
            lines.add('✓ $branchName: Pushed');
          } else {
            lines.add(
              '⚠ $branchName: ${result['error'] ?? 'Check diagnostics'}',
            );
          }
        } catch (e) {
          lines.add('✗ $branchName: Failed');
        }
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            'Talabat Push ($succeeded/${_selectedBranchIds.length} succeeded)',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: lines
                .map(
                  (line) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(line),
                  ),
                )
                .toList(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _isPushingToTalabat = false);
    }
  }

  Map<String, dynamic> _formData({
    required bool newCoupon,
    required String actor,
    String? code,
  }) {
    final data = <String, dynamic>{
      'title': _titleEnCtrl.text.trim(),
      'title_ar': _titleArCtrl.text.trim(),
      'description': _descEnCtrl.text.trim(),
      'description_ar': _descArCtrl.text.trim(),
      'type': _discountType,
      'value': double.parse(_valueCtrl.text.trim()),
      'min_subtotal': double.tryParse(_minSubtotalCtrl.text.trim()) ?? 0.0,
      'max_discount': double.tryParse(_maxDiscountCtrl.text.trim()) ?? 0.0,
      'maxUses': int.tryParse(_maxUsesCtrl.text.trim()) ?? 0,
      'maxUsesPerUser': int.tryParse(_maxUsesPerUserCtrl.text.trim()) ?? 0,
      'valid_from': Timestamp.fromDate(_validFrom!),
      'valid_until': Timestamp.fromDate(_validUntil!),
      'active': _isActive,
      'branchIds': _selectedBranchIds,
      'channelScope': _channelScope,
      'updated_at': FieldValue.serverTimestamp(),
      'updated_by': actor,
    };
    if (newCoupon) {
      data['code'] = (code ?? _codeCtrl.text.trim().toUpperCase());
      data['usageCount'] = 0;
      data['created_at'] = FieldValue.serverTimestamp();
      data['created_by'] = actor;
    }
    return data;
  }
}

class _CouponExistsException implements Exception {
  final String code;
  const _CouponExistsException(this.code);
}
