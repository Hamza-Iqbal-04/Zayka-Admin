import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../services/aggregators/aggregator_service.dart';
import '../services/integrations/rafeeq_delivery_service.dart';
import 'AppErrorDialog.dart';

class RafeeqDeliveryStatusCard extends StatefulWidget {
  final String orderId;
  final Map<String, dynamic> orderData;
  final List<AggregatorConfig> aggregatorConfigs;
  final bool compact;
  final VoidCallback? onChanged;

  const RafeeqDeliveryStatusCard({
    super.key,
    required this.orderId,
    required this.orderData,
    this.aggregatorConfigs = const [],
    this.compact = false,
    this.onChanged,
  });

  @override
  State<RafeeqDeliveryStatusCard> createState() =>
      _RafeeqDeliveryStatusCardState();
}

class _RafeeqDeliveryStatusCardState extends State<RafeeqDeliveryStatusCard> {
  final RafeeqDeliveryService _service = RafeeqDeliveryService();
  String? _busyAction;

  bool get _isBusy => _busyAction != null;

  @override
  Widget build(BuildContext context) {
    if (!RafeeqDeliveryService.isRafeeqOrder(
      widget.orderData,
      configs: widget.aggregatorConfigs,
    )) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final status = RafeeqDeliveryService.externalStatus(widget.orderData);
    final externalId = RafeeqDeliveryService.externalOrderId(widget.orderData);
    final driver = RafeeqDeliveryService.driverText(widget.orderData);
    final error = RafeeqDeliveryService.errorText(widget.orderData);
    final color = _statusColor(status, theme.colorScheme.primary);
    final canCreate = RafeeqDeliveryService.canCreateDelivery(
      widget.orderData,
      configs: widget.aggregatorConfigs,
    );
    final canRefresh = externalId.isNotEmpty && status != 'cancelled';
    final canCancel = externalId.isNotEmpty &&
        !const {'completed', 'cancelled', 'cancel_requested'}.contains(status);

    final externalDelivery = (widget.orderData['externalDelivery'] as Map?)?.cast<String, dynamic>() ?? {};
    final extDriver = (externalDelivery['driver'] as Map?)?.cast<String, dynamic>() ?? {};
    final lat = extDriver['latitude'];
    final lng = extDriver['longitude'];
    final coordinates = (lat != null && lng != null && lat.toString().isNotEmpty) ? '$lat, $lng' : '';
    final vehicle = (extDriver['vehicle'] ?? '').toString();

    if (widget.compact) {
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _statusPill(color),
          if (canCreate)
            _smallAction(
              icon: Icons.local_shipping_outlined,
              tooltip: 'Send to Qore Delivery',
              action: 'create',
              onPressed: () => _createDelivery(),
            ),
          if (canRefresh)
            _smallAction(
              icon: Icons.sync_rounded,
              tooltip: 'Refresh Qore Delivery status',
              action: 'sync',
              onPressed: () => _syncDelivery(),
            ),
        ],
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.delivery_dining_rounded, color: color, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      RafeeqDeliveryService.statusLabel(widget.orderData),
                      style: TextStyle(
                        color: color,
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (externalId.isNotEmpty)
                      Text(
                        'Qore Delivery #$externalId',
                        style: TextStyle(
                          color: theme.textTheme.bodySmall?.color,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
              _statusPill(color),
            ],
          ),
          if (driver.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              driver,
              style: TextStyle(
                color: theme.textTheme.bodyMedium?.color,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (vehicle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Vehicle: $vehicle',
              style: TextStyle(
                color: theme.textTheme.bodyMedium?.color,
                fontSize: 12,
              ),
            ),
          ],
          if (coordinates.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Coordinates: $coordinates',
              style: TextStyle(
                color: theme.textTheme.bodyMedium?.color,
                fontSize: 12,
              ),
            ),
          ],
          if (error.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              error,
              style: TextStyle(
                color: theme.colorScheme.error,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const SizedBox(height: 12),
          _buildTimestamps(externalDelivery, theme),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (canCreate)
                _actionButton(
                  label: 'Send to Qore Delivery',
                  icon: Icons.local_shipping_outlined,
                  action: 'create',
                  color: theme.colorScheme.primary,
                  onPressed: _createDelivery,
                ),
              if (canRefresh)
                _actionButton(
                  label: 'Refresh status',
                  icon: Icons.sync_rounded,
                  action: 'sync',
                  color: color,
                  onPressed: _syncDelivery,
                ),
              if (externalId.isNotEmpty)
                _actionButton(
                  label: 'View Timeline',
                  icon: Icons.history,
                  action: 'timeline',
                  color: Colors.blueGrey,
                  onPressed: _showTimeline,
                ),
              if (canCancel)
                _actionButton(
                  label: 'Cancel delivery',
                  icon: Icons.cancel_outlined,
                  action: 'cancel',
                  color: theme.colorScheme.error,
                  onPressed: _confirmCancelDelivery,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statusPill(Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        RafeeqDeliveryService.statusLabel(widget.orderData).toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  Widget _smallAction({
    required IconData icon,
    required String tooltip,
    required String action,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 30,
        height: 30,
        child: IconButton.filledTonal(
          padding: EdgeInsets.zero,
          iconSize: 16,
          onPressed: _isBusy ? null : onPressed,
          icon: _busyAction == action
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(icon),
        ),
      ),
    );
  }

  Widget _actionButton({
    required String label,
    required IconData icon,
    required String action,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton.icon(
      onPressed: _isBusy ? null : onPressed,
      icon: _busyAction == action
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          : Icon(icon, size: 17),
      label: Text(label),
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
      ),
    );
  }

  Widget _buildTimestamps(Map<String, dynamic> externalDelivery, ThemeData theme) {
    final Map<String, dynamic> stamps = {
      'Assigned': externalDelivery['driverAssignedAt'],
      'Arrived': externalDelivery['driverArrivedAt'],
      'Started': externalDelivery['deliveryStartedAt'],
      'Delivered': externalDelivery['deliveredAt'],
      'Cancelled': externalDelivery['cancelledAt'],
    };

    final children = <Widget>[];
    for (final entry in stamps.entries) {
      if (entry.value != null) {
        children.add(Text(
          '${entry.key}: ${_formatTs(entry.value)}',
          style: TextStyle(fontSize: 11, color: theme.textTheme.bodySmall?.color),
        ));
      }
    }
    
    if (children.isEmpty) return const SizedBox.shrink();

    return Wrap(
      spacing: 12,
      runSpacing: 4,
      children: children,
    );
  }

  String _formatTs(dynamic ts) {
    if (ts == null) return '';
    if (ts is Timestamp) {
      final date = ts.toDate();
      return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    }
    return '';
  }

  void _showTimeline() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delivery Timeline'),
        content: SizedBox(
          width: 400,
          height: 500,
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('Orders')
                .doc(widget.orderId)
                .collection('RafeeqEvents')
                .orderBy('timestamp', descending: true)
                .snapshots(),
            builder: (ctx, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) return const Center(child: CircularProgressIndicator());
              if (!snapshot.hasData || snapshot.data!.docs.isEmpty) return const Center(child: Text('No events yet.'));
              final docs = snapshot.data!.docs;
              return ListView.builder(
                itemCount: docs.length,
                itemBuilder: (ctx, i) {
                  final data = docs[i].data() as Map<String, dynamic>;
                  final type = data['type'] ?? 'Unknown';
                  final source = data['source'] ?? '';
                  final ts = _formatTs(data['timestamp']);
                  return ListTile(
                    title: Text(type.toString().toUpperCase(), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                    subtitle: Text('Source: $source', style: const TextStyle(fontSize: 11)),
                    trailing: Text(ts, style: const TextStyle(fontSize: 12)),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _createDelivery() async {
    await _run('create', () => _service.createDelivery(widget.orderId),
        success: 'Qore Delivery dispatch created');
  }

  Future<void> _syncDelivery() async {
    await _run('sync', () => _service.syncDeliveryStatus(widget.orderId),
        success: 'Qore Delivery status refreshed');
  }

  Future<void> _confirmCancelDelivery() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Qore Delivery dispatch?'),
        content: const Text(
          'This sends a cancellation request to Qore Delivery. The local order remains visible so the team can decide the next step.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Colors.white,
            ),
            child: const Text('Cancel Delivery'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(
      'cancel',
      () => _service.cancelDelivery(
        widget.orderId,
        comment: 'Cancelled from Zayka',
      ),
      success: 'Qore Delivery cancellation requested',
    );
  }

  Future<void> _run(
    String action,
    Future<Map<String, dynamic>> Function() call, {
    required String success,
  }) async {
    if (_isBusy) return;
    setState(() => _busyAction = action);
    try {
      await call();
      widget.onChanged?.call();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(success),
          backgroundColor: Colors.green.shade700,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception(_errorMessage(error)));
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  String _errorMessage(Object error) {
    if (error is FirebaseFunctionsException) {
      return error.message?.trim().isNotEmpty == true
          ? error.message!
          : 'Qore Delivery request failed (${error.code})';
    }
    return error.toString();
  }

  Color _statusColor(String status, Color fallback) {
    switch (status) {
      case 'requesting':
        return Colors.orange.shade700;
      case 'created':
      case 'driver_assigned':
        return fallback;
      case 'driver_arrived':
      case 'delivery_started':
      case 'in_transit':
        return Colors.teal;
      case 'completed':
        return Colors.green.shade700;
      case 'cancel_requested':
      case 'cancelled':
      case 'failed':
        return Colors.red.shade700;
      default:
        return Colors.blueGrey;
    }
  }
}
