// lib/Screens/pos/pos_payment_dialog.dart
// Full-screen payment dialog with guest split-bill support.

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../../../main.dart';
import '../../../../constants.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/critical_modal_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../../../services/pos/pos_models.dart';
import '../../../../services/pos/pos_money.dart';
import '../../../../services/pos/pos_order_lifecycle.dart';
import '../../../../services/pos/pos_service.dart';
import '../../services/promotions/discount_engine.dart';
import '../../services/wallet/wallet_service.dart';
import '../../services/wallet/wallet_pos_payment_settlement.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/app_logger.dart';
import '../../core/app_scroll_behavior.dart';
import '../core/ConnectionUtils.dart';
import 'components/aggregator_manual_punch_sheet.dart';
import 'itemized_split_bill_dialog.dart';

enum _BillPaymentMode { fullBill, splitBill }


class _BillShare {
  final String label;
  final double amount;
  final PosPayment? payment;

  const _BillShare({
    required this.label,
    required this.amount,
    this.payment,
  });

  bool get isPaid => payment != null;

  _BillShare copyWith({
    String? label,
    double? amount,
    PosPayment? payment,
    bool clearPayment = false,
  }) {
    return _BillShare(
      label: label ?? this.label,
      amount: amount ?? this.amount,
      payment: clearPayment ? null : (payment ?? this.payment),
    );
  }
}

class PosPaymentDialog extends StatefulWidget {
  final double totalAmount;
  final double existingTableTotal;
  final List<DocumentSnapshot> existingOrders;
  final void Function(String? orderId) onPaymentComplete;

  /// When true, the dialog returns a PosPayment object via Navigator.pop()
  /// instead of submitting an order. Used by TableOrdersDialog for paying
  /// existing orders.
  final bool returnPaymentOnly;

  /// Optional items to include in itemized split, e.g., bulk order line items
  final List<Map<String, dynamic>>? additionalItems;

  /// When true, restricts totals, line items, and settlement strictly to
  /// [existingOrders] instead of reading shared PosService ongoing/cart state.
  final bool useExplicitOrdersOnly;

  const PosPaymentDialog({
    super.key,
    required this.totalAmount,
    required this.onPaymentComplete,
    required this.branchIds,
    this.existingTableTotal = 0.0,
    this.existingOrders = const [],
    this.returnPaymentOnly = false,
    this.additionalItems,
    this.useExplicitOrdersOnly = false,
  });

  final List<String> branchIds;

  @override
  State<PosPaymentDialog> createState() => _PosPaymentDialogState();
}

class _PosPaymentDialogState extends State<PosPaymentDialog> {
  static const int _minGuestCount = 2;
  Route<dynamic>? _dialogRoute;
  CriticalModalLease? _criticalLease;
  // EC-PAY-4 FIX: Increase maximum guest count to 20 for large group bookings
  static const int _maxGuestCount = 20;
  int get _decimalPlaces => PosMoney.globalDecimalPlaces.clamp(0, 3);
  double get _minorDivisor => math.pow(10, _decimalPlaces).toDouble();
  double get _currencyEpsilon => _decimalPlaces == 3 ? 0.001 : 0.01;
  String _fmtFixed(double value) => value.toStringAsFixed(_decimalPlaces);

  String _selectedMethod = 'cash';
  String _inputAmount = '';
  bool _isProcessing = false;
  bool _walletPrimed = false;
  bool _walletLoading = false;
  bool _walletSettingsChecked = false;
  bool _walletSettingsLoading = false;
  bool _walletSettingsUsable = true;
  bool _walletNameLocked = false;
  bool _walletIsOffline = false;
  String? _walletSettingsMessage;
  String? _walletError;
  String? _walletResolvedPhone;
  WalletBalance? _walletBalance;
  final WalletService _walletService = WalletService();
  final TextEditingController _walletPhoneController = TextEditingController();
  final TextEditingController _walletNameController = TextEditingController();
  final TextEditingController _walletRedeemController = TextEditingController();
  final TextEditingController _walletCashTenderController =
      TextEditingController();
  Timer? _walletLookupDebounce;
  final List<WalletHold> _openWalletHolds = [];
  final Set<String> _externalWalletHoldIds = <String>{};
  String? _attemptOperationId;
  late final WalletPosPaymentSettlement _walletSettlement =
      WalletPosPaymentSettlement(walletService: _walletService);
  bool _walletOrderWriteSucceeded = false;
  bool _walletReturnedPaymentOnly = false;

  String _walletRemainderMethod = 'cash';
  _BillPaymentMode _paymentMode = _BillPaymentMode.fullBill;
  int _guestCount = 2;
  List<_BillShare> _shares = [];
  int _selectedShareIndex = 0;
  List<TextEditingController> _guestNameControllers = [];
  TouchKeyboardController? _touchKeyboard;
  final ScrollController _paymentInfoScrollController = ScrollController();

  AppThemeColors get _colors => context.appColors;

  Color get _primary => _colors.primary;
  Color get _onPrimary => _colors.onPrimary;
  Color get _pageBackground => _colors.pageBackground;
  Color get _surface => _colors.surface;
  Color get _surfaceRaised => _colors.surfaceRaised;
  Color get _surfaceSubtle => _colors.surfaceSubtle;
  Color get _border => _colors.border;
  Color get _textPrimary => _colors.textPrimary;
  Color get _textSecondary => _colors.textSecondary;
  Color get _textMuted => _colors.textMuted;
  Color get _success => _colors.success;
  Color get _warning => _colors.warning;
  Color get _danger => _colors.danger;

  Color _tint(Color color, double alpha) => color.withValues(alpha: alpha);

