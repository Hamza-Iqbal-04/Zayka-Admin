// lib/Screens/pos/itemized_split_bill_dialog.dart
// Itemized Split Bill — Multi-step flow: Add People → Assign Items → Review & Pay.
// Supports per-item assignment, quantity splitting, proportional discount, and
// per-person payment collection with undo.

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
import '../../../../services/core/app_feature_service.dart';
import '../../../../services/core/feature_access_matrix.dart';
import '../../../../services/pos/pos_models.dart';
import '../../../../services/pos/pos_money.dart';
import '../../../../services/pos/pos_service.dart';
import '../../../../services/wallet/wallet_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../core/ConnectionUtils.dart';

// ─────────────────────────── Data Models ───────────────────────────

/// Represents a person in the split bill.
class _SplitPerson {
  final String id;
  String name;
  final Color color;

  _SplitPerson({required this.id, required this.name, required this.color});
}

/// Tracks how many units of an order item are assigned to each person.
/// When totalAssigned > totalQty, the item is being *shared* — cost splits
/// proportionally among sharers.
class _ItemAssignment {
  final int itemIndex;
  final Map<String, int> personQuantities; // personId → quantity assigned

  _ItemAssignment({required this.itemIndex, Map<String, int>? personQuantities})
      : personQuantities = personQuantities ?? {};

  int get totalAssigned =>
      personQuantities.values.fold(0, (total, q) => total + q);

  /// True when multiple people share units that exceed the item's quantity.
  bool isShared(int totalQty) => totalAssigned > totalQty;

  /// Number of distinct people assigned to this item.
  int get assigneeCount => personQuantities.values.where((q) => q > 0).length;
}

/// Payment collected for a person.
class _PersonPayment {
  final String personId;
  final PosPayment payment;

  const _PersonPayment({required this.personId, required this.payment});
}

// ─────────────────────────── Color Palette ─────────────────────────
const List<Color> _personColors = [
  Color(0xFF6C63FF), // Purple
  Color(0xFFFF6B6B), // Coral
  Color(0xFF51CF66), // Green
  Color(0xFFFF922B), // Orange
  Color(0xFF22B8CF), // Cyan
  Color(0xFFE64980), // Pink
  Color(0xFF845EF7), // Violet
  Color(0xFF20C997), // Teal
  Color(0xFFFD7E14), // Tangerine
  Color(0xFF339AF0), // Blue
  Color(0xFFBE4BDB), // Magenta
  Color(0xFF94D82D), // Lime
];

// ─────────────────────────── Main Widget ───────────────────────────

class ItemizedSplitBillDialog extends StatefulWidget {
  /// All order items to split (from cart + existing orders).
  final List<Map<String, dynamic>> orderItems;

  /// The total order amount after discounts.
  final double totalAmount;

  /// Subtotal before discount.
  final double subtotal;

  /// Discount amount applied.
  final double discountAmount;

  /// Exclusive tax amount applied across the bill.
  final double taxAmount;

  /// Delivery fee applied across the bill.
  final double deliveryFee;

  /// Branch IDs for payment submission.
  final List<String> branchIds;

  /// Existing table orders that should be paid.
  final List<DocumentSnapshot> existingOrders;

  /// When true, applies payment strictly to [existingOrders] without mixing in active cart items.
  final bool? useExplicitOrdersOnly;

  /// Callback when payment completes.
  final void Function(String? orderId) onPaymentComplete;

  /// When true, returns PosPayment via Navigator.pop instead of submitting.
  final bool returnPaymentOnly;

  const ItemizedSplitBillDialog({
    super.key,
    required this.orderItems,
    required this.totalAmount,
    this.subtotal = 0,
    this.discountAmount = 0,
    this.taxAmount = 0,
    this.deliveryFee = 0,
    required this.branchIds,
    this.existingOrders = const [],
    this.useExplicitOrdersOnly,
    required this.onPaymentComplete,
    this.returnPaymentOnly = false,
  });

  @override
  State<ItemizedSplitBillDialog> createState() =>
      _ItemizedSplitBillDialogState();
}

class _ItemizedSplitBillDialogState extends State<ItemizedSplitBillDialog> {
  // ── Step Management ──
  int _currentStep = 0; // 0: Add People, 1: Assign Items, 2: Review & Pay

  // ── People ──
  final List<_SplitPerson> _people = [];
  final TextEditingController _nameController = TextEditingController();
  int _nextPersonNumber = 1;

  // ── Item Assignments ──
  late List<_ItemAssignment> _assignments;

  // ── Payments ──
  final Map<String, _PersonPayment> _collectedPayments = {};
  bool _isProcessing = false;
  String _paymentMethod = 'cash';
  String _cashInput = '';
  final WalletService _walletService = WalletService();
  final TextEditingController _walletPhoneController = TextEditingController();
  final TextEditingController _walletNameController = TextEditingController();
  Timer? _walletLookupDebounce;
  bool _walletPrimed = false;
  bool _walletLoading = false;
  bool _walletSettingsChecked = false;
  bool _walletSettingsLoading = false;
  bool _walletSettingsUsable = true;
  bool _walletNameLocked = false;
  bool _walletIsOffline = false;
  String? _walletSettingsMessage;
  String? _walletResolvedPhone;
  bool _walletOrderWriteSucceeded = false;
  bool _walletReturnedPaymentOnly = false;
  WalletBalance? _walletBalance;
  String? _walletError;
  final Map<String, WalletHold> _walletHoldsById = {};

  AppThemeColors get _colors => context.appColors;

  Color get _primary => _colors.primary;
  Color get _onPrimary => _colors.onPrimary;
  Color get _pageBackground => _colors.pageBackground;
  Color get _surface => _colors.surface;
  Color get _surfaceRaised => _colors.surfaceRaised;
  Color get _surfaceSubtle => _colors.surfaceSubtle;
  Color get _border => _colors.border;
  Color get _borderStrong => _colors.borderStrong;
  Color get _textPrimary => _colors.textPrimary;
  Color get _textSecondary => _colors.textSecondary;
  Color get _textMuted => _colors.textMuted;
  Color get _success => _colors.success;
  Color get _warning => _colors.warning;
  Color get _danger => _colors.danger;
  Color get _info => _colors.info;

  Color _tint(Color color, double alpha) => color.withValues(alpha: alpha);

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

  bool get _isWalletMethod => _paymentMethod == 'wallet_points';

