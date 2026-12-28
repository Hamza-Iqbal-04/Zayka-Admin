// lib/Screens/pos/DeliveryOrdersPanel.dart
// Delivery Orders panel — streams Snoonu & Talabat orders from Firestore

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../../main.dart';
import '../../../../constants.dart';
import '../../theme/app_theme_tokens.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../../../Widgets/BranchFilterService.dart';
import '../../../../Widgets/OrderUIComponents.dart';
import '../../../../Widgets/PrintingService.dart';
import '../../../../services/print/printer_config_service.dart';
import '../../../../Widgets/RafeeqDeliveryStatusCard.dart';
import '../../../../services/pos/pos_service.dart';
import '../../../../services/pos/pos_firestore_mutation_service.dart';
import '../../../../services/pos/pos_order_lifecycle.dart';
import '../../../../services/pos/pos_order_query_service.dart';
import '../../../../services/aggregators/aggregator_service.dart';
import '../../services/integrations/rafeeq_delivery_service.dart';
import '../../../../services/pos/pos_models.dart';
import '../../../../services/pos/payment_service.dart';
import '../../../../services/pos/pos_register_service.dart';
import '../../../../utils/currency_formatter.dart';
import '../../../../services/wallet/wallet_pos_payment_settlement.dart';
import '../../../../services/inventory/inventory_service.dart';
import '../core/ConnectionUtils.dart';
import 'pos_payment_dialog.dart';
import 'force_clear_pin_dialog.dart';
import 'components/cash_drawer_close_guard.dart';
import '../../Widgets/pos_touch_keyboard.dart';

bool _isDeliveryOrderPaymentCaptured(Map<String, dynamic> data) =>
    DeliveryOrdersBoardLogic.isOrderPaymentCaptured(data);

/// Returns a clean `Table X` label strictly for real dine-in table orders.
/// Suppresses placeholder values like `Takeaway`, `Kiosk`, `Delivery`, etc.
/// that previously rendered as confusing `T-Takeaway` / `TABLE Takeaway` tags.
String? displayablePosTableLabel(Map<String, dynamic> data) {
  final rawType = (data['Order_type'] ?? data['orderType'] ?? data['type'] ?? '')
      .toString()
      .trim();
  if (rawType.isNotEmpty && !AppConstants.isDineInOrder(rawType)) {
    return null;
  }
  final serviceMode =
      data['dineInServiceMode']?.toString().trim().toLowerCase() ?? '';
  if (serviceMode == 'counter' || serviceMode == 'counter_service') {
    return null;
  }
  final rawTable = firstNonEmptyLocal(
    data['tableNumber'],
    data['tableName'],
    data['tableId'],
  );
  if (rawTable.isEmpty) return null;
  final normalized = rawTable.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  const nonTablePlaceholders = <String>{
    'takeaway',
    'takeout',
    'pickup',
    'delivery',
    'kiosk',
    'walkin',
    'counter',
    'online',
    'none',
    'na',
    'null',
    'dinein',
  };
  if (normalized.isEmpty || nonTablePlaceholders.contains(normalized)) {
    return null;
  }
  if (rawTable.toLowerCase().startsWith('table ')) {
    return rawTable;
  }
  return 'Table $rawTable';
}

const int _staleWarningMinutes = 120;
const int _staleCriticalMinutes = 24 * 60;

double _numberOrZero(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? 0;
}

String _orderStatus(Map<String, dynamic> data) {
  return AppConstants.normalizeStatus(
    (data['status'] ?? data['orderStatus'] ?? AppConstants.statusPending)
        .toString(),
  ).toLowerCase();
}

String firstNonEmptyLocal(Object? first, [Object? second, Object? third]) {
  for (final value in <Object?>[first, second, third]) {
    final clean = value?.toString().trim() ?? '';
    if (clean.isNotEmpty && clean.toLowerCase() != 'null') return clean;
  }
  return '';
}

String _orderType(Map<String, dynamic> data) {
  return AppConstants.normalizeOrderType(
    (data['Order_type'] ?? data['orderType'] ?? data['type']).toString(),
  );
}

bool _isTerminalOrderData(Map<String, dynamic> data) {
  final status = _orderStatus(data);
  if (status == AppConstants.statusCancelled ||
      status == AppConstants.statusRefunded ||
      status == 'void' ||
      status == 'failed' ||
      status == 'rejected' ||
      status == 'completed') {
    return true;
  }

  final type = _orderType(data);
  if (type == AppConstants.orderTypeDineIn) {
    if (status == AppConstants.statusPaid) {
      return !PosOrderLifecycle.isActiveDineInTableOccupant(data);
    }
  }

  return AppConstants.isTerminalStatus(status);
}

int _valueMillis(dynamic value) {
  if (value == null) return 0;
  if (value is Timestamp) return value.millisecondsSinceEpoch;
  if (value is DateTime) return value.millisecondsSinceEpoch;
  if (value is num) return value.toInt();
  final text = value.toString().trim();
  if (text.isEmpty) return 0;
  final parsedNumber = int.tryParse(text);
  if (parsedNumber != null) return parsedNumber;
  return DateTime.tryParse(text)?.millisecondsSinceEpoch ?? 0;
}

int _orderTimestampMillis(
  Map<String, dynamic> data, {
  bool hasPendingWrites = false,
}) =>
    DeliveryOrdersBoardLogic.orderTimestampMillis(
      data,
      hasPendingWrites: hasPendingWrites,
    );

