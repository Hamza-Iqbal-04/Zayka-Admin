// lib/Screens/kiosk/kiosk_product_detail_sheet.dart
// Industry-grade QSR Dish Customization Modal:
// - Tablet / Landscape / Desktop (>= 680px): clean centered dialog with sticky
//   header, scrollable options, and sticky Chowking Red footer (never overlaps
//   neighboring dishes or bottom cart bar).
// - Narrow phones (< 680px): safe bottom sheet with identical structure.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import '../../services/pos/pos_models.dart';
import 'kiosk_brand_theme.dart';

class KioskProductDetailSheet extends StatefulWidget {
  final KioskMenuItem item;
  final KioskSettings settings;
  final bool isAr;
  final bool asDialog;

  const KioskProductDetailSheet({
    super.key,
    required this.item,
    required this.settings,
    required this.isAr,
    this.asDialog = false,
  });

  /// Opens as a centered modal dialog on tablets/kiosks/desktops (>= 680px)
  /// or as a safe bottom sheet on compact phones.
  static Future<bool?> show(
    BuildContext context, {
    required KioskMenuItem item,
    required KioskSettings settings,
    required bool isAr,
  }) {
    final isWide = MediaQuery.sizeOf(context).width >= 680;
    if (isWide) {
      return showDialog<bool>(
        context: context,
        barrierDismissible: true,
        barrierColor: Colors.black.withValues(alpha: 0.55),
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          elevation: 0,
          child: KioskProductDetailSheet(
            item: item,
            settings: settings,
            isAr: isAr,
            asDialog: true,
          ),
        ),
      );
    }

    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (_) => KioskProductDetailSheet(
        item: item,
        settings: settings,
        isAr: isAr,
        asDialog: false,
      ),
    );
  }

  @override
  State<KioskProductDetailSheet> createState() =>
      _KioskProductDetailSheetState();
}

class _KioskProductDetailSheetState extends State<KioskProductDetailSheet> {
  int _qty = 1;
  bool _isSubmitting = false;
  final Map<int, int> _addonCounts = {};
  final Set<String> _removedIngredients = {};
  final TextEditingController _notesController = TextEditingController();

  bool get isAr => widget.isAr;
  KioskMenuItem get item => widget.item;

  String get displayName =>
      isAr && item.nameAr.isNotEmpty ? item.nameAr : item.name;

  String get displayDesc => isAr && item.descriptionAr.isNotEmpty
      ? item.descriptionAr
      : item.description;

  double get addonTotal => _addonCounts.entries.fold(0.0, (acc, entry) {
        if (entry.value <= 0) return acc;
        final addon = item.addons[entry.key];
        final rawPrice =
            addon['price'] ?? addon['variantprice'] ?? addon['amount'];
        final price = (rawPrice is num)
            ? rawPrice.toDouble()
            : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
        return acc + (price * entry.value);
      });

