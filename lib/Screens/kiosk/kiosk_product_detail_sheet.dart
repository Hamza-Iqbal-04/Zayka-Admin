// lib/Screens/kiosk/kiosk_product_detail_sheet.dart
// Product detail bottom sheet with addons, quantity stepper, notes, and add to cart.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import '../../services/pos/pos_models.dart';

class KioskProductDetailSheet extends StatefulWidget {
  final KioskMenuItem item;
  final KioskSettings settings;
  final bool isAr;

  const KioskProductDetailSheet({
    super.key,
    required this.item,
    required this.settings,
    required this.isAr,
  });

  @override
  State<KioskProductDetailSheet> createState() =>
      _KioskProductDetailSheetState();
}

class _KioskProductDetailSheetState extends State<KioskProductDetailSheet> {
  int _qty = 1;
  String _notes = '';
  final Map<int, int> _addonCounts = {};
  final TextEditingController _notesController = TextEditingController();

  bool get isAr => widget.isAr;
  KioskMenuItem get item => widget.item;

  String get displayName =>
      isAr && item.nameAr.isNotEmpty ? item.nameAr : item.name;

  String get displayDesc =>
      isAr && item.descriptionAr.isNotEmpty ? item.descriptionAr : item.description;

  double get addonTotal => _addonCounts.entries.fold(0.0, (acc, entry) {
        if (entry.value <= 0) return acc;
        final addon = item.addons[entry.key];
        final price = ((addon['price'] ?? addon['variantprice'] ?? addon['amount']) as num?)?.toDouble() ?? 0.0;
        return acc + (price * entry.value);
      });

  double get unitPrice => item.price + addonTotal;
  double get total => unitPrice * _qty;

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  void _incrementAddon(int index) {
    setState(() {
      _addonCounts[index] = (_addonCounts[index] ?? 0) + 1;
    });
  }

  void _decrementAddon(int index) {
    setState(() {
      final current = _addonCounts[index] ?? 0;
      if (current <= 1) {
        _addonCounts.remove(index);
      } else {
        _addonCounts[index] = current - 1;
      }
    });
  }

  void _addToCart(BuildContext context) {
    final selectedAddons = _addonCounts.entries.where((e) => e.value > 0).map((entry) {
      final i = entry.key;
      final count = entry.value;
      final raw = item.addons[i];
      final addonName = isAr && (raw['name_ar']?.toString().isNotEmpty == true)
          ? raw['name_ar'].toString()
          : raw['name']?.toString() ?? '';
      final rawPrice = raw['price'] ?? raw['variantprice'] ?? raw['amount'];
      final price = rawPrice is num
          ? rawPrice.toDouble()
          : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);

      final rawIngredients = raw['ingredients'];
      List<Map<String, dynamic>>? ingList;
      if (rawIngredients is Iterable) {
        ingList = rawIngredients
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      }

      return PosAddon(
        name: addonName,
        price: price,
        count: count,
        id: raw['id']?.toString(),
        recipeId: raw['recipeId']?.toString(),
        ingredientId: raw['ingredientId']?.toString(),
        ingredientQuantity: ((raw['ingredientQuantity'] ?? raw['quantity'] ?? raw['qty']) as num?)?.toDouble(),
        ingredientUnit: (raw['ingredientUnit'] ?? raw['unit'])?.toString(),
        ingredients: ingList,
      );
    }).toList();

    final cartItem = KioskCartItem(
      productId: item.id,
      name: item.name,
      nameAr: item.nameAr,
      price: item.price,
      imageUrl: item.imageUrl,
      categoryId: item.categoryId,
      categoryName: item.categoryName,
      quantity: _qty,
      notes: _notes.trim(),
      addons: selectedAddons,
      dishCost: item.dishCost,
    );

    context.read<CustomerKioskProvider>().addItem(cartItem);

