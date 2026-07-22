// lib/Screens/kiosk/kiosk_cart_screen.dart
// Cart review screen with order type selection, item qty control, and order submission.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';

class KioskCartScreen extends StatefulWidget {
  final KioskSettings settings;
  const KioskCartScreen({super.key, required this.settings});

  @override
  State<KioskCartScreen> createState() => _KioskCartScreenState();
}

class _KioskCartScreenState extends State<KioskCartScreen> {
  bool _isSubmitting = false;
  String? _errorMessage;

  Future<void> _placeOrder(BuildContext context) async {
    if (_isSubmitting) return;
    final kiosk = context.read<CustomerKioskProvider>();

    if (kiosk.isEmpty) {
      setState(() => _errorMessage = 'Your cart is empty.');
      return;
    }

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      final orderId = await CustomerKioskService.instance.submitKioskOrder(
        branchId: kiosk.activeBranchId,
        cartItems: List.from(kiosk.cartItems),
        orderType: kiosk.orderType,
        tableNumber: kiosk.tableNumber,
        customerName: kiosk.customerName,
        customerPhone: kiosk.customerPhone,
        settings: widget.settings,
        isBranchOpen: kiosk.isBranchOpen,
      );
      if (!mounted) return;
      kiosk.onOrderPlaced(orderId);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _errorMessage = e.toString().replaceAll('Exception:', '').trim();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final currency = widget.settings.currency;
    final items = kiosk.cartItems;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        color: const Color(0xFFF9FAFB),
        child: Column(
          children: [
            // ── Top bar ──
            _buildTopBar(kiosk, isAr),

            // ── Cart content ──
            Expanded(
              child: kiosk.isEmpty
                  ? _buildEmptyState(isAr)
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ── Item list ──
                        Expanded(
                          flex: 6,
                          child: ListView.separated(
                            padding: const EdgeInsets.all(20),
                            itemCount: items.length,
                            separatorBuilder: (_, __) =>
                                const Divider(color: Color(0xFFE5E7EB), height: 1),
                            itemBuilder: (context, index) {
                              return _CartItemRow(
                                item: items[index],
                                isAr: isAr,
                                currency: currency,
                                onQtyChange: (qty) =>
                                    context.read<CustomerKioskProvider>().updateQuantity(index, qty),
                                onRemove: () =>
                                    context.read<CustomerKioskProvider>().removeItem(index),
                              );
                            },
                          ),
                        ),

                        // ── Order summary panel ──
                        SizedBox(
                          width: 320,
                          child: _buildOrderSummary(kiosk, isAr, currency),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(CustomerKioskProvider kiosk, bool isAr) {
    return Container(
      height: 72,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => kiosk.goToPage(KioskPage.menu),
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: const Color(0xFFF3F4F6),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.arrow_back_ios_new_rounded,
                  color: Color(0xFF4B5563), size: 20),
            ),
          ),
          const SizedBox(width: 16),
          Text(
            isAr ? 'مراجعة الطلب' : 'Review Your Order',
            style: const TextStyle(
                color: Color(0xFF111827), fontSize: 22, fontWeight: FontWeight.w800),
          ),
          const Spacer(),
          // Language toggle
          GestureDetector(
            onTap: () => context.read<CustomerKioskProvider>().toggleLanguage(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF3F4F6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                isAr ? 'EN' : 'عر',
                style: const TextStyle(
                    color: Color(0xFF111827),
                    fontSize: 14,
                    fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(bool isAr) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.shopping_cart_outlined,
              size: 80, color: Color(0xFFD1D5DB)),
          const SizedBox(height: 20),
          Text(
            isAr ? 'سلتك فارغة' : 'Your cart is empty',
            style: const TextStyle(
                color: Color(0xFF6B7280), fontSize: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildOrderSummary(
      CustomerKioskProvider kiosk, bool isAr, String currency) {
    final subtotal = kiosk.subtotal;
    final total = kiosk.total;
    final allowDineIn = widget.settings.supportsDineIn;
    final allowTakeaway = widget.settings.supportsTakeaway;

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(
          left: BorderSide(color: Color(0xFFE5E7EB), width: 1),
        ),
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: isAr ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          // ── Order type ──
          Text(
            isAr ? 'نوع الطلب' : 'Order Type',
            style: const TextStyle(
                color: Color(0xFF111827), fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          if (allowTakeaway)
            _OrderTypeOption(
              label: isAr ? 'استلام من الكاونتر' : 'Takeaway',
              icon: Icons.takeout_dining_rounded,
              isSelected: kiosk.orderType == KioskOrderType.takeaway,
              onTap: () => context.read<CustomerKioskProvider>().setOrderType(KioskOrderType.takeaway),
            ),
          if (allowDineIn) ...[
            const SizedBox(height: 8),
            _OrderTypeOption(
              label: isAr ? 'تناول الطعام داخل المطعم' : 'Dine In',
              icon: Icons.restaurant_rounded,
              isSelected: kiosk.orderType == KioskOrderType.dineIn,
              onTap: () => context.read<CustomerKioskProvider>().setOrderType(KioskOrderType.dineIn),
            ),
          ],

          // ── Table number (if dine-in) ──
          if (kiosk.orderType == KioskOrderType.dineIn) ...[
            const SizedBox(height: 16),
            Text(
              isAr ? 'رقم الطاولة (اختياري)' : 'Table No. (optional)',
              style: const TextStyle(
                  color: Color(0xFF4B5563), fontSize: 13),
            ),
            const SizedBox(height: 8),
            _TableNumberField(
              isAr: isAr,
              initialValue: kiosk.tableNumber,
              onChanged: (v) => context.read<CustomerKioskProvider>().setTableNumber(v),
            ),
          ],

          const SizedBox(height: 16),
          Text(
            isAr ? 'الاسم' : 'Name',
            style: const TextStyle(
                color: Color(0xFF4B5563), fontSize: 13),
          ),
          const SizedBox(height: 8),
          _CustomerInfoField(
            isAr: isAr,
            initialValue: kiosk.customerName,
            hintText: isAr ? 'أدخل اسمك' : 'Enter your name',
            icon: Icons.person_rounded,
            onChanged: (v) => context.read<CustomerKioskProvider>().setCustomerName(v),
          ),
          const SizedBox(height: 12),
          Text(
            isAr ? 'رقم الهاتف' : 'Phone Number',
            style: const TextStyle(
                color: Color(0xFF4B5563), fontSize: 13),
          ),
          const SizedBox(height: 8),
          _CustomerInfoField(
            isAr: isAr,
            initialValue: kiosk.customerPhone,
            hintText: isAr ? 'أدخل رقم الهاتف' : 'Enter phone number',
            icon: Icons.phone_rounded,
            isPhone: true,
            onChanged: (v) => context.read<CustomerKioskProvider>().setCustomerPhone(v),
          ),

          const Spacer(),

          // ── Price breakdown ──
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                _PriceLine(
                  label: isAr ? 'المجموع الجزئي' : 'Subtotal',
                  value: '$currency ${subtotal.toStringAsFixed(2)}',
                ),
                if (total != subtotal) ...[
                  const SizedBox(height: 6),
                  _PriceLine(
                    label: isAr ? 'الضريبة' : 'Tax',
                    value: '$currency ${(total - subtotal).toStringAsFixed(2)}',
                  ),
                ],
                const SizedBox(height: 10),
                const Divider(color: Color(0xFFE5E7EB), height: 1),
                const SizedBox(height: 10),
                _PriceLine(
                  label: isAr ? 'المجموع الكلي' : 'Total',
                  value: '$currency ${total.toStringAsFixed(2)}',
                  isTotal: true,
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // ── Error ──
          if (_errorMessage != null) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFB71C1C).withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE53935)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded,
                      color: Color(0xFFEF9A9A), size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _errorMessage!,
                      style: const TextStyle(
                          color: Color(0xFFEF9A9A), fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // ── Place order CTA ──
          SizedBox(
            width: double.infinity,
            height: 56,
            child: _isSubmitting
                ? Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF4F8EF7),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2.5),
                      ),
                    ),
                  )
                : ElevatedButton(
                    onPressed: kiosk.isEmpty ? null : () => _placeOrder(context),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      disabledBackgroundColor: const Color(0xFFE5E7EB),
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                    ),
                    child: Ink(
                      decoration: BoxDecoration(
                        color: kiosk.isEmpty ? const Color(0xFFE5E7EB) : const Color(0xFF4F8EF7),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Container(
                        alignment: Alignment.center,
                        child: Text(
                          isAr ? 'تأكيد الطلب' : 'PLACE ORDER',
                          style: TextStyle(
                            color: kiosk.isEmpty
                                ? const Color(0xFF9CA3AF)
                                : Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),

          // ── Pay at counter note ──
          const SizedBox(height: 12),
          Center(
            child: Text(
              isAr ? '💳 الدفع عند الكاونتر' : '💳 Pay at the counter',
              style: const TextStyle(
                  color: Color(0xFF6B7280), fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Order Type Option ─────────────────────────────────────────────────────────

class _OrderTypeOption extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _OrderTypeOption({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected
              ? const Color(0xFF4F8EF7).withValues(alpha: 0.1)
              : const Color(0xFFF9FAFB),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? const Color(0xFF4F8EF7)
                : const Color(0xFFE5E7EB),
            width: 1.5,
          ),
        ),
        child: Row(
          children: [
            Icon(icon,
                color:
                    isSelected ? const Color(0xFF4F8EF7) : const Color(0xFF9CA3AF),
                size: 20),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? const Color(0xFF4F8EF7) : const Color(0xFF4B5563),
                fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500,
                fontSize: 14,
              ),
            ),
            const Spacer(),
            if (isSelected)
              const Icon(Icons.check_circle_rounded,
                  color: Color(0xFF4F8EF7), size: 18),
          ],
        ),
      ),
    );
  }
}

// ── Table Number Field ────────────────────────────────────────────────────────

class _TableNumberField extends StatefulWidget {
  final bool isAr;
  final String? initialValue;
  final ValueChanged<String> onChanged;

  const _TableNumberField({
    required this.isAr,
    this.initialValue,
    required this.onChanged,
  });

  @override
  State<_TableNumberField> createState() => _TableNumberFieldState();
}

class _TableNumberFieldState extends State<_TableNumberField> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialValue ?? '');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      onChanged: widget.onChanged,
      maxLength: 10,
      keyboardType: TextInputType.text,
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9a-zA-Z-]'))],
      textAlign: widget.isAr ? TextAlign.right : TextAlign.left,
      style: const TextStyle(color: Color(0xFF111827), fontSize: 15),
      decoration: InputDecoration(
        hintText: widget.isAr ? 'مثال: 5' : 'e.g. 5',
        hintStyle: const TextStyle(color: Color(0xFF9CA3AF)),
        prefixIcon:
            const Icon(Icons.table_restaurant_rounded, color: Color(0xFF4F8EF7), size: 20),
        filled: true,
        fillColor: const Color(0xFFF9FAFB),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide:
              const BorderSide(color: Color(0xFF4F8EF7), width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
    );
  }
}

// ── Customer Info Field ────────────────────────────────────────────────────────

class _CustomerInfoField extends StatefulWidget {
  final bool isAr;
  final String? initialValue;
  final String hintText;
  final IconData icon;
  final bool isPhone;
  final ValueChanged<String> onChanged;

  const _CustomerInfoField({
    required this.isAr,
    this.initialValue,
    required this.hintText,
    required this.icon,
    this.isPhone = false,
    required this.onChanged,
  });

  @override
  State<_CustomerInfoField> createState() => _CustomerInfoFieldState();
}

class _CustomerInfoFieldState extends State<_CustomerInfoField> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialValue ?? '');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      onChanged: widget.onChanged,
      maxLength: widget.isPhone ? 20 : 100,
      keyboardType: widget.isPhone ? TextInputType.phone : TextInputType.text,
      textAlign: widget.isAr ? TextAlign.right : TextAlign.left,
      style: const TextStyle(color: Color(0xFF111827), fontSize: 15),
      decoration: InputDecoration(
        hintText: widget.hintText,
        hintStyle: const TextStyle(color: Color(0xFF9CA3AF)),
        prefixIcon:
            Icon(widget.icon, color: const Color(0xFF4F8EF7), size: 20),
        filled: true,
        fillColor: const Color(0xFFF9FAFB),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
      ),
    );
  }
}

// ── Cart Item Row ─────────────────────────────────────────────────────────────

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
    final name = isAr && item.nameAr.isNotEmpty ? item.nameAr : item.name;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Image
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: KioskImageCacheManager.cachedImage(
              url: item.imageUrl,
              width: 70,
              height: 70,
              fit: BoxFit.cover,
            ),
          ),
          const SizedBox(width: 14),

