import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'AppErrorDialog.dart';
import '../services/core/app_notification_service.dart';
import '../services/core/app_feature_service.dart';
import '../services/core/feature_access_matrix.dart';
import '../theme/app_theme_tokens.dart';

bool _notificationHiddenByDisabledFeature(
  AppNotificationItem item,
  AppFeatureService features,
) {
  return !FeatureAccessMatrix.canShowNotification(
    features,
    routeKey: item.routeKey,
    category: item.category,
  );
}

class AppNotificationBell extends StatelessWidget {
  final void Function(String routeKey, String entityId) onNavigate;

  const AppNotificationBell({
    super.key,
    required this.onNavigate,
  });

  @override
  Widget build(BuildContext context) {
    final service = context.watch<AppNotificationService>();
    final featureSignature = context.select<AppFeatureService, String>(
      (features) => features.accessSignature,
    );
    final featureService = context.read<AppFeatureService>();
    final _ = featureSignature;
    final unread = service.notifications
        .where((item) =>
            !_notificationHiddenByDisabledFeature(item, featureService) &&
            !item.isReadBy(service.currentUserKey))
        .length;
    final colors = context.appColors;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          tooltip: 'Notifications',
          onPressed: () => _showNotificationPanel(context),
          icon: Icon(
            unread > 0
                ? Icons.notifications_active_rounded
                : Icons.notifications_none_rounded,
            color: colors.primary,
          ),
        ),
        if (unread > 0)
          Positioned(
            right: 7,
            top: 7,
            child: Container(
              constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.red.shade600,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: colors.surface, width: 1.5),
              ),
              child: Text(
                unread > 99 ? '99+' : unread.toString(),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _showNotificationPanel(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _NotificationCenterDialog(
        onNavigate: (routeKey, entityId) {
          Navigator.of(dialogContext).pop();
          onNavigate(routeKey, entityId);
        },
      ),
    );
  }
}

class _NotificationCenterDialog extends StatefulWidget {
  final void Function(String routeKey, String entityId) onNavigate;

  const _NotificationCenterDialog({required this.onNavigate});

  @override
  State<_NotificationCenterDialog> createState() =>
      _NotificationCenterDialogState();
}

class _NotificationCenterDialogState extends State<_NotificationCenterDialog> {
  String _filter = 'unread';
  final Set<String> _busyIds = <String>{};
  bool _markingAll = false;
  bool _dismissingAll = false;

