// lib/Screens/kiosk/kiosk_confirmation_screen.dart
// Order success screen with animated checkmark, order number, and auto-return countdown.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import 'package:provider/provider.dart';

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
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted) _fadeController.forward();
    });

    _startCountdown();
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

  void _orderMore(BuildContext context) {
    _countdownTimer?.cancel();
    context.read<CustomerKioskProvider>().goToPage(KioskPage.menu);
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final orderId = kiosk.lastOrderId ?? '';

    return Listener(
      onPointerDown: (_) => setState(() => _countdown = 15),
      child: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          color: Color(0xFFF9FAFB),
        ),
        child: Directionality(
          textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: FadeTransition(
                opacity: _fadeAnim,
                child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // ── Animated check ──
                  ScaleTransition(
                    scale: _checkAnim,
                    child: Container(
                      width: 120,
                      height: 120,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF1B5E20), Color(0xFF43A047)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF43A047).withValues(alpha: 0.5),
                            blurRadius: 40,
                            spreadRadius: 8,
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.check_rounded,
                        color: Colors.white,
                        size: 64,
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),

                  // ── Success title ──
                  Text(
                    isAr ? 'تم تأكيد طلبك!' : 'Order Placed!',
                    style: const TextStyle(
                      color: Color(0xFF111827),
                      fontSize: 36,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 12),

                  Text(
                    isAr
                        ? 'تمت معالجة طلبك بنجاح'
                        : 'Your order is being prepared',
                    style: const TextStyle(
                      color: Color(0xFF4B5563),
                      fontSize: 18,
                    ),
                  ),
                  const SizedBox(height: 36),

                  // ── Order number card ──
                  Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: const Color(0xFFE5E7EB)),
                    ),
                    child: Column(
                      children: [
                        Text(
                          isAr ? 'رقم طلبك' : 'Your Order Number',
                          style: const TextStyle(
                            color: Color(0xFF4B5563),
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 10),
                        // Stream the order number from Firestore
                        StreamBuilder<String?>(
                          stream: CustomerKioskService.instance
                              .watchOrderNumber(orderId),
                          builder: (context, snap) {
                            final orderNum = snap.data;
                            return Text(
                              orderNum != null
                                  ? '#$orderNum'
                                  : '...',
                              style: const TextStyle(
                                color: Color(0xFF4F8EF7),
                                fontSize: 52,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 2,
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // ── Pay at counter ──
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF3E0),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: const Color(0xFFFF9800).withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.point_of_sale_rounded,
                            color: Color(0xFFFF9800), size: 22),
                        const SizedBox(width: 12),
                        Text(
                          isAr
                              ? 'يرجى الدفع عند الكاونتر'
                              : 'Please proceed to the counter to pay',
                          style: const TextStyle(
                            color: Color(0xFFFFB74D),
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 40),

                  // ── Action buttons ──
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // Order more
                      GestureDetector(
                        onTap: () => _orderMore(context),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 28, vertical: 14),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: const Color(0xFFE5E7EB)),
                          ),
                          child: Text(
                            isAr ? 'أضف المزيد' : 'Order More',
                            style: const TextStyle(
                              color: Color(0xFF111827),
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),

                      // Done / back to attract
                      GestureDetector(
                        onTap: widget.onDone,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 28, vertical: 14),
                          decoration: BoxDecoration(
                            color: const Color(0xFF4F8EF7),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            isAr ? 'تم' : 'Done',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),

                  // ── Countdown ──
                  Text(
                    isAr
                        ? 'سيتم العودة تلقائياً خلال $_countdown ثانية'
                        : 'Returning to home in $_countdown seconds...',
                    style: const TextStyle(
                      color: Color(0xFF9CA3AF),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
           ),
          ),
        ),
      ),
    );
  }
}