          // Info
          Expanded(
            child: Column(
              crossAxisAlignment:
                  isAr ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Color(0xFF111827),
                      fontSize: 15,
                      fontWeight: FontWeight.w700),
                ),
                if (item.addons.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    item.addons.map((a) => a.name).join(', '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Color(0xFF6B7280),
                        fontSize: 12),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  '$currency ${item.subtotal.toStringAsFixed(2)}',
                  style: const TextStyle(
                      color: Color(0xFF4F8EF7),
                      fontSize: 15,
                      fontWeight: FontWeight.w800),
                ),
              ],
            ),
          ),

          const SizedBox(width: 14),

          // Qty + delete
          Column(
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _MiniStepButton(
                    icon: Icons.remove_rounded,
                    onTap: item.quantity > 1
                        ? () => onQtyChange(item.quantity - 1)
                        : null,
                  ),
                  Container(
                    width: 36,
                    alignment: Alignment.center,
                    child: Text(
                      '${item.quantity}',
                      style: const TextStyle(
                          color: Color(0xFF111827),
                          fontSize: 16,
                          fontWeight: FontWeight.w800),
                    ),
                  ),
                  _MiniStepButton(
                    icon: Icons.add_rounded,
                    onTap: item.quantity < 99
                        ? () => onQtyChange(item.quantity + 1)
                        : null,
                    isPrimary: true,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              GestureDetector(
                onTap: onRemove,
                child: Text(
                  isAr ? 'حذف' : 'Remove',
                  style: const TextStyle(
                      color: Color(0xFFEF5350), fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniStepButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final bool isPrimary;

  const _MiniStepButton({
    required this.icon,
    this.onTap,
    this.isPrimary = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: onTap == null
              ? const Color(0xFFF9FAFB)
              : isPrimary
                  ? const Color(0xFF4F8EF7).withValues(alpha: 0.15)
                  : const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: onTap == null
                ? const Color(0xFFE5E7EB)
                : isPrimary
                    ? const Color(0xFF4F8EF7).withValues(alpha: 0.4)
                    : const Color(0xFFE5E7EB),
          ),
        ),
        child: Icon(
          icon,
          size: 16,
          color: onTap == null
              ? const Color(0xFFD1D5DB)
              : isPrimary
                  ? const Color(0xFF4F8EF7)
                  : const Color(0xFF4B5563),
        ),
      ),
    );
  }
}

// ── Price Line ────────────────────────────────────────────────────────────────

class _PriceLine extends StatelessWidget {
  final String label;
  final String value;
  final bool isTotal;

  const _PriceLine({
    required this.label,
    required this.value,
    this.isTotal = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            color: isTotal ? const Color(0xFF111827) : const Color(0xFF4B5563),
            fontSize: isTotal ? 16 : 14,
            fontWeight: isTotal ? FontWeight.w800 : FontWeight.w400,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: isTotal ? const Color(0xFF4F8EF7) : const Color(0xFF111827),
            fontSize: isTotal ? 18 : 14,
            fontWeight: isTotal ? FontWeight.w900 : FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
