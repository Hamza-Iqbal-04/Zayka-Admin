// lib/Screens/kiosk/kiosk_menu_screen.dart
// McDonald's Grade QSR Menu Browser:
// Category rail with QSR icons, calories & dietary badges,
// live sold-out overlays, accessibility reachability mode, and floating order bar.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Models/promo_models.dart';
import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import '../../Widgets/BranchFilterService.dart';
import 'kiosk_product_detail_sheet.dart';
import 'kiosk_upsell_sheet.dart';

class KioskMenuScreen extends StatefulWidget {
  final KioskSettings settings;
  const KioskMenuScreen({super.key, required this.settings});

  @override
  State<KioskMenuScreen> createState() => _KioskMenuScreenState();
}

class _KioskMenuScreenState extends State<KioskMenuScreen> {
  String? _selectedCategoryId;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  Timer? _searchDebounce;
  final ScrollController _gridController = ScrollController();

  @override
  void dispose() {
    _searchController.dispose();
    _searchDebounce?.cancel();
    _gridController.dispose();
    super.dispose();
  }

  void _onSearch(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _searchQuery = value.trim().toLowerCase());
    });
  }

  List<KioskMenuItem> _filterItems(List<KioskMenuItem> items) {
    if (_searchQuery.isEmpty) return items;
    return items.where((item) {
      return item.name.toLowerCase().contains(_searchQuery) ||
          item.nameAr.contains(_searchQuery) ||
          item.description.toLowerCase().contains(_searchQuery);
    }).toList();
  }

  void _handleViewOrder(BuildContext context, List<KioskMenuItem> allItems) {
    final kiosk = context.read<CustomerKioskProvider>();
    if (kiosk.isEmpty) return;

    // Filter sides/drinks/desserts for upsell
    final cartProductIds = kiosk.cartItems.map((c) => c.productId).toSet();
    final availableItems = allItems
        .where((i) =>
            i.isAvailable && !i.isOutOfStock && !cartProductIds.contains(i.id))
        .toList();

    List<KioskMenuItem> suggested = [];

    // 1. Prioritize explicit admin-configured upsell products
    if (widget.settings.upsellProductIds.isNotEmpty) {
      final configuredIds = widget.settings.upsellProductIds.toSet();
      suggested =
          availableItems.where((i) => configuredIds.contains(i.id)).toList();
    }

    // 2. Intelligent dynamic fallback (multilingual keywords + categories + popular items)
    if (suggested.isEmpty) {
      const sideOrDrinkKeywords = [
        'fries', 'drink', 'coke', 'shake', 'pie', 'sundae', 'ice cream',
        'beverage', 'water', 'juice', 'tea', 'coffee', 'dessert', 'cake', 'sweet',
        'مشروب', 'عصير', 'بطاطس', 'حلو', 'آيس كريم', 'شاي', 'قهوة', 'ماء', 'مياه', 'كيك'
      ];

      suggested = availableItems.where((item) {
        final nameLower = item.name.toLowerCase();
        final nameAr = item.nameAr;
        final catNameLower = (item.categoryName ?? '').toLowerCase();

        final matchesKeywords = sideOrDrinkKeywords.any((kw) =>
            nameLower.contains(kw) ||
            nameAr.contains(kw) ||
            catNameLower.contains(kw));

        return matchesKeywords || item.isPopular;
      }).toList();
    }

    // Limit to 6 items to keep upsell sheet clean and fast
    if (suggested.length > 6) {
      suggested = suggested.take(6).toList();
    }

    if (suggested.isNotEmpty) {
      KioskUpsellSheet.show(
        context: context,
        suggestedItems: suggested,
        settings: widget.settings,
        onContinueToCheckout: () {
          kiosk.goToPage(KioskPage.cart);
        },
      );
    } else {
      kiosk.goToPage(KioskPage.cart);
    }
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final branchFilter = context.read<BranchFilterService>();
    final branchIds = _resolveBranchIds(kiosk, branchFilter);

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        backgroundColor: const Color(0xFFF4F4F6),
        body: SafeArea(
          child: Column(
            children: [
              // ── Top Bar ──
              _buildTopBar(kiosk, isAr),

              // ── Body with Category Rail & Product Grid ──
              Expanded(
                child: StreamBuilder<List<KioskMenuItem>>(
                  stream: CustomerKioskService.instance
                      .watchMenuItems(branchIds: branchIds),
                  builder: (context, menuSnap) {
                    final allItems = menuSnap.data ?? [];

                    return Stack(
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Left Category Rail
                            _CategorySidebar(
                              branchIds: branchIds,
                              selectedCategoryId: _selectedCategoryId,
                              isAr: isAr,
                              isAccessibilityMode: kiosk.isAccessibilityMode,
                              onToggleAccessibility: () =>
                                  kiosk.toggleAccessibilityMode(),
                              onCategorySelected: (id) {
                                setState(() {
                                  _selectedCategoryId = id;
                                  _searchController.clear();
                                  _searchQuery = '';
                                });
                                if (_gridController.hasClients) {
                                  _gridController.animateTo(
                                    0,
                                    duration: const Duration(milliseconds: 200),
                                    curve: Curves.easeOut,
                                  );
                                }
                              },
                            ),

                            // Vertical Divider
                            Container(
                                width: 1, color: const Color(0xFFE5E7EB)),

                            // Product Grid
                            Expanded(
                              child: AnimatedPadding(
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeInOut,
                                padding: EdgeInsets.only(
                                  top: kiosk.isAccessibilityMode
                                      ? (MediaQuery.sizeOf(context).height * 0.14).clamp(60.0, 120.0)
                                      : 0.0,
                                  bottom: kiosk.isEmpty ? 0.0 : 96.0,
                                ),
                                child: Column(
                                  children: [
                                    if (_selectedCategoryId == null &&
                                        _searchQuery.trim().isEmpty)
                                      _ActiveCombosStrip(
                                        branchIds: branchIds,
                                        isAr: isAr,
                                        currency: widget.settings.currency,
                                      ),
                                    Expanded(
                                      child: _ProductGrid(
                                        branchIds: branchIds,
                                        categoryId: _selectedCategoryId,
                                        allItems: allItems,
                                        searchQuery: _searchQuery,
                                        isAr: isAr,
                                        settings: widget.settings,
                                        scrollController: _gridController,
                                        filterFn: _filterItems,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),

                        // ── Floating Sticky Order Bar ──
                        if (!kiosk.isEmpty)
                          Positioned(
                            bottom: 24,
                            left: 32,
                            right: 32,
                            child: _buildFloatingCartBar(
                              context,
                              kiosk,
                              isAr,
                              allItems,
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
    final isDineIn = kiosk.orderType == KioskOrderType.dineIn;
    final isNarrow = MediaQuery.sizeOf(context).width < 760;

    final brandAndDining = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: const Color(0xFFDC2626),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Center(
            child: Icon(Icons.fastfood_rounded, color: Colors.white, size: 24),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          isAr ? 'القائمة' : 'MENU',
          style: const TextStyle(
            color: Color(0xFF111827),
            fontSize: 22,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.0,
          ),
        ),
        const SizedBox(width: 12),
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => kiosk.goToPage(KioskPage.diningOption),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: isDineIn
                  ? const Color(0xFFDC2626).withValues(alpha: 0.1)
                  : const Color(0xFFF59E0B).withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isDineIn
                    ? const Color(0xFFDC2626)
                    : const Color(0xFFD97706),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isDineIn
                      ? Icons.restaurant_rounded
                      : Icons.shopping_bag_rounded,
                  size: 18,
                  color: isDineIn
                      ? const Color(0xFFDC2626)
                      : const Color(0xFFD97706),
                ),
                const SizedBox(width: 6),
                Text(
                  isDineIn
                      ? (isAr ? 'تناول بالمطعم' : 'Eat In')
                      : (isAr ? 'سفري' : 'Take Out'),
                  style: TextStyle(
                    color: isDineIn
                        ? const Color(0xFFDC2626)
                        : const Color(0xFFD97706),
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.swap_horiz_rounded,
                    size: 16, color: Color(0xFF6B7280)),
              ],
            ),
          ),
        ),
      ],
    );

    final searchAndActions = Row(
      mainAxisSize: isNarrow ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (isNarrow)
          Expanded(child: _buildSearchField(isAr))
        else
          SizedBox(
            width: MediaQuery.sizeOf(context).width < 1100 ? 200 : 260,
            child: _buildSearchField(isAr),
          ),
        const SizedBox(width: 10),
        TextButton(
          onPressed: () => kiosk.toggleLanguage(),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            backgroundColor: const Color(0xFFF3F4F6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(
            isAr ? 'English' : 'العربية',
            style: const TextStyle(
              color: Color(0xFF111827),
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          tooltip: isAr ? 'إلغاء وبدء من جديد' : 'Cancel order & restart',
          icon: const Icon(Icons.restart_alt_rounded,
              color: Color(0xFF6B7280), size: 26),
          onPressed: () async {
            if (kiosk.isEmpty) {
              kiosk.goToPage(KioskPage.attract);
              return;
            }
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (ctx) => Directionality(
                textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
                child: AlertDialog(
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20)),
                  title: Text(isAr ? 'إلغاء الطلب؟' : 'Cancel this order?'),
                  content: Text(
                    isAr
                        ? 'سيتم مسح الأصناف الحالية والعودة للشاشة الرئيسية.'
                        : 'Your cart will be cleared and you will return to the start screen.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: Text(isAr ? 'لا، تابع' : 'Keep Ordering'),
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFDC2626),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: Text(isAr ? 'إلغاء الطلب' : 'Cancel Order'),
                    ),
                  ],
                ),
              ),
            );
            if (confirmed == true && mounted) {
              kiosk.resetAfterConfirmation();
            }
          },
        ),
      ],
    );

    return Container(
      color: Colors.white,
      padding: EdgeInsets.symmetric(
        horizontal: isNarrow ? 14 : 24,
        vertical: isNarrow ? 10 : 14,
      ),
      child: isNarrow
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                brandAndDining,
                const SizedBox(height: 10),
                searchAndActions,
              ],
            )
          : Row(
              children: [
                brandAndDining,
                const Spacer(),
                searchAndActions,
              ],
            ),
    );
  }

  Widget _buildSearchField(bool isAr) {
    return SizedBox(
      height: 48,
      child: TextField(
        controller: _searchController,
        onChanged: _onSearch,
        style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
        decoration: InputDecoration(
          hintText: isAr ? 'ابحث في الوجبات...' : 'Search meals...',
          hintStyle: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 14),
          prefixIcon: const Icon(Icons.search_rounded,
              color: Color(0xFF9CA3AF), size: 20),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () {
                    _searchController.clear();
                    _onSearch('');
                  },
                )
              : null,
          filled: true,
          fillColor: const Color(0xFFF3F4F6),
          contentPadding: const EdgeInsets.symmetric(vertical: 0),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  // ── Floating Cart Bar ──

  Widget _buildFloatingCartBar(
    BuildContext context,
    CustomerKioskProvider kiosk,
    bool isAr,
    List<KioskMenuItem> allItems,
  ) {
    final currency = widget.settings.currency;
    final total = kiosk.total;
    final count = kiosk.itemCount;

    return Container(
      height: 72,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E), // Deep Charcoal
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        children: [
          // Item count badge
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFFDA291C),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Center(
              child: Text(
                '$count',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),

          // Price label
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                isAr ? 'إجمالي الطلب' : 'MY ORDER TOTAL',
                style: const TextStyle(
                  color: Color(0xFF9CA3AF),
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                ),
              ),
              Text(
                '$currency ${total.toStringAsFixed(2)}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),

          const Spacer(),

          // Checkout CTA
          ElevatedButton(
            onPressed: () => _handleViewOrder(context, allItems),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFFBC0D), // Gold
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            child: Row(
              children: [
                Text(
                  isAr ? 'عرض الطلب' : 'VIEW ORDER',
                  style: const TextStyle(
                    color: Color(0xFF121212),
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  isAr
                      ? Icons.arrow_back_rounded
                      : Icons.arrow_forward_rounded,
                  color: const Color(0xFF121212),
                  size: 20,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<String> _resolveBranchIds(
      CustomerKioskProvider kiosk, BranchFilterService filter) {
    if (kiosk.activeBranchId.isNotEmpty) return [kiosk.activeBranchId];
    final selected = filter.selectedBranchId;
    if (selected != null && selected.isNotEmpty) return [selected];
    return [];
  }
}

// ── Left Category Rail ────────────────────────────────────────────────────────

class _CategorySidebar extends StatelessWidget {
  final List<String> branchIds;
  final String? selectedCategoryId;
  final bool isAr;
  final bool isAccessibilityMode;
  final VoidCallback onToggleAccessibility;
  final ValueChanged<String?> onCategorySelected;

  const _CategorySidebar({
    required this.branchIds,
    required this.selectedCategoryId,
    required this.isAr,
    required this.isAccessibilityMode,
    required this.onToggleAccessibility,
    required this.onCategorySelected,
  });

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 1100;
    return Container(
      width: compact ? 116 : 140,
      color: Colors.white,
      child: Column(
        children: [
          Expanded(
            child: StreamBuilder<List<KioskCategory>>(
              stream: CustomerKioskService.instance.watchCategories(branchIds),
              builder: (context, snap) {
                final categories = snap.data ?? [];

                return ListView(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  children: [
                    // "All" category tile
                    _CategoryTile(
                      label: isAr ? 'الكل' : 'All',
                      icon: Icons.grid_view_rounded,
                      isSelected: selectedCategoryId == null,
                      onTap: () => onCategorySelected(null),
                    ),
                    ...categories.map((cat) {
                      final label = isAr && cat.nameAr.isNotEmpty
                          ? cat.nameAr
                          : cat.name;
                      return _CategoryTile(
                        label: label,
                        icon: _iconForCategory(cat.iconKey),
                        isSelected: selectedCategoryId == cat.id,
                        onTap: () => onCategorySelected(cat.id),
                      );
                    }),
                  ],
                );
              },
            ),
          ),

          // Accessibility Reachability Mode Button (Iconic McDonald's wheelchair button)
          Container(
            padding: const EdgeInsets.all(12),
            child: Tooltip(
              message: isAr ? 'وضع إمكانية الوصول' : 'Reachability Mode',
              child: IconButton(
                iconSize: 32,
                icon: Icon(
                  Icons.accessible_forward_rounded,
                  color: isAccessibilityMode
                      ? const Color(0xFFDA291C)
                      : const Color(0xFF6B7280),
                ),
                style: IconButton.styleFrom(
                  backgroundColor: isAccessibilityMode
                      ? const Color(0xFFFEE2E2)
                      : const Color(0xFFF3F4F6),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
                onPressed: onToggleAccessibility,
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData _iconForCategory(String key) {
    switch (key) {
      case 'drink':
        return Icons.local_drink_rounded;
      case 'dessert':
        return Icons.icecream_rounded;
      case 'fries':
        return Icons.lunch_dining_rounded;
      case 'chicken':
        return Icons.kebab_dining_rounded;
      case 'breakfast':
        return Icons.bakery_dining_rounded;
      case 'star':
        return Icons.star_rounded;
      case 'burger':
      default:
        return Icons.fastfood_rounded;
    }
  }
}

class _CategoryTile extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _CategoryTile({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Material(
        color: isSelected
            ? const Color(0xFFFFBC0D).withValues(alpha: 0.2)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: isSelected
                  ? Border.all(color: const Color(0xFFFFBC0D), width: 2)
                  : null,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 32,
                  color: isSelected
                      ? const Color(0xFFDA291C)
                      : const Color(0xFF6B7280),
                ),
                const SizedBox(height: 8),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isSelected ? FontWeight.w900 : FontWeight.w700,
                    color: isSelected
                        ? const Color(0xFF111827)
                        : const Color(0xFF4B5563),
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

// ── Product Grid ──────────────────────────────────────────────────────────────

class _ProductGrid extends StatelessWidget {
  final List<String> branchIds;
  final String? categoryId;
  final List<KioskMenuItem> allItems;
  final String searchQuery;
  final bool isAr;
  final KioskSettings settings;
  final ScrollController scrollController;
  final List<KioskMenuItem> Function(List<KioskMenuItem>) filterFn;

  const _ProductGrid({
    required this.branchIds,
    required this.categoryId,
    required this.allItems,
    required this.searchQuery,
    required this.isAr,
    required this.settings,
    required this.scrollController,
    required this.filterFn,
  });

  @override
  Widget build(BuildContext context) {
    final scoped = categoryId == null || categoryId!.isEmpty
        ? allItems
        : allItems.where((i) => i.categoryId == categoryId).toList();
    final items = filterFn(scoped);

    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.no_food_rounded,
                size: 64, color: Color(0xFF9CA3AF)),
            const SizedBox(height: 16),
            Text(
              isAr ? 'لا توجد وجبات متاحة' : 'No items found',
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: Color(0xFF6B7280),
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, gridConstraints) {
        final compactGrid = gridConstraints.maxWidth < 960;
        return GridView.builder(
          controller: scrollController,
          padding: compactGrid
              ? const EdgeInsets.fromLTRB(16, 16, 16, 96)
              : const EdgeInsets.fromLTRB(24, 24, 24, 110),
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: compactGrid ? 245 : 270,
            mainAxisExtent: compactGrid ? 295 : 340,
            crossAxisSpacing: compactGrid ? 14 : 20,
            mainAxisSpacing: compactGrid ? 14 : 20,
          ),
          itemCount: items.length,
          itemBuilder: (context, index) {
            final item = items[index];
            return _ProductCard(
              item: item,
              settings: settings,
              isAr: isAr,
            );
          },
        );
      },
    );
  }
}

/// Real Firebase `combos` strip — only rendered when active combos exist for this branch.
class _ActiveCombosStrip extends StatelessWidget {
  final List<String> branchIds;
  final bool isAr;
  final String currency;

  const _ActiveCombosStrip({
    required this.branchIds,
    required this.isAr,
    required this.currency,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ComboModel>>(
      stream: CustomerKioskService.instance.watchBranchCombos(branchIds),
      builder: (context, snapshot) {
        final combos = snapshot.data ?? const <ComboModel>[];
        if (combos.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
              child: Text(
                isAr ? 'عروض الكومبو' : 'COMBO DEALS',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFDC2626),
                  letterSpacing: 0.8,
                ),
              ),
            ),
            SizedBox(
              height: 112,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                scrollDirection: Axis.horizontal,
                itemCount: combos.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (context, idx) {
                  final combo = combos[idx];
                  final title = isAr && (combo.nameAr?.isNotEmpty == true)
                      ? combo.nameAr!
                      : combo.name;
                  return Material(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    elevation: 1,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () {
                        context.read<CustomerKioskProvider>().addItem(
                              KioskCartItem(
                                productId: combo.comboId,
                                name: combo.name,
                                nameAr: combo.nameAr ?? '',
                                price: combo.comboPrice,
                                imageUrl: combo.imageUrl,
                                categoryName: 'Combo Deals',
                                quantity: 1,
                                notes: '[Combo Deal]',
                              ),
                            );
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            duration: const Duration(seconds: 2),
                            backgroundColor: const Color(0xFF1E1E1E),
                            behavior: SnackBarBehavior.floating,
                            content: Text(
                              isAr
                                  ? 'تمت إضافة عرض الكومبو!'
                                  : 'Combo added to your order!',
                              style: const TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        );
                      },
                      child: Container(
                        width: 250,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: const Color(0xFFFDE68A)),
                        ),
                        child: Row(
                          children: [
                            KioskImageCacheManager.cachedImage(
                              url: combo.imageUrl,
                              width: 82,
                              height: 82,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w900,
                                      color: Color(0xFF111827),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      Text(
                                        '$currency ${combo.comboPrice.toStringAsFixed(2)}',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w900,
                                          color: Color(0xFFDC2626),
                                        ),
                                      ),
                                      if (combo.originalTotalPrice >
                                          combo.comboPrice) ...[
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            combo.originalTotalPrice
                                                .toStringAsFixed(2),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFF9CA3AF),
                                              decoration:
                                                  TextDecoration.lineThrough,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
          ],
        );
      },
    );
  }
}

// ── Product Card Component ───────────────────────────────────────────────────

class _ProductCard extends StatelessWidget {
  final KioskMenuItem item;
  final KioskSettings settings;
  final bool isAr;

  const _ProductCard({
    required this.item,
    required this.settings,
    required this.isAr,
  });

  @override
  Widget build(BuildContext context) {
    final currency = settings.currency;
    final displayName =
        isAr && item.nameAr.isNotEmpty ? item.nameAr : item.name;
    final isAvailable = item.isAvailable;

    return GestureDetector(
      onTap: isAvailable
          ? () {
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
            }
          : null,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── Image ──
                  Expanded(
                    flex: 5,
                    child: Container(
                      color: const Color(0xFFF9FAFB),
                      child: item.imageUrl != null && item.imageUrl!.isNotEmpty
                          ? KioskImageCacheManager.cachedImage(
                              url: item.imageUrl,
                              fit: BoxFit.cover,
                            )
                          : const Center(
                              child: Icon(Icons.fastfood_rounded,
                                  size: 48, color: Color(0xFFD1D5DB)),
                            ),
                    ),
                  ),

                  // ── Content ──
                  Expanded(
                    flex: 5,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Calorie / Dietary Badges
                              Row(
                                children: [
                                  if (item.calories.isNotEmpty)
                                    Text(
                                      item.calories,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFF9CA3AF),
                                      ),
                                    ),
                                  if (item.isVegetarian) ...[
                                    const SizedBox(width: 6),
                                    const Icon(Icons.eco_rounded,
                                        size: 14, color: Color(0xFF16A34A)),
                                  ],
                                  if (item.isSpicy) ...[
                                    const SizedBox(width: 4),
                                    const Icon(Icons.whatshot_rounded,
                                        size: 14, color: Color(0xFFDC2626)),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                displayName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF111827),
                                ),
                              ),
                            ],
                          ),

                          // Price & Add Button (wraps cleanly on narrow cards & Arabic)
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              Text(
                                '$currency ${item.price.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFFDC2626),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF59E0B),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  (item.hasAddons || item.comboAvailable)
                                      ? (isAr ? 'تخصيص' : 'Customize')
                                      : (isAr ? '+ أضف' : '+ Add'),
                                  style: const TextStyle(
                                    color: Color(0xFF121212),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),

              // ── Out of Stock / Sold Out Overlay ──
              if (!isAvailable || item.isOutOfStock)
                Container(
                  color: Colors.white.withValues(alpha: 0.85),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFDC2626),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        isAr ? 'نفدت الكمية' : 'SOLD OUT',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
