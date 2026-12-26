// lib/Screens/kiosk/kiosk_upsell_sheet.dart
// Kiosk upsell drawer: "Complete Your Meal"
// Fast 1-tap addition of sides, drinks, and desserts before checkout.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import 'kiosk_brand_theme.dart';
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
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => KioskUpsellSheet(
        suggestedItems: suggestedItems,
        settings: settings,
        onContinueToCheckout: () {
          Navigator.of(sheetContext).pop();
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
    final screenHeight = MediaQuery.of(context).size.height;
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final maxWidth = MediaQuery.of(context).size.width >= 900 ? 880.0 : 760.0;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth,
            maxHeight: screenHeight * 0.88,
          ),
          child: Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              boxShadow: [
                BoxShadow(
                  color: Color(0x28000000),
                  blurRadius: 28,
                  offset: Offset(0, -6),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Top Drag Handle ──
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Center(
                    child: Container(
                      width: 48,
                      height: 5,
                      decoration: BoxDecoration(
                        color: const Color(0xFFD1D5DB),
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),

                // ── Scrollable Header + Cards (never cuts off on short screens) ──
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Header Row
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                color: KioskBrandTheme.primaryRed
                                    .withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Icon(
                                Icons.star_rounded,
                                color: KioskBrandTheme.primaryRed,
                                size: 26,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isAr
                                        ? 'أكمل وجبتك'
                                        : 'Complete Your Meal',
                                    style: const TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w900,
                                      color: KioskBrandTheme.textPrimary,
                                      height: 1.15,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    isAr
                                        ? 'أضف مقبلات أو مشروباً أو حلوى قبل المتابعة'
                                        : 'Add a side, drink, or dessert before checkout',
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      color: KioskBrandTheme.textMuted,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Material(
                              color: KioskBrandTheme.surfaceMuted,
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () => Navigator.of(context).pop(),
                                child: const SizedBox(
                                  width: 42,
                                  height: 42,
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 22,
                                    color: KioskBrandTheme.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 20),

                        // Horizontal Upsell Cards
                        SizedBox(
                          height: 274,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            clipBehavior: Clip.none,
                            itemCount: suggestedItems.length.clamp(0, 8),
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 14),
                            itemBuilder: (context, index) {
                              final item = suggestedItems[index];
                              final displayName =
                                  isAr && item.nameAr.isNotEmpty
                                      ? item.nameAr
                                      : item.name;
                              final addedQty = kiosk.cartItems
                                  .where((c) =>
                                      !c.isComboDeal && c.productId == item.id)
                                  .fold(0, (acc, c) => acc + c.quantity);

                              return _UpsellItemCard(
                                item: item,
                                displayName: displayName,
                                currency: currency,
                                isAr: isAr,
                                addedQty: addedQty,
                                onAdd: () async {
                                  if (item.hasAddons || item.comboAvailable) {
                                    await showModalBottomSheet(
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

                                  kiosk.addItem(
                                    KioskCartItem(
                                      productId: item.id,
                                      name: item.name,
                                      nameAr: item.nameAr,
                                      price: item.price,
                                      imageUrl: item.imageUrl,
                                      categoryId: item.categoryId,
                                      categoryName: item.categoryName,
                                      quantity: 1,
                                      dishCost: item.dishCost,
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // ── Sticky Bottom CTA (always fully visible above safe area) ──
                Container(
                  padding: EdgeInsets.fromLTRB(
                    24,
                    14,
                    24,
                    16 + bottomInset,
                  ),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      top: BorderSide(color: KioskBrandTheme.borderSubtle),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 1,
                        child: SizedBox(
                          height: 54,
                          child: OutlinedButton(
                            onPressed: onContinueToCheckout,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: KioskBrandTheme.textPrimary,
                              side: const BorderSide(
                                color: KioskBrandTheme.borderSubtle,
                                width: 1.5,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: Text(
                              isAr ? 'لا شكراً' : 'NO THANKS',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        flex: 2,
                        child: SizedBox(
                          height: 54,
                          child: ElevatedButton(
                            onPressed: onContinueToCheckout,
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
                                  Text(
                                    isAr
                                        ? 'متابعة إلى الدفع'
                                        : 'CONTINUE TO CHECKOUT',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Icon(
                                    isAr
                                        ? Icons.arrow_back_rounded
                                        : Icons.arrow_forward_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                ],
                              ),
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
  final int addedQty;
  final VoidCallback onAdd;

  const _UpsellItemCard({
    required this.item,
    required this.displayName,
    required this.currency,
    required this.isAr,
    required this.addedQty,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    final isAdded = addedQty > 0;
    return Container(
      width: 184,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isAdded
              ? const Color(0xFF15803D).withValues(alpha: 0.5)
              : KioskBrandTheme.borderSubtle,
          width: isAdded ? 1.8 : 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Clean Fixed-Height Image Area
          ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16.5)),
            child: SizedBox(
              height: 128,
              width: double.infinity,
              child: item.imageUrl != null && item.imageUrl!.isNotEmpty
                  ? KioskImageCacheManager.cachedImage(
                      url: item.imageUrl,
                      fit: BoxFit.cover,
                    )
                  : Container(
                      color: KioskBrandTheme.surfaceMuted,
                      child: const Center(
                        child: Icon(
                          Icons.fastfood_rounded,
                          size: 38,
                          color: Color(0xFF9CA3AF),
                        ),
                      ),
                    ),
            ),
          ),

          // Details + Tablet-Sized Button
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: KioskBrandTheme.textPrimary,
                      height: 1.2,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '+ $currency ${item.price.toStringAsFixed(2)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: KioskBrandTheme.primaryRed,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: ElevatedButton(
                      onPressed: onAdd,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isAdded
                            ? const Color(0xFF15803D)
                            : KioskBrandTheme.primaryRed,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(11),
                        ),
                      ),
                      child: Text(
                        isAdded
                            ? (isAr ? '✓ أُضيف ($addedQty)' : '✓ ADDED ($addedQty)')
                            : (isAr ? '+ أضف' : '+ ADD'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
