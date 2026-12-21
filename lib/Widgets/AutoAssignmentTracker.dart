import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'AppErrorDialog.dart';
import 'RiderAssignment.dart';
import '../constants.dart';
import '../services/settings/rider_assignment_config_service.dart';

/// ═══════════════════════════════════════════════════════════════════════════
/// INDUSTRY-GRADE AUTO-ASSIGNMENT TRACKER
/// ═══════════════════════════════════════════════════════════════════════════
/// A premium real-time widget that shows:
///   • Animated radar while searching for riders
///   • Live countdown timer (120s → 0) with color transitions
///   • Current rider info (name, phone, vehicle) when offer is active
///   • Progress stepper showing attempt X of 5
///   • Events timeline from rider_assignments/{orderId}/events
///   • "Stop Assignment" and "Stop & Assign Manually" actions
/// ═══════════════════════════════════════════════════════════════════════════
class AutoAssignmentTracker extends StatelessWidget {
  final String orderId;

  /// Called when user presses "Stop & Assign Manually".
  /// If null, that button is hidden (useful when already on the assign screen).
  final VoidCallback? onManualAssign;

  /// Called when user presses "Stop Assignment" (stop only, no navigation).
  /// If null the button still appears but with default behaviour (stop only).
  final VoidCallback? onStopOnly;

  final bool compact;

  const AutoAssignmentTracker({
    super.key,
    required this.orderId,
    this.onManualAssign,
    this.onStopOnly,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot>(
      stream: RiderAssignmentService.getAssignmentProgressStream(orderId),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _ErrorState(error: '${snapshot.error}');
        }

        // Still loading the initial snapshot
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const _InitializingState();
        }

        // No assignment document yet — Cloud Function hasn't created it
        if (!snapshot.hasData || !snapshot.data!.exists) {
          return _SearchingState(
            orderId: orderId,
            onManualAssign: onManualAssign,
          );
        }

        final data = snapshot.data!.data() as Map<String, dynamic>;
        final status = data['status'] as String? ?? '';
        final riderId = data['riderId'] as String? ?? '';
        final triedRiders = List<String>.from(data['triedRiders'] ?? []);
        final attemptCount = triedRiders.length;

        // Extract branchId from branchIds (array) or branchId field
        final rawBranchIds = data['branchIds'];
        final String? effectiveBranchId = (rawBranchIds is List && rawBranchIds.isNotEmpty)
            ? rawBranchIds.first.toString()
            : data['branchId']?.toString();

        DateTime? expiresAt;
        if (data['expiresAt'] != null) {
          expiresAt = (data['expiresAt'] as Timestamp).toDate();
        }

        final isSearching = status == 'searching' || riderId == 'RETRY_SEARCH';
        final isPending = status == 'pending' && riderId.isNotEmpty;

        return StreamBuilder<RiderAssignmentConfig>(
          stream: RiderAssignmentConfigService().streamConfig(branchId: effectiveBranchId),
          builder: (context, configSnap) {
            final config = configSnap.data ?? RiderAssignmentConfig.defaultConfig();
            return _TrackerBody(
              orderId: orderId,
              branchId: effectiveBranchId,
              riderId: isSearching ? null : riderId,
              isSearching: isSearching,
              isPending: isPending,
              attemptCount: attemptCount,
              expiresAt: expiresAt,
              config: config,
              compact: compact,
              onManualAssign: onManualAssign,
              onStopOnly: onStopOnly,
            );
          },
        );
      },
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  MAIN TRACKER BODY
// ═══════════════════════════════════════════════════════════════════════════
class _TrackerBody extends StatelessWidget {
  final String orderId;
  final String? branchId;
  final String? riderId;
  final bool isSearching;
  final bool isPending;
  final int attemptCount;
  final DateTime? expiresAt;
  final RiderAssignmentConfig config;
  final bool compact;
  final VoidCallback? onManualAssign;
  final VoidCallback? onStopOnly;

