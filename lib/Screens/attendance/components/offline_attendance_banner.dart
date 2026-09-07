import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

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
    try {
      connectivity = context.watch<ConnectivityService>();
    } catch (_) {
      connectivity = null;
    }

    if (connectivity == null || connectivity.isOnline) {
      return const SizedBox.shrink();
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);

    return Container(
      width: double.infinity,
      margin: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFEF4444).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.wifi_off_rounded, color: Color(0xFFDC2626), size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Device is offline. Attendance modifications, clock-ins, and leave approvals will not sync until connection is restored.',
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
  }
}
