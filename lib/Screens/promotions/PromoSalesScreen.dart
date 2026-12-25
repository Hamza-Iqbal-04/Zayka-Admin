import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../../Models/promo_models.dart';
import '../../Widgets/AccessDeniedWidget.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/BranchSelectorDialog.dart';
import '../../Widgets/Permissions.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../../main.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../large/promotions_screen_large.dart';

const FeatureAccessRequirement _kPromoSalesFeature = FeatureAccessRequirement(
  label: 'Promo Sales',
  anyOf: [FeatureKey('promotions', 'promo_sales')],
);

bool _canManagePromoSales(UserScopeService scope) =>
    scope.can(Permissions.canManagePromotions) ||
    scope.can(Permissions.canManageCoupons);

String _promoActor(UserScopeService scope) {
  if (scope.userIdentifier.trim().isNotEmpty) {
    return scope.userIdentifier.trim();
  }
  if (scope.userEmail.trim().isNotEmpty) return scope.userEmail.trim();
  if (scope.displayName.trim().isNotEmpty) return scope.displayName.trim();
  return 'unknown';
}

String _formatSaleDateTime(DateTime date) {
  final qt = TimeUtils.getRestaurantTime(date);
  final day = qt.day.toString().padLeft(2, '0');
  final month = qt.month.toString().padLeft(2, '0');
  final hour = qt.hour.toString().padLeft(2, '0');
  final minute = qt.minute.toString().padLeft(2, '0');
  return '$day/$month/${qt.year} $hour:$minute';
}

bool _isValidSaleHttpUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return true;
  final uri = Uri.tryParse(trimmed);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

enum _PromoSaleStatusFilter { all, active, scheduled, expired, inactive }

class PromoSalesScreen extends StatefulWidget {
  const PromoSalesScreen({super.key});

  @override
  State<PromoSalesScreen> createState() => _PromoSalesScreenState();
}

class _PromoSalesScreenState extends State<PromoSalesScreen> {
  final CollectionReference<Map<String, dynamic>> _salesCollection =
      FirebaseFirestore.instance.collection('promoSales');
  final TextEditingController _searchCtrl = TextEditingController();

  Stream<QuerySnapshot<Map<String, dynamic>>>? _salesStream;
  String _streamKey = '';
  String _searchQuery = '';
  _PromoSaleStatusFilter _statusFilter = _PromoSaleStatusFilter.all;
  int _displayLimit = 20;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    final isSuperQuery = userScope.isSuperAdmin && effectiveBranchIds.isEmpty;
    final normalized =
        BranchQuerySnapshotHelper.normalizeBranchIds(effectiveBranchIds);
    final nextKey = '${isSuperQuery ? '1' : '0'}:${normalized.join(',')}';

    if (_salesStream == null || _streamKey != nextKey) {
      _streamKey = nextKey;
      if (!userScope.isSuperAdmin && normalized.isEmpty) {
        _salesStream = null;
      } else {
        _salesStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: _salesCollection,
          branchIds: normalized,
          isSuperAdmin: isSuperQuery,
          sort: _salePriorityDesc,
          operation: 'PromoSalesScreen.promoSales',
        );
      }
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  _PromoSaleStatusFilter _resolveStatus(PromoSaleModel sale, DateTime now) {
    if (!sale.isActive) return _PromoSaleStatusFilter.inactive;
    if (sale.endDate.isBefore(now)) return _PromoSaleStatusFilter.expired;
    if (sale.startDate.isAfter(now)) return _PromoSaleStatusFilter.scheduled;
    return _PromoSaleStatusFilter.active;
  }