  BoxDecoration _cardDecoration({
    Color? color,
    Color? borderColor,
    double radius = 16,
  }) {
    return BoxDecoration(
      color: color ?? _surfaceRaised,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderColor ?? _border),
    );
  }

  late double _liveExistingTableTotal = widget.existingTableTotal;

  @override
  void initState() {
    super.initState();
    _liveExistingTableTotal = widget.existingTableTotal;
    _initializeSplitShares();
    _syncInputWithSelection();
    _recheckLiveTableTotal();
  }

  List<DocumentSnapshot> _effectiveExistingOrders(PosService pos) {
    if (widget.useExplicitOrdersOnly) {
      return widget.existingOrders;
    }
    return pos.ongoingOrders.isNotEmpty
        ? pos.ongoingOrders
        : widget.existingOrders;
  }

  // EC-PAY-5 FIX: Re-verify live outstanding total so table/loaded totals reflect partial payments
  void _recheckLiveTableTotal() {
    if (widget.useExplicitOrdersOnly && widget.existingOrders.isEmpty) return;
    final pos = context.read<PosService>();
    final docs = _effectiveExistingOrders(pos);
    if (docs.isEmpty) return;

    final ongoingTotal = docs.fold<double>(0.0, (runningTotal, doc) {
      final data = doc.data();
      if (data == null || data is! Map) return runningTotal;
      final normalized = PosService.normalizeOrderDataForPos(
        Map<String, dynamic>.from(data),
        fallbackOrderId: doc.id,
      );
      return runningTotal + PosService.getOutstandingAmount(normalized);
    });
    if ((ongoingTotal - _liveExistingTableTotal).abs() > _currencyEpsilon &&
        ongoingTotal >= 0) {
      if (mounted) {
        setState(() {
          _liveExistingTableTotal = _roundMoney(ongoingTotal);
          if (_isSplitBill && !_hasCollectedShares) {
            _initializeSplitShares();
          } else {
            _syncInputWithSelection();
          }
        });
      }
    }
  }

  void _detachGuestNameControllers() {
    if (_guestNameControllers.isEmpty) return;
    final kb = _touchKeyboard;
    if (kb == null) return;
    for (final c in _guestNameControllers) {
      kb.detachIfMatching(c);
    }
  }

  @override
  void dispose() {
    _detachGuestNameControllers();
    final lease = _criticalLease;
    _criticalLease = null;
    if (lease != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        lease.release();
      });
    }
    for (final c in _guestNameControllers) {
      c.dispose();
    }
    _walletPhoneController.dispose();
    _walletNameController.dispose();
    _walletRedeemController.dispose();
    _walletCashTenderController.dispose();
    _paymentInfoScrollController.dispose();
    _walletLookupDebounce?.cancel();
    // C3 & E2 FIX: Ensure wallet holds (including itemized split holds) are released with retries and logging
    if (!_isSuccess &&
        !_walletOrderWriteSucceeded &&
        !_walletReturnedPaymentOnly &&
        (_openWalletHolds.isNotEmpty || _externalWalletHoldIds.isNotEmpty)) {
      unawaited(_releaseOpenWalletHolds(reason: 'dialog_disposed'));
    }
    // SEC-4 FIX: Clear points from memory when dialog pops
    _walletBalance = null;
    _openWalletHolds.clear();
    _externalWalletHoldIds.clear();
    super.dispose();
  }

  Future<void> _releaseOpenWalletHolds({String reason = 'payment_dialog_closed'}) async {
    if (_isSuccess ||
        _walletOrderWriteSucceeded ||
        _walletReturnedPaymentOnly ||
        (_openWalletHolds.isEmpty && _externalWalletHoldIds.isEmpty)) {
      return;
    }
    final holdIds = <String>{
      ..._openWalletHolds.map((h) => h.holdId),
      ..._externalWalletHoldIds,
    };
    _openWalletHolds.clear();
    _externalWalletHoldIds.clear();
    for (final holdId in holdIds) {
      if (holdId.trim().isEmpty) continue;
      for (int attempt = 0; attempt < 3; attempt++) {
        try {
          await _walletService.releaseRedemptionHold(
            operationId: _walletReleaseOperationId(holdId, reason),
            holdId: holdId,
            branchId: _primaryBranchId,
            reason: reason,
          );
          debugPrint('✅ Released wallet hold $holdId on dialog exit');
          break;
        } catch (error, stackTrace) {
          AppLogger.error(
            'pos_payment_dialog: Failed to release wallet hold $holdId (attempt ${attempt + 1})',
            error: error,
            stackTrace: stackTrace,
          );
          if (attempt < 2) {
            await Future.delayed(const Duration(milliseconds: 300));
          }
        }
      }
    }
  }

  /// Gather all billable line items from cart + existing unpaid orders.
  List<Map<String, dynamic>> get _allLineItems {
    final items = <Map<String, dynamic>>[];
    final pos = context.read<PosService>();
    final docs = _effectiveExistingOrders(pos);
    // Items from existing ongoing orders
    for (final doc in docs) {
      final rawData = doc.data();
      if (rawData == null || rawData is! Map) continue;
      final data = Map<String, dynamic>.from(rawData);
      final isPaid = data['isPaid'] == true || data['paymentStatus'] == 'paid';
      if (isPaid) continue;
      final rawItems = data['items'] ?? data['orderItems'] ?? [];
      if (rawItems is Iterable) {
        for (final item in rawItems) {
          if (item is Map<String, dynamic>) {
            items.add(Map<String, dynamic>.from(item));
          } else if (item is Map) {
            items.add(item.map((k, v) => MapEntry(k.toString(), v)));
          } else if (item != null) {
            try {
              items.add(Map<String, dynamic>.from(item as dynamic));
            } catch (_) {}
          }
        }
      }
    }
    // Items from current cart (only when not scoped to explicit existing orders)
    if (!widget.useExplicitOrdersOnly) {
      for (final cartItem in pos.cartItems) {
        items.add(cartItem.toOrderItemMap());
      }
    }
    // Additional items (bulk order etc.)
    if (widget.additionalItems != null) {
      items.addAll(widget.additionalItems!);
    }
    return items;
  }

  bool get _isSplitBill => _paymentMode == _BillPaymentMode.splitBill;

  bool get _splitBillingEnabled {
    return FeatureAccessMatrix.requirementForPosSubFeature(
      'split_billing',
    ).allowsOperational(context.read<AppFeatureService>());
  }

  double get _grandTotal =>
      _roundMoney(widget.totalAmount + _liveExistingTableTotal);

  double get _enteredAmount {
    if (_inputAmount.isEmpty) return 0;
    // Round to prevent precision errors
    return (double.tryParse(_inputAmount) ?? 0);
  }

  double get _calculatedSubtotal {
    if (widget.additionalItems != null && widget.additionalItems!.isNotEmpty) {
      return widget.additionalItems!.fold(0.0, (runningTotal, item) {
        final total = (item['total'] as num?)?.toDouble();
        if (total != null && total > 0) return runningTotal + total;
        final price = (item['price'] as num?)?.toDouble() ?? 0.0;
        final qty = (item['quantity'] as num?)?.toInt() ?? 1;
        final rawAddons = item['addons'] ?? item['addOns'] ?? item['modifiers'] ?? item['extras'];
        double addonTotal = 0;
        if (rawAddons is Iterable) {
          for (final a in rawAddons) {
            if (a is Map) {
              final rawCount = a['count'] ?? a['quantity'] ?? a['qty'] ?? 1;
              final count = (rawCount is num)
                  ? rawCount.toInt()
                  : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
              final aPrice = ((a['price'] ?? a['amount'] ?? a['variantprice']) as num?)?.toDouble() ?? 0.0;
              addonTotal += aPrice * (count > 0 ? count : 1);
            }
          }
        }
        final discPercent = (item['discountPercent'] as num?)?.toDouble() ?? 0.0;
        final gross = (price + addonTotal) * qty;
        final disc = gross * (discPercent / 100);
        return runningTotal + (gross - disc);
      });
    }
    if (widget.useExplicitOrdersOnly) {
      double existingSub = 0.0;
      for (final doc in widget.existingOrders) {
        final rawData = doc.data();
        if (rawData == null || rawData is! Map) continue;
        final normalized = PosService.normalizeOrderDataForPos(
          Map<String, dynamic>.from(rawData),
          fallbackOrderId: doc.id,
        );
        existingSub += (normalized['subtotal'] as num?)?.toDouble() ?? 0.0;
      }
      return existingSub > 0 ? _roundMoney(existingSub) : _liveExistingTableTotal;
    }
    final pos = context.read<PosService>();
    return pos.subtotal + _liveExistingTableTotal;
  }

  int get _selectedUnpaidShareIndex {
    if (!_isSplitBill || _shares.isEmpty) return -1;
    if (_selectedShareIndex >= 0 &&
        _selectedShareIndex < _shares.length &&
        !_shares[_selectedShareIndex].isPaid) {
      return _selectedShareIndex;
    }
    return _shares.indexWhere((share) => !share.isPaid);
  }

  double get _currentTargetAmount {
    if (!_isSplitBill) return _grandTotal;
    final index = _selectedUnpaidShareIndex;
    if (index < 0) return 0;
    return _shares[index].amount;
  }

  double get _currentChangeAmount {
    if (_selectedMethod != 'cash') return 0;
    final entered = PosMoney.fromDouble(_enteredAmount);
    final target = PosMoney.fromDouble(_currentTargetAmount);
    return (entered - target).clampZero().toDouble();
  }

  double get _paidTotal {
    var sum = PosMoney.zero();
    for (final share in _shares) {
      final applied = share.payment?.appliedAmount ?? 0;
      sum += PosMoney.fromDouble(applied);
    }
    return sum.toDouble();
  }

  double get _remainingTotal {
    final grand = PosMoney.fromDouble(_grandTotal);
    final paid = PosMoney.fromDouble(_paidTotal);
    return (grand - paid).clampZero().toDouble();
  }

  bool get _allSharesCollected =>
      _isSplitBill &&
      _shares.isNotEmpty &&
      _shares.every((share) => share.isPaid) &&
      _remainingTotal <= _currencyEpsilon;

  bool get _hasCollectedShares => _shares.any((share) => share.isPaid);

  // EC-PAY-1 FIX: Validate that sum of split shares matches order total
  bool get _sharesTotalMatchesGrandTotal {
    if (!_isSplitBill || _shares.isEmpty) return true;
    final sum = _shares.fold<double>(0.0, (acc, s) => acc + s.amount);
    return (sum - _grandTotal).abs() <= _currencyEpsilon;
  }

  bool get _canCollectCurrentShare {
    if (!_isSplitBill) return false;
    if (_selectedUnpaidShareIndex < 0) {
      return false;
    }
    // M3: Disallow collecting a zero-amount split share leg.
    if (_currentTargetAmount <= _currencyEpsilon) {
      return false;
    }
    if (_selectedMethod == 'cash') {
      return _enteredAmount >= (_currentTargetAmount - _currencyEpsilon);
    }
    return true;
  }

  bool get _canValidate {
    if (_grandTotal <= 0) return false;
    if (_isSplitBill) {
      // EC-PAY-1: Cannot validate if shares sum does not equal grand total
      if (!_sharesTotalMatchesGrandTotal) return false;
      if (!_allSharesCollected && _isWalletMethod) {
        return _canCollectCurrentShare && _walletCanPayCurrent;
      }
      return _allSharesCollected || _canCollectCurrentShare;
    }
    if (_selectedMethod == 'cash') {
      return _enteredAmount >= (_grandTotal - _currencyEpsilon);
    }
    if (_isWalletMethod) return _walletCanPayCurrent;
    return true;
  }

  bool get _showNumpad =>
      _selectedMethod == 'cash' && (!_isSplitBill || !_allSharesCollected);

  String get _primaryButtonLabel {
    if (_isSplitBill) {
      if (_allSharesCollected) return 'Complete Split Bill';
      final shareIndex = _selectedUnpaidShareIndex;
      if (shareIndex >= 0) {
        return 'Collect ${_shares[shareIndex].label}';
      }
      return 'Collect Payment';
    }
    return 'Validate Payment';
  }

  bool _isSuccess = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _touchKeyboard = TouchKeyboardScope.maybeOf(context);
    _dialogRoute ??= ModalRoute.of(context);
    _primeWalletCustomerFields();
    _ensureWalletSettingsLoaded();
    if (_criticalLease == null) {
      try {
        _criticalLease =
            context.read<CriticalModalService>().acquire('pos_payment');
      } catch (e) {
        debugPrint('⚠️ POS payment critical lock unavailable: $e');
      }
    }
  }

  String get _primaryBranchId => widget.branchIds
      .map((id) => id.trim())
      .firstWhere((id) => id.isNotEmpty, orElse: () => '');

  bool get _walletFeatureEnabled {
    try {
      return const FeatureAccessRequirement(
        label: 'Wallet',
        anyOf: [FeatureKey('finance', 'wallet')],
      ).allowsOperational(context.read<AppFeatureService>());
    } catch (_) {
      return false;
    }
  }

  bool get _isWalletMethod => _selectedMethod == 'wallet_points';

  void _ensureWalletSettingsLoaded() {
    if (_walletSettingsChecked || _walletSettingsLoading) {
      return;
    }
    bool featureEnabled;
    try {
      featureEnabled = const FeatureAccessRequirement(
        label: 'Wallet',
        anyOf: [FeatureKey('finance', 'wallet')],
      ).allowsOperational(context.read<AppFeatureService>());
    } catch (_) {
      featureEnabled = false;
    }
    if (!featureEnabled) return;
    _walletSettingsLoading = true;
    _walletService.getSettings().then((settings) {
      if (!mounted) return;
      setState(() {
        _walletSettingsChecked = true;
        _walletSettingsLoading = false;
        _walletSettingsUsable = settings.configured && settings.enabled;
        _walletSettingsMessage = _walletSettingsUsable
            ? null
            : 'Wallet settings are not ready yet. Enable wallet settings before collecting points.';
      });
    }).catchError((error) {
      if (!mounted) return;
      setState(() {
        _walletSettingsChecked = true;
        _walletSettingsLoading = false;
        _walletSettingsUsable = false;
        _walletSettingsMessage =
            'Wallet settings could not be loaded. Retry before collecting wallet payment.';
      });
      debugPrint('Wallet settings unavailable in POS payment dialog: $error');
    });
  }

  void _retryWalletSettings() {
    setState(() {
      _walletSettingsChecked = false;
      _walletSettingsLoading = false;
      _walletSettingsUsable = true;
      _walletSettingsMessage = null;
    });
    _ensureWalletSettingsLoaded();
  }

  int get _walletPointValueMinor {
    final value = _walletBalance?.pointValueMinor ??
        _walletBalance?.settings.pointValueMinor;
    return (value == null || value <= 0) ? 100 : value;
  }

  int _walletPointsForAmount(double amount) {
    if (amount <= 0) return 0;
    // H4: Floor so customers are never overcharged extra points.
    return ((amount * _minorDivisor) / _walletPointValueMinor).floor();
  }

  double _walletValueForPoints(int points) {
    if (points <= 0) return 0;
    return _roundMoney(points * _walletPointValueMinor / _minorDivisor);
  }

  int _walletMaxRedeemPointsFor(double targetAmount) {
    final balance = _walletBalance;
    if (balance == null || targetAmount <= 0) return 0;
    final settings = balance.settings;
    final targetMinor = (targetAmount * _minorDivisor).round();
    var maxPoints = math.min(
      balance.availablePoints,
      _walletPointsForAmount(targetAmount),
    );
    if (settings.maxRedeemPointsPerOrder > 0) {
      maxPoints = math.min(maxPoints, settings.maxRedeemPointsPerOrder);
    }
    if (settings.maxRedeemPercent > 0 && settings.maxRedeemPercent < 100) {
      final maxValueMinor =
          (targetMinor * settings.maxRedeemPercent / 100).floor();
      maxPoints = math.min(maxPoints, maxValueMinor ~/ _walletPointValueMinor);
    }
    return math.max(0, maxPoints);
  }

  double _walletMaxRedeemValueFor(double targetAmount) {
    final maxPoints = _walletMaxRedeemPointsFor(targetAmount);
    return _roundMoney(
      math.min(_walletValueForPoints(maxPoints), targetAmount),
    );
  }

  bool _walletMeetsMinimumRedeem(int points) {
    final minRedeem = _walletBalance?.settings.minRedeemPoints ?? 1;
    return points >= math.max(1, minRedeem);
  }

  int _parseWalletRedeemPoints(double targetAmount) {
    final balance = _walletBalance;
    if (balance == null || targetAmount <= 0) return 0;
    final maxAvailablePoints = _walletMaxRedeemPointsFor(targetAmount);
    if (maxAvailablePoints <= 0) return 0;
    
    final numInput = double.tryParse(_walletRedeemController.text) ?? 0.0;
    final maxAllowedValue = _walletMaxRedeemValueFor(targetAmount);
    final val = numInput.clamp(0.0, maxAllowedValue);

    return _walletPointsForAmount(val).clamp(0, maxAvailablePoints);
  }

  int get _walletRedeemPointsForCurrent {
    if (!_isWalletMethod || _isSplitBill) {
      return _walletPointsForAmount(_currentTargetAmount);
    }
    return _parseWalletRedeemPoints(_currentTargetAmount);
  }

  double get _walletRedeemValueForCurrent {
    if (!_isWalletMethod) return 0;
    if (_isSplitBill) return _currentTargetAmount;
    final points = _walletRedeemPointsForCurrent;
    return math.min(_walletValueForPoints(points), _currentTargetAmount);
  }

  double get _walletRemainderAmount {
    if (!_isWalletMethod || _isSplitBill) return 0;
    return _roundMoney(
      (_currentTargetAmount - _walletRedeemValueForCurrent)
          .clamp(0, double.infinity),
    );
  }

  double get _walletCashTendered {
    final raw = _walletCashTenderController.text.trim();
    final remainder = _walletRemainderAmount;
    if (remainder <= _currencyEpsilon) return 0;
    if (raw.isEmpty) return remainder;
    final parsed = (double.tryParse(raw) ?? 0)
        .clamp(0, AppConstants.maxOrderTotal)
        .toDouble();
    return parsed;
  }

  double get _walletCashChange {
    if (!_isWalletMethod || _isSplitBill || _walletRemainderMethod != 'cash') {
      return 0;
    }
    return _roundMoney(
      (_walletCashTendered - _walletRemainderAmount).clamp(0, double.infinity),
    );
  }

  bool get _walletCanPayCurrent {
    if (!_isWalletMethod) return true;
    if (_walletIsOffline) return false;
    if (!_walletSettingsUsable || _walletSettingsLoading) return false;
    final balance = _walletBalance;
    if (balance == null || !balance.isActive) return false;
    if (_isSplitBill) {
      final points = _walletPointsForAmount(_currentTargetAmount);
      return points > 0 &&
          balance.availablePoints >= points &&
          _walletMaxRedeemPointsFor(_currentTargetAmount) >= points &&
          _walletMeetsMinimumRedeem(points);
    }
    final points = _walletRedeemPointsForCurrent;
    if (points <= 0 ||
        balance.availablePoints < points ||
        !_walletMeetsMinimumRedeem(points)) {
      return false;
    }
    final remainder = _walletRemainderAmount;
    if (remainder <= _currencyEpsilon) return true;
    if (_walletRemainderMethod == 'cash') {
      return _walletCashTendered >= (remainder - _currencyEpsilon);
    }
    return _walletRemainderMethod == 'card';
  }

  void _primeWalletCustomerFields() {
    if (_walletPrimed) return;
    _walletPrimed = true;
    String phone = '';
    String name = '';
    if (!widget.useExplicitOrdersOnly) {
      try {
        final pos = context.read<PosService>();
        phone = pos.customerPhone?.trim() ?? '';
        name = pos.customerName.trim();
      } catch (_) {}
    }
    for (final order in widget.existingOrders) {
      final raw = order.data();
      if (raw is! Map) continue;
      final data = Map<String, dynamic>.from(raw);
      final customerMap = data['customer'] is Map ? data['customer'] as Map : null;
      phone = phone.isNotEmpty
          ? phone
          : (data['customerPhone'] ?? customerMap?['phone'] ?? '')
              .toString()
              .trim();
      name = name.isNotEmpty && name != 'Walk-in Customer'
          ? name
          : (data['customerName'] ?? customerMap?['name'] ?? '')
              .toString()
              .trim();
    }
    _walletPhoneController.text = _formatWalletPhoneInput(phone);
    _walletNameController.text = name.isEmpty ? 'Walk-in Customer' : name;
  }

  String _formatWalletPhoneInput(String value) {
    final digits = value.replaceAll(RegExp(r'[^0-9+]'), '');
    if (digits.isEmpty) return '';
    return digits.length > 16 ? digits.substring(0, 16) : digits;
  }

  String get _normalizedWalletPhone {
    final raw = _walletPhoneController.text.trim();
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length == 8) {
      return '+974$digits';
    } else if (digits.length == 11 && digits.startsWith('974')) {
      return '+$digits';
    } else if (raw.startsWith('+')) {
      return raw;
    } else if (digits.isNotEmpty) {
      return '+$digits';
    }
    return '';
  }

  String _sanitizeMoneyInput(String value, {required double maxValue}) {
    final maxDecimals = _decimalPlaces;
    final buffer = StringBuffer();
    var hasDecimal = false;
    var decimalCount = 0;
    for (final unit in value.runes) {
      final char = String.fromCharCode(unit);
      if (RegExp(r'[0-9]').hasMatch(char)) {
        if (hasDecimal) {
          if (decimalCount >= maxDecimals) continue;
          decimalCount++;
        }
        buffer.write(char);
      } else if (char == '.' && !hasDecimal && maxDecimals > 0) {
        hasDecimal = true;
        buffer.write(buffer.isEmpty ? '0.' : '.');
      }
    }
    var sanitized = buffer.toString();
    if (sanitized.isEmpty || sanitized == '0.') return sanitized;
    final parsed = double.tryParse(sanitized) ?? 0;
    if (parsed > maxValue) {
      sanitized = _fmtFixed(maxValue);
    }
    if (sanitized.length > 12) {
      final parsedCapped = double.tryParse(sanitized) ?? 0;
      sanitized = _fmtFixed(parsedCapped);
    }
    return sanitized;
  }

  void _setControllerText(
    TextEditingController controller,
    String text,
  ) {
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _handleWalletPhoneChanged(String value) {
    final sanitized = _formatWalletPhoneInput(value);
    if (sanitized != value) {
      _setControllerText(_walletPhoneController, sanitized);
    }
    _walletLookupDebounce?.cancel();
    setState(() {
      _walletBalance = null;
      _walletError = null;
      _walletRedeemController.clear();
      _walletCashTenderController.clear();
      if (_walletNameLocked || _walletResolvedPhone != null) {
        _walletNameController.clear();
      }
      _walletNameLocked = false;
      _walletResolvedPhone = null;
    });
    final phone = sanitized.trim();
    if (phone.replaceAll(RegExp(r'[^0-9]'), '').length >= 6) {
      _walletLookupDebounce = Timer(
        const Duration(milliseconds: 650),
        () => _loadWalletBalance(automatic: true),
      );
    }
  }

  void _handleWalletRedeemChanged(String value) {
    final sanitized =
        _walletRedeemController.text.replaceAll(RegExp(r'[^0-9.]'), '');
    final numInput = double.tryParse(sanitized) ?? 0.0;

    final maxVal = _walletMaxRedeemValueFor(_currentTargetAmount);
    if (numInput > maxVal) {
      _setControllerText(_walletRedeemController, _fmtFixed(maxVal));
    }

    setState(() {
      if (_walletRemainderMethod == 'cash' &&
          _walletCashTenderController.text.isNotEmpty) {
        final cappedTender = _sanitizeMoneyInput(
          _walletCashTenderController.text,
          maxValue: AppConstants.maxOrderTotal,
        );
        if (cappedTender != _walletCashTenderController.text) {
          _setControllerText(_walletCashTenderController, cappedTender);
        }
      }
    });
  }

  void _handleWalletCashTenderChanged(String value) {
    final sanitized = _sanitizeMoneyInput(
      value,
      maxValue: AppConstants.maxOrderTotal,
    );
    if (sanitized != value) {
      _setControllerText(_walletCashTenderController, sanitized);
    }
    setState(() {});
  }

  void _closeDialog<T extends Object?>([T? result]) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        final navigator = Navigator.maybeOf(context);
        final route = _dialogRoute;
        if (navigator == null || route == null) return;
        if (route.isCurrent && navigator.canPop()) {
          navigator.pop<T>(result);
        } else if (route.isActive) {
          navigator.removeRoute(route, result);
        }
      } catch (e) {
        debugPrint('⚠️ Failed to close POS payment dialog safely: $e');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final availableHeight = math.max(360.0, viewport.height - 32);
    final dialogWidth = math.min(980.0, math.max(320.0, viewport.width - 32));
    final dialogHeight = math.min(700.0, availableHeight);
    final isCompact = dialogWidth < 760;

    return PopScope(
      canPop: !_isProcessing && !_isSuccess,
      // C3 FIX: Trigger hold release via PopScope callback
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          unawaited(_releaseOpenWalletHolds(reason: 'dialog_popped'));
        }
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Container(
          width: dialogWidth,
          constraints: BoxConstraints(
            maxHeight: dialogHeight,
            minHeight: math.min(520.0, availableHeight),
          ),
          decoration: BoxDecoration(
            color: _surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: _border),
            boxShadow: _colors.panelShadow(blur: 30, y: 16),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: TouchDialogKeyboardHost(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
              if (isCompact)
                Column(
                  children: [
                    Expanded(child: _buildPaymentInfoPanel(isCompact: true)),
                    if (_showNumpad)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: math.min(340.0, dialogHeight * 0.48),
                        ),
                        child: _buildNumpadPanel(isCompact: true),
                      ),
                  ],
                )
              else
                Row(
                  children: [
                    Expanded(
                      flex: 6,
                      child: _buildPaymentInfoPanel(),
                    ),
                    if (_showNumpad)
                      Expanded(
                        flex: 4,
                        child: _buildNumpadPanel(),
                      ),
                  ],
                ),
              if (_isSuccess)
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: _surface.withValues(alpha: 0.96),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Center(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0.0, end: 1.0),
                        duration: const Duration(milliseconds: 500),
                        curve: Curves.elasticOut,
                        builder: (context, value, child) {
                          return Transform.scale(
                            scale: value,
                            child: Container(
                              padding: const EdgeInsets.all(32),
                              decoration: BoxDecoration(
                                color: _tint(_success, 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.check_circle,
                                color: _success,
                                size: 100,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
            ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPaymentInfoPanel({bool isCompact = false}) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? 14 : 18,
        vertical: isCompact ? 12 : 14,
      ),
      decoration: BoxDecoration(
        color: _pageBackground,
        borderRadius: BorderRadius.horizontal(
          left: const Radius.circular(24),
          right: _showNumpad && !isCompact
              ? Radius.zero
              : const Radius.circular(24),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(),
          SizedBox(height: isCompact ? 8 : 10),
          Expanded(
            child: ScrollConfiguration(
              behavior: const PosTouchScrollBehavior(),
              child: Scrollbar(
                controller: _paymentInfoScrollController,
                thumbVisibility: true,
                interactive: true,
                thickness: 6,
                radius: const Radius.circular(8),
                child: SingleChildScrollView(
                  controller: _paymentInfoScrollController,
                  primary: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildDetailedInvoiceCard(),
                      if (_allLineItems.isNotEmpty) const SizedBox(height: 8),
                      if (_liveExistingTableTotal > 0 && widget.totalAmount > 0) ...[
                        _buildExistingOrderBreakdown(),
                        const SizedBox(height: 8),
                      ],
                      _buildTotalDueCard(),
                      const SizedBox(height: 10),
                      _buildPaymentModeToggle(),
                      const SizedBox(height: 10),
                      if (_isSplitBill) ...[
                        _buildSplitControls(),
                        const SizedBox(height: 12),
                        _buildSplitProgressCard(),
                        const SizedBox(height: 12),
                        _buildSharesList(),
                        const SizedBox(height: 12),
                      ],
                      if (!_isSplitBill || !_allSharesCollected) ...[
                        Text(
                          _isSplitBill && _selectedUnpaidShareIndex >= 0
                              ? '${_shares[_selectedUnpaidShareIndex].label} Payment Method'
                              : 'Payment Method',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: _textMuted,
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(height: 6),
                        _buildPaymentMethodSelector(),
                        const SizedBox(height: 10),
                        if (_isWalletMethod) ...[
                          _buildWalletCard(),
                          const SizedBox(height: 10),
                        ],
                        _buildCurrentCollectionCard(),
                      ] else
                        _buildSplitReadyCard(),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (_isSplitBill && _hasCollectedShares) ...[
            Row(
              children: [
                TextButton.icon(
                  onPressed: _isProcessing ? null : _resetSplitCollection,
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: const Text('Reset Split'),
                  style: TextButton.styleFrom(
                    foregroundColor: _danger,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Collected guest payments stay local until you complete the bill.',
                    style: TextStyle(
                      fontSize: 11,
                      color: _textMuted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          SizedBox(
            width: double.infinity,
            height: 46,
            child: ElevatedButton(
              onPressed: _canValidate && !_isProcessing
                  ? () => _processPayment()
                  : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: _success,
                foregroundColor: _onPrimary,
                disabledBackgroundColor: _surfaceSubtle,
                disabledForegroundColor: _textMuted,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
              child: _isProcessing
                  ? SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        color: _onPrimary,
                        strokeWidth: 2.5,
                      ),
                    )
                  : Text(
                      _primaryButtonLabel,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(
            color: _tint(_primary, 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.payments_rounded,
            color: _primary,
            size: 20,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                'Payment',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                  color: _textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'Complete the transaction',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: _textSecondary),
                ),
              ),
            ],
          ),
        ),
        IconButton(
          onPressed:
              (_isProcessing || _isSuccess) ? null : () => _closeDialog<void>(),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.all(6),
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          icon: Icon(Icons.close, color: _textMuted, size: 20),
        ),
      ],
    );
  }

  Widget _buildDetailedInvoiceCard() {
    final items = _allLineItems;
    final pos = context.read<PosService>();
    double discountAmount =
        widget.useExplicitOrdersOnly ? 0.0 : pos.discountAmount;
    double deliveryFee = widget.useExplicitOrdersOnly
        ? 0.0
        : (pos.orderType == PosOrderType.delivery
            ? pos.effectiveCartDeliveryFee
            : 0.0);
    double taxAmount =
        widget.useExplicitOrdersOnly ? 0.0 : pos.effectiveTaxAmount;
    if (widget.useExplicitOrdersOnly || pos.isAppendMode) {
      for (final doc in _effectiveExistingOrders(pos)) {
        final rawData = doc.data();
        if (rawData == null || rawData is! Map) continue;
        final rawMap = Map<String, dynamic>.from(rawData);
        if (PosOrderLifecycle.isPaymentCaptured(rawMap)) continue;
        final normalized = PosService.normalizeOrderDataForPos(
          rawMap,
          fallbackOrderId: doc.id,
        );
        discountAmount += DiscountEngine.resolveOrderDiscount(normalized);
        deliveryFee += (normalized['deliveryFee'] as num?)?.toDouble() ?? 0.0;
        taxAmount += _extractExclusiveTaxAmount(normalized);
      }
    }

    if (items.isEmpty) return const SizedBox.shrink();

    double lineItemsSubtotal = 0.0;
    for (final item in items) {
      final rawTotal = (item['total'] as num?)?.toDouble();
      if (rawTotal != null && rawTotal > 0) {
        lineItemsSubtotal += rawTotal;
      } else {
        final unitPrice = (item['price'] as num?)?.toDouble() ?? 0.0;
        final qty = (item['quantity'] as num?)?.toInt() ?? 1;
        final rawAddons = item['addons'] ??
            item['addOns'] ??
            item['modifiers'] ??
            item['extras'];
        double addonTotal = 0.0;
        if (rawAddons is Iterable) {
          for (final a in rawAddons) {
            if (a is Map) {
              final rawCount = a['count'] ?? a['quantity'] ?? a['qty'] ?? 1;
              final count = rawCount is num
                  ? rawCount.toInt()
                  : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
              final aPrice = ((a['price'] ?? a['amount'] ?? a['variantprice'])
                          as num?)
                      ?.toDouble() ??
                  0.0;
              addonTotal += aPrice * (count > 0 ? count : 1);
            }
          }
        }
        lineItemsSubtotal += (unitPrice + addonTotal) * qty;
      }
    }
    final displaySubtotal =
        _calculatedSubtotal > 0.005 ? _calculatedSubtotal : lineItemsSubtotal;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: _cardDecoration(color: _surfaceRaised, radius: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.receipt_long, size: 16, color: _textMuted),
              const SizedBox(width: 6),
              Text(
                'Order Summary',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                '${items.length} ${items.length == 1 ? 'item' : 'items'}',
                style: TextStyle(fontSize: 11.5, color: _textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Divider(height: 1, color: _border),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 92),
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: items.map((item) {
                  final name = item['name']?.toString() ?? 'Item';
                  final qty = (item['quantity'] as num?)?.toInt() ?? 1;
                  double? rawTotal = (item['total'] as num?)?.toDouble();
                  double total;
                  if (rawTotal != null && rawTotal > 0) {
                    total = rawTotal;
                  } else {
                    final unitPrice = (item['price'] as num?)?.toDouble() ?? 0.0;
                    final rawAddons = item['addons'] ??
                        item['addOns'] ??
                        item['modifiers'] ??
                        item['extras'];
                    double addonTotal = 0.0;
                    if (rawAddons is Iterable) {
                      for (final a in rawAddons) {
                        if (a is Map) {
                          final rawCount =
                              a['count'] ?? a['quantity'] ?? a['qty'] ?? 1;
                          final count = rawCount is num
                              ? rawCount.toInt()
                              : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
                          final aPrice = ((a['price'] ??
                                      a['amount'] ??
                                      a['variantprice']) as num?)
                                  ?.toDouble() ??
                              0.0;
                          addonTotal += aPrice * (count > 0 ? count : 1);
                        }
                      }
                    }
                    total = (unitPrice + addonTotal) * qty;
                  }

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${qty}x',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: _primary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: _textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _textPrimary,
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Divider(height: 1, color: _border),
          const SizedBox(height: 6),
          _buildInvoiceTotalRow('Subtotal', displaySubtotal),
          if (discountAmount > 0)
            _buildInvoiceTotalRow('Discount', -discountAmount, color: _success),
          if (taxAmount > 0)
            _buildInvoiceTotalRow('Tax', taxAmount),
          if (deliveryFee > 0)
            _buildInvoiceTotalRow('Delivery Fee', deliveryFee, color: Colors.blue[700]),
          const SizedBox(height: 2),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Grand Total',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  color: _textPrimary,
                ),
              ),
              Text(
                '${AppConstants.currencySymbol}${_grandTotal.toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13.5,
                  color: _primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInvoiceTotalRow(String label, double amount, {Color? color}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(color: _textSecondary, fontSize: 12)),
          Text(
            '${amount < 0 ? '-' : ''}${AppConstants.currencySymbol}${amount.abs().toStringAsFixed(2)}',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: color ?? _textPrimary,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExistingOrderBreakdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _tint(_primary, 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _tint(_primary, 0.18)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Current Cart',
                    style: TextStyle(fontSize: 12, color: _textSecondary)),
                Text(
                  '${AppConstants.currencySymbol}${widget.totalAmount.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: _textPrimary,
                  ),
                ),
              ],
            ),
          ),
          Container(
            width: 1,
            height: 16,
            margin: const EdgeInsets.symmetric(horizontal: 12),
            color: _tint(_primary, 0.22),
          ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Previous Orders',
                    style: TextStyle(fontSize: 12, color: _textSecondary)),
                Text(
                  '${AppConstants.currencySymbol}${_liveExistingTableTotal.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: _textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTotalDueCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            _primary,
            Color.lerp(_primary, _colors.info, 0.55) ?? _primary,
          ],
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Total Due',
                style: TextStyle(
                  color: _onPrimary.withValues(alpha: 0.88),
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (_isSplitBill) ...[
                const SizedBox(height: 4),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _onPrimary.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '$_guestCount Guests',
                    style: TextStyle(
                      color: _onPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(width: 12),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                '${AppConstants.currencySymbol}${_grandTotal.toStringAsFixed(2)}',
                style: TextStyle(
                  color: _onPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentModeToggle() {
    final splitEnabled = _splitBillingEnabled;
    if (!splitEnabled && _isSplitBill) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() => _paymentMode = _BillPaymentMode.fullBill);
        }
      });
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Checkout Mode',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: _textMuted,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            _buildModeButton(
              mode: _BillPaymentMode.fullBill,
              icon: Icons.receipt_long,
              label: 'Whole Bill',
              description: 'One payment',
            ),
            if (splitEnabled) ...[
              const SizedBox(width: 8),
              _buildModeButton(
                mode: _BillPaymentMode.splitBill,
                icon: Icons.group,
                label: 'Equal Split',
                description: 'Divide equally',
              ),
              const SizedBox(width: 8),
              _buildItemizedSplitButton(),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildItemizedSplitButton() {
    final disabled = _isProcessing || _hasCollectedShares;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: disabled ? null : _openItemizedSplitDialog,
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: _surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _tint(_colors.info, 0.35),
                width: 1,
              ),
              gradient: LinearGradient(
                colors: [
                  _tint(_colors.info, 0.06),
                  _tint(_primary, 0.08),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.call_split,
                      size: 16,
                      color: _colors.info,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        'By Item',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: _colors.info,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: _tint(_colors.info, 0.14),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        'NEW',
                        style: TextStyle(
                          fontSize: 7.5,
                          fontWeight: FontWeight.w800,
                          color: _colors.info,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  'Assign items',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: _textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openItemizedSplitDialog() async {
    if (_hasCollectedShares) {
      _showInfo('Reset split collection before switching checkout mode.');
      return;
    }
    // Gather all order items: cart items + existing order items
    final pos = context.read<PosService>();
    final docs = _effectiveExistingOrders(pos);
    final List<Map<String, dynamic>> allItems = _allLineItems;

    if (allItems.isEmpty) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('No items available to split on this bill.'),
        );
      }
      return;
    }

    // Calculate effective discount, tax, delivery fee, and subtotal across bill scope
    double effectiveDiscount =
        widget.useExplicitOrdersOnly ? 0.0 : pos.discountAmount;
    double effectiveTaxAmount =
        widget.useExplicitOrdersOnly ? 0.0 : pos.effectiveTaxAmount;
    double effectiveDeliveryFee =
        widget.useExplicitOrdersOnly ? 0.0 : pos.effectiveCartDeliveryFee;
    double effectiveSubtotal =
        widget.useExplicitOrdersOnly ? 0.0 : pos.subtotal;

    double orderDiscounts = 0.0;
    double orderSubtotal = 0.0;
    double orderTax = 0.0;
    double orderDeliveryFee = 0.0;
    for (final doc in docs) {
      final rawData = doc.data();
      if (rawData == null || rawData is! Map) continue;
      final rawMap = Map<String, dynamic>.from(rawData);
      if (PosOrderLifecycle.isPaymentCaptured(rawMap)) continue;
      final normalized = PosService.normalizeOrderDataForPos(
        rawMap,
        fallbackOrderId: doc.id,
      );
      orderDiscounts += DiscountEngine.resolveOrderDiscount(normalized);
      orderSubtotal += (normalized['subtotal'] as num?)?.toDouble() ??
          (rawMap['totalAmount'] as num?)?.toDouble() ??
          0.0;
      orderTax += _extractExclusiveTaxAmount(normalized);
      orderDeliveryFee +=
          (normalized['deliveryFee'] as num?)?.toDouble() ?? 0.0;
    }

    effectiveDiscount += orderDiscounts;
    effectiveTaxAmount += orderTax;
    effectiveDeliveryFee += orderDeliveryFee;
    effectiveSubtotal += orderSubtotal;
    if (effectiveSubtotal <= 0) {
      effectiveSubtotal = _calculatedSubtotal;
    }

    // Close current dialog and open itemized split
    final result = await showDialog<PosPayment>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: pos),
          ChangeNotifierProvider.value(value: context.read<UserScopeService>()),
        ],
        child: ItemizedSplitBillDialog(
          orderItems: allItems,
          totalAmount: _grandTotal,
          subtotal: effectiveSubtotal,
          discountAmount: effectiveDiscount,
          taxAmount: effectiveTaxAmount,
          deliveryFee: effectiveDeliveryFee,
          branchIds: widget.branchIds,
          existingOrders: docs,
          useExplicitOrdersOnly: widget.useExplicitOrdersOnly,
          returnPaymentOnly: true, // Always return to show animation in parent
          onPaymentComplete: widget.onPaymentComplete,
        ),
      ),
    );

    if (result != null && mounted) {
      if (widget.returnPaymentOnly) {
        _walletReturnedPaymentOnly = true;
        _closeDialog<PosPayment>(result);
      } else {
        // L3: Track itemized split wallet hold IDs so unexpected dispose releases them.
        _externalWalletHoldIds.addAll(result.walletHoldIds);
        // Trigger the standard success animation and closing logic
        _processPayment(externalPayment: result);
      }
    }
  }

  Widget _buildModeButton({
    required _BillPaymentMode mode,
    required IconData icon,
    required String label,
    required String description,
  }) {
    final isSelected = _paymentMode == mode;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _isProcessing ? null : () => _setPaymentMode(mode),
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: isSelected ? _tint(_primary, 0.12) : _surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSelected ? _primary : _border,
                width: isSelected ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(
                      icon,
                      size: 16,
                      color: isSelected ? _primary : _textMuted,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: isSelected ? _primary : _textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: _textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSplitControls() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: _cardDecoration(color: _surfaceRaised),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Guest Split',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: _textPrimary,
                ),
              ),
              const Spacer(),
              _buildGuestCountStepper(),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Bill is split evenly. Any rounding difference is distributed automatically so the total stays exact.',
            style: TextStyle(
              fontSize: 12,
              color: _textSecondary,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuestCountStepper() {
    final canDecrease = _guestCount > _minGuestCount && !_hasCollectedShares;
    final canIncrease = _guestCount < _maxGuestCount && !_hasCollectedShares;

    return Container(
      decoration: BoxDecoration(
        color: _surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            onPressed: canDecrease ? () => _changeGuestCount(-1) : null,
            icon: const Icon(Icons.remove),
          ),
          Text(
            '$_guestCount',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: _textPrimary,
            ),
          ),
          IconButton(
            onPressed: canIncrease ? () => _changeGuestCount(1) : null,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
    );
  }

  Widget _buildSplitProgressCard() {
    final paidGuests = _shares.where((share) => share.isPaid).length;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: _cardDecoration(color: _surfaceRaised),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: _buildProgressMetric(
                  label: 'Collected',
                  value:
                      '${AppConstants.currencySymbol}${_paidTotal.toStringAsFixed(2)}',
                  color: _success,
                ),
              ),
              Container(
                width: 1,
                height: 42,
                color: _border,
              ),
              Expanded(
                child: _buildProgressMetric(
                  label: 'Remaining',
                  value:
                      '${AppConstants.currencySymbol}${_remainingTotal.toStringAsFixed(2)}',
                  color: _warning,
                ),
              ),
              Container(
                width: 1,
                height: 42,
                color: _border,
              ),
              Expanded(
                child: _buildProgressMetric(
                  label: 'Guests Paid',
                  value: '$paidGuests / $_guestCount',
                  color: _primary,
                ),
              ),
            ],
          ),
          // EC-PAY-1 FIX: Visual warning if split shares do not balance
          if (!_sharesTotalMatchesGrandTotal) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.warning_amber_rounded, size: 14, color: Colors.redAccent),
                const SizedBox(width: 6),
                Text(
                  'Share sum does not match order total (${AppConstants.currencySymbol}${_grandTotal.toStringAsFixed(2)})',
                  style: const TextStyle(fontSize: 11, color: Colors.redAccent, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressMetric({
    required String label,
    required String value,
    required Color color,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: _textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          value,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _buildSharesList() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Guest Shares',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: _textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        ...List.generate(_shares.length, (index) => _buildShareCard(index)),
      ],
    );
  }

  Widget _buildShareCard(int index) {
    final share = _shares[index];
    final isSelected = index == _selectedUnpaidShareIndex && !share.isPaid;
    final payment = share.payment;
    final paymentText = payment == null
        ? 'Pending'
        : '${AppConstants.getPaymentDisplayText(payment.method)} • ${AppConstants.currencySymbol}${payment.amount.toStringAsFixed(2)}';

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap:
              share.isPaid || _isProcessing ? null : () => _selectShare(index),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: share.isPaid
                  ? _tint(_success, 0.10)
                  : (isSelected ? _tint(_primary, 0.10) : _surfaceRaised),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: share.isPaid
                    ? _tint(_success, 0.35)
                    : (isSelected ? _tint(_primary, 0.55) : _border),
                width: isSelected ? 1.5 : 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: share.isPaid
                        ? _tint(_success, 0.14)
                        : _tint(_primary, 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: share.isPaid
                        ? Icon(Icons.check, color: _success, size: 22)
                        : Text(
                            '${index + 1}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: _primary,
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Editable Guest Name
                      if (!share.isPaid)
                        SizedBox(
                          height: 36,
                          child: Builder(
                            builder: (kbCtx) => TextField(
                              controller: _guestNameControllers[index],
                              onTap: () => TouchKeyboardScope.openFor(
                                kbCtx,
                                _guestNameControllers[index],
                                label: 'Guest ${index + 1} Name',
                                onChanged: (val) {
                                  _shares[index] = _shares[index].copyWith(
                                      label:
                                          val.isEmpty ? 'Guest ${index + 1}' : val);
                                },
                              ),
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: _textPrimary,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 0, vertical: 4),
                                border: InputBorder.none,
                                hintText: 'Guest Name',
                                hintStyle: TextStyle(color: _textMuted),
                                suffixIcon: TouchKeyboardSuffixButton(
                                  textController: _guestNameControllers[index],
                                  label: 'Guest ${index + 1} Name',
                                  onChanged: (val) {
                                    _shares[index] = _shares[index].copyWith(
                                        label: val.isEmpty
                                            ? 'Guest ${index + 1}'
                                            : val);
                                  },
                                ),
                              ),
                              onChanged: (val) {
                                // We update the share label when the text changes
                                _shares[index] = _shares[index].copyWith(
                                    label:
                                        val.isEmpty ? 'Guest ${index + 1}' : val);
                              },
                            ),
                          ),
                        )
                      else
                        Text(
                          share.label,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: _textPrimary,
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(
                        paymentText,
                        style: TextStyle(
                          fontSize: 12,
                          color: share.isPaid ? _success : _textSecondary,
                        ),
                      ),
                      if (payment != null && payment.change > 0) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Change: ${AppConstants.currencySymbol}${payment.change.toStringAsFixed(2)}',
                          style: TextStyle(
                            fontSize: 12,
                            color: _warning,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${AppConstants.currencySymbol}${share.amount.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: _textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (share.isPaid)
                      IconButton(
                        onPressed: _isProcessing
                            ? null
                            : () => _removeCollectedShare(index),
                        icon: Icon(Icons.undo, color: _warning),
                        tooltip: 'Undo guest payment',
                        visualDensity: VisualDensity.compact,
                      )
                    else if (!isSelected)
                      TextButton(
                        onPressed:
                            _isProcessing ? null : () => _selectShare(index),
                        child: const Text('Select'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPaymentMethodSelector() {
    final pos = context.read<PosService>();
    final canPunchAggregator = !widget.returnPaymentOnly &&
        !_isSplitBill &&
        widget.existingOrders.isEmpty &&
        pos.cartItems.isNotEmpty;
    final methods = <({String method, IconData icon, String label})>[
      (method: 'cash', icon: Icons.money, label: 'Cash'),
      (method: 'card', icon: Icons.credit_card, label: 'Card'),
      if (_walletFeatureEnabled)
        (
          method: 'wallet_points',
          icon: Icons.account_balance_wallet_outlined,
          label: 'Wallet',
        ),
    ];
    return Row(
      children: [
        for (int i = 0; i < methods.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: _buildMethodButton(
              methods[i].method,
              methods[i].icon,
              methods[i].label,
            ),
          ),
        ],
        if (canPunchAggregator) ...[
          const SizedBox(width: 8),
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: _isProcessing ? null : _openAggregatorPunchSheet,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF6F00).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFFFF6F00).withValues(alpha: 0.55),
                      width: 1.5,
                    ),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.hub_rounded,
                        size: 18,
                        color: Color(0xFFD84315),
                      ),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Aggregator',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFFD84315),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _openAggregatorPunchSheet() async {
    if (_isProcessing) return;
    final pos = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final aggPayment = await AggregatorManualPunchSheet.show(
      context,
      cartItems: pos.cartItems,
      branchIds: widget.branchIds,
      existingOrderDiscountPercent: pos.orderDiscount,
      existingNotes: pos.orderNotes,
      existingCustomerName: pos.customerName,
      existingCustomerPhone: pos.customerPhone ?? '',
      existingDeliveryAddress: pos.deliveryAddress ?? '',
      existingDeliveryFee: pos.effectiveCartDeliveryFee,
      canOverrideCommission: PosService.canApproveCancellation(userScope),
    );
    if (aggPayment == null || !mounted) return;
    // Release any open wallet hold before submitting as aggregator receivable.
    unawaited(_releaseOpenWalletHolds(reason: 'switched_to_aggregator'));
    await _processPayment(externalPayment: aggPayment);
  }

  Widget _buildMethodButton(String method, IconData icon, String label) {
    final isSelected = _selectedMethod == method;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _isProcessing ? null : () => _setPaymentMethod(method),
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          decoration: BoxDecoration(
            color: isSelected ? _tint(_primary, 0.12) : _surfaceRaised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? _primary : _border,
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: isSelected ? _primary : _textMuted,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                    color: isSelected ? _primary : _textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWalletCard() {
    final balance = _walletBalance;
    final pointsNeeded = _walletPointsForAmount(_currentTargetAmount);
    final redeemPoints = _walletRedeemPointsForCurrent;
    final redeemValue = _walletRedeemValueForCurrent;
    final remainder = _walletRemainderAmount;
    final canPayExact =
        balance != null &&
            balance.availablePoints >= pointsNeeded &&
            _walletMaxRedeemPointsFor(_currentTargetAmount) >= pointsNeeded;
    final canUsePartial = balance != null &&
        balance.isActive &&
        redeemPoints > 0 &&
        balance.availablePoints >= redeemPoints;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: _cardDecoration(
        color: _tint(_primary, 0.06),
        borderColor: _tint(_primary, 0.18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: _tint(_primary, 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.account_balance_wallet_outlined,
                  color: _primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Customer Wallet',
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: (_walletLoading || _walletSettingsLoading)
                    ? null
                    : () => _loadWalletBalance(forceRefresh: true),
                icon: _walletLoading
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: _primary,
                        ),
                      )
                    : const Icon(Icons.refresh_rounded, size: 16),
                label: Text(balance == null ? 'Load' : 'Refresh'),
              ),
            ],
          ),
          if (_walletIsOffline) ...[
            const SizedBox(height: 10),
            _buildWalletNotice(
              'You are offline. Wallet points require an active internet connection.',
              _danger,
            ),
          ],
          if (_walletSettingsLoading || _walletSettingsMessage != null) ...[
            const SizedBox(height: 10),
            _buildWalletNotice(
              _walletSettingsLoading
                  ? 'Checking wallet settings...'
                  : _walletSettingsMessage!,
              _walletSettingsLoading ? _primary : _warning,
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Builder(
                  builder: (kbCtx) => TextField(
                    controller: _walletPhoneController,
                    keyboardType: TextInputType.phone,
                    onTap: () => TouchKeyboardScope.openFor(
                      kbCtx,
                      _walletPhoneController,
                      label: 'Wallet Phone',
                      initialSymbols: true,
                      onChanged: _handleWalletPhoneChanged,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9+]')),
                      LengthLimitingTextInputFormatter(16),
                    ],
                    decoration: InputDecoration(
                      labelText: 'Phone',
                      hintText: '55123456',
                      suffixText: '+974',
                      suffixStyle: TextStyle(
                        color: _textSecondary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                      suffixIcon: TouchKeyboardSuffixButton(
                        textController: _walletPhoneController,
                        label: 'Wallet Phone',
                        onChanged: _handleWalletPhoneChanged,
                      ),
                      isDense: true,
                      filled: true,
                      fillColor: _surface,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onChanged: _handleWalletPhoneChanged,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Builder(
                  builder: (kbCtx) => TextField(
                    controller: _walletNameController,
                    readOnly: _walletNameLocked,
                    onTap: _walletNameLocked
                        ? null
                        : () => TouchKeyboardScope.openFor(
                              kbCtx,
                              _walletNameController,
                              label: 'Customer Name',
                            ),
                    decoration: InputDecoration(
                      labelText: 'Name',
                      helperText: _walletNameLocked
                          ? 'Matched from wallet account'
                          : null,
                      suffixIcon: _walletNameLocked
                          ? Icon(
                              Icons.verified_rounded,
                              color: _success,
                              size: 18,
                            )
                          : TouchKeyboardSuffixButton(
                              textController: _walletNameController,
                              label: 'Customer Name',
                            ),
                      isDense: true,
                      filled: true,
                      fillColor:
                          _walletNameLocked ? _tint(_success, 0.06) : _surface,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_walletError != null)
            Text(
              _walletError!,
              style: TextStyle(
                color: _danger,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            )
          else if (balance == null)
            Text(
              'Load the customer wallet before collecting points.',
              style: TextStyle(color: _textMuted, fontSize: 12),
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    _buildWalletMiniStat(
                      '${balance.availablePoints} pts',
                      'Available',
                      canUsePartial ? _success : _danger,
                    ),
                    _buildWalletMiniStat(
                      '${AppConstants.currencySymbol}${balance.availableValue.toStringAsFixed(2)}',
                      'Wallet value',
                      _primary,
                    ),
                    _buildWalletMiniStat(
                      '$pointsNeeded pts',
                      _isSplitBill ? 'Share needed' : 'Full bill',
                      canPayExact ? _success : _textSecondary,
                    ),
                  ],
                ),
                if (!_isSplitBill) ...[
                  const SizedBox(height: 14),
                  _buildWalletRedemptionControls(
                    redeemPoints: redeemPoints,
                    redeemValue: redeemValue,
                    remainder: remainder,
                  ),
                ] else if (!canPayExact) ...[
                  const SizedBox(height: 10),
                  _buildWalletNotice(
                    'This split share needs $pointsNeeded points. Use another method or load a wallet with enough balance.',
                    _danger,
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildWalletMiniStat(String value, String label, Color color) {
    return Container(
      constraints: const BoxConstraints(minWidth: 112),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _tint(color, 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _tint(color, 0.20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 13,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: _textMuted, fontSize: 10),
          ),
        ],
      ),
    );
  }

  Widget _buildWalletNotice(String message, Color color) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _tint(color, 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _tint(color, 0.20)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (!_walletSettingsLoading && !_walletSettingsUsable) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: _retryWalletSettings,
              style: TextButton.styleFrom(
                foregroundColor: color,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Retry'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWalletRedemptionControls({
    required int redeemPoints,
    required double redeemValue,
    required double remainder,
  }) {
    final balance = _walletBalance;
    final maxPoints = _walletMaxRedeemPointsFor(_currentTargetAmount);
    final maxValue = _walletMaxRedeemValueFor(_currentTargetAmount);
    final minRedeem = balance?.settings.minRedeemPoints ?? 1;
    final belowMinimum =
        redeemPoints > 0 && !_walletMeetsMinimumRedeem(redeemPoints);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [

        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              onPressed: maxPoints > 0 ? _useMaxWalletRedemption : null,
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Use Max'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Builder(
          builder: (kbCtx) => TextField(
            controller: _walletRedeemController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onTap: () => TouchKeyboardScope.openFor(
              kbCtx,
              _walletRedeemController,
              label: 'Wallet Amount to Redeem',
              initialSymbols: true,
              onChanged: _handleWalletRedeemChanged,
            ),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              LengthLimitingTextInputFormatter(12),
            ],
            decoration: InputDecoration(
              labelText: 'Wallet amount to redeem',
              prefixText: '${AppConstants.currencySymbol} ',
              suffixIcon: TouchKeyboardSuffixButton(
                textController: _walletRedeemController,
                label: 'Wallet Amount to Redeem',
                onChanged: _handleWalletRedeemChanged,
              ),
              helperText: maxPoints <= 0
                  ? 'No redeemable points available for this bill.'
                  : 'Max $maxPoints pts (${AppConstants.currencySymbol}${maxValue.toStringAsFixed(2)}). Redeeming $redeemPoints pts worth ${AppConstants.currencySymbol}${redeemValue.toStringAsFixed(2)}',
              errorText: belowMinimum
                  ? 'Minimum redemption is $minRedeem points.'
                  : null,
              isDense: true,
              filled: true,
              fillColor: _surface,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onChanged: _handleWalletRedeemChanged,
          ),
        ),
        const SizedBox(height: 10),
        _buildWalletRemainderSummary(remainder),
        if (remainder > _currencyEpsilon) ...[
          const SizedBox(height: 12),
          _buildWalletRemainderControls(remainder),
        ],
      ],
    );
  }

  Widget _buildWalletRemainderSummary(double remainder) {
    final color = remainder <= _currencyEpsilon ? _success : _warning;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _tint(color, 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _tint(color, 0.20)),
      ),
      child: Row(
        children: [
          Icon(
            remainder <= _currencyEpsilon
                ? Icons.check_circle_outline_rounded
                : Icons.account_balance_outlined,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              remainder <= _currencyEpsilon
                  ? 'Wallet covers this bill.'
                  : 'Collect remaining ${AppConstants.currencySymbol}${remainder.toStringAsFixed(2)} by cash or card.',
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWalletRemainderControls(double remainder) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _buildRemainderMethodChip('cash', Icons.money, 'Cash'),
            _buildRemainderMethodChip('card', Icons.credit_card, 'Card'),
          ],
        ),
        if (_walletRemainderMethod == 'cash') ...[
          const SizedBox(height: 10),
          Builder(
            builder: (kbCtx) => TextField(
              controller: _walletCashTenderController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              onTap: () => TouchKeyboardScope.openFor(
                kbCtx,
                _walletCashTenderController,
                label: 'Cash Tendered for Remainder',
                initialSymbols: true,
                onChanged: _handleWalletCashTenderChanged,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                LengthLimitingTextInputFormatter(12),
              ],
              decoration: InputDecoration(
                labelText: 'Cash tendered for remainder',
                prefixText: '${AppConstants.currencySymbol} ',
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _walletCashTenderController,
                  label: 'Cash Tendered for Remainder',
                  onChanged: _handleWalletCashTenderChanged,
                ),
                helperText:
                    'Change: ${AppConstants.currencySymbol}${_walletCashChange.toStringAsFixed(2)}',
                isDense: true,
                filled: true,
                fillColor: _surface,
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onChanged: _handleWalletCashTenderChanged,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () {
                setState(() {
                  _walletCashTenderController.text =
                      remainder.toStringAsFixed(2);
                });
              },
              child: const Text('Exact remainder'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildRemainderMethodChip(
    String method,
    IconData icon,
    String label,
  ) {
    final selected = _walletRemainderMethod == method;
    return ChoiceChip(
      selected: selected,
      avatar: Icon(
        icon,
        size: 16,
        color: selected ? _onPrimary : _textSecondary,
      ),
      label: Text(label),
      labelStyle: TextStyle(
        color: selected ? _onPrimary : _textSecondary,
        fontWeight: FontWeight.w800,
      ),
      selectedColor: _primary,
      backgroundColor: _surfaceRaised,
      side: BorderSide(color: selected ? _primary : _border),
      onSelected: _isProcessing
          ? null
          : (_) => setState(() {
                _walletRemainderMethod = method;
                if (method == 'cash' &&
                    _walletCashTenderController.text.isEmpty) {
                  _walletCashTenderController.text =
                      _walletRemainderAmount.toStringAsFixed(2);
                }
              }),
    );
  }

  Widget _buildCurrentCollectionCard() {
    final isCash = _selectedMethod == 'cash';
    if (_isWalletMethod) {
      return _buildWalletCollectionSummaryCard();
    }
    final balanceLabel = _canValidate && isCash ? 'Change' : 'Remaining';
    final balanceAmount = _canValidate && isCash
        ? _currentChangeAmount
        : _roundMoney(
            (_currentTargetAmount - _enteredAmount).clamp(0, double.infinity),
          );
    final tenderedAmount =
        _selectedMethod == 'cash' ? _enteredAmount : _currentTargetAmount;

    Widget metric(String label, String value, Color valueColor) {
      return Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: _textMuted,
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.bold,
                  color: valueColor,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: _cardDecoration(color: _surfaceRaised, radius: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isSplitBill && _selectedUnpaidShareIndex >= 0) ...[
            Text(
              'Collecting ${_shares[_selectedUnpaidShareIndex].label}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: _textPrimary,
              ),
            ),
            const SizedBox(height: 6),
          ],
          Row(
            children: [
              metric(
                _isSplitBill ? 'Share Due' : 'Amount Due',
                '${AppConstants.currencySymbol}${_currentTargetAmount.toStringAsFixed(2)}',
                _textPrimary,
              ),
              Container(
                width: 1,
                height: 30,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                color: _border,
              ),
              metric(
                'Tendered',
                '${AppConstants.currencySymbol}${tenderedAmount.toStringAsFixed(2)}',
                _textPrimary,
              ),
              Container(
                width: 1,
                height: 30,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                color: _border,
              ),
              metric(
                balanceLabel,
                '${AppConstants.currencySymbol}${balanceAmount.toStringAsFixed(2)}',
                _canValidate && isCash ? _success : _warning,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWalletCollectionSummaryCard() {
    final target = _currentTargetAmount;
    final points = _walletRedeemPointsForCurrent;
    final walletApplied = _isSplitBill
        ? math.min(_walletValueForPoints(points), target)
        : _walletRedeemValueForCurrent;
    final remainder = _isSplitBill ? 0.0 : _walletRemainderAmount;
    final cashTendered =
        remainder > _currencyEpsilon && _walletRemainderMethod == 'cash'
            ? _walletCashTendered
            : 0.0;
    final methodLabel = remainder <= _currencyEpsilon
        ? 'Wallet only'
        : 'Wallet + ${_walletRemainderMethod == 'cash' ? 'Cash' : 'Card'}';
    final canSettleWallet = points > 0 && _walletMeetsMinimumRedeem(points);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: _cardDecoration(
        color: _surfaceRaised,
        borderColor: canSettleWallet ? _tint(_primary, 0.22) : _border,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: _tint(_primary, 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.receipt_long_outlined,
                  size: 18,
                  color: _primary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _isSplitBill && _selectedUnpaidShareIndex >= 0
                      ? '${_shares[_selectedUnpaidShareIndex].label} Wallet Summary'
                      : 'Wallet Payment Summary',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    color: _textPrimary,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: _tint(
                    remainder <= _currencyEpsilon ? _success : _warning,
                    0.10,
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  methodLabel,
                  style: TextStyle(
                    color: remainder <= _currencyEpsilon ? _success : _warning,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildSummaryRow(
            _isSplitBill ? 'Share total' : 'Bill total',
            '${AppConstants.currencySymbol}${target.toStringAsFixed(2)}',
          ),
          _buildSummaryRow(
            'Wallet points deducted',
            points > 0 ? '$points pts' : 'Select points',
            valueColor: canSettleWallet ? _primary : _warning,
          ),
          _buildSummaryRow(
            'Wallet value applied',
            '${AppConstants.currencySymbol}${walletApplied.toStringAsFixed(2)}',
          ),
          if (remainder > _currencyEpsilon) ...[
            _buildSummaryRow(
              'Remaining by ${_walletRemainderMethod == 'cash' ? 'cash' : 'card'}',
              '${AppConstants.currencySymbol}${remainder.toStringAsFixed(2)}',
              valueColor: _warning,
            ),
            if (_walletRemainderMethod == 'cash') ...[
              _buildSummaryRow(
                'Cash tendered',
                '${AppConstants.currencySymbol}${cashTendered.toStringAsFixed(2)}',
              ),
              _buildSummaryRow(
                'Cash change',
                '${AppConstants.currencySymbol}${_walletCashChange.toStringAsFixed(2)}',
                valueColor: _walletCashChange > 0 ? _success : _textPrimary,
              ),
            ],
          ] else
            _buildSummaryRow(
              'Remaining',
              '${AppConstants.currencySymbol}0.00',
              valueColor: _success,
            ),
          const SizedBox(height: 10),
          _buildWalletNotice(
            'Points are held first, then captured after the POS payment is saved.',
            _primary,
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryRow(
    String label,
    String value, {
    Color? valueColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: _textSecondary, fontSize: 13),
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: valueColor ?? _textPrimary,
                fontWeight: FontWeight.w900,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSplitReadyCard() {
    final totalTendered = _roundMoney(
      _shares.fold(
        0.0,
        (totalTenderedValue, share) =>
            totalTenderedValue + (share.payment?.amount ?? 0),
      ),
    );
    final totalChange = _roundMoney(
      _shares.fold(
        0.0,
        (totalChangeValue, share) =>
            totalChangeValue + (share.payment?.change ?? 0),
      ),
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _tint(_success, 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _tint(_success, 0.28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Split bill ready to close',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: _success,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Tendered Total',
                style: TextStyle(color: _textSecondary),
              ),
              Text(
                '${AppConstants.currencySymbol}${totalTendered.toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: _textPrimary,
                ),
              ),
            ],
          ),
          if (totalChange > 0) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Total Change', style: TextStyle(color: _textSecondary)),
                Text(
                  '${AppConstants.currencySymbol}${totalChange.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: _warning,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNumpadPanel({bool isCompact = false}) {
    final targetAmount = _currentTargetAmount;
    return Container(
      padding: EdgeInsets.all(isCompact ? 12 : 18),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: isCompact
            ? const BorderRadius.vertical(bottom: Radius.circular(24))
            : const BorderRadius.horizontal(right: Radius.circular(24)),
        border: isCompact
            ? Border(top: BorderSide(color: _border))
            : Border(left: BorderSide(color: _border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            // H2 FIX: Guard against RangeError when index is -1
            _isSplitBill && _selectedUnpaidShareIndex >= 0
                ? 'Cash for ${_shares[_selectedUnpaidShareIndex].label}'
                : 'Cash Tendered',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: _textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
            decoration: BoxDecoration(
              color: _surfaceSubtle,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _border),
            ),
            child: Text(
              _inputAmount.isEmpty ? _fmtFixed(0) : _inputAmount,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.bold,
                color: _textPrimary,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _buildQuickAmount(targetAmount, 'Exact'),
              const SizedBox(width: 8),
              _buildQuickAmount(
                _roundUp(targetAmount, 10),
                '${AppConstants.currencySymbol}${_roundUp(targetAmount, 10).toStringAsFixed(0)}',
              ),
              const SizedBox(width: 8),
              _buildQuickAmount(
                _roundUp(targetAmount, 100),
                '${AppConstants.currencySymbol}${_roundUp(targetAmount, 100).toStringAsFixed(0)}',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: SingleChildScrollView(
              child: _buildNumpadGrid(isCompact: isCompact),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickAmount(double amount, String label) {
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _isProcessing
              ? null
              : () {
                  setState(() {
                    _inputAmount = _fmtFixed(_roundMoney(amount));
                  });
                },
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: _tint(_primary, 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _tint(_primary, 0.18),
              ),
            ),
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: _primary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNumpadGrid({bool isCompact = false}) {
    final keys = [
      '1',
      '2',
      '3',
      '4',
      '5',
      '6',
      '7',
      '8',
      '9',
      '.',
      '0',
      '⌫',
    ];

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: isCompact ? 2.2 : 1.6,
      ),
      itemCount: keys.length,
      itemBuilder: (context, index) {
        final key = keys[index];
        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: _isProcessing ? null : () => _onNumpadTap(key),
            borderRadius: BorderRadius.circular(14),
            child: Container(
              decoration: BoxDecoration(
                color: key == '⌫' ? _tint(_danger, 0.10) : _surfaceSubtle,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: key == '⌫' ? _tint(_danger, 0.28) : _border,
                ),
              ),
              child: Center(
                child: key == '⌫'
                    ? Icon(
                        Icons.backspace_outlined,
                        size: 22,
                        color: _danger,
                      )
                    : Text(
                        key,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                          color: _textPrimary,
                        ),
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _setPaymentMode(_BillPaymentMode mode) {
    if (_paymentMode == mode) return;
    if (_hasCollectedShares) {
      _showInfo('Reset split collection before switching checkout mode.');
      return;
    }

    setState(() {
      _paymentMode = mode;
      if (_isSplitBill) {
        _initializeSplitShares();
        _selectedMethod = 'cash';
      }
      _syncInputWithSelection();
    });
  }

  Future<bool> _checkWalletConnectivity() async {
    final online = await ConnectionUtils.hasInternetConnection();
    if (mounted && _walletIsOffline != !online) {
      setState(() => _walletIsOffline = !online);
    }
    return online;
  }

  void _setPaymentMethod(String method) {
    setState(() {
      _selectedMethod = method;
      if (method != 'wallet_points') {
        _walletRedeemController.clear();
        _walletCashTenderController.clear();
      } else if (_walletCashTenderController.text.isEmpty) {
        _walletCashTenderController.text =
            _fmtFixed(_walletRemainderAmount);
      }
      _syncInputWithSelection();
    });
    if (method == 'wallet_points') {
      unawaited(_checkWalletConnectivity());
    }
  }

  void _useMaxWalletRedemption() {
    final balance = _walletBalance;
    if (balance == null) return;
    final maxVal = _walletMaxRedeemValueFor(_currentTargetAmount);
    setState(() {
      _walletRedeemController.text = _fmtFixed(maxVal);
      _walletCashTenderController.text = _fmtFixed(_walletRemainderAmount);
    });
  }



  void _changeGuestCount(int delta) {
    if (_hasCollectedShares) {
      _showInfo('Reset split collection before changing guest count.');
      return;
    }

    final next = (_guestCount + delta).clamp(_minGuestCount, _maxGuestCount);
    if (next == _guestCount) return;

    setState(() {
      _guestCount = next;
      _initializeSplitShares();
      _syncInputWithSelection();
    });
  }

  void _initializeSplitShares() {
    final amounts = _buildEqualShareAmounts(_grandTotal, _guestCount);

    // Preserve existing labels if possible
    final oldLabels = _shares.map((s) => s.label).toList();

    _shares = List<_BillShare>.generate(
      amounts.length,
      (index) => _BillShare(
        label:
            index < oldLabels.length && oldLabels[index] != 'Guest ${index + 1}'
                ? oldLabels[index]
                : 'Guest ${index + 1}',
        amount: amounts[index],
      ),
    );

    // Dispose old controllers
    _detachGuestNameControllers();
    for (final c in _guestNameControllers) {
      c.dispose();
    }

    // Create new controllers
    _guestNameControllers = _shares.map((s) {
      final text = s.label.startsWith('Guest ') ? '' : s.label;
      return TextEditingController(text: text);
    }).toList();

    _selectedShareIndex = 0;
  }

  List<double> _buildEqualShareAmounts(double total, int guestCount) {
    if (guestCount <= 0) return const [];
    final money = PosMoney.fromDouble(total);
    return PosMoney.splitEqually(money, guestCount)
        .map((m) => m.toDouble())
        .toList();
  }

  void _selectShare(int index) {
    if (index < 0 || index >= _shares.length || _shares[index].isPaid) return;
    setState(() {
      _selectedShareIndex = index;
      _syncInputWithSelection();
    });
  }

  void _removeCollectedShare(int index) {
    if (index < 0 || index >= _shares.length || !_shares[index].isPaid) return;
    final holdId = _shares[index].payment?.walletHoldId;
    if (holdId != null && holdId.isNotEmpty) {
      _releaseWalletHold(holdId, 'split_share_removed');
    }
    setState(() {
      _shares = List<_BillShare>.from(_shares)
        ..[index] = _shares[index].copyWith(clearPayment: true);
      _selectedShareIndex = index;
      _syncInputWithSelection();
    });
  }

  void _resetSplitCollection() {
    for (final share in _shares) {
      final holdId = share.payment?.walletHoldId;
      if (holdId != null && holdId.isNotEmpty) {
        _releaseWalletHold(holdId, 'split_reset');
      }
    }
    setState(() {
      _initializeSplitShares();
      _selectedMethod = 'cash';
      _syncInputWithSelection();
    });
  }

  void _syncInputWithSelection() {
    if (_selectedMethod == 'cash') {
      _inputAmount = '';
    } else if (_selectedMethod == 'wallet_points' && !_isSplitBill) {
      _inputAmount = '';
    } else {
      final target = _currentTargetAmount;
      _inputAmount = target > 0 ? _fmtFixed(target) : '';
    }
  }

  void _onNumpadTap(String key) {
    setState(() {
      if (key == '⌫') {
        if (_inputAmount.isNotEmpty) {
          _inputAmount = _inputAmount.substring(0, _inputAmount.length - 1);
        }
        return;
      }

      if (key == '.') {
        if (!_inputAmount.contains('.')) {
          _inputAmount += _inputAmount.isEmpty ? '0.' : '.';
        }
        return;
      }

      if (_inputAmount.contains('.')) {
        final parts = _inputAmount.split('.');
        if (parts.length > 1 &&
            parts[1].length >= math.max(2, PosMoney.globalDecimalPlaces)) {
          return;
        }
      }

      if (_inputAmount == '0' && key != '.') {
        _inputAmount = key;
      } else {
        final candidate = _inputAmount + key;
        // M10 FIX: Limit input length to prevent visual overflow
        if (candidate.length > 10) return;
        final parsed = double.tryParse(candidate) ?? 0;
        if (parsed > AppConstants.maxOrderTotal) return;
        _inputAmount = candidate;
      }
    });
  }

  double _roundUp(double value, int to) {
    return (value / to).ceil() * to.toDouble();
  }

  Future<void> _loadWalletBalance({
    bool automatic = false,
    bool forceRefresh = false,
  }) async {
    final phone = _normalizedWalletPhone;
    if (phone.length < 8) {
      if (!automatic) {
        setState(() => _walletError = 'Enter a valid customer phone number.');
      }
      return;
    }
    if (_walletLoading ||
        (!forceRefresh &&
            _walletBalance != null &&
            _walletResolvedPhone == phone)) {
      return;
    }
    setState(() {
      _walletLoading = true;
      _walletError = null;
    });
    try {
      final online = await _checkWalletConnectivity();
      if (!online) {
        if (!mounted) return;
        setState(() {
          _walletBalance = null;
          _walletError =
              'Offline: connect to the internet to load or redeem wallet points.';
        });
        return;
      }
      final balance = await _walletService.getBalance(
        phone: phone,
        name: _walletNameController.text.trim(),
        branchId: _primaryBranchId.isEmpty ? null : _primaryBranchId,
      );
      if (!mounted) return;
      setState(() {
        _walletBalance = balance;
        final displayName = balance.displayName.trim();
        _walletNameController.text =
            displayName.isEmpty ? 'Customer' : displayName;
        _walletNameLocked = true;
        _walletResolvedPhone = phone;
        _walletError = balance.isActive ? null : 'This wallet is not active.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _walletBalance = null;
        _walletError = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _walletLoading = false);
    }
  }

  Future<void> _processPayment({PosPayment? externalPayment}) async {
    if (_isProcessing) return;
    _attemptOperationId ??=
        'pospay_${DateTime.now().microsecondsSinceEpoch}_${math.Random().nextInt(1 << 20).toRadixString(36)}';
    setState(() => _isProcessing = true);

    try {
      if (externalPayment == null && _isSplitBill && !_allSharesCollected) {
        if (!_canCollectCurrentShare) return;
        await _collectCurrentSharePayment();
        return;
      }
      final payment = externalPayment ??
          (_isSplitBill
              ? _buildSplitSummaryPayment()
              : await _buildSinglePayment());
      final orderId = await _submitPayment(payment);

      // C1 FIX: If returnPaymentOnly, _submitPayment already popped the dialog.
      // Return early to prevent a double-pop that would close the parent.
      if (widget.returnPaymentOnly) return;

      if (mounted) {
        setState(() => _isSuccess = true);
        await Future.delayed(const Duration(milliseconds: 150));
        if (mounted) {
          widget.onPaymentComplete(orderId);
          _closeDialog<PosPayment>(payment);
        }
      }
    } catch (e) {
      final errorMessage = PosService.displayPaymentError(e);
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Payment failed: $errorMessage. You may safely retry.'),
        );
      }
    } finally {
      if (mounted && !_isSuccess) {
        setState(() => _isProcessing = false);
      }
    }
  }

  Future<void> _collectCurrentSharePayment() async {
    final index = _selectedUnpaidShareIndex;
    if (index < 0) return;

    final payment = await _buildPaymentForAmount(
      _shares[index].amount,
      label: _shares[index].label,
    );

    setState(() {
      final updatedShares = List<_BillShare>.from(_shares);
      updatedShares[index] = updatedShares[index].copyWith(payment: payment);
      _shares = updatedShares;

      final nextIndex = _shares.indexWhere((share) => !share.isPaid);
      if (nextIndex >= 0) {
        _selectedShareIndex = nextIndex;
      }
      _syncInputWithSelection();
    });
  }

  Future<PosPayment> _buildSinglePayment() {
    return _buildPaymentForAmount(_grandTotal);
  }

  Future<PosPayment> _buildPaymentForAmount(
    double amount, {
    String? label,
  }) async {
    final roundedAmount = _roundMoney(amount);
    if (_isWalletMethod) {
      return _buildWalletPaymentForAmount(roundedAmount, label: label);
    }
    final tendered = _selectedMethod == 'cash' ? _enteredAmount : roundedAmount;
    final change = _selectedMethod == 'cash'
        ? _roundMoney((tendered - roundedAmount).clamp(0, double.infinity))
        : 0.0;

    return PosPayment(
      method: _selectedMethod,
      label: label,
      amount: _roundMoney(tendered),
      change: change,
      appliedAmount: roundedAmount,
    );
  }

  Future<PosPayment> _buildWalletPaymentForAmount(
    double roundedAmount, {
    String? label,
  }) async {
    if (_primaryBranchId.isEmpty) {
      throw Exception('Select a branch before using wallet payment.');
    }
    final online = await _checkWalletConnectivity();
    if (!online) {
      throw Exception(
        'Wallet payment requires an active internet connection.',
      );
    }
    if (!_walletSettingsUsable || _walletSettingsLoading) {
      throw Exception(_walletSettingsMessage ??
          'Wallet settings are not ready. Please retry.');
    }
    final balance = _walletBalance;
    if (balance == null) {
      throw Exception('Load the customer wallet before collecting payment.');
    }
    if (!balance.isActive) {
      throw Exception('This wallet is not active.');
    }

    final points = _isSplitBill
        ? _walletPointsForAmount(roundedAmount)
        : _parseWalletRedeemPoints(roundedAmount);
    if (points <= 0 || balance.availablePoints < points) {
      throw Exception('This wallet does not have enough available points.');
    }

    final hold = await _createWalletHold(
      balance: balance,
      points: points,
      orderAmount: roundedAmount,
    );
    _openWalletHolds.add(hold);

    final walletAppliedAmount = math.min(
      roundedAmount,
      _roundMoney(hold.value),
    );
    final walletPart = PosPayment(
      method: 'wallet_points',
      label: label == null ? 'Wallet Points' : '$label Wallet',
      amount: walletAppliedAmount,
      change: 0,
      appliedAmount: walletAppliedAmount,
      walletHoldId: hold.holdId,
      walletAccountId: hold.walletId,
      walletPoints: hold.points,
      walletValueMinor: hold.valueMinor,
      walletRateVersion: hold.rateVersion,
    );

    final remainder = _roundMoney(
        (roundedAmount - walletAppliedAmount).clamp(0, double.infinity));
    if (_isSplitBill) {
      if (remainder > _currencyEpsilon) {
        await _releaseWalletHoldAsync(hold.holdId, 'split_wallet_shortfall');
        throw Exception(
          'Wallet points cover only ${AppConstants.currencySymbol}${_fmtFixed(walletAppliedAmount)} of this share.',
        );
      }
      // H1: Clear cached wallet lookup state after holding points for a split
      // share so the next guest never sees the previous guest's pre-hold balance.
      if (mounted) {
        setState(() {
          _walletBalance = null;
          _walletResolvedPhone = null;
          _walletNameLocked = false;
          _walletPhoneController.clear();
          _walletNameController.clear();
          _walletRedeemController.clear();
          _walletCashTenderController.clear();
          _walletError = null;
        });
      } else {
        _walletBalance = null;
        _walletResolvedPhone = null;
        _walletNameLocked = false;
      }
      return PosPayment(
        method: 'wallet_points',
        label: label ?? 'Wallet Points',
        amount: roundedAmount,
        change: 0,
        appliedAmount: roundedAmount,
        walletHoldId: hold.holdId,
        walletAccountId: hold.walletId,
        walletPoints: hold.points,
        walletValueMinor: hold.valueMinor,
        walletRateVersion: hold.rateVersion,
      );
    }
    if (remainder <= _currencyEpsilon) {
      return PosPayment(
        method: 'wallet_points',
        label: label ?? 'Wallet Points',
        amount: walletAppliedAmount,
        change: 0,
        appliedAmount: walletAppliedAmount,
        walletHoldId: hold.holdId,
        walletAccountId: hold.walletId,
        walletPoints: hold.points,
        walletValueMinor: hold.valueMinor,
        walletRateVersion: hold.rateVersion,
      );
    }

    final remainderTendered = _walletRemainderMethod == 'cash'
        ? _roundMoney(math.max(_walletCashTendered, remainder))
        : remainder;
    final remainderChange = _walletRemainderMethod == 'cash'
        ? _roundMoney((remainderTendered - remainder).clamp(0, double.infinity))
        : 0.0;
    final remainderPart = PosPayment(
      method: _walletRemainderMethod,
      label: _walletRemainderMethod == 'cash'
          ? 'Cash Remainder'
          : 'Card Remainder',
      amount: remainderTendered,
      change: remainderChange,
      appliedAmount: remainder,
    );

    return PosPayment(
      method: 'split',
      label: 'Wallet + ${_walletRemainderMethod == 'cash' ? 'Cash' : 'Card'}',
      amount: _roundMoney(walletPart.amount + remainderPart.amount),
      change: remainderPart.change,
      appliedAmount: roundedAmount,
      splits: [walletPart, remainderPart],
    );
  }

  Future<WalletHold> _createWalletHold({
    required WalletBalance balance,
    required int points,
    required double orderAmount,
  }) {
    final nonce = math.Random().nextInt(1 << 30).toRadixString(36);
    return _walletService.createRedemptionHold(
      operationId:
          'wallet_hold_${DateTime.now().microsecondsSinceEpoch}_${nonce}_${balance.walletId}',
      phone: _normalizedWalletPhone.isNotEmpty
          ? _normalizedWalletPhone
          : _walletPhoneController.text.trim(),
      name: _walletNameController.text.trim().isEmpty
          ? balance.displayName
          : _walletNameController.text.trim(),
      points: points,
      orderAmountMinor: (orderAmount * _minorDivisor).round(),
      branchId: _primaryBranchId,
    );
  }

  PosPayment _buildSplitSummaryPayment() {
    final payments = _shares
        .map((share) => share.payment)
        .whereType<PosPayment>()
        .toList(growable: false);

    return PosPayment(
      method: 'split',
      label: 'Split Bill',
      amount: _roundMoney(
        payments.fold(
          0.0,
          (totalTenderedValue, payment) => totalTenderedValue + payment.amount,
        ),
      ),
      change: _roundMoney(
        payments.fold(
          0.0,
          (totalChangeValue, payment) => totalChangeValue + payment.change,
        ),
      ),
      appliedAmount: _grandTotal,
      splits: payments,
    );
  }

  Future<String?> _submitPayment(PosPayment payment) async {
    // C2: Hold expiry preflight — abort if any wallet hold is expired or within 60 seconds of expiry.
    final referencedHoldIds = _walletHoldIdsFromPayment(payment);
    if (referencedHoldIds.isNotEmpty) {
      final online = await _checkWalletConnectivity();
      if (!online) {
        throw Exception(
          'Wallet payment requires an active internet connection before submitting.',
        );
      }
      final now = DateTime.now();
      for (final hold in List<WalletHold>.from(_openWalletHolds)) {
        if (!referencedHoldIds.contains(hold.holdId)) continue;
        final expiresAt = hold.expiresAt;
        if (expiresAt != null &&
            expiresAt.difference(now) <= const Duration(seconds: 60)) {
          _releaseWalletHold(hold.holdId, 'hold_expiring_preflight');
          if (_isSplitBill && mounted) {
            setState(() {
              final updatedShares = List<_BillShare>.from(_shares);
              for (var i = 0; i < updatedShares.length; i++) {
                if (updatedShares[i].payment?.walletHoldId == hold.holdId) {
                  updatedShares[i] =
                      updatedShares[i].copyWith(clearPayment: true);
                  _selectedShareIndex = i;
                }
              }
              _shares = updatedShares;
              _syncInputWithSelection();
            });
          }
          throw Exception(
            'A wallet points hold has expired or is about to expire. Please re-verify and re-hold the customer\'s points before submitting.',
          );
        }
      }
    }

    if (widget.returnPaymentOnly) {
      _walletReturnedPaymentOnly = true;
      _attemptOperationId = null;
      if (mounted) {
        _closeDialog<PosPayment>(payment);
      }
      return null;
    }

    final pos = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final liveExistingOrders = _effectiveExistingOrders(pos);
    final attemptId = _attemptOperationId;

    final String orderId;
    try {
      // Note: PosService.submitOrderWithPayment does not currently accept operationId.
      orderId = await pos.submitOrderWithPayment(
        userScope: userScope,
        branchIds: widget.branchIds,
        payment: payment,
        existingOrders: liveExistingOrders,
        useExplicitOrdersOnly: widget.useExplicitOrdersOnly,
      );
      if (attemptId != null) {
        debugPrint('POS payment attempt $attemptId committed order $orderId');
      }
    } catch (_) {
      final holdIds = <String>{
        ..._walletHoldIdsFromPayment(payment),
        ..._externalWalletHoldIds,
      };
      if (holdIds.isEmpty) {
        holdIds.addAll(_openWalletHolds.map((hold) => hold.holdId));
      }
      for (final holdId in holdIds) {
        _releaseWalletHold(holdId, 'pos_write_failed');
      }
      if (_isSplitBill && mounted) {
        final releasedSet = holdIds;
        var updatedFirstUnpaid = -1;
        final updatedShares = List<_BillShare>.from(_shares);
        for (var i = 0; i < updatedShares.length; i++) {
          final holdId = updatedShares[i].payment?.walletHoldId;
          if (holdId != null && releasedSet.contains(holdId)) {
            updatedShares[i] = updatedShares[i].copyWith(clearPayment: true);
            if (updatedFirstUnpaid < 0) updatedFirstUnpaid = i;
          }
        }
        if (updatedFirstUnpaid >= 0) {
          setState(() {
            _shares = updatedShares;
            _selectedShareIndex = updatedFirstUnpaid;
            _syncInputWithSelection();
          });
        }
      }
      rethrow;
    }

    // EC-PAY-3 FIX: Only set success after verified non-empty order ID
    _walletOrderWriteSucceeded = orderId.trim().isNotEmpty;
    if (_walletOrderWriteSucceeded) {
      _attemptOperationId = null;
    }
    try {
      await _captureWalletHolds(payment, orderId);
    } catch (error, stackTrace) {
      AppLogger.error(
        'Wallet capture deferred after POS order write for $orderId',
        error: error,
        stackTrace: stackTrace,
      );
      final holdIds = _walletHoldIdsFromPayment(payment).toList(growable: false);
      if (orderId.trim().isNotEmpty && holdIds.isNotEmpty) {
        try {
          await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(orderId)
              .update({
            'walletCapturePending': true,
            'walletPendingHoldIds': holdIds,
            'walletCaptureLastError': error.toString(),
          });
        } catch (persistError, persistStack) {
          AppLogger.error(
            'Failed to flag walletCapturePending on order $orderId',
            error: persistError,
            stackTrace: persistStack,
          );
        }
      }
      if (mounted) {
        await showAppErrorDialog(
          context,
          Exception(
            'Order $orderId was saved, but wallet points capture is pending reconciliation. '
            'Please verify wallet settlement in Wallet Admin ($error).',
          ),
        );
      }
    }

    return orderId;
  }

  Future<void> _captureWalletHolds(PosPayment payment, String? orderId) async {
    final holdIds = _walletHoldIdsFromPayment(payment);
    for (final holdId in holdIds) {
      _openWalletHolds.removeWhere((hold) => hold.holdId == holdId);
      _externalWalletHoldIds.remove(holdId);
    }
    await _walletSettlement.capturePayment(
      payment: payment,
      branchId: _primaryBranchId,
      orderId: orderId,
      orderIds:
          orderId == null || orderId.trim().isEmpty ? const [] : [orderId],
      source: 'pos_payment_dialog',
    );
  }

  Set<String> _walletHoldIdsFromPayment(PosPayment payment) {
    return payment.walletHoldIds.toSet();
  }

  Future<void> _releaseWalletHoldAsync(String holdId, String reason) async {
    _openWalletHolds.removeWhere((hold) => hold.holdId == holdId);
    _externalWalletHoldIds.remove(holdId);
    try {
      await _walletService.releaseRedemptionHold(
        operationId: _walletReleaseOperationId(holdId, reason),
        holdId: holdId,
        branchId: _primaryBranchId,
        reason: reason,
      );
    } catch (error, stackTrace) {
      AppLogger.error(
        'Unable to release wallet hold $holdId: $error',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _releaseWalletHold(String holdId, String reason) {
    unawaited(_releaseWalletHoldAsync(holdId, reason));
  }

  String _walletReleaseOperationId(String holdId, String reason) {
    return 'wallet_release_${_safeWalletOperationPart(reason)}_${_safeWalletOperationPart(holdId)}';
  }

  String _safeWalletOperationPart(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_.:-]'), '_');
    return cleaned.isEmpty ? 'wallet' : cleaned;
  }

  void _showInfo(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
  }

  double _extractExclusiveTaxAmount(Map<String, dynamic> normalized) {
    final hasExclusive = normalized.containsKey('exclusiveTaxAmount') &&
        normalized['exclusiveTaxAmount'] != null;
    final hasInclusive = normalized.containsKey('inclusiveTaxAmount') &&
        normalized['inclusiveTaxAmount'] != null;
    if (hasExclusive) {
      return (normalized['exclusiveTaxAmount'] as num?)?.toDouble() ?? 0.0;
    }
    if (hasInclusive) {
      return 0.0;
    }
    return (normalized['taxAmount'] as num?)?.toDouble() ?? 0.0;
  }

  double _roundMoney(double value) => PosMoney.fromDouble(value).toDouble();
}
