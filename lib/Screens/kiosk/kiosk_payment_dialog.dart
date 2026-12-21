// lib/Screens/kiosk/kiosk_payment_dialog.dart
// McDonald's standard checkout payment modal:
// 1. "Pay Here" (Card / Apple Pay / Google Pay / Contactless Terminal)
// 2. "Pay at Counter" (Cashier tender with ticket barcode)

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';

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

class _KioskPaymentDialogState extends State<KioskPaymentDialog>
    with SingleTickerProviderStateMixin {
  bool _isProcessing = false;
  bool _isPayHereSelected = false;
  KioskGatewayStatus _terminalStatus = KioskGatewayStatus.idle;
  String? _terminalError;
  Timer? _terminalTimer;

  late final AnimationController _pulseController;
  late final Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);

    _pulseAnim = Tween<double>(begin: 0.95, end: 1.08).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _terminalTimer?.cancel();
    _pulseController.dispose();
    super.dispose();
  }

  // ── "Pay at Counter" flow ──────────────────────────────────────────────────

  Future<void> _handlePayAtCounter() async {
    final kiosk = context.read<CustomerKioskProvider>();
    final opId = kiosk.ensureDraftOperationId(kiosk.activeBranchId);
    setState(() {
      _isProcessing = true;
      _terminalError = null;
    });

    try {
      final orderId = await CustomerKioskService.instance.submitKioskOrder(
        branchId: kiosk.activeBranchId,
        cartItems: List.from(kiosk.cartItems),
        orderType: kiosk.orderType,
        tableId: kiosk.selectedTableId,
        tableNumber: kiosk.tableNumber,
        tableName: kiosk.selectedTableName,
        operationId: opId,
        customerName: kiosk.customerName,
        customerPhone: kiosk.customerPhone,
        settings: widget.settings,
        isBranchOpen: kiosk.isBranchOpen,
        paymentChoice: KioskPaymentChoice.counter,
      );

      if (!mounted) return;
      kiosk.setPaymentChoice(KioskPaymentChoice.counter);
      kiosk.onOrderPlaced(orderId);
      Navigator.of(context).pop(true);
    } catch (e) {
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
      final opId = kiosk.ensureDraftOperationId(kiosk.activeBranchId);
      final orderId = await CustomerKioskService.instance.submitKioskOrder(
        branchId: kiosk.activeBranchId,
        cartItems: List.from(kiosk.cartItems),
        orderType: kiosk.orderType,
        tableId: kiosk.selectedTableId,
        tableNumber: kiosk.tableNumber,
        tableName: kiosk.selectedTableName,
        operationId: opId,
        customerName: kiosk.customerName,
        customerPhone: kiosk.customerPhone,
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
      kiosk.onOrderPlaced(orderId);
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      if (draftId != null && draftId.isNotEmpty) {
        CustomerKioskService.instance.updatePaymentDraft(
          draftId: draftId,
          status: 'error',
          error: e.toString(),
        );
      }
      setState(() {
        _isProcessing = false;
        _terminalStatus = KioskGatewayStatus.error;
        _terminalError = e.toString().replaceAll('Exception:', '').trim();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final currency = widget.settings.currency;
    final total = kiosk.total;

    return Directionality(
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
    );
  }

  // ── Step 1: Selection View (Pay Here vs Pay at Counter) ─────────────────────

  Widget _buildPaymentSelectionView(bool isAr, String currency, double total) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Modal Header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          decoration: const BoxDecoration(
            color: Color(0xFF1E1E1E), // Dark Charcoal
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isAr ? 'اختر طريقة الدفع' : 'Choose How to Pay',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      isAr
                          ? 'المبلغ المطلوب: $currency ${total.toStringAsFixed(2)}'
                          : 'Amount to pay: $currency ${total.toStringAsFixed(2)}',
                      style: const TextStyle(
                        color: Color(0xFFF59E0B),
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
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
              ],
            ),
          ),

        // Payment Options (strictly honor settings flags; Pay at Counter by default)
        Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              if (widget.settings.enablePayHere) ...[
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
              if (widget.settings.enablePayAtCounter || !widget.settings.enablePayHere)
                _PaymentChoiceCard(
                  icon: Icons.point_of_sale_rounded,
                  iconColor: const Color(0xFFDC2626),
                  title: isAr ? 'ادفع عند الكاونتر أو للنادل' : 'Pay at Counter / Waiter',
                  subtitle: isAr
                      ? 'أرسل طلبك الآن وادفع نقداً أو بالبطاقة عند الكاونتر أو للنادل'
                      : 'Place your order now and pay cash or card at the counter or with your waiter',
                  badgeText: isAr ? 'كاش / بطاقة' : 'CASH / CARD',
                  badgeColor: const Color(0xFF1E1E1E),
                  accentColor: const Color(0xFFDC2626),
                  isLoading: _isProcessing && !_isPayHereSelected,
                  acceptedLogos: const ['CASH', 'CARD', 'POS'],
                  onTap: _isProcessing ? null : _handlePayAtCounter,
                ),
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
              const Icon(Icons.lock_rounded, size: 16, color: Color(0xFF6B7280)),
              const SizedBox(width: 8),
              Text(
                isAr
                    ? 'معاملات آمنة ومشفرة بالكامل بمعايير بنكية'
                    : '100% Secure & Encrypted Bank-Grade Checkout',
                style: const TextStyle(
                  color: Color(0xFF6B7280),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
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
      statusColor = const Color(0xFFFFBC0D);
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
                  color: const Color(0xFFFFBC0D),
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
              // Contactless animated circle
              ScaleTransition(
                scale: _pulseAnim,
                child: Container(
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                    border: Border.all(color: statusColor, width: 3),
                  ),
                  child: Center(
                    child: Icon(statusIcon, size: 64, color: statusColor),
                  ),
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
                          backgroundColor: const Color(0xFFFFBC0D),
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: Text(
                          isAr ? 'إعادة المحاولة' : 'Try Again',
                          style: const TextStyle(
                            color: Color(0xFF121212),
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
