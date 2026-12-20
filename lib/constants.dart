import 'utils/currency_formatter.dart';

class AppConstants {
  // Firestore Collections
  static const String collectionOrders = 'Orders';
  static const String collectionStaff = 'staff';
  static const String collectionBranch = 'Branch';
  static const String collectionRiderAssignments = 'rider_assignments';
  static const String collectionMenuItems = 'menu_items';
  static const String collectionMenuCategories = 'menu_categories';
  static const String collectionCoupons = 'coupons';
  static const String collectionMarketingCampaigns = 'marketing_campaigns';
  static const String collectionTimingTemplates = 'timingTemplates';
  static const String collectionAggregators = 'aggregators';
  static const String collectionAppNotifications = 'app_notifications';
  static const String collectionAiTrendingStocks = 'ai_trending_stocks';

  // --- New Collections (System 1-4) ---
  static const String collectionIngredients = 'ingredients';
  static const String collectionRecipes = 'recipes';
  static const String collectionSuppliers = 'suppliers';
  static const String collectionSupplierItemPrices = 'supplier_item_prices';
  static const String collectionSupplierRatings = 'supplier_ratings';
  static const String collectionPurchaseOrders = 'purchase_orders';
  static const String collectionWasteEntries = 'waste_entries';
  static const String collectionStockMovements = 'stock_movements';
  static const String collectionIngredientUsageHistory =
      'ingredient_usage_history';
  static const String collectionStocktakes = 'stocktakes';

  // --- Expense Management ---
  static const String collectionExpenses = 'expenses';
  static const String collectionExpenseSummaries = 'expense_summaries';

  // --- Order Number Counters (per-branch atomic counters) ---
  /// Each document id = branchId, field: { counter: int }
  static const String collectionOrderCounters = 'orderCounters';

  // Order Statuses (Standardized)
  static const String statusPending = 'pending';
  static const String statusPreparing = 'preparing';
  static const String statusPrepared =
      'prepared'; // NEW: Food ready (non-delivery)
  static const String statusServed = 'served'; // NEW: Dine-in served to table
  static const String statusPaid = 'paid'; // NEW: Terminal for takeaway/dine-in
  static const String statusCollected =
      'collected'; // NEW: Terminal for pickup (prepaid)
  static const String statusRiderAssigned = 'rider_assigned';
  static const String statusPickedUp = 'pickedUp'; // Standardized camelCase
  static const String statusPickedUpLegacy = 'pickedup'; // Legacy lowercase
  static const String statusDelivered = 'delivered';
  static const String statusCancelled = 'cancelled';
  static const String statusNeedsAssignment = 'needs_rider_assignment';
  static const String statusRefunded = 'refunded';

  // Terminal statuses (no further transitions allowed)
  static const List<String> terminalStatuses = [
    statusDelivered,
    statusCancelled,
    statusPaid, // Terminal for takeaway/dine-in
    statusCollected, // Terminal for pickup
  ];

  // Firestore Operation Timeouts
  static const Duration firestoreTimeout = Duration(seconds: 10);
  static const Duration firestoreWriteTimeout = Duration(seconds: 15);

  // Login Rate Limiting
  static const int maxLoginAttempts = 5;
  static const Duration loginLockoutDuration = Duration(minutes: 15);

  // Session Security
  static const Duration sessionTimeout = Duration(hours: 24);
  static const Duration tokenRefreshInterval = Duration(hours: 1);

  // Input Validation Limits
  static const int maxInputLength = 1000;
  static const int maxNotesLength = 500;
  static const int maxNameLength = 100;
  static const int maxEmailLength = 254;
  static const int maxPhoneLength = 20;
  static const int maxAddressLength = 500;

  // Price Limits (for validation)
  static const double maxPriceValue = 99999.99;
  static const double maxOrderTotal = 999999.99;
  static const int maxItemsPerOrder = 50;
  static String get currencySymbol => CurrencyFormatter.defaultSymbol;

  // Cache Expiration
  static const Duration branchCacheExpiration = Duration(minutes: 30);