String _formatOrderTimeLabel(Map<String, dynamic> data) {
  final ms = _orderTimestampMillis(data);
  if (ms <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  final hhmm =
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  final diff = DateTime.now().difference(dt);
  if (diff.isNegative || diff.inMinutes < 1) return '$hhmm · Just now';
  if (diff.inMinutes < 60) return '$hhmm · ${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '$hhmm · ${diff.inHours}h ago';
  return '${dt.day}/${dt.month} $hhmm';
}

int _orderAgeMinutes(Map<String, dynamic> data) {
  final createdMs = _orderTimestampMillis(data);
  if (createdMs <= 0) return 0;
  final age = DateTime.now().millisecondsSinceEpoch - createdMs;
  return (age ~/ 60000).clamp(0, 999999).toInt();
}

bool _isBoardOrderTypeOrSource(
  Map<String, dynamic> data, {
  required List<AggregatorConfig> configs,
}) {
  final source = AggregatorService.sourceFromOrder(data);
  final isAggregatorOrder = AggregatorService.isAggregatorOrderData(
    data,
    configs: configs,
  );
  final type = _orderType(data);
  return isAggregatorOrder ||
      source == 'whatsapp' ||
      source == AppConstants.orderSourceWebsite ||
      source == 'web' ||
      source == 'web_app' ||
      source == AppConstants.orderSourcePos ||
      source == AppConstants.orderSourceQr ||
      source == 'qr' ||
      source == 'qr_table' ||
      source == 'kiosk' ||
      source == AppConstants.orderSourceKiosk ||
      <String>{
        AppConstants.orderTypeDelivery,
        AppConstants.orderTypePickup,
        AppConstants.orderTypeTakeaway,
        AppConstants.orderTypeDineIn,
        'kiosk',
      }.contains(type);
}

bool _isStaleOrderData(
  Map<String, dynamic> data, {
  required List<AggregatorConfig> configs,
}) {
  if (_isTerminalOrderData(data)) return false;
  if (!_isBoardOrderTypeOrSource(data, configs: configs)) return false;
  if (data['staleOrder'] == true) return true;
  return PosOrderLifecycle.isStaleOrder(
    data,
    threshold: const Duration(minutes: _staleWarningMinutes),
  );
}

String _staleAgeLabel(Map<String, dynamic> data) {
  final minutes = PosOrderLifecycle.staleElapsedMinutes(data);
  if (minutes >= PosOrderLifecycle.staleMissingTimestampMinutes) {
    return 'Stale';
  }
  if (minutes >= _staleCriticalMinutes) {
    final days = (minutes / (24 * 60)).floor();
    return '${days}d stale';
  }
  if (minutes >= 60) return '${(minutes / 60).floor()}h stale';
  return '${minutes}m stale';
}

List<String> _branchIdsFromOrderData(Map<String, dynamic> data) {
  final raw = data['branchIds'];
  if (raw is Iterable) {
    return raw
        .map((value) => value.toString().trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }
  final legacy = data['branchId']?.toString().trim();
  return legacy == null || legacy.isEmpty ? const [] : <String>[legacy];
}

String _orderSourceLabel(
  Map<String, dynamic> data, {
  required List<AggregatorConfig> configs,
}) {
  return OrderSourceUtils.labelForOrder(data, configs: configs);
}

// ── Platform & In-House Scope Filters ───────────────────────────
enum OrdersBoardScope {
  all,
  inHouseOnly,
  aggregatorsOnly,
}

enum PosInHouseOrderFilter {
  all,
  kiosk,
  dineIn,
  takeaway,
  delivery,
}

extension PosInHouseOrderFilterExt on PosInHouseOrderFilter {
  String get label {
    switch (this) {
      case PosInHouseOrderFilter.all:
        return 'All';
      case PosInHouseOrderFilter.kiosk:
        return 'Kiosk';
      case PosInHouseOrderFilter.dineIn:
        return 'Dine-In';
      case PosInHouseOrderFilter.takeaway:
        return 'Takeaway';
      case PosInHouseOrderFilter.delivery:
        return 'Delivery';
    }
  }

  IconData get icon {
    switch (this) {
      case PosInHouseOrderFilter.all:
        return Icons.receipt_long_rounded;
      case PosInHouseOrderFilter.kiosk:
        return Icons.touch_app_rounded;
      case PosInHouseOrderFilter.dineIn:
        return Icons.table_restaurant_rounded;
      case PosInHouseOrderFilter.takeaway:
        return Icons.takeout_dining_rounded;
      case PosInHouseOrderFilter.delivery:
        return Icons.delivery_dining_rounded;
    }
  }

  Color get color {
    switch (this) {
      case PosInHouseOrderFilter.all:
        return AppThemeColors.defaultPrimary;
      case PosInHouseOrderFilter.kiosk:
        return const Color(0xFFC82313);
      case PosInHouseOrderFilter.dineIn:
        return Colors.teal;
      case PosInHouseOrderFilter.takeaway:
        return const Color(0xFFFF6F00);
      case PosInHouseOrderFilter.delivery:
        return const Color(0xFF2563EB);
    }
  }
}

enum DeliveryPlatform {
  all,
  kiosk,
  needsAttention,
  pos,
  snoonu,
  talabat,
  rafeeq,
  keeta,
  website,
  whatsapp,
  takeaway,
  dineIn
}

extension DeliveryPlatformExt on DeliveryPlatform {
  String get label {
    switch (this) {
      case DeliveryPlatform.all:
        return 'All';
      case DeliveryPlatform.needsAttention:
        return 'Needs Attention';
      case DeliveryPlatform.pos:
        return 'POS';
      case DeliveryPlatform.kiosk:
        return 'Kiosk';
      case DeliveryPlatform.snoonu:
        return 'Snoonu';
      case DeliveryPlatform.talabat:
        return 'Talabat';
      case DeliveryPlatform.rafeeq:
        return 'Qore Delivery';
      case DeliveryPlatform.keeta:
        return 'Keeta';
      case DeliveryPlatform.website:
        return 'Website';
      case DeliveryPlatform.whatsapp:
        return 'WhatsApp';
      case DeliveryPlatform.takeaway:
        return 'Takeaway';
      case DeliveryPlatform.dineIn:
        return 'Dine-in';
    }
  }

  Color get color {
    switch (this) {
      case DeliveryPlatform.all:
        return AppThemeColors.defaultPrimary;
      case DeliveryPlatform.needsAttention:
        return const Color(0xFFE53935);
      case DeliveryPlatform.pos:
        return const Color(0xFF673AB7);
      case DeliveryPlatform.kiosk:
        return const Color(0xFFC82313);
      case DeliveryPlatform.snoonu:
        return const Color(0xFF00C853);
      case DeliveryPlatform.talabat:
        return const Color(0xFFFF6F00);
      case DeliveryPlatform.rafeeq:
        return const Color(0xFFE91E63);
      case DeliveryPlatform.keeta:
        return Colors.blueAccent;
      case DeliveryPlatform.website:
        return const Color(0xFF2563EB);
      case DeliveryPlatform.whatsapp:
        return const Color(0xFF25D366);
      case DeliveryPlatform.takeaway:
        return Colors.brown;
      case DeliveryPlatform.dineIn:
        return Colors.indigo;
    }
  }

  IconData get icon {
    switch (this) {
      case DeliveryPlatform.all:
        return Icons.delivery_dining;
      case DeliveryPlatform.needsAttention:
        return Icons.warning_amber_rounded;
      case DeliveryPlatform.pos:
        return Icons.point_of_sale;
      case DeliveryPlatform.kiosk:
        return Icons.touch_app_rounded;
      case DeliveryPlatform.snoonu:
        return Icons.electric_moped;
      case DeliveryPlatform.talabat:
        return Icons.moped;
      case DeliveryPlatform.rafeeq:
        return Icons.delivery_dining_rounded;
      case DeliveryPlatform.keeta:
        return Icons.shopping_bag;
      case DeliveryPlatform.website:
        return Icons.language;
      case DeliveryPlatform.whatsapp:
        return Icons.message;
      case DeliveryPlatform.takeaway:
        return Icons.takeout_dining;
      case DeliveryPlatform.dineIn:
        return Icons.restaurant;
    }
  }
}

/// Responsive split-pane geometry for [DeliveryOrdersPanel].
/// Opens order details as a right sidebar on POS/tablet/desktop widths (>= 680px)
/// and falls back to a full-screen push only on phone widths (< 680px).
class DeliveryOrdersLayoutSpec {
  final bool isPhoneOverlay;
  final bool showSidebar;
  final double sidebarWidth;

  const DeliveryOrdersLayoutSpec({
    required this.isPhoneOverlay,
    required this.showSidebar,
    required this.sidebarWidth,
  });

  static DeliveryOrdersLayoutSpec resolveForWidth(
    double availableWidth, {
    required bool hasSelection,
  }) {
    final safeWidth =
        availableWidth.isFinite && availableWidth > 0 ? availableWidth : 1024.0;
    if (safeWidth < 680) {
      return DeliveryOrdersLayoutSpec(
        isPhoneOverlay: hasSelection,
        showSidebar: false,
        sidebarWidth: safeWidth,
      );
    }

    final showSidebar = hasSelection || safeWidth >= 1180;
    final double sidebarWidth;
    if (safeWidth < 960) {
      sidebarWidth = (safeWidth * 0.45).clamp(320.0, 410.0).toDouble();
    } else if (safeWidth < 1180) {
      sidebarWidth = (safeWidth * 0.43).clamp(400.0, 460.0).toDouble();
    } else {
      sidebarWidth = (safeWidth * 0.36).clamp(430.0, 500.0).toDouble();
    }

    return DeliveryOrdersLayoutSpec(
      isPhoneOverlay: false,
      showSidebar: showSidebar,
      sidebarWidth: sidebarWidth,
    );
  }
}

/// Pure filtering, payment-status, and latest-first sorting rules for the POS order board.
class DeliveryOrdersBoardLogic {
  DeliveryOrdersBoardLogic._();

  static bool isOrderPaymentCaptured(Map<String, dynamic> data) {
    if (PosOrderLifecycle.isPartiallyPaid(data)) return false;
    final paymentStatus = data['paymentStatus']?.toString().toLowerCase();
    final status =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    return data['isPaid'] == true ||
        paymentStatus == 'paid' ||
        status == AppConstants.statusPaid ||
        status == AppConstants.statusCollected ||
        status == 'settled';
  }

  /// Resolves the accurate payment badge label and tone for an order on the POS board.
  /// Distinguishes true PREPAID (online/wallet/explicitly prepaid) from postpaid/dine-in
  /// orders that were paid at the end (`PAID` / `POSTPAID · PAID`) or are still owed
  /// (`POSTPAID`, `COD (UNPAID)`, `UNPAID`, `PARTIAL`, `REFUNDED`).
  static ({String label, Color color, IconData icon}) resolvePaymentTag(
    Map<String, dynamic> data,
  ) {
    final paymentStatus = PosOrderLifecycle.paymentStatusFromData(data);
    if (paymentStatus == PosOrderLifecycle.paymentRefunded) {
      return (
        label: 'REFUNDED',
        color: Colors.blueGrey,
        icon: Icons.undo_rounded,
      );
    }
    if (paymentStatus == PosOrderLifecycle.paymentPartial) {
      return (
        label: 'PARTIAL',
        color: Colors.deepOrange,
        icon: Icons.timelapse_rounded,
      );
    }

    final isPaid = isOrderPaymentCaptured(data);
    final orderType = PosOrderLifecycle.orderTypeFromData(data);
    final isDelivery = AppConstants.isDeliveryOrder(orderType);
    final paymentMethod = (data['paymentMethod'] ??
            (data['payment'] is Map ? (data['payment'] as Map)['method'] : null) ??
            '')
        .toString()
        .trim()
        .toLowerCase();
    final paymentTiming = (data['paymentTiming'] ??
            data['paymentType'] ??
            data['billingMode'] ??
            data['settlementType'] ??
            '')
        .toString()
        .trim()
        .toLowerCase();
    final isExplicitPrepaid = paymentTiming == 'prepaid' ||
        paymentTiming == 'pay_now' ||
        data['isPrepaid'] == true;
    final isExplicitPostpaid = paymentTiming == 'postpaid' ||
        paymentTiming == 'pay_later' ||
        data['isPostpaid'] == true;
    final isDigitalAdvanceMethod = paymentMethod == 'online' ||
        paymentMethod == 'prepaid' ||
        paymentMethod == 'apple_pay' ||
        paymentMethod == 'google_pay' ||
        paymentMethod == 'wallet' ||
        paymentMethod == 'wallet_points';
    final isAggregatorPrepaid = AggregatorService.isAggregatorOrderData(data) &&
        paymentMethod != 'cash' &&
        paymentMethod != 'cod';

    if (isPaid) {
      if (isExplicitPostpaid) {
        return (
          label: 'POSTPAID · PAID',
          color: Colors.green,
          icon: Icons.check_circle,
        );
      }
      if (isExplicitPrepaid ||
          isAggregatorPrepaid ||
          (isDigitalAdvanceMethod && orderType != AppConstants.orderTypeDineIn)) {
        return (
          label: 'PREPAID',
          color: Colors.green,
          icon: Icons.check_circle,
        );
      }
      return (
        label: 'PAID',
        color: Colors.green,
        icon: Icons.check_circle,
      );
    }

    if (isDelivery) {
      return (
        label: 'COD (UNPAID)',
        color: Colors.amber.shade800,
        icon: Icons.payments_outlined,
      );
    }
    if (PosOrderLifecycle.isUnpaidKioskOrder(data)) {
      return (
        label: 'PAY AT CASHIER',
        color: const Color(0xFFD97706),
        icon: Icons.point_of_sale_rounded,
      );
    }
    if (orderType == AppConstants.orderTypeDineIn || isExplicitPostpaid) {
      return (
        label: 'POSTPAID',
        color: Colors.amber.shade800,
        icon: Icons.receipt_long_outlined,
      );
    }
    return (
      label: 'UNPAID',
      color: Colors.amber.shade800,
      icon: Icons.payments_outlined,
    );
  }

  static int orderTimestampMillis(
    Map<String, dynamic> data, {
    bool hasPendingWrites = false,
    int? nowMillis,
  }) {
    final timestamps = data['timestamps'];
    final nestedCreatedAt = timestamps is Map ? timestamps['createdAt'] : null;
    final nestedUpdatedAt = timestamps is Map ? timestamps['updatedAt'] : null;
    final candidates = <dynamic>[
      data['timestamp'],
      data['createdAt'],
      data['createdAtMs'],
      nestedCreatedAt,
      data['placedAt'],
      data['updatedAt'],
      nestedUpdatedAt,
    ];
    for (final candidate in candidates) {
      final millis = _valueMillis(candidate);
      if (millis > 0) return millis;
    }
    if (hasPendingWrites) {
      return nowMillis ?? DateTime.now().millisecondsSinceEpoch;
    }
    return 0;
  }

  static int compareOrderData(
    Map<String, dynamic> aData,
    Map<String, dynamic> bData, {
    String aId = '',
    String bId = '',
    bool aHasPendingWrites = false,
    bool bHasPendingWrites = false,
    int? nowMillis,
  }) {
    final aTime = orderTimestampMillis(
      aData,
      hasPendingWrites: aHasPendingWrites,
      nowMillis: nowMillis,
    );
    final bTime = orderTimestampMillis(
      bData,
      hasPendingWrites: bHasPendingWrites,
      nowMillis: nowMillis,
    );
    final byTime = bTime.compareTo(aTime);
    if (byTime != 0) return byTime;
    return bId.compareTo(aId);
  }

  static int compareOrderSnapshots(
    QueryDocumentSnapshot<Map<String, dynamic>> a,
    QueryDocumentSnapshot<Map<String, dynamic>> b,
  ) {
    return compareOrderData(
      a.data(),
      b.data(),
      aId: a.id,
      bId: b.id,
      aHasPendingWrites: a.metadata.hasPendingWrites,
      bHasPendingWrites: b.metadata.hasPendingWrites,
    );
  }

  static bool _isOnlineChannel(
    Map<String, dynamic> data,
    List<AggregatorConfig> configs,
  ) {
    if (AggregatorService.isAggregatorOrderData(data, configs: configs)) {
      return true;
    }
    final src = AggregatorService.sourceFromOrder(data).trim().toLowerCase();
    return src == AppConstants.orderSourceWebsite ||
        src == 'website' ||
        src == 'web' ||
        src == 'web_app' ||
        src == 'whatsapp';
  }

  static bool matchesInHouseFilter(
    Map<String, dynamic> data, {
    required PosInHouseOrderFilter filter,
    required bool onlyUnpaid,
    required List<AggregatorConfig> configs,
  }) {
    if (_isOnlineChannel(data, configs)) {
      return false;
    }
    final status =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    if (status == AppConstants.statusCancelled ||
        status == AppConstants.statusRefunded ||
        PosOrderLifecycle.isCancelled(data)) {
      return false;
    }

    final orderType = AppConstants.normalizeOrderType(_orderType(data));
    final source = AggregatorService.sourceFromOrder(data);
    final isKiosk = source == 'kiosk' ||
        source == AppConstants.orderSourceKiosk ||
        orderType == 'kiosk';

    switch (filter) {
      case PosInHouseOrderFilter.all:
        final isInHouse = isKiosk ||
            orderType == AppConstants.orderTypeDineIn ||
            orderType == AppConstants.orderTypeTakeaway ||
            orderType == AppConstants.orderTypePickup ||
            orderType == AppConstants.orderTypeDelivery ||
            source == AppConstants.orderSourcePos ||
            source == 'pos' ||
            source == AppConstants.orderSourceQr ||
            source == 'qr' ||
            source == 'qr_table';
        if (!isInHouse) return false;
        break;
      case PosInHouseOrderFilter.kiosk:
        if (!isKiosk) return false;
        break;
      case PosInHouseOrderFilter.dineIn:
        if (isKiosk || orderType != AppConstants.orderTypeDineIn) return false;
        break;
      case PosInHouseOrderFilter.takeaway:
        if (isKiosk ||
            (orderType != AppConstants.orderTypeTakeaway &&
                orderType != AppConstants.orderTypePickup)) {
          return false;
        }
        break;
      case PosInHouseOrderFilter.delivery:
        if (isKiosk || orderType != AppConstants.orderTypeDelivery) return false;
        break;
    }

    final isPaid = isOrderPaymentCaptured(data);
    if (onlyUnpaid && isPaid) return false;
    return true;
  }

  static bool matchesFilters(
    Map<String, dynamic> data, {
    required DeliveryPlatform platform,
    String? aggregatorSourceKey,
    required bool onlyUnpaid,
    required List<AggregatorConfig> configs,
    OrdersBoardScope scope = OrdersBoardScope.all,
  }) {
    final status =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    final orderType = _orderType(data);
    final source = AggregatorService.sourceFromOrder(data);
    final isAggregatorOrder = AggregatorService.isAggregatorOrderData(
      data,
      configs: configs,
    );

    if (scope == OrdersBoardScope.inHouseOnly &&
        _isOnlineChannel(data, configs)) {
      return false;
    }
    if (scope == OrdersBoardScope.aggregatorsOnly &&
        !_isOnlineChannel(data, configs)) {
      return false;
    }

    if (aggregatorSourceKey != null && source != aggregatorSourceKey) {
      return false;
    }

    if (aggregatorSourceKey == null) {
      switch (platform) {
        case DeliveryPlatform.snoonu:
          if (source != 'snoonu') return false;
          break;
        case DeliveryPlatform.talabat:
          if (source != 'talabat') return false;
          break;
        case DeliveryPlatform.keeta:
          if (source != 'keeta') return false;
          break;
        case DeliveryPlatform.website:
          if (source != AppConstants.orderSourceWebsite &&
              source != 'web' &&
              source != 'web_app') {
            return false;
          }
          break;
        case DeliveryPlatform.rafeeq:
          if (source != 'rafeeq') return false;
          break;
        case DeliveryPlatform.pos:
          if (source != AppConstants.orderSourcePos && source != 'pos') {
            return false;
          }
          break;
        case DeliveryPlatform.kiosk:
          if (source != 'kiosk' &&
              source != AppConstants.orderSourceKiosk &&
              orderType != 'kiosk') {
            return false;
          }
          break;
        case DeliveryPlatform.needsAttention:
          if (!_isStaleOrderData(data, configs: configs)) return false;
          break;
        case DeliveryPlatform.all:
          if (!_isBoardOrderTypeOrSource(data, configs: configs)) return false;
          break;
        case DeliveryPlatform.whatsapp:
          if (source != 'whatsapp') return false;
          break;
        case DeliveryPlatform.takeaway:
          if (AppConstants.normalizeOrderType(orderType) !=
              AppConstants.orderTypeTakeaway) {
            return false;
          }
          break;
        case DeliveryPlatform.dineIn:
          if (AppConstants.normalizeOrderType(orderType) !=
              AppConstants.orderTypeDineIn) {
            return false;
          }
          break;
      }
    }

    if (status == AppConstants.statusCancelled ||
        status == AppConstants.statusRefunded ||
        PosOrderLifecycle.isCancelled(data)) {
      return false;
    }

    final isPaid = isOrderPaymentCaptured(data);
    if (onlyUnpaid && isPaid) {
      return false;
    }

    // Keep today's settled orders visible in POS so cashiers can audit and
    // print receipts after payment/aggregator handoff.
    if (isPaid ||
        AppConstants.isTerminalStatus(status) ||
        (isAggregatorOrder && status == AppConstants.statusDelivered) ||
        source == AppConstants.orderSourcePos ||
        source == 'pos') {
      return true;
    }

    return !AppConstants.isTerminalStatus(status);
  }
}

// ═══════════════════════════════════════════════════════════════════
// DeliveryOrdersPanel
// ═══════════════════════════════════════════════════════════════════
class DeliveryOrdersPanel extends StatefulWidget {
  final VoidCallback onSwitchToPos;
  const DeliveryOrdersPanel({super.key, required this.onSwitchToPos});

  @override
  State<DeliveryOrdersPanel> createState() => _DeliveryOrdersPanelState();
}

class _DeliveryOrdersPanelState extends State<DeliveryOrdersPanel> {
  final AggregatorService _aggregatorService = AggregatorService();
  PosInHouseOrderFilter _selectedInHouseFilter = PosInHouseOrderFilter.all;
  bool _onlyUnpaid = false;
  String? _selectedOrderId;
  DocumentSnapshot? _selectedOrderDoc;
  StreamSubscription<List<AggregatorConfig>>? _aggregatorConfigSubscription;
  List<AggregatorConfig> _aggregatorConfigs = const [];
  bool _isGridView = false;
  final ScrollController _gridScrollController = ScrollController();
  final ScrollController _listScrollController = ScrollController();
  String? _cachedBranchSignature;
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _cachedOrdersStream;

  @override
  void initState() {
    super.initState();
    _aggregatorConfigSubscription =
        _aggregatorService.streamConfigs().listen((configs) {
      if (!mounted) return;
      setState(() {
        _aggregatorConfigs = configs;
      });
    }, onError: (error) {
      debugPrint('⚠️ DeliveryOrdersPanel aggregator config error: $error');
    });
  }

  @override
  void dispose() {
    _aggregatorConfigSubscription?.cancel();
    _gridScrollController.dispose();
    _listScrollController.dispose();
    super.dispose();
  }

  void _scrollOrdersToTop() {
    if (_listScrollController.hasClients) {
      _listScrollController.jumpTo(0);
    }
    if (_gridScrollController.hasClients) {
      _gridScrollController.jumpTo(0);
    }
  }

  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
      _getRawOrdersStream(List<String> branchIds) {
    final cleanBranchIds = PosOrderQueryService.normalizeBranchIds(branchIds);
    if (cleanBranchIds.isEmpty) {
      _cachedBranchSignature = '';
      _cachedOrdersStream = null;
      return Stream.value(const []);
    }
    final signature = cleanBranchIds.join('|');
    if (_cachedOrdersStream == null || _cachedBranchSignature != signature) {
      _cachedBranchSignature = signature;
      _cachedOrdersStream =
          PosOrderQueryService.deliveryBoardOrdersStream(cleanBranchIds);
    }
    return _cachedOrdersStream!;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final Color cardBg = colors.surface;
    final Color glassBorder = colors.border;
    final userScope = Provider.of<UserScopeService>(context);
    final branchFilter = Provider.of<BranchFilterService>(context);
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    if (effectiveBranchIds.isEmpty) {
      return Container(
        color: cardBg,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: glassBorder)),
              ),
              child: _buildPlatformTabs(
                unpaidCount: 0,
                filterCounts: const {},
              ),
            ),
            Expanded(
              child: _buildEmptyState('No branch selected', Icons.store_outlined),
            ),
          ],
        ),
      );
    }

    return Container(
      color: cardBg,
      child: StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
        stream: _getRawOrdersStream(effectiveBranchIds),
        builder: (context, snapshot) {
          final rawDocs = snapshot.data ?? const [];
          final filterCounts = <PosInHouseOrderFilter, int>{};
          for (final filter in PosInHouseOrderFilter.values) {
            filterCounts[filter] = rawDocs
                .where(
                  (doc) => DeliveryOrdersBoardLogic.matchesInHouseFilter(
                    doc.data(),
                    filter: filter,
                    onlyUnpaid: false,
                    configs: _aggregatorConfigs,
                  ),
                )
                .length;
          }
          final unpaidMatchingCount = rawDocs
              .where(
                (doc) => DeliveryOrdersBoardLogic.matchesInHouseFilter(
                  doc.data(),
                  filter: _selectedInHouseFilter,
                  onlyUnpaid: true,
                  configs: _aggregatorConfigs,
                ),
              )
              .length;

          return Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: glassBorder)),
                ),
                child: _buildPlatformTabs(
                  unpaidCount: unpaidMatchingCount,
                  filterCounts: filterCounts,
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final layout = DeliveryOrdersLayoutSpec.resolveForWidth(
                      constraints.maxWidth,
                      hasSelection: _selectedOrderId != null,
                    );

                    final listPane = _buildOrdersListPane(
                      snapshot: snapshot,
                      effectiveBranchIds: effectiveBranchIds,
                    );

                    if (layout.isPhoneOverlay) {
                      return _buildOrderDetailView();
                    }

                    return Row(
                      children: [
                        Expanded(child: listPane),
                        if (layout.showSidebar) ...[
                          VerticalDivider(
                            width: 1,
                            thickness: 1,
                            color: glassBorder,
                          ),
                          SizedBox(
                            width: layout.sidebarWidth,
                            child: _buildOrderDetailView(),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildOrderDetailView() {
    final colors = context.appColors;
    final orderData = _selectedOrderDoc?.data() as Map<String, dynamic>? ?? {};
    if (_selectedOrderId == null ||
        _selectedOrderDoc == null ||
        PosOrderLifecycle.isCancelled(orderData)) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.receipt_long_outlined,
                size: 64, color: colors.textMuted.withValues(alpha: 0.55)),
            const SizedBox(height: 16),
            Text(
              'Select an order to view details',
              style: TextStyle(fontSize: 16, color: colors.textMuted),
            ),
          ],
        ),
      );
    }

    return _OrderDetailView(
      order: _selectedOrderDoc!,
      aggregatorConfigs: _aggregatorConfigs,
      onSwitchToPos: widget.onSwitchToPos,
      onClose: () => setState(() {
        _selectedOrderId = null;
        _selectedOrderDoc = null;
      }),
    );
  }

  // ── In-House Order Type Toggle (matches POS top toggle) ────────
  Widget _buildPlatformTabs({
    required int unpaidCount,
    required Map<PosInHouseOrderFilter, int> filterCounts,
  }) {
    final colors = context.appColors;

    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Container(
              key: const ValueKey('pos-orders-type-toggle'),
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.border.withValues(alpha: 0.7)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < PosInHouseOrderFilter.values.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    _buildInHouseToggleButton(
                      PosInHouseOrderFilter.values[i],
                      count: filterCounts[PosInHouseOrderFilter.values[i]] ?? 0,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        _buildUnpaidFilterChip(unpaidCount: unpaidCount),
        const SizedBox(width: 8),
        // Layout Toggle
        Container(
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildLayoutToggleButton(
                icon: Icons.list_rounded,
                isSelected: !_isGridView,
                onTap: () => setState(() => _isGridView = false),
              ),
              _buildLayoutToggleButton(
                icon: Icons.grid_view_rounded,
                isSelected: _isGridView,
                onTap: () => setState(() => _isGridView = true),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildInHouseToggleButton(
    PosInHouseOrderFilter filter, {
    required int count,
  }) {
    final colors = context.appColors;
    final isSelected = _selectedInHouseFilter == filter;
    final activeColor = filter.color;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: isSelected ? activeColor : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey('pos-orders-filter-${filter.name}'),
          onTap: () {
            setState(() {
              _selectedInHouseFilter = filter;
              _selectedOrderId = null;
              _selectedOrderDoc = null;
            });
            _scrollOrdersToTop();
          },
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  filter.icon,
                  size: 15,
                  color: isSelected ? Colors.white : colors.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  filter.label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                    letterSpacing: 0.4,
                    color: isSelected ? Colors.white : colors.textSecondary,
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? Colors.white.withValues(alpha: 0.22)
                        : colors.surface,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isSelected
                          ? Colors.transparent
                          : colors.border,
                    ),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: isSelected ? Colors.white : colors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnpaidFilterChip({required int unpaidCount}) {
    final colors = context.appColors;
    final activeColor = Colors.amber.shade800;
    final isSelected = _onlyUnpaid;

    return Tooltip(
      message: isSelected
          ? 'Showing unpaid orders only (combines with selected filter)'
          : 'Filter to unpaid orders (combines with selected filter)',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('pos-orders-unpaid-filter'),
          onTap: () {
            setState(() {
              _onlyUnpaid = !_onlyUnpaid;
            });
            _scrollOrdersToTop();
          },
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: isSelected
                  ? Colors.amber.withValues(alpha: 0.16)
                  : colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSelected ? activeColor : colors.border,
                width: isSelected ? 2.0 : 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.payments_outlined,
                  size: 18,
                  color: isSelected ? activeColor : colors.textMuted,
                ),
                const SizedBox(width: 6),
                Text(
                  'Unpaid',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                    color: isSelected ? activeColor : colors.textSecondary,
                  ),
                ),
                if (unpaidCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? activeColor
                          : Colors.amber.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$unpaidCount',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: isSelected ? Colors.white : Colors.amber.shade900,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLayoutToggleButton({
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final colors = context.appColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? colors.primary.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(
          icon,
          size: 20,
          color: isSelected ? colors.primary : colors.textMuted,
        ),
      ),
    );
  }

  // ── Orders List ────────────────────────────────────────────────
  Widget _buildOrdersListPane({
    required AsyncSnapshot<List<QueryDocumentSnapshot<Map<String, dynamic>>>>
        snapshot,
    required List<String> effectiveBranchIds,
  }) {
    if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
      return _buildLoadingState();
    }

    if (snapshot.hasError) {
      LargeScreenErrorState.logTechnical(
        'DeliveryOrdersPanel.ordersStream',
        snapshot.error,
      );
      return _buildErrorState(
        'Refresh delivery orders. If the board still does not load, contact an admin.',
      );
    }

    final rawDocs = snapshot.data ?? const [];
    final orders = rawDocs
        .where(
          (doc) => DeliveryOrdersBoardLogic.matchesInHouseFilter(
            doc.data(),
            filter: _selectedInHouseFilter,
            onlyUnpaid: _onlyUnpaid,
            configs: _aggregatorConfigs,
          ),
        )
        .toList(growable: true)
      ..sort(DeliveryOrdersBoardLogic.compareOrderSnapshots);

    if (_selectedOrderId != null) {
      final matchingDoc =
          orders.where((d) => d.id == _selectedOrderId).firstOrNull;
      if (matchingDoc == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _selectedOrderId != null) {
            setState(() {
              _selectedOrderId = null;
              _selectedOrderDoc = null;
            });
          }
        });
      } else {
        _selectedOrderDoc = matchingDoc;
      }
    }

    Widget listContent;
    if (orders.isEmpty) {
      final baseLabel = _selectedInHouseFilter == PosInHouseOrderFilter.all
          ? (_onlyUnpaid ? '' : 'in-house')
          : _selectedInHouseFilter.label;
      final emptyMessage = _onlyUnpaid
          ? (baseLabel.isEmpty
              ? 'No unpaid orders'
              : 'No unpaid $baseLabel orders')
          : 'No active $baseLabel orders';
      listContent = Expanded(
        child: _buildEmptyState(
          emptyMessage,
          _onlyUnpaid ? Icons.payments_outlined : _selectedInHouseFilter.icon,
        ),
      );
    } else if (_isGridView) {
      listContent = Expanded(
        child: LayoutBuilder(
          builder: (context, gridConstraints) {
            final gridWidth = gridConstraints.maxWidth;
            // Deterministic card height tuned for 1024×768 and widescreen POS
            final cols = gridWidth < 400 ? 1 : (gridWidth < 720 ? 2 : 3);
            const mainAxisExtent = 186.0;
            return Scrollbar(
              controller: _gridScrollController,
              thumbVisibility: true,
              interactive: true,
              thickness: 10,
              radius: const Radius.circular(8),
              child: GridView.builder(
                controller: _gridScrollController,
                primary: false,
                padding: EdgeInsets.all(cols <= 2 ? 12 : 14),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  mainAxisExtent: mainAxisExtent,
                ),
                itemCount: orders.length,
                itemBuilder: (context, index) {
                  final doc = orders[index];
                  final data = doc.data();
                  final isSelected = _selectedOrderId == doc.id;

                  return InkWell(
                    onTap: () => setState(() {
                      _selectedOrderId = doc.id;
                      _selectedOrderDoc = doc;
                    }),
                    child: _DeliveryOrderGridCard(
                      orderId: doc.id,
                      data: data,
                      aggregatorConfigs: _aggregatorConfigs,
                      isSelected: isSelected,
                    ),
                  );
                },
              ),
            );
          },
        ),
      );
    } else {
      listContent = Expanded(
        child: Scrollbar(
          controller: _listScrollController,
          thumbVisibility: true,
          interactive: true,
          thickness: 10,
          radius: const Radius.circular(8),
          child: ListView.builder(
            controller: _listScrollController,
            primary: false,
            padding: const EdgeInsets.all(12),
            itemCount: orders.length,
            itemBuilder: (context, index) {
              final doc = orders[index];
              final data = doc.data();
              final isSelected = _selectedOrderId == doc.id;

              return InkWell(
                onTap: () => setState(() {
                  _selectedOrderId = doc.id;
                  _selectedOrderDoc = doc;
                }),
                child: _DeliveryOrderCard(
                  orderId: doc.id,
                  data: data,
                  branchIds: effectiveBranchIds,
                  aggregatorConfigs: _aggregatorConfigs,
                  isSelected: isSelected,
                ),
              );
            },
          ),
        ),
      );
    }

    return Column(
      children: [
        listContent,
      ],
    );
  }

  // ── Loading State ──────────────────────────────────────────────
  Widget _buildLoadingState() {
    final colors = context.appColors;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 40,
            height: 40,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: _selectedInHouseFilter.color,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Loading orders...',
            style: TextStyle(fontSize: 14, color: colors.textMuted),
          ),
        ],
      ),
    );
  }

  // ── Empty State ────────────────────────────────────────────────
  Widget _buildEmptyState(String message, IconData icon) {
    final colors = context.appColors;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 48, color: colors.textMuted),
          ),
          const SizedBox(height: 20),
          Text(
            message,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Orders from configured aggregators\nwill appear here in real-time',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: colors.textMuted),
          ),
        ],
      ),
    );
  }

  // ── Error State ────────────────────────────────────────────────
  Widget _buildErrorState(String error) {
    final colors = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: colors.danger.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.error_outline, size: 40, color: colors.danger),
            ),
            const SizedBox(height: 20),
            Text(
              'Failed to load orders',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              error,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: colors.textMuted),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: () {
                _cachedOrdersStream = null;
                setState(() {});
              },
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Retry'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppThemeColors.defaultPrimary,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// Delivery Order Card
// ═══════════════════════════════════════════════════════════════════
class _DeliveryOrderCard extends StatefulWidget {
  final String orderId;
  final Map<String, dynamic> data;
  final List<String> branchIds;
  final List<AggregatorConfig> aggregatorConfigs;
  final bool isSelected;

