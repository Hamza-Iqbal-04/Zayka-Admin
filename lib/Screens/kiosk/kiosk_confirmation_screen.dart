// lib/Screens/kiosk/kiosk_confirmation_screen.dart
// McDonald's standard order confirmation & pickup token screen.
// Differentiates Paid Here (dispatched to KDS) vs Pay at Counter (awaiting cashier tender).

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../Widgets/PrintingService.dart';
import '../../constants.dart';
import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/print/printer_config_service.dart';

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
    with TickerProviderStateMixin {
  late final AnimationController _checkController;
  late final AnimationController _fadeController;
  late final Animation<double> _checkAnim;
  late final Animation<double> _fadeAnim;

  Timer? _countdownTimer;
  int _countdown = 15;
  bool _isPrinting = false;

  @override
  void initState() {
    super.initState();

    _checkController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    _checkAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _checkController, curve: Curves.elasticOut),
    );
    _fadeAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _fadeController, curve: Curves.easeOut),
    );

    _checkController.forward();
    Future.delayed(const Duration(milliseconds: 250), () {
      if (mounted) _fadeController.forward();
    });

    _startCountdown();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoPrintReceipt();
    });
  }

  void _autoPrintReceipt() async {
    final kiosk = context.read<CustomerKioskProvider>();
    final orderId = kiosk.lastOrderId;
    if (orderId == null || orderId.isEmpty) return;

    // Suppress interactive OS / browser print dialog popups when running on kiosk without silent printer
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
    _checkController.dispose();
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

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        backgroundColor: const Color(0xFF1E1E1E), // Deep QSR Charcoal
        body: SafeArea(
          child: Listener(
          onPointerDown: (_) => setState(() => _countdown = 15),
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: FadeTransition(
                  opacity: _fadeAnim,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // ── Icon Animation ──
                      ScaleTransition(
                        scale: _checkAnim,
                        child: Container(
                          width: 110,
                          height: 110,
                          decoration: BoxDecoration(
                            color: isPaidHere
                                ? const Color(0xFF16A34A)
                                : const Color(0xFFFFBC0D),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: (isPaidHere
                                        ? const Color(0xFF16A34A)
                                        : const Color(0xFFFFBC0D))
                                    .withValues(alpha: 0.5),
                                blurRadius: 36,
                                spreadRadius: 6,
                              ),
                            ],
                          ),
                          child: Center(
                            child: Icon(
                              isPaidHere
                                  ? Icons.check_rounded
                                  : Icons.point_of_sale_rounded,
                              color: isPaidHere
                                  ? Colors.white
                                  : const Color(0xFF121212),
                              size: 56,
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 28),

                      // ── Title & Instructions ──
                      Text(
                        isPaidHere
                            ? (isAr ? 'تم تأكيد ودفع الطلب بنجاح!' : 'Order Confirmed & Paid!')
                            : (isAr ? 'يرجى الدفع عند الكاونتر' : 'Please Pay at the Front Counter'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        isPaidHere
                            ? (isAr
                                ? 'طلبك يُحضر الآن في المطبخ. تفضل بأخذ إيصالك وانتظر رقمك على شاشة الاستلام.'
                                : 'Your order is being freshly prepared. Please take your receipt and watch the pickup screen.')
                            : (isAr
                                ? 'يرجى إبراز التذكرة أو الرمز للكاشير لإتمام الدفع وسيبدأ المطبخ بتحضير وجبتك.'
                                : 'Please present this ticket or barcode to the cashier to pay. Food prep starts immediately after payment.'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.75),
                          fontSize: 16,
                          height: 1.4,
                        ),
                      ),

                      const SizedBox(height: 32),

                      // ── McDonald's Giant Order Ticket Card ──
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(28),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(28),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.3),
                              blurRadius: 30,
                              offset: const Offset(0, 10),
                            ),
                          ],
                        ),
                        child: Column(
                          children: [
                            Text(
                              isAr ? 'رقم طلبك' : 'YOUR ORDER NUMBER',
                              style: const TextStyle(
                                color: Color(0xFF6B7280),
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.5,
                              ),
                            ),
                            const SizedBox(height: 8),

                            // Giant 3-digit order token
                            StreamBuilder<String?>(
                              stream: CustomerKioskService.instance
                                  .watchOrderNumber(orderId),
                              builder: (context, snap) {
                                final token = snap.hasData && snap.data != null
                                    ? OrderNumberHelper.formatKioskToken(snap.data)
                                    : '#...';
                                final rawNum = snap.data;

                                return Column(
                                  children: [
                                    Text(
                                      token,
                                      style: const TextStyle(
                                        color: Color(0xFFDA291C), // McDonald's Red
                                        fontSize: 64,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: -1,
                                      ),
                                    ),
                                    if (rawNum != null && rawNum.length > 3)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(
                                          'Ref: #$rawNum',
                                          style: const TextStyle(
                                            color: Color(0xFF9CA3AF),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.5,
                                          ),
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),

                            const SizedBox(height: 16),
                            const Divider(height: 1, color: Color(0xFFE5E7EB)),
                            const SizedBox(height: 16),

                            // Dining Mode + Payment Status
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      kiosk.orderType == KioskOrderType.dineIn
                                          ? Icons.restaurant_rounded
                                          : Icons.shopping_bag_rounded,
                                      size: 18,
                                      color: const Color(0xFF374151),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      kiosk.orderType == KioskOrderType.dineIn
                                          ? (isAr ? 'تناول بالمطعم' : 'Eat In')
                                          : (isAr ? 'طلب سفري' : 'Take Out'),
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF374151),
                                      ),
                                    ),
                                  ],
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: isPaidHere
                                        ? const Color(0xFFDCFCE7)
                                        : const Color(0xFFFEF3C7),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    isPaidHere
                                        ? (isAr ? 'مدفوع بالبطاقة' : 'PAID AT KIOSK')
                                        : (isAr ? 'في انتظار الدفع' : 'PAY AT COUNTER'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                      color: isPaidHere
                                          ? const Color(0xFF166534)
                                          : const Color(0xFF92400E),
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            const SizedBox(height: 20),

                            // Real scannable QR Code for cashier / collection
                            if (orderId.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: const Color(0xFFE5E7EB),
                                  ),
                                ),
                                child: QrImageView(
                                  data: orderId,
                                  version: QrVersions.auto,
                                  size: 132,
                                  gapless: false,
                                ),
                              ),
                            const SizedBox(height: 6),
                            if (orderId.isNotEmpty)
                              Text(
                                orderId,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Color(0xFF9CA3AF),
                                  letterSpacing: 1.2,
                                ),
                              ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 28),

                      // ── Receipt Printer Indicator ──
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (_isPrinting)
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFFFFBC0D),
                              ),
                            )
                          else
                            const Icon(Icons.print_rounded,
                                color: Color(0xFFFFBC0D), size: 20),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              _isPrinting
                                  ? (isAr ? 'جاري طباعة الإيصال...' : 'Printing receipt...')
                                  : (isAr
                                      ? 'يرجى استلام الإيصال المطبوع أو تصوير رمز QR'
                                      : 'Take your printed receipt or show this QR code'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (!_isPrinting) ...[
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: isAr ? 'إعادة الطباعة' : 'Reprint receipt',
                              icon: const Icon(Icons.replay_rounded,
                                  color: Color(0xFFFFBC0D), size: 18),
                              onPressed: _autoPrintReceipt,
                            ),
                          ],
                        ],
                      ),

                      const SizedBox(height: 36),

                      // ── Finish & Auto-Return CTA ──
                      SizedBox(
                        width: double.infinity,
                        height: 60,
                        child: ElevatedButton(
                          onPressed: widget.onDone,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFFBC0D), // Gold
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                            ),
                          ),
                          child: Text(
                            isAr
                                ? 'تم ($_countdownث) • طلب جديد'
                                : 'DONE (${_countdown}s) • START NEW ORDER',
                            style: const TextStyle(
                              color: Color(0xFF121212),
                              fontSize: 16,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1,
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
  }
}