  /// Normalize order status for consistent comparison
  /// Handles legacy 'pickedup', 'ready', 'placed' vs standardized versions
  static String normalizeStatus(String? status) {
    if (status == null) return '';
    final lower = status.toLowerCase();
    if (lower == 'pickedup') return statusPickedUp;
    if (lower == 'ready') return statusPrepared;
    if (lower == 'placed') return statusPending;
    if (lower == 'dismiss_cancelled' || lower == 'acknowledge_cancelled') {
      return statusCancelled;
    }
    return status;
  }

  /// Check if two statuses are equivalent (handling legacy formats)
  static bool statusEquals(String? status1, String? status2) {
    return normalizeStatus(status1) == normalizeStatus(status2);
  }

  /// Check if status is terminal (order completed or cancelled)
  static bool isTerminalStatus(String? status) {
    final normalized = normalizeStatus(status);
    return terminalStatuses.contains(normalized) ||
        normalized == statusPaid ||
        normalized == statusCollected;
  }

  /// Canonical set of terminal statuses where an order has fulfilled its obligation.
  static const Set<String> terminalRevenueStatuses = {
    'delivered',
    'paid',
    'completed',
    'collected',
    'done',
    'served',
    'settled',
    'closed',
    'pickedup',
    'picked_up',
    'pickedUp',
  };

  /// Single source of truth for revenue recognition across all financial and export layers.
  static bool isRevenueOrder(Map<String, dynamic> data) {
    final rawStatus = (data['status'] ?? data['orderStatus'] ?? '').toString();
    final status = normalizeStatus(rawStatus)
        .toLowerCase()
        .trim()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    final rawStatusClean = rawStatus.toLowerCase().trim();
    final isExchange = data['isExchange'] == true;

    return terminalRevenueStatuses.contains(status) ||
        terminalRevenueStatuses.contains(rawStatusClean) ||
        (isExchange && status == statusPreparing);
  }

  // Order Types (Standardized)
  static const String orderTypeDelivery = 'delivery';
  static const String orderTypePickup = 'pickup';
  static const String orderTypeTakeaway = 'takeaway';
  static const String orderTypeDineIn = 'dine_in';
  static const String orderTypeWalkIn = 'walk_in';
  static const String orderTypeAppointment = 'appointment';
  static const String orderTypeJobCard = 'job_card';
  static const String orderTypeHomeVisit = 'home_visit';
  static const String orderTypePrescription = 'prescription';


  // Auto-Assignment Configuration
  // Stock Transfers (Central Kitchen)
  static const String collectionStockTransfers = 'stock_transfers';

  static const int assignmentTimeoutSeconds = 45;
  static const int maxTriedRiders = 5;
  static const int maxSearchRetries = 5;

  // Transfer Statuses
  static const String transferStatusPending = 'pending';
  static const String transferStatusApproved = 'approved';
  static const String transferStatusInTransit = 'in_transit';
  static const String transferStatusReceived = 'received';
  static const String transferStatusCancelled = 'cancelled';

  // Transfer Types
  static const String transferTypeProduction = 'production_distribution';
  static const String transferTypeIngredient = 'ingredient_transfer';
  static const String transferTypeBranchRequest = 'branch_request';
  static const String transferTypeDishTransfer = 'dish_transfer';

  // Transfer Item Types
  static const String transferItemTypeIngredient = 'ingredient';
  static const String transferItemTypeDish = 'dish';

  // CK Alerts Collection
  static const String collectionCKAlerts = 'ck_alerts';

  // --- Inventory Management (Phase 2 & 3) ---
  static const String collectionBranchOrders = 'branch_orders';
  static const String collectionProductionBatches = 'production_batches';

  // Branch Order Statuses
  static const String branchOrderStatusDraft = 'draft';
  static const String branchOrderStatusSubmitted = 'submitted';
  static const String branchOrderStatusApproved = 'approved';
  static const String branchOrderStatusFulfilled = 'fulfilled';
  static const String branchOrderStatusRejected = 'rejected';

  // Production Batch Statuses
  static const String productionStatusPlanned = 'planned';
  static const String productionStatusInProgress = 'in_progress';
  static const String productionStatusCompleted = 'completed';
  static const String productionStatusCancelled = 'cancelled';

  // Transfer Types (extended)
  static const String transferTypeInterBranch = 'inter_branch';

  // --- QR Table Ordering ---
  static const String collectionQrSessions = 'qr_sessions';
  static const String collectionQrTokens = 'qr_tokens';
  static const String collectionQrServiceRequests = 'qr_service_requests';

