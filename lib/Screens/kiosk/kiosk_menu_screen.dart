// lib/Screens/kiosk/kiosk_menu_screen.dart
// KFC/MCD-style menu browser with category sidebar and product grid.
// Bilingual (EN/AR), real-time Firestore, dedicated image cache.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import '../../Widgets/BranchFilterService.dart';
import 'kiosk_product_detail_sheet.dart';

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
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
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

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final branchFilter = context.read<BranchFilterService>();
    final branchIds = _resolveBranchIds(kiosk, branchFilter);

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        color: Colors.white,
        child: Column(
          children: [
            // ── Top bar ──
            _buildTopBar(kiosk, isAr),
            // ── Body ──
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Category sidebar ──
                  _CategorySidebar(
                    branchIds: branchIds,
                    selectedCategoryId: _selectedCategoryId,
                    isAr: isAr,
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
                  // Vertical divider
                  Container(width: 1, color: const Color(0xFFE5E7EB)),
                  // ── Product grid ──
                  Expanded(
                    child: _ProductGrid(
                      branchIds: branchIds,
                      categoryId: _selectedCategoryId,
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
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(CustomerKioskProvider kiosk, bool isAr) {
    final cartCount = kiosk.itemCount;
    final cartTotal = kiosk.total;
    final currency = widget.settings.currency;

    return Container(
      height: 72,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          // Logo or Title
          const Icon(Icons.restaurant_rounded, color: Color(0xFFE53935), size: 40),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              isAr ? 'القائمة الرئيسية' : 'MAIN MENU',
              style: const TextStyle(
                color: Color(0xFF111827),
                fontSize: 26,
                fontWeight: FontWeight.w900,
                letterSpacing: 1,
              ),
            ),
          ),

          // Search bar
          SizedBox(
            width: 240,
            height: 42,
            child: TextField(
              controller: _searchController,
              onChanged: _onSearch,
              textAlign: isAr ? TextAlign.right : TextAlign.left,
              style: const TextStyle(color: Color(0xFF111827), fontSize: 15),
              decoration: InputDecoration(
                hintText: isAr ? 'ابحث عن طعام...' : 'Search food...',
                hintStyle: const TextStyle(color: Color(0xFF9CA3AF)),
                prefixIcon: const Icon(Icons.search_rounded,
                    color: Color(0xFF9CA3AF), size: 20),
                suffixIcon: _searchQuery.isNotEmpty
                    ? GestureDetector(
                        onTap: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                        child: const Icon(Icons.close_rounded,
                            color: Color(0xFF9CA3AF), size: 18),
                      )
                    : null,
                filled: true,
                fillColor: const Color(0xFFF3F4F6),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
          const SizedBox(width: 16),

          // Language toggle
          _SmallLanguageToggle(isAr: isAr),
          const SizedBox(width: 16),

          // Cart button
          GestureDetector(
            onTap: cartCount > 0 ? () => kiosk.goToPage(KioskPage.cart) : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: cartCount > 0 ? const Color(0xFF4F8EF7) : const Color(0xFFF3F4F6),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Icon(
                        Icons.shopping_cart_rounded,
                        color: cartCount > 0
                            ? Colors.white
                            : const Color(0xFF9CA3AF),
                        size: 22,
                      ),
                      if (cartCount > 0)
                        Positioned(
                          top: -6,
                          right: -8,
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: const BoxDecoration(
                              color: Color(0xFFE53935),
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              cartCount > 99 ? '99+' : '$cartCount',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (cartCount > 0) ...[
                    const SizedBox(width: 10),
                    Text(
                      '$currency ${cartTotal.toStringAsFixed(2)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 16),
          // Back Button
          GestureDetector(
            onTap: () => kiosk.goToPage(KioskPage.attract),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFD1D5DB), width: 1.5),
              ),
              child: const Text('Back', style: TextStyle(color: Color(0xFF4B5563), fontSize: 16, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  List<String> _resolveBranchIds(
      CustomerKioskProvider kiosk, BranchFilterService branchFilter) {
    final branchId = kiosk.activeBranchId;
    if (branchId.isNotEmpty) return [branchId];
    return [];
  }
}

// ── Category Sidebar ──────────────────────────────────────────────────────────

class _CategorySidebar extends StatelessWidget {
  final List<String> branchIds;
  final String? selectedCategoryId;
  final bool isAr;
  final ValueChanged<String?> onCategorySelected;

  const _CategorySidebar({
    required this.branchIds,
    required this.selectedCategoryId,
    required this.isAr,
    required this.onCategorySelected,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 130,
      color: Colors.white,
      child: StreamBuilder<List<KioskCategory>>(
        stream: CustomerKioskService.instance.watchCategories(branchIds),
        builder: (context, snap) {
          final categories = snap.data ?? [];
          final allCategories = [
            KioskCategory(id: '', name: 'All', nameAr: 'الكل'),
            ...categories,
          ];

          return ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 0),
            itemCount: allCategories.length,
            itemBuilder: (context, index) {
              final cat = allCategories[index];
              final isSelected =
                  cat.id == (selectedCategoryId ?? '');
              final label = isAr && cat.nameAr.isNotEmpty ? cat.nameAr : cat.name;

              return GestureDetector(
                onTap: () =>
                    onCategorySelected(cat.id.isEmpty ? null : cat.id),
                child: Container(
                  height: 110,
                  decoration: BoxDecoration(
                    color: isSelected ? Colors.white : const Color(0xFFF9FAFB),
                    border: Border(
                      bottom: const BorderSide(color: Color(0xFFE5E7EB), width: 1),
                      right: isSelected ? const BorderSide(color: Colors.white, width: 3) : const BorderSide(color: Color(0xFFE5E7EB), width: 1),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        alignment: Alignment.center,
                        child: cat.imageUrl != null && cat.imageUrl!.isNotEmpty
                            ? KioskImageCacheManager.cachedImage(
                                url: cat.imageUrl!,
                                width: 50,
                                height: 50,
                                fit: BoxFit.contain,
                              )
                            : Icon(
                                Icons.fastfood_rounded,
                                color: isSelected
                                    ? const Color(0xFF111827)
                                    : const Color(0xFF9CA3AF),
                                size: 32,
                              ),
                      ),
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          label,
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isSelected
                                ? const Color(0xFF111827)
                                : const Color(0xFF6B7280),
                            fontSize: 12,
                            fontWeight: isSelected
                                ? FontWeight.w800
                                : FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// ── Product Grid ──────────────────────────────────────────────────────────────

class _ProductGrid extends StatefulWidget {
  final List<String> branchIds;
  final String? categoryId;
  final String searchQuery;
  final bool isAr;
  final KioskSettings settings;
  final ScrollController scrollController;
  final List<KioskMenuItem> Function(List<KioskMenuItem>) filterFn;

  const _ProductGrid({
    required this.branchIds,
    this.categoryId,
    required this.searchQuery,
    required this.isAr,
    required this.settings,
    required this.scrollController,
    required this.filterFn,
  });

  @override
  State<_ProductGrid> createState() => _ProductGridState();
}

class _ProductGridState extends State<_ProductGrid> {
  late Stream<List<KioskMenuItem>> _menuStream;

  @override
  void initState() {
    super.initState();
    _initStream();
  }

  @override
  void didUpdateWidget(covariant _ProductGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categoryId != widget.categoryId ||
        oldWidget.branchIds != widget.branchIds) {
      _initStream();
    }
  }

  void _initStream() {
    _menuStream = CustomerKioskService.instance.watchMenuItems(
      branchIds: widget.branchIds,
      categoryId: widget.categoryId,
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<KioskMenuItem>>(
      stream: _menuStream,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting && !snap.hasData) {
          return const Center(
            child: CircularProgressIndicator(color: Color(0xFF4F8EF7)),
          );
        }

        if (snap.hasError) {
          return Center(
            child: Text(
              'Could not load menu. Check your connection.',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.5)),
            ),
          );
        }

        final filtered = widget.filterFn(snap.data ?? []);

        if (filtered.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.restaurant_menu_rounded,
                    size: 64,
                    color: const Color(0xFFD1D5DB)),
                const SizedBox(height: 16),
                Text(
                  widget.isAr ? 'لا توجد عناصر' : 'No items found',
                  style: const TextStyle(
                      color: Color(0xFF9CA3AF),
                      fontSize: 18),
                ),
              ],
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final cols = constraints.maxWidth > 700 ? 3 : 2;
            return GridView.builder(
              controller: widget.scrollController,
              padding: const EdgeInsets.all(16),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: 0.72,
              ),
              itemCount: filtered.length,
              itemBuilder: (context, index) {
                final item = filtered[index];
                return _ProductCard(
                  item: item,
                  isAr: widget.isAr,
                  settings: widget.settings,
                );
              },
            );
          },
        );
      },
    );
  }
}

// ── Product Card ──────────────────────────────────────────────────────────────

class _ProductCard extends StatefulWidget {
  final KioskMenuItem item;
  final bool isAr;
  final KioskSettings settings;

  const _ProductCard({
    required this.item,
    required this.isAr,
    required this.settings,
  });

  @override
  State<_ProductCard> createState() => _ProductCardState();
}

class _ProductCardState extends State<_ProductCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _addController;
  late final Animation<double> _addScale;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _addController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 120),
    );
    _addScale = Tween<double>(begin: 1.0, end: 0.92).animate(
      CurvedAnimation(parent: _addController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _addController.dispose();
    super.dispose();
  }

  void _openDetail(BuildContext context) {
    if (!widget.item.isAvailable) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      useSafeArea: true,
      builder: (_) => KioskProductDetailSheet(
        item: widget.item,
        settings: widget.settings,
        isAr: widget.isAr,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name =
        widget.isAr && widget.item.nameAr.isNotEmpty
            ? widget.item.nameAr
            : widget.item.name;
    final currency = widget.settings.currency;
    final available = widget.item.isAvailable;

    return GestureDetector(
      onTapDown: available ? (_) => setState(() => _pressed = true) : null,
      onTapUp: available ? (_) {
        setState(() => _pressed = false);
        _openDetail(context);
      } : null,
      onTapCancel: () => setState(() => _pressed = false),
      child: AnimatedScale(
        scale: _pressed ? 0.96 : 1.0,
        duration: const Duration(milliseconds: 120),
        child: Container(
          color: Colors.white,
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // ── Image ──
                  Expanded(
                    flex: 5,
                    child: Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: KioskImageCacheManager.cachedImage(
                        url: widget.item.imageUrl,
                        width: 300,
                        height: 300,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                  // ── Info ──
                  Expanded(
                    flex: 3,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        mainAxisAlignment: MainAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF111827),
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '$currency ${widget.item.price.toStringAsFixed(2)}',
                            style: const TextStyle(
                              color: Color(0xFF4B5563),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              // ── Sold out overlay ──
              if (!available)
                Positioned.fill(
                  child: Container(
                    color: Colors.white.withValues(alpha: 0.6),
                    alignment: Alignment.center,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE53935),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        widget.isAr ? 'نفذ المخزون' : 'SOLD OUT',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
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

// ── Small Language Toggle (in menu top bar) ───────────────────────────────────

class _SmallLanguageToggle extends StatelessWidget {
  final bool isAr;
  const _SmallLanguageToggle({required this.isAr});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => context.read<CustomerKioskProvider>().toggleLanguage(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          isAr ? 'EN' : 'عر',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}
