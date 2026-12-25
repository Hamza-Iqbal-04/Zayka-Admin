import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../services/staff/offline_attendance_queue.dart';
import '../../../services/staff/offline_attendance_sync_service.dart';
import '../../core/ConnectionUtils.dart';

class OfflineAttendanceBanner extends StatelessWidget {
  final double horizontalPadding;

  const OfflineAttendanceBanner({
    super.key,
    this.horizontalPadding = 32.0,
  });

  @override
  Widget build(BuildContext context) {
    ConnectivityService? connectivity;
    OfflineAttendanceSyncService? syncService;
    try {
      connectivity = context.watch<ConnectivityService>();
    } catch (_) {
      connectivity = null;
    }
    try {
      syncService = context.watch<OfflineAttendanceSyncService>();
    } catch (_) {
      syncService = null;
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;

    // 1. Reconciling in progress: "Syncing X queued employee punches..." (OFF-03)
    if (syncService != null && syncService.isReconciling) {
      return FutureBuilder<List<Map<String, dynamic>>>(
        future: OfflineAttendanceQueue.getLocalPendingQueue(),
        builder: (context, snap) {
          final count = math.max(
            syncService!.pendingCount,
            snap.data?.length ?? 0,
          );
          final text = count > 0
              ? 'Syncing $count queued employee punch${count == 1 ? '' : 'es'}…'
              : 'Syncing queued employee punches…';
          return Container(
            width: double.infinity,
            margin:
                EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF3B82F6).withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: const Color(0xFF3B82F6).withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFF2563EB),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    text,
                    style: TextStyle(
                      color: isDark
                          ? const Color(0xFF93C5FD)
                          : const Color(0xFF1D4ED8),
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
    }

    // 2. Just completed sync: "All synced ✓" (OFF-03)
    if (syncService != null && syncService.justSynced) {
      return Container(
        width: double.infinity,
        margin: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF22C55E).withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF22C55E).withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            const Icon(Icons.check_circle_rounded, color: Color(0xFF16A34A), size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'All queued employee punches synced successfully ✓',
                style: TextStyle(
                  color: isDark ? const Color(0xFF86EFAC) : const Color(0xFF15803D),
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      );
    }

    // 3. Online and idle: hide banner
    if (connectivity == null || connectivity.isOnline) {
      return const SizedBox.shrink();
    }

    // 4. Device is offline: show warning + real pending queue depth (OFF-03)
    final textColor = isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: OfflineAttendanceQueue.getLocalPendingQueue(),
      builder: (context, snap) {
        final count = math.max(
          syncService?.pendingCount ?? 0,
          snap.data?.length ?? 0,
        );
        final offlineMsg = count > 0
            ? 'Device is offline ($count employee punch${count == 1 ? '' : 'es'} queued). Only employee punches sync automatically when online; leave approvals and manager edits require an active connection.'
            : 'Device is offline. Employee punches queue locally and sync when online. Leave approvals and manager edits require an active connection.';

        return Container(
          width: double.infinity,
          margin:
              EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFEF4444).withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: const Color(0xFFEF4444).withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              const Icon(Icons.wifi_off_rounded,
                  color: Color(0xFFDC2626), size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  offlineMsg,
                  style: TextStyle(
                    color: textColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