  void _ensureBranchNamesLoaded(List<PromoSaleModel> sales) {
    final ids = <String>{};
    for (final s in sales) {
      ids.addAll(s.branchIds);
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
      return const PromotionsScreenLarge(initialCategory: 'sales');
    }

    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final colors = context.appColors;

    if (!_kPromoSalesFeature.allows(features,
        isDevAdmin: userScope.isDevAdmin)) {
      return QoreMobileScaffold(
        appBar: AppBar(title: const Text('Promo Sales')),
        child: const QoreMobileAsyncState(
          title: 'Promo sales disabled',
          message: 'This feature is not enabled for your organization.',
          icon: Icons.block_rounded,
        ),
      );
    }

    if (!_canManagePromoSales(userScope)) {
      return Scaffold(
        appBar: AppBar(title: const Text('Promo Sales')),
        body: const AccessDeniedWidget(
          permission: Permissions.canManagePromotions,
        ),
      );
    }

    final canManage = _canManagePromoSales(userScope);
    final stream = _salesStream;

    return QoreMobileScaffold(
      appBar: AppBar(
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: colors.surface,
        foregroundColor: colors.textPrimary,
        title: const Text(
          'Promo Sales',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          if (canManage)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: IconButton.filledTonal(
                icon: const Icon(Icons.add_rounded),
                tooltip: 'Add promo sale',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const PromoSaleAddEditScreen(),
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
                        debugPrint('PromoSales stream error: ${snapshot.error}');
                        return const QoreMobileAsyncState(
                          title: 'Could not load promo sales',
                          message:
                              'Please refresh and try again. If this persists, contact an admin.',
                          icon: Icons.error_outline_rounded,
                        );
                      }
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const QoreMobileAsyncState(
                          title: 'Loading promo sales',
                          message: 'Preparing active sales campaigns.',
                          isLoading: true,
                        );
                      }

                      final rawDocs = snapshot.data?.docs ?? const [];
                      final sales = <PromoSaleModel>[];
                      for (final doc in rawDocs) {
                        final data = doc.data();
                        if (data['archived'] == true) continue;
                        sales.add(PromoSaleModel.fromMap(data, doc.id));
                      }
                      _ensureBranchNamesLoaded(sales);

                      final now = TimeUtils.nowQatar();
                      final q = _searchQuery.trim().toLowerCase();
                      final filtered = sales.where((s) {
                        if (_statusFilter != _PromoSaleStatusFilter.all &&
                            _resolveStatus(s, now) != _statusFilter) {
                          return false;
                        }
                        if (q.isNotEmpty) {
                          final hay = [
                            s.name,
                            s.nameAr ?? '',
                            s.description,
                          ].join(' ').toLowerCase();
                          if (!hay.contains(q)) return false;
                        }
                        return true;
                      }).toList();

                      if (filtered.isEmpty) {
                        return QoreMobileAsyncState(
                          title: sales.isEmpty
                              ? 'No promo sales found'
                              : 'No matching promo sales',
                          message: sales.isEmpty
                              ? 'Create your first timed sale or discount campaign.'
                              : 'Try adjusting your search or status filter.',
                          icon: Icons.campaign_outlined,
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
                                  final sale = visible[index];
                                  return _PromoSaleCard(
                                    sale: sale,
                                    status: _resolveStatus(sale, now),
                                    salesCollection: _salesCollection,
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
                          final sale = visible[index];
                          return _PromoSaleCard(
                            sale: sale,
                            status: _resolveStatus(sale, now),
                            salesCollection: _salesCollection,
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
              hintText: 'Search promo sales...',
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
              children: _PromoSaleStatusFilter.values.map((status) {
                final label = switch (status) {
                  _PromoSaleStatusFilter.all => 'All',
                  _PromoSaleStatusFilter.active => 'Active',
                  _PromoSaleStatusFilter.scheduled => 'Scheduled',
                  _PromoSaleStatusFilter.expired => 'Expired',
                  _PromoSaleStatusFilter.inactive => 'Inactive',
                };
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FilterChip(
                    label: Text(label),
                    selected: _statusFilter == status,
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

int _salePriorityDesc(
  QueryDocumentSnapshot<Map<String, dynamic>> a,
  QueryDocumentSnapshot<Map<String, dynamic>> b,
) {
  final aPriority = (a.data()['priority'] as num?)?.toInt() ?? 0;
  final bPriority = (b.data()['priority'] as num?)?.toInt() ?? 0;
  final byPriority = bPriority.compareTo(aPriority);
  if (byPriority != 0) return byPriority;
  return (a.data()['name']?.toString() ?? '')
      .compareTo(b.data()['name']?.toString() ?? '');
}

class _PromoSaleCard extends StatefulWidget {
  final PromoSaleModel sale;
  final _PromoSaleStatusFilter status;
  final CollectionReference<Map<String, dynamic>> salesCollection;
  final bool canManage;
  final bool isGrid;

  const _PromoSaleCard({
    required this.sale,
    required this.status,
    required this.salesCollection,
    required this.canManage,
    required this.isGrid,
  });

  @override
  State<_PromoSaleCard> createState() => _PromoSaleCardState();
}

class _PromoSaleCardState extends State<_PromoSaleCard> {
  bool _busy = false;

  Future<void> _toggleActive(bool next) async {
    if (_busy || !widget.canManage) return;
    setState(() => _busy = true);
    try {
      final scope = context.read<UserScopeService>();
      await widget.salesCollection.doc(widget.sale.saleId).update({
        'isActive': next,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': _promoActor(scope),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            next ? 'Promo sale activated.' : 'Promo sale deactivated.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Failed to update promo sale status. Please try again.'),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmArchive() async {
    if (_busy || !widget.canManage) return;
    final colorScheme = Theme.of(context).colorScheme;
    final res = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Archive Promo Sale?'),
        content: const Text(
          'This sale will be deactivated and removed from active lists. Historical order records are preserved.',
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
            ),
            child: const Text('Archive'),
          ),
        ],
      ),
    );

    if (res != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final scope = context.read<UserScopeService>();
      await widget.salesCollection.doc(widget.sale.saleId).update({
        'isActive': false,
        'archived': true,
        'archivedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': _promoActor(scope),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Promo sale archived. Historical order records are preserved.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Failed to archive promo sale. Please try again.'),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sale = widget.sale;
    final branchFilter = context.watch<BranchFilterService>();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textColor = theme.textTheme.bodyLarge?.color ?? colorScheme.onSurface;
    final mutedColor =
        theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.72) ??
            theme.hintColor;

    final (statusLabel, statusColor, statusIcon) = switch (widget.status) {
      _PromoSaleStatusFilter.active => (
          'ACTIVE',
          Colors.green,
          Icons.check_circle,
        ),
      _PromoSaleStatusFilter.scheduled => (
          'SCHEDULED',
          Colors.blue,
          Icons.schedule_rounded,
        ),
      _PromoSaleStatusFilter.expired => (
          'EXPIRED',
          Colors.orange,
          Icons.history_rounded,
        ),
      _PromoSaleStatusFilter.inactive || _PromoSaleStatusFilter.all => (
          'INACTIVE',
          colorScheme.error,
          Icons.cancel,
        ),
    };

    final branchesText = sale.branchIds.isNotEmpty
        ? sale.branchIds.map(branchFilter.getBranchName).join(', ')
        : 'No branches';

    return Container(
      margin: widget.isGrid ? EdgeInsets.zero : const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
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
                if (widget.canManage)
                  Transform.scale(
                    scale: 0.8,
                    child: Switch(
                      value: sale.isActive,
                      onChanged: _busy ? null : _toggleActive,
                    ),
                  ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Priority: ${sale.priority}',
                    style: const TextStyle(
                      color: Colors.orange,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              sale.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 17,
                color: textColor,
              ),
            ),
            if (sale.nameAr != null && sale.nameAr!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                sale.nameAr!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.rtl,
                style: TextStyle(
                  fontWeight: FontWeight.w500,
                  fontSize: 14,
                  color: mutedColor,
                ),
              ),
            ],
            const SizedBox(height: 4),
            Text(
              'Scope: ${sale.targetType.toUpperCase()}${sale.minOrderValue != null && sale.minOrderValue! > 0 ? ' • Min QAR ${sale.minOrderValue!.toStringAsFixed(0)}' : ''}',
              style: TextStyle(fontSize: 12.5, color: mutedColor),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 5,
              runSpacing: 4,
              children:
                  sale.channelScope.map(_buildChannelBadge).toList(),
            ),
            const SizedBox(height: 10),
            Divider(height: 1, color: theme.dividerColor),
            const SizedBox(height: 10),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    sale.discountType == 'percentage'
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
                        'Discount',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: mutedColor,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        sale.discountType == 'percentage'
                            ? '${sale.discountValue}% off'
                            : 'QAR ${sale.discountValue} off',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 19,
                          color: textColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${_formatSaleDateTime(sale.startDate)} → ${_formatSaleDateTime(sale.endDate)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: mutedColor),
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.location_on_outlined, size: 14, color: mutedColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      branchesText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: mutedColor),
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
                    child: OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (context) => PromoSaleAddEditScreen(
                                    docId: sale.saleId,
                                    saleModel: sale,
                                  ),
                                ),
                              );
                            },
                      icon: const Icon(Icons.edit_outlined, size: 16),
                      label: const Text('Edit'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colorScheme.primary,
                        side: BorderSide(color: colorScheme.primary),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _busy ? null : _confirmArchive,
                      icon: const Icon(Icons.archive_outlined, size: 16),
                      label: const Text('Archive'),
                      style: FilledButton.styleFrom(
                        backgroundColor: colorScheme.errorContainer,
                        foregroundColor: colorScheme.onErrorContainer,
                        elevation: 0,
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
      ),
    );
  }

  Widget _buildChannelBadge(String channel) {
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

// --------------------------------------------------------------------------
// ADD / EDIT SCREEN
// --------------------------------------------------------------------------

class PromoSaleAddEditScreen extends StatefulWidget {
  final String? docId;
  final PromoSaleModel? saleModel;

  const PromoSaleAddEditScreen({super.key, this.docId, this.saleModel});

  @override
  State<PromoSaleAddEditScreen> createState() => _PromoSaleAddEditScreenState();
}

class _PromoSaleAddEditScreenState extends State<PromoSaleAddEditScreen> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _nameCtrl;
  late TextEditingController _nameArCtrl;
  late TextEditingController _descCtrl;
  late TextEditingController _descArCtrl;
  late TextEditingController _discountValueCtrl;
  late TextEditingController _priorityCtrl;
  late TextEditingController _maxDiscountCapCtrl;
  late TextEditingController _minOrderValueCtrl;
  late TextEditingController _imageUrlCtrl;

  bool _isActive = true;
  bool _stackableWithCoupons = false;
  late DateTime _startDate;
  late DateTime _endDate;

  String _discountType = 'percentage';
  String _targetType = 'all';

  List<String> _selectedItemIds = [];
  List<String> _selectedCategoryIds = [];
  List<String> _selectedBranchIds = [];
  List<String> _channelScope = ['direct_web', 'pos'];

  bool _isLoading = false;

  Map<String, String> _menuCategoriesCache = {};
  Map<String, Map<String, dynamic>> _menuItemsCache = {};

  @override
  void initState() {
    super.initState();
    final now = TimeUtils.nowQatar();
    final sale = widget.saleModel;

    _nameCtrl = TextEditingController(text: sale?.name ?? '');
    _nameArCtrl = TextEditingController(text: sale?.nameAr ?? '');
    _descCtrl = TextEditingController(text: sale?.description ?? '');
    _descArCtrl = TextEditingController(text: sale?.descriptionAr ?? '');
    _discountValueCtrl = TextEditingController(
      text: sale != null ? sale.discountValue.toString() : '',
    );
    _priorityCtrl = TextEditingController(
      text: sale?.priority.toString() ?? '0',
    );
    _maxDiscountCapCtrl = TextEditingController(
      text: sale?.maxDiscountCap?.toString() ?? '',
    );
    _minOrderValueCtrl = TextEditingController(
      text: sale?.minOrderValue?.toString() ?? '',
    );
    _imageUrlCtrl = TextEditingController(text: sale?.imageUrl ?? '');

    _isActive = sale?.isActive ?? true;
    _stackableWithCoupons = sale?.stackableWithCoupons ?? false;

    if (sale != null) {
      _startDate = TimeUtils.getRestaurantTime(sale.startDate);
      _endDate = TimeUtils.getRestaurantTime(sale.endDate);
      _discountType = sale.discountType;
      _targetType = sale.targetType;
      if (sale.targetItemIds != null) {
        _selectedItemIds = List<String>.from(sale.targetItemIds!);
      }
      if (sale.targetCategoryIds != null) {
        _selectedCategoryIds = List<String>.from(sale.targetCategoryIds!);
      }
      _selectedBranchIds = List<String>.from(sale.branchIds);
      _channelScope = sale.channelScope.isNotEmpty
          ? List<String>.from(sale.channelScope)
          : ['direct_web', 'pos'];
    } else {
      _startDate = now;
      _endDate = now.add(const Duration(days: 7));
    }

    _imageUrlCtrl.addListener(() {
      if (mounted) setState(() {});
    });

    _fetchLookups();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _nameArCtrl.dispose();
    _descCtrl.dispose();
    _descArCtrl.dispose();
    _discountValueCtrl.dispose();
    _priorityCtrl.dispose();
    _maxDiscountCapCtrl.dispose();
    _minOrderValueCtrl.dispose();
    _imageUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchLookups() async {
    setState(() => _isLoading = true);
    try {
      final db = FirebaseFirestore.instance;
      final catSnap = await db.collection('menu_categories').get();
      final Map<String, String> cats = {};
      for (final doc in catSnap.docs) {
        final d = doc.data();
        final nameEn = (d['name'] ?? doc.id).toString();
        final nameAr = (d['name_ar'] ?? d['nameAr'] ?? '').toString();
        cats[doc.id] = nameAr.isNotEmpty ? '$nameEn / $nameAr' : nameEn;
      }

      final itemSnap = await db.collection('menu_items').get();
      final Map<String, Map<String, dynamic>> items = {};
      for (final doc in itemSnap.docs) {
        items[doc.id] = doc.data();
      }

      if (!mounted) return;
      setState(() {
        _menuCategoriesCache = cats;
        _menuItemsCache = items;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Error fetching lookups: $e');
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('Failed to load categories and items. Please try again.'),
        ),
      );
    }
  }

  Future<void> _saveSale() async {
    if (_isLoading) return;
    if (!_formKey.currentState!.validate()) return;

    final userScope = context.read<UserScopeService>();
    if (!_canManagePromoSales(userScope)) return;

    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one branch.')),
      );
      return;
    }

    if (_channelScope.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please select at least one channel (Web, POS, Kiosk, or Aggregator).',
          ),
        ),
      );
      return;
    }

    if (_targetType == 'category' && _selectedCategoryIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least 1 category.')),
      );
      return;
    }
    if (_targetType == 'specific_items' && _selectedItemIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least 1 item.')),
      );
      return;
    }

    if (!_endDate.isAfter(_startDate)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('End Date must be after Start Date.')),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      final col = FirebaseFirestore.instance.collection('promoSales');
      final isEdit = widget.docId != null;
      final docRef = isEdit ? col.doc(widget.docId!) : col.doc();
      final actor = _promoActor(userScope);
      final discountValue =
          double.tryParse(_discountValueCtrl.text.trim()) ?? 0.0;
      final minOrderRaw = _minOrderValueCtrl.text.trim();
      final minOrderValue =
          minOrderRaw.isEmpty ? null : double.tryParse(minOrderRaw);
      final maxCapRaw = _maxDiscountCapCtrl.text.trim();
      final maxDiscountCap =
          maxCapRaw.isEmpty ? null : double.tryParse(maxCapRaw);
      final priority = int.tryParse(_priorityCtrl.text.trim()) ?? 0;

      final payload = <String, dynamic>{
        'name': _nameCtrl.text.trim(),
        'nameAr':
            _nameArCtrl.text.trim().isEmpty ? null : _nameArCtrl.text.trim(),
        'description': _descCtrl.text.trim(),
        'descriptionAr':
            _descArCtrl.text.trim().isEmpty ? null : _descArCtrl.text.trim(),
        'imageUrl': _imageUrlCtrl.text.trim(),
        'discountType': _discountType,
        'discountValue': discountValue,
        'targetType': _targetType,
        'targetItemIds':
            _targetType == 'specific_items' ? _selectedItemIds : null,
        'targetCategoryIds':
            _targetType == 'category' ? _selectedCategoryIds : null,
        'startDate': Timestamp.fromDate(_startDate),
        'endDate': Timestamp.fromDate(_endDate),
        'isActive': _isActive,
        'stackableWithCoupons': _stackableWithCoupons,
        'minOrderValue': minOrderValue,
        'maxDiscountCap':
            _discountType == 'percentage' ? maxDiscountCap : null,
        'priority': priority,
        'branchIds': _selectedBranchIds,
        'channelScope': _channelScope,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': actor,
      };

      if (isEdit) {
        await docRef.update(payload);
      } else {
        payload['saleId'] = docRef.id;
        payload['createdAt'] = FieldValue.serverTimestamp();
        payload['createdBy'] = actor;
        await docRef.set(payload);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isEdit
                ? 'Promo sale updated successfully'
                : 'Promo sale created successfully',
          ),
        ),
      );
      Navigator.pop(context);
    } catch (e) {
      debugPrint('Error saving promo sale: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to save promo sale. Please try again.'),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showMultiSelectDialog({
    required String title,
    required Map<String, String> lookupMap,
    required List<String> currentSelected,
    required ValueChanged<List<String>> onApply,
  }) {
    final tempSelected = Set<String>.from(currentSelected);
    String search = '';

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (modalContext) {
        final theme = Theme.of(modalContext);
        final colorScheme = theme.colorScheme;
        return StatefulBuilder(
          builder: (context, setModalState) {
            final q = search.trim().toLowerCase();
            final entries = lookupMap.entries
                .where(
                    (e) => q.isEmpty || e.value.toLowerCase().contains(q))
                .toList()
              ..sort((a, b) => a.value.compareTo(b.value));

            return Container(
              height: MediaQuery.of(context).size.height * 0.82,
              decoration: BoxDecoration(
                color: colorScheme.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '$title (${tempSelected.length})',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: theme.textTheme.bodyLarge?.color,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(modalContext),
                          child: const Text('Cancel'),
                        ),
                        const SizedBox(width: 4),
                        FilledButton(
                          onPressed: () {
                            onApply(tempSelected.toList());
                            Navigator.pop(modalContext);
                          },
                          child: const Text('Done'),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      onChanged: (val) => setModalState(() => search = val),
                      decoration: InputDecoration(
                        hintText: 'Search...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  Expanded(
                    child: entries.isEmpty
                        ? Center(
                            child: Text(
                              'No options found.',
                              style: TextStyle(color: theme.hintColor),
                            ),
                          )
                        : ListView.builder(
                            itemCount: entries.length,
                            itemBuilder: (context, index) {
                              final entry = entries[index];
                              final isSelected =
                                  tempSelected.contains(entry.key);
                              return CheckboxListTile(
                                title: Text(entry.value),
                                value: isSelected,
                                onChanged: (bool? val) {
                                  setModalState(() {
                                    if (val == true) {
                                      tempSelected.add(entry.key);
                                    } else {
                                      tempSelected.remove(entry.key);
                                    }
                                  });
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _selectDateTime(BuildContext context, bool isStart) async {
    final initial =
        TimeUtils.getRestaurantTime(isStart ? _startDate : _endDate);
    final DateTime? pickedDate = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (pickedDate == null || !context.mounted) return;

    final TimeOfDay? pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initial.hour, minute: initial.minute),
    );
    if (pickedTime == null || !mounted) return;

    setState(() {
      final newDateTime = TimeUtils.restaurantDateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        pickedTime.hour,
        pickedTime.minute,
      );
      if (isStart) {
        _startDate = newDateTime;
      } else {
        _endDate = newDateTime;
      }
    });
  }

  Widget _buildDateTimePickerField(String label, DateTime value, bool isStart) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return InkWell(
      onTap: () => _selectDateTime(context, isStart),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                color: theme.hintColor,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  isStart ? Icons.calendar_today : Icons.event,
                  size: 16,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  _formatSaleDateTime(value),
                  style: TextStyle(
                    color: theme.textTheme.bodyLarge?.color,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14, top: 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: GoogleFonts.outfit(
              fontSize: 17,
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
    TextInputType keyboardType = TextInputType.text,
    TextDirection? textDirection,
    String? Function(String?)? validator,
  }) {
    final theme = Theme.of(context);
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      textDirection: textDirection,
      style: GoogleFonts.inter(
        fontSize: 14,
        color: theme.textTheme.bodyLarge?.color,
      ),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null ? Icon(icon, size: 20) : null,
        filled: true,
        fillColor: theme.colorScheme.surface,
        labelStyle: GoogleFonts.inter(fontSize: 14, color: theme.hintColor),
        hintStyle: GoogleFonts.inter(fontSize: 14, color: theme.hintColor),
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
          borderSide: BorderSide(color: theme.colorScheme.primary, width: 2),
        ),
      ),
      validator: validator,
    );
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isEdit = widget.docId != null;

    if (!_kPromoSalesFeature.allows(features,
        isDevAdmin: userScope.isDevAdmin)) {
      return Scaffold(
        appBar: AppBar(
          title: Text(isEdit ? 'Edit Promo Sale' : 'Create Promo Sale'),
        ),
        body: const QoreMobileAsyncState(
          title: 'Promo sales disabled',
          message: 'This feature is not enabled for your organization.',
          icon: Icons.block_rounded,
        ),
      );
    }

    if (!_canManagePromoSales(userScope)) {
      return Scaffold(
        appBar: AppBar(
          title: Text(isEdit ? 'Edit Promo Sale' : 'Create Promo Sale'),
        ),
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
          isEdit ? 'Edit Promo Sale' : 'Create Promo Sale',
          style: GoogleFonts.outfit(
            color: theme.textTheme.bodyLarge?.color,
            fontWeight: FontWeight.bold,
          ),
        ),
        iconTheme: IconThemeData(color: theme.textTheme.bodyLarge?.color),
        actions: [
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.all(16.0),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
        ],
      ),
      body: _isLoading && _menuCategoriesCache.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 950;

                Widget buildMainContent() {
                  final previewUrl = _imageUrlCtrl.text.trim();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _sectionHeader('Basic Info', Icons.info_outline),
                      _buildTextInput(
                        controller: _nameCtrl,
                        label: 'Sale Name (English)',
                        hint: 'e.g. Eid Mega Sale',
                        icon: Icons.title,
                        validator: (v) => (v ?? '').trim().isEmpty
                            ? 'Sale name is required'
                            : null,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _nameArCtrl,
                        label: 'Sale Name (Arabic)',
                        hint: 'اسم العرض',
                        icon: Icons.translate,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _descCtrl,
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
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _imageUrlCtrl,
                        label: 'Banner Image URL (Optional)',
                        hint: 'https://...',
                        icon: Icons.image_outlined,
                        validator: (v) => _isValidSaleHttpUrl(v ?? '')
                            ? null
                            : 'Enter a valid http/https URL',
                      ),
                      if (previewUrl.isNotEmpty &&
                          _isValidSaleHttpUrl(previewUrl)) ...[
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.network(
                            previewUrl,
                            width: 220,
                            height: 100,
                            fit: BoxFit.cover,
                            loadingBuilder: (context, child, progress) {
                              if (progress == null) return child;
                              return Container(
                                width: 220,
                                height: 100,
                                color: colorScheme.surfaceContainerHighest,
                                child: const Center(
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              );
                            },
                            errorBuilder: (_, __, ___) => Container(
                              width: 220,
                              height: 100,
                              color: colorScheme.surfaceContainerHighest,
                              child: Icon(
                                Icons.broken_image_outlined,
                                color: colorScheme.outline,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 28),
                      _sectionHeader('Discount Scope', Icons.ads_click),
                      DropdownButtonFormField<String>(
                        value: _targetType,
                        dropdownColor: colorScheme.surface,
                        style: GoogleFonts.inter(
                          color: theme.textTheme.bodyLarge?.color,
                          fontSize: 14,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Apply Discount To',
                          filled: true,
                          fillColor: colorScheme.surface,
                          labelStyle: TextStyle(color: theme.hintColor),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: theme.dividerColor),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: theme.dividerColor),
                          ),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'all',
                            child: Text('Entire Store'),
                          ),
                          DropdownMenuItem(
                            value: 'category',
                            child: Text('Specific Categories'),
                          ),
                          DropdownMenuItem(
                            value: 'specific_items',
                            child: Text('Specific Menu Items'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _targetType = v);
                        },
                      ),
                      const SizedBox(height: 16),
                      if (_targetType == 'category')
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () => _showMultiSelectDialog(
                              title: 'Select Categories',
                              lookupMap: _menuCategoriesCache,
                              currentSelected: _selectedCategoryIds,
                              onApply: (next) =>
                                  setState(() => _selectedCategoryIds = next),
                            ),
                            icon: const Icon(Icons.list),
                            label: Text(
                              'Select Categories (${_selectedCategoryIds.length} chosen)',
                              style: GoogleFonts.inter(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        )
                      else if (_targetType == 'specific_items')
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () {
                              final itemLookup = <String, String>{};
                              _menuItemsCache.forEach(
                                (k, v) => itemLookup[k] =
                                    (v['name'] ?? k).toString(),
                              );
                              _showMultiSelectDialog(
                                title: 'Select Items',
                                lookupMap: itemLookup,
                                currentSelected: _selectedItemIds,
                                onApply: (next) =>
                                    setState(() => _selectedItemIds = next),
                              );
                            },
                            icon: const Icon(Icons.fastfood),
                            label: Text(
                              'Select Items (${_selectedItemIds.length} chosen)',
                              style: GoogleFonts.inter(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      if (!isWide) ...[
                        const SizedBox(height: 28),
                        _buildPromoSidebar(userScope),
                      ],
                    ],
                  );
                }

                if (isWide) {
                  final compactRow = constraints.maxWidth < 1100;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: EdgeInsets.all(compactRow ? 18 : 32),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 800),
                              child: Form(
                                key: _formKey,
                                child: buildMainContent(),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Container(
                        width: compactRow ? 330 : 380,
                        height: double.infinity,
                        decoration: BoxDecoration(
                          color: colorScheme.surface,
                          border: Border(
                            left: BorderSide(color: theme.dividerColor),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.02),
                              blurRadius: 10,
                              offset: const Offset(-4, 0),
                            ),
                          ],
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: _buildPromoSidebar(userScope),
                        ),
                      ),
                    ],
                  );
                }

                return SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 850),
                      child: Form(key: _formKey, child: buildMainContent()),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildPromoSidebar(UserScopeService userScope) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final branchFilter = context.watch<BranchFilterService>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          elevation: 0,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: theme.dividerColor),
          ),
          child: SwitchListTile(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: Text(
              'Sale Active',
              style: GoogleFonts.inter(
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            subtitle: Text(
              'Visible in app',
              style: GoogleFonts.inter(fontSize: 12, color: theme.hintColor),
            ),
            value: _isActive,
            onChanged: (v) => setState(() => _isActive = v),
            secondary: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: _isActive
                    ? Colors.green.withValues(alpha: 0.12)
                    : colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                _isActive ? Icons.check_circle : Icons.cancel,
                color: _isActive ? Colors.green : colorScheme.error,
                size: 20,
              ),
            ),
            activeColor: colorScheme.primary,
          ),
        ),
        const SizedBox(height: 20),
        _sectionHeader('Channel Scope', Icons.hub_outlined),
        Text(
          'Select which sales channels apply this discount:',
          style: TextStyle(fontSize: 12, color: theme.hintColor),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _buildChannelFilterChip(
              'direct_web',
              'Web & App',
              Icons.language_rounded,
              Colors.blue,
            ),
            _buildChannelFilterChip(
              'pos',
              'POS In-Store',
              Icons.point_of_sale_rounded,
              Colors.purple,
            ),
            _buildChannelFilterChip(
              'kiosk',
              'Kiosk',
              Icons.touch_app_rounded,
              Colors.indigo,
            ),
            _buildChannelFilterChip(
              'talabat',
              'Talabat',
              Icons.delivery_dining_rounded,
              Colors.orange,
            ),
            _buildChannelFilterChip(
              'keeta',
              'Keeta',
              Icons.shopping_bag_outlined,
              Colors.amber.shade800,
            ),
            _buildChannelFilterChip(
              'snoonu',
              'Snoonu',
              Icons.storefront_rounded,
              Colors.red,
            ),
          ],
        ),
        if (_channelScope.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: Text(
              'At least 1 channel required *',
              style: GoogleFonts.inter(
                color: colorScheme.error,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        const SizedBox(height: 20),
        _sectionHeader('Branch Availability', Icons.business_outlined),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Applicable Branches',
              style: GoogleFonts.outfit(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            TextButton(
              onPressed: () async {
                final branches = await showDialog<List<String>>(
                  context: context,
                  builder: (context) => BranchSelectorDialog(
                    initialSelectedBranchIds: _selectedBranchIds,
                    allowedBranchIds:
                        userScope.isSuperAdmin ? null : userScope.branchIds,
                    isMultiSelect: true,
                  ),
                );
                if (branches != null && mounted) {
                  setState(() => _selectedBranchIds = branches);
                  context
                      .read<BranchFilterService>()
                      .loadBranchNames(branches);
                }
              },
              child: const Text('Select'),
            ),
          ],
        ),
        if (_selectedBranchIds.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              'Selection Required *',
              style: GoogleFonts.inter(
                color: colorScheme.error,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: _selectedBranchIds
                  .map(
                    (id) => Chip(
                      backgroundColor: colorScheme.surface,
                      side: BorderSide(color: theme.dividerColor),
                      label: Text(
                        branchFilter.getBranchName(id),
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.textTheme.bodyMedium?.color,
                        ),
                      ),
                      onDeleted: () =>
                          setState(() => _selectedBranchIds.remove(id)),
                    ),
                  )
                  .toList(),
            ),
          ),
        const SizedBox(height: 12),
        _sectionHeader('Discount Configuration', Icons.percent),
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
            labelStyle: TextStyle(color: theme.hintColor),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: theme.dividerColor),
            ),
            enabledBorder: OutlineInputBorder(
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
          controller: _discountValueCtrl,
          label: _discountType == 'percentage'
              ? 'Discount (%)'
              : 'Discount (QAR)',
          icon: Icons.sell_outlined,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) {
            final text = (v ?? '').trim();
            if (text.isEmpty) return 'Discount value is required';
            final val = double.tryParse(text);
            if (val == null || !val.isFinite || val <= 0) {
              return 'Enter a valid positive number';
            }
            if (_discountType == 'percentage' && val > 100) {
              return 'Percentage cannot exceed 100';
            }
            return null;
          },
        ),
        const SizedBox(height: 12),
        _buildTextInput(
          controller: _minOrderValueCtrl,
          label: 'Min Order Value (QAR, Optional)',
          icon: Icons.shopping_cart_outlined,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) {
            final text = (v ?? '').trim();
            if (text.isEmpty) return null;
            final val = double.tryParse(text);
            if (val == null || !val.isFinite || val < 0) {
              return 'Must be a valid number ≥ 0';
            }
            return null;
          },
        ),
        if (_discountType == 'percentage') ...[
          const SizedBox(height: 12),
          _buildTextInput(
            controller: _maxDiscountCapCtrl,
            label: 'Max Cap (QAR, Optional)',
            icon: Icons.vertical_align_top,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            validator: (v) {
              final text = (v ?? '').trim();
              if (text.isEmpty) return null;
              final val = double.tryParse(text);
              if (val == null || !val.isFinite || val < 0) {
                return 'Must be a valid number ≥ 0';
              }
              return null;
            },
          ),
        ],
        const SizedBox(height: 20),
        _sectionHeader('Schedule', Icons.calendar_month),
        _buildDateTimePickerField('Start Date', _startDate, true),
        const SizedBox(height: 12),
        _buildDateTimePickerField('End Date', _endDate, false),
        const SizedBox(height: 20),
        _sectionHeader('Priority & Rules', Icons.settings_outlined),
        _buildTextInput(
          controller: _priorityCtrl,
          label: 'Priority (Higher first)',
          icon: Icons.priority_high,
          keyboardType: TextInputType.number,
          validator: (v) {
            final text = (v ?? '').trim();
            if (text.isEmpty) return null;
            final val = int.tryParse(text);
            if (val == null || val < 0) return 'Must be integer ≥ 0';
            return null;
          },
        ),
        const SizedBox(height: 12),
        Card(
          elevation: 0,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: theme.dividerColor),
          ),
          child: SwitchListTile(
            title: Text(
              'Stackable with Coupons',
              style: GoogleFonts.inter(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            value: _stackableWithCoupons,
            activeColor: colorScheme.primary,
            onChanged: (v) => setState(() => _stackableWithCoupons = v),
          ),
        ),
        const SizedBox(height: 28),
        SizedBox(
          width: double.infinity,
          height: 54,
          child: FilledButton(
            onPressed: _isLoading ? null : _saveSale,
            style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: _isLoading
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      color: colorScheme.onPrimary,
                      strokeWidth: 2,
                    ),
                  )
                : const Text(
                    'Save Promo Sale',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildChannelFilterChip(
    String channelKey,
    String label,
    IconData icon,
    Color activeColor,
  ) {
    final isSelected = _channelScope.contains(channelKey);
    return FilterChip(
      selected: isSelected,
      avatar: Icon(
        icon,
        size: 14,
        color: isSelected ? Colors.white : Theme.of(context).hintColor,
      ),
      label: Text(label),
      selectedColor: activeColor.withValues(alpha: 0.85),
      checkmarkColor: Colors.white,
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        color: isSelected ? Colors.white : null,
      ),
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
}
