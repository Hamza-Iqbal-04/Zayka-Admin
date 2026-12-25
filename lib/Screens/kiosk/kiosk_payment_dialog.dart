// lib/Screens/kiosk/kiosk_payment_dialog.dart
// McDonald's standard checkout payment modal:
// 1. "Pay Here" (Card / Apple Pay / Google Pay / Contactless Terminal)
// 2. "Pay at Counter" (Cashier tender with ticket barcode)

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../utils/qatar_phone_validator.dart';
import 'kiosk_brand_theme.dart';

class KioskPaymentDialog extends StatefulWidget {
  final KioskSettings settings;
  const KioskPaymentDialog({super.key, required this.settings});

  static Future<bool?> show(BuildContext context, KioskSettings settings) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => KioskPaymentDialog(settings: settings),
    );
  }

  @override
  State<KioskPaymentDialog> createState() => _KioskPaymentDialogState();
}

class _KioskPaymentDialogState extends State<KioskPaymentDialog> {
  bool _isProcessing = false;
  bool _isPayHereSelected = false;
  KioskGatewayStatus _terminalStatus = KioskGatewayStatus.idle;
  String? _terminalError;
  Timer? _terminalTimer;

  @override
  void dispose() {
    _terminalTimer?.cancel();
    super.dispose();
  }

  // ── "Pay at Cashier" flow ──────────────────────────────────────────────────

