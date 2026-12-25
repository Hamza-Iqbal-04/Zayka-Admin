// lib/Screens/kiosk/kiosk_confirmation_screen.dart
// Clean Chowking order confirmation & pickup token screen.
// Shows live Firestore status (Pending -> Pay at Cashier -> Preparing) without
// flashing animations or dead QR codes.

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/PrintingService.dart';
import '../../constants.dart';
import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/pos/pos_order_lifecycle.dart';
import '../../services/print/printer_config_service.dart';
import 'kiosk_brand_theme.dart';

class KioskConfirmationScreen extends StatefulWidget {
  final KioskSettings settings;
  final VoidCallback onDone;

  const KioskConfirmationScreen({
    super.key,
    required this.settings,
    required this.onDone,
  });

  @override
  State<KioskConfirmationScreen> createState() =>
      _KioskConfirmationScreenState();
}

class _KioskConfirmationScreenState extends State<KioskConfirmationScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fadeController;
  late final Animation<double> _fadeAnim;

  Timer? _countdownTimer;
  int _countdown = 45;
  bool _isPrinting = false;
  bool _wasPaid = false;
  Stream<Map<String, dynamic>?>? _orderStatusStream;
  String _streamOrderId = '';

  Stream<Map<String, dynamic>?> _ensureOrderStatusStream(String orderId) {
    if (_orderStatusStream == null || orderId != _streamOrderId) {
      _streamOrderId = orderId;
      _orderStatusStream =
          CustomerKioskService.instance.watchOrderStatus(orderId);
    }
    return _orderStatusStream!;
  }

  @override
  void initState() {
    super.initState();

    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );
    _fadeAnim = CurvedAnimation(parent: _fadeController, curve: Curves.easeOut);
    _fadeController.forward();

    final kiosk = context.read<CustomerKioskProvider>();
    _wasPaid = kiosk.paymentChoice == KioskPaymentChoice.payHere;
    _countdown = _wasPaid ? 15 : 45;

    _startCountdown();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoPrintReceipt();
    });
  }

  void _autoPrintReceipt() async {
    final kiosk = context.read<CustomerKioskProvider>();
    final orderId = kiosk.lastOrderId;
    if (orderId == null || orderId.isEmpty) return;

    final config = PrinterConfigService.instance;
    final canPrintSilently = config.isAgentConnected ||
        (config.isConfigured(PrinterSlot.receipt) &&
            config.isSilentEnabled(PrinterSlot.receipt));
    if (!canPrintSilently) {
      debugPrint(
          'ℹ️ Kiosk: Silent printer not configured. Suppressing interactive print dialog.');
      return;
    }

    setState(() => _isPrinting = true);
    try {
      final doc = await FirebaseFirestore.instance
          .collection(AppConstants.collectionOrders)
          .doc(orderId)
          .get();
      if (!doc.exists || !mounted) return;
      await PrintingService.printReceipt(context, doc);
    } catch (e) {
      debugPrint('⚠️ Kiosk auto-print receipt skipped: $e');
    } finally {
      if (mounted) setState(() => _isPrinting = false);
    }
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _countdownTimer?.cancel();
    super.dispose();
  }

  void _startCountdown() {
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _countdown--);
      if (_countdown <= 0) {
        timer.cancel();
        widget.onDone();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final orderId = kiosk.lastOrderId ?? '';
    final isPaidHere = kiosk.paymentChoice == KioskPaymentChoice.payHere;
    final currency = widget.settings.currency;
    final orderTotal = kiosk.lastOrderTotal;
    final orderPhone = kiosk.lastOrderPhone ?? '';

    return StreamBuilder<Map<String, dynamic>?>(
      stream: _ensureOrderStatusStream(orderId),
      builder: (context, orderSnap) {
        final liveOrder = orderSnap.data;
        final isLivePaid = liveOrder != null &&
            PosOrderLifecycle.isPaymentCaptured(liveOrder);
        final isConfirmedPaid = isPaidHere || isLivePaid;
        if (isConfirmedPaid && !_wasPaid) {
          _wasPaid = true;
          if (_countdown > 15) {
            _countdown = 15;
          }
        }
        final liveOrderNumber = liveOrder?['orderNumber']?.toString();
        final liveStatus = liveOrder?['status']?.toString().toLowerCase() ?? '';
        final isCompletedStage = liveStatus == AppConstants.statusServed ||
            liveStatus == AppConstants.statusCollected ||
            liveStatus == AppConstants.statusDelivered ||
            liveStatus == 'completed' ||
            liveStatus == 'ready';
        final isPreparing = liveStatus == AppConstants.statusPreparing ||
            liveStatus == AppConstants.statusPrepared ||
            isCompletedStage;

        final badgeBg = isConfirmedPaid
            ? KioskBrandTheme.successGreenTint
            : KioskBrandTheme.pendingAmberTint;
        final badgeFg = isConfirmedPaid
            ? KioskBrandTheme.successGreen
            : KioskBrandTheme.pendingAmber;
        final badgeText = isConfirmedPaid
            ? (isCompletedStage
                ? (isAr ? 'جاهز للاستلام' : 'READY / COMPLETED')
                : (isPreparing
                    ? (isAr ? 'مدفوع · جاري التحضير' : 'PAID · PREPARING')
                    : (isAr ? 'مدفوع' : 'PAID')))
            : (isAr ? 'بانتظار الدفع عند الكاشير' : 'PAY AT CASHIER');

        final headlineText = isConfirmedPaid
            ? (isCompletedStage
                ? (isAr ? 'طلبك جاهز!' : 'Your Order Is Ready!')
                : (isAr
                    ? 'تم استلام الدفع — جاري التحضير!'
                    : 'Payment Confirmed — Preparing!'))
            : (isAr ? 'يرجى الدفع عند الكاشير' : 'Please Pay at the Cashier');

        final subtitleText = isConfirmedPaid
            ? (isCompletedStage
                ? (isAr
                    ? 'يرجى استلام طلبك من الكاونتر.'
                    : 'Please pick up your order at the counter.')
                : (isAr
                    ? 'طلبك يُحضر الآن في المطبخ. انتظر ظهور رقمك.'
                    : 'Your order is being freshly prepared. Please watch for your number.'))
            : (isAr
                ? 'أخبر الكاشير برقم طلبك لإتمام الدفع واستلام الإيصال.'
                : 'Give your order number to the cashier to pay, get your receipt, and start preparation.');

        return Directionality(
          textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
          child: Scaffold(
            backgroundColor: KioskBrandTheme.creamCanvas,
            body: SafeArea(
              child: Listener(
                onPointerDown: (_) =>
                    setState(() => _countdown = isConfirmedPaid ? 15 : 45),
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 28, vertical: 28),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 600),
                      child: FadeTransition(
                        opacity: _fadeAnim,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            ChowkingBrandLogo(
                              settings: widget.settings,
                              height: 60,
                              showWordmark: true,
                            ),
                            const SizedBox(height: 22),

                            // Status icon
                            Container(
                              width: 82,
                              height: 82,
                              decoration: BoxDecoration(
                                color: isConfirmedPaid
                                    ? KioskBrandTheme.successGreen
                                    : KioskBrandTheme.primaryRed,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                isConfirmedPaid
                                    ? Icons.check_rounded
                                    : Icons.point_of_sale_rounded,
                                color: Colors.white,
                                size: 42,
                              ),
                            ),
                            const SizedBox(height: 18),

                            Text(
                              headlineText,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: KioskBrandTheme.textPrimary,
                                fontSize: 28,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              subtitleText,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: KioskBrandTheme.textSecondary,
                                fontSize: 16,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 22),

                            // 3-Step Order Progress Strip
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _OrderProgressPill(
                                  stepNumber: '1',
                                  label: isAr ? 'تم الطلب' : 'Order Placed',
                                  active: true,
                                  completed: true,
                                ),
                                _progressDivider(true),
                                _OrderProgressPill(
                                  stepNumber: '2',
                                  label: isAr ? 'الدفع عند الكاشير' : 'Pay at Cashier',
                                  active: !isConfirmedPaid,
                                  completed: isConfirmedPaid,
                                ),
                                _progressDivider(isConfirmedPaid),
                                _OrderProgressPill(
                                  stepNumber: '3',
                                  label: isAr ? 'التحضير' : 'Preparing',
                                  active: isConfirmedPaid && !isPreparing,
                                  completed: isPreparing,
                                ),
                              ],
                            ),
                            const SizedBox(height: 22),

                            // Clean Order Token Card (no dead QR code)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(28),
                              decoration: BoxDecoration(
                                color: KioskBrandTheme.surfaceWhite,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                    color: KioskBrandTheme.borderSubtle),
                              ),
                              child: Column(
                                children: [
                                  Text(
                                    isAr ? 'رقم طلبك' : 'YOUR ORDER NUMBER',
                                    style: const TextStyle(
                                      color: KioskBrandTheme.textSecondary,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.4,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Builder(
                                    builder: (context) {
                                      final token = liveOrderNumber != null
                                          ? OrderNumberHelper.formatKioskToken(
                                              liveOrderNumber)
                                          : '#...';
                                      return Column(
                                        children: [
                                          Text(
                                            token,
                                            style: const TextStyle(
                                              color: KioskBrandTheme.primaryRed,
                                              fontSize: 72,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: -1,
                                              height: 1.0,
                                            ),
                                          ),
                                          if (liveOrderNumber != null &&
                                              liveOrderNumber.length > 3)
                                            Padding(
                                              padding:
                                                  const EdgeInsets.only(top: 6),
                                              child: Text(
                                                'Ref: #$liveOrderNumber',
                                                style: const TextStyle(
                                                  color:
                                                      KioskBrandTheme.textMuted,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                                  const SizedBox(height: 18),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: badgeBg,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      badgeText,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w900,
                                        color: badgeFg,
                                      ),
                                    ),
                                  ),
                                  if (orderTotal != null ||
                                      orderPhone.isNotEmpty) ...[
                                    const SizedBox(height: 20),
                                    const Divider(
                                        height: 1,
                                        color: KioskBrandTheme.borderSubtle),
                                    const SizedBox(height: 16),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        if (orderPhone.isNotEmpty)
                                          Directionality(
                                            textDirection: TextDirection.ltr,
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Icon(Icons.phone_rounded,
                                                    size: 16,
                                                    color: KioskBrandTheme
                                                        .textSecondary),
                                                const SizedBox(width: 6),
                                                Text(
                                                  orderPhone,
                                                  style: const TextStyle(
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w700,
                                                    color: KioskBrandTheme
                                                        .textPrimary,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        if (orderTotal != null)
                                          Text(
                                            '$currency ${orderTotal.toStringAsFixed(2)}',
                                            style: const TextStyle(
                                              fontSize: 18,
                                              fontWeight: FontWeight.w900,
                                              color: KioskBrandTheme.primaryRed,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),

                            const SizedBox(height: 18),

                            // Receipt printer status
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (_isPrinting)
                                  const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: KioskBrandTheme.primaryRed,
                                    ),
                                  )
                                else
                                  const Icon(Icons.print_rounded,
                                      color: KioskBrandTheme.textSecondary,
                                      size: 18),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    _isPrinting
                                        ? (isAr
                                            ? 'جاري طباعة التذكرة...'
                                            : 'Printing order ticket...')
                                        : (isConfirmedPaid
                                            ? (isAr
                                                ? 'استلم إيصالك من الكاشير'
                                                : 'Keep your receipt and wait for your number')
                                            : (isAr
                                                ? 'توجه إلى الكاشير للدفع واستلام الإيصال'
                                                : 'Proceed to the cashier to pay & get your receipt')),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: KioskBrandTheme.textSecondary,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (!_isPrinting) ...[
                                  const SizedBox(width: 4),
                                  IconButton(
                                    tooltip:
                                        isAr ? 'إعادة الطباعة' : 'Reprint ticket',
                                    icon: const Icon(Icons.replay_rounded,
                                        color: KioskBrandTheme.primaryRed,
                                        size: 18),
                                    onPressed: _autoPrintReceipt,
                                  ),
                                ],
                              ],
                            ),

                            const SizedBox(height: 24),

                            // Finish & Start New Order button
                            SizedBox(
                              width: double.infinity,
                              height: 60,
                              child: ElevatedButton(
                                onPressed: widget.onDone,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: KioskBrandTheme.primaryRed,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(18),
                                  ),
                                ),
                                child: Text(
                                  isAr
                                      ? 'تم ($_countdownث) · طلب جديد'
                                      : 'DONE (${_countdown}s) · START NEW ORDER',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.8,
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
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _progressDivider(bool active) {
    return Container(
      width: 18,
      height: 2,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      color:
          active ? KioskBrandTheme.successGreen : KioskBrandTheme.borderSubtle,
    );
  }
}

class _OrderProgressPill extends StatelessWidget {
  final String stepNumber;
  final String label;
  final bool active;
  final bool completed;

  const _OrderProgressPill({
    required this.stepNumber,
    required this.label,
    required this.active,
    required this.completed,
  });

  @override
  Widget build(BuildContext context) {
    final bg = completed
        ? KioskBrandTheme.successGreen
        : (active
            ? KioskBrandTheme.primaryRedTint
            : KioskBrandTheme.surfaceMuted);
    final fg = completed
        ? Colors.white
        : (active
            ? KioskBrandTheme.primaryRed
            : KioskBrandTheme.textMuted);
    final border = completed
        ? KioskBrandTheme.successGreen
        : (active
            ? KioskBrandTheme.primaryRed
            : KioskBrandTheme.borderSubtle);

    return Flexible(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border),
        ),
        child: Text(
          '$stepNumber. $label',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: fg,
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}