  const _TrackerBody({
    required this.orderId,
    this.branchId,
    required this.riderId,
    required this.isSearching,
    required this.isPending,
    required this.attemptCount,
    required this.expiresAt,
    required this.config,
    required this.compact,
    this.onManualAssign,
    this.onStopOnly,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            cs.primary.withValues(alpha: 0.06),
            cs.tertiary.withValues(alpha: 0.04),
          ],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: cs.primary.withValues(alpha: 0.18),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Header: Status + Timer ──
          _TrackerHeader(
            isSearching: isSearching,
            isPending: isPending,
            attemptCount: attemptCount,
            expiresAt: expiresAt,
            config: config,
          ),

          // ── Rider Info Card (when offer is active) ──
          if (isPending && riderId != null && riderId!.isNotEmpty)
            _RiderInfoCard(riderId: riderId!),

          // ── Progress Stepper ──
          if (attemptCount > 0)
            _ProgressStepper(
              orderId: orderId,
              attemptCount: attemptCount,
              maxAttempts: config.maxTriedRiders,
            ),

          // ── Events Timeline (non-compact only) ──
          if (!compact) _EventsTimeline(orderId: orderId),

          // ── Action Buttons ──
          _ActionBar(
            orderId: orderId,
            branchId: branchId,
            compact: compact,
            onManualAssign: onManualAssign,
            onStopOnly: onStopOnly,
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  HEADER: Radar Animation + Status Text + Countdown Timer
// ═══════════════════════════════════════════════════════════════════════════
class _TrackerHeader extends StatelessWidget {
  final bool isSearching;
  final bool isPending;
  final int attemptCount;
  final DateTime? expiresAt;
  final RiderAssignmentConfig config;

  const _TrackerHeader({
    required this.isSearching,
    required this.isPending,
    required this.attemptCount,
    required this.expiresAt,
    required this.config,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Row(
        children: [
          // Animated radar icon
          _RadarIcon(isSearching: isSearching),
          const SizedBox(width: 14),

          // Status text
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isSearching ? 'Finding Nearest Rider…' : 'Offering to Rider…',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: cs.onSurface,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'Attempt ${attemptCount > 0 ? attemptCount : 1} of ${config.maxTriedRiders}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: isSearching
                            ? Colors.orange.withValues(alpha: 0.1)
                            : Colors.blue.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        isSearching ? 'SEARCHING' : 'OFFER SENT',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: isSearching ? Colors.orange : Colors.blue,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Countdown timer
          if (expiresAt != null)
            _CountdownTimer(
              expiresAt: expiresAt!,
              maxSeconds: config.assignmentTimeoutSeconds.toDouble(),
            ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  ANIMATED RADAR ICON
// ═══════════════════════════════════════════════════════════════════════════
class _RadarIcon extends StatefulWidget {
  final bool isSearching;
  const _RadarIcon({required this.isSearching});

  @override
  State<_RadarIcon> createState() => _RadarIconState();
}

class _RadarIconState extends State<_RadarIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      width: 48,
      height: 48,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return CustomPaint(
            painter: _RadarPainter(
              progress: _controller.value,
              color: widget.isSearching ? Colors.orange : cs.primary,
            ),
            child: child,
          );
        },
        child: Center(
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: (widget.isSearching ? Colors.orange : cs.primary)
                  .withValues(alpha: 0.12),
            ),
            child: Icon(
              widget.isSearching
                  ? Icons.radar_rounded
                  : Icons.notifications_active_rounded,
              size: 16,
              color: widget.isSearching ? Colors.orange : cs.primary,
            ),
          ),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final double progress;
  final Color color;

  _RadarPainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = size.width / 2;

    for (int i = 0; i < 3; i++) {
      final phase = (progress + i / 3.0) % 1.0;
      final radius = maxRadius * phase;
      final opacity = (1.0 - phase).clamp(0.0, 0.5);

      final paint = Paint()
        ..color = color.withValues(alpha: opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;

      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(_RadarPainter old) =>
      old.progress != progress || old.color != color;
}

// ═══════════════════════════════════════════════════════════════════════════
//  LIVE COUNTDOWN TIMER (120s → 0)
// ═══════════════════════════════════════════════════════════════════════════
class _CountdownTimer extends StatefulWidget {
  final DateTime expiresAt;
  final double maxSeconds;
  const _CountdownTimer({required this.expiresAt, this.maxSeconds = 30.0});

  @override
  State<_CountdownTimer> createState() => _CountdownTimerState();
}

class _CountdownTimerState extends State<_CountdownTimer> {
  Timer? _timer;
  Duration _remaining = Duration.zero;

  @override
  void initState() {
    super.initState();
    _updateRemaining();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) _updateRemaining();
    });
  }

  void _updateRemaining() {
    setState(() {
      _remaining = widget.expiresAt.difference(DateTime.now());
      if (_remaining.isNegative) _remaining = Duration.zero;
    });
  }

  @override
  void didUpdateWidget(covariant _CountdownTimer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expiresAt != widget.expiresAt) {
      _updateRemaining();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final totalSeconds = _remaining.inSeconds;
    final minutes = _remaining.inMinutes;
    final seconds = totalSeconds % 60;
    final timeStr =
        '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';

    // Color transitions: blue (>60s) → orange (30-60s) → red (<30s)
    Color timerColor;
    Color bgColor;
    if (totalSeconds <= 0) {
      timerColor = Colors.red.shade700;
      bgColor = Colors.red.withValues(alpha: 0.12);
    } else if (totalSeconds < 30) {
      timerColor = Colors.red.shade600;
      bgColor = Colors.red.withValues(alpha: 0.1);
    } else if (totalSeconds < 60) {
      timerColor = Colors.orange.shade700;
      bgColor = Colors.orange.withValues(alpha: 0.1);
    } else {
      timerColor = Colors.blue.shade700;
      bgColor = Colors.blue.withValues(alpha: 0.08);
    }

    // Progress calculation
    final totalDuration = widget.maxSeconds > 0 ? widget.maxSeconds : 30.0;
    final progress = (totalSeconds / totalDuration).clamp(0.0, 1.0);

    return Column(
      children: [
        Stack(
          alignment: Alignment.center,
          children: [
            SizedBox(
              width: 56,
              height: 56,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 3.5,
                backgroundColor: bgColor,
                valueColor: AlwaysStoppedAnimation<Color>(timerColor),
                strokeCap: StrokeCap.round,
              ),
            ),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  totalSeconds <= 0 ? 'TIME' : timeStr,
                  style: TextStyle(
                    fontSize: totalSeconds <= 0 ? 10 : 14,
                    fontWeight: FontWeight.w900,
                    color: timerColor,
                    fontFamily: 'monospace',
                    letterSpacing: 0.5,
                  ),
                ),
                if (totalSeconds <= 0)
                  Text(
                    'UP',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: timerColor,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  RIDER INFO CARD (shown when offer is active)
// ═══════════════════════════════════════════════════════════════════════════
class _RiderInfoCard extends StatelessWidget {
  final String riderId;
  const _RiderInfoCard({required this.riderId});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return FutureBuilder<Map<String, dynamic>?>(
      future: RiderAssignmentService.getRiderInfo(riderId),
      builder: (context, snapshot) {
        final riderData = snapshot.data;
        final name = riderData?['name']?.toString() ?? 'Loading…';
        final phone = riderData?['phone']?.toString() ?? '';
        final vehicleMap =
            (riderData?['vehicle'] as Map?)?.cast<String, dynamic>() ??
                <String, dynamic>{};
        final vehicleType = vehicleMap['type']?.toString() ?? '';
        final vehicleNumber = vehicleMap['number']?.toString() ?? '';

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.6),
              ),
              boxShadow: [
                BoxShadow(
                  color: cs.shadow.withValues(alpha: 0.04),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                // Avatar
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [
                        cs.primary.withValues(alpha: 0.15),
                        cs.tertiary.withValues(alpha: 0.1),
                      ],
                    ),
                  ),
                  child: Icon(
                    Icons.delivery_dining_rounded,
                    color: cs.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                // Details
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: cs.onSurface,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 10,
                        runSpacing: 4,
                        children: [
                          if (phone.isNotEmpty)
                            _InfoChip(
                              icon: Icons.phone_outlined,
                              label: phone,
                            ),
                          if (vehicleType.isNotEmpty)
                            _InfoChip(
                              icon: Icons.two_wheeler_rounded,
                              label: vehicleNumber.isEmpty
                                  ? vehicleType
                                  : '$vehicleType • $vehicleNumber',
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                // Waiting badge
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'WAITING',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Colors.orange,
                      letterSpacing: 0.6,
                    ),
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

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;
  const _InfoChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: cs.onSurfaceVariant),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: cs.onSurfaceVariant,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  PROGRESS STEPPER (attempt dots)
// ═══════════════════════════════════════════════════════════════════════════
class _ProgressStepper extends StatelessWidget {
  final String orderId;
  final int attemptCount;
  final int maxAttempts;
  const _ProgressStepper({
    required this.orderId,
    required this.attemptCount,
    this.maxAttempts = 5,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Row(
        children: List.generate(maxAttempts, (index) {
          final isCompleted = index < attemptCount;
          final isCurrent = index == attemptCount - 1;
          final isFuture = index >= attemptCount;

          Color dotColor;
          IconData? dotIcon;
          if (isCurrent) {
            dotColor = cs.primary;
            dotIcon = Icons.hourglass_top_rounded;
          } else if (isCompleted) {
            dotColor = Colors.red.shade400;
            dotIcon = Icons.close_rounded;
          } else {
            dotColor = cs.outlineVariant;
            dotIcon = null;
          }

          return Expanded(
            child: Row(
              children: [
                if (index > 0)
                  Expanded(
                    child: Container(
                      height: 2,
                      color: isCompleted
                          ? Colors.red.withValues(alpha: 0.3)
                          : cs.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  width: isCurrent ? 30 : 22,
                  height: isCurrent ? 30 : 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isCurrent
                        ? dotColor.withValues(alpha: 0.15)
                        : isFuture
                            ? cs.surface
                            : dotColor.withValues(alpha: 0.1),
                    border: Border.all(
                      color: dotColor,
                      width: isCurrent ? 2.5 : 1.5,
                    ),
                  ),
                  child: Center(
                    child: dotIcon != null
                        ? Icon(
                            dotIcon,
                            size: isCurrent ? 16 : 12,
                            color: dotColor,
                          )
                        : Text(
                            '${index + 1}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: dotColor,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  EVENTS TIMELINE (from rider_assignments/{orderId}/events)
// ═══════════════════════════════════════════════════════════════════════════
class _EventsTimeline extends StatelessWidget {
  final String orderId;
  const _EventsTimeline({required this.orderId});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Container(
        constraints: const BoxConstraints(maxHeight: 180),
        decoration: BoxDecoration(
          color: cs.surface.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: cs.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              child: Text(
                'ASSIGNMENT TIMELINE',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: cs.onSurfaceVariant,
                  letterSpacing: 1,
                ),
              ),
            ),
            Flexible(
              child: StreamBuilder<QuerySnapshot>(
                stream:
                    RiderAssignmentService.getAssignmentEventsStream(orderId),
                builder: (context, snapshot) {
                  if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 8),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.5,
                              color: cs.primary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'Initializing workflow…',
                            style: TextStyle(
                              color: cs.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  final docs = snapshot.data!.docs;

                  return ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                    itemCount: docs.length,
                    itemBuilder: (context, index) {
                      final event = docs[index].data() as Map<String, dynamic>;
                      return _EventRow(event: event);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EventRow extends StatelessWidget {
  final Map<String, dynamic> event;
  const _EventRow({required this.event});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final type = event['type'] as String? ?? 'unknown';

    String text = '';
    IconData icon = Icons.info_outline;
    Color color = Colors.grey;

    switch (type) {
      case 'workflow_started':
        text = 'Auto-assignment started';
        icon = Icons.play_circle_rounded;
        color = Colors.blue;
        break;
      case 'rider_offered':
        final riderName = event['riderName'] ?? event['riderId'] ?? 'Rider';
        final attempt = event['attemptNumber'] ?? '';
        text = 'Offered to $riderName${attempt != '' ? ' (#$attempt)' : ''}';
        icon = Icons.notifications_active_rounded;
        color = Colors.orange;
        break;
      case 'rider_timeout':
        final riderName = event['riderName'] ?? event['riderId'] ?? 'Rider';
        final timeoutSecs = event['timeoutSeconds'] ?? 30;
        text = '$riderName timed out (${timeoutSecs}s)';
        icon = Icons.timer_off_rounded;
        color = Colors.red;
        break;
      case 'rider_rejected':
        final riderName = event['riderName'] ?? event['riderId'] ?? 'Rider';
        text = '$riderName rejected the offer';
        icon = Icons.cancel_rounded;
        color = Colors.red;
        break;
      case 'rider_accepted':
        final riderName = event['riderName'] ?? event['riderId'] ?? 'Rider';
        text = '$riderName accepted! ✓';
        icon = Icons.check_circle_rounded;
        color = Colors.green;
        break;
      case 'retry_search':
        text = 'Searching for next rider…';
        icon = Icons.search_rounded;
        color = Colors.blue;
        break;
      case 'moved_to_manual':
        text = 'Moved to manual: ${event['reason'] ?? ''}';
        icon = Icons.warning_rounded;
        color = Colors.amber.shade700;
        break;
      default:
        text = type.replaceAll('_', ' ');
    }

    String timeText = '';
    if (event['timestamp'] != null) {
      try {
        final dt = (event['timestamp'] as Timestamp).toDate();
        timeText = DateFormat('HH:mm:ss').format(dt);
      } catch (_) {}
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withValues(alpha: 0.1),
            ),
            child: Icon(icon, size: 12, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                color: cs.onSurface,
                fontWeight: FontWeight.w500,
                height: 1.4,
              ),
            ),
          ),
          if (timeText.isNotEmpty)
            Text(
              timeText,
              style: TextStyle(
                fontSize: 10,
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w500,
                fontFamily: 'monospace',
              ),
            ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  ACTION BAR: Stop only  |  Stop + Assign Manually
// ═══════════════════════════════════════════════════════════════════════════
class _ActionBar extends StatefulWidget {
  final String orderId;
  final String? branchId;
  final bool compact;

  /// Navigate to manual assignment UI after stopping. Null → hide that button.
  final VoidCallback? onManualAssign;

  /// Extra callback fired after a stop-only action completes (optional).
  final VoidCallback? onStopOnly;

  const _ActionBar({
    required this.orderId,
    this.branchId,
    required this.compact,
    this.onManualAssign,
    this.onStopOnly,
  });

  @override
  State<_ActionBar> createState() => _ActionBarState();
}

class _ActionBarState extends State<_ActionBar> {
  // Separate loading states for the two buttons
  bool _isStoppingOnly = false;
  bool _isStoppingAndAssigning = false;

  bool get _anyLoading => _isStoppingOnly || _isStoppingAndAssigning;

  /// Cancel the auto-assignment workflow and wait for the order to transition
  /// to `needs_rider_assignment` (or time-out after 8 s) so that subsequent
  /// manual assignment calls don't race against an in-flight Cloud Function.
  Future<bool> _cancelAndWait() async {
    await RiderAssignmentService.cancelAutoAssignment(widget.orderId);

    // Poll for up to 8 s until the order is no longer in auto-assign state
    try {
      final orderRef = FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(widget.orderId);

      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while (DateTime.now().isBefore(deadline)) {
        final snap = await orderRef
            .get()
            .timeout(const Duration(seconds: 4));
        final d = snap.data() ?? {};
        // Cloud Function has cleaned up when autoAssignStarted is cleared
        // or the order status is no longer the auto-assign sentinel.
        final bool autoAssignCleared =
            d['autoAssignStarted'] == null || d['autoAssignCancelledAt'] != null;
        if (autoAssignCleared) break;
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    } catch (_) {
      // Ignore polling errors — proceed to manual assignment anyway
    }
    return true;
  }

  /// Stop auto-assignment only — no navigation.
  Future<void> _stopOnly() async {
    setState(() => _isStoppingOnly = true);
    try {
      await _cancelAndWait();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Auto-assignment stopped. You can now assign a rider manually.'),
            duration: Duration(seconds: 3),
          ),
        );
        widget.onStopOnly?.call();
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Failed to stop auto-assignment. Please try again.'));
      }
    } finally {
      if (mounted) setState(() => _isStoppingOnly = false);
    }
  }

  /// Stop auto-assignment then open the manual-assignment UI.
  Future<void> _stopAndAssignManually() async {
    setState(() => _isStoppingAndAssigning = true);
    try {
      await _cancelAndWait();
      if (mounted) {
        widget.onManualAssign?.call();
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Failed to stop auto-assignment. Please try again.'));
      }
    } finally {
      if (mounted) setState(() => _isStoppingAndAssigning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final showManualBtn = widget.onManualAssign != null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Row(
        children: [
          // ── Button 1: Stop Assignment ─────────────────────────────────────
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _anyLoading ? null : _stopOnly,
              icon: _isStoppingOnly
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: cs.error,
                      ),
                    )
                  : Icon(Icons.stop_circle_outlined, size: 18, color: cs.error),
              label: Text(
                _isStoppingOnly ? 'Stopping…' : 'Stop Assignment',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: _isStoppingOnly ? cs.onSurfaceVariant : cs.error,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: cs.error.withValues(alpha: 0.35)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),

          // ── Button 2: Stop & Assign Manually (only when callback provided) ─
          if (showManualBtn) ...[
            const SizedBox(width: 10),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _anyLoading ? null : _stopAndAssignManually,
                icon: _isStoppingAndAssigning
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.person_add_rounded, size: 18),
                label: Text(
                  _isStoppingAndAssigning ? 'Stopping…' : 'Stop & Assign Manually',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: cs.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  elevation: 0,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  STATE WIDGETS: Searching / Initializing / Error
// ═══════════════════════════════════════════════════════════════════════════
class _SearchingState extends StatelessWidget {
  final String orderId;
  final VoidCallback? onManualAssign;

  const _SearchingState({
    required this.orderId,
    this.onManualAssign,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            cs.primary.withValues(alpha: 0.06),
            cs.tertiary.withValues(alpha: 0.04),
          ],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: cs.primary.withValues(alpha: 0.18),
          width: 1.2,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _RadarIcon(isSearching: true),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Finding Nearest Rider…',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Searching for available riders near the branch',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (onManualAssign != null)
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: onManualAssign,
                icon: Icon(Icons.person_add_rounded, size: 18, color: cs.primary),
                label: Text(
                  'Assign Manually Instead',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.primary,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(
                    color: cs.primary.withValues(alpha: 0.3),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _InitializingState extends StatelessWidget {
  const _InitializingState();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: cs.primary.withValues(alpha: 0.12),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: cs.primary,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              'Initializing auto-assignment…',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String error;
  const _ErrorState({required this.error});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.error.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.error.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: cs.error, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Error tracking assignment: $error',
              style: TextStyle(
                color: cs.error,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
