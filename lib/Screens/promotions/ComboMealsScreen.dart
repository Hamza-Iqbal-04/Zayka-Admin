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
import '../../utils/currency_formatter.dart';
import '../../utils/responsive_helper.dart';
import '../large/promotions_screen_large.dart';

const FeatureAccessRequirement _kCombosFeature = FeatureAccessRequirement(
  label: 'Combo Deals',
  anyOf: [FeatureKey('promotions', 'combo_meals')],
);

const List<(String, String, IconData)> _kComboChannels = [
  ('pos', 'POS', Icons.point_of_sale_rounded),
  ('kiosk', 'Kiosk', Icons.touch_app_rounded),
  ('direct_web', 'Web & App', Icons.language_rounded),
  ('talabat', 'Talabat', Icons.delivery_dining_rounded),
  ('keeta', 'Keeta', Icons.shopping_bag_outlined),
  ('snoonu', 'Snoonu', Icons.storefront_rounded),
];

const List<(int, String)> _kWeekDays = [
  (1, 'Mon'),
  (2, 'Tue'),
  (3, 'Wed'),
  (4, 'Thu'),
  (5, 'Fri'),
  (6, 'Sat'),
  (7, 'Sun'),
];

bool _canManageCombos(UserScopeService scope) =>
    scope.can(Permissions.canManagePromotions) ||
    scope.can(Permissions.canManageCoupons);

String _comboActor(UserScopeService scope) {
  if (scope.userIdentifier.trim().isNotEmpty) {
    return scope.userIdentifier.trim();
  }
  if (scope.userEmail.trim().isNotEmpty) return scope.userEmail.trim();
  if (scope.displayName.trim().isNotEmpty) return scope.displayName.trim();
  return 'unknown';
}

String _formatComboDateTime(DateTime date) {
  final qt = TimeUtils.getRestaurantTime(date);
  final day = qt.day.toString().padLeft(2, '0');
  final month = qt.month.toString().padLeft(2, '0');
  final hour = qt.hour.toString().padLeft(2, '0');
  final minute = qt.minute.toString().padLeft(2, '0');
  return '$day/$month/${qt.year} $hour:$minute';
}

bool _isValidHttpUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return true;
  final uri = Uri.tryParse(trimmed);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

enum _ComboStatusFilter { all, active, scheduled, expired, inactive }

class ComboMealsScreen extends StatefulWidget {
  const ComboMealsScreen({super.key});

  @override
  State<ComboMealsScreen> createState() => _ComboMealsScreenState();
}

class _ComboMealsScreenState extends State<ComboMealsScreen> {
  final CollectionReference<Map<String, dynamic>> _comboCollection =
      FirebaseFirestore.instance.collection('combos');
  final TextEditingController _searchCtrl = TextEditingController();

  Stream<QuerySnapshot<Map<String, dynamic>>>? _comboStream;
  String _streamKey = '';
  String _searchQuery = '';
  _ComboStatusFilter _statusFilter = _ComboStatusFilter.all;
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