  Future<void> _handlePayAtCounter() async {
    if (_isProcessing) return;
    final kiosk = context.read<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;

    // Final safety check: compulsory valid Qatar mobile number.
    if (!QatarPhoneValidator.isValidQatarMobile(kiosk.customerPhone)) {
      setState(() {
        _terminalError = isAr
            ? 'رقم الجوال القطري مطلوب لإرسال الطلب.'
            : 'A valid Qatar mobile number is required to submit your order.';
      });
      return;
    }

    // Snapshot summary values before `onOrderPlaced` clears the cart.
    final snapshotTotal = kiosk.total;
    final snapshotItemCount = kiosk.itemCount;
    final snapshotPhone = QatarPhoneValidator.formatInternational(kiosk.customerPhone);
    final snapshotOrderType = kiosk.orderType;
    final snapshotTableName = kiosk.selectedTableName ?? kiosk.tableNumber;

    final opId = kiosk.ensureDraftOperationId(kiosk.activeBranchId);
    kiosk.setSubmittingOrder(true);
    setState(() {
      _isProcessing = true;
      _terminalError = null;
    });

    try {
      final orderId = await CustomerKioskService.instance.submitKioskOrder(
        branchId: kiosk.activeBranchId,
        cartItems: List.from(kiosk.cartItems),
        orderType: snapshotOrderType,
        tableId: kiosk.selectedTableId,
        tableNumber: kiosk.tableNumber,
        tableName: kiosk.selectedTableName,
        operationId: opId,
        customerName: kiosk.customerName,
        customerPhone: snapshotPhone,
        settings: widget.settings,
        isBranchOpen: kiosk.isBranchOpen,
        paymentChoice: KioskPaymentChoice.counter,
      );

      if (!mounted) return;
      kiosk.setPaymentChoice(KioskPaymentChoice.counter);
      kiosk.onOrderPlaced(
        orderId,
        totalAmount: snapshotTotal,
        itemCount: snapshotItemCount,
        customerPhone: snapshotPhone,
        orderType: snapshotOrderType,
        tableName: snapshotTableName,
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      kiosk.setSubmittingOrder(false);
      if (!mounted) return;
      setState(() {
        _isProcessing = false;
        _terminalError = e.toString().replaceAll('Exception:', '').trim();
      });
    }
  }

  // ── "Pay Here" flow with Payment Terminal Gateway ──────────────────────────

  Future<void> _startPayHereTerminal() async {
    final kiosk = context.read<CustomerKioskProvider>();
    setState(() {
      _isPayHereSelected = true;
      _isProcessing = true;
      _terminalStatus = KioskGatewayStatus.connecting;
      _terminalError = null;
    });

    String? draftId;
    try {
      // 0. Pre-record draft for two-phase commit audit trail
      draftId = await CustomerKioskService.instance.recordPaymentDraft(
        branchId: kiosk.activeBranchId,
        total: kiosk.total,
        cartItems: kiosk.cartItems,
        orderType: kiosk.orderType,
        tableNumber: kiosk.tableNumber,
        customerName: kiosk.customerName,
        customerPhone: kiosk.customerPhone,
        settings: widget.settings,
      );

      // 1. Execute Payment Gateway terminal processing
      final result = await CustomerKioskService.instance.processKioskCardPayment(
        amount: kiosk.total,
        currency: widget.settings.currency,
        onStatusChange: (status) {
          if (mounted) {
            setState(() => _terminalStatus = status);
          }
        },
      );

      if (!result.isSuccess) {
        if (draftId.isNotEmpty) {
          await CustomerKioskService.instance.updatePaymentDraft(
            draftId: draftId,
            status: 'declined',
            error: result.errorMessage,
          );
        }
        throw Exception(result.errorMessage ?? 'Payment was declined by issuing bank.');
      }

      if (draftId.isNotEmpty) {
        await CustomerKioskService.instance.updatePaymentDraft(
          draftId: draftId,
          status: 'authorized',
          transactionId: result.transactionId,
        );
      }

      setState(() => _terminalStatus = KioskGatewayStatus.approved);

      // Brief delay to let the user enjoy the "Approved!" success sound/visual
      await Future.delayed(const Duration(milliseconds: 900));

      if (!mounted) return;

      // 2. Submit order with PAID status directly to Kitchen!
      final snapshotTotal = kiosk.total;
      final snapshotItemCount = kiosk.itemCount;
      final snapshotPhone = QatarPhoneValidator.formatInternational(kiosk.customerPhone);
      final snapshotOrderType = kiosk.orderType;
      final snapshotTableName = kiosk.selectedTableName ?? kiosk.tableNumber;
      final opId = kiosk.ensureDraftOperationId(kiosk.activeBranchId);
      final orderId = await CustomerKioskService.instance.submitKioskOrder(
        branchId: kiosk.activeBranchId,
        cartItems: List.from(kiosk.cartItems),
        orderType: snapshotOrderType,
        tableId: kiosk.selectedTableId,
        tableNumber: kiosk.tableNumber,
        tableName: kiosk.selectedTableName,
        operationId: opId,
        customerName: kiosk.customerName,
        customerPhone: snapshotPhone,
        settings: widget.settings,
        isBranchOpen: kiosk.isBranchOpen,
        paymentChoice: KioskPaymentChoice.payHere,
        transactionId: result.transactionId,
        cardBrand: result.cardBrand,
        last4: result.last4,
      );

      if (draftId.isNotEmpty) {
        await CustomerKioskService.instance.updatePaymentDraft(
          draftId: draftId,
          status: 'completed',
          orderId: orderId,
          transactionId: result.transactionId,
        );
      }

      if (!mounted) return;
      kiosk.setPaymentChoice(KioskPaymentChoice.payHere);
      kiosk.setGatewayStatus(
        KioskGatewayStatus.approved,
        txId: result.transactionId,
      );
      kiosk.onOrderPlaced(
        orderId,
        totalAmount: snapshotTotal,
        itemCount: snapshotItemCount,
        customerPhone: snapshotPhone,
        orderType: snapshotOrderType,
        tableName: snapshotTableName,
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _terminalStatus = KioskGatewayStatus.error;
          _terminalError = e is KioskPaymentChargedException
              ? e.message
              : e.toString().replaceAll('Exception:', '').trim();
        });
      }
      if (draftId != null && draftId.isNotEmpty) {
        await CustomerKioskService.instance
            .updatePaymentDraft(
              draftId: draftId,
              status: e is KioskPaymentChargedException
                  ? 'charged_order_failed'
                  : 'error',
              transactionId:
                  e is KioskPaymentChargedException ? e.transactionId : null,
              error: e.toString(),
            )
            .catchError((_) {});
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final currency = widget.settings.currency;
    final total = kiosk.total;

    return PopScope(
      canPop: !_isProcessing,
      child: Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(32),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  blurRadius: 40,
                  offset: const Offset(0, 16),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(32),
              child: SingleChildScrollView(
                child: _isPayHereSelected
                    ? _buildPayHereTerminalView(isAr, currency, total)
                    : _buildPaymentSelectionView(isAr, currency, total),
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }

  // ── Step 1: Selection / Pay at Cashier Confirmation View ───────────────────

  Widget _buildPaymentSelectionView(bool isAr, String currency, double total) {
    final kiosk = context.read<CustomerKioskProvider>();
    final showPayHere = widget.settings.enablePayHere;
    final showPayAtCashier =
        widget.settings.enablePayAtCounter || !widget.settings.enablePayHere;
    final isCashierOnly = showPayAtCashier && !showPayHere;
    final phoneDisplay = QatarPhoneValidator.formatInternational(kiosk.customerPhone);
    final errLower = (_terminalError ?? '').toLowerCase();
    final needsCartReview = errLower.contains('sold out') ||
        errLower.contains('no longer available') ||
        errLower.contains('price') ||
        errLower.contains('cart');

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Modal Header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
          decoration: const BoxDecoration(
            color: KioskBrandTheme.primaryRed,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isCashierOnly
                          ? (isAr ? 'تأكيد الطلب والدفع عند الكاشير' : 'Confirm Order')
                          : (isAr ? 'اختر طريقة الدفع' : 'Choose How to Pay'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isAr
                          ? 'المبلغ المطلوب عند الكاشير: $currency ${total.toStringAsFixed(2)}'
                          : 'Total due at cashier: $currency ${total.toStringAsFixed(2)}',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.9),
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              if (!_isProcessing)
                IconButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  icon: const Icon(Icons.close_rounded,
                      color: Colors.white, size: 28),
                ),
            ],
          ),
        ),

        // Order Verification Summary Strip
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          color: KioskBrandTheme.creamCanvas,
          child: Wrap(
            spacing: 16,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            children: [
              _SummaryChip(
                icon: Icons.phone_rounded,
                label: phoneDisplay.isNotEmpty ? phoneDisplay : '-',
                forceLtr: true,
              ),
              _SummaryChip(
                icon: Icons.receipt_long_rounded,
                label: isAr
                    ? '${kiosk.itemCount} صنف'
                    : '${kiosk.itemCount} item${kiosk.itemCount == 1 ? '' : 's'}',
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: KioskBrandTheme.borderSubtle),

        // Error banner if any
        if (_terminalError != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            color: const Color(0xFFFFEBEE),
            child: Row(
              children: [
                const Icon(Icons.error_outline_rounded,
                    color: Color(0xFFD32F2F), size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _terminalError!,
                    style: const TextStyle(
                        color: Color(0xFFD32F2F),
                        fontSize: 14,
                        fontWeight: FontWeight.w600),
                  ),
                ),
                if (needsCartReview && !_isProcessing) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: Text(
                      isAr ? 'مراجعة السلة' : 'Review Cart',
                      style: const TextStyle(
                        color: Color(0xFFB91C1C),
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

        // Payment Options (strictly honor settings flags; Pay at Cashier by default)
        Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isCashierOnly) ...[
                // Clear 3-step visual explanation of the Pay at Cashier flow
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFBEB),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0xFFF3D1CC)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _FlowStepRow(
                        number: '1',
                        title: isAr
                            ? 'يُرسل طلبك كـ "قيد الانتظار"'
                            : 'Order is placed as Pending',
                        subtitle: isAr
                            ? 'ستحصل على رقم طلبك فوراً'
                            : 'You get your order token right away',
                      ),
                      const SizedBox(height: 12),
                      _FlowStepRow(
                        number: '2',
                        title: isAr
                            ? 'ادفع عند الكاشير واستلم إيصالك'
                            : 'Pay at the cashier & get your receipt',
                        subtitle: isAr
                            ? 'الدفع نقداً أو بالبطاقة عند الكاشير'
                            : 'Pay by cash or card at the cashier counter',
                      ),
                      const SizedBox(height: 12),
                      _FlowStepRow(
                        number: '3',
                        title: isAr
                            ? 'يبدأ تحضير طلبك فوراً'
                            : 'Your order goes straight to Preparing',
                        subtitle: isAr
                            ? 'يبدأ المطبخ التحضير فور تأكيد الدفع'
                            : 'Kitchen starts cooking the moment payment is confirmed',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  height: 64,
                  child: ElevatedButton.icon(
                    onPressed: _isProcessing ? null : _handlePayAtCounter,
                    icon: _isProcessing
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.5,
                              color: Color(0xFF121212),
                            ),
                          )
                        : const Icon(
                            Icons.point_of_sale_rounded,
                            color: Color(0xFF121212),
                            size: 26,
                          ),
                    label: Text(
                      _isProcessing
                          ? (isAr ? 'جاري إرسال الطلب...' : 'PLACING ORDER...')
                          : (isAr
                              ? 'تأكيد الطلب والدفع عند الكاشير'
                              : 'CONFIRM & PAY AT CASHIER'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.6,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFC82313),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      elevation: 0,
                    ),
                  ),
                ),
                if (!_isProcessing) ...[
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: Text(
                      isAr ? 'العودة لتعديل الطلب' : 'Back to Review Order',
                      style: const TextStyle(
                        color: Color(0xFF6B7280),
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ],
              ] else ...[
                if (showPayHere) ...[
                  _PaymentChoiceCard(
                    icon: Icons.contactless_rounded,
                    iconColor: const Color(0xFF1E88E5),
                    title: isAr ? 'ادفع هنا بالبطاقة' : 'Pay Here',
                    subtitle: isAr
                        ? 'ادفع بالبطاقة البنكية أو المحفظة الرقمية'
                        : 'Credit/Debit Card, Apple Pay, Google Pay',
                    badgeText: isAr ? 'أسرع' : 'FASTEST',
                    badgeColor: const Color(0xFF2E7D32),
                    accentColor: const Color(0xFF1E88E5),
                    isLoading: _isProcessing && _isPayHereSelected,
                    acceptedLogos: const ['VISA', 'MC', 'CARD'],
                    onTap: _isProcessing ? null : _startPayHereTerminal,
                  ),
                  const SizedBox(height: 16),
                ],
                if (showPayAtCashier)
                  _PaymentChoiceCard(
                    icon: Icons.point_of_sale_rounded,
                    iconColor: const Color(0xFFC82313),
                    title: isAr ? 'ادفع عند الكاشير' : 'Pay at Cashier',
                    subtitle: isAr
                        ? 'يُرسل طلبك كقيد الانتظار. ادفع نقداً أو بالبطاقة عند الكاشير لاستلام إيصالك وبدء التحضير.'
                        : 'Order is placed as pending. Pay cash or card at the cashier to get your receipt & start preparing.',
                    badgeText: isAr ? 'كاش / بطاقة' : 'CASH / CARD',
                    badgeColor: const Color(0xFF1E1E1E),
                    accentColor: const Color(0xFFC82313),
                    isLoading: _isProcessing && !_isPayHereSelected,
                    acceptedLogos: const ['CASH', 'CARD', 'POS'],
                    onTap: _isProcessing ? null : _handlePayAtCounter,
                  ),
              ],
            ],
          ),
        ),

        // Bottom Safe Banner
        Container(
          padding: const EdgeInsets.symmetric(vertical: 14),
          color: const Color(0xFFF9FAFB),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.verified_user_rounded,
                  size: 16, color: Color(0xFF6B7280)),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  isAr
                      ? 'يبدأ المطبخ بتحضير طلبك فور الدفع عند الكاشير'
                      : 'Preparation starts immediately after payment at the cashier',
                  style: const TextStyle(
                    color: Color(0xFF6B7280),
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Step 2: Full Terminal Gateway View (Pay Here) ──────────────────────────

  Widget _buildPayHereTerminalView(bool isAr, String currency, double total) {
    IconData statusIcon = Icons.contactless_rounded;
    Color statusColor = const Color(0xFF1E88E5);
    String statusTitle = isAr ? 'يرجى تمرير أو إدخال البطاقة' : 'Present Card or Phone';
    String statusSubtitle = isAr
        ? 'قرّب بطاقتك الائتمانية أو هاتفك من جهاز الدفع'
        : 'Tap, insert, or swipe your card or mobile device';

    if (_terminalStatus == KioskGatewayStatus.connecting) {
      statusIcon = Icons.wifi_protected_setup_rounded;
      statusColor = const Color(0xFFC82313);
      statusTitle = isAr ? 'جارِ الاتصال بجهاز الدفع...' : 'Connecting to Terminal...';
      statusSubtitle = isAr ? 'يرجى الانتظار لحظات' : 'Initializing secure gateway session';
    } else if (_terminalStatus == KioskGatewayStatus.processing) {
      statusIcon = Icons.sync_rounded;
      statusColor = const Color(0xFF1E88E5);
      statusTitle = isAr ? 'جارِ معالجة الدفع...' : 'Authorizing Payment...';
      statusSubtitle = isAr
          ? 'الرجاء عدم إزالة البطاقة حتى اكتمال العملية'
          : 'Please do not remove your card or close browser';
    } else if (_terminalStatus == KioskGatewayStatus.approved) {
      statusIcon = Icons.check_circle_rounded;
      statusColor = const Color(0xFF2E7D32);
      statusTitle = isAr ? 'تم قبول الدفع بنجاح!' : 'Payment Approved!';
      statusSubtitle = isAr
          ? 'تم تأكيد طلبك وجارِ إرساله إلى المطبخ'
          : 'Order confirmed! Sending directly to kitchen';
    } else if (_terminalStatus == KioskGatewayStatus.error) {
      statusIcon = Icons.error_rounded;
      statusColor = const Color(0xFFD32F2F);
      statusTitle = isAr ? 'فشلت عملية الدفع' : 'Payment Failed';
      statusSubtitle = _terminalError ??
          (isAr
              ? 'تم رفض العملية من البنك المصدر. يرجى المحاولة مرة أخرى أو الدفع عند الكاونتر'
              : 'Transaction was declined. Try again or pay at the counter.');
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Dark Top Bar with Amount
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          color: const Color(0xFF1E1E1E),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                isAr ? 'الدفع الذاتي' : 'Self-Checkout Terminal',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFC82313),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  '$currency ${total.toStringAsFixed(2)}',
                  style: const TextStyle(
                    color: Color(0xFF121212),
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
        ),

        // Terminal Graphic & State
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
          child: Column(
            children: [
              // Contactless status circle (static — no flashing pulse)
              Container(
                width: 112,
                height: 112,
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                  border: Border.all(color: statusColor, width: 3),
                ),
                child: Center(
                  child: Icon(statusIcon, size: 58, color: statusColor),
                ),
              ),

              const SizedBox(height: 28),

              // Title
              Text(
                statusTitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF111827),
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 10),

              // Subtitle
              Text(
                statusSubtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF6B7280),
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
              ),

              const SizedBox(height: 32),

              // Accepted card brands indicator (wraps safely on narrow portrait tablets)
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  _buildBrandPill('VISA'),
                  _buildBrandPill('Mastercard'),
                  _buildBrandPill('Apple Pay'),
                  _buildBrandPill('Google Pay'),
                ],
              ),