  void _ensureWalletSettingsLoaded() {
    if (_walletSettingsChecked || _walletSettingsLoading) return;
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
      debugPrint('Wallet settings unavailable in itemized split: $error');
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

  Future<bool> _checkWalletConnectivity() async {
    final online = await ConnectionUtils.hasInternetConnection();
    if (mounted && _walletIsOffline != !online) {
      setState(() => _walletIsOffline = !online);
    }
    return online;
  }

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

  @override
  void initState() {
    super.initState();
    _assignments = List.generate(
      widget.orderItems.length,
      (i) => _ItemAssignment(itemIndex: i),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _primeWalletCustomerFields();
    _ensureWalletSettingsLoaded();
  }

  @override
  void dispose() {
    if (!_walletOrderWriteSucceeded && !_walletReturnedPaymentOnly) {
      _releaseCollectedWalletHolds('itemized_dialog_closed');
    }
    _nameController.dispose();
    _walletPhoneController.dispose();
    _walletNameController.dispose();
    _walletLookupDebounce?.cancel();
    super.dispose();
  }

  // ─────────────────── Computed Properties ───────────────────

  bool get _canProceedToAssign => _people.length >= 2;

  bool get _allItemsAssigned {
    for (int i = 0; i < widget.orderItems.length; i++) {
      final item = widget.orderItems[i];
      final qty = (item['quantity'] as num?)?.toInt() ?? 1;
      if (_assignments[i].totalAssigned < qty) return false;
    }
    return true;
  }

  int get _unassignedItemCount {
    int count = 0;
    for (int i = 0; i < widget.orderItems.length; i++) {
      final item = widget.orderItems[i];
      final qty = (item['quantity'] as num?)?.toInt() ?? 1;
      if (_assignments[i].totalAssigned < qty) count++;
    }
    return count;
  }

  bool get _allPaymentsCollected {
    if (_people.isEmpty) return false;
    final totals = _correctedPersonTotals();
    return _people.every((p) {
      final total = totals[p.id] ?? 0.0;
      return total <= 0.005 || _collectedPayments.containsKey(p.id);
    });
  }

  static int get _decimalPlaces => PosMoney.globalDecimalPlaces.clamp(0, 3);
  static double get _minorDivisor => math.pow(10, _decimalPlaces).toDouble();
  static double get _currencyEpsilon => _decimalPlaces == 3 ? 0.001 : 0.01;
  static String _fmtFixed(double v) => v.toStringAsFixed(_decimalPlaces);

  int _walletPointsForAmount(double amount) {
    if (amount <= 0) return 0;
    final pointValueMinor = _walletBalance?.pointValueMinor ??
        _walletBalance?.settings.pointValueMinor;
    final value = (pointValueMinor == null || pointValueMinor <= 0)
        ? 100
        : pointValueMinor;
    // H4: Floor so customers are never overcharged extra points.
    return ((amount * _minorDivisor) / value).floor();
  }

  void _primeWalletCustomerFields() {
    if (_walletPrimed) return;
    _walletPrimed = true;
    String phone = '';
    String name = '';
    try {
      final pos = context.read<PosService>();
      phone = pos.customerPhone?.trim() ?? '';
      name = pos.customerName.trim();
    } catch (_) {
      // Customer info is optional for itemized cash/card payments.
    }
    _walletPhoneController.text = _formatWalletPhoneInput(phone);
    _walletNameController.text = name;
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

  void _setWalletPhoneText(String text) {
    _walletPhoneController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _handleWalletPhoneChanged(String value) {
    final sanitized = _formatWalletPhoneInput(value);
    if (sanitized != value) {
      _setWalletPhoneText(sanitized);
    }
    _walletLookupDebounce?.cancel();
    setState(() {
      _walletBalance = null;
      _walletError = null;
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

  double _personItemsRawCost(String personId) {
    double itemsTotal = 0;
    for (int i = 0; i < widget.orderItems.length; i++) {
      itemsTotal += _personItemCost(i, personId);
    }
    return itemsTotal;
  }

  double _personTotal(String personId) {
    final itemsTotal = _personItemsRawCost(personId);
    if (itemsTotal <= 0) return 0;

    final effectiveSubtotal = widget.subtotal > 0
        ? widget.subtotal
        : _people.fold<double>(
            0.0, (acc, p) => acc + _personItemsRawCost(p.id));
    if (effectiveSubtotal > 0) {
      final proportion = itemsTotal / effectiveSubtotal;
      final adjustment =
          (widget.taxAmount + widget.deliveryFee - widget.discountAmount) *
              proportion;
      return _round((itemsTotal + adjustment).clamp(0.0, double.infinity));
    }

    return _round(itemsTotal);
  }

  /// Cost for one person's share of one item.
  /// Normal mode (totalAssigned <= totalQty): person pays effective unit price × their units.
  /// Shared mode (totalAssigned > totalQty): total item cost splits proportionally.
  double _personItemCost(int itemIndex, String personId) {
    final item = widget.orderItems[itemIndex];
    final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
    if (totalQty <= 0) return 0;
    final assignedQty = _assignments[itemIndex].personQuantities[personId] ?? 0;
    if (assignedQty == 0) return 0;

    final rawTotal = (item['total'] as num?)?.toDouble();
    double lineTotal;
    if (rawTotal != null && rawTotal > 0) {
      lineTotal = rawTotal;
    } else {
      final price = (item['price'] as num?)?.toDouble() ?? 0.0;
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
            final aPrice = ((a['price'] ?? a['amount'] ?? a['variantprice']) as num?)
                    ?.toDouble() ??
                0.0;
            addonTotal += aPrice * (count > 0 ? count : 1);
          }
        }
      }
      lineTotal = (price + addonTotal) * totalQty;
    }
    final unitCost = lineTotal / totalQty;

    final totalAssigned = _assignments[itemIndex].totalAssigned;
    if (totalAssigned <= totalQty) {
      // Direct: each person pays for their units
      return unitCost * assignedQty;
    }
    // Sharing: split total item cost proportionally among sharers
    return (assignedQty / totalAssigned) * lineTotal;
  }

  /// ISSUE #2 FIX: Returns totals with penny-rounding correction so the
  /// grand total matches widget.totalAmount exactly. The last person absorbs
  /// any sub-cent drift.
  Map<String, double> _correctedPersonTotals() {
    final totals = <String, double>{};
    if (_people.isEmpty) return totals;

    if (_allItemsAssigned) {
      final rawByPerson = <String, double>{
        for (final p in _people) p.id: _personItemsRawCost(p.id),
      };
      final nonZeroPeople =
          _people.where((p) => (rawByPerson[p.id] ?? 0) > 0).toList();
      if (nonZeroPeople.isNotEmpty) {
        final weights = nonZeroPeople
            .map((p) => PosMoney.fromDouble(rawByPerson[p.id]!))
            .toList(growable: false);
        final proRated = PosMoney.splitProRata(
          feeToDistribute: PosMoney.fromDouble(widget.totalAmount),
          shareAmounts: weights,
        );
        for (final p in _people) {
          totals[p.id] = 0.0;
        }
        for (var i = 0; i < nonZeroPeople.length; i++) {
          totals[nonZeroPeople[i].id] = proRated[i].toDouble();
        }
        return totals;
      }
    }

    for (final p in _people) {
      totals[p.id] = _personTotal(p.id);
    }
    return totals;
  }

  double _paidTotal() => _round(_collectedPayments.values
      .fold(0.0, (paid, p) => paid + p.payment.appliedAmount));

  double _remainingTotal() =>
      _round((widget.totalAmount - _paidTotal()).clamp(0, double.infinity));

  static double _round(double v) =>
      double.parse(v.toStringAsFixed(_decimalPlaces));

  Future<void> _handleDismissAttempt() async {
    if (_isProcessing) return;
    if (_collectedPayments.isNotEmpty) {
      final shouldClose = await _confirmDismissIfPaymentsCollected();
      if (!shouldClose || !mounted) return;
    }
    Navigator.of(context).pop();
  }

  Future<bool> _confirmDismissIfPaymentsCollected() async {
    final paidCount = _collectedPayments.length;
    final paidSum = _paidTotal();
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
            SizedBox(width: 10),
            Text('Discard Partial Split Payments?'),
          ],
        ),
        content: Text(
          'You have collected $paidCount payment(s) totalling ${AppConstants.currencySymbol}${paidSum.toStringAsFixed(2)}. '
          'Exiting now will cancel this split transaction and release all recorded holds. Are you sure you want to exit?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Continue Splitting'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Discard & Exit', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  // ─────────────────── Build ───────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isProcessing && _collectedPayments.isEmpty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        final shouldClose = await _confirmDismissIfPaymentsCollected();
        if (shouldClose && mounted) {
          nav.pop();
        }
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Container(
          // ISSUE #3 FIX: responsive width for smaller tablets
          width: MediaQuery.of(context).size.width < 1040
              ? MediaQuery.of(context).size.width - 32
              : 1000,
          height: MediaQuery.of(context).size.height * 0.88,
          decoration: BoxDecoration(
            color: _surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: _border),
            boxShadow: _colors.panelShadow(blur: 40, y: 18),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: TouchDialogKeyboardHost(
              child: Column(
                children: [
                  _buildHeader(),
                  _buildStepIndicator(),
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 300),
                      child: _buildCurrentStep(),
                    ),
                  ),
                  _buildFooter(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─────────────────── Header ───────────────────

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.fromLTRB(28, 20, 20, 12),
      decoration: BoxDecoration(
        color: _pageBackground,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [_primary, _info],
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(Icons.call_split, color: _onPrimary, size: 24),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Itemized Split Bill',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: _textPrimary,
                  ),
                ),
                Text(
                  'Total: ${AppConstants.currencySymbol}${widget.totalAmount.toStringAsFixed(2)} • ${widget.orderItems.length} items',
                  style: TextStyle(fontSize: 13, color: _textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _isProcessing ? null : _handleDismissAttempt,
            icon: Icon(Icons.close, color: _textMuted),
          ),
        ],
      ),
    );
  }

  // ─────────────────── Step Indicator ───────────────────

  Widget _buildStepIndicator() {
    final steps = ['Add People', 'Assign Items', 'Review & Pay'];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
      decoration: BoxDecoration(
        color: _surface,
        border: Border(bottom: BorderSide(color: _border)),
      ),
      child: Row(
        children: List.generate(steps.length, (i) {
          final isActive = i == _currentStep;
          final isCompleted = i < _currentStep;
          return Expanded(
            child: InkWell(
              onTap: _canNavigateToStep(i) ? () => _goToStep(i) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: isCompleted
                            ? _success
                            : isActive
                                ? _primary
                                : _surfaceSubtle,
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: isCompleted
                            ? Icon(Icons.check, color: _onPrimary, size: 16)
                            : Text(
                                '${i + 1}',
                                style: TextStyle(
                                  color: isActive ? _onPrimary : _textMuted,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        steps[i],
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              isActive ? FontWeight.bold : FontWeight.w500,
                          color: isActive ? _primary : _textSecondary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (i < steps.length - 1) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 0,
                        child: Container(
                          height: 2,
                          width: 30,
                          color: isCompleted ? _success : _border,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  bool _canNavigateToStep(int step) {
    if (step == 0) return true;
    if (step == 1) return _canProceedToAssign;
    if (step == 2) return _canProceedToAssign && _allItemsAssigned;
    return false;
  }

  void _goToStep(int step) {
    if (!_canNavigateToStep(step)) return;
    setState(() => _currentStep = step);
  }

  Widget _buildCurrentStep() {
    switch (_currentStep) {
      case 0:
        return _buildAddPeopleStep();
      case 1:
        return _buildAssignItemsStep();
      case 2:
        return _buildReviewPayStep();
      default:
        return const SizedBox.shrink();
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // STEP 1: ADD PEOPLE
  // ═══════════════════════════════════════════════════════════════

  Widget _buildAddPeopleStep() {
    return Padding(
      key: const ValueKey('step_0'),
      padding: const EdgeInsets.all(28),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left: Add person form
          Expanded(
            flex: 4,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                Text(
                  'Who\'s splitting the bill?',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: _textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Add at least 2 people to start splitting. You can name them or use quick-add.',
                  style: TextStyle(
                      fontSize: 14, color: _textSecondary, height: 1.4),
                ),
                const SizedBox(height: 24),

                // Name input
                Row(
                  children: [
                    Expanded(
                      child: Builder(
                        builder: (kbCtx) => TextField(
                          controller: _nameController,
                          onTap: () => TouchKeyboardScope.openFor(
                            kbCtx,
                            _nameController,
                            label: 'Person Name',
                            onSubmitted: _addPersonFromInput,
                          ),
                          style: TextStyle(color: _textPrimary),
                          decoration: InputDecoration(
                            hintText: 'Enter person name...',
                            hintStyle: TextStyle(color: _textMuted),
                            prefixIcon: Icon(Icons.person_add_outlined,
                                color: _textMuted),
                            suffixIcon: TouchKeyboardSuffixButton(
                              textController: _nameController,
                              label: 'Person Name',
                              onSubmitted: _addPersonFromInput,
                            ),
                            filled: true,
                            fillColor: _surfaceRaised,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(color: _border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(color: _border),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(color: _primary, width: 2),
                            ),
                          ),
                          onSubmitted: (_) => _addPersonFromInput(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton.icon(
                      onPressed: _addPersonFromInput,
                      icon: const Icon(Icons.add, size: 20),
                      label: const Text('Add'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _primary,
                        foregroundColor: _onPrimary,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        elevation: 0,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Quick-add buttons
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (int i = 0; i < 4; i++)
                      _buildQuickAddButton('Person ${_nextPersonNumber + i}'),
                  ],
                ),
                const SizedBox(height: 24),

                // Info card
                    if (_people.length < 2)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: _tint(_warning, 0.10),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: _tint(_warning, 0.30)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.info_outline, color: _warning, size: 20),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'Add at least 2 people to enable itemized splitting.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _warning,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
          ),
          const SizedBox(width: 28),

          // Right: People list
          Expanded(
            flex: 3,
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: _cardDecoration(color: _pageBackground, radius: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'People',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: _textPrimary,
                        ),
                      ),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: _tint(_primary, 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${_people.length} added',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: _primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: _people.isEmpty
                        ? Center(
                            child: Text(
                              'No people added yet',
                              style: TextStyle(color: _textMuted, fontSize: 14),
                            ),
                          )
                        : ListView.separated(
                            itemCount: _people.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, i) => _buildPersonChip(_people[i]),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickAddButton(String name) {
    return OutlinedButton.icon(
      onPressed: () => _addPerson(name),
      icon: const Icon(Icons.person_add, size: 16),
      label: Text(name),
      style: OutlinedButton.styleFrom(
        foregroundColor: _primary,
        side: BorderSide(color: _tint(_primary, 0.35)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      ),
    );
  }

  Widget _buildPersonChip(_SplitPerson person) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: person.color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: person.color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 16,
            backgroundColor: person.color,
            child: Text(
              person.name.isNotEmpty ? person.name[0].toUpperCase() : '?',
              style: TextStyle(
                color: _onPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              person.name,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 14,
                color: _textPrimary,
              ),
            ),
          ),
          IconButton(
            onPressed: () => _removePerson(person.id),
            icon: Icon(Icons.close, size: 18, color: _textMuted),
            constraints: const BoxConstraints(),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // STEP 2: ASSIGN ITEMS
  // ═══════════════════════════════════════════════════════════════

  Widget _buildAssignItemsStep() {
    return Padding(
      key: const ValueKey('step_1'),
      padding: const EdgeInsets.all(0),
      child: Row(
        children: [
          // Left: Order Items
          Expanded(
            flex: 55,
            child: Container(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    children: [
                      Text(
                        'Order Items',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: _textPrimary,
                        ),
                      ),
                      const Spacer(),
                      if (!_allItemsAssigned)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: _tint(_danger, 0.10),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: _tint(_danger, 0.24)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.warning_amber_rounded,
                                  size: 14, color: _danger),
                              const SizedBox(width: 6),
                              Text(
                                '$_unassignedItemCount unassigned',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: _danger,
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: _tint(_success, 0.10),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.check_circle,
                                  size: 14, color: _success),
                              const SizedBox(width: 6),
                              Text(
                                'All assigned',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: _success,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Instructions
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _tint(_primary, 0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.touch_app, size: 16, color: _primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Tap a person chip to assign them to an item. For items with qty > 1, tap multiple times to assign more.',
                            style: TextStyle(
                              fontSize: 12,
                              color: _textSecondary,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Items list
                  Expanded(
                    child: ListView.separated(
                      itemCount: widget.orderItems.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _buildAssignableItem(i),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Divider
          Container(width: 1, color: _border),

          // Right: People panel
          Expanded(
            flex: 45,
            child: Container(
              color: _pageBackground,
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'People',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: _textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Running totals update as you assign items',
                    style: TextStyle(fontSize: 12, color: _textMuted),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: ListView.separated(
                      itemCount: _people.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (_, i) =>
                          _buildPersonAssignmentCard(_people[i]),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAssignableItem(int index) {
    final item = widget.orderItems[index];
    final name = item['name']?.toString() ?? 'Item';
    final price = (item['price'] as num?)?.toDouble() ?? 0;
    final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
    final lineTotal = (item['total'] as num?)?.toDouble() ?? (price * totalQty);
    final effectiveUnitPrice = totalQty > 0 ? (lineTotal / totalQty) : price;
    final assigned = _assignments[index].totalAssigned;
    final remaining = totalQty - assigned;
    final isFullyAssigned = remaining <= 0;

    final rawAddons = item['addons'] ?? item['addOns'] ?? item['modifiers'] ?? item['extras'];
    final List<String> addonTexts = [];
    if (rawAddons is Iterable) {
      for (final a in rawAddons) {
        if (a is Map) {
          final aName = a['name']?.toString() ?? '';
          final rawCount = a['count'] ?? a['quantity'] ?? a['qty'] ?? 1;
          final count = (rawCount is num)
              ? rawCount.toInt()
              : (int.tryParse(rawCount?.toString() ?? '') ?? 1);
          final aPrice = ((a['price'] ?? a['amount'] ?? a['variantprice']) as num?)?.toDouble() ?? 0.0;
          final tPrice = aPrice * (count > 0 ? count : 1);
          if (aName.isNotEmpty) {
            final prefix = count > 1 ? '${count}x ' : '';
            addonTexts.add('$prefix$aName (+${AppConstants.currencySymbol}${tPrice.toStringAsFixed(2)})');
          }
        }
      }
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isFullyAssigned ? _tint(_success, 0.08) : _surfaceRaised,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isFullyAssigned
              ? _tint(_success, 0.25)
              : remaining == totalQty
                  ? _tint(_danger, 0.25) // Unassigned
                  : _tint(_warning, 0.35), // Partially assigned
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Item info row
          Row(
            children: [
              // Quantity badge
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color:
                      isFullyAssigned ? _tint(_success, 0.16) : _surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: Text(
                    '${totalQty}x',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: isFullyAssigned ? _success : _textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: _textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${AppConstants.currencySymbol}${effectiveUnitPrice.toStringAsFixed(2)} each',
                      style: TextStyle(fontSize: 12, color: _textMuted),
                    ),
                    if (addonTexts.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        addonTexts.join(' • '),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: _primary,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              // Assignment status
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isFullyAssigned
                      ? _assignments[index].isShared(totalQty)
                          ? _tint(_info, 0.12)
                          : _tint(_success, 0.12)
                      : _tint(_warning, 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _assignments[index].isShared(totalQty)
                      ? 'Shared by ${_assignments[index].assigneeCount}'
                      : '$assigned / $totalQty assigned',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _assignments[index].isShared(totalQty)
                        ? _info
                        : isFullyAssigned
                            ? _success
                            : _warning,
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),

          // Person assignment chips
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              // Existing assignments
              ..._assignments[index]
                  .personQuantities
                  .entries
                  .where((e) => e.value > 0)
                  .map((entry) {
                final person = _people.firstWhere((p) => p.id == entry.key,
                    orElse: () =>
                        _SplitPerson(id: '', name: '?', color: Colors.grey));
                return _buildAssignedPersonChip(
                    person, entry.value, totalQty, index);
              }),

              // Add person buttons — always visible so new people can
              // share even after all units are assigned (Issue #1).
              ..._people.where((p) {
                final pQty = _assignments[index].personQuantities[p.id] ?? 0;
                // Not yet assigned — can join share
                if (pQty == 0) return true;
                // Has units but item not fully assigned — can take more
                if (!isFullyAssigned && pQty < totalQty) return true;
                return false;
              }).map((person) => _buildAddPersonToItemChip(person, index)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAssignedPersonChip(
      _SplitPerson person, int qty, int totalQty, int itemIndex) {
    final isSharing = _assignments[itemIndex].isShared(totalQty);
    final shareCost = _round(_personItemCost(itemIndex, person.id));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: person.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: person.color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 10,
            backgroundColor: person.color,
            child: Text(
              person.name.isNotEmpty ? person.name[0].toUpperCase() : '?',
              style: TextStyle(
                  color: _onPrimary, fontWeight: FontWeight.bold, fontSize: 9),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            person.name,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: person.color,
            ),
          ),
          // Show per-person cost when sharing, quantity otherwise
          if (isSharing) ...[
            const SizedBox(width: 4),
            Text(
              '${AppConstants.currencySymbol}${shareCost.toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: person.color.withValues(alpha: 0.7),
              ),
            ),
          ] else if (totalQty > 1) ...[
            const SizedBox(width: 4),
            Text(
              '×$qty',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: person.color,
              ),
            ),
          ],
          const SizedBox(width: 6),
          // Increment — only when there are free physical units
          if (_assignments[itemIndex].totalAssigned < totalQty)
            InkWell(
              onTap: () => _incrementAssignment(itemIndex, person.id),
              child:
                  Icon(Icons.add_circle_outline, size: 16, color: person.color),
            ),
          const SizedBox(width: 4),
          // Remove
          InkWell(
            onTap: () => _decrementAssignment(itemIndex, person.id),
            child:
                Icon(Icons.remove_circle_outline, size: 16, color: _textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildAddPersonToItemChip(_SplitPerson person, int itemIndex) {
    return InkWell(
      onTap: () => _incrementAssignment(itemIndex, person.id),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: _surfaceSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircleAvatar(
              radius: 10,
              backgroundColor: person.color.withValues(alpha: 0.3),
              child: Icon(Icons.add, size: 12, color: _textPrimary),
            ),
            const SizedBox(width: 6),
            Text(
              person.name,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: _textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPersonAssignmentCard(_SplitPerson person) {
    final total = _personTotal(person.id);
    final assignedItems = <String>[];
    for (int i = 0; i < widget.orderItems.length; i++) {
      final qty = _assignments[i].personQuantities[person.id] ?? 0;
      if (qty > 0) {
        final itemName = widget.orderItems[i]['name']?.toString() ?? 'Item';
        final totalQty =
            (widget.orderItems[i]['quantity'] as num?)?.toInt() ?? 1;
        if (_assignments[i].isShared(totalQty)) {
          assignedItems.add('$itemName (shared)');
        } else {
          assignedItems.add(qty > 1 ? '$itemName ×$qty' : itemName);
        }
      }
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: person.color.withValues(alpha: 0.2)),
        boxShadow: _colors.panelShadow(blur: 10, y: 3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: person.color,
                child: Text(
                  person.name.isNotEmpty ? person.name[0].toUpperCase() : '?',
                  style: TextStyle(
                      color: _onPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  person.name,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                    color: _textPrimary,
                  ),
                ),
              ),
              Text(
                '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: person.color,
                ),
              ),
            ],
          ),
          if (assignedItems.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              assignedItems.join(' • '),
              style: TextStyle(
                fontSize: 11,
                color: _textMuted,
                height: 1.3,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              'No items assigned yet',
              style: TextStyle(
                fontSize: 11,
                color: _warning,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // STEP 3: REVIEW & PAY
  // ═══════════════════════════════════════════════════════════════

  Widget _buildReviewPayStep() {
    return Padding(
      key: const ValueKey('step_2'),
      padding: const EdgeInsets.all(0),
      child: Row(
        children: [
          // Left: Person breakdowns
          Expanded(
            flex: 55,
            child: Container(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Individual Breakdowns',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: _textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Review each person\'s items and collect payments',
                    style: TextStyle(fontSize: 12, color: _textMuted),
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: ListView.separated(
                      itemCount: _people.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (_, i) =>
                          _buildPersonBreakdownCard(_people[i], i),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(width: 1, color: _border),
          // Right: Payment collection
          Expanded(
            flex: 45,
            child: Container(
              color: _pageBackground,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Progress card
                    _buildPaymentProgressCard(),
                    const SizedBox(height: 20),

                    // If all collected show summary
                    if (_allPaymentsCollected)
                      _buildAllCollectedCard()
                    else ...[
                      // Payment method selector
                      const Text(
                        'Payment Method',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 10),
                      _buildPayMethodSelector(),
                      const SizedBox(height: 16),
                      if (_isWalletMethod) ...[
                        _buildWalletLookupCard(),
                        const SizedBox(height: 16),
                      ],
                      // Cash numpad
                      if (_paymentMethod == 'cash') _buildMiniNumpad(),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentProgressCard() {
    final paidCount =
        _people.where((p) => _collectedPayments.containsKey(p.id)).length;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [_primary, _info],
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          _buildProgressMetric(
            'Collected',
            '${AppConstants.currencySymbol}${_paidTotal().toStringAsFixed(2)}',
          ),
          Container(
              width: 1, height: 36, color: _onPrimary.withValues(alpha: 0.24)),
          _buildProgressMetric(
            'Remaining',
            '${AppConstants.currencySymbol}${_remainingTotal().toStringAsFixed(2)}',
          ),
          Container(
              width: 1, height: 36, color: _onPrimary.withValues(alpha: 0.24)),
          _buildProgressMetric(
            'Paid',
            '$paidCount / ${_people.length}',
          ),
        ],
      ),
    );
  }

  Widget _buildProgressMetric(String label, String value) {
    return Expanded(
      child: Column(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: _onPrimary.withValues(alpha: 0.70),
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: _onPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllCollectedCard() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: _tint(_success, 0.10),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: _tint(_success, 0.25)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _tint(_success, 0.16),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.check_circle, size: 48, color: _success),
              ),
              const SizedBox(height: 16),
              Text(
                'All Payments Collected!',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: _success,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Click "Complete Split Bill" to finalize.',
                style: TextStyle(
                  fontSize: 14,
                  color: _textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPersonBreakdownCard(_SplitPerson person, int index) {
    // ISSUE #2 FIX: Use corrected totals for display in Review step
    final corrected = _correctedPersonTotals();
    final total = corrected[person.id] ?? _personTotal(person.id);
    final isPaid = _collectedPayments.containsKey(person.id);
    final payment = _collectedPayments[person.id]?.payment;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isPaid ? _tint(_success, 0.08) : _surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isPaid
              ? _tint(_success, 0.30)
              : person.color.withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header row
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: isPaid ? _success : person.color,
                child: isPaid
                    ? Icon(Icons.check, color: _onPrimary, size: 16)
                    : Text(
                        '${index + 1}',
                        style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: _onPrimary,
                            fontSize: 12),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      person.name,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: _textPrimary,
                      ),
                    ),
                    if (isPaid)
                      Text(
                        'Paid via ${payment?.method.toUpperCase() ?? ''}',
                        style: TextStyle(fontSize: 11, color: _success),
                      ),
                  ],
                ),
              ),
              Text(
                '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isPaid ? _success : _textPrimary,
                ),
              ),
              if (isPaid) ...[
                const SizedBox(width: 8),
                IconButton(
                  onPressed:
                      _isProcessing ? null : () => _undoPayment(person.id),
                  icon: Icon(Icons.undo, size: 18, color: _warning),
                  tooltip: 'Undo payment',
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
              ] else if (total <= 0.005) ...[
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: _tint(_success, 0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'No Share Due',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _success,
                    ),
                  ),
                ),
              ] else ...[
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: (_isProcessing || _walletLoading)
                      ? null
                      : () => _collectPaymentForPerson(person),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: person.color,
                    foregroundColor: _onPrimary,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                  child: const Text(
                    'Collect',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ],
          ),

          // Item breakdown
          const SizedBox(height: 10),
          ...List.generate(widget.orderItems.length, (i) {
            final qty = _assignments[i].personQuantities[person.id] ?? 0;
            if (qty == 0) return const SizedBox.shrink();
            final item = widget.orderItems[i];
            final itemName = item['name']?.toString() ?? 'Item';
            final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
            final isShared = _assignments[i].isShared(totalQty);
            final personCost = _round(_personItemCost(i, person.id));
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  const SizedBox(width: 42),
                  Expanded(
                    child: Text(
                      isShared
                          ? '$itemName (shared ÷${_assignments[i].assigneeCount})'
                          : '${qty}x  $itemName',
                      style: TextStyle(fontSize: 12, color: _textSecondary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '${AppConstants.currencySymbol}${personCost.toStringAsFixed(2)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _textSecondary,
                    ),
                  ),
                ],
              ),
            );
          }),
          // Proportional discount, tax & delivery fee
          if (widget.discountAmount > 0 ||
              widget.taxAmount > 0 ||
              widget.deliveryFee > 0) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Divider(color: _border),
            ),
            if (widget.discountAmount > 0)
              _buildProportionalRow(
                person.id,
                'Discount',
                widget.discountAmount,
                isNegative: true,
              ),
            if (widget.taxAmount > 0)
              _buildProportionalRow(
                person.id,
                'Tax',
                widget.taxAmount,
              ),
            if (widget.deliveryFee > 0)
              _buildProportionalRow(
                person.id,
                'Delivery Fee',
                widget.deliveryFee,
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildProportionalRow(
      String personId, String label, double totalAmount,
      {bool isNegative = false}) {
    double itemsTotal = 0;
    for (int i = 0; i < widget.orderItems.length; i++) {
      itemsTotal += _personItemCost(i, personId);
    }
    if (widget.subtotal <= 0) return const SizedBox.shrink();
    final proportion = itemsTotal / widget.subtotal;
    final amount = _round(totalAmount * proportion);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          const SizedBox(width: 42),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: isNegative ? _danger : _textMuted,
              fontStyle: FontStyle.italic,
            ),
          ),
          const Spacer(),
          Text(
            '${isNegative ? "-" : ""}${AppConstants.currencySymbol}${amount.toStringAsFixed(2)}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: isNegative ? _danger : _textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPayMethodBtn(String method, IconData icon, String label) {
    final isSelected = _paymentMethod == method;
    return InkWell(
      onTap: () {
        if (_isProcessing || _walletLoading) return;
        setState(() {
          _paymentMethod = method;
          _cashInput = '';
        });
        if (method == 'wallet_points') {
          unawaited(_checkWalletConnectivity());
        }
      },
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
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
            Icon(icon, size: 18, color: isSelected ? _primary : _textMuted),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  color: isSelected ? _primary : _textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPayMethodSelector() {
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final count = methods.length;
        final gap = 8.0;
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final preferred =
            count <= 2 ? ((maxWidth - gap) / 2) : ((maxWidth - (gap * 2)) / 3);
        final tileWidth = preferred.clamp(96.0, 150.0).toDouble();
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: methods
              .map(
                (item) => SizedBox(
                  width: tileWidth,
                  child: _buildPayMethodBtn(
                    item.method,
                    item.icon,
                    item.label,
                  ),
                ),
              )
              .toList(growable: false),
        );
      },
    );
  }

  Widget _buildWalletLookupCard() {
    final balance = _walletBalance;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _cardDecoration(
        color: _tint(_info, 0.06),
        borderColor: _tint(_info, 0.20),
        radius: 14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.account_balance_wallet_outlined,
                  size: 18, color: _info),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Customer Wallet',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: _textPrimary,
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
                          color: _info,
                        ),
                      )
                    : const Icon(Icons.search, size: 16),
                label: const Text('Load'),
              ),
            ],
          ),
          if (_walletIsOffline) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: _tint(_danger, 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _tint(_danger, 0.20)),
              ),
              child: Row(
                children: [
                  Icon(Icons.wifi_off_rounded, size: 16, color: _danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'You are offline. Wallet points require an active internet connection.',
                      style: TextStyle(
                        color: _danger,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_walletSettingsLoading || _walletSettingsMessage != null) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: _tint(
                  _walletSettingsLoading ? _info : _warning,
                  0.08,
                ),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _tint(
                    _walletSettingsLoading ? _info : _warning,
                    0.20,
                  ),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _walletSettingsLoading
                          ? 'Checking wallet settings...'
                          : _walletSettingsMessage!,
                      style: TextStyle(
                        color: _walletSettingsLoading ? _info : _warning,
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
                        foregroundColor: _warning,
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('Retry'),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Builder(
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
                labelText: 'Phone number',
                hintText: '55123456',
                suffixText: '+974',
                suffixStyle: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
                isDense: true,
                prefixIcon: const Icon(Icons.phone_outlined, size: 18),
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _walletPhoneController,
                  label: 'Wallet Phone',
                  onChanged: _handleWalletPhoneChanged,
                ),
              ),
              onChanged: _handleWalletPhoneChanged,
            ),
          ),
          const SizedBox(height: 8),
          Builder(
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
                labelText: 'Customer name',
                isDense: true,
                helperText:
                    _walletNameLocked ? 'Matched from wallet account' : null,
                prefixIcon: const Icon(Icons.person_outline, size: 18),
                suffixIcon: _walletNameLocked
                    ? Icon(Icons.verified_rounded, color: _success, size: 18)
                    : TouchKeyboardSuffixButton(
                        textController: _walletNameController,
                        label: 'Customer Name',
                      ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (_walletError != null)
            Text(
              _walletError!,
              style: TextStyle(
                color: _danger,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            )
          else if (balance == null)
            Text(
              'Load a wallet before collecting itemized points.',
              style: TextStyle(color: _textSecondary, fontSize: 12),
            )
          else
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${balance.availablePoints} pts available',
                    style: TextStyle(
                      color: balance.isActive ? _success : _danger,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  '${balance.currency} ${balance.availableValue.toStringAsFixed(2)}',
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildMiniNumpad() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Cash Tendered',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: _textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          decoration: BoxDecoration(
            color: _surfaceRaised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _border),
          ),
          child: Text(
            _cashInput.isEmpty ? '0.00' : _cashInput,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: _textPrimary,
              fontFamily: 'monospace',
            ),
          ),
        ),
        const SizedBox(height: 12),
        GridView.count(
          shrinkWrap: true,
          crossAxisCount: 3,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
          childAspectRatio: 2.0,
          physics: const NeverScrollableScrollPhysics(),
          children: ['1', '2', '3', '4', '5', '6', '7', '8', '9', '.', '0', '⌫']
              .map((k) => _buildNumKey(k))
              .toList(),
        ),
      ],
    );
  }

  Widget _buildNumKey(String key) {
    return InkWell(
      onTap: () => _onNumTap(key),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        decoration: BoxDecoration(
          color: key == '⌫' ? _tint(_danger, 0.10) : _surfaceSubtle,
          borderRadius: BorderRadius.circular(10),
          border:
              Border.all(color: key == '⌫' ? _tint(_danger, 0.24) : _border),
        ),
        child: Center(
          child: key == '⌫'
              ? Icon(Icons.backspace_outlined, size: 18, color: _danger)
              : Text(
                  key,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: _textPrimary,
                  ),
                ),
        ),
      ),
    );
  }

  // ─────────────────── Footer ───────────────────

  Widget _buildFooter() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _surface,
        border: Border(top: BorderSide(color: _border)),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
      ),
      child: Row(
        children: [
          // Back button
          if (_currentStep > 0)
            OutlinedButton.icon(
              onPressed:
                  _isProcessing ? null : () => _goToStep(_currentStep - 1),
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('Back'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _textSecondary,
                side: BorderSide(color: _borderStrong),
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          const Spacer(),

          // Next / Complete button
          SizedBox(
            height: 48,
            child: ElevatedButton.icon(
              onPressed: _isProcessing ? null : _onPrimaryAction,
              icon: _isProcessing
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: _onPrimary),
                    )
                  : Icon(
                      _currentStep == 2
                          ? Icons.check_circle
                          : Icons.arrow_forward,
                      size: 20,
                    ),
              label: Text(
                _isProcessing
                    ? 'Processing...'
                    : _currentStep == 0
                        ? 'Assign Items →'
                        : _currentStep == 1
                            ? 'Review & Pay →'
                            : 'Complete Split Bill',
                style:
                    const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: _currentStep == 2 ? _success : _primary,
                foregroundColor: _onPrimary,
                disabledBackgroundColor: _surfaceSubtle,
                disabledForegroundColor: _textMuted,
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                elevation: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────── Actions ───────────────────

  void _addPersonFromInput() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      _addPerson('Person $_nextPersonNumber');
    } else {
      _addPerson(name);
    }
    _nameController.clear();
  }

  void _addPerson(String name) {
    if (_people.length >= 12) {
      _showSnack('Maximum 12 people allowed');
      return;
    }
    final num = _nextPersonNumber++;
    final id = 'person_${DateTime.now().millisecondsSinceEpoch}_$num';
    final color = _personColors[_people.length % _personColors.length];
    setState(() {
      _people.add(_SplitPerson(id: id, name: name, color: color));
    });
  }

  Future<bool> _confirmClearCollectedPayments(String reasonLabel) async {
    if (_collectedPayments.isEmpty) return true;
    final paidCount = _collectedPayments.length;
    final paidSum = _paidTotal();
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 26),
            SizedBox(width: 8),
            Expanded(child: Text('Clear Collected Payments?')),
          ],
        ),
        content: Text(
          '$reasonLabel will change everyone\'s share and clear $paidCount collected payment(s) '
          'totalling ${AppConstants.currencySymbol}${_fmtFixed(paidSum)}. Continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              'Clear & Continue',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _removePerson(String personId) async {
    if (_collectedPayments.isNotEmpty) {
      final confirmed =
          await _confirmClearCollectedPayments('Removing this person');
      if (!confirmed || !mounted) return;
    }
    // Remove assignments
    for (final assignment in _assignments) {
      assignment.personQuantities.remove(personId);
    }
    // ISSUE #4 FIX: Clear ALL payments — removing a person changes proportions
    _releaseCollectedWalletHolds('itemized_people_changed');
    setState(() {
      _people.removeWhere((p) => p.id == personId);
    });
  }

  Future<void> _incrementAssignment(int itemIndex, String personId) async {
    final item = widget.orderItems[itemIndex];
    final totalQty = (item['quantity'] as num?)?.toInt() ?? 1;
    final assignment = _assignments[itemIndex];
    final currentPersonQty = assignment.personQuantities[personId] ?? 0;

    // ISSUE #1 FIX: Allow sharing. Only cap per-person (can't claim more
    // than the physical quantity). The old global cap is removed.
    if (currentPersonQty >= totalQty) return;

    if (_collectedPayments.isNotEmpty) {
      final confirmed =
          await _confirmClearCollectedPayments('Changing item assignments');
      if (!confirmed || !mounted) return;
    }

    setState(() {
      assignment.personQuantities[personId] = currentPersonQty + 1;
      // ISSUE #4 FIX: Invalidate collected payments since totals changed
      _releaseCollectedWalletHolds('itemized_assignment_changed');
    });
  }

  Future<void> _decrementAssignment(int itemIndex, String personId) async {
    final assignment = _assignments[itemIndex];
    final current = assignment.personQuantities[personId] ?? 0;
    if (current <= 0) return;

    if (_collectedPayments.isNotEmpty) {
      final confirmed =
          await _confirmClearCollectedPayments('Changing item assignments');
      if (!confirmed || !mounted) return;
    }

    setState(() {
      if (current == 1) {
        assignment.personQuantities.remove(personId);
      } else {
        assignment.personQuantities[personId] = current - 1;
      }
      // ISSUE #4 FIX: Invalidate collected payments since totals changed
      _releaseCollectedWalletHolds('itemized_assignment_changed');
    });
  }

  Future<void> _collectPaymentForPerson(_SplitPerson person) async {
    // M2: Double-tap guard
    if (_isProcessing || _walletLoading) return;
    // ISSUE #2 FIX: Use corrected totals to avoid penny rounding drift
    final corrected = _correctedPersonTotals();
    final amount = corrected[person.id] ?? _personTotal(person.id);
    if (amount <= _currencyEpsilon) return;

    double tendered = amount;
    double change = 0;
    PosPayment payment;

    if (_paymentMethod == 'cash') {
      tendered = double.tryParse(_cashInput) ?? 0;
      if (tendered < amount - _currencyEpsilon) {
        _showSnack(
            'Insufficient cash. Need ${AppConstants.currencySymbol}${_fmtFixed(amount)}');
        return;
      }
      change = _round((tendered - amount).clamp(0, double.infinity));
      payment = PosPayment(
        method: _paymentMethod,
        label: person.name,
        amount: _round(tendered),
        change: change,
        appliedAmount: amount,
      );
    } else if (_isWalletMethod) {
      if (_primaryBranchId.isEmpty) {
        _showSnack('Select a branch before using wallet payment.');
        return;
      }
      final online = await _checkWalletConnectivity();
      if (!online) {
        _showSnack(
            'You are offline. Wallet points require an active internet connection.');
        return;
      }
      if (!_walletSettingsUsable || _walletSettingsLoading) {
        _showSnack(_walletSettingsMessage ??
            'Wallet settings are not ready. Please retry.');
        return;
      }
      final balance = _walletBalance;
      if (balance == null || !balance.isActive) {
        _showSnack('Load an active customer wallet before collecting points.');
        return;
      }
      final points = _walletPointsForAmount(amount);
      if (points <= 0 || balance.availablePoints < points) {
        _showSnack('This wallet does not have enough available points.');
        return;
      }
      setState(() {
        _walletLoading = true;
        _walletError = null;
      });
      try {
        final hold = await _walletService.createRedemptionHold(
          operationId:
              'wallet_hold_itemized_${DateTime.now().microsecondsSinceEpoch}_${person.id}',
          phone: _normalizedWalletPhone.isNotEmpty
              ? _normalizedWalletPhone
              : _walletPhoneController.text.trim(),
          name: _walletNameController.text.trim().isEmpty
              ? balance.displayName
              : _walletNameController.text.trim(),
          points: points,
          orderAmountMinor: (amount * _minorDivisor).round(),
          branchId: _primaryBranchId,
        );
        final walletCoveredAmount = _round(hold.value);
        if (walletCoveredAmount < amount - _currencyEpsilon) {
          await _releaseWalletHoldAsync(
            hold.holdId,
            'itemized_wallet_shortfall',
          );
          if (mounted) {
            final msg =
                'Wallet points cover only ${AppConstants.currencySymbol}${_fmtFixed(walletCoveredAmount)} of this ${AppConstants.currencySymbol}${_fmtFixed(amount)} share. Use another method or collect the full share.';
            setState(() => _walletError = msg);
            _showSnack(msg);
          }
          return;
        }
        _walletHoldsById[hold.holdId] = hold;
        // H1: Clear cached wallet balance so the next person never sees this guest's pre-hold balance.
        if (mounted) {
          setState(() {
            _walletBalance = null;
            _walletResolvedPhone = null;
            _walletNameLocked = false;
            _walletPhoneController.clear();
            _walletNameController.clear();
            _walletError = null;
          });
        } else {
          _walletBalance = null;
          _walletResolvedPhone = null;
          _walletNameLocked = false;
        }
        final appliedWalletAmount = math.min(amount, walletCoveredAmount);
        payment = PosPayment(
          method: 'wallet_points',
          label: '${person.name} Wallet',
          amount: appliedWalletAmount,
          change: 0,
          appliedAmount: appliedWalletAmount,
          walletHoldId: hold.holdId,
          walletAccountId: hold.walletId,
          walletPoints: hold.points,
          walletValueMinor: hold.valueMinor,
          walletRateVersion: hold.rateVersion,
        );
      } catch (error) {
        if (mounted) {
          setState(() =>
              _walletError = error.toString().replaceFirst('Exception: ', ''));
        }
        return;
      } finally {
        if (mounted) setState(() => _walletLoading = false);
      }
    } else {
      tendered = amount;
      change = 0;
      payment = PosPayment(
        method: _paymentMethod,
        label: person.name,
        amount: _round(tendered),
        change: change,
        appliedAmount: amount,
      );
    }

    setState(() {
      _collectedPayments[person.id] =
          _PersonPayment(personId: person.id, payment: payment);
      _cashInput = '';
    });

    // Show change feedback for cash
    if (change > 0 && mounted) {
      /* snackbar suppressed in POS */
    }
  }

  void _undoPayment(String personId) {
    final holdId = _collectedPayments[personId]?.payment.walletHoldId;
    if (holdId != null && holdId.trim().isNotEmpty) {
      _releaseWalletHold(holdId, 'itemized_payment_undone');
    }
    setState(() {
      _collectedPayments.remove(personId);
    });
  }

  void _onNumTap(String key) {
    setState(() {
      if (key == '⌫') {
        if (_cashInput.isNotEmpty) {
          _cashInput = _cashInput.substring(0, _cashInput.length - 1);
        }
        return;
      }
      if (key == '.') {
        if (!_cashInput.contains('.')) {
          _cashInput += _cashInput.isEmpty ? '0.' : '.';
        }
        return;
      }
      if (_cashInput.contains('.')) {
        final parts = _cashInput.split('.');
        if (parts.length > 1 && parts[1].length >= _decimalPlaces) return;
      }
      if (_cashInput == '0' && key != '.') {
        _cashInput = key;
      } else {
        if (_cashInput.length > 10) return;
        _cashInput += key;
      }
    });
  }

  void _onPrimaryAction() {
    switch (_currentStep) {
      case 0:
        if (!_canProceedToAssign) {
          _showSnack('Add at least 2 people');
          return;
        }
        _goToStep(1);
        break;
      case 1:
        if (!_allItemsAssigned) {
          _showSnack('Please assign all items before proceeding');
          return;
        }
        _goToStep(2);
        break;
      case 2:
        if (!_allPaymentsCollected) {
          _showSnack('Collect payment from all people first');
          return;
        }
        _submitSplitPayment();
        break;
    }
  }

  Future<String?> _submitPayment(PosPayment payment) async {
    if (widget.returnPaymentOnly) {
      return null;
    }

    final pos = context.read<PosService>();
    final userScope = context.read<UserScopeService>();

    try {
      final orderId = await pos.submitOrderWithPayment(
        userScope: userScope,
        branchIds: widget.branchIds,
        payment: payment,
        existingOrders: widget.existingOrders,
        useExplicitOrdersOnly:
            widget.useExplicitOrdersOnly ?? widget.existingOrders.isNotEmpty,
      );
      _walletOrderWriteSucceeded = orderId.trim().isNotEmpty;
      try {
        await _captureWalletHolds(payment, orderId);
      } catch (error) {
        debugPrint(
          'Wallet capture deferred after itemized POS order write for $orderId: $error',
        );
        final holdIds =
            _walletHoldIdsFromPayment(payment).toList(growable: false);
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
          } catch (persistError) {
            debugPrint(
              'Failed to flag walletCapturePending on order $orderId: $persistError',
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
    } catch (_) {
      _releaseWalletHoldsFromPayment(payment, 'itemized_pos_write_failed');
      rethrow;
    }
  }

  Future<void> _submitSplitPayment() async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);

    try {
      // C2: Hold expiry preflight — ensure no wallet hold has expired or is within 60s of expiry.
      final now = DateTime.now();
      for (final entry in _collectedPayments.entries.toList(growable: false)) {
        final holdIds = _walletHoldIdsFromPayment(entry.value.payment);
        for (final holdId in holdIds) {
          final hold = _walletHoldsById[holdId];
          final expiresAt = hold?.expiresAt;
          if (expiresAt != null &&
              expiresAt.difference(now) <= const Duration(seconds: 60)) {
            _releaseWalletHold(holdId, 'itemized_hold_expiring_preflight');
            if (mounted) {
              setState(() => _collectedPayments.remove(entry.key));
            }
            throw Exception(
              'A wallet points hold has expired or is about to expire. Please re-verify and re-hold points for that guest before submitting.',
            );
          }
        }
      }

      // Build a combined split payment from all collected payments
      final payments = _collectedPayments.values
          .map((pp) => pp.payment)
          .toList(growable: false);

      final totalTendered = _round(
        payments.fold(0.0, (paid, p) => paid + p.amount),
      );
      final totalApplied = _round(
        payments.fold(0.0, (paid, p) => paid + p.appliedAmount),
      );
      final totalChange = _round(
        payments.fold(0.0, (chg, p) => chg + p.change),
      );

      // ISSUE #5 FIX: Build per-person item breakdown for database.
      // Structure: { "Person Name": [ {name, qty, amount}, ... ] }
      final itemAssignments = <String, List<Map<String, dynamic>>>{};
      for (var pIdx = 0; pIdx < _people.length; pIdx++) {
        final person = _people[pIdx];
        final items = <Map<String, dynamic>>[];
        for (int i = 0; i < widget.orderItems.length; i++) {
          final qty = _assignments[i].personQuantities[person.id] ?? 0;
          if (qty == 0) continue;
          final itemName = widget.orderItems[i]['name']?.toString() ?? 'Item';
          final cost = _round(_personItemCost(i, person.id));
          final totalQty =
              (widget.orderItems[i]['quantity'] as num?)?.toInt() ?? 1;
          items.add({
            'name': itemName,
            'qty': qty,
            'amount': cost,
            if (_assignments[i].isShared(totalQty)) 'shared': true,
            if (_assignments[i].isShared(totalQty))
              'sharedBy': _assignments[i].assigneeCount,
          });
        }
        if (items.isNotEmpty) {
          final key = itemAssignments.containsKey(person.name)
              ? '${person.name} (#${pIdx + 1})'
              : person.name;
          itemAssignments[key] = items;
        }
      }

      final splitPayment = PosPayment(
        method: 'split',
        label: 'Itemized Split Bill',
        amount: totalTendered,
        change: totalChange,
        appliedAmount: totalApplied > 0 ? totalApplied : widget.totalAmount,
        splits: payments,
        itemAssignments: itemAssignments,
      );

      if (widget.returnPaymentOnly) {
        _walletReturnedPaymentOnly = true;
        if (mounted) Navigator.pop(context, splitPayment);
        return;
      }

      final orderId = await _submitPayment(splitPayment);

      if (!mounted) return;

      Navigator.pop(context);

      // Trigger callback outside the main catch block to avoid
      // false failure reports if the callback throws (e.g. BuildContext issues).
      try {
        widget.onPaymentComplete(orderId);
      } catch (e) {
        debugPrint('⚠️ SplitBill: onPaymentComplete callback failed: $e');
      }
    } catch (e) {
      final errorMessage = PosService.displayPaymentError(e);
      if (mounted) {
        await showAppErrorDialog(
          context,
          Exception('Split payment failed: $errorMessage'),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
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

  Future<void> _captureWalletHolds(PosPayment payment, String? orderId) async {
    for (final holdId in _walletHoldIdsFromPayment(payment)) {
      _walletHoldsById.remove(holdId);
      await _walletService.captureRedemption(
        operationId: _walletCaptureOperationId(holdId, orderId),
        holdId: holdId,
        branchId: _primaryBranchId,
        orderId: orderId,
        orderIds:
            orderId == null || orderId.trim().isEmpty ? const [] : [orderId],
      );
    }
  }

  Set<String> _walletHoldIdsFromPayment(PosPayment payment) {
    // M10: Recursively collect all wallet hold IDs across nested splits.
    return payment.walletHoldIds.toSet();
  }

  void _releaseCollectedWalletHolds(String reason) {
    final payments = _collectedPayments.values
        .map((entry) => entry.payment)
        .toList(growable: false);
    _collectedPayments.clear();
    for (final payment in payments) {
      _releaseWalletHoldsFromPayment(payment, reason);
    }
  }

  void _releaseWalletHoldsFromPayment(PosPayment payment, String reason) {
    for (final holdId in _walletHoldIdsFromPayment(payment)) {
      _releaseWalletHold(holdId, reason);
    }
  }

  Future<void> _releaseWalletHoldAsync(String holdId, String reason) async {
    _walletHoldsById.remove(holdId);
    try {
      await _walletService.releaseRedemptionHold(
        operationId: _walletReleaseOperationId(holdId, reason),
        holdId: holdId,
        branchId: _primaryBranchId,
        reason: reason,
      );
    } catch (error) {
      debugPrint('Unable to release itemized wallet hold $holdId: $error');
    }
  }

  void _releaseWalletHold(String holdId, String reason) {
    unawaited(_releaseWalletHoldAsync(holdId, reason));
  }

  String _walletCaptureOperationId(String holdId, String? orderId) {
    final safeOrderId = _safeWalletOperationPart(
      orderId == null || orderId.trim().isEmpty ? 'return_payment' : orderId,
    );
    return 'wallet_capture_order_${safeOrderId}_${_safeWalletOperationPart(holdId)}';
  }

  String _walletReleaseOperationId(String holdId, String reason) {
    return 'wallet_release_${_safeWalletOperationPart(reason)}_${_safeWalletOperationPart(holdId)}';
  }

  String _safeWalletOperationPart(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_.:-]'), '_');
    return cleaned.isEmpty ? 'wallet' : cleaned;
  }
}