  // QR Session Statuses
  static const String qrSessionOpen = 'open';
  static const String qrSessionOrdering = 'ordering';
  static const String qrSessionWaitingPayment = 'waiting_payment';
  static const String qrSessionClosed = 'closed';

  // QR Service Request Types
  static const String qrRequestCallWaiter = 'call_waiter';
  static const String qrRequestBill = 'request_bill';
  static const String qrRequestIssue = 'report_issue';

  // Order Source (for KDS/Analytics differentiation)
  static const String orderSourcePos = 'pos';
  static const String orderSourceQr = 'qr_table';
  static const String orderSourceApp = 'app';
  static const String orderSourceWebsite = 'website';
  static const String orderSourceKiosk = 'kiosk';

  /// Normalize order type for consistent comparison
  /// Handles variations like 'dine-in', 'dine_in', 'DineIn', 'Dine In', etc.
  static String normalizeOrderType(String? orderType) {
    if (orderType == null || orderType.isEmpty) return orderTypeDelivery;

    // Convert to lowercase and normalize separators
    final cleaned =
        orderType.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');

    // Map common variations
    if (cleaned == 'dinein' || cleaned == 'dine_in' || cleaned == 'dine') {
      return orderTypeDineIn;
    }
    if (cleaned == 'pickup' || cleaned == 'pick_up') {
      return orderTypePickup;
    }
    if (cleaned == 'takeaway' || cleaned == 'take_away') {
      return orderTypeTakeaway;
    }
    if (cleaned == 'walkin' || cleaned == 'walk_in') {
      return orderTypeWalkIn;
    }
    if (cleaned == 'appointment') {
      return orderTypeAppointment;
    }
    if (cleaned == 'jobcard' || cleaned == 'job_card') {
      return orderTypeJobCard;
    }
    if (cleaned == 'homevisit' || cleaned == 'home_visit') {
      return orderTypeHomeVisit;
    }
    if (cleaned == 'prescription') {
      return orderTypePrescription;
    }

    return cleaned;
  }

  /// Check if order type is delivery
  static bool isDeliveryOrder(String? orderType) {
    return normalizeOrderType(orderType) == orderTypeDelivery;
  }

  /// Check if order type is dine-in
  static bool isDineInOrder(String? orderType) {
    return normalizeOrderType(orderType) == orderTypeDineIn;
  }

  /// Check if order type is pickup or takeaway (non-delivery, non-dine-in)
  static bool isPickupOrder(String? orderType) {
    final normalized = normalizeOrderType(orderType);
    return normalized == orderTypePickup || normalized == orderTypeTakeaway;
  }

  /// Check if order type requires a rider (only delivery orders)
  static bool requiresRider(String? orderType) {
    return isDeliveryOrder(orderType);
  }

  /// Check if order type is takeaway (pay at counter)
  static bool isTakeawayOrder(String? orderType) {
    return normalizeOrderType(orderType) == orderTypeTakeaway;
  }

  /// Get the next status after 'preparing' based on order type
  static String getNextStatusAfterPreparing(String? orderType) {
    if (isDeliveryOrder(orderType)) {
      return statusNeedsAssignment; // Delivery goes to rider assignment
    }
    return statusPrepared; // All other types go to prepared
  }

  /// Get the next status after 'prepared' based on order type
  static String getNextStatusAfterPrepared(String? orderType) {
    final normalized = normalizeOrderType(orderType);
    if (normalized == orderTypeDineIn) return statusServed;
    if (normalized == orderTypePickup) return statusCollected;
    if (normalized == orderTypeDelivery) return statusDelivered;
    return statusPaid;
  }