              const SizedBox(height: 36),

              // Action buttons (Cancel / Retry / Switch to Counter)
              if (_terminalStatus == KioskGatewayStatus.error) ...[
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () {
                          setState(() {
                            _isPayHereSelected = false;
                            _terminalError = null;
                            _terminalStatus = KioskGatewayStatus.idle;
                          });
                        },
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          side: const BorderSide(color: Color(0xFFD1D5DB), width: 2),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: Text(
                          isAr ? 'ادفع عند الكاونتر' : 'Pay at Counter',
                          style: const TextStyle(
                            color: Color(0xFF374151),
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _startPayHereTerminal,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFC82313),
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: Text(
                          isAr ? 'إعادة المحاولة' : 'Try Again',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ] else if (_terminalStatus != KioskGatewayStatus.approved) ...[
                TextButton(
                  onPressed: _isProcessing
                      ? null
                      : () {
                          setState(() {
                            _isPayHereSelected = false;
                            _terminalStatus = KioskGatewayStatus.idle;
                          });
                        },
                  child: Text(
                    isAr ? 'إلغاء واختيار طريقة أخرى' : 'Cancel & Choose Another Method',
                    style: const TextStyle(
                      color: Color(0xFF6B7280),
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBrandPill(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFFF3F4F6),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Color(0xFF4B5563),
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

// ── Helper Widgets ────────────────────────────────────────────────────────────

class _SummaryChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool forceLtr;

  const _SummaryChip({
    required this.icon,
    required this.label,
    this.forceLtr = false,
  });

  @override
  Widget build(BuildContext context) {
    final textWidget = Text(
      label,
      style: const TextStyle(
        color: Color(0xFF111827),
        fontSize: 13.5,
        fontWeight: FontWeight.w800,
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 17, color: const Color(0xFF4B5563)),
        const SizedBox(width: 6),
        forceLtr
            ? Directionality(textDirection: TextDirection.ltr, child: textWidget)
            : textWidget,
      ],
    );
  }
}

class _FlowStepRow extends StatelessWidget {
  final String number;
  final String title;
  final String subtitle;

  const _FlowStepRow({
    required this.number,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: const BoxDecoration(
            color: Color(0xFF1E1E1E),
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Text(
              number,
              style: const TextStyle(
                color: Color(0xFFC82313),
                fontSize: 13,
                fontWeight: FontWeight.w900,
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
                title,
                style: const TextStyle(
                  color: Color(0xFF111827),
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                subtitle,
                style: const TextStyle(
                  color: Color(0xFF6B7280),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ── Selection Card Component ──────────────────────────────────────────────────

class _PaymentChoiceCard extends StatefulWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final String badgeText;
  final Color badgeColor;
  final Color accentColor;
  final bool isLoading;
  final List<String> acceptedLogos;
  final VoidCallback? onTap;

  const _PaymentChoiceCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.badgeText,
    required this.badgeColor,
    required this.accentColor,
    required this.isLoading,
    required this.acceptedLogos,
    required this.onTap,
  });

  @override
  State<_PaymentChoiceCard> createState() => _PaymentChoiceCardState();
}

class _PaymentChoiceCardState extends State<_PaymentChoiceCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: _isHovered
                  ? widget.accentColor
                  : const Color(0xFFE5E7EB),
              width: _isHovered ? 2.5 : 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: _isHovered
                    ? widget.accentColor.withValues(alpha: 0.2)
                    : Colors.black.withValues(alpha: 0.04),
                blurRadius: _isHovered ? 20 : 8,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              // Icon
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: widget.iconColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Center(
                  child: Icon(widget.icon, size: 34, color: widget.iconColor),
                ),
              ),
              const SizedBox(width: 20),

              // Title & details
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          widget.title,
                          style: const TextStyle(
                            color: Color(0xFF111827),
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: widget.badgeColor,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            widget.badgeText,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.subtitle,
                      style: const TextStyle(
                        color: Color(0xFF6B7280),
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      children: widget.acceptedLogos
                          .map((logo) => Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF3F4F6),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  logo,
                                  style: const TextStyle(
                                    color: Color(0xFF4B5563),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                ),
              ),

              // Arrow or Loading Spinner
              if (widget.isLoading)
                const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: Color(0xFF111827),
                  ),
                )
              else
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: const Color(0xFFF3F4F6),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Center(
                    child: Icon(Icons.arrow_forward_ios_rounded,
                        size: 16, color: Color(0xFF374151)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
