import 'package:flutter/material.dart';

import '../services/staff/staff_service.dart';

Future<void> showAttendanceErrorDialog(
  BuildContext context,
  dynamic error, {
  String? title,
}) async {
  if (!context.mounted) return;

  var message = StaffService.displayError(error);
  final lower = message.toLowerCase();
  if (lower.contains('converted future') ||
      lower.contains('dart exception') ||
      lower.contains('legacyjavascriptobject') ||
      lower.contains('javascriptobject') ||
      lower.contains('[object') ||
      message.trim().isEmpty) {
    message =
        'Unable to complete attendance action due to a temporary connection or service interruption. Please check your connection and retry.';
  }
  final resolvedTitle = title ?? _attendanceErrorTitle(message);
  final theme = Theme.of(context);
  final isDark = theme.brightness == Brightness.dark;
  final color = _attendanceErrorColor(message);

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: isDark ? const Color(0xFF303134) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      title: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(_attendanceErrorIcon(message), color: color, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              resolvedTitle,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: theme.textTheme.titleLarge?.color,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Text(
          message,
          style: TextStyle(
            height: 1.45,
            color: theme.textTheme.bodyMedium?.color,
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          style: FilledButton.styleFrom(
            backgroundColor: color,
            foregroundColor: Colors.white,
          ),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

String _attendanceErrorTitle(String message) {
  final normalized = message.toLowerCase();
  if (normalized.contains('already clocked out') ||
      normalized.contains('already completed')) {
    return 'Attendance Already Completed';
  }
  if (normalized.contains('already clocked in') ||
      normalized.contains('open attendance session')) {
    return 'Session Already Open';
  }
  if (normalized.contains('not scheduled')) {
    return 'Not Scheduled';
  }
  if (normalized.contains('branch')) {
    return 'Branch Required';
  }
  if (normalized.contains('permission')) {
    return 'Permission Needed';
  }
  if (normalized.contains('index') || normalized.contains('setup')) {
    return 'Attendance Setup Needed';
  }
  if (normalized.contains('network') || normalized.contains('connection')) {
    return 'Connection Issue';
  }
  return 'Attendance Action Failed';
}

IconData _attendanceErrorIcon(String message) {
  final normalized = message.toLowerCase();
  if (normalized.contains('already clocked out') ||
      normalized.contains('already completed')) {
    return Icons.event_available_rounded;
  }
  if (normalized.contains('already clocked in') ||
      normalized.contains('open attendance session')) {
    return Icons.timer_rounded;
  }
  if (normalized.contains('not scheduled')) {
    return Icons.event_busy_rounded;
  }
  if (normalized.contains('branch')) {
    return Icons.store_mall_directory_rounded;
  }
  if (normalized.contains('permission')) {
    return Icons.lock_outline_rounded;
  }
  if (normalized.contains('network') || normalized.contains('connection')) {
    return Icons.wifi_off_rounded;
  }
  return Icons.info_outline_rounded;
}

Color _attendanceErrorColor(String message) {
  final normalized = message.toLowerCase();
  if (normalized.contains('already clocked out') ||
      normalized.contains('already completed')) {
    return Colors.blueGrey;
  }
  if (normalized.contains('not scheduled')) {
    return Colors.orange.shade700;
  }
  if (normalized.contains('network') || normalized.contains('connection')) {
    return Colors.amber.shade800;
  }
  return Colors.red.shade600;
}
