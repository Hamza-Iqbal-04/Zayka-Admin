// lib/Screens/kiosk/kiosk_upsell_sheet.dart
// McDonald's high-converting upsell drawer: "Complete your meal with our favorites"
// Fast 1-tap addition of sides, drinks, desserts before checkout.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import 'kiosk_product_detail_sheet.dart';

class KioskUpsellSheet extends StatelessWidget {
  final List<KioskMenuItem> suggestedItems;
  final KioskSettings settings;
  final VoidCallback onContinueToCheckout;

  const KioskUpsellSheet({
    super.key,
    required this.suggestedItems,
    required this.settings,
    required this.onContinueToCheckout,
  });

  static Future<void> show({
    required BuildContext context,
    required List<KioskMenuItem> suggestedItems,
    required KioskSettings settings,
    required VoidCallback onContinueToCheckout,
  }) {
    if (suggestedItems.isEmpty) {
      onContinueToCheckout();
      return Future.value();
    }

    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => KioskUpsellSheet(
        suggestedItems: suggestedItems,
        settings: settings,
        onContinueToCheckout: () {
          Navigator.of(context).pop();
          onContinueToCheckout();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final currency = settings.currency;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
          boxShadow: [
            BoxShadow(
              color: Colors.black26,
              blurRadius: 32,
              offset: Offset(0, -8),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(28, 14, 28, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Drag handle + explicit close button
            Row(
              children: [
                const SizedBox(width: 48),
                Expanded(
                  child: Center(
                    child: Container(
                      width: 56,
                      height: 5,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE5E7EB),
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  iconSize: 28,
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, color: Color(0xFF4B5563)),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Title & Subtitle
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFBC0D).withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.star_rounded,
                      color: Color(0xFFD97706), size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isAr
                            ? 'أكمل وجبتك مع أفضل الإضافات!'
                            : 'Complete Your Meal!',
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF111827),
                        ),
                      ),
                      Text(
                        isAr
                            ? 'هل ترغب في إضافة مشروب، بطاطس أو حلوى لذيذة؟'
                            : 'Would you like to add fries, a refreshing drink, or dessert?',
                        style: const TextStyle(
                          fontSize: 14,
                          color: Color(0xFF6B7280),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 24),

            // Upsell Items Horizontal List
            SizedBox(
              height: 220,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: suggestedItems.length.clamp(0, 6),
                separatorBuilder: (_, __) => const SizedBox(width: 16),
                itemBuilder: (context, index) {
                  final item = suggestedItems[index];
                  final displayName = isAr && item.nameAr.isNotEmpty
                      ? item.nameAr
                      : item.name;

                  return _UpsellItemCard(
                    item: item,
                    displayName: displayName,
                    currency: currency,
                    isAr: isAr,
                    onAdd: () {
                      if (item.hasAddons || item.comboAvailable) {
                        Navigator.of(context).pop();
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.transparent,
                          builder: (_) => KioskProductDetailSheet(
                            item: item,
                            settings: settings,
                            isAr: isAr,
                          ),
                        );
                        return;
                      }

                      final cartItem = KioskCartItem(
                        productId: item.id,
                        name: item.name,
                        nameAr: item.nameAr,
                        price: item.price,
                        imageUrl: item.imageUrl,
                        categoryId: item.categoryId,
                        categoryName: item.categoryName,
                        quantity: 1,
                        dishCost: item.dishCost,
                      );
                      kiosk.addItem(cartItem);

                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          duration: const Duration(seconds: 1),
                          backgroundColor: const Color(0xFF111827),
                          content: Row(
                            children: [
                              const Icon(Icons.check_circle_rounded,
                                  color: Color(0xFFFFBC0D), size: 18),
                              const SizedBox(width: 8),
                              Text(
                                isAr
                                    ? 'تمت إضافة $displayName'
                                    : 'Added $displayName',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),

            const SizedBox(height: 28),

            // Bottom Actions: "Continue to Checkout"
            ElevatedButton(
              onPressed: onContinueToCheckout,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFFBC0D), // McDonald's Gold
                padding: const EdgeInsets.symmetric(vertical: 20),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                elevation: 0,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    isAr ? 'متابعة إلى الدفع' : 'CONTINUE TO CHECKOUT',
                    style: const TextStyle(
                      color: Color(0xFF121212),
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Icon(
                    isAr
                        ? Icons.arrow_back_rounded
                        : Icons.arrow_forward_rounded,
                    color: const Color(0xFF121212),
                    size: 22,
                  ),
                ],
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

class _UpsellItemCard extends StatelessWidget {
  final KioskMenuItem item;
  final String displayName;
  final String currency;
  final bool isAr;
  final VoidCallback onAdd;

  const _UpsellItemCard({
    required this.item,
    required this.displayName,
    required this.currency,
    required this.isAr,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 160,
      decoration: BoxDecoration(
        color: const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE5E7EB), width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Image
          Expanded(
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
              child: item.imageUrl != null && item.imageUrl!.isNotEmpty
                  ? KioskImageCacheManager.cachedImage(
                      url: item.imageUrl,
                      fit: BoxFit.cover,
                    )
                  : Container(
                      color: const Color(0xFFF3F4F6),
                      child: const Center(
                        child: Icon(Icons.fastfood_rounded,
                            size: 36, color: Color(0xFF9CA3AF)),
                      ),
                    ),
            ),
          ),

          // Details
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '+$currency ${item.price.toStringAsFixed(2)}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    color: Color(0xFFDA291C), // McDonald's Red
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    onPressed: onAdd,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1E1E1E),
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(
                      isAr ? '+ إضافة' : '+ ADD',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
