// lib/Screens/pos/components/kds_constants.dart

import 'package:flutter/material.dart';
import '../../../../../services/aggregators/aggregator_service.dart';

class KDSConfig {
  static const int onTimeMinutes = 10; // Green
  static const int warningMinutes = 15; // Orange
  static const int lateMinutes = 20; // Red (late)
  static const int columnsCount = 3; // 3 orders per row

  // Grid View time thresholds (Odoo Kitchen Display style)
  static const int gridFreshMinutes = 5; // Green — just arrived
  static const int gridWarningMinutes = 10; // Orange — waiting too long
  // 10+ min = Red (urgent)

  // Delayed alert threshold (configurable)
  static const int delayedAlertMinutes = 15;

  /// Color for grid tile background based on elapsed minutes
  static Color getGridTileColor(int elapsedMinutes) {
    if (elapsedMinutes >= gridWarningMinutes) {
      return const Color(0xFFE53935); // Red
    }
    if (elapsedMinutes >= gridFreshMinutes) {
      return const Color(0xFFF57C00); // Orange
    }
    return const Color(0xFF43A047); // Green
  }

  // Text sizes - Odoo style
  static const double headerMainText = 18;
  static const double headerSecondaryText = 15;
  static const double dishNameSize = 18;
  static const double dishQuantitySize = 18;
  static const double notesSize = 15;
  static const double badgeTextSize = 14;
  static const double buttonTextSize = 15;
  static const double timerTextSize = 15;
  static const double customerInfoSize = 15;

  static Color getTimerColor(int elapsedMinutes) {
    if (elapsedMinutes >= lateMinutes) return Colors.red;
    if (elapsedMinutes >= warningMinutes) return Colors.orange;
    return Colors.green;
  }

  // ✅ Order Source mappings
  static Color getSourceColor(String? source) {
    switch (source?.toLowerCase()) {
      case 'snoonu':
        return const Color(0xFFE91E63); // Pink
      case 'talabat':
        return const Color(0xFFFF6F00); // Orange
      case 'rafeeq':
        return const Color(0xFFE91E63); // Pink/Red
      case 'keeta':
        return const Color(0xFF4CAF50); // Green
      case 'pos':
        return const Color(0xFF8AB4F8);
      case 'app':
      case 'website':
        return Colors.blue;
      case 'whatsapp':
        return const Color(0xFF25D366); // WhatsApp Green
      default:
        if (AggregatorService.isKnownAggregatorSource(source)) {
          return const Color(0xFF0F9D58);
        }
        return Colors.blueGrey;
    }
  }

  static String getSourceLabel(String? source) {
    switch (source?.toLowerCase()) {
      case 'snoonu':
        return 'SNOONU';
      case 'talabat':
        return 'TALABAT';
      case 'rafeeq':
        return 'QORE DELIVERY';
      case 'keeta':
        return 'KEETA';
      case 'pos':
        return 'POS';
      case 'app':
        return 'APP';
      case 'website':
        return 'WEB';
      case 'whatsapp':
        return 'WHATSAPP';
      default:
        if (AggregatorService.isKnownAggregatorSource(source)) {
          return AggregatorService.displayNameForSource(source).toUpperCase();
        }
        return AggregatorService.normalizeSource(source).isEmpty
            ? 'APP'
            : AggregatorService.displayNameForSource(source).toUpperCase();
    }
  }

  static IconData getSourceIcon(String? source) {
    switch (source?.toLowerCase()) {
      case 'snoonu':
      case 'talabat':
      case 'rafeeq':
      case 'keeta':
        return Icons.delivery_dining;
      case 'pos':
        return Icons.point_of_sale;
      case 'website':
        return Icons.language;
      case 'whatsapp':
        return Icons.message;
      default:
        if (AggregatorService.isKnownAggregatorSource(source)) {
          return Icons.delivery_dining_rounded;
        }
        return Icons.phone_android;
    }
  }
}
