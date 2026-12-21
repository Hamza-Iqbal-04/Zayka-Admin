// lib/Screens/kiosk/kiosk_cart_screen.dart
// McDonald's standard cart review screen:
// Modifiers & combos nested under items, dining type review with table tent input,
// and Proceed to Payment button launching KioskPaymentDialog.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import 'kiosk_payment_dialog.dart';
import 'kiosk_table_picker_sheet.dart';

class KioskCartScreen extends StatefulWidget {
  final KioskSettings settings;
  const KioskCartScreen({super.key, required this.settings});

  @override
  State<KioskCartScreen> createState() => _KioskCartScreenState();
}

class _KioskCartScreenState extends State<KioskCartScreen> {
  final TextEditingController _tableController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final currentTable = context.read<CustomerKioskProvider>().tableNumber;
    if (currentTable != null) {
      _tableController.text = currentTable;
    }
  }

  @override
  void dispose() {
    _tableController.dispose();
    super.dispose();
  }

  Future<void> _openTablePicker() async {
    final kiosk = context.read<CustomerKioskProvider>();
    final picked = await KioskTablePickerSheet.show(
      context,
      branchId: kiosk.activeBranchId,
      isArabic: kiosk.isArabic,
      selectedTableId: kiosk.selectedTableId,
    );
    if (picked == null || !mounted) return;
    kiosk.setSelectedTable(
      tableId: picked.id,
      tableNumber: picked.number,
      tableName: picked.name,
    );
    setState(() {
      _tableController.text = picked.name;
    });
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
                backgroundColor: const Color(0xFFDC2626),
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
      _tableController.clear();
    }
  }

  Future<void> _proceedToPayment(BuildContext context) async {
    final kiosk = context.read<CustomerKioskProvider>();
    if (kiosk.isEmpty) return;

    final isDineIn = kiosk.orderType == KioskOrderType.dineIn;
    final hasRealTable = (kiosk.selectedTableId?.isNotEmpty ?? false);
    if (isDineIn && widget.settings.requireTableNumberForDineIn && !hasRealTable) {
      final isAr = kiosk.isArabic;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFFDC2626),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          content: Row(
            children: [
              const Icon(Icons.error_outline_rounded, color: Colors.white, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isAr
                      ? 'يرجى اختيار طاولة متاحة للمتابعة'
                      : 'Please choose an available table to continue with Dine In.',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
      );
      await _openTablePicker();
      return;
    }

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
        backgroundColor: const Color(0xFFF4F4F6),
        body: SafeArea(
          child: Column(
            children: [
              // ── Top Bar ──
              _buildTopBar(kiosk, isAr),

              // ── Body (stacks vertically on portrait 10" tablets < 760px) ──
              Expanded(
                child: kiosk.isEmpty
                    ? _buildEmptyState(kiosk, isAr)
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final isPortraitNarrow = constraints.maxWidth < 760;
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
    return Container(
      height: 76,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 24),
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
                  color: Color(0xFFDC2626), size: 20),
              label: Text(
                isAr ? 'تفريغ السلة' : 'Clear All',
                style: const TextStyle(
                  color: Color(0xFFDC2626),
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
              color: const Color(0xFFFFBC0D).withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: const Center(
              child: Icon(Icons.shopping_basket_outlined,
                  size: 60, color: Color(0xFFD97706)),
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
              backgroundColor: const Color(0xFFFFBC0D),
              padding:
                  const EdgeInsets.symmetric(horizontal: 36, vertical: 18),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: Text(
              isAr ? 'تصفح القائمة' : 'BROWSE MENU',
              style: const TextStyle(
                color: Color(0xFF121212),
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
    final isDineIn = kiosk.orderType == KioskOrderType.dineIn;
    final selectedTableLabel = kiosk.selectedTableName?.isNotEmpty == true
        ? kiosk.selectedTableName!
        : (kiosk.tableNumber?.isNotEmpty == true
            ? 'Table ${kiosk.tableNumber}'
            : '');
    if (_tableController.text != selectedTableLabel) {
      _tableController.text = selectedTableLabel;
    }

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
          // Dining Mode Card
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0xFFE5E7EB)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      isAr ? 'طريقة الاستلام' : 'Dining Option',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF6B7280),
                        letterSpacing: 0.5,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => kiosk.goToPage(KioskPage.diningOption),
                      child: Text(
                        isAr ? 'تغيير' : 'Change',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFDC2626),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Icon(
                      isDineIn
                          ? Icons.restaurant_rounded
                          : Icons.shopping_bag_rounded,
                      color: isDineIn
                          ? const Color(0xFFDA291C)
                          : const Color(0xFFD97706),
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      isDineIn
                          ? (isAr ? 'تناول بالمطعم' : 'Eat In (Dine In)')
                          : (isAr ? 'طلب سفري' : 'Take Out (To Go)'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF111827),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Live Table Selection (if Dine In)
          if (isDineIn) ...[
            const SizedBox(height: 16),
            InkWell(
              onTap: _openTablePicker,
              borderRadius: BorderRadius.circular(16),
              child: IgnorePointer(
                child: TextField(
                  controller: _tableController,
                  readOnly: true,
                  decoration: InputDecoration(
                    labelText: isAr ? 'اختر الطاولة' : 'Selected Table',
                    hintText: isAr
                        ? 'اضغط لاختيار طاولة متاحة'
                        : 'Tap to choose an available table',
                    prefixIcon: const Icon(Icons.table_restaurant_rounded),
                    suffixIcon: const Icon(Icons.grid_view_rounded,
                        color: Color(0xFF16A34A)),
                    filled: true,
                    fillColor: const Color(0xFFF9FAFB),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                  ),
                ),
              ),
            ),
          ],

          const SizedBox(height: 20),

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
                  color: Color(0xFFDA291C),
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
                backgroundColor: const Color(0xFFFFBC0D), // Gold
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                elevation: 0,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.payment_rounded,
                      color: Color(0xFF121212), size: 24),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      isAr ? 'المتابعة للدفع' : 'CHECKOUT & PAY',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFF121212),
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.8,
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
                      color: const Color(0xFFFEF3C7),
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
                      color: Color(0xFFDC2626),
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

                // Price & Stepper (wraps cleanly on narrow portrait screens)
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    Text(
                      '$currency ${item.subtotal.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFFDA291C),
                      ),
                    ),
                    Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFFF3F4F6),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.remove_rounded, size: 18),
                            onPressed: () =>
                                onQtyChange(item.quantity - 1),
                          ),
                          Text(
                            '${item.quantity}',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.add_rounded, size: 18),
                            onPressed: () =>
                                onQtyChange(item.quantity + 1),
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