  /// Get the completion button text based on order type and current status
  static String getCompletionButtonText(String? orderType,
      {String? currentStatus}) {
    final normalized = normalizeOrderType(orderType);

    // For preparing -> prepared
    if (currentStatus == statusPreparing && !isDeliveryOrder(orderType)) {
      return 'Mark Prepared';
    }

    // For prepared -> next status
    if (currentStatus == statusPrepared) {
      if (normalized == orderTypeDineIn) {
        return 'Mark Served';
      }
      if (normalized == orderTypePickup) {
        return 'Collected';
      }
      if (normalized == orderTypeTakeaway ||
          normalized == orderTypeWalkIn ||
          normalized == orderTypeAppointment ||
          normalized == orderTypeJobCard ||
          normalized == orderTypeHomeVisit ||
          normalized == orderTypePrescription) {
        return 'Mark Paid';
      }
    }

    // For served -> paid (dine-in only)
    if (currentStatus == statusServed) {
      return 'Mark Paid';
    }

    // Legacy fallbacks
    if (isDineInOrder(orderType)) return 'Served to Table';
    if (isPickupOrder(orderType)) return 'Handed to Customer';
    return 'Mark as Delivered';
  }

  /// Get status display text (human readable)
  static String getStatusDisplayText(String? status, {String? orderType}) {
    if (status == null) return '';
    final statusLower = status.toLowerCase();
    switch (statusLower) {
      case 'pending':
        return 'PENDING';
      case 'preparing':
        return 'PREPARING';
      case 'prepared':
        return 'PREPARED';
      case 'served':
        return 'SERVED';
      case 'paid':
        return 'PAID';
      case 'collected':
        return 'COLLECTED';
      case 'needs_rider_assignment':
        if (orderType != null && !isDeliveryOrder(orderType)) {
          return 'PREPARED';
        }
        return 'NEEDS RIDER';
      case 'rider_assigned':
        return 'RIDER ASSIGNED';
      case 'pickedup':
      case 'pickedUp':
        return 'PICKED UP';
      case 'delivered':
        return 'DELIVERED';
      case 'cancelled':
        return 'CANCELLED';
      case 'refunded':
        return 'REFUNDED';
      default:
        return status.toUpperCase();
    }
  }

  // --- PAYMENT METHOD HELPERS ---

  /// Check if payment method is cash-based (requires collection)
  static bool isCashPayment(String? paymentMethod) {
    if (paymentMethod == null || paymentMethod.isEmpty) {
      return true; // Default to cash
    }
    final p = paymentMethod.toLowerCase();
    return p == 'cash' || p == 'cod' || p == 'cash_on_delivery';
  }

  /// Check if payment method is prepaid (already collected)
  static bool isPrepaidPayment(String? paymentMethod) {
    if (paymentMethod == null || paymentMethod.isEmpty) return false;
    final p = paymentMethod.toLowerCase();
    return p == 'online' ||
        p == 'card' ||
        p == 'prepaid' ||
        p == 'apple_pay' ||
        p == 'google_pay' ||
        p == 'wallet' ||
        p == 'wallet_points';
  }

  /// Get display text for payment method
  static String getPaymentDisplayText(String? paymentMethod) {
    if (paymentMethod == null || paymentMethod.isEmpty) return 'CASH';
    switch (paymentMethod.toLowerCase()) {
      case 'cash':
      case 'cod':
      case 'cash_on_delivery':
        return 'CASH';
      case 'online':
      case 'card':
      case 'prepaid':
        return 'PREPAID';
      case 'apple_pay':
        return 'APPLE PAY';
      case 'google_pay':
        return 'GOOGLE PAY';
      case 'wallet':
      case 'wallet_points':
        return 'WALLET POINTS';
      case 'split':
        return 'SPLIT BILL';
      default:
        return paymentMethod.toUpperCase();
    }
  }

  /// Maps ISO 4217 currency codes to their standard decimal places
  static const Map<String, int> currencyDecimalPlaces = {
    'KWD': 3, 'BHD': 3, 'OMR': 3, 'JOD': 3, 'TND': 3, 'IQD': 3,
    'QAR': 2, 'SAR': 2, 'AED': 2, 'USD': 2, 'EUR': 2, 'GBP': 2,
    'INR': 2, 'PKR': 2, 'EGP': 2,
    'JPY': 0, 'KRW': 0, 'VND': 0,
  };

  /// Returns decimal places for the given ISO currency code (defaults to 2).
  static int decimalPlacesForCurrency(String? currencyCode) {
    if (currencyCode == null || currencyCode.trim().isEmpty) return 2;
    return currencyDecimalPlaces[currencyCode.trim().toUpperCase()] ?? 2;
  }
}