  const _DeliveryOrderCard({
    required this.orderId,
    required this.data,
    required this.branchIds,
    required this.aggregatorConfigs,
    this.isSelected = false,
  });

  @override
  State<_DeliveryOrderCard> createState() => _DeliveryOrderCardState();
}

class _DeliveryOrderCardState extends State<_DeliveryOrderCard> {

  String get _status => AppConstants.normalizeStatus(
      widget.data['status']?.toString() ?? AppConstants.statusPending);

  Color get _platformColor {
    return OrderSourceUtils.colorForOrder(
      widget.data,
      configs: widget.aggregatorConfigs,
    );
  }

  String get _platformLabel {
    return OrderSourceUtils.labelForOrder(
      widget.data,
      configs: widget.aggregatorConfigs,
      uppercase: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final orderNumber = OrderNumberHelper.formatShortFromOrder(
      widget.data,
      orderId: widget.orderId,
    );
    final customerName = widget.data['customerName']?.toString() ?? 'Customer';
    final customerPhone = widget.data['customerPhone']?.toString().trim() ?? '';
    final totalAmount = _numberOrZero(widget.data['totalAmount']);
    final tableNum = displayablePosTableLabel(widget.data);
    final pagerNum = PosOrderLifecycle.pagerNumberFromData(widget.data);
    final isStale = _isStaleOrderData(
      widget.data,
      configs: widget.aggregatorConfigs,
    );
    final timeLabel = _formatOrderTimeLabel(widget.data);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: widget.isSelected
            ? colors.primary.withValues(alpha: 0.12)
            : colors.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: widget.isSelected ? colors.primary : colors.border,
          width: widget.isSelected ? 1.5 : 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Left: Info
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '#$orderNumber',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                    if (tableNum != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.indigo.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          tableNum,
                          style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: Colors.indigo),
                        ),
                      )
                    else if (pagerNum != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0EA5E9).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'Pager #$pagerNum',
                          style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0284C7)),
                        ),
                      ),
                    _buildPaymentTag(widget.data),
                    _buildSourceBadge(),
                    if (isStale) _buildStaleChip(),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        customerName,
                        style:
                            TextStyle(color: colors.textSecondary, fontSize: 13),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (timeLabel.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(
                        timeLabel,
                        style: TextStyle(
                          color: colors.textMuted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
                if (customerPhone.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Row(
                      children: [
                        Icon(Icons.phone_rounded,
                            size: 12, color: colors.textMuted),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            customerPhone,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (RafeeqDeliveryService.isRafeeqOrder(
                  widget.data,
                  configs: widget.aggregatorConfigs,
                )) ...[
                  const SizedBox(height: 8),
                  RafeeqDeliveryStatusCard(
                    orderId: widget.orderId,
                    orderData: widget.data,
                    aggregatorConfigs: widget.aggregatorConfigs,
                    compact: true,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          // Right: Status & Price
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${AppConstants.currencySymbol}${totalAmount.toStringAsFixed(2)}',
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15.5,
                    color: colors.primary),
              ),
              const SizedBox(height: 4),
              _buildStatusBadge(),
              if (widget.data['offlineSyncStatus'] == 'pending_upload' ||
                  widget.data['offlineUpdated'] == true ||
                  (widget.data['offlineCreated'] == true &&
                      widget.data['offlineSyncStatus'] != 'synced')) ...[
                const SizedBox(height: 4),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: Colors.amber.shade700.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cloud_off_rounded,
                          size: 10, color: Colors.amber.shade800),
                      const SizedBox(width: 3),
                      Text(
                        'PENDING SYNC',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          color: Colors.amber.shade800,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSourceBadge() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 120),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: _platformColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: _platformColor.withValues(alpha: 0.2)),
      ),
      child: Text(
        _platformLabel,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: _platformColor,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildStaleChip() {
    final minutes = _orderAgeMinutes(widget.data);
    final color =
        minutes >= _staleCriticalMinutes ? Colors.red : Colors.deepOrange;
    return Container(
      constraints: const BoxConstraints(maxWidth: 120),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Text(
        _staleAgeLabel(widget.data).toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  Widget _buildStatusBadge() {
    final displayText = AppConstants.getStatusDisplayText(_status);
    Color badgeColor;
    switch (_status) {
      case AppConstants.statusPending:
        badgeColor = Colors.orange;
        break;
      case AppConstants.statusPreparing:
        badgeColor = Colors.blue;
        break;
      case AppConstants.statusPrepared:
        badgeColor = Colors.green;
        break;
      case AppConstants.statusDelivered:
        badgeColor = Colors.green.shade700;
        break;
      case AppConstants.statusRiderAssigned:
      case AppConstants.statusPickedUp:
      case AppConstants.statusPickedUpLegacy:
        badgeColor = Colors.teal;
        break;
      case AppConstants.statusPaid:
      case AppConstants.statusCollected:
        badgeColor = AppThemeColors.defaultPrimary;
        break;
      default:
        badgeColor = Colors.grey;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: badgeColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: badgeColor.withValues(alpha: 0.3)),
      ),
      child: Text(
        displayText,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: badgeColor,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _buildPaymentTag(Map<String, dynamic> data) {
    final tag = DeliveryOrdersBoardLogic.resolvePaymentTag(data);
    final isAmber = tag.color == Colors.amber.shade800;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: tag.color.withValues(alpha: isAmber ? 0.12 : 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: isAmber
              ? Colors.amber.shade700.withValues(alpha: 0.4)
              : tag.color.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            tag.icon,
            size: 11,
            color: tag.color,
          ),
          const SizedBox(width: 4),
          Text(
            tag.label,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.bold,
              color: isAmber ? Colors.amber.shade900 : tag.color,
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// _OrderDetailView
// ═══════════════════════════════════════════════════════════════════
class _OrderDetailView extends StatefulWidget {
  final DocumentSnapshot order;
  final List<AggregatorConfig> aggregatorConfigs;
  final VoidCallback onClose;
  final VoidCallback onSwitchToPos;

  const _OrderDetailView({
    required this.order,
    required this.aggregatorConfigs,
    required this.onClose,
    required this.onSwitchToPos,
  });

  @override
  State<_OrderDetailView> createState() => _OrderDetailViewState();
}

class _OrderDetailViewState extends State<_OrderDetailView> {
  bool _isUpdating = false;
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot>(
      stream: FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(widget.order.id)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          LargeScreenErrorState.logTechnical(
            'DeliveryOrdersPanel.orderDetail',
            snapshot.error,
          );
          return _buildDetailNotice(
            icon: Icons.warning_amber_rounded,
            title: 'Order could not be loaded',
            message:
                'Refresh this order. If delivery details still do not load, contact an admin.',
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final doc = snapshot.data!;
        if (!doc.exists) {
          return _buildDetailNotice(
            icon: Icons.receipt_long_outlined,
            title: 'Order no longer available',
            message:
                'This order was deleted or moved by another device. Select another order to continue.',
          );
        }
        final data = doc.data() as Map<String, dynamic>? ?? {};
        final orderNum = OrderNumberHelper.formatShortFromOrder(
          data,
          orderId: doc.id,
        );
        final status = data['status']?.toString() ?? 'pending';
        final items = _safeOrderItems(data);
        final total = _numberOrZero(data['totalAmount']);
        final orderType = _orderType(data);
        final aggregatorCharge = AggregatorService.calculateOrderCharge(
          data,
          configs: widget.aggregatorConfigs,
        );
        final colors = context.appColors;

        final userScope = context.read<UserScopeService>();
        final canManageOrder = PosService.canApproveCancellation(userScope);
        final isStale = _isStaleOrderData(
          data,
          configs: widget.aggregatorConfigs,
        );
        final hasTable = firstNonEmptyLocal(
          data['tableId'],
          data['tableName'],
          data['tableNumber'],
        ).isNotEmpty;
        final showStaleActions =
            canManageOrder && isStale && !_isTerminalOrderData(data);

        return LayoutBuilder(
          builder: (context, detailConstraints) {
            final compactDetail = detailConstraints.maxWidth < 450;
            final bodyPadding = EdgeInsets.all(compactDetail ? 16 : 24);
            return Container(
              color: colors.surface,
              child: Column(
                children: [
                  // Header
                  _buildHeader(context, orderNum, compact: compactDetail),
                  Expanded(
                    child: Scrollbar(
                      controller: _scrollController,
                      thumbVisibility: true,
                      interactive: true,
                      thickness: 10,
                      radius: const Radius.circular(8),
                      child: SingleChildScrollView(
                        controller: _scrollController,
                        padding: bodyPadding,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 500),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildStatusBanner(status, orderType),
                                const SizedBox(height: 12),
                                _buildSourceContextStrip(data, orderType),
                                if (_isStaleOrderData(
                                  data,
                                  configs: widget.aggregatorConfigs,
                                )) ...[
                                  const SizedBox(height: 12),
                                  _buildStaleOrderBanner(data),
                                ],
                                if (showStaleActions) ...[
                                  const SizedBox(height: 12),
                                  _buildStaleResolutionActions(
                                    context: context,
                                    doc: doc,
                                    data: data,
                                    canCancelUnpaid:
                                        !_isDeliveryOrderPaymentCaptured(data) &&
                                            !PosOrderLifecycle.isPartiallyPaid(data),
                                    canForceClear: orderType ==
                                            AppConstants.orderTypeDineIn &&
                                        hasTable,
                                  ),
                                ],
                                if (aggregatorCharge.isAggregator) ...[
                                  const SizedBox(height: 12),
                                  _buildAggregatorSettlementStrip(
                                      aggregatorCharge),
                                ],
                                if (RafeeqDeliveryService.isRafeeqOrder(
                                  data,
                                  configs: widget.aggregatorConfigs,
                                )) ...[
                                  const SizedBox(height: 12),
                                  RafeeqDeliveryStatusCard(
                                    orderId: doc.id,
                                    orderData: data,
                                    aggregatorConfigs: widget.aggregatorConfigs,
                                  ),
                                ],
                                SizedBox(height: compactDetail ? 18 : 24),
                                _buildSectionTitle('Items'),
                                const SizedBox(height: 10),
                                if (items.isEmpty)
                                  _buildEmptyItemsNotice()
                                else
                                  ...items.map((item) => _buildItemRow(item)),
                                Divider(height: compactDetail ? 28 : 40),
                                _buildTotalRow(total),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Footer actions
                  _buildFooter(
                    context,
                    doc,
                    data,
                    compactDetail: compactDetail,
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  List<Map<String, dynamic>> _safeOrderItems(Map<String, dynamic> data) {
    final raw = data['items'] ?? data['orderItems'] ?? data['cartItems'];
    if (raw is! Iterable) return const [];
    return raw
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }

  Widget _buildDetailNotice({
    required IconData icon,
    required String title,
    required String message,
  }) {
    final colors = context.appColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 56, color: colors.warning),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary, fontSize: 13),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: widget.onClose,
              icon: const Icon(Icons.arrow_back),
              label: const Text('Back to orders'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    String orderNum, {
    bool compact = false,
  }) {
    final colors = context.appColors;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 14 : 20,
        vertical: compact ? 8 : 10,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Order #$orderNum',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: compact ? 16.5 : 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: widget.onClose,
                tooltip: 'Close details',
                icon: const Icon(Icons.close, size: 22),
                color: colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBanner(String status, String orderType) {
    final color = StatusUtils.getColor(status);
    final text = StatusUtils.getDisplayText(status, orderType: orderType);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, color: color, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CURRENT STATUS',
                  style: TextStyle(
                    color: color.withValues(alpha: 0.6),
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: TextStyle(
                    color: color,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSourceContextStrip(
    Map<String, dynamic> data,
    String orderType,
  ) {
    final colors = context.appColors;
    final chips = <Widget>[
      _detailChip(
        icon: Icons.storefront_outlined,
        label: _orderSourceLabel(data, configs: widget.aggregatorConfigs),
      ),
      _detailChip(
        icon: orderType == AppConstants.orderTypeDineIn
            ? Icons.table_restaurant_outlined
            : orderType == AppConstants.orderTypeTakeaway
                ? Icons.takeout_dining_outlined
                : Icons.delivery_dining_outlined,
        label: orderType.replaceAll('_', ' ').toUpperCase(),
      ),
    ];

    final tableLabel = displayablePosTableLabel(data);
    if (tableLabel != null) {
      chips.add(_detailChip(
        icon: Icons.event_seat_outlined,
        label: tableLabel,
      ));
    } else {
      final pagerNum = PosOrderLifecycle.pagerNumberFromData(data);
      if (pagerNum != null) {
        chips.add(_detailChip(
          icon: Icons.vibration_rounded,
          label: 'Pager #$pagerNum',
        ));
      } else if (PosOrderLifecycle.isCounterDineInOrder(data)) {
        chips.add(_detailChip(
          icon: Icons.confirmation_number_outlined,
          label: 'Counter / Tray',
        ));
      }
    }

    final customer = firstNonEmptyLocal(
      data['customerName'],
      data['customer'] is Map ? data['customer']['name'] : null,
      data['customerInfo'] is Map ? data['customerInfo']['name'] : null,
    );
    if (customer.isNotEmpty) {
      chips.add(_detailChip(icon: Icons.person_outline, label: customer));
    }

    final customerPhone = firstNonEmptyLocal(
      data['customerPhone'],
      data['phone'],
      data['customer'] is Map ? data['customer']['phone'] : null,
    );
    if (customerPhone.isNotEmpty) {
      chips.add(_detailChip(icon: Icons.phone_outlined, label: customerPhone));
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: chips,
      ),
    );
  }

  Widget _detailChip({required IconData icon, required String label}) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.primary.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: colors.primary),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStaleOrderBanner(Map<String, dynamic> data) {
    final colors = context.appColors;
    final minutes = _orderAgeMinutes(data);
    final isCritical = minutes >= _staleCriticalMinutes;
    final color = isCritical ? colors.danger : colors.warning;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: color, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              isCritical
                  ? 'Critical abandoned order. It has been open for ${_staleAgeLabel(data)} and must be paid, delivered, cancelled, or force-cleared by a manager.'
                  : 'Needs attention. This order has been open for ${_staleAgeLabel(data)} and should be resolved before it blocks operations.',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyItemsNotice() {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.warning.withValues(alpha: 0.24)),
      ),
      child: Text(
        'No item lines were found on this order. You can still print or resolve the order, but verify it before collection.',
        style: TextStyle(color: colors.textPrimary, fontSize: 13),
      ),
    );
  }

  Widget _buildAggregatorSettlementStrip(AggregatorOrderCharge charge) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF0F9D58).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: const Color(0xFF0F9D58).withValues(alpha: 0.22)),
      ),
      child: Row(
        children: [
          const Icon(Icons.hub_outlined, color: Color(0xFF0F9D58), size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  charge.displayName.toUpperCase(),
                  style: const TextStyle(
                    color: Color(0xFF0F9D58),
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Text(
                  '${charge.usesAggregatorRider ? 'Aggregator rider' : 'Own rider'} · Deduction ${AppConstants.currencySymbol}${charge.totalAggregatorDeduction.toStringAsFixed(2)}',
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodySmall?.color,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    final colors = context.appColors;
    return Text(
      title.toUpperCase(),
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.bold,
        color: colors.textMuted,
        letterSpacing: 1,
      ),
    );
  }

  Widget _buildItemRow(Map<String, dynamic> item) {
    final colors = context.appColors;
    final name = item['name']?.toString() ?? 'Item';
    final qty = item['quantity'] ?? 1;
    final total = _numberOrZero(item['total']);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text('Qty: $qty',
                    style: TextStyle(fontSize: 12, color: colors.textMuted)),
              ],
            ),
          ),
          Text(
            '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTotalRow(double total) {
    final colors = context.appColors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            'TOTAL AMOUNT',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: colors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(
    BuildContext context,
    DocumentSnapshot doc,
    Map<String, dynamic> data, {
    bool compactDetail = false,
  }) {
    String? nextStatus;
    String statusLabel = '';
    Color statusColor = Colors.green;
    IconData statusIcon = Icons.check;

    final status =
        AppConstants.normalizeStatus(data['status']?.toString()).toLowerCase();
    final normalizedOrderType = _orderType(data);
    final source = AggregatorService.sourceFromOrder(data);
    final aggregatorCharge = AggregatorService.calculateOrderCharge(
      data,
      configs: widget.aggregatorConfigs,
    );
    final usesAggregatorRider = aggregatorCharge.isThirdPartyRiderFlow;
    final rafeeqExternalStatus = RafeeqDeliveryService.externalStatus(data);
    final isRafeeqApiActive = RafeeqDeliveryService.isRafeeqOrder(
          data,
          configs: widget.aggregatorConfigs,
        ) &&
        RafeeqDeliveryService.hasExternalDelivery(data) &&
        !const {'completed', 'cancelled', 'failed'}
            .contains(rafeeqExternalStatus);

    // Check if it's an ongoing dine-in, takeaway, or kiosk order that is NOT paid
    final isPaid = _isDeliveryOrderPaymentCaptured(data);
    final isKioskOrder = source == 'kiosk' ||
        source == AppConstants.orderSourceKiosk ||
        normalizedOrderType == 'kiosk';
    final isOngoing = (normalizedOrderType == AppConstants.orderTypeDineIn ||
            normalizedOrderType == AppConstants.orderTypeTakeaway ||
            isKioskOrder) &&
        !AppConstants.isTerminalStatus(status) &&
        !isPaid;

    // Aggregators usually don't have "LOAD ORDER" as they flow through third-party settlement.
    final isAggregator = AggregatorService.isAggregatorOrderData(
      data,
      configs: widget.aggregatorConfigs,
    );
    final showLoadOrder = isOngoing && !isAggregator;

    final isKioskUnpaid = PosOrderLifecycle.isUnpaidKioskOrder(data) ||
        (isKioskOrder && !isPaid && data['status'] == AppConstants.statusPending);

    if (isKioskUnpaid) {
      // Kiosk pay-at-cashier flow: cashier collects payment first;
      // receipt prints and order moves straight to preparing.
      nextStatus = AppConstants.statusPreparing;
      statusLabel = 'PAY & PREPARE';
      statusColor = const Color(0xFF16A34A);
      statusIcon = Icons.point_of_sale_rounded;
    } else if (status == AppConstants.statusPending) {
      nextStatus = AppConstants.statusPreparing;
      statusLabel = 'ACCEPT ORDER';
      statusColor = Colors.green;
      statusIcon = Icons.check_circle;
    } else if (status == AppConstants.statusPreparing) {
      nextStatus = AppConstants.statusPrepared;
      statusLabel = 'MARK AS READY';
      statusColor = Colors.blue;
      statusIcon = Icons.kitchen;
    } else if (status == AppConstants.statusPrepared) {
      final isAggregatorPickup = isAggregator &&
          (normalizedOrderType == AppConstants.orderTypeTakeaway ||
              normalizedOrderType == AppConstants.orderTypePickup);
      if (isAggregatorPickup) {
        nextStatus = AppConstants.statusCollected;
        statusLabel = isPaid ? 'HAND TO CUSTOMER' : 'HAND OFF (COLLECT)';
        statusColor = isPaid ? Colors.green.shade700 : Colors.orange.shade700;
        statusIcon = Icons.shopping_bag_outlined;
      } else if (usesAggregatorRider) {
        nextStatus = AppConstants.statusPickedUp;
        statusLabel = 'HAND TO AGGREGATOR RIDER';
        statusColor = const Color(0xFF1565C0);
        statusIcon = Icons.handshake_outlined;
      } else if (normalizedOrderType == AppConstants.orderTypeDineIn &&
          !isAggregator) {
        nextStatus = AppConstants.statusServed;
        statusLabel = 'MARK SERVED';
        statusColor = Colors.green.shade600;
        statusIcon = Icons.restaurant_menu;
      } else if ((normalizedOrderType == AppConstants.orderTypeTakeaway ||
              normalizedOrderType == AppConstants.orderTypePickup) &&
          !isAggregator) {
        nextStatus = AppConstants.statusCollected;
        statusLabel = isPaid ? 'HAND TO CUSTOMER' : 'HAND OFF (COLLECT)';
        statusColor = isPaid ? Colors.green.shade700 : Colors.orange.shade700;
        statusIcon = Icons.shopping_bag_outlined;
      } else {
        final hasRider = (data['riderId'] ?? '').toString().isNotEmpty;
        if (hasRider) {
          nextStatus = AppConstants.statusPickedUp;
          statusLabel = 'HAND TO RIDER';
          statusColor = Colors.orange;
          statusIcon = Icons.local_shipping;
        } else {
          nextStatus = AppConstants.statusDelivered;
          statusLabel = (!isPaid && !isAggregator)
              ? 'MARK DELIVERED (COLLECT)'
              : 'MARK DELIVERED';
          statusColor = (!isPaid && !isAggregator)
              ? Colors.orange.shade700
              : Colors.green.shade700;
          statusIcon = Icons.done_all;
        }
      }
    } else if (status == AppConstants.statusRiderAssigned) {
      nextStatus = AppConstants.statusPickedUp;
      statusLabel = 'HAND TO RIDER';
      statusColor = Colors.orange;
      statusIcon = Icons.local_shipping;
    } else if (status == AppConstants.statusPickedUp) {
      nextStatus = AppConstants.statusDelivered;
      statusLabel = (!isPaid && !isAggregator)
          ? 'MARK DELIVERED (COLLECT)'
          : 'MARK DELIVERED';
      statusColor = (!isPaid && !isAggregator)
          ? Colors.orange.shade700
          : Colors.green.shade700;
      statusIcon = Icons.done_all;
    }

    final buttonHeight = compactDetail ? 48.0 : 56.0;
    final gap = compactDetail ? 8.0 : 12.0;
    final labelSize = compactDetail ? 13.5 : 15.5;
    final iconSize = compactDetail ? 20.0 : 24.0;

    Widget? statusButton;
    if (nextStatus != null) {
      statusButton = SizedBox(
        height: buttonHeight,
        child: ElevatedButton.icon(
          onPressed: _isUpdating
              ? null
              : () async {
                  if (isKioskUnpaid) {
                    await _collectPaymentForOrder(
                      doc,
                      targetStatus: AppConstants.statusPreparing,
                    );
                  } else if ((normalizedOrderType == AppConstants.orderTypeTakeaway ||
                          normalizedOrderType ==
                              AppConstants.orderTypePickup) &&
                      !isPaid &&
                      nextStatus == AppConstants.statusCollected) {
                    await _collectPaymentForOrder(
                      doc,
                      targetStatus: AppConstants.statusCollected,
                    );
                  } else if (normalizedOrderType ==
                          AppConstants.orderTypeDelivery &&
                      !isPaid &&
                      !isAggregator &&
                      !usesAggregatorRider &&
                      nextStatus == AppConstants.statusDelivered) {
                    await _collectPaymentForOrder(
                      doc,
                      targetStatus: AppConstants.statusDelivered,
                    );
                  } else {
                    final updated = await _updateOrderStatus(doc, nextStatus!);
                    if (updated &&
                        nextStatus == AppConstants.statusPreparing &&
                        mounted) {
                      if (PrinterConfigService.instance.autoPrintKotOnAccept) {
                        unawaited(PrintingService.printKOT(context, doc));
                      }
                      // Customer receipt prints ONLY after payment is captured
                      // (via autoPrintReceiptAfterPayment), never on accept.
                    }
                  }
                },
          icon: _isUpdating
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Icon(statusIcon, size: iconSize),
          label: Text(
            statusLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: labelSize,
              fontWeight: FontWeight.bold,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: statusColor,
            foregroundColor: Colors.white,
            padding: EdgeInsets.symmetric(horizontal: compactDetail ? 10 : 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      );
    }

    Widget? loadButton;
    if (showLoadOrder) {
      loadButton = SizedBox(
        height: buttonHeight,
        child: ElevatedButton.icon(
          onPressed: _isUpdating ? null : () => _handleLoadOrder(doc),
          icon: Icon(
            isKioskUnpaid ? Icons.point_of_sale_rounded : Icons.open_in_new,
            size: iconSize,
          ),
          label: Text(
            isKioskUnpaid ? 'LOAD & TENDER' : 'LOAD ORDER',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: labelSize,
              fontWeight: FontWeight.bold,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: isKioskUnpaid
                ? const Color(0xFFD97706)
                : AppThemeColors.defaultPrimary,
            foregroundColor: Colors.white,
            padding: EdgeInsets.symmetric(horizontal: compactDetail ? 10 : 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      );
    }

    final kotButton = _actionIconButton(
      icon: Icons.print,
      tooltip: 'Print KOT',
      onTap: () => PrintingService.printKOT(context, doc, forceReprint: true),
      size: buttonHeight,
    );
    final invoiceButton = _actionIconButton(
      icon: Icons.receipt_long,
      tooltip: 'Print Invoice',
      onTap: () => PrintingService.printReceipt(context, doc),
      color: Colors.green,
      size: buttonHeight,
    );

    final stackTwoRows =
        compactDetail && statusButton != null && loadButton != null;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compactDetail ? 12 : 16,
        vertical: compactDetail ? 10 : 12,
      ),
      decoration: BoxDecoration(
        color: context.appColors.surface,
        border: Border(top: BorderSide(color: context.appColors.border)),
        boxShadow: context.appColors.panelShadow(blur: 10, y: -2),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: stackTwoRows
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(child: statusButton),
                        SizedBox(width: gap),
                        Expanded(child: loadButton),
                      ],
                    ),
                    SizedBox(height: gap),
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: OutlinedButton.icon(
                              onPressed: () => PrintingService.printKOT(
                                context,
                                doc,
                                forceReprint: true,
                              ),
                              icon: const Icon(Icons.print, size: 18),
                              label: const Text(
                                'Print KOT',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.blue,
                                side: BorderSide(
                                  color: Colors.blue.withValues(alpha: 0.35),
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: gap),
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  PrintingService.printReceipt(context, doc),
                              icon: const Icon(Icons.receipt_long, size: 18),
                              label: const Text(
                                'Print Invoice',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.green,
                                side: BorderSide(
                                  color: Colors.green.withValues(alpha: 0.35),
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    if (statusButton != null) ...[
                      Expanded(child: statusButton),
                      SizedBox(width: gap),
                    ],
                    if (loadButton != null) ...[
                      Expanded(child: loadButton),
                      SizedBox(width: gap),
                    ],
                    if (statusButton == null && loadButton == null)
                      const Spacer(),
                    kotButton,
                    SizedBox(width: gap),
                    invoiceButton,
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildStaleResolutionActions({
    required BuildContext context,
    required DocumentSnapshot doc,
    required Map<String, dynamic> data,
    required bool canCancelUnpaid,
    required bool canForceClear,
  }) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.warning.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: colors.warning, size: 20),
              const SizedBox(width: 8),
              Text(
                'Stale Order Resolution Required',
                style: TextStyle(
                  color: colors.warning,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (canCancelUnpaid)
            SizedBox(
              width: double.infinity,
              height: 56,
              child: ElevatedButton.icon(
                onPressed:
                    _isUpdating ? null : () => _cancelUnpaidOrder(doc, data),
                icon: _isUpdating
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.cancel_outlined, size: 24),
                label: const Text(
                  'FORCE CANCEL UNPAID',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.danger,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          if (!canCancelUnpaid)
            SizedBox(
              width: double.infinity,
              height: 56,
              child: ElevatedButton.icon(
                onPressed:
                    _isUpdating ? null : () => _completePaidOrder(doc, data),
                icon: _isUpdating
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_circle_outline, size: 24),
                label: const Text(
                  'MARK PAID ORDER COMPLETE',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          if (canForceClear) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: OutlinedButton.icon(
                onPressed: _isUpdating ? null : () => _forceClearStaleTable(data),
                icon: const Icon(Icons.cleaning_services_outlined, size: 20),
                label: const Text(
                  'FORCE CLEAR TABLE',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.warning,
                  side: BorderSide(color: colors.warning, width: 1.5),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _completePaidOrder(
    DocumentSnapshot doc,
    Map<String, dynamic> data,
  ) async {
    if (_isUpdating) return;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final messenger = ScaffoldMessenger.of(context);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Mark Order Complete?'),
        content: const Text(
          'This paid order is stale. Marking it complete will transition it to its terminal status and remove it from active orders.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: Colors.grey[600]),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Mark Complete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;
    setState(() => _isUpdating = true);

    try {
      final currentOrderStatus = PosOrderLifecycle.normalizeOrderStage(data['orderStatus']?.toString());
      if (currentOrderStatus == AppConstants.statusPending || currentOrderStatus == AppConstants.statusPreparing) {
        throw Exception('Cannot mark as complete while the kitchen is still actively preparing this order.');
      }

      await posService.resolveStaleOrder(
        orderId: doc.id,
        data: data,
        resolution: 'complete',
        userScope: userScope,
        reason: 'Stale paid order marked complete manually from order board',
      );
      if (!mounted) return;
      /* snackbar suppressed in POS */
      widget.onClose();
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Could not mark order complete. Please try again.'));
      }
    } finally {
      if (mounted) {
        setState(() => _isUpdating = false);
      }
    }
  }

  Future<void> _collectPaymentForOrder(
    DocumentSnapshot doc, {
    String targetStatus = AppConstants.statusCollected,
  }) async {
    final rawData = doc.data();
    final data = rawData is Map
        ? Map<String, dynamic>.from(rawData)
        : <String, dynamic>{};
    if (_isTerminalOrderData(data)) return;

    final isAlreadyPaid = _isDeliveryOrderPaymentCaptured(data);
    if (isAlreadyPaid) {
      await _updateOrderStatus(doc, targetStatus);
      return;
    }

    final outstanding = PosOrderLifecycle.outstandingAmount(data);
    final paidAmount = PosOrderLifecycle.paidAmountFromData(data);
    final total = outstanding > 0
        ? outstanding
        : (paidAmount <= 0 ? PosOrderLifecycle.totalAmountFromData(data) : 0.0);

    if (total <= 0) {
      await _updateOrderStatus(doc, targetStatus);
      return;
    }

    final userScope = context.read<UserScopeService>();
    final posService = context.read<PosService>();
    final appFeature = context.read<AppFeatureService>();
    final branchFilter = context.read<BranchFilterService>();

    final cashRegisterEnabled = FeatureAccessMatrix.isPosSubFeatureAllowed(
      appFeature,
      'cash_register',
      isDevAdmin: false,
    );
    if (cashRegisterEnabled &&
        (posService.registerSessionId == null ||
            posService.registerSessionId!.trim().isEmpty)) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(
            'You must open the register before collecting payments. Please open the register first.',
          ),
          title: 'Register Not Open',
        );
      }
      return;
    }

    final effectiveBranchIds = _branchIdsFromOrderData(data).isNotEmpty
        ? _branchIdsFromOrderData(data)
        : userScope.branchIds;
    final primaryBranchId =
        effectiveBranchIds.isNotEmpty ? effectiveBranchIds.first : '';

    final drawerClosed = await CashDrawerCloseGuard.ensureClosedBeforePayment(
      context,
      actionLabel: 'collecting payment',
      branchId: primaryBranchId,
      registerSessionId: posService.registerSessionId,
    );
    if (!drawerClosed || !mounted) return;

    // Open payment dialog in returnPaymentOnly mode
    final PosPayment? payment = await showDialog<PosPayment>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: posService),
          ChangeNotifierProvider.value(value: userScope),
          ChangeNotifierProvider.value(value: appFeature),
          ChangeNotifierProvider.value(value: branchFilter),
        ],
        child: PosPaymentDialog(
          totalAmount: 0.0,
          existingTableTotal: total,
          existingOrders: [doc],
          branchIds: effectiveBranchIds,
          returnPaymentOnly: true,
          useExplicitOrdersOnly: true,
          onPaymentComplete: (_) {},
        ),
      ),
    );

    // If cancelled or dismissed, do NOT update order status!
    if (payment == null || !mounted) return;

    setState(() => _isUpdating = true);
    bool paymentFinalized = false;
    try {
      Map<String, dynamic> freshData = data;
      final isKnownOfflineOrder = data['offlineCreated'] == true &&
          data['offlineSyncStatus'] != 'synced';
      final online = isKnownOfflineOrder
          ? false
          : await ConnectionUtils.hasInternetConnection();
      var fetchTimedOut = false;
      if (online) {
        try {
          final fresh = await doc.reference
              .get()
              .timeout(const Duration(seconds: 3));
          if (!fresh.exists) {
            throw Exception('This order is no longer available.');
          }
          freshData = fresh.data() as Map<String, dynamic>? ?? data;
        } catch (fetchErr) {
          if (fetchErr.toString().toLowerCase().contains('no longer available')) {
            rethrow;
          }
          fetchTimedOut = true;
          ConnectionUtils.markOfflineHint();
          try {
            final cacheDoc = await doc.reference
                .get(const GetOptions(source: Source.cache))
                .timeout(const Duration(seconds: 2));
            if (cacheDoc.exists && cacheDoc.data() != null) {
              freshData = cacheDoc.data() as Map<String, dynamic>;
            }
          } catch (_) {}
        }
      } else {
        try {
          final cacheDoc = await doc.reference
              .get(const GetOptions(source: Source.cache))
              .timeout(const Duration(seconds: 2));
          if (cacheDoc.exists && cacheDoc.data() != null) {
            freshData = cacheDoc.data() as Map<String, dynamic>;
          }
        } catch (_) {}
      }
      if (_isTerminalOrderData(freshData)) {
        throw Exception('This order was already completed or cancelled.');
      }
      if (_isDeliveryOrderPaymentCaptured(freshData)) {
        if (primaryBranchId.isNotEmpty && payment.walletHoldIds.isNotEmpty) {
          WalletPosPaymentSettlement().releasePaymentEventually(
            payment: payment,
            branchId: primaryBranchId,
            reason: 'order_already_paid',
          );
        }
        await _updateOrderStatus(doc, targetStatus);
        return;
      }

      final recorder = userScope.userEmail.isNotEmpty
          ? userScope.userEmail
          : (userScope.userIdentifier.isNotEmpty
              ? userScope.userIdentifier
              : 'POS Cashier');
      final isManager = PosService.canApproveCancellation(userScope);
      final isSuperAdmin = userScope.isSuperAdmin || userScope.isDevAdmin;

      // 1. Finalize payment in mutation service & ledger (attributed to active till)
      final paymentResult = await PaymentService.finalizePosPayment(
        orderIds: [doc.id],
        payment: payment,
        paymentMode: payment.paymentMode,
        registerSessionId: posService.registerSessionId,
        operationId:
            'pospay_${doc.id}_${DateTime.now().microsecondsSinceEpoch}',
        recordedBy: recorder,
        role: userScope.role,
        branchIds: effectiveBranchIds,
        isManager: isManager,
        isSuperAdmin: isSuperAdmin,
      );
      final paymentOfflineQueued = paymentResult['offlineQueued'] == true;
      paymentFinalized = true;

      // Kick cash drawer immediately after payment commit when cash was tendered
      // (kiosk pay-at-cashier, takeaway pickup, or delivery COD).
      if (primaryBranchId.isNotEmpty &&
          payment.includesCash &&
          payment.totalCashAmount > 0.005) {
        unawaited(
          PrinterConfigService.instance.kickCashDrawerForPayment(
            includesCash: payment.includesCash,
            cashAmount: payment.totalCashAmount,
            onAttempted: (kickResult) => PosRegisterService().logCashDrawerEvent(
              branchId: primaryBranchId,
              registerSessionId: posService.registerSessionId,
              openedBy: recorder,
              trigger: 'cash_payment',
              orderId: doc.id,
              amount: payment.totalCashAmount,
              reason: kickResult.success
                  ? 'Order board cash tender'
                  : 'Order board cash tender (kick failed: ${kickResult.message})',
            ),
          ),
        );
      }

      // Capture wallet hold immediately after payment ledger commit succeeds
      // so a secondary status transition failure cannot leak uncaptured holds.
      if (primaryBranchId.isNotEmpty && payment.walletHoldIds.isNotEmpty) {
        WalletPosPaymentSettlement().capturePaymentEventually(
          payment: payment,
          branchId: primaryBranchId,
          orderId: doc.id,
          source: targetStatus == AppConstants.statusDelivered
              ? 'pos_delivery_handoff'
              : 'pos_takeaway_handoff',
        );
      }

      // 2. Fetch latest order doc, and reconcile with the payment we JUST
      //    committed so a stale/eventual-consistent read never shows a fake
      //    "Partial payment recorded (0.00 / total)" error or prints an unpaid receipt.
      DocumentSnapshot postPaySnap = doc;
      var postPayFetchedFresh = false;
      if (!paymentOfflineQueued && !isKnownOfflineOrder && !fetchTimedOut && online) {
        for (int attempt = 0; attempt < 3; attempt++) {
          try {
            final snap = await doc.reference
                .get(const GetOptions(source: Source.server))
                .timeout(const Duration(seconds: 4));
            postPaySnap = snap;
            final snapData = snap.data() as Map<String, dynamic>?;
            if (snapData != null &&
                (_isDeliveryOrderPaymentCaptured(snapData) ||
                    PosOrderLifecycle.paidAmountFromData(snapData) > 0.005)) {
              postPayFetchedFresh = true;
              break;
            }
          } catch (_) {
            ConnectionUtils.markOfflineHint();
            break;
          }
          if (attempt < 2) {
            await Future.delayed(const Duration(milliseconds: 250));
          }
        }
        if (!postPayFetchedFresh) {
          try {
            postPaySnap = await doc.reference
                .get(const GetOptions(source: Source.cache))
                .timeout(const Duration(seconds: 2));
          } catch (_) {}
        }
      } else {
        try {
          postPaySnap = await doc.reference
              .get(const GetOptions(source: Source.cache))
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
      }
      final rawPostPayData =
          postPaySnap.data() as Map<String, dynamic>? ?? freshData;
      final postPayData = Map<String, dynamic>.from(rawPostPayData);

      final finalizedIds =
          (paymentResult['finalizedOrderIds'] as List?)
              ?.map((e) => e.toString())
              .toSet() ??
          const <String>{};
      final alreadyPaidIds =
          (paymentResult['alreadyPaidOrderIds'] as List?)
              ?.map((e) => e.toString())
              .toSet() ??
          const <String>{};
      final serverConfirmedPayment =
          finalizedIds.contains(doc.id) || alreadyPaidIds.contains(doc.id);

      // Compute expected paid total from our committed tender so stale reads
      // cannot under-report paidAmount as QAR 0.00.
      final priorPaid = PosOrderLifecycle.paidAmountFromData(freshData);
      final expectedPaid = priorPaid + payment.appliedAmount;
      final expectedTotal = PosOrderLifecycle.totalAmountFromData(postPayData);
      final expectedFullyPaid =
          expectedTotal <= 0.005 || expectedPaid >= expectedTotal - 0.01;
      if (serverConfirmedPayment &&
          PosOrderLifecycle.paidAmountFromData(postPayData) + 0.005 <
              expectedPaid) {
        postPayData['paidAmount'] = expectedPaid;
        postPayData['amountPaid'] = expectedPaid;
        postPayData['collectedAmount'] = expectedPaid;
        postPayData['receivedAmount'] = expectedPaid;
        postPayData['balanceDue'] =
            expectedFullyPaid ? 0.0 : (expectedTotal - expectedPaid).clamp(0.0, double.infinity);
        postPayData['isPaid'] = expectedFullyPaid;
        postPayData['paymentStatus'] = expectedFullyPaid
            ? PosOrderLifecycle.paymentPaid
            : PosOrderLifecycle.paymentPartial;
        postPayData['paymentMethod'] = payment.isSplit
            ? 'split'
            : (payment.paymentMode.isNotEmpty ? payment.paymentMode : 'cash');
      }

      final isPostPayFullyPaid = paymentOfflineQueued ||
          alreadyPaidIds.contains(doc.id) ||
          _isDeliveryOrderPaymentCaptured(postPayData) ||
          (serverConfirmedPayment && expectedFullyPaid);
      if (targetStatus == AppConstants.statusPreparing && !isPostPayFullyPaid) {
        final paidNow = PosOrderLifecycle.paidAmountFromData(postPayData);
        final totalNow = PosOrderLifecycle.totalAmountFromData(postPayData);
        final dueNow = PosOrderLifecycle.outstandingAmount(postPayData);
        debugPrint(
          'ℹ️ Partial payment recorded (${CurrencyFormatter.format(paidNow)} / ${CurrencyFormatter.format(totalNow)}). Remaining ${CurrencyFormatter.format(dueNow)}.',
        );
        if (mounted) {
          unawaited(PrintingService.autoPrintReceiptAfterPayment(
            context,
            orderId: doc.id,
            overrideData: postPayData,
            showFeedback: false,
          ));
        }
        return;
      }
      final alreadyTargetStatus =
          AppConstants.normalizeStatus(postPayData['status']?.toString()) ==
              targetStatus;
      final needsRegisterPatch = posService.registerSessionId != null &&
          posService.registerSessionId!.isNotEmpty &&
          postPayData['registerSessionId'] == null;
      final needsStaleCleanup = postPayData['staleOrder'] == true;

      if (!alreadyTargetStatus || needsRegisterPatch || needsStaleCleanup) {
        final extraUpdates = <String, dynamic>{
          if (needsStaleCleanup)
            'staleResolvedAt': FieldValue.serverTimestamp(),
          if (needsStaleCleanup) 'staleResolution': targetStatus,
          'staleOrder': false,
          if (needsRegisterPatch)
            'registerSessionId': posService.registerSessionId,
        };
        await PosFirestoreMutationService.instance.transitionOrder(
          orderId: doc.id,
          action: targetStatus,
          operationId:
              'poscollect_${doc.id}_${DateTime.now().microsecondsSinceEpoch}',
          actor: PosService.actorFromScope(userScope),
          extraUpdates: extraUpdates,
          cachedOrderData: postPayData,
          preferOffline:
              paymentOfflineQueued || isKnownOfflineOrder || !online || fetchTimedOut,
        );
        postPayData['status'] = targetStatus;
        postPayData['orderStatus'] = targetStatus;
      }

      // 4. Enqueue inventory deduction
      InventoryService()
          .deductForOrder(
        orderId: doc.id,
        branchIds: effectiveBranchIds,
        recordedBy: recorder,
      )
          .catchError((e) {
        debugPrint(
            '⚠️ DeliveryOrdersPanel: Background inventory deduction failed: $e');
      });

      if (mounted) {
        unawaited(PrintingService.autoPrintReceiptAfterPayment(
          context,
          orderId: doc.id,
          overrideData: postPayData,
          showFeedback: false,
        ));
        if (targetStatus == AppConstants.statusPreparing &&
            PrinterConfigService.instance.autoPrintKotOnAccept) {
          unawaited(PrintingService.printKOT(context, postPaySnap));
        }
      }
    } catch (e, stack) {
      debugPrint('DeliveryOrdersPanel payment collection failed: $e\n$stack');
      if (!paymentFinalized &&
          primaryBranchId.isNotEmpty &&
          payment.walletHoldIds.isNotEmpty) {
        WalletPosPaymentSettlement().releasePaymentEventually(
          payment: payment,
          branchId: primaryBranchId,
          reason: 'takeaway_handoff_payment_failed',
        );
      }
      if (mounted) {
        showAppErrorDialog(context, Exception(PosService.displayError(e)));
      }
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  Future<bool> _updateOrderStatus(
      DocumentSnapshot doc, String newStatus) async {
    final rawData = doc.data();
    final data = rawData is Map
        ? Map<String, dynamic>.from(rawData)
        : <String, dynamic>{};
    final isPaid = _isDeliveryOrderPaymentCaptured(data);
    final orderType = _orderType(data);
    final aggregatorCharge = AggregatorService.calculateOrderCharge(
      data,
      configs: widget.aggregatorConfigs,
    );
    final isAggregator = AggregatorService.isAggregatorOrderData(
      data,
      configs: widget.aggregatorConfigs,
    );

    // Defense-in-depth: an unpaid kiosk order must be collected at the cashier
    // before it can move into Preparing.
    if (PosOrderLifecycle.isUnpaidKioskOrder(data) &&
        (newStatus == AppConstants.statusPreparing ||
            newStatus == AppConstants.statusPrepared ||
            newStatus == AppConstants.statusServed ||
            newStatus == AppConstants.statusCollected)) {
      await _collectPaymentForOrder(doc, targetStatus: AppConstants.statusPreparing);
      return false;
    }

    // Defense-in-depth: if handoff/collected/delivered is requested for an unpaid order,
    // force the complete payment dialog and ledger finalization pipeline.
    if (newStatus == AppConstants.statusCollected &&
        !isPaid &&
        (orderType == AppConstants.orderTypeTakeaway ||
            orderType == AppConstants.orderTypePickup)) {
      await _collectPaymentForOrder(
        doc,
        targetStatus: AppConstants.statusCollected,
      );
      return true;
    }
    if (newStatus == AppConstants.statusDelivered &&
        !isPaid &&
        !isAggregator &&
        !aggregatorCharge.isThirdPartyRiderFlow &&
        orderType == AppConstants.orderTypeDelivery) {
      await _collectPaymentForOrder(
        doc,
        targetStatus: AppConstants.statusDelivered,
      );
      return true;
    }

    final userScope = context.read<UserScopeService>();
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _isUpdating = true);
    try {
      Map<String, dynamic> freshData = data;
      final isKnownOfflineOrder = data['offlineCreated'] == true &&
          data['offlineSyncStatus'] != 'synced';
      final online = isKnownOfflineOrder
          ? false
          : await ConnectionUtils.hasInternetConnection();
      var fetchTimedOut = false;
      if (online) {
        try {
          final freshDoc = await doc.reference
              .get()
              .timeout(const Duration(seconds: 3));
          if (!freshDoc.exists) {
            throw Exception('Order was already removed by another device.');
          }
          freshData = freshDoc.data() as Map<String, dynamic>? ?? data;
        } catch (fetchErr) {
          final errText = fetchErr.toString().toLowerCase();
          if (errText.contains('already removed')) rethrow;
          fetchTimedOut = true;
          ConnectionUtils.markOfflineHint();
          try {
            final cacheDoc = await doc.reference
                .get(const GetOptions(source: Source.cache))
                .timeout(const Duration(seconds: 2));
            if (cacheDoc.exists && cacheDoc.data() != null) {
              freshData = cacheDoc.data() as Map<String, dynamic>;
            }
          } catch (_) {
            // Keep existing snapshot data so the cashier can still accept offline.
          }
        }
      } else {
        try {
          final cacheDoc = await doc.reference
              .get(const GetOptions(source: Source.cache))
              .timeout(const Duration(seconds: 2));
          if (cacheDoc.exists && cacheDoc.data() != null) {
            freshData = cacheDoc.data() as Map<String, dynamic>;
          }
        } catch (_) {
          // Keep existing snapshot data so offline accept + receipt print never stalls.
        }
      }
      if (_isTerminalOrderData(freshData)) {
        throw Exception('Order is already closed and cannot be updated.');
      }

      final riderId = (freshData['riderId'] ?? '').toString();
      final aggregatorCharge = AggregatorService.calculateOrderCharge(
        freshData,
        configs: widget.aggregatorConfigs,
      );
      final extraUpdates = <String, dynamic>{
        if (freshData['staleOrder'] == true)
          'staleResolvedAt': FieldValue.serverTimestamp(),
        if (AppConstants.isTerminalStatus(newStatus)) 'staleOrder': false,
        if (newStatus == AppConstants.statusDelivered &&
            riderId.isEmpty &&
            freshData['autoAssignStarted'] == true) ...{
          'autoAssignStarted': FieldValue.delete(),
          'assignmentNotes': 'Delivered directly without rider',
        },
        if (aggregatorCharge.isThirdPartyRiderFlow) ...{
          'riderId': FieldValue.delete(),
          'autoAssignStarted': FieldValue.delete(),
          'assignmentNotes': 'Aggregator rider order - handled by third party',
          if (newStatus == AppConstants.statusPickedUp) ...{
            'pickedUpAt': FieldValue.serverTimestamp(),
            'aggregatorHandoffStatus': 'handed_to_aggregator',
            'aggregatorHandedAt': FieldValue.serverTimestamp(),
          } else if (newStatus == AppConstants.statusDelivered) ...{
            'aggregatorDeliveredAt': FieldValue.serverTimestamp(),
          },
        },
      };

      final transitionResult =
          await PosFirestoreMutationService.instance.transitionOrder(
        orderId: doc.id,
        action: newStatus,
        operationId:
            'posstatus_${doc.id}_${DateTime.now().microsecondsSinceEpoch}',
        actor: PosService.actorFromScope(userScope),
        extraUpdates: extraUpdates.isEmpty ? null : extraUpdates,
        releaseAssignedRiderOnCompletion: true,
        cachedOrderData: freshData,
        preferOffline: isKnownOfflineOrder || !online || fetchTimedOut,
      );
      if (transitionResult['offlineQueued'] == true && mounted) {
        final isAccept = newStatus == AppConstants.statusPreparing;
        /* snackbar suppressed in POS */
      }
      return true;
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception(PosService.displayError(e)));
      }
      return false;
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  Future<void> _cancelUnpaidOrder(
    DocumentSnapshot doc,
    Map<String, dynamic> data,
  ) async {
    if (_isUpdating) return;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final messenger = ScaffoldMessenger.of(context);
    final rootNavContext = Navigator.of(context, rootNavigator: true).context;
    final reason = await _promptCancellationReason(context);
    if (reason == null) return;
    if (!mounted) return;
    setState(() => _isUpdating = true);
    try {
      DocumentSnapshot latest = doc;
      Map<String, dynamic> latestData = data;
      final isKnownOfflineOrder = data['offlineCreated'] == true &&
          data['offlineSyncStatus'] != 'synced';
      final online = isKnownOfflineOrder
          ? false
          : await ConnectionUtils.hasInternetConnection();
      if (online) {
        try {
          latest = await doc.reference
              .get()
              .timeout(const Duration(seconds: 3));
          if (!latest.exists) {
            throw Exception('This order was already handled on another device.');
          }
          latestData = latest.data() as Map<String, dynamic>? ?? data;
        } catch (fetchErr) {
          if (fetchErr.toString().toLowerCase().contains('already handled')) {
            rethrow;
          }
          ConnectionUtils.markOfflineHint();
          try {
            final cacheDoc = await doc.reference
                .get(const GetOptions(source: Source.cache))
                .timeout(const Duration(seconds: 2));
            if (cacheDoc.exists && cacheDoc.data() != null) {
              latest = cacheDoc;
              latestData = cacheDoc.data() as Map<String, dynamic>;
            }
          } catch (_) {}
        }
      }
      if (_isTerminalOrderData(latestData)) {
        throw Exception('This order was already handled on another device.');
      }
      final isPaid = _isDeliveryOrderPaymentCaptured(latestData);
      final canApprove =
          PosService.canApproveCancellation(userScope) || userScope.isSuperAdmin;
      if (isPaid && !canApprove) {
        throw Exception(
            'This order is already paid. Manager authorization is required to cancel.');
      }
      await posService.cancelOrder(
        orderId: doc.id,
        userScope: userScope,
        tableId: latestData['tableId']?.toString(),
        branchIds: _branchIdsFromOrderData(latestData),
        reason: reason,
        source: 'pos_stale_order_board',
        isManagerAuthorized: canApprove,
      );
      final printConfig = PrinterConfigService.instance;
      if (printConfig.resolveKotTargetSlots().isNotEmpty &&
          (printConfig.autoPrintKotOnAccept ||
              printConfig.autoPrintKotOnPosSubmit) &&
          rootNavContext.mounted) {
        unawaited(PrintingService.printKOT(
          rootNavContext,
          latest,
          ticketType: KotTicketType.cancel,
          changeReason: reason,
          forceReprint: true,
        ));
      }
      if (!mounted) return;
      /* snackbar suppressed in POS */
      widget.onClose();
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Could not cancel order. Please try again.'));
      }
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  Future<String?> _promptCancellationReason(BuildContext context) async {
    final controller = TextEditingController(
      text: 'Abandoned order resolved by manager',
    );
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final colors = dialogContext.appColors;
        return TouchDialogKeyboardHost(
          child: AlertDialog(
            backgroundColor: colors.surface,
            title: const Text('Cancel stale order'),
            content: SizedBox(
              width: 440,
              child: Builder(
                builder: (reasonCtx) => TextField(
                  controller: controller,
                  maxLines: 3,
                  onTap: () => TouchKeyboardScope.openFor(
                    reasonCtx,
                    controller,
                    label: 'Cancellation Reason',
                  ),
                  decoration: InputDecoration(
                    labelText: 'Reason',
                    hintText: 'Why is this unpaid stale order being cancelled?',
                    suffixIcon: TouchKeyboardSuffixButton(
                      textController: controller,
                      label: 'Cancellation Reason',
                    ),
                  ),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Keep Order'),
              ),
              ElevatedButton(
                onPressed: () {
                  final reason = controller.text.trim();
                  Navigator.of(dialogContext).pop(
                    reason.isEmpty
                        ? 'Abandoned order resolved by manager'
                        : reason,
                  );
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.danger,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Cancel Order'),
              ),
            ],
          ),
        );
      },
    );
    controller.dispose();
    return result;
  }

  Future<void> _forceClearStaleTable(Map<String, dynamic> data) async {
    if (_isUpdating) return;
    final posService = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final messenger = ScaffoldMessenger.of(context);
    final branchIds = _branchIdsFromOrderData(data);
    final branchId = branchIds.isEmpty ? '' : branchIds.first;
    final tableId = firstNonEmptyLocal(
        data['tableId'], data['tableName'], data['tableNumber']);
    if (branchId.isEmpty || tableId.isEmpty) {
      showAppErrorDialog(
        context,
        Exception(
            'Cannot force clear because this order is missing branch or table information.'),
      );
      return;
    }

    setState(() => _isUpdating = true);
    try {
      final tableName = data['tableName']?.toString();
      final result = await executeForceClearWithPrompts(
        context,
        posService: posService,
        userScope: userScope,
        branchId: branchId,
        tableId: tableId,
        tableName: tableName ?? tableId,
        dialogMessage:
            'This will resolve abandoned table state, close QR sessions/requests, and cancel unpaid table orders or complete paid ones.',
        reason: 'Abandoned/stale order resolved from POS order board',
      );
      if (result == null || !mounted) return;
      widget.onClose();
      /* snackbar suppressed in POS */
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(PosService.displayTableActionError(e)),
        );
      }
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  Widget _actionIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color color = Colors.blue,
    double size = 48,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon, color: color, size: size * 0.5),
          ),
        ),
      ),
    );
  }

  Future<void> _handleLoadOrder(DocumentSnapshot doc) async {
    final pos = context.read<PosService>();
    final messenger = ScaffoldMessenger.of(context);
    if (pos.cartItems.isNotEmpty) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Replace Active Cart?'),
          content: const Text(
            'Loading this order will replace the items currently in your cart. Continue?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep Cart'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Replace Cart'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }
    try {
      // 1. Load data into service using the LATEST snapshot from stream
      await pos.loadExistingOrder(doc);

      // 2. Switch PosScreen view mode to 'pos'
      widget.onSwitchToPos();

      if (!mounted) return;
      /* snackbar suppressed in POS */
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, Exception(PosService.displayError(e)));
    }
  }
}

// ═══════════════════════════════════════════════════════════════════
// Delivery Order Grid Card
// ═══════════════════════════════════════════════════════════════════
class _DeliveryOrderGridCard extends StatelessWidget {
  final String orderId;
  final Map<String, dynamic> data;
  final List<AggregatorConfig> aggregatorConfigs;
  final bool isSelected;

  const _DeliveryOrderGridCard({
    required this.orderId,
    required this.data,
    required this.aggregatorConfigs,
    this.isSelected = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final orderNumber = OrderNumberHelper.formatShortFromOrder(
      data,
      orderId: orderId,
    );
    final customerName = data['customerName']?.toString() ?? 'Customer';
    final customerPhone = data['customerPhone']?.toString().trim() ?? '';
    final totalAmount = _numberOrZero(data['totalAmount']);
    final tableNum = displayablePosTableLabel(data);
    final pagerNum = PosOrderLifecycle.pagerNumberFromData(data);
    final source = AggregatorService.sourceFromOrder(data).isNotEmpty
        ? AggregatorService.sourceFromOrder(data)
        : 'unknown';
    final status = data['status']?.toString() ?? AppConstants.statusPending;
    final aggregatorCharge = AggregatorService.calculateOrderCharge(
      data,
      configs: aggregatorConfigs,
    );
    final isStale = _isStaleOrderData(data, configs: aggregatorConfigs);
    final timeLabel = _formatOrderTimeLabel(data);

    return Container(
      padding: const EdgeInsets.all(10), // Reduced padding
      decoration: BoxDecoration(
        color: isSelected
            ? colors.primary.withValues(alpha: 0.12)
            : colors.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isSelected ? colors.primary : colors.border,
          width: isSelected ? 2 : 1,
        ),
        boxShadow: isSelected
            ? [
                BoxShadow(
                  color: colors.primary.withValues(alpha: 0.18),
                  blurRadius: 8,
                  offset: const Offset(0, 4),
                )
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '#$orderNumber',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (aggregatorCharge.isAggregator) ...[
                const SizedBox(width: 4),
                Flexible(
                  child: _buildAggregatorChip(aggregatorCharge.displayName),
                ),
              ],
              const SizedBox(width: 4),
              _buildSourceIcon(source, data),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _buildPaymentTag(data),
              if (isStale) _buildStaleChip(data),
            ],
          ),
          const SizedBox(height: 6),
          if (tableNum != null)
            Container(
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.indigo.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                tableNum,
                style: const TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  color: Colors.indigo,
                ),
              ),
            )
          else if (pagerNum != null)
            Container(
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF0EA5E9).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'Pager #$pagerNum',
                style: const TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0284C7),
                ),
              ),
            ),
          Text(
            customerName,
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (customerPhone.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 1.5),
              child: Row(
                children: [
                  Icon(Icons.phone_rounded, size: 11, color: colors.textMuted),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      customerPhone,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          if (timeLabel.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              timeLabel,
              style: TextStyle(
                color: colors.textMuted,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const Spacer(),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  '${AppConstants.currencySymbol}${totalAmount.toStringAsFixed(2)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: colors.primary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _buildStatusBadge(status),
            ],
          ),
          if (data['offlineSyncStatus'] == 'pending_upload' ||
              data['offlineUpdated'] == true ||
              (data['offlineCreated'] == true &&
                  data['offlineSyncStatus'] != 'synced')) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: Colors.amber.shade700.withValues(alpha: 0.6),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.cloud_off_rounded,
                      size: 10, color: Colors.amber.shade800),
                  const SizedBox(width: 3),
                  Text(
                    'PENDING SYNC',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      color: Colors.amber.shade800,
                      letterSpacing: 0.3,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSourceIcon(String source, Map<String, dynamic> data) {
    final iconData = OrderSourceUtils.iconForOrder(
      data,
      configs: aggregatorConfigs,
    );
    final color = OrderSourceUtils.colorForOrder(
      data,
      configs: aggregatorConfigs,
    );

    return Tooltip(
      message: AggregatorService.isAggregatorOrderData(
        data,
        configs: aggregatorConfigs,
      )
          ? AggregatorService.displayNameForSource(
              source,
              configs: aggregatorConfigs,
              orderData: data,
            )
          : _orderSourceLabel(data, configs: aggregatorConfigs),
      child: Icon(iconData, size: 16, color: color),
    );
  }

  Widget _buildAggregatorChip(String label) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 82),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFF0F9D58).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label.toUpperCase(),
        style: const TextStyle(
          color: Color(0xFF0F9D58),
          fontSize: 9,
          fontWeight: FontWeight.w900,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _buildStaleChip(Map<String, dynamic> data) {
    final minutes = _orderAgeMinutes(data);
    final color =
        minutes >= _staleCriticalMinutes ? Colors.red : Colors.deepOrange;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Text(
        _staleAgeLabel(data).toUpperCase(),
        style: TextStyle(
          color: color,
          fontSize: 9,
          fontWeight: FontWeight.w900,
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    final displayText = AppConstants.getStatusDisplayText(status);
    Color badgeColor;
    switch (status) {
      case AppConstants.statusPending:
        badgeColor = Colors.orange;
        break;
      case AppConstants.statusPreparing:
        badgeColor = Colors.blue;
        break;
      case AppConstants.statusPrepared:
      case 'ready':
        badgeColor = Colors.green;
        break;
      case AppConstants.statusDelivered:
        badgeColor = Colors.green.shade700;
        break;
      case AppConstants.statusPaid:
      case AppConstants.statusCollected:
        badgeColor = AppThemeColors.defaultPrimary;
        break;
      default:
        badgeColor = Colors.teal;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: badgeColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Center(
        child: Text(
          displayText,
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.bold,
            color: badgeColor,
            letterSpacing: 0.5,
          ),
        ),
      ),
    );
  }

  Widget _buildPaymentTag(Map<String, dynamic> data) {
    final tag = DeliveryOrdersBoardLogic.resolvePaymentTag(data);
    final isAmber = tag.color == Colors.amber.shade800;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: tag.color.withValues(alpha: isAmber ? 0.12 : 0.1),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: isAmber
              ? Colors.amber.shade700.withValues(alpha: 0.4)
              : tag.color.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            tag.icon,
            size: 11,
            color: tag.color,
          ),
          const SizedBox(width: 4),
          Text(
            tag.label,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.bold,
              color: isAmber ? Colors.amber.shade900 : tag.color,
            ),
          ),
        ],
      ),
    );
  }
}