  double get unitPrice => item.price + addonTotal;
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
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);

    final selectedAddons =
        _addonCounts.entries.where((e) => e.value > 0).map((entry) {
      final raw = item.addons[entry.key];
      final addonName = raw['name']?.toString().trim().isNotEmpty == true
          ? raw['name'].toString().trim()
          : (raw['name_ar']?.toString() ?? 'Addon');
      final rawPrice = raw['price'] ?? raw['variantprice'] ?? raw['amount'];
      final price = rawPrice is num
          ? rawPrice.toDouble()
          : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);

      return PosAddon(
        name: addonName,
        price: price,
        count: entry.value,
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
      taxPercent: item.taxPercent,
      isTaxInclusive: item.isTaxInclusive,
      removedIngredients: _removedIngredients.toList(),
    );

    context.read<CustomerKioskProvider>().addItem(cartItem);
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final currency = widget.settings.currency;
    final mq = MediaQuery.of(context);
    final keyboardInset = mq.viewInsets.bottom;
    final availableHeight = mq.size.height - keyboardInset;
    final isPortraitTablet = mq.size.height > mq.size.width;
    final maxHeight = (widget.asDialog
            ? availableHeight * (isPortraitTablet ? 0.78 : 0.86)
            : availableHeight * 0.90)
        .clamp(360.0, 860.0);
    final radius = widget.asDialog
        ? BorderRadius.circular(28)
        : const BorderRadius.vertical(top: Radius.circular(28));

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Padding(
        padding: EdgeInsets.only(bottom: widget.asDialog ? 0 : keyboardInset),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: widget.asDialog
                ? (isPortraitTablet ? 620 : 660)
                : double.infinity,
            maxHeight: maxHeight,
          ),
          child: Material(
            color: Colors.white,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            elevation: 16,
            shadowColor: Colors.black.withValues(alpha: 0.25),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // ── Sticky Header ──
                _buildStickyHeader(currency),
                const Divider(height: 1, color: KioskBrandTheme.borderSubtle),

                // ── Scrollable Body ──
                Flexible(
                  fit: FlexFit.loose,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (displayDesc.isNotEmpty) ...[
                          Text(
                            displayDesc,
                            style: const TextStyle(
                              fontSize: 14,
                              color: KioskBrandTheme.textSecondary,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                        if (item.addons.isNotEmpty) ...[
                          _buildSectionHeader(
                            isAr ? 'خيارات وإضافات' : 'ADD-ONS & EXTRAS',
                            isAr
                                ? 'اختر الإضافات المناسبة لوجبتك'
                                : 'Customize your dish with extras',
                          ),
                          const SizedBox(height: 12),
                          _buildAddonsList(currency),
                          const SizedBox(height: 22),
                        ],
                        if (item.removableIngredients.isNotEmpty) ...[
                          _buildSectionHeader(
                            isAr ? 'استبعاد مكونات' : 'REMOVE INGREDIENTS',
                            isAr
                                ? 'انقر على المكون لاستبعاده من الوجبة'
                                : 'Tap an ingredient to exclude it',
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: item.removableIngredients.map((ing) {
                              final isRemoved =
                                  _removedIngredients.contains(ing);
                              return FilterChip(
                                label: Text(
                                  isRemoved
                                      ? (isAr ? 'بدون $ing' : 'No $ing')
                                      : ing,
                                  style: TextStyle(
                                    color: isRemoved
                                        ? Colors.white
                                        : KioskBrandTheme.textPrimary,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                selected: isRemoved,
                                selectedColor: KioskBrandTheme.primaryRed,
                                backgroundColor: KioskBrandTheme.surfaceMuted,
                                checkmarkColor: Colors.white,
                                side: BorderSide(
                                  color: isRemoved
                                      ? KioskBrandTheme.primaryRed
                                      : KioskBrandTheme.borderSubtle,
                                ),
                                onSelected: (_) => _toggleRemoval(ing),
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 22),
                        ],
                        _buildSectionHeader(
                          isAr ? 'ملاحظات خاصة للمطبخ' : 'SPECIAL INSTRUCTIONS',
                          isAr
                              ? 'أي حساسية أو طلب خاص للمطبخ؟'
                              : 'Allergies or cooking preferences for the kitchen',
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            isAr ? 'قليل الحار' : 'Less Spicy',
                            isAr ? 'بدون بصل' : 'No Onions',
                            isAr ? 'الصلصة جانباً' : 'Sauce on side',
                            isAr ? 'مطبوخ جيداً' : 'Well cooked',
                            isAr ? 'بدون بهارات حارة' : 'Mild Seasoning',
                          ].map((chip) {
                            return ActionChip(
                              label: Text(chip),
                              labelStyle: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: KioskBrandTheme.textPrimary,
                              ),
                              backgroundColor: KioskBrandTheme.surfaceMuted,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                                side: const BorderSide(
                                  color: KioskBrandTheme.borderSubtle,
                                ),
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
                          maxLength: 250,
                          decoration: InputDecoration(
                            hintText: isAr
                                ? 'اكتب ملاحظاتك هنا...'
                                : 'Add a note (e.g. extra crispy, allergy note)...',
                            hintStyle: const TextStyle(
                              fontSize: 13,
                              color: KioskBrandTheme.textMuted,
                            ),
                            filled: true,
                            fillColor: KioskBrandTheme.creamCanvas,
                            contentPadding: const EdgeInsets.all(14),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: const BorderSide(
                                color: KioskBrandTheme.borderSubtle,
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: const BorderSide(
                                color: KioskBrandTheme.borderSubtle,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: const BorderSide(
                                color: KioskBrandTheme.primaryRed,
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // ── Sticky Footer ──
                _buildStickyFooter(currency),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStickyHeader(String currency) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        24,
        widget.asDialog ? 20 : 12,
        16,
        16,
      ),
      color: Colors.white,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.asDialog)
            Container(
              width: 44,
              height: 4,
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: KioskBrandTheme.borderSubtle,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: SizedBox(
                  width: 96,
                  height: 96,
                  child: item.imageUrl != null && item.imageUrl!.isNotEmpty
                      ? KioskImageCacheManager.cachedImage(
                          url: item.imageUrl,
                          width: 96,
                          height: 96,
                          fit: BoxFit.cover,
                        )
                      : Container(
                          color: KioskBrandTheme.surfaceMuted,
                          child: const Icon(
                            Icons.restaurant_rounded,
                            size: 38,
                            color: KioskBrandTheme.textMuted,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w900,
                        color: KioskBrandTheme.textPrimary,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (item.calories.isNotEmpty)
                          _badge(
                            item.calories,
                            KioskBrandTheme.primaryRedTint,
                            KioskBrandTheme.primaryRed,
                            Icons.local_fire_department_rounded,
                          ),
                        if (item.isVegetarian)
                          _badge(
                            isAr ? 'نباتي' : 'Veg',
                            KioskBrandTheme.successGreenTint,
                            KioskBrandTheme.successGreen,
                            Icons.eco_rounded,
                          ),
                        if (item.isSpicy)
                          _badge(
                            isAr ? 'حار' : 'Spicy',
                            KioskBrandTheme.primaryRedTint,
                            KioskBrandTheme.primaryRed,
                            Icons.whatshot_rounded,
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '$currency ${item.price.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: KioskBrandTheme.primaryRed,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(false),
                tooltip: isAr ? 'إغلاق' : 'Close',
                style: IconButton.styleFrom(
                  backgroundColor: KioskBrandTheme.surfaceMuted,
                  minimumSize: const Size(44, 44),
                ),
                icon: const Icon(
                  Icons.close_rounded,
                  color: KioskBrandTheme.textPrimary,
                  size: 22,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _badge(String text, Color bg, Color fg, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: fg),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 4,
              height: 18,
              decoration: BoxDecoration(
                color: KioskBrandTheme.primaryRed,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w900,
                color: KioskBrandTheme.textPrimary,
                letterSpacing: 0.6,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: const TextStyle(
            fontSize: 12.5,
            color: KioskBrandTheme.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildAddonsList(String currency) {
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: item.addons.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final addon = item.addons[index];
        final addonName =
            isAr && (addon['name_ar']?.toString().isNotEmpty == true)
                ? addon['name_ar'].toString()
                : addon['name']?.toString() ?? 'Addon';
        final rawPrice =
            addon['price'] ?? addon['variantprice'] ?? addon['amount'];
        final price = rawPrice is num
            ? rawPrice.toDouble()
            : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
        final rawMax = addon['maxQuantity'] ?? addon['maxCount'] ?? addon['max'];
        final maxQty = rawMax is num
            ? rawMax.toInt()
            : (int.tryParse(rawMax?.toString() ?? '') ?? 10);

        final count = _addonCounts[index] ?? 0;
        final isSelected = count > 0;

        return AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isSelected
                ? KioskBrandTheme.primaryRedTint
                : KioskBrandTheme.creamCanvas,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected
                  ? KioskBrandTheme.primaryRed
                  : KioskBrandTheme.borderSubtle,
              width: isSelected ? 1.8 : 1,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      addonName,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight:
                            isSelected ? FontWeight.w900 : FontWeight.w700,
                        color: KioskBrandTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      price > 0
                          ? '+$currency ${price.toStringAsFixed(2)}'
                          : (isAr ? 'مجاناً' : 'Free'),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: isSelected
                            ? KioskBrandTheme.primaryRed
                            : KioskBrandTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isSelected
                        ? KioskBrandTheme.primaryRed.withValues(alpha: 0.35)
                        : KioskBrandTheme.borderSubtle,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.remove_rounded, size: 18),
                      constraints:
                          const BoxConstraints(minWidth: 38, minHeight: 38),
                      color: KioskBrandTheme.primaryRed,
                      onPressed:
                          count > 0 ? () => _decrementAddon(index) : null,
                    ),
                    SizedBox(
                      width: 26,
                      child: Text(
                        '$count',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                          color: isSelected
                              ? KioskBrandTheme.textPrimary
                              : KioskBrandTheme.textMuted,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.add_rounded, size: 18),
                      constraints:
                          const BoxConstraints(minWidth: 38, minHeight: 38),
                      color: KioskBrandTheme.primaryRed,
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
    );
  }

  Widget _buildStickyFooter(String currency) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        20,
        14,
        20,
        widget.asDialog ? 18 : (16 + MediaQuery.of(context).padding.bottom),
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: KioskBrandTheme.borderSubtle)),
      ),
      child: Row(
        children: [
          Container(
            height: 52,
            decoration: BoxDecoration(
              color: KioskBrandTheme.surfaceMuted,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.remove_rounded, size: 22),
                  color: KioskBrandTheme.primaryRed,
                  onPressed: _qty > 1 ? () => setState(() => _qty--) : null,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '$_qty',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: KioskBrandTheme.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add_rounded, size: 22),
                  color: KioskBrandTheme.primaryRed,
                  onPressed: _qty < 50 ? () => setState(() => _qty++) : null,
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: SizedBox(
              height: 52,
              child: ElevatedButton(
                onPressed: _isSubmitting ? null : () => _addToCart(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: KioskBrandTheme.primaryRed,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  elevation: 0,
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.add_shopping_cart_rounded,
                          size: 19, color: Colors.white),
                      const SizedBox(width: 8),
                      Text(
                        isAr ? 'أضف للطلب' : 'ADD TO ORDER',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '$currency ${total.toStringAsFixed(2)}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