/// Extension for String capitalization (used in UI)
extension StringExtension on String {
  String capitalize() {
    if (isEmpty) return this;
    return '${this[0].toUpperCase()}${substring(1)}';
  }

  String toTitleCase() {
    return split(' ').map((word) => word.capitalize()).join(' ');
  }
}

/// Helper class for order number display
class OrderNumberHelper {
  /// Loading indicator text shown while order number is being generated
  static const String loadingText = 'Generating...';

  /// Get display order number from order data.
  ///
  /// Priority:
  ///   1. `orderNumber`
  ///   2. `dailyOrderNumber`
  ///   3. Abbreviated doc ID — fallback for very old orders.
  static String getDisplayNumber(Map<String, dynamic>? data,
      {String? orderId}) {
    if (data == null) return loadingText;

    // 1. Unified orderNumber
    final orderNum = data['orderNumber'];
    if (orderNum != null && orderNum.toString().trim().isNotEmpty) {
      final s = orderNum.toString().trim();
      return s.startsWith('#') ? s : '#$s';
    }

    // 2. Legacy / fallback dailyOrderNumber
    final dailyOrderNumber = data['dailyOrderNumber'];
    if (dailyOrderNumber != null &&
        dailyOrderNumber.toString().trim().isNotEmpty) {
      final s = dailyOrderNumber.toString().trim();
      return s.startsWith('#') ? s : '#$s';
    }

    // 3. If the order was JUST created (< 5 s), Cloud Function / counter
    //    may still be in flight — show loading spinner text.
    final timestamp = data['timestamp'];
    if (timestamp != null) {
      try {
        final orderTime = (timestamp as dynamic).toDate() as DateTime;
        if (DateTime.now().difference(orderTime).inSeconds < 5) {
          return loadingText;
        }
      } catch (_) {}
    }

    // 4. Abbreviated doc ID (legacy orders / counter failure)
    if (orderId != null && orderId.isNotEmpty) {
      final len = orderId.length < 6 ? orderId.length : 6;
      return '#${orderId.substring(0, len).toUpperCase()}';
    }

    return loadingText;
  }

  /// Check if the order number is still being generated.
  static bool isLoading(Map<String, dynamic>? data) {
    if (data == null) return true;
    // Check unified orderNumber
    final orderNum = data['orderNumber'];
    if (orderNum != null && orderNum.toString().trim().isNotEmpty) {
      return false;
    }
    // Legacy Cloud Function field
    final dailyOrderNumber = data['dailyOrderNumber'];
    return dailyOrderNumber == null ||
        dailyOrderNumber.toString().trim().isEmpty;
  }

  /// Format a short, customer-friendly pickup token (e.g. #042) for kiosk screens and slips.
  static String formatKioskToken(dynamic rawOrderNumber) {
    if (rawOrderNumber == null) return '...';
    final s = rawOrderNumber.toString().replaceAll('#', '').trim();
    if (s.isEmpty) return '...';
    // If it's a long sequence like 202692642, extract the sequence suffix (up to 3 digits)
    if (s.length > 3) {
      return '#${s.substring(s.length - 3)}';
    }
    return '#${s.padLeft(3, '0')}';
  }

