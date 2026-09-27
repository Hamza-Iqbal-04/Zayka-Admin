// lib/Screens/kiosk/kiosk_product_detail_sheet.dart
// Universal Restaurant Product Customization Sheet:
// Dynamically renders the restaurant's actual database dish variants & addons,
// dietary information, special kitchen cooking instructions, and quantity controls.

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
  final Map<int, int> _addonCounts = {};
  final Set<String> _removedIngredients = {};
  final TextEditingController _notesController = TextEditingController();

  KioskComboMealType _comboType = KioskComboMealType.none;
  String? _selectedDrink;
  String? _selectedSide;

  bool get isAr => widget.isAr;
  KioskMenuItem get item => widget.item;

  String get displayName =>
      isAr && item.nameAr.isNotEmpty ? item.nameAr : item.name;

  String get displayDesc => isAr && item.descriptionAr.isNotEmpty
      ? item.descriptionAr
      : item.description;

  double get comboPriceAddition {
    switch (_comboType) {
      case KioskComboMealType.mediumMeal:
        return item.mediumMealPriceAddition;
      case KioskComboMealType.largeMeal:
        return item.largeMealPriceAddition;
      case KioskComboMealType.none:
        return 0.0;
    }
  }

  double get addonTotal => _addonCounts.entries.fold(0.0, (acc, entry) {
        if (entry.value <= 0) return acc;
        final addon = item.addons[entry.key];
        final rawPrice = addon['price'] ?? addon['variantprice'] ?? addon['amount'];
        final price = (rawPrice is num)
            ? rawPrice.toDouble()
            : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
        return acc + (price * entry.value);
      });

  double get unitPrice => item.price + comboPriceAddition + addonTotal;
  double get total => unitPrice * _qty;

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  void _toggleRemoval(String ingredient) {
    setState(() {
      if (_removedIngredients.contains(ingredient)) {
        _removedIngredients.remove(ingredient);
      } else {
        _removedIngredients.add(ingredient);
      }
    });
  }

  void _incrementAddon(int index, int maxQty) {
    setState(() {
      final current = _addonCounts[index] ?? 0;
      if (current < maxQty) {
        _addonCounts[index] = current + 1;
      }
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
    final selectedAddons =
        _addonCounts.entries.where((e) => e.value > 0).map((entry) {
      final i = entry.key;
      final count = entry.value;
      final raw = item.addons[i];
      final addonName = isAr && (raw['name_ar']?.toString().isNotEmpty == true)
          ? raw['name_ar'].toString()
          : raw['name']?.toString() ?? 'Addon';
      final rawPrice = raw['price'] ?? raw['variantprice'] ?? raw['amount'];
      final price = rawPrice is num
          ? rawPrice.toDouble()
          : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);

      return PosAddon(
        name: addonName,
        price: price,
        count: count,
        id: raw['id']?.toString(),
        recipeId: raw['recipeId']?.toString(),
        ingredientId: raw['ingredientId']?.toString(),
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
      notes: _notesController.text.trim(),
      addons: selectedAddons,
      dishCost: item.dishCost,
      comboType: _comboType,
      comboPriceAddition: comboPriceAddition,
      selectedDrink: _selectedDrink,
      selectedSide: _selectedSide,
      removedIngredients: _removedIngredients.toList(),
    );

    context.read<CustomerKioskProvider>().addItem(cartItem);
    Navigator.of(context).pop();

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        backgroundColor: const Color(0xFF1E1E1E),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        content: Row(
          children: [
            const Icon(Icons.check_circle_rounded,
                color: Color(0xFFFFBC0D), size: 22),
            const SizedBox(width: 12),
            Text(
              isAr ? 'تمت الإضافة إلى طلبك!' : 'Added to your order!',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currency = widget.settings.currency;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        height: MediaQuery.of(context).size.height * 0.88,
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
        ),
        child: Column(
          children: [
            // ── Drag Handle ──
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 12),
                width: 48,
                height: 5,
                decoration: BoxDecoration(
                  color: const Color(0xFFE5E7EB),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            // ── Scrollable Customization Content ──
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(28, 16, 28, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Header with Image and Details
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Image
                        ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: SizedBox(
                            width: 130,
                            height: 130,
                            child: item.imageUrl != null &&
                                    item.imageUrl!.isNotEmpty
                                ? KioskImageCacheManager.cachedImage(
                                    url: item.imageUrl,
                                    fit: BoxFit.cover,
                                  )
                                : Container(
                                    color: const Color(0xFFF3F4F6),
                                    child: const Center(
                                      child: Icon(Icons.restaurant_rounded,
                                          size: 48, color: Color(0xFF9CA3AF)),
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 20),

                        // Title, Calories, Price, Dietary Badges
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                displayName,
                                style: const TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF111827),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  if (item.calories.isNotEmpty)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFEF3C7),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        '🔥 ${item.calories}',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w800,
                                          color: Color(0xFFB45309),
                                        ),
                                      ),
                                    ),
                                  if (item.isVegetarian) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFDCFCE7),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.eco_rounded,
                                              size: 13, color: Color(0xFF16A34A)),
                                          const SizedBox(width: 4),
                                          Text(
                                            isAr ? 'نباتي' : 'Veg',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              color: Color(0xFF15803D),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  if (item.isSpicy) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFEE2E2),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.whatshot_rounded,
                                              size: 13, color: Color(0xFFDC2626)),
                                          const SizedBox(width: 4),
                                          Text(
                                            isAr ? 'حار' : 'Spicy',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              color: Color(0xFFB91C1C),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '$currency ${item.price.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFFDA291C),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    if (displayDesc.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Text(
                        displayDesc,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Color(0xFF6B7280),
                          height: 1.4,
                        ),
                      ),
                    ],

                    const SizedBox(height: 24),
                    const Divider(height: 1, color: Color(0xFFE5E7EB)),
                    const SizedBox(height: 24),

                    // ── Make It A Meal Combo Options (if enabled for item) ──
                    _buildMealComboSection(context),

                    // ── Actual Database Dish Addons & Variants ──
                    if (item.addons.isNotEmpty) ...[
                      Row(
                        children: [
                          Container(
                            width: 4,
                            height: 20,
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFBC0D),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            isAr ? 'خيارات وإضافات' : 'ADD-ONS & EXTRAS',
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF111827),
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        isAr
                            ? 'اختر الإضافات المناسبة لوجبتك'
                            : 'Customize your dish with our authentic add-ons',
                        style: const TextStyle(
                            fontSize: 13, color: Color(0xFF6B7280)),
                      ),
                      const SizedBox(height: 16),
                      ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: item.addons.length,
                        separatorBuilder: (_, __) =>
                            const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final addon = item.addons[index];
                          final addonName = isAr &&
                                  (addon['name_ar']?.toString().isNotEmpty ==
                                      true)
                              ? addon['name_ar'].toString()
                              : addon['name']?.toString() ?? 'Addon';
                          final rawPrice = addon['price'] ??
                              addon['variantprice'] ??
                              addon['amount'];
                          final price = rawPrice is num
                              ? rawPrice.toDouble()
                              : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
                          final rawMax = addon['maxQuantity'] ??
                              addon['maxCount'] ??
                              addon['max'];
                          final maxQty = rawMax is num
                              ? rawMax.toInt()
                              : (int.tryParse(rawMax?.toString() ?? '') ?? 10);

                          final count = _addonCounts[index] ?? 0;
                          final isSelected = count > 0;

                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFFFFBC0D).withValues(alpha: 0.08)
                                  : const Color(0xFFF9FAFB),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFFFFBC0D)
                                    : const Color(0xFFE5E7EB),
                                width: isSelected ? 2 : 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        addonName,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: isSelected
                                              ? FontWeight.w900
                                              : FontWeight.w700,
                                          color: const Color(0xFF111827),
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        price > 0
                                            ? '+$currency ${price.toStringAsFixed(2)}'
                                            : (isAr ? 'مجاناً' : 'Free'),
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w800,
                                          color: isSelected
                                              ? const Color(0xFFD97706)
                                              : const Color(0xFF6B7280),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                // Stepper
                                Container(
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                        color: const Color(0xFFE5E7EB)),
                                  ),
                                  child: Row(
                                    children: [
                                      IconButton(
                                        icon: const Icon(Icons.remove_rounded,
                                            size: 20),
                                        color: const Color(0xFF374151),
                                        onPressed: count > 0
                                            ? () => _decrementAddon(index)
                                            : null,
                                      ),
                                      Container(
                                        constraints:
                                            const BoxConstraints(minWidth: 28),
                                        child: Text(
                                          '$count',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w900,
                                            color: isSelected
                                                ? const Color(0xFF111827)
                                                : const Color(0xFF9CA3AF),
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.add_rounded,
                                            size: 20),
                                        color: const Color(0xFF111827),
                                        onPressed: count < maxQty
                                            ? () => _incrementAddon(index, maxQty)
                                            : null,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 24),
                      const Divider(height: 1, color: Color(0xFFE5E7EB)),
                      const SizedBox(height: 24),
                    ],

                    // ── Ingredient Removals (if configured for dish) ──
                    if (item.removableIngredients.isNotEmpty) ...[
                      Text(
                        isAr ? 'استبعاد مكونات' : 'REMOVE INGREDIENTS',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF111827),
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        isAr
                            ? 'انقر على المكون لاستبعاده من الوجبة'
                            : 'Tap an ingredient to exclude it from your dish',
                        style: const TextStyle(
                            fontSize: 13, color: Color(0xFF6B7280)),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: item.removableIngredients.map((ing) {
                          final isRemoved = _removedIngredients.contains(ing);
                          return FilterChip(
                            label: Text(
                              isRemoved ? 'No $ing ✕' : ing,
                              style: TextStyle(
                                color: isRemoved
                                    ? Colors.white
                                    : const Color(0xFF374151),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            selected: isRemoved,
                            selectedColor: const Color(0xFFDA291C),
                            backgroundColor: const Color(0xFFF3F4F6),
                            checkmarkColor: Colors.white,
                            onSelected: (_) => _toggleRemoval(ing),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 24),
                      const Divider(height: 1, color: Color(0xFFE5E7EB)),
                      const SizedBox(height: 24),
                    ],

                    // ── Special Instructions / Kitchen Note ──
                    Row(
                      children: [
                        Container(
                          width: 4,
                          height: 20,
                          decoration: BoxDecoration(
                            color: const Color(0xFF2563EB),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          isAr ? 'ملاحظات خاصة للمطبخ' : 'SPECIAL INSTRUCTIONS',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: Color(0xFF111827),
                            letterSpacing: 0.8,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      isAr
                          ? 'أخبر الطهاة بأي رغبة خاصة بطهي وجبتك'
                          : 'Any allergies or cooking preferences for our kitchen team?',
                      style: const TextStyle(
                          fontSize: 13, color: Color(0xFF6B7280)),
                    ),
                    const SizedBox(height: 12),

                    // Quick chip templates
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        isAr ? 'قليل الحار' : 'Less Spicy',
                        isAr ? 'بدون بصل' : 'No Onions',
                        isAr ? 'الصلصة جانباً' : 'Sauce on side',
                        isAr ? 'مطبوخ جيداً' : 'Well cooked',
                        isAr ? 'بدون بهارات حارة' : 'Mild Seasoning',
                        isAr ? 'مناديل إضافية' : 'Extra Napkins',
                      ].map((chip) {
                        return ActionChip(
                          label: Text(chip),
                          labelStyle: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF374151),
                          ),
                          backgroundColor: const Color(0xFFF3F4F6),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: const BorderSide(color: Color(0xFFE5E7EB)),
                          ),
                          onPressed: () {
                            final current = _notesController.text.trim();
                            if (current.isEmpty) {
                              _notesController.text = chip;
                            } else if (!current.contains(chip)) {
                              _notesController.text = '$current, $chip';
                            }
                          },
                        );
                      }).toList(),
                    ),

                    const SizedBox(height: 12),

                    TextField(
                      controller: _notesController,
                      maxLines: 2,
                      decoration: InputDecoration(
                        hintText: isAr
                            ? 'اكتب ملاحظاتك هنا (مثال: بدون فلفل، صوص إضافي...)'
                            : 'e.g., Dressing on the side, extra crispy, allergy note...',
                        hintStyle: const TextStyle(
                            fontSize: 13, color: Color(0xFF9CA3AF)),
                        filled: true,
                        fillColor: const Color(0xFFF9FAFB),
                        contentPadding: const EdgeInsets.all(14),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide:
                              const BorderSide(color: Color(0xFFE5E7EB)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide:
                              const BorderSide(color: Color(0xFFE5E7EB)),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide:
                              const BorderSide(color: Color(0xFFFFBC0D), width: 2),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── Sticky Bottom Bar ──
            Container(
              padding: const EdgeInsets.fromLTRB(28, 16, 28, 24),
              decoration: const BoxDecoration(
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 16,
                    offset: Offset(0, -4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  // Quantity Stepper
                  Container(
                    height: 56,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3F4F6),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove_rounded, size: 22),
                          onPressed: _qty > 1
                              ? () => setState(() => _qty--)
                              : null,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            '$_qty',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF111827),
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add_rounded, size: 22),
                          onPressed: () => setState(() => _qty++),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(width: 16),

                  // Add to Order CTA
                  Expanded(
                    child: SizedBox(
                      height: 56,
                      child: ElevatedButton(
                        onPressed: () => _addToCart(context),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFFFBC0D), // Gold
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                          elevation: 0,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              isAr ? 'أضف للطلب' : 'ADD TO ORDER',
                              style: const TextStyle(
                                color: Color(0xFF121212),
                                fontSize: 16,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.8,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFF121212),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '$currency ${total.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMealComboSection(BuildContext context) {
    if (!item.comboAvailable) return const SizedBox.shrink();
    final currency = widget.settings.currency;

    const drinks = [
      'Coca-Cola',
      'Sprite',
      'Fanta',
      'Diet Coke',
      'Mineral Water',
      'Fresh Lemonade',
    ];

    const sides = [
      'French Fries',
      'Masala Fries',
      'Peri-Peri Wedges',
      'Coleslaw',
      'Side Salad',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 4,
              height: 20,
              decoration: BoxDecoration(
                color: const Color(0xFFDA291C),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              isAr ? 'اجعلها وجبة كاملة' : 'MAKE IT A MEAL',
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w900,
                color: Color(0xFF111827),
                letterSpacing: 0.8,
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFFCA5A5)),
              ),
              child: Text(
                isAr ? 'وفر أكثر' : 'BEST VALUE',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFDC2626),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          isAr
              ? 'اختر حجم الوجبة مع بطاطس ومشروب منعش'
              : 'Upgrade to a combo meal with hot crispy fries and a chilled drink',
          style: const TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
        ),
        const SizedBox(height: 16),

        // 3 Cards: None / Medium / Large
        Row(
          children: [
            _buildComboSizeCard(
              title: isAr ? 'ساندويتش' : 'Item Only',
              subtitle: isAr ? 'بدون وجبة' : 'A La Carte',
              priceText: isAr ? 'الأساسي' : 'Base',
              isSelected: _comboType == KioskComboMealType.none,
              icon: Icons.fastfood_rounded,
              onTap: () {
                setState(() {
                  _comboType = KioskComboMealType.none;
                  _selectedDrink = null;
                  _selectedSide = null;
                });
              },
            ),
            const SizedBox(width: 10),
            _buildComboSizeCard(
              title: isAr ? 'وجبة وسط' : 'Medium Meal',
              subtitle: isAr ? 'بطاطس + مشروب' : 'Fries & Drink',
              priceText: '+$currency ${item.mediumMealPriceAddition.toStringAsFixed(2)}',
              isSelected: _comboType == KioskComboMealType.mediumMeal,
              icon: Icons.lunch_dining_rounded,
              onTap: () {
                setState(() {
                  _comboType = KioskComboMealType.mediumMeal;
                  _selectedDrink ??= drinks.first;
                  _selectedSide ??= sides.first;
                });
              },
            ),
            const SizedBox(width: 10),
            _buildComboSizeCard(
              title: isAr ? 'وجبة كبيرة' : 'Large Meal',
              subtitle: isAr ? 'حجم كبير' : 'Large Meal',
              priceText: '+$currency ${item.largeMealPriceAddition.toStringAsFixed(2)}',
              isSelected: _comboType == KioskComboMealType.largeMeal,
              icon: Icons.local_fire_department_rounded,
              onTap: () {
                setState(() {
                  _comboType = KioskComboMealType.largeMeal;
                  _selectedDrink ??= drinks.first;
                  _selectedSide ??= sides.first;
                });
              },
            ),
          ],
        ),

        if (_comboType != KioskComboMealType.none) ...[
          const SizedBox(height: 20),
          // Drink Selection
          Text(
            isAr ? 'اختر المشروب:' : 'Select Your Drink:',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: Color(0xFF374151),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: drinks.map((drink) {
              final isSel = _selectedDrink == drink;
              return ChoiceChip(
                label: Text(drink),
                selected: isSel,
                selectedColor: const Color(0xFFFFBC0D),
                backgroundColor: const Color(0xFFF3F4F6),
                labelStyle: TextStyle(
                  color: isSel ? const Color(0xFF111827) : const Color(0xFF4B5563),
                  fontWeight: isSel ? FontWeight.w900 : FontWeight.w600,
                  fontSize: 13,
                ),
                onSelected: (_) {
                  setState(() => _selectedDrink = drink);
                },
              );
            }).toList(),
          ),

          const SizedBox(height: 16),
          // Side Selection
          Text(
            isAr ? 'اختر الطبق الجانبي:' : 'Select Your Side:',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: Color(0xFF374151),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: sides.map((side) {
              final isSel = _selectedSide == side;
              return ChoiceChip(
                label: Text(side),
                selected: isSel,
                selectedColor: const Color(0xFFFFBC0D),
                backgroundColor: const Color(0xFFF3F4F6),
                labelStyle: TextStyle(
                  color: isSel ? const Color(0xFF111827) : const Color(0xFF4B5563),
                  fontWeight: isSel ? FontWeight.w900 : FontWeight.w600,
                  fontSize: 13,
                ),
                onSelected: (_) {
                  setState(() => _selectedSide = side);
                },
              );
            }).toList(),
          ),
        ],

        const SizedBox(height: 24),
        const Divider(height: 1, color: Color(0xFFE5E7EB)),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _buildComboSizeCard({
    required String title,
    required String subtitle,
    required String priceText,
    required bool isSelected,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
          decoration: BoxDecoration(
            color: isSelected
                ? const Color(0xFFFFBC0D).withValues(alpha: 0.12)
                : const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isSelected ? const Color(0xFFFFBC0D) : const Color(0xFFE5E7EB),
              width: isSelected ? 2.5 : 1,
            ),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                size: 26,
                color: isSelected ? const Color(0xFFDA291C) : const Color(0xFF6B7280),
              ),
              const SizedBox(height: 8),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: isSelected ? FontWeight.w900 : FontWeight.w700,
                  color: const Color(0xFF111827),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  color: Color(0xFF6B7280),
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                priceText,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: isSelected ? const Color(0xFFDA291C) : const Color(0xFF374151),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
