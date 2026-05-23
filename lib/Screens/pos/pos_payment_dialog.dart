// lib/Screens/pos/pos_payment_dialog.dart
// Full-screen payment dialog with guest split-bill support.

import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../../main.dart';
import '../../../../constants.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/critical_modal_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../../../services/pos/pos_models.dart';
import '../../../../services/pos/pos_service.dart';
import '../../theme/app_theme_tokens.dart';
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

  const PosPaymentDialog({
    super.key,
    required this.totalAmount,
    required this.onPaymentComplete,
    required this.branchIds,
    this.existingTableTotal = 0.0,
    this.existingOrders = const [],
    this.returnPaymentOnly = false,
    this.additionalItems,
  });

  final List<String> branchIds;

  @override
  State<PosPaymentDialog> createState() => _PosPaymentDialogState();
}

class _PosPaymentDialogState extends State<PosPaymentDialog> {
  static const int _minGuestCount = 2;
  Route<dynamic>? _dialogRoute;
  CriticalModalLease? _criticalLease;
  static const int _maxGuestCount = 12;
  static const double _currencyEpsilon = 0.001;

  String _selectedMethod = 'cash';
  String _inputAmount = '';
  bool _isProcessing = false;
  _BillPaymentMode _paymentMode = _BillPaymentMode.fullBill;
  int _guestCount = 2;
  List<_BillShare> _shares = const [];
  int _selectedShareIndex = 0;
  List<TextEditingController> _guestNameControllers = [];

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

  @override
  void initState() {
    super.initState();
    _initializeSplitShares();
    _syncInputWithSelection();
  }

  @override
  void dispose() {
    _criticalLease?.release();
    _criticalLease = null;
    for (final c in _guestNameControllers) {
      c.dispose();
    }
    super.dispose();
  }