  /// Format a short order number (without leading `#`) for printed receipts,
  /// KOTs, and POS headers — preserving full sequence values past 999 so
  /// daily order numbers never wrap around and collide.
  ///
  /// Examples:
  /// - `orderSequence: 7` -> `007`
  /// - `orderSequence: 1005` -> `1005`
  /// - `20261219042` -> `042`
  /// - `202612191000` -> `1000`
  /// - `#ZKD-260107-007` -> `007`
  /// - `#ZKD-260107-1234` -> `1234`
  /// - `ORD-12345` -> `12345`
  /// - `Generating...` with `fallbackId: 'ab12cd'` -> `2CD`
  static String formatShortNumber(
    dynamic rawOrderNumber, {
    String? fallbackId,
    dynamic orderSequence,
    String? datePrefixHint,
  }) {
    final seqInt = orderSequence is int
        ? orderSequence
        : (orderSequence is num
            ? orderSequence.toInt()
            : int.tryParse(orderSequence?.toString().trim() ?? ''));
    if (seqInt != null && seqInt > 0) {
      return seqInt < 1000 ? seqInt.toString().padLeft(3, '0') : '$seqInt';
    }

    String clean =
        (rawOrderNumber ?? '').toString().replaceAll('#', '').trim();
    if (clean.isEmpty || clean.toLowerCase() == loadingText.toLowerCase()) {
      clean = (fallbackId ?? '').replaceAll('#', '').trim();
    }
    if (clean.isEmpty) return '';

    // Hyphenated / delimited formats (e.g. ZKD-260107-042, ZKD-260107-1005, ORD-12345)
    if (clean.contains('-')) {
      final lastPart = clean.split('-').last.trim();
      if (lastPart.isNotEmpty) {
        if (RegExp(r'^\d+$').hasMatch(lastPart)) {
          final parsed = int.tryParse(lastPart);
          if (parsed != null && parsed >= 0) {
            return parsed < 1000
                ? parsed.toString().padLeft(3, '0')
                : '$parsed';
          }
        }
        return lastPart.length > 5
            ? lastPart.substring(lastPart.length - 3).toUpperCase()
            : lastPart.toUpperCase();
      }
    }

    // Pure numeric formats (date-prefixed daily sequences like 202612191000 or raw 42 / 1005)
    if (RegExp(r'^\d+$').hasMatch(clean)) {
      if (datePrefixHint != null &&
          datePrefixHint.isNotEmpty &&
          clean.startsWith(datePrefixHint) &&
          clean.length > datePrefixHint.length) {
        final seqPart = clean.substring(datePrefixHint.length);
        final parsed = int.tryParse(seqPart);
        if (parsed != null && parsed >= 0) {
          return parsed < 1000
              ? parsed.toString().padLeft(3, '0')
              : '$parsed';
        }
      }

      // Heuristic for Cloud Functions formatOrderNumber: `${year}${month}${day}${seq}`
      if (clean.length >= 8 && clean.startsWith('20')) {
        // Prefer standard 8-digit YYYYMMDD prefix when valid (e.g. 202612191000 -> 1000)
        final m8 = RegExp(
          r'^(20\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01]))(\d+)$',
        ).firstMatch(clean);
        if (m8 != null) {
          final seq = int.tryParse(m8.group(2)!);
          if (seq != null && seq >= 0) {
            return seq < 1000 ? seq.toString().padLeft(3, '0') : '$seq';
          }
        }
        // Unpadded month/day formats (e.g. 2026926042 -> 042, 2026951002 -> 1002)
        final mShort = RegExp(
          r'^(20\d{2}(?:[1-9]|1[0-2])(?:[1-9]|[12]\d|3[01]))(\d+)$',
        ).firstMatch(clean);
        if (mShort != null) {
          final seq = int.tryParse(mShort.group(2)!);
          if (seq != null && seq >= 0) {
            return seq < 1000 ? seq.toString().padLeft(3, '0') : '$seq';
          }
        }
      }

      // Plain numeric sequence (e.g. 7 -> 007, 42 -> 042, 1000 -> 1000)
      final parsed = int.tryParse(clean);
      if (parsed != null && parsed >= 0) {
        return parsed < 1000 ? parsed.toString().padLeft(3, '0') : '$parsed';
      }
    }

    if (clean.length > 3) {
      return clean.substring(clean.length - 3).toUpperCase();
    }
    return clean.toUpperCase();
  }

  /// Derives the short order number directly from a Firestore order map,
  /// using `orderSequence` when present (exact for sequences > 999) and
  /// falling back to `datePrefixHint` / `formatShortNumber`.
  static String formatShortFromOrder(
    Map<String, dynamic>? data, {
    String? orderId,
  }) {
    if (data == null) {
      return formatShortNumber(null, fallbackId: orderId);
    }
    String? datePrefixHint;
    final businessDate = data['businessDate']?.toString().trim();
    if (businessDate != null &&
        RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(businessDate)) {
      final parts = businessDate.split('-');
      final m = int.tryParse(parts[1]);
      final d = int.tryParse(parts[2]);
      if (m != null && d != null) {
        datePrefixHint = '${parts[0]}$m$d';
      }
    }
    return formatShortNumber(
      getDisplayNumber(data, orderId: orderId),
      fallbackId: orderId,
      orderSequence: data['orderSequence'],
      datePrefixHint: datePrefixHint,
    );
  }
}
