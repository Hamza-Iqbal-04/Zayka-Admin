// lib/Screens/kiosk/kiosk_cart_screen.dart
// McDonald's standard cart review screen:
// Modifiers & combos nested under items, dining type review with table tent input,
// and Proceed to Payment button launching KioskPaymentDialog.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import '../../services/pos/pos_order_settings_service.dart';
import '../../utils/qatar_phone_validator.dart';
import 'kiosk_brand_theme.dart';
import 'kiosk_payment_dialog.dart';

class KioskCartScreen extends StatefulWidget {
  final KioskSettings settings;
  const KioskCartScreen({super.key, required this.settings});

  @override
  State<KioskCartScreen> createState() => _KioskCartScreenState();
}

class _KioskCartScreenState extends State<KioskCartScreen> {
  String _phoneDigits = '';
  String? _phoneError;

  void _onPosOrderSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    PosOrderSettingsService.instance.addListener(_onPosOrderSettingsChanged);
    final kiosk = context.read<CustomerKioskProvider>();
    _phoneDigits = QatarPhoneValidator.digitsOnly(kiosk.customerPhone);
    if (_phoneDigits.length > 8) {
      _phoneDigits = _phoneDigits.substring(0, 8);
    }
  }

  @override
  void dispose() {
    PosOrderSettingsService.instance.removeListener(_onPosOrderSettingsChanged);
    super.dispose();
  }

  Future<void> _openPagerPad() async {
    final kiosk = context.read<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final entered = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _KioskPagerPadSheet(
        initialValue: kiosk.tableNumber ?? '',
        isArabic: isAr,
      ),
    );
    if (entered == null || !mounted) return;
    final trimmed = entered.trim();
    kiosk.setTableNumber(trimmed.isEmpty ? null : trimmed);
  }

  Future<void> _openPhonePad() async {
    final kiosk = context.read<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final entered = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _KioskQatarPhonePadSheet(
        initialDigits: _phoneDigits,
        isArabic: isAr,
      ),
    );
    if (entered == null || !mounted) return;
    final clean = QatarPhoneValidator.digitsOnly(entered);
    final clipped = clean.length > 8 ? clean.substring(0, 8) : clean;
    setState(() {
      _phoneDigits = clipped;
      _phoneError = QatarPhoneValidator.isValidQatarMobile(clipped)
          ? null
          : (clipped.isEmpty
              ? (isAr
                  ? 'رقم الجوال القطري مطلوب للمتابعة'
                  : 'Qatar mobile number is required to continue.')
              : (isAr
                  ? 'أدخل رقم جوال قطري صحيح مكون من 8 أرقام (يبدأ بـ 3 أو 5 أو 6 أو 7)'
                  : 'Enter a valid 8-digit Qatar mobile (starts with 3, 5, 6, or 7).'));
    });
    kiosk.setCustomerPhone(
      QatarPhoneValidator.isValidQatarMobile(clipped)
          ? QatarPhoneValidator.formatInternational(clipped)
          : '',
    );
  }

  Future<void> _confirmClearCart(CustomerKioskProvider kiosk, bool isAr) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
        child: AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(isAr ? 'تفريغ السلة؟' : 'Clear your order?'),
          content: Text(
            isAr
                ? 'سيتم حذف جميع الأصناف من السلة.'
                : 'This will remove all items from your cart.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(isAr ? 'إلغاء' : 'Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFC82313),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(isAr ? 'تفريغ' : 'Clear All'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      kiosk.clearCart();
    }
  }

  Future<void> _proceedToPayment(BuildContext context) async {
    final kiosk = context.read<CustomerKioskProvider>();
    if (kiosk.isEmpty) return;

    final isAr = kiosk.isArabic;
    if (!QatarPhoneValidator.isValidQatarMobile(_phoneDigits)) {
      setState(() {
        _phoneError = _phoneDigits.isEmpty
            ? (isAr
                ? 'رقم الجوال القطري مطلوب للمتابعة'
                : 'Qatar mobile number is required to continue.')
            : (isAr
                ? 'أدخل رقم جوال قطري صحيح مكون من 8 أرقام (يبدأ بـ 3 أو 5 أو 6 أو 7)'
                : 'Enter a valid 8-digit Qatar mobile (starts with 3, 5, 6, or 7).');
      });
      await _openPhonePad();
      if (!QatarPhoneValidator.isValidQatarMobile(_phoneDigits)) {
        return;
      }
    }

    kiosk.setCustomerPhone(QatarPhoneValidator.formatInternational(_phoneDigits));
    if (!context.mounted) return;
    KioskPaymentDialog.show(context, widget.settings);
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final currency = widget.settings.currency;
    final items = kiosk.cartItems;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        backgroundColor: KioskBrandTheme.creamCanvas,
        body: SafeArea(
          child: Column(
            children: [
              // ── Top Bar ──
              _buildTopBar(kiosk, isAr),

              // ── Body (stacks cleanly on portrait tablets < 900px) ──
              Expanded(
                child: kiosk.isEmpty
                    ? _buildEmptyState(kiosk, isAr)
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final isPortraitNarrow = constraints.maxWidth < 900;
                          final itemList = ListView.separated(
                            padding: EdgeInsets.all(isPortraitNarrow ? 16 : 24),
                            itemCount: items.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 14),
                            itemBuilder: (context, index) {
                              return _CartItemRow(
                                item: items[index],
                                isAr: isAr,
                                currency: currency,
                                onQtyChange: (qty) => context
                                    .read<CustomerKioskProvider>()
                                    .updateQuantity(index, qty),
                                onRemove: () => context
                                    .read<CustomerKioskProvider>()
                                    .removeItem(index),
                              );
                            },
                          );

                          if (isPortraitNarrow) {
                            return Column(
                              children: [
                                Expanded(child: itemList),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight: constraints.maxHeight * 0.48,
                                  ),
                                  child: _buildOrderSummaryPanel(
                                    kiosk,
                                    isAr,
                                    currency,
                                    isStacked: true,
                                  ),
                                ),
                              ],
                            );
                          }

                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 6, child: itemList),
                              SizedBox(
                                width: constraints.maxWidth < 1100 ? 310 : 360,
                                child: _buildOrderSummaryPanel(
                                  kiosk,
                                  isAr,
                                  currency,
                                  isStacked: false,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Top Bar ──

  Widget _buildTopBar(CustomerKioskProvider kiosk, bool isAr) {
    final isPortrait = MediaQuery.sizeOf(context).width < 900;
    return Container(
      height: isPortrait ? 68 : 76,
      color: Colors.white,
      padding: EdgeInsets.symmetric(horizontal: isPortrait ? 14 : 24),
      child: Row(
        children: [
          Material(
            color: const Color(0xFFF3F4F6),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              onTap: () => kiosk.goToPage(KioskPage.menu),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    Icon(
                      isAr
                          ? Icons.arrow_forward_ios_rounded
                          : Icons.arrow_back_ios_new_rounded,
                      color: const Color(0xFF1E1E1E),
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      isAr ? 'العودة للقائمة' : 'Add More Food',
                      style: const TextStyle(
                        color: Color(0xFF1E1E1E),
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              isAr ? 'مراجعة طلبك' : 'Review Your Order',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF111827),
                fontSize: 22,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          if (!kiosk.isEmpty)
            TextButton.icon(
              onPressed: () => _confirmClearCart(kiosk, isAr),
              icon: const Icon(Icons.delete_outline_rounded,
                  color: Color(0xFFC82313), size: 20),
              label: Text(
                isAr ? 'تفريغ السلة' : 'Clear All',
                style: const TextStyle(
                  color: Color(0xFFC82313),
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Empty State ──

  Widget _buildEmptyState(CustomerKioskProvider kiosk, bool isAr) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: const Color(0xFFC82313).withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: const Center(
              child: Icon(Icons.shopping_basket_outlined,
                  size: 60, color: Color(0xFFC82313)),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            isAr ? 'سلة الطلب فارغة' : 'Your order is empty',
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w900,
              color: Color(0xFF111827),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            isAr
                ? 'تصفح قائمتنا اللذيذة واختر وجباتك المفضلة'
                : 'Browse our menu and add your favorite meals',
            style: const TextStyle(fontSize: 16, color: Color(0xFF6B7280)),
          ),
          const SizedBox(height: 32),
          ElevatedButton(
            onPressed: () => kiosk.goToPage(KioskPage.menu),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFC82313),
              foregroundColor: Colors.white,
              padding:
                  const EdgeInsets.symmetric(horizontal: 36, vertical: 18),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              elevation: 0,
            ),
            child: Text(
              isAr ? 'تصفح القائمة' : 'BROWSE MENU',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Order Summary & Dining Panel ──

  Widget _buildOrderSummaryPanel(
    CustomerKioskProvider kiosk,
    bool isAr,
    String currency, {
    bool isStacked = false,
  }) {

    return Container(
      margin: isStacked
          ? const EdgeInsets.fromLTRB(12, 0, 12, 12)
          : const EdgeInsetsDirectional.fromSTEB(0, 24, 24, 24),
      padding: EdgeInsets.all(isStacked ? 16 : 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: SingleChildScrollView(
        child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Required Qatar Mobile Number (+974 0000 0000)
          InkWell(
            onTap: _openPhonePad,
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              decoration: BoxDecoration(
                color: const Color(0xFFF9FAFB),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: _phoneError != null
                      ? const Color(0xFFC82313)
                      : (QatarPhoneValidator.isValidQatarMobile(_phoneDigits)
                          ? const Color(0xFF16A34A)
                          : const Color(0xFFE5E7EB)),
                  width: _phoneError != null ||
                          QatarPhoneValidator.isValidQatarMobile(_phoneDigits)
                      ? 1.6
                      : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.phone_rounded,
                          size: 16, color: Color(0xFF6B7280)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                isAr ? 'رقم الجوال' : 'Mobile Number',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF6B7280),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: QatarPhoneValidator.isValidQatarMobile(
                                        _phoneDigits)
                                    ? const Color(0xFFDCFCE7)
                                    : const Color(0xFFFEE2E2),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                QatarPhoneValidator.isValidQatarMobile(
                                        _phoneDigits)
                                    ? (isAr ? 'مؤكد' : 'VERIFIED')
                                    : (isAr ? 'إلزامي *' : 'REQUIRED *'),
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.4,
                                  color: QatarPhoneValidator.isValidQatarMobile(
                                          _phoneDigits)
                                      ? const Color(0xFF166534)
                                      : const Color(0xFFC82313),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (QatarPhoneValidator.isValidQatarMobile(_phoneDigits))
                        const Icon(Icons.check_circle_rounded,
                            size: 18, color: Color(0xFF16A34A)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF3F4F6),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFE5E7EB)),
                          ),
                          child: const Text(
                            '+974',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF111827),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _phoneDigits.isEmpty
                                ? '0000 0000'
                                : QatarPhoneValidator.formatLocal(_phoneDigits),
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.0,
                              color: _phoneDigits.isEmpty
                                  ? const Color(0xFF9CA3AF)
                                  : const Color(0xFF111827),
                            ),
                          ),
                        ),
                        const Icon(Icons.dialpad_rounded,
                            size: 20, color: Color(0xFF6B7280)),
                      ],
                    ),
                  ),
                  if (_phoneError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _phoneError!,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFFC82313),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 20),

          if (kiosk.orderType == KioskOrderType.dineIn &&
              PosOrderSettingsService.instance
                  .shouldShowPagerField(kiosk.activeBranchId)) ...[
            InkWell(
              onTap: _openPagerPad,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F9FF),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: const Color(0xFF0EA5E9).withValues(alpha: 0.4),
                    width: 1.5,
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.vibration_rounded,
                      size: 20,
                      color: Color(0xFF0284C7),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isAr
                                ? 'رقم الجهاز / رقم الطاولة (اختياري)'
                                : 'Buzzer / Table-Tent # (Optional)',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF0369A1),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            (kiosk.tableNumber ?? '').trim().isNotEmpty
                                ? '#${kiosk.tableNumber!.trim()}'
                                : (isAr
                                    ? 'اضغط للإدخال أو تخطَّ لاستخدام رقم الطلب'
                                    : 'Tap to enter, or skip to use Token #'),
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: (kiosk.tableNumber ?? '').trim().isNotEmpty
                                  ? const Color(0xFF0F172A)
                                  : const Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if ((kiosk.tableNumber ?? '').trim().isNotEmpty)
                      IconButton(
                        onPressed: () => kiosk.setTableNumber(null),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: Color(0xFF0284C7),
                        ),
                      )
                    else
                      const Icon(
                        Icons.dialpad_rounded,
                        size: 20,
                        color: Color(0xFF0284C7),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
          ],

          // Price Breakdown
          const Divider(height: 1, color: Color(0xFFE5E7EB)),
          const SizedBox(height: 16),

          _SummaryLine(
            label: isAr ? 'المجموع الفرعي' : 'Subtotal',
            value: '$currency ${kiosk.subtotal.toStringAsFixed(2)}',
          ),
          if (kiosk.taxAmount > 0) ...[
            const SizedBox(height: 8),
            _SummaryLine(
              label: isAr
                  ? 'الضريبة (${widget.settings.taxPercent.toStringAsFixed(0)}%)'
                  : 'VAT / Tax (${widget.settings.taxPercent.toStringAsFixed(0)}%)',
              value: '$currency ${kiosk.taxAmount.toStringAsFixed(2)}',
            ),
          ],

          const SizedBox(height: 16),
          const Divider(height: 1, color: Color(0xFFE5E7EB)),
          const SizedBox(height: 16),

          // Grand Total
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                isAr ? 'المجموع الكلي' : 'Total',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF111827),
                ),
              ),
              Text(
                '$currency ${kiosk.total.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFC82313),
                ),
              ),
            ],
          ),

          const SizedBox(height: 24),

          // Primary Checkout CTA
          SizedBox(
            height: 64,
            child: ElevatedButton(
              onPressed: () => _proceedToPayment(context),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFC82313),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                elevation: 0,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    widget.settings.enablePayHere
                        ? Icons.payment_rounded
                        : Icons.point_of_sale_rounded,
                    color: Colors.white,
                    size: 24,
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      widget.settings.enablePayHere
                          ? (isAr ? 'المتابعة للدفع' : 'CHECKOUT & PAY')
                          : (isAr
                              ? 'إرسال الطلب — الدفع عند الكاشير'
                              : 'CHECKOUT — PAY AT CASHIER'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }
}