    // Show brief success feedback then close
    Navigator.of(context).pop();

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.check_circle_rounded,
                color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Text(
              isAr ? 'تمت الإضافة إلى الطلب' : 'Added to your order!',
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w700),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF2E7D32),
        duration: const Duration(milliseconds: 1500),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currency = widget.settings.currency;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: DraggableScrollableSheet(
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        snap: true,
        builder: (context, scrollController) {
          return Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: Column(
              children: [
                // ── Drag handle ──
                const SizedBox(height: 12),
                Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE5E7EB),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 4),

                // ── Scrollable content ──
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    padding: EdgeInsets.zero,
                    children: [
                      // ── Hero image ──
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(28)),
                        child: KioskImageCacheManager.cachedImage(
                          url: item.imageUrl,
                          height: 240,
                          fit: BoxFit.cover,
                        ),
                      ),

                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: isAr
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: [
                            // ── Name ──
                            Text(
                              displayName,
                              textAlign: isAr ? TextAlign.right : TextAlign.left,
                              style: const TextStyle(
                                color: Color(0xFF111827),
                                fontSize: 24,
                                fontWeight: FontWeight.w900,
                              ),
                            ),

                            // ── Description ──
                            if (displayDesc.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(
                                displayDesc,
                                textAlign: isAr ? TextAlign.right : TextAlign.left,
                                style: const TextStyle(
                                  color: Color(0xFF4B5563),
                                  fontSize: 14,
                                  height: 1.4,
                                ),
                              ),
                            ],

                            const SizedBox(height: 20),

                            // ── Base price ──
                            Text(
                              '$currency ${item.price.toStringAsFixed(2)}',
                              style: const TextStyle(
                                color: Color(0xFF4F8EF7),
                                fontSize: 20,
                                fontWeight: FontWeight.w900,
                              ),
                            ),

                            // ── Addons ──
                            if (item.hasAddons) ...[
                              const SizedBox(height: 24),
                              Text(
                                isAr ? 'الإضافات والخيارات' : 'Variants & Add-ons',
                                style: const TextStyle(
                                  color: Color(0xFF111827),
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 12),
                              ...item.addons.asMap().entries.map((entry) {
                                final i = entry.key;
                                final addon = entry.value;
                                final addonName = isAr &&
                                        (addon['name_ar']?.toString().isNotEmpty == true)
                                    ? addon['name_ar'].toString()
                                    : addon['name']?.toString() ?? '';
                                final addonPrice =
                                    ((addon['price'] ?? addon['variantprice'] ?? addon['amount']) as num?)?.toDouble() ?? 0.0;
                                final count = _addonCounts[i] ?? 0;
                                final selected = count > 0;

                                return Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? const Color(0xFF4F8EF7).withValues(alpha: 0.12)
                                        : const Color(0xFFF9FAFB),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: selected
                                          ? const Color(0xFF4F8EF7)
                                          : const Color(0xFFE5E7EB),
                                      width: selected ? 1.8 : 1,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: isAr
                                              ? CrossAxisAlignment.end
                                              : CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              addonName,
                                              style: TextStyle(
                                                color: selected
                                                    ? const Color(0xFF1E40AF)
                                                    : const Color(0xFF111827),
                                                fontSize: 15,
                                                fontWeight: selected
                                                    ? FontWeight.w800
                                                    : FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '+$currency ${addonPrice.toStringAsFixed(2)} each',
                                              style: const TextStyle(
                                                color: Color(0xFF4F8EF7),
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      // Stepper
                                      Container(
                                        decoration: BoxDecoration(
                                          color: Colors.white,
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(
                                            color: selected
                                                ? const Color(0xFF4F8EF7)
                                                : const Color(0xFFE5E7EB),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            IconButton(
                                              icon: const Icon(Icons.remove, size: 16),
                                              constraints: const BoxConstraints(
                                                  minWidth: 32, minHeight: 32),
                                              padding: EdgeInsets.zero,
                                              onPressed: count > 0
                                                  ? () => _decrementAddon(i)
                                                  : null,
                                            ),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6),
                                              child: Text(
                                                '$count',
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w900,
                                                  color: selected
                                                      ? const Color(0xFF4F8EF7)
                                                      : Colors.grey,
                                                ),
                                              ),
                                            ),
                                            IconButton(
                                              icon: const Icon(Icons.add, size: 16),
                                              constraints: const BoxConstraints(
                                                  minWidth: 32, minHeight: 32),
                                              padding: EdgeInsets.zero,
                                              onPressed: () => _incrementAddon(i),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                            ],

                            // ── Special notes ──
                            const SizedBox(height: 20),
                            Text(
                              isAr ? 'ملاحظات خاصة' : 'Special Notes',
                              style: const TextStyle(
                                color: Color(0xFF111827),
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _notesController,
                              onChanged: (v) => setState(() => _notes = v),
                              maxLength: 140,
                              maxLines: 2,
                              textAlign: isAr ? TextAlign.right : TextAlign.left,
                              style: const TextStyle(
                                  color: Color(0xFF111827), fontSize: 14),
                              decoration: InputDecoration(
                                hintText: isAr
                                    ? 'مثال: بدون بصل'
                                    : 'e.g. No onions, extra sauce',
                                hintStyle: const TextStyle(
                                    color: Color(0xFF9CA3AF)),
                                filled: true,
                                fillColor: const Color(0xFFF9FAFB),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: const BorderSide(
                                      color: Color(0xFFE5E7EB)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: const BorderSide(
                                      color: Color(0xFFE5E7EB)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: const BorderSide(
                                      color: Color(0xFF4F8EF7), width: 1.5),
                                ),
                                counterStyle: const TextStyle(
                                    color: Color(0xFF9CA3AF)),
                              ),
                            ),

                            // ── Qty stepper ──
                            const SizedBox(height: 20),
                            Row(
                              children: [
                                Text(
                                  isAr ? 'الكمية' : 'Quantity',
                                  style: const TextStyle(
                                    color: Color(0xFF111827),
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const Spacer(),
                                _QtyStepper(
                                  qty: _qty,
                                  onMinus: () {
                                    if (_qty > 1) setState(() => _qty--);
                                  },
                                  onPlus: () {
                                    if (_qty < 99) setState(() => _qty++);
                                  },
                                ),
                              ],
                            ),

                            const SizedBox(height: 30),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                // ── Add to cart CTA ──
                Container(
                  color: Colors.white,
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: SizedBox(
                    width: double.infinity,
                    height: 58,
                    child: ElevatedButton(
                      onPressed: () => _addToCart(context),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        shadowColor: Colors.transparent,
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: Ink(
                        decoration: BoxDecoration(
                          color: const Color(0xFF4F8EF7),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Container(
                          alignment: Alignment.center,
                          child: Text(
                            isAr
                                ? 'أضف إلى الطلب — $currency ${total.toStringAsFixed(2)}'
                                : 'Add to Order — $currency ${total.toStringAsFixed(2)}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ── Quantity Stepper ──────────────────────────────────────────────────────────

class _QtyStepper extends StatelessWidget {
  final int qty;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  const _QtyStepper({
    required this.qty,
    required this.onMinus,
    required this.onPlus,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepButton(
            icon: Icons.remove_rounded,
            onTap: qty > 1 ? onMinus : null,
          ),
          Container(
            width: 48,
            alignment: Alignment.center,
            child: Text(
              '$qty',
              style: const TextStyle(
                color: Color(0xFF111827),
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          _StepButton(
            icon: Icons.add_rounded,
            onTap: qty < 99 ? onPlus : null,
            isPrimary: true,
          ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final bool isPrimary;

  const _StepButton({
    required this.icon,
    this.onTap,
    this.isPrimary = false,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: isPrimary && onTap != null
              ? const Color(0xFF4F8EF7).withValues(alpha: 0.15)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          icon,
          color: onTap == null
              ? const Color(0xFFD1D5DB)
              : isPrimary
                  ? const Color(0xFF4F8EF7)
                  : const Color(0xFF4B5563),
          size: 22,
        ),
      ),
    );
  }
}
