import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../Widgets/BranchFilterService.dart';
import '../main.dart'; // UserScopeService
import '../services/aggregators/aggregator_controls_service.dart';

enum AggregatorStoreMode {
  normal,
  busy,
  paused30,
  paused60,
  emergencyClose,
}

extension AggregatorStoreModeExt on AggregatorStoreMode {
  String get code {
    switch (this) {
      case AggregatorStoreMode.normal:
        return 'normal';
      case AggregatorStoreMode.busy:
        return 'busy';
      case AggregatorStoreMode.paused30:
        return 'paused_30';
      case AggregatorStoreMode.paused60:
        return 'paused_60';
      case AggregatorStoreMode.emergencyClose:
        return 'emergency_close';
    }
  }

  String get label {
    switch (this) {
      case AggregatorStoreMode.normal:
        return 'Normal (Open)';
      case AggregatorStoreMode.busy:
        return 'Busy Mode (+15m buffer)';
      case AggregatorStoreMode.paused30:
        return 'Pause 30 Mins';
      case AggregatorStoreMode.paused60:
        return 'Pause 60 Mins';
      case AggregatorStoreMode.emergencyClose:
        return 'Emergency Close';
    }
  }

  String get shortLabel {
    switch (this) {
      case AggregatorStoreMode.normal:
        return 'Live';
      case AggregatorStoreMode.busy:
        return 'Busy';
      case AggregatorStoreMode.paused30:
        return 'Pause 30m';
      case AggregatorStoreMode.paused60:
        return 'Pause 60m';
      case AggregatorStoreMode.emergencyClose:
        return 'Closed';
    }
  }

  Color get color {
    switch (this) {
      case AggregatorStoreMode.normal:
        return Colors.green;
      case AggregatorStoreMode.busy:
        return Colors.amber.shade700;
      case AggregatorStoreMode.paused30:
      case AggregatorStoreMode.paused60:
        return Colors.orange.shade800;
      case AggregatorStoreMode.emergencyClose:
        return Colors.red.shade700;
    }
  }

  IconData get icon {
    switch (this) {
      case AggregatorStoreMode.normal:
        return Icons.check_circle_outline_rounded;
      case AggregatorStoreMode.busy:
        return Icons.hourglass_top_rounded;
      case AggregatorStoreMode.paused30:
      case AggregatorStoreMode.paused60:
        return Icons.pause_circle_outline_rounded;
      case AggregatorStoreMode.emergencyClose:
        return Icons.cancel_outlined;
    }
  }
}

AggregatorStoreMode parseAggregatorStoreMode(String? raw) {
  final norm = (raw ?? 'normal').toLowerCase();
  if (norm == 'busy') return AggregatorStoreMode.busy;
  if (norm == 'paused_30' || norm == 'pause_30') return AggregatorStoreMode.paused30;
  if (norm == 'paused_60' || norm == 'pause_60') return AggregatorStoreMode.paused60;
  if (norm == 'emergency_close' || norm == 'closed') return AggregatorStoreMode.emergencyClose;
  return AggregatorStoreMode.normal;
}

/// Compact App Bar pill widget for desktop & tablet displaying current aggregator operational status
/// and allowing one-tap mode switching.
class AggregatorStoreStatusDropdown extends StatefulWidget {
  final bool isCompact;
  const AggregatorStoreStatusDropdown({super.key, this.isCompact = false});

  @override
  State<AggregatorStoreStatusDropdown> createState() => _AggregatorStoreStatusDropdownState();
}

class _AggregatorStoreStatusDropdownState extends State<AggregatorStoreStatusDropdown> {
  final AggregatorControlsService _controlsService = AggregatorControlsService();
  bool _isUpdating = false;