    if (_comboStream == null || _streamKey != nextKey) {
      _streamKey = nextKey;
      if (!userScope.isSuperAdmin && normalized.isEmpty) {
        _comboStream = null;
      } else {
        _comboStream = BranchQuerySnapshotHelper.streamByBranches(
          baseQuery: _comboCollection,
          branchIds: normalized,
          isSuperAdmin: isSuperQuery,
          sort: _comboSortAsc,
          operation: 'ComboMealsScreen.combos',
        );
      }
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  _ComboStatusFilter _resolveStatus(ComboModel combo, DateTime now) {
    if (!combo.isActive) return _ComboStatusFilter.inactive;
    if (combo.isLimitedTime) {
      if (combo.endDate != null && combo.endDate!.isBefore(now)) {
        return _ComboStatusFilter.expired;
      }
      if (combo.startDate != null && combo.startDate!.isAfter(now)) {
        return _ComboStatusFilter.scheduled;
      }
    }
    return _ComboStatusFilter.active;
  }

  void _ensureBranchNamesLoaded(List<ComboModel> combos) {
    final ids = <String>{};
    for (final c in combos) {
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
      return const PromotionsScreenLarge(initialCategory: 'combos');
    }

    final userScope = context.watch<UserScopeService>();
    final features = context.watch<AppFeatureService>();
    final colors = context.appColors;

    if (!_kCombosFeature.allows(features, isDevAdmin: userScope.isDevAdmin)) {
      return QoreMobileScaffold(
        appBar: AppBar(title: const Text('Combo Deals')),
        child: const QoreMobileAsyncState(
          title: 'Combo deals disabled',
          message: 'This feature is not enabled for your organization.',
          icon: Icons.block_rounded,
        ),
      );
    }

    if (!_canManageCombos(userScope)) {
      return Scaffold(
        appBar: AppBar(title: const Text('Combo Deals')),
        body: const AccessDeniedWidget(
          permission: Permissions.canManagePromotions,
        ),
      );
    }

    final canManage = _canManageCombos(userScope);
    final stream = _comboStream;

    return QoreMobileScaffold(
      appBar: AppBar(
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: colors.surface,
        foregroundColor: colors.textPrimary,
        title: const Text(
          'Combo Deals',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          if (canManage)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: IconButton.filledTonal(
                icon: const Icon(Icons.add_rounded),
                tooltip: 'Add combo deal',
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const ComboMealAddEditScreen(),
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
                        debugPrint('Combos stream error: ${snapshot.error}');
                        return const QoreMobileAsyncState(
                          title: 'Could not load combo deals',
                          message:
                              'Please refresh and try again. If this persists, contact an admin.',
                          icon: Icons.error_outline_rounded,
                        );
                      }
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const QoreMobileAsyncState(
                          title: 'Loading combo deals',
                          message: 'Preparing bundled offers.',
                          isLoading: true,
                        );
                      }

                      final rawDocs = snapshot.data?.docs ?? const [];
                      final combos = <ComboModel>[];
                      for (final doc in rawDocs) {
                        final data = doc.data();
                        if (data['archived'] == true) continue;
                        combos.add(ComboModel.fromMap(data, doc.id));
                      }
                      _ensureBranchNamesLoaded(combos);

                      final now = TimeUtils.nowQatar();
                      final q = _searchQuery.trim().toLowerCase();
                      final filtered = combos.where((c) {
                        if (_statusFilter != _ComboStatusFilter.all &&
                            _resolveStatus(c, now) != _statusFilter) {
                          return false;
                        }
                        if (q.isNotEmpty) {
                          final hay = [
                            c.name,
                            c.nameAr ?? '',
                            c.description,
                          ].join(' ').toLowerCase();
                          if (!hay.contains(q)) return false;
                        }
                        return true;
                      }).toList();

                      if (filtered.isEmpty) {
                        return QoreMobileAsyncState(
                          title: combos.isEmpty
                              ? 'No combo deals found'
                              : 'No matching combo deals',
                          message: combos.isEmpty
                              ? 'Create your first bundle to boost sales.'
                              : 'Try adjusting your search or status filter.',
                          icon: Icons.fastfood_outlined,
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
                                  final combo = visible[index];
                                  return _ComboCard(
                                    combo: combo,
                                    status: _resolveStatus(combo, now),
                                    comboCollection: _comboCollection,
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
                          final combo = visible[index];
                          return _ComboCard(
                            combo: combo,
                            status: _resolveStatus(combo, now),
                            comboCollection: _comboCollection,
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
              hintText: 'Search combo deals...',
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
              children: _ComboStatusFilter.values.map((status) {
                final label = switch (status) {
                  _ComboStatusFilter.all => 'All',
                  _ComboStatusFilter.active => 'Active',
                  _ComboStatusFilter.scheduled => 'Scheduled',
                  _ComboStatusFilter.expired => 'Expired',
                  _ComboStatusFilter.inactive => 'Inactive',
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

int _comboSortAsc(
  QueryDocumentSnapshot<Map<String, dynamic>> a,
  QueryDocumentSnapshot<Map<String, dynamic>> b,
) {
  final aOrder = (a.data()['sortOrder'] as num?)?.toInt() ?? 0;
  final bOrder = (b.data()['sortOrder'] as num?)?.toInt() ?? 0;
  final byOrder = aOrder.compareTo(bOrder);
  if (byOrder != 0) return byOrder;
  return (a.data()['name']?.toString() ?? '')
      .compareTo(b.data()['name']?.toString() ?? '');
}

class _ComboCard extends StatefulWidget {
  final ComboModel combo;
  final _ComboStatusFilter status;
  final CollectionReference<Map<String, dynamic>> comboCollection;
  final bool canManage;
  final bool isGrid;

  const _ComboCard({
    required this.combo,
    required this.status,
    required this.comboCollection,
    required this.canManage,
    required this.isGrid,
  });

  @override
  State<_ComboCard> createState() => _ComboCardState();
}

class _ComboCardState extends State<_ComboCard> {
  bool _busy = false;

  Future<void> _toggleActive(bool next) async {
    if (_busy || !widget.canManage) return;
    setState(() => _busy = true);
    try {
      final scope = context.read<UserScopeService>();
      await widget.comboCollection.doc(widget.combo.comboId).update({
        'isActive': next,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': _comboActor(scope),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(next ? 'Combo activated.' : 'Combo deactivated.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Failed to update combo status. Please try again.'),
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
        title: const Text('Archive Combo?'),
        content: const Text(
          'This combo will be deactivated and removed from active lists. Historical order records are preserved.',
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
      await widget.comboCollection.doc(widget.combo.comboId).update({
        'isActive': false,
        'archived': true,
        'archivedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': _comboActor(scope),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Combo archived. Historical order records are preserved.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception('Failed to archive combo. Please try again.'),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final combo = widget.combo;
    final branchFilter = context.watch<BranchFilterService>();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textColor = theme.textTheme.bodyLarge?.color ?? colorScheme.onSurface;
    final mutedColor =
        theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.72) ??
            theme.hintColor;

    final (statusLabel, statusColor, statusIcon) = switch (widget.status) {
      _ComboStatusFilter.active => (
          'ACTIVE',
          Colors.green,
          Icons.check_circle,
        ),
      _ComboStatusFilter.scheduled => (
          'SCHEDULED',
          Colors.blue,
          Icons.schedule_rounded,
        ),
      _ComboStatusFilter.expired => (
          'EXPIRED',
          Colors.orange,
          Icons.history_rounded,
        ),
      _ComboStatusFilter.inactive || _ComboStatusFilter.all => (
          'INACTIVE',
          colorScheme.error,
          Icons.cancel,
        ),
    };

    final branchesText = combo.branchIds.isNotEmpty
        ? combo.branchIds.map(branchFilter.getBranchName).join(', ')
        : 'No branches';

    final hasImage =
        combo.imageUrl != null && combo.imageUrl!.trim().isNotEmpty;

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
                      value: combo.isActive,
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
                    'Order: ${combo.sortOrder}',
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
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasImage) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: _SafeNetworkImage(
                      url: combo.imageUrl!.trim(),
                      width: 52,
                      height: 52,
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        combo.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 17,
                          color: textColor,
                        ),
                      ),
                      if (combo.nameAr != null && combo.nameAr!.isNotEmpty)
                        Text(
                          combo.nameAr!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.rtl,
                          style: TextStyle(
                            fontWeight: FontWeight.w500,
                            fontSize: 14,
                            color: mutedColor,
                          ),
                        ),
                      const SizedBox(height: 2),
                      Text(
                        '${combo.itemIds.length} items • Max ${combo.maxQuantityPerOrder}/order',
                        style: TextStyle(fontSize: 12.5, color: mutedColor),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Divider(height: 1, color: theme.dividerColor),
            const SizedBox(height: 10),
            Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Combo Price',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: colorScheme.primary.withValues(alpha: 0.78),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      CurrencyFormatter.format(combo.comboPrice),
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 19,
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'Original Value',
                      style: TextStyle(fontSize: 11.5, color: mutedColor),
                    ),
                    Text(
                      CurrencyFormatter.format(combo.originalTotalPrice),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                        color: mutedColor,
                        decoration: TextDecoration.lineThrough,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            if (combo.isLimitedTime) ...[
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: colorScheme.primaryContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.timer_outlined,
                      size: 14,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        combo.startDate != null && combo.endDate != null
                            ? '${_formatComboDateTime(combo.startDate!)} → ${_formatComboDateTime(combo.endDate!)}'
                            : 'Limited Time Offer',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
                                  builder: (context) => ComboMealAddEditScreen(
                                    docId: combo.comboId,
                                    comboModel: combo,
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
}

class _SafeNetworkImage extends StatelessWidget {
  final String url;
  final double width;
  final double height;

  const _SafeNetworkImage({
    required this.url,
    required this.width,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (url.trim().isEmpty || !_isValidHttpUrl(url)) {
      return Container(
        width: width,
        height: height,
        color: colorScheme.surfaceContainerHighest,
        child: Icon(Icons.fastfood, size: width * 0.45, color: colorScheme.outline),
      );
    }
    return Image.network(
      url,
      width: width,
      height: height,
      fit: BoxFit.cover,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return Container(
          width: width,
          height: height,
          color: colorScheme.surfaceContainerHighest,
          child: const Center(
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        );
      },
      errorBuilder: (_, __, ___) => Container(
        width: width,
        height: height,
        color: colorScheme.surfaceContainerHighest,
        child: Icon(
          Icons.broken_image_outlined,
          size: width * 0.45,
          color: colorScheme.outline,
        ),
      ),
    );
  }
}

// --------------------------------------------------------------------------
// ADD / EDIT SCREEN
// --------------------------------------------------------------------------

class ComboMealAddEditScreen extends StatefulWidget {
  final String? docId;
  final ComboModel? comboModel;

  const ComboMealAddEditScreen({super.key, this.docId, this.comboModel});

  @override
  State<ComboMealAddEditScreen> createState() => _ComboMealAddEditScreenState();
}

class _ComboMealAddEditScreenState extends State<ComboMealAddEditScreen> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _nameCtrl;
  late TextEditingController _nameArCtrl;
  late TextEditingController _descCtrl;
  late TextEditingController _descArCtrl;
  late TextEditingController _imageUrlCtrl;
  late TextEditingController _comboPriceCtrl;
  late TextEditingController _sortOrderCtrl;
  late TextEditingController _maxQtyCtrl;

  bool _isActive = true;
  bool _isLimitedTime = false;
  DateTime? _startDate;
  DateTime? _endDate;
  List<int> _availableDays = [1, 2, 3, 4, 5, 6, 7];
  int? _availableStartHour;
  int? _availableEndHour;
  Map<String, bool> _channelAvailability = {
    for (final ch in _kComboChannels) ch.$1: ch.$1 == 'direct_web' || ch.$1 == 'pos',
  };

  List<String> _selectedItemIds = [];
  List<String> _selectedBranchIds = [];
  double _calculatedOriginalPrice = 0.0;
  bool _isLoading = false;

  Map<String, Map<String, dynamic>> _menuItemsCache = {};

  @override
  void initState() {
    super.initState();
    final combo = widget.comboModel;

    _nameCtrl = TextEditingController(text: combo?.name ?? '');
    _nameArCtrl = TextEditingController(text: combo?.nameAr ?? '');
    _descCtrl = TextEditingController(text: combo?.description ?? '');
    _descArCtrl = TextEditingController(text: combo?.descriptionAr ?? '');
    _imageUrlCtrl = TextEditingController(text: combo?.imageUrl ?? '');
    _comboPriceCtrl = TextEditingController(
      text: combo != null ? combo.comboPrice.toString() : '',
    );
    _sortOrderCtrl = TextEditingController(
      text: combo?.sortOrder.toString() ?? '0',
    );
    _maxQtyCtrl = TextEditingController(
      text: combo?.maxQuantityPerOrder.toString() ?? '5',
    );

    _isActive = combo?.isActive ?? true;
    _isLimitedTime = combo?.isLimitedTime ?? false;
    _startDate = combo?.startDate;
    _endDate = combo?.endDate;
    _availableDays = combo?.availableDays != null && combo!.availableDays!.isNotEmpty
        ? List<int>.from(combo.availableDays!)
        : [1, 2, 3, 4, 5, 6, 7];
    _availableStartHour = combo?.availableStartHour;
    _availableEndHour = combo?.availableEndHour;

    if (combo?.channelAvailability != null &&
        combo!.channelAvailability!.isNotEmpty) {
      _channelAvailability = {
        for (final ch in _kComboChannels)
          ch.$1: combo.channelAvailability![ch.$1] ?? false,
      };
    } else if (combo != null && combo.channelScope.isNotEmpty) {
      _channelAvailability = {
        for (final ch in _kComboChannels)
          ch.$1: combo.channelScope.contains(ch.$1),
      };
    }

    if (combo != null) {
      _selectedItemIds = List<String>.from(combo.itemIds);
      _selectedBranchIds = List<String>.from(combo.branchIds);
    }

    _imageUrlCtrl.addListener(() {
      if (mounted) setState(() {});
    });

    _fetchMenuItems();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _nameArCtrl.dispose();
    _descCtrl.dispose();
    _descArCtrl.dispose();
    _imageUrlCtrl.dispose();
    _comboPriceCtrl.dispose();
    _sortOrderCtrl.dispose();
    _maxQtyCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchMenuItems() async {
    setState(() => _isLoading = true);
    try {
      final snap =
          await FirebaseFirestore.instance.collection('menu_items').get();
      final Map<String, Map<String, dynamic>> items = {};
      for (final doc in snap.docs) {
        items[doc.id] = doc.data();
      }
      if (!mounted) return;
      setState(() {
        _menuItemsCache = items;
        _isLoading = false;
        _recalculateOriginalPrice();
      });
    } catch (e) {
      debugPrint('Error fetching menu items: $e');
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Failed to load menu items. Please try again.'),
        ),
      );
    }
  }

  void _recalculateOriginalPrice() {
    double total = 0;
    for (final id in _selectedItemIds) {
      final data = _menuItemsCache[id];
      if (data != null) {
        final price = (data['price'] as num?)?.toDouble() ?? 0.0;
        if (price.isFinite) total += price;
      }
    }
    _calculatedOriginalPrice = total;
  }

  Future<void> _saveCombo() async {
    if (_isLoading) return;
    if (!_formKey.currentState!.validate()) return;

    final userScope = context.read<UserScopeService>();
    if (!_canManageCombos(userScope)) return;

    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one branch.')),
      );
      return;
    }

    if (_selectedItemIds.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('A combo must contain at least 2 items.')),
      );
      return;
    }

    if (_isLimitedTime) {
      if (_startDate == null || _endDate == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Please select both Start Date and End Date for limited-time combos.',
            ),
          ),
        );
        return;
      }
      if (!_endDate!.isAfter(_startDate!)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('End Date must be after Start Date.'),
          ),
        );
        return;
      }
    }

    final enabledChannels = _channelAvailability.entries
        .where((e) => e.value)
        .map((e) => e.key)
        .toList();
    if (enabledChannels.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Enable at least one sales channel for this combo.'),
        ),
      );
      return;
    }

    final price = double.tryParse(_comboPriceCtrl.text.trim()) ?? 0.0;
    if (!price.isFinite || price <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Combo price must be a valid positive number.'),
        ),
      );
      return;
    }

    if (_calculatedOriginalPrice > 0 && price >= _calculatedOriginalPrice) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('No Discount Warning'),
          content: Text(
            'The combo price (${CurrencyFormatter.format(price)}) is equal to or higher than the original total (${CurrencyFormatter.format(_calculatedOriginalPrice)}). Customers will not save money. Save anyway?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Adjust Price'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError,
              ),
              child: const Text('Save Anyway'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }

    setState(() => _isLoading = true);

    try {
      final col = FirebaseFirestore.instance.collection('combos');
      final isEdit = widget.docId != null;
      final docRef = isEdit ? col.doc(widget.docId!) : col.doc();
      final actor = _comboActor(userScope);
      final trimmedImage = _imageUrlCtrl.text.trim();
      final sortOrder = int.tryParse(_sortOrderCtrl.text.trim()) ?? 0;
      final maxQty = int.tryParse(_maxQtyCtrl.text.trim()) ?? 5;

      final payload = <String, dynamic>{
        'name': _nameCtrl.text.trim(),
        'nameAr':
            _nameArCtrl.text.trim().isEmpty ? null : _nameArCtrl.text.trim(),
        'description': _descCtrl.text.trim(),
        'descriptionAr':
            _descArCtrl.text.trim().isEmpty ? null : _descArCtrl.text.trim(),
        'imageUrl': trimmedImage.isEmpty ? null : trimmedImage,
        'itemIds': _selectedItemIds,
        'originalTotalPrice': _calculatedOriginalPrice,
        'comboPrice': price,
        'isActive': _isActive,
        'isLimitedTime': _isLimitedTime,
        'startDate': _isLimitedTime && _startDate != null
            ? Timestamp.fromDate(_startDate!)
            : null,
        'endDate': _isLimitedTime && _endDate != null
            ? Timestamp.fromDate(_endDate!)
            : null,
        'availableDays': List<int>.from(_availableDays)..sort(),
        'availableStartHour': _availableStartHour,
        'availableEndHour': _availableEndHour,
        'maxQuantityPerOrder': maxQty,
        'sortOrder': sortOrder,
        'branchIds': _selectedBranchIds,
        'channelScope': enabledChannels,
        'channelAvailability': Map<String, bool>.from(_channelAvailability),
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': actor,
      };

      if (isEdit) {
        await docRef.update(payload);
      } else {
        payload['comboId'] = docRef.id;
        payload['orderCount'] = 0;
        payload['createdAt'] = FieldValue.serverTimestamp();
        payload['createdBy'] = actor;
        await docRef.set(payload);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isEdit ? 'Combo updated successfully' : 'Combo created successfully',
          ),
        ),
      );
      Navigator.pop(context);
    } catch (e) {
      debugPrint('Error saving combo: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to save combo. Please try again.'),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _selectDateTime(BuildContext context, bool isStart) async {
    final existing = isStart ? _startDate : _endDate;
    final initial = existing != null
        ? TimeUtils.getRestaurantTime(existing)
        : TimeUtils.nowQatar();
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

  Widget _buildDateTimePickerField(
    String label,
    DateTime? value,
    bool isStart,
  ) {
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
                  value != null
                      ? _formatComboDateTime(value)
                      : 'Select Date & Time',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight:
                        value != null ? FontWeight.w500 : FontWeight.normal,
                    color: value != null
                        ? theme.textTheme.bodyLarge?.color
                        : theme.hintColor,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showItemSelectionDialog() {
    final tempSelected = Set<String>.from(_selectedItemIds);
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
            final entries = _menuItemsCache.entries.where((entry) {
              if (q.isEmpty) return true;
              final name = (entry.value['name'] ?? '').toString().toLowerCase();
              final nameAr =
                  (entry.value['name_ar'] ?? entry.value['nameAr'] ?? '')
                      .toString()
                      .toLowerCase();
              return name.contains(q) || nameAr.contains(q);
            }).toList()
              ..sort((a, b) => (a.value['name'] ?? a.key)
                  .toString()
                  .compareTo((b.value['name'] ?? b.key).toString()));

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
                            'Select Items (${tempSelected.length})',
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
                            setState(() {
                              _selectedItemIds = tempSelected.toList();
                              _recalculateOriginalPrice();
                            });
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
                        hintText: 'Search menu items...',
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
                              'No menu items found.',
                              style: TextStyle(color: theme.hintColor),
                            ),
                          )
                        : ListView.builder(
                            itemCount: entries.length,
                            itemBuilder: (context, index) {
                              final entry = entries[index];
                              final id = entry.key;
                              final data = entry.value;
                              final name =
                                  (data['name'] ?? 'Unnamed Item').toString();
                              final price =
                                  (data['price'] as num?)?.toDouble() ?? 0.0;
                              final isSelected = tempSelected.contains(id);

                              return CheckboxListTile(
                                title: Text(name),
                                subtitle: Text(
                                  CurrencyFormatter.format(price),
                                  style: TextStyle(color: theme.hintColor),
                                ),
                                value: isSelected,
                                onChanged: (bool? val) {
                                  setModalState(() {
                                    if (val == true) {
                                      tempSelected.add(id);
                                    } else {
                                      tempSelected.remove(id);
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

    if (!_kCombosFeature.allows(features, isDevAdmin: userScope.isDevAdmin)) {
      return Scaffold(
        appBar: AppBar(title: Text(isEdit ? 'Edit Combo' : 'Create Combo')),
        body: const QoreMobileAsyncState(
          title: 'Combo deals disabled',
          message: 'This feature is not enabled for your organization.',
          icon: Icons.block_rounded,
        ),
      );
    }

    if (!_canManageCombos(userScope)) {
      return Scaffold(
        appBar: AppBar(title: Text(isEdit ? 'Edit Combo' : 'Create Combo')),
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
          isEdit ? 'Edit Combo' : 'Create Combo',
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
      body: _isLoading && _menuItemsCache.isEmpty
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
                        label: 'Combo Name (English)',
                        hint: 'e.g. Family Feast',
                        icon: Icons.title,
                        validator: (v) => (v ?? '').trim().isEmpty
                            ? 'Combo name is required'
                            : null,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _nameArCtrl,
                        label: 'Combo Name (Arabic)',
                        hint: 'اسم الكومبو',
                        icon: Icons.translate,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _descCtrl,
                        label: 'Description (English)',
                        icon: Icons.description_outlined,
                        maxLines: 3,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _descArCtrl,
                        label: 'Description (Arabic)',
                        icon: Icons.description_outlined,
                        maxLines: 3,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _imageUrlCtrl,
                        label: 'Combo Image URL (Optional)',
                        hint: 'https://...',
                        icon: Icons.image_outlined,
                        validator: (v) => _isValidHttpUrl(v ?? '')
                            ? null
                            : 'Enter a valid http/https URL',
                      ),
                      if (previewUrl.isNotEmpty &&
                          _isValidHttpUrl(previewUrl)) ...[
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: _SafeNetworkImage(
                            url: previewUrl,
                            width: 140,
                            height: 96,
                          ),
                        ),
                      ],
                      const SizedBox(height: 28),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _sectionHeader('Included Items', Icons.fastfood),
                          TextButton.icon(
                            onPressed: _showItemSelectionDialog,
                            icon: const Icon(Icons.add),
                            label: Text(
                              'Add Items',
                              style: GoogleFonts.inter(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (_selectedItemIds.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.warning_amber_rounded,
                                color: Colors.orange,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Please select at least 2 items for this combo.',
                                  style: GoogleFonts.inter(
                                    color: Colors.deepOrange,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Container(
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            border: Border.all(color: theme.dividerColor),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            children: _selectedItemIds.map((id) {
                              final item = _menuItemsCache[id];
                              if (item == null) {
                                return ListTile(
                                  leading: Icon(
                                    Icons.error,
                                    color: colorScheme.error,
                                  ),
                                  title: Text(
                                    'Deleted Item ($id)',
                                    style: GoogleFonts.inter(
                                      color: colorScheme.error,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.close),
                                    onPressed: () {
                                      setState(() {
                                        _selectedItemIds.remove(id);
                                        _recalculateOriginalPrice();
                                      });
                                    },
                                  ),
                                );
                              }
                              final itemName =
                                  (item['name'] ?? 'Unnamed Item').toString();
                              final itemImage =
                                  (item['imageUrl'] ?? '').toString().trim();
                              final itemPrice =
                                  (item['price'] as num?)?.toDouble() ?? 0.0;
                              return ListTile(
                                leading: ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: _SafeNetworkImage(
                                    url: itemImage,
                                    width: 40,
                                    height: 40,
                                  ),
                                ),
                                title: Text(
                                  itemName,
                                  style: GoogleFonts.inter(
                                    fontWeight: FontWeight.w500,
                                    fontSize: 14,
                                    color: theme.textTheme.bodyLarge?.color,
                                  ),
                                ),
                                subtitle: Text(
                                  CurrencyFormatter.format(itemPrice),
                                  style: GoogleFonts.inter(
                                    fontSize: 12,
                                    color: theme.hintColor,
                                  ),
                                ),
                                trailing: IconButton(
                                  icon: Icon(
                                    Icons.remove_circle_outline,
                                    color: colorScheme.error,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _selectedItemIds.remove(id);
                                      _recalculateOriginalPrice();
                                    });
                                  },
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      if (!isWide) ...[
                        const SizedBox(height: 28),
                        _buildSettingsAndActions(userScope),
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
                          child: _buildSettingsAndActions(userScope),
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

  Widget _buildSettingsAndActions(UserScopeService userScope) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final branchFilter = context.watch<BranchFilterService>();
    final hours = List<int>.generate(24, (i) => i);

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
              'Combo Active',
              style: GoogleFonts.inter(
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            subtitle: Text(
              'Visible to customers',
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
        _sectionHeader('Branches', Icons.business_outlined),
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
            padding: const EdgeInsets.only(top: 4),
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
          Wrap(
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
        const SizedBox(height: 20),
        _sectionHeader('Channel Availability', Icons.hub_outlined),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: _kComboChannels.map((ch) {
            final enabled = _channelAvailability[ch.$1] ?? false;
            return FilterChip(
              selected: enabled,
              avatar: Icon(
                ch.$3,
                size: 15,
                color: enabled ? colorScheme.onPrimary : theme.hintColor,
              ),
              label: Text(
                ch.$2,
                style: TextStyle(
                  fontSize: 12,
                  color: enabled ? colorScheme.onPrimary : null,
                ),
              ),
              selectedColor: colorScheme.primary,
              checkmarkColor: colorScheme.onPrimary,
              onSelected: (v) =>
                  setState(() => _channelAvailability[ch.$1] = v),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),
        _sectionHeader('Pricing', Icons.payments_outlined),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: theme.dividerColor),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Original Total',
                style: GoogleFonts.inter(
                  color: theme.hintColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                CurrencyFormatter.format(_calculatedOriginalPrice),
                style: GoogleFonts.outfit(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: theme.textTheme.bodyLarge?.color,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildTextInput(
          controller: _comboPriceCtrl,
          label: 'Combo Price (QAR)',
          icon: Icons.sell,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          validator: (v) {
            final text = (v ?? '').trim();
            if (text.isEmpty) return 'Combo price is required';
            final val = double.tryParse(text);
            if (val == null || !val.isFinite || val <= 0) {
              return 'Enter a valid positive number';
            }
            return null;
          },
        ),
        const SizedBox(height: 20),
        _sectionHeader('Operational Settings', Icons.settings_outlined),
        Row(
          children: [
            Expanded(
              child: _buildTextInput(
                controller: _sortOrderCtrl,
                label: 'Sort Order',
                icon: Icons.sort,
                keyboardType: TextInputType.number,
                validator: (v) {
                  final text = (v ?? '').trim();
                  if (text.isEmpty) return null;
                  final val = int.tryParse(text);
                  if (val == null || val < 0) return '≥ 0';
                  return null;
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildTextInput(
                controller: _maxQtyCtrl,
                label: 'Max Qty / Order',
                icon: Icons.confirmation_number_outlined,
                keyboardType: TextInputType.number,
                validator: (v) {
                  final text = (v ?? '').trim();
                  if (text.isEmpty) return 'Required';
                  final val = int.tryParse(text);
                  if (val == null || val <= 0) return '≥ 1';
                  return null;
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _sectionHeader('Available Days & Hours', Icons.access_time_rounded),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: _kWeekDays.map((day) {
            final selected = _availableDays.contains(day.$1);
            return FilterChip(
              label: Text(day.$2, style: const TextStyle(fontSize: 11.5)),
              selected: selected,
              onSelected: (val) => setState(() {
                if (val) {
                  if (!_availableDays.contains(day.$1)) {
                    _availableDays.add(day.$1);
                  }
                } else {
                  _availableDays.remove(day.$1);
                }
              }),
            );
          }).toList(),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<int?>(
                value: _availableStartHour,
                decoration: InputDecoration(
                  labelText: 'Start Hour',
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Any'),
                  ),
                  ...hours.map(
                    (h) => DropdownMenuItem<int?>(
                      value: h,
                      child: Text('${h.toString().padLeft(2, '0')}:00'),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _availableStartHour = v),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<int?>(
                value: _availableEndHour,
                decoration: InputDecoration(
                  labelText: 'End Hour',
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Any'),
                  ),
                  ...hours.map(
                    (h) => DropdownMenuItem<int?>(
                      value: h,
                      child: Text('${h.toString().padLeft(2, '0')}:00'),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _availableEndHour = v),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _sectionHeader('Time Limits', Icons.schedule),
        Card(
          elevation: 0,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: theme.dividerColor),
          ),
          child: Column(
            children: [
              SwitchListTile(
                title: Text(
                  'Limited Time',
                  style: GoogleFonts.inter(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: theme.textTheme.bodyLarge?.color,
                  ),
                ),
                value: _isLimitedTime,
                activeColor: colorScheme.primary,
                onChanged: (v) => setState(() => _isLimitedTime = v),
              ),
              if (_isLimitedTime)
                Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: Column(
                    children: [
                      _buildDateTimePickerField('Start Date', _startDate, true),
                      const SizedBox(height: 8),
                      _buildDateTimePickerField('End Date', _endDate, false),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        SizedBox(
          width: double.infinity,
          height: 54,
          child: FilledButton(
            onPressed: _isLoading ? null : _saveCombo,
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
                    'Save Combo Meal',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
          ),
        ),
      ],
    );
  }
}