  @override
  Widget build(BuildContext context) {
    final service = context.watch<AppNotificationService>();
    final featureSignature = context.select<AppFeatureService, String>(
      (features) => features.accessSignature,
    );
    final featureService = context.read<AppFeatureService>();
    final colors = context.appColors;
    // Keep a dependency on the compact feature signature so the dialog refreshes
    // only when actual feature access changes, not for diagnostics/saving noise.
    final _ = featureSignature;
    final all =
        _filter == 'all' ? service.notificationHistory : service.notifications;
    final featureFiltered = all
        .where((item) =>
            !_notificationHiddenByDisabledFeature(item, featureService))
        .toList();
    final visibleUnread = service.notifications
        .where((item) =>
            !_notificationHiddenByDisabledFeature(item, featureService) &&
            !item.isReadBy(service.currentUserKey))
        .length;
    final visible = featureFiltered.where((item) {
      if (_filter == 'critical') {
        return item.severity == 'critical' || item.severity == 'warning';
      }
      if (_filter == 'unread') {
        return !item.isReadBy(service.currentUserKey);
      }
      return true;
    }).toList();

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 10),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.notifications_rounded,
                        color: colors.primary, size: 21),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Notifications',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 18,
                          ),
                        ),
                        Text(
                          '$visibleUnread unread',
                          style: TextStyle(
                            color: colors.textMuted,
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: visibleUnread == 0 || _markingAll
                        ? null
                        : () => _markAllRead(service),
                    icon: _markingAll
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.done_all_rounded, size: 16),
                    label: const Text('Mark Read'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(width: 4),
                  TextButton.icon(
                    onPressed: visible.isEmpty || _dismissingAll
                        ? null
                        : () => _dismissAll(service),
                    icon: _dismissingAll
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.delete_sweep_rounded, size: 16),
                    label: const Text('Clear All'),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.red.shade600,
                      visualDensity: VisualDensity.compact,
                      textStyle: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  _FilterChip(
                    label: 'Unread',
                    selected: _filter == 'unread',
                    onTap: () => setState(() => _filter = 'unread'),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: 'Critical',
                    selected: _filter == 'critical',
                    onTap: () => setState(() => _filter = 'critical'),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: 'All',
                    selected: _filter == 'all',
                    onTap: () => setState(() => _filter = 'all'),
                  ),
                ],
              ),
            ),
            if (service.lastError != null && service.lastError!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: colors.warning.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.warning.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Text(
                    'Notifications are reconnecting. Latest actions will keep working.',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 10),
            Divider(height: 1, color: colors.border),
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Text(
                        service.isLoading
                            ? 'Loading notifications...'
                            : 'No notifications here.',
                        style: TextStyle(
                          color: colors.textMuted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(14),
                      itemBuilder: (context, index) {
                        final item = visible[index];
                        final requirement =
                            FeatureAccessMatrix.requirementForRouteKey(
                          item.routeKey,
                        );
                        final canOpen = item.routeKey.isNotEmpty &&
                            requirement.allowsOperational(featureService);
                        final isUnread = !item.isReadBy(service.currentUserKey);
                        return _NotificationTile(
                          item: item,
                          isBusy: _busyIds.contains(item.id),
                          canOpen: canOpen,
                          disabledOpenLabel:
                              '${requirement.label} is disabled for this tier',
                          isUnread: isUnread,
                          onOpen: () => _runItemAction(item.id, () async {
                            await service.markRead(item.id);
                            widget.onNavigate(item.routeKey, item.entityId);
                          }),
                          onRead: () => _runItemAction(
                            item.id,
                            () => service.markRead(item.id),
                          ),
                          onDismiss: () => _runItemAction(
                            item.id,
                            () => service.dismiss(item.id),
                          ),
                        );
                      },
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemCount: visible.length,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _markAllRead(AppNotificationService service) async {
    setState(() => _markingAll = true);
    try {
      await service.markAllRead();
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Could not update notifications.'));
    } finally {
      if (mounted) setState(() => _markingAll = false);
    }
  }

  Future<void> _dismissAll(AppNotificationService service) async {
    setState(() => _dismissingAll = true);
    try {
      await service.dismissAll();
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Could not dismiss notifications.'));
    } finally {
      if (mounted) setState(() => _dismissingAll = false);
    }
  }

  Future<void> _runItemAction(
    String id,
    Future<void> Function() action,
  ) async {
    if (_busyIds.contains(id)) return;
    setState(() => _busyIds.add(id));
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception('Could not update notification.'));
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? colors.primary : colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: selected ? colors.primary : colors.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : colors.textSecondary,
            fontWeight: FontWeight.w800,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

class _NotificationTile extends StatefulWidget {
  final AppNotificationItem item;
  final bool isBusy;
  final bool canOpen;
  final String disabledOpenLabel;
  final bool isUnread;
  final Future<void> Function() onOpen;
  final Future<void> Function() onRead;
  final Future<void> Function() onDismiss;

  const _NotificationTile({
    required this.item,
    required this.isBusy,
    required this.canOpen,
    required this.disabledOpenLabel,
    required this.isUnread,
    required this.onOpen,
    required this.onRead,
    required this.onDismiss,
  });

  @override
  State<_NotificationTile> createState() => _NotificationTileState();
}

class _NotificationTileState extends State<_NotificationTile> {
  // Age labels update every minute while the dialog is open.
  late final Stream<void> _tickStream;

  @override
  void initState() {
    super.initState();
    _tickStream = Stream.periodic(const Duration(minutes: 1));
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<void>(
      stream: _tickStream,
      builder: (context, _) => _buildTile(context),
    );
  }

  Widget _buildTile(BuildContext context) {
    final item = widget.item;
    final isBusy = widget.isBusy;
    final canOpen = widget.canOpen;
    final isUnread = widget.isUnread;
    final colors = context.appColors;
    final severityColor = _severityColor(item.severity);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final direction = isUnread ? DismissDirection.horizontal : DismissDirection.endToStart;

    return Dismissible(
      key: Key(item.id),
      direction: direction,
      background: Container(
        decoration: BoxDecoration(
          color: Colors.green.shade600,
          borderRadius: BorderRadius.circular(14),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        alignment: Alignment.centerLeft,
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded, color: Colors.white, size: 20),
            SizedBox(width: 8),
            Text(
              'Mark Read',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
      secondaryBackground: Container(
        decoration: BoxDecoration(
          color: Colors.red.shade600,
          borderRadius: BorderRadius.circular(14),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        alignment: Alignment.centerRight,
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Dismiss',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 13,
              ),
            ),
            SizedBox(width: 8),
            Icon(Icons.delete_sweep_rounded, color: Colors.white, size: 20),
          ],
        ),
      ),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          await widget.onRead();
          return false;
        } else if (direction == DismissDirection.endToStart) {
          await widget.onDismiss();
          return true;
        }
        return false;
      },
      child: Stack(
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isUnread
                  ? (isDark
                      ? colors.primary.withValues(alpha: 0.08)
                      : colors.primary.withValues(alpha: 0.04))
                  : colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isUnread
                    ? colors.primary.withValues(alpha: 0.24)
                    : colors.border,
                width: isUnread ? 1.5 : 1.0,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: severityColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child:
                      Icon(_iconFor(item.category), color: severityColor, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isUnread) ...[
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: colors.primary,
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: colors.primary.withValues(alpha: 0.5),
                                        blurRadius: 4,
                                        spreadRadius: 1,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              Text(
                                _ageLabel(item.createdAt),
                                style: TextStyle(
                                  color: isUnread ? colors.primary : colors.textMuted,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      if (item.body.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          item.body,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textSecondary,
                            height: 1.35,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _MetaPill(label: item.category.replaceAll('_', ' ')),
                          _MetaPill(label: item.severity),
                          if (isBusy)
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          if (item.isHandled)
                            _MetaPill(
                              label: item.handledByName.trim().isNotEmpty
                                  ? 'Handled by ${item.handledByName.trim()}'
                                  : 'Handled',
                            ),
                          if (item.routeKey.isNotEmpty)
                            TextButton.icon(
                              onPressed: isBusy || !canOpen ? null : widget.onOpen,
                              icon: Icon(
                                canOpen
                                    ? Icons.open_in_new_rounded
                                    : Icons.block_rounded,
                                size: 15,
                              ),
                              label: Text(canOpen ? 'Open' : 'Disabled'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                              ),
                            ),
                          if (item.routeKey.isNotEmpty && !canOpen)
                            _MetaPill(label: widget.disabledOpenLabel),
                          // isUnread is passed from the parent list, which already
                          // reads it from the watched AppNotificationService —
                          // no in-build context.read needed here.
                          if (isUnread)
                            TextButton(
                              onPressed: isBusy ? null : widget.onRead,
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                              ),
                              child: const Text('Read'),
                            ),
                          TextButton(
                            onPressed: isBusy ? null : widget.onDismiss,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            child: const Text('Dismiss'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (isUnread)
            Positioned(
              left: 0,
              top: 14,
              bottom: 14,
              child: Container(
                width: 4,
                decoration: BoxDecoration(
                  color: colors.primary,
                  borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                  boxShadow: [
                    BoxShadow(
                      color: colors.primary.withValues(alpha: 0.4),
                      blurRadius: 6,
                      spreadRadius: 1,
                    )
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Color _severityColor(String severity) {
    switch (severity) {
      case 'critical':
        return Colors.red.shade600;
      case 'warning':
        return Colors.orange.shade700;
      case 'success':
        return Colors.green.shade600;
      default:
        return Colors.blue.shade600;
    }
  }

  IconData _iconFor(String category) {
    switch (category) {
      case 'inventory':
        return Icons.inventory_2_rounded;
      case 'attendance':
        return Icons.badge_rounded;
      case 'central_kitchen':
        return Icons.factory_rounded;
      case 'orders':
        return Icons.receipt_long_rounded;
      case 'procurement':
        return Icons.shopping_cart_checkout_rounded;
      case 'pos':
        return Icons.table_restaurant_rounded;
      default:
        return Icons.notifications_rounded;
    }
  }

  String _ageLabel(DateTime createdAt) {
    final diff = DateTime.now().difference(createdAt);
    if (diff.inMinutes < 1) return 'now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    return '${diff.inDays}d';
  }
}

class _MetaPill extends StatelessWidget {
  final String label;

  const _MetaPill({required this.label});

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.border),
      ),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          color: colors.textMuted,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