  /// Gather all billable line items from cart + existing unpaid orders.
  List<Map<String, dynamic>> get _allLineItems {
    final items = <Map<String, dynamic>>[];
    // Items from existing ongoing orders
    for (final doc in widget.existingOrders) {
      final data = doc.data() as Map<String, dynamic>;
      final isPaid = data['isPaid'] == true || data['paymentStatus'] == 'paid';
      if (isPaid) continue;
      final rawItems = data['items'] ?? data['orderItems'] ?? [];
      if (rawItems is Iterable) {
        for (final item in rawItems) {
          items.add(Map<String, dynamic>.from(item as Map));
        }
      }
    }
    // Items from current cart
    final pos = context.read<PosService>();
    for (final cartItem in pos.cartItems) {
      items.add(cartItem.toOrderItemMap());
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
      _roundMoney(widget.totalAmount + widget.existingTableTotal);

  double get _enteredAmount {
    if (_inputAmount.isEmpty) return 0;
    // Round to prevent precision errors
    return (double.tryParse(_inputAmount) ?? 0);
  }

  double get _calculatedSubtotal {
    if (widget.additionalItems != null && widget.additionalItems!.isNotEmpty) {
      return widget.additionalItems!.fold(0.0, (runningTotal, item) {
        final price = (item['price'] as num?)?.toDouble() ?? 0.0;
        final qty = (item['quantity'] as num?)?.toInt() ?? 1;
        return runningTotal + (price * qty);
      });
    }
    final pos = context.read<PosService>();
    return pos.subtotal + widget.existingTableTotal;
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
    return _roundMoney(
      (_enteredAmount - _currentTargetAmount).clamp(0, double.infinity),
    );
  }

  double get _paidTotal => _roundMoney(
        _shares.fold(
          0.0,
          (totalCollected, share) =>
              totalCollected + (share.payment?.appliedAmount ?? 0),
        ),
      );

  double get _remainingTotal =>
      _roundMoney((_grandTotal - _paidTotal).clamp(0, double.infinity));

  bool get _allSharesCollected =>
      _isSplitBill &&
      _shares.isNotEmpty &&
      _shares.every((share) => share.isPaid) &&
      _remainingTotal <= _currencyEpsilon;

  bool get _hasCollectedShares => _shares.any((share) => share.isPaid);

  bool get _canCollectCurrentShare {
    if (!_isSplitBill) return false;
    if (_selectedUnpaidShareIndex < 0 || _currentTargetAmount <= 0) {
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
      return _allSharesCollected || _canCollectCurrentShare;
    }
    if (_selectedMethod == 'cash') {
      return _enteredAmount >= (_grandTotal - _currencyEpsilon);
    }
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
    _dialogRoute ??= ModalRoute.of(context);
    if (!widget.returnPaymentOnly && _criticalLease == null) {
      try {
        _criticalLease =
            context.read<CriticalModalService>().acquire('pos_payment');
      } catch (e) {
        debugPrint('⚠️ POS payment critical lock unavailable: $e');
      }
    }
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
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (isCompact)
                Column(
                  children: [
                    Expanded(child: _buildPaymentInfoPanel(isCompact: true)),
                    if (_showNumpad)
                      SizedBox(
                        height: math.min(300.0, dialogHeight * 0.42),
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
    );
  }

  Widget _buildPaymentInfoPanel({bool isCompact = false}) {
    return Container(
      padding: EdgeInsets.all(isCompact ? 20 : 28),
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
          const SizedBox(height: 24),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildDetailedInvoiceCard(),
                  const SizedBox(height: 20),
                  if (widget.existingTableTotal > 0) ...[
                    _buildExistingOrderBreakdown(),
                    const SizedBox(height: 16),
                  ],
                  _buildTotalDueCard(),
                  const SizedBox(height: 20),
                  _buildPaymentModeToggle(),
                  const SizedBox(height: 20),
                  if (_isSplitBill) ...[
                    _buildSplitControls(),
                    const SizedBox(height: 16),
                    _buildSplitProgressCard(),
                    const SizedBox(height: 16),
                    _buildSharesList(),
                    const SizedBox(height: 20),
                  ],
                  if (!_isSplitBill || !_allSharesCollected) ...[
                    Text(
                      _isSplitBill && _selectedUnpaidShareIndex >= 0
                          ? '${_shares[_selectedUnpaidShareIndex].label} Payment Method'
                          : 'Payment Method',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _textMuted,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _buildMethodButton('cash', Icons.money, 'Cash'),
                        const SizedBox(width: 12),
                        _buildMethodButton('card', Icons.credit_card, 'Card'),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _buildCurrentCollectionCard(),
                  ] else
                    _buildSplitReadyCard(),
                ],
              ),
            ),
          ),
          if (_isSplitBill && _hasCollectedShares) ...[
            Row(
              children: [
                TextButton.icon(
                  onPressed: _isProcessing ? null : _resetSplitCollection,
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Reset Split'),
                  style: TextButton.styleFrom(
                    foregroundColor: _danger,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Collected guest payments stay local until you complete the bill.',
                    style: TextStyle(
                      fontSize: 12,
                      color: _textMuted,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          SizedBox(
            width: double.infinity,
            height: 56,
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
                  borderRadius: BorderRadius.circular(16),
                ),
                elevation: 0,
              ),
              child: _isProcessing
                  ? SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        color: _onPrimary,
                        strokeWidth: 2.5,
                      ),
                    )
                  : Text(
                      _primaryButtonLabel,
                      style: const TextStyle(
                        fontSize: 18,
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
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _tint(_primary, 0.12),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(
            Icons.payments_rounded,
            color: _primary,
            size: 28,
          ),
        ),
        const SizedBox(width: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Payment',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: _textPrimary,
              ),
            ),
            Text(
              'Complete the transaction',
              style: TextStyle(fontSize: 13, color: _textSecondary),
            ),
          ],
        ),
        const Spacer(),
        IconButton(
          onPressed:
              (_isProcessing || _isSuccess) ? null : () => _closeDialog<void>(),
          icon: Icon(Icons.close, color: _textMuted),
        ),
      ],
    );
  }

  Widget _buildDetailedInvoiceCard() {
    final items = _allLineItems;
    final pos = context.read<PosService>();
    final discountAmount = pos.discountAmount;

    if (items.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: _cardDecoration(color: _surfaceRaised),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.receipt_long, size: 20, color: _textMuted),
              const SizedBox(width: 8),
              Text(
                'Order Summary',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: _textPrimary,
                ),
              ),
              const Spacer(),
              Text(
                '${items.length} items',
                style: TextStyle(fontSize: 13, color: _textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: _border),
          const SizedBox(height: 12),
          ...items.map((item) {
            final name = item['name']?.toString() ?? 'Item';
            final qty = (item['quantity'] as num?)?.toInt() ?? 1;
            final total = (item['total'] as num?)?.toDouble() ??
                ((item['price'] as num?)?.toDouble() ?? 0) * qty;

            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${qty}x',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: _primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      name,
                      style: TextStyle(
                        fontWeight: FontWeight.w500,
                        color: _textPrimary,
                      ),
                    ),
                  ),
                  Text(
                    '${AppConstants.currencySymbol}${total.toStringAsFixed(2)}',
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: _textPrimary,
                    ),
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: 4),
          Divider(height: 1, color: _border),
          const SizedBox(height: 12),
          _buildInvoiceTotalRow('Subtotal', _calculatedSubtotal),
          if (discountAmount > 0)
            _buildInvoiceTotalRow('Discount', -discountAmount, color: _success),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Grand Total',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  color: _textPrimary,
                ),
              ),
              Text(
                '${AppConstants.currencySymbol}${_grandTotal.toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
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
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(color: _textSecondary, fontSize: 13)),
          Text(
            '${amount < 0 ? '-' : ''}${AppConstants.currencySymbol}${amount.abs().toStringAsFixed(2)}',
            style: TextStyle(
              fontWeight: FontWeight.w500,
              color: color ?? _textPrimary,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExistingOrderBreakdown() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _tint(_primary, 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _tint(_primary, 0.18)),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Current Cart', style: TextStyle(color: _textSecondary)),
              Text(
                '${AppConstants.currencySymbol}${widget.totalAmount.toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: _textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Previous Orders', style: TextStyle(color: _textSecondary)),
              Text(
                '${AppConstants.currencySymbol}${widget.existingTableTotal.toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: _textPrimary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTotalDueCard() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            _primary,
            Color.lerp(_primary, _colors.info, 0.55) ?? _primary,
          ],
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Total Due',
            style: TextStyle(
              color: _onPrimary.withValues(alpha: 0.78),
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${AppConstants.currencySymbol}${_grandTotal.toStringAsFixed(2)}',
                style: TextStyle(
                  color: _onPrimary,
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                ),
              ),
              if (_isSplitBill)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: _onPrimary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '$_guestCount Guests',
                    style: TextStyle(
                      color: _onPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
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
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: _textMuted,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            _buildModeButton(
              mode: _BillPaymentMode.fullBill,
              icon: Icons.receipt_long,
              label: 'Whole Bill',
              description: 'Charge one payment for the full amount',
            ),
            if (splitEnabled) ...[
              const SizedBox(width: 12),
              _buildModeButton(
                mode: _BillPaymentMode.splitBill,
                icon: Icons.group,
                label: 'Equal Split',
                description: 'Divide equally among guests',
              ),
              const SizedBox(width: 12),
              _buildItemizedSplitButton(),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildItemizedSplitButton() {
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _isProcessing ? null : _openItemizedSplitDialog,
          borderRadius: BorderRadius.circular(16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _surfaceRaised,
              borderRadius: BorderRadius.circular(16),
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
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.call_split,
                      color: _colors.info,
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: _tint(_colors.info, 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'NEW',
                        style: TextStyle(
                          fontSize: 8,
                          fontWeight: FontWeight.w800,
                          color: _colors.info,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'By Item',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: _colors.info,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Assign specific items to each person',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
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
    // Gather all order items: cart items + existing order items
    final pos = context.read<PosService>();
    final List<Map<String, dynamic>> allItems = [];

    // Items from existing ongoing orders
    for (final doc in widget.existingOrders) {
      final data = doc.data() as Map<String, dynamic>;
      final isPaid = data['isPaid'] == true || data['paymentStatus'] == 'paid';
      if (isPaid) continue;
      final rawItems = data['items'] ?? data['orderItems'] ?? [];
      if (rawItems is Iterable) {
        for (final item in rawItems) {
          allItems.add(Map<String, dynamic>.from(item as Map));
        }
      }
    }

    // Items from current cart
    for (final cartItem in pos.cartItems) {
      allItems.add(cartItem.toOrderItemMap());
    }

    if (widget.additionalItems != null) {
      allItems.addAll(widget.additionalItems!);
    }

    if (allItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              const Text('No items to split. Add items to your order first.'),
          backgroundColor: _warning,
        ),
      );
      return;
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
          subtotal: _calculatedSubtotal,
          discountAmount: pos.discountAmount,
          branchIds: widget.branchIds,
          existingOrders: widget.existingOrders,
          returnPaymentOnly: true, // Always return to show animation in parent
          onPaymentComplete: widget.onPaymentComplete,
        ),
      ),
    );

    if (result != null && mounted) {
      if (widget.returnPaymentOnly) {
        _closeDialog<PosPayment>(result);
      } else {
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
          borderRadius: BorderRadius.circular(16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isSelected ? _tint(_primary, 0.12) : _surfaceRaised,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isSelected ? _primary : _border,
                width: isSelected ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  icon,
                  color: isSelected ? _primary : _textMuted,
                ),
                const SizedBox(height: 12),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: isSelected ? _primary : _textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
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
      child: Row(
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
                          height: 32,
                          child: TextField(
                            controller: _guestNameControllers[index],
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
                            ),
                            onChanged: (val) {
                              // We update the share label when the text changes
                              _shares[index] = _shares[index].copyWith(
                                  label:
                                      val.isEmpty ? 'Guest ${index + 1}' : val);
                            },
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

  Widget _buildMethodButton(String method, IconData icon, String label) {
    final isSelected = _selectedMethod == method;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: _isProcessing ? null : () => _setPaymentMethod(method),
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(vertical: 14),
            decoration: BoxDecoration(
              color: isSelected ? _tint(_primary, 0.12) : _surfaceRaised,
              borderRadius: BorderRadius.circular(14),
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
                  size: 20,
                  color: isSelected ? _primary : _textMuted,
                ),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected ? _primary : _textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCurrentCollectionCard() {
    final isCash = _selectedMethod == 'cash';
    final balanceLabel = _canValidate && isCash ? 'Change' : 'Remaining';
    final balanceAmount = _canValidate && isCash
        ? _currentChangeAmount
        : _roundMoney(
            (_currentTargetAmount - _enteredAmount).clamp(0, double.infinity));

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: _cardDecoration(color: _surfaceRaised),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            // H2 FIX: Guard against RangeError when index is -1
            _isSplitBill && _selectedUnpaidShareIndex >= 0
                ? 'Collecting ${_shares[_selectedUnpaidShareIndex].label}'
                : 'Payment Summary',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: _textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _isSplitBill ? 'Share Due' : 'Amount Due',
                style: TextStyle(color: _textSecondary),
              ),
              Text(
                '${AppConstants.currencySymbol}${_currentTargetAmount.toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                  color: _textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Tendered', style: TextStyle(color: _textSecondary)),
              Text(
                '${AppConstants.currencySymbol}${(_selectedMethod == 'cash' ? _enteredAmount : _currentTargetAmount).toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: _textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(balanceLabel, style: TextStyle(color: _textSecondary)),
              Text(
                '${AppConstants.currencySymbol}${balanceAmount.toStringAsFixed(2)}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: _canValidate && isCash ? _success : _warning,
                ),
              ),
            ],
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
      padding: EdgeInsets.all(isCompact ? 18 : 24),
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
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: _textSecondary,
            ),
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
            decoration: BoxDecoration(
              color: _surfaceSubtle,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _border),
            ),
            child: Text(
              _inputAmount.isEmpty ? '0.00' : _inputAmount,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                color: _textPrimary,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const SizedBox(height: 12),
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
          const SizedBox(height: 16),
          Expanded(
            child: _buildNumpadGrid(),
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
          onTap: () {
            setState(() {
              _inputAmount = _roundMoney(amount).toStringAsFixed(2);
            });
          },
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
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

  Widget _buildNumpadGrid() {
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
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 1.6,
      ),
      itemCount: keys.length,
      itemBuilder: (context, index) {
        final key = keys[index];
        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _onNumpadTap(key),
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

  void _setPaymentMethod(String method) {
    setState(() {
      _selectedMethod = method;
      _syncInputWithSelection();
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
    final totalCents = (total * 100).round();
    final baseShare = totalCents ~/ guestCount;
    final remainder = totalCents % guestCount;

    return List<double>.generate(guestCount, (index) {
      final cents = baseShare + (index < remainder ? 1 : 0);
      return cents / 100.0;
    });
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
    setState(() {
      _shares = List<_BillShare>.from(_shares)
        ..[index] = _shares[index].copyWith(clearPayment: true);
      _selectedShareIndex = index;
      _syncInputWithSelection();
    });
  }

  void _resetSplitCollection() {
    setState(() {
      _initializeSplitShares();
      _selectedMethod = 'cash';
      _syncInputWithSelection();
    });
  }

  void _syncInputWithSelection() {
    if (_selectedMethod == 'cash') {
      _inputAmount = '';
    } else {
      final target = _currentTargetAmount;
      _inputAmount = target > 0 ? target.toStringAsFixed(2) : '';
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
        if (parts.length > 1 && parts[1].length >= 2) return;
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

  Future<void> _processPayment({PosPayment? externalPayment}) async {
    if (_isProcessing) return;

    if (externalPayment == null && _isSplitBill && !_allSharesCollected) {
      if (!_canCollectCurrentShare) return;
      _collectCurrentSharePayment();
      return;
    }

    setState(() => _isProcessing = true);

    try {
      final payment = externalPayment ??
          (_isSplitBill ? _buildSplitSummaryPayment() : _buildSinglePayment());
      final orderId = await _submitPayment(payment);

      // C1 FIX: If returnPaymentOnly, _submitPayment already popped the dialog.
      // Return early to prevent a double-pop that would close the parent.
      if (widget.returnPaymentOnly) return;

      if (mounted) {
        setState(() => _isSuccess = true);
        await Future.delayed(const Duration(milliseconds: 1500));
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
        setState(() => _isProcessing = false);
      }
    }
  }

  void _collectCurrentSharePayment() {
    final index = _selectedUnpaidShareIndex;
    if (index < 0) return;

    final payment = _buildPaymentForAmount(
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

  PosPayment _buildSinglePayment() {
    return _buildPaymentForAmount(_grandTotal);
  }

  PosPayment _buildPaymentForAmount(double amount, {String? label}) {
    final roundedAmount = _roundMoney(amount);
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
    if (widget.returnPaymentOnly) {
      if (mounted) {
        _closeDialog<PosPayment>(payment);
      }
      return null;
    }

    final pos = context.read<PosService>();
    final userScope = context.read<UserScopeService>();
    final liveExistingOrders = pos.ongoingOrders.isNotEmpty
        ? pos.ongoingOrders
        : widget.existingOrders;

    final orderId = await pos.submitOrderWithPayment(
      userScope: userScope,
      branchIds: widget.branchIds,
      payment: payment,
      existingOrders: liveExistingOrders,
    );

    return orderId;
  }

  void _showInfo(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));
}