class _SummaryLine extends StatelessWidget {
  final String label;
  final String value;
  const _SummaryLine({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: Color(0xFF6B7280),
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: Color(0xFF111827),
          ),
        ),
      ],
    );
  }
}

// ── Cart Item Row Component ──────────────────────────────────────────────────

class _CartItemRow extends StatelessWidget {
  final KioskCartItem item;
  final bool isAr;
  final String currency;
  final ValueChanged<int> onQtyChange;
  final VoidCallback onRemove;

  const _CartItemRow({
    required this.item,
    required this.isAr,
    required this.currency,
    required this.onQtyChange,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final displayName =
        isAr && item.nameAr.isNotEmpty ? item.nameAr : item.name;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Product Image
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              width: 84,
              height: 84,
              child: item.imageUrl != null && item.imageUrl!.isNotEmpty
                  ? KioskImageCacheManager.cachedImage(
                      url: item.imageUrl,
                      fit: BoxFit.cover,
                    )
                  : Container(
                      color: const Color(0xFFF3F4F6),
                      child: const Center(
                        child: Icon(Icons.fastfood_rounded,
                            color: Color(0xFF9CA3AF), size: 36),
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 18),

          // Details & Customization list
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        displayName,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF111827),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded,
                          color: Color(0xFF9CA3AF), size: 20),
                      onPressed: onRemove,
                    ),
                  ],
                ),

                // Combo Badge
                if (item.comboType != KioskComboMealType.none) ...[
                  const SizedBox(height: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFDF0EE),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      item.comboType == KioskComboMealType.mediumMeal
                          ? (isAr ? 'وجبة وسط' : 'Medium Meal')
                          : (isAr ? 'وجبة كبيرة' : 'Large Meal'),
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFB45309),
                      ),
                    ),
                  ),
                ],

                // Selected Drink / Side
                if (item.selectedDrink != null || item.selectedSide != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (item.selectedSide != null) '🍟 ${item.selectedSide}',
                      if (item.selectedDrink != null) '🥤 ${item.selectedDrink}',
                    ].join(' • '),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                ],

                // Removals
                if (item.removedIngredients.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'No: ${item.removedIngredients.join(', ')}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFC82313),
                    ),
                  ),
                ],

                // Addons (with quantity & line total)
                if (item.addons.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  ...item.addons.map((a) {
                    final addonTotal = a.price * a.count;
                    final qtyPrefix = a.count > 1 ? '${a.count}× ' : '';
                    return Text(
                      '+ $qtyPrefix${a.name} ($currency ${addonTotal.toStringAsFixed(2)})',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF6B7280),
                      ),
                    );
                  }),
                ],

                // Special kitchen notes
                if (item.notes.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    isAr ? 'ملاحظة: ${item.notes.trim()}' : 'Note: ${item.notes.trim()}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                // Price & Quantity Stepper (fixed compact Row, never stretches full width)
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        '$currency ${item.subtotal.toStringAsFixed(2)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: KioskBrandTheme.primaryRed,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      height: 44,
                      decoration: BoxDecoration(
                        color: KioskBrandTheme.surfaceMuted,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: KioskBrandTheme.borderSubtle),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.horizontal(
                              left: isAr
                                  ? Radius.zero
                                  : const Radius.circular(11),
                              right: isAr
                                  ? const Radius.circular(11)
                                  : Radius.zero,
                            ),
                            onTap: () => onQtyChange(item.quantity - 1),
                            child: const SizedBox(
                              width: 44,
                              height: 44,
                              child: Icon(
                                Icons.remove_rounded,
                                size: 22,
                                color: KioskBrandTheme.textPrimary,
                              ),
                            ),
                          ),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 32),
                            child: Center(
                              child: Text(
                                '${item.quantity}',
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w900,
                                  color: KioskBrandTheme.textPrimary,
                                ),
                              ),
                            ),
                          ),
                          InkWell(
                            borderRadius: BorderRadius.horizontal(
                              left: isAr
                                  ? const Radius.circular(11)
                                  : Radius.zero,
                              right: isAr
                                  ? Radius.zero
                                  : const Radius.circular(11),
                            ),
                            onTap: () => onQtyChange(item.quantity + 1),
                            child: const SizedBox(
                              width: 44,
                              height: 44,
                              child: Icon(
                                Icons.add_rounded,
                                size: 22,
                                color: KioskBrandTheme.primaryRed,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KioskQatarPhonePadSheet extends StatefulWidget {
  final String initialDigits;
  final bool isArabic;

  const _KioskQatarPhonePadSheet({
    required this.initialDigits,
    required this.isArabic,
  });

  @override
  State<_KioskQatarPhonePadSheet> createState() =>
      _KioskQatarPhonePadSheetState();
}

class _KioskQatarPhonePadSheetState extends State<_KioskQatarPhonePadSheet> {
  late String _digits;
  String? _error;

  @override
  void initState() {
    super.initState();
    _digits = QatarPhoneValidator.digitsOnly(widget.initialDigits);
    if (_digits.length > 8) _digits = _digits.substring(0, 8);
  }

  void _onDigit(String d) {
    if (_digits.length >= 8) return;
    setState(() {
      _digits += d;
      _error = null;
    });
  }

  void _onBackspace() {
    if (_digits.isEmpty) return;
    setState(() {
      _digits = _digits.substring(0, _digits.length - 1);
      _error = null;
    });
  }

  void _onClear() {
    setState(() {
      _digits = '';
      _error = null;
    });
  }

  void _submit() {
    if (!QatarPhoneValidator.isValidQatarMobile(_digits)) {
      setState(() {
        _error = widget.isArabic
            ? 'أدخل 8 أرقام تبدأ بـ 3 أو 5 أو 6 أو 7'
            : 'Enter 8 digits starting with 3, 5, 6, or 7';
      });
      return;
    }
    Navigator.of(context).pop(_digits);
  }

  @override
  Widget build(BuildContext context) {
    final isAr = widget.isArabic;
    final isValid = QatarPhoneValidator.isValidQatarMobile(_digits);
    final keys = const ['1', '2', '3', '4', '5', '6', '7', '8', '9', 'C', '0', '<'];

    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        isAr ? 'أدخل رقم الجوال القطري' : 'Enter Qatar Mobile Number',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF111827),
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF9FAFB),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _error != null
                            ? const Color(0xFFC82313)
                            : (isValid
                                ? const Color(0xFF16A34A)
                                : const Color(0xFFD1D5DB)),
                        width: 1.5,
                      ),
                    ),
                    child: Row(
                      children: [
                        const Text(
                          '+974',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            color: Color(0xFF111827),
                            fontFamily: 'Roboto',
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _digits.isEmpty
                                ? '0000 0000'
                                : QatarPhoneValidator.formatLocal(_digits),
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.5,
                              fontFamily: 'Roboto',
                              color: _digits.isEmpty
                                  ? const Color(0xFF9CA3AF)
                                  : const Color(0xFF111827),
                            ),
                          ),
                        ),
                        if (isValid)
                          const Icon(Icons.check_circle_rounded,
                              color: Color(0xFF16A34A), size: 24),
                      ],
                    ),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFC82313),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      childAspectRatio: 1.9,
                    ),
                    itemCount: keys.length,
                    itemBuilder: (_, idx) {
                      final key = keys[idx];
                      final isAction = key == 'C' || key == '<';
                      return Material(
                        color: isAction
                            ? const Color(0xFFF3F4F6)
                            : const Color(0xFFF9FAFB),
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () {
                            if (key == 'C') {
                              _onClear();
                            } else if (key == '<') {
                              _onBackspace();
                            } else {
                              _onDigit(key);
                            }
                          },
                          child: Center(
                            child: key == '<'
                                ? const Icon(Icons.backspace_outlined,
                                    color: Color(0xFF374151), size: 22)
                                : Text(
                                    key == 'C' ? (isAr ? 'مسح' : 'Clear') : key,
                                    style: TextStyle(
                                      inherit: false,
                                      fontFamily: 'Roboto',
                                      fontSize: key == 'C' ? 14 : 22,
                                      fontWeight: FontWeight.w800,
                                      color: key == 'C'
                                          ? const Color(0xFFC82313)
                                          : const Color(0xFF111827),
                                    ),
                                  ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isValid
                          ? KioskBrandTheme.primaryRed
                          : const Color(0xFFE5E7EB),
                      foregroundColor: isValid
                          ? Colors.white
                          : const Color(0xFF6B7280),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      isAr ? 'تأكيد الرقم' : 'CONFIRM NUMBER',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.6,
                      ),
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
}


// ── Optional Food-Court Buzzer / Table-Tent # Keypad Sheet ───────────────────

class _KioskPagerPadSheet extends StatefulWidget {
  final String initialValue;
  final bool isArabic;

  const _KioskPagerPadSheet({
    required this.initialValue,
    required this.isArabic,
  });

  @override
  State<_KioskPagerPadSheet> createState() => _KioskPagerPadSheetState();
}

class _KioskPagerPadSheetState extends State<_KioskPagerPadSheet> {
  late String _value;

  @override
  void initState() {
    super.initState();
    _value = widget.initialValue.trim();
    if (_value.length > 10) {
      _value = _value.substring(0, 10);
    }
  }

  void _tapKey(String digit) {
    if (_value.length >= 10) return;
    setState(() => _value += digit);
  }

  void _backspace() {
    if (_value.isEmpty) return;
    setState(() => _value = _value.substring(0, _value.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final isAr = widget.isArabic;
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: EdgeInsets.fromLTRB(
        24,
        16,
        24,
        24 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 44,
            height: 5,
            decoration: BoxDecoration(
              color: const Color(0xFFE5E7EB),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            isAr
                ? 'رقم الجهاز / رقم الطاولة (اختياري)'
                : 'Buzzer / Table-Tent # (Optional)',
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: Color(0xFF111827),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            isAr
                ? 'أدخل الرقم على جهاز التنبيه أو تخطَّ لاستخدام رقم الطلب.'
                : 'Enter the number on your buzzer or tent, or leave blank to use Token #.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13.5,
              color: Color(0xFF6B7280),
            ),
          ),
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 18),
            decoration: BoxDecoration(
              color: const Color(0xFFF0F9FF),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: const Color(0xFF0EA5E9).withValues(alpha: 0.4),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  _value.isEmpty ? '—' : '#$_value',
                  style: const TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          for (final row in const [
            ['1', '2', '3'],
            ['4', '5', '6'],
            ['7', '8', '9'],
            ['CLR', '0', 'DEL'],
          ]) ...[
            Row(
              children: row.map((key) {
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(5),
                    child: SizedBox(
                      height: 58,
                      child: ElevatedButton(
                        onPressed: () {
                          if (key == 'CLR') {
                            setState(() => _value = '');
                          } else if (key == 'DEL') {
                            _backspace();
                          } else {
                            _tapKey(key);
                          }
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: (key == 'CLR' || key == 'DEL')
                              ? const Color(0xFFF3F4F6)
                              : const Color(0xFFF9FAFB),
                          foregroundColor: const Color(0xFF111827),
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: const BorderSide(color: Color(0xFFE5E7EB)),
                          ),
                        ),
                        child: key == 'DEL'
                            ? const Icon(Icons.backspace_outlined, size: 22)
                            : Text(
                                key,
                                style: TextStyle(
                                  fontSize: key == 'CLR' ? 14 : 22,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(''),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(54),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: Text(
                    isAr ? 'تخطي' : 'Use Token #',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).pop(_value.trim()),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: KioskBrandTheme.primaryRed,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(54),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: Text(
                    isAr ? 'حفظ' : 'Done',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