  @override
  Widget build(BuildContext context) {
    final branchFilter = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final branchId = branchFilter.effectiveSelectedBranchId(userScope.branchIds);

    if (branchId == null || branchId.isEmpty) {
      return const SizedBox.shrink();
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('Branch').doc(branchId).snapshots(),
      builder: (context, snapshot) {
        final data = snapshot.data?.data() ?? {};
        final rawStatus = data['aggregatorStoreStatus'] as String?;
        final currentMode = parseAggregatorStoreMode(rawStatus);

        final pillBg = isDark
            ? currentMode.color.withOpacity(0.18)
            : currentMode.color.withOpacity(0.12);
        final pillBorder = currentMode.color.withOpacity(0.4);

        return PopupMenuButton<AggregatorStoreMode>(
          tooltip: 'Aggregator Store Status',
          enabled: !_isUpdating,
          offset: const Offset(0, 42),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: isDark ? const Color(0xFF3C4043) : Colors.grey.shade200,
            ),
          ),
          color: isDark ? const Color(0xFF2B2C2F) : Colors.white,
          onSelected: (mode) => _handleStatusSelection(context, branchId, mode),
          itemBuilder: (context) => [
            _buildMenuItem(AggregatorStoreMode.normal, currentMode),
            _buildMenuItem(AggregatorStoreMode.busy, currentMode),
            _buildMenuItem(AggregatorStoreMode.paused30, currentMode),
            _buildMenuItem(AggregatorStoreMode.paused60, currentMode),
            _buildMenuItem(AggregatorStoreMode.emergencyClose, currentMode),
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: pillBg,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: pillBorder, width: 1.2),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isUpdating)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: currentMode.color,
                    ),
                  )
                else
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: currentMode.color,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: currentMode.color.withOpacity(0.5),
                          blurRadius: 4,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                  ),
                const SizedBox(width: 6),
                Text(
                  widget.isCompact ? currentMode.shortLabel : 'Aggregators: ${currentMode.shortLabel}',
                  style: GoogleFonts.outfit(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: currentMode.color,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: currentMode.color,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  PopupMenuItem<AggregatorStoreMode> _buildMenuItem(
    AggregatorStoreMode mode,
    AggregatorStoreMode currentMode,
  ) {
    final isSelected = mode == currentMode;
    return PopupMenuItem<AggregatorStoreMode>(
      value: mode,
      child: Row(
        children: [
          Icon(mode.icon, size: 18, color: mode.color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              mode.label,
              style: GoogleFonts.outfit(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected ? mode.color : null,
              ),
            ),
          ),
          if (isSelected)
            Icon(Icons.check_rounded, size: 16, color: mode.color),
        ],
      ),
    );
  }

  Future<void> _handleStatusSelection(
    BuildContext context,
    String branchId,
    AggregatorStoreMode mode,
  ) async {
    // Confirmation dialog
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(mode.icon, color: mode.color),
            const SizedBox(width: 8),
            Text('Set Aggregator Status', style: GoogleFonts.outfit(fontWeight: FontWeight.bold)),
          ],
        ),
        content: Text(
          'Switch aggregator operational mode to "${mode.label}" for this branch?\n\n'
          'This will update store status across connected aggregators (Talabat, Keeta) immediately.',
          style: GoogleFonts.outfit(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: mode.color),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _isUpdating = true);
    try {
      await _controlsService.updateStoreStatus(
        branchId: branchId,
        status: mode.code,
        durationMinutes: mode == AggregatorStoreMode.paused60 ? 60 : (mode == AggregatorStoreMode.paused30 ? 30 : 15),
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Aggregator status set to ${mode.label}'),
          backgroundColor: mode.color,
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to update status: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }
}

/// Helper modal sheet for mobile bottom action trigger
void showAggregatorStoreStatusSheet(BuildContext context, String branchId) {
  showModalBottomSheet(
    context: context,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => _AggregatorStatusSheetContent(branchId: branchId),
  );
}

class _AggregatorStatusSheetContent extends StatefulWidget {
  final String branchId;
  const _AggregatorStatusSheetContent({required this.branchId});

  @override
  State<_AggregatorStatusSheetContent> createState() => _AggregatorStatusSheetContentState();
}

class _AggregatorStatusSheetContentState extends State<_AggregatorStatusSheetContent> {
  final AggregatorControlsService _controlsService = AggregatorControlsService();
  bool _isUpdating = false;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('Branch').doc(widget.branchId).snapshots(),
      builder: (context, snapshot) {
        final data = snapshot.data?.data() ?? {};
        final rawStatus = data['aggregatorStoreStatus'] as String?;
        final currentMode = parseAggregatorStoreMode(rawStatus);

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade400,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Aggregator Operational Status',
                style: GoogleFonts.outfit(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Text(
                'Control real-time availability across Talabat, Keeta, and Snoonu.',
                style: GoogleFonts.outfit(fontSize: 13, color: Colors.grey),
              ),
              const SizedBox(height: 16),
              ...AggregatorStoreMode.values.map((mode) {
                final isSelected = mode == currentMode;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(mode.icon, color: mode.color),
                  title: Text(
                    mode.label,
                    style: GoogleFonts.outfit(
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                      color: isSelected ? mode.color : null,
                    ),
                  ),
                  trailing: isSelected
                      ? Icon(Icons.check_circle_rounded, color: mode.color)
                      : null,
                  onTap: _isUpdating ? null : () async {
                    setState(() => _isUpdating = true);
                    try {
                      await _controlsService.updateStoreStatus(
                        branchId: widget.branchId,
                        status: mode.code,
                        durationMinutes: mode == AggregatorStoreMode.paused60 ? 60 : 30,
                      );
                      if (!mounted) return;
                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Aggregator status set to ${mode.label}'),
                          backgroundColor: mode.color,
                        ),
                      );
                    } catch (e) {
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
                      );
                    } finally {
                      if (mounted) setState(() => _isUpdating = false);
                    }
                  },
                );
              }),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }
}
