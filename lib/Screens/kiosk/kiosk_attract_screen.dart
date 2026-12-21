// lib/Screens/kiosk/kiosk_attract_screen.dart
// Enterprise QSR Touchscreen Attract / Welcome Screen:
// Clean high-contrast typography, live store clock, dual-language picker,
// real menu dish showcase carousel, and instant tactile "Eat In" / "Take Out" launch pads.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';

class KioskAttractScreen extends StatefulWidget {
  final KioskSettings settings;
  final List<String> branchIds;
  final VoidCallback onTap;
  final void Function(KioskOrderType type)? onSelectOrderType;
  final VoidCallback onManagerLongPress;

  const KioskAttractScreen({
    super.key,
    required this.settings,
    this.branchIds = const [],
    required this.onTap,
    this.onSelectOrderType,
    required this.onManagerLongPress,
  });

  @override
  State<KioskAttractScreen> createState() => _KioskAttractScreenState();
}

class _KioskAttractScreenState extends State<KioskAttractScreen>
    with TickerProviderStateMixin {
  late final AnimationController _fadeController;
  late final Animation<double> _fadeAnim;

  Timer? _clockTimer;
  String _timeString = '';
  String _dateString = '';
  int _logoTapCount = 0;
  Timer? _logoTapResetTimer;
  Timer? _dishCarouselTimer;
  int _currentDishIndex = 0;

  @override
  void initState() {
    super.initState();

    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );

    _fadeAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _fadeController, curve: Curves.easeOut),
    );

    _fadeController.forward();
    _updateClock();
    _clockTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _updateClock());

    // Auto-advance dish showcase every 4 seconds
    _dishCarouselTimer =
        Timer.periodic(const Duration(seconds: 4), (_) {
      if (mounted) {
        setState(() {
          _currentDishIndex++;
        });
      }
    });
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _clockTimer?.cancel();
    _logoTapResetTimer?.cancel();
    _dishCarouselTimer?.cancel();
    super.dispose();
  }

  void _updateClock() {
    if (!mounted) return;
    final now = DateTime.now();
    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    final weekdays = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday'
    ];
    final months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    setState(() {
      _timeString = '$hour:$minute';
      _dateString =
          '${weekdays[now.weekday - 1]}, ${now.day} ${months[now.month - 1]}';
    });
  }

  void _handleLogoTap() {
    _logoTapCount++;
    _logoTapResetTimer?.cancel();
    _logoTapResetTimer = Timer(const Duration(seconds: 2), () {
      _logoTapCount = 0;
    });

    if (_logoTapCount >= 5) {
      _logoTapCount = 0;
      widget.onManagerLongPress();
    }
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final title =
        isAr ? widget.settings.welcomeTitleAr : widget.settings.welcomeTitle;
    final subtitle = isAr
        ? widget.settings.welcomeSubtitleAr
        : widget.settings.welcomeSubtitle;

    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: double.infinity,
        height: double.infinity,
        color: const Color(0xFF0F1216), // Deep Architectural Slate
        child: FadeTransition(
          opacity: _fadeAnim,
          child: Directionality(
            textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
            child: Stack(
              children: [
                // ── Subtle Background Architectural Grid / Framing ──
                Positioned.fill(
                  child: CustomPaint(
                    painter: _ArchitecturalPatternPainter(),
                  ),
                ),

                // ── Main Centered Screen Column ──
                Positioned.fill(
                  child: SafeArea(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: MediaQuery.sizeOf(context).width < 700 ? 18 : 36,
                        vertical: MediaQuery.sizeOf(context).width < 700 ? 14 : 22,
                      ),
                      child: Column(
                      children: [
                        // ── Top Header Bar ──
                        _buildTopHeader(kiosk, isAr),

                        const SizedBox(height: 20),

                        // ── Live Featured Culinary Showcase ──
                        Expanded(
                          flex: 5,
                          child: _buildCulinaryShowcase(isAr),
                        ),

                        const SizedBox(height: 20),

                        // ── Welcome Headings ──
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 36,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              subtitle,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.7),
                                fontSize: 18,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 24),

                        // ── Instant Dining Mode Launch Cards (Eat In vs Take Out) ──
                        _buildDiningActionCards(kiosk, isAr),

                        const SizedBox(height: 20),

                        // ── Accessibility & Trust Footer ──
                        _buildFooter(kiosk, isAr),
                      ],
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

  // ── Top Header Bar ──────────────────────────────────────────────────────────

  Widget _buildTopHeader(CustomerKioskProvider kiosk, bool isAr) {
    final logoUrl = widget.settings.logoUrl?.trim() ?? '';
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 12,
      children: [
        // Brand Monogram / Logo with 5-tap Manager Trigger
        GestureDetector(
          onTap: _handleLogoTap,
          behavior: HitTestBehavior.opaque,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: logoUrl.isNotEmpty
                      ? Colors.white
                      : const Color(0xFFDC2626),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.3),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: logoUrl.isNotEmpty
                    ? Image.network(
                        logoUrl,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const Icon(
                          Icons.restaurant_menu_rounded,
                          color: Color(0xFFDC2626),
                          size: 26,
                        ),
                      )
                    : const Center(
                        child: Icon(Icons.restaurant_menu_rounded,
                            color: Colors.white, size: 26),
                      ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isAr ? 'كشك الطلب الذاتي' : 'SELF-SERVICE KIOSK',
                    style: const TextStyle(
                      color: Color(0xFFF59E0B),
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.1,
                    ),
                  ),
                  Text(
                    isAr ? 'اطلب واستلم بسهولة' : 'Touch Screen To Order',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.9),
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Clock & Language Switcher
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            // Live Clock Pill
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.12),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.access_time_rounded,
                      color: Color(0xFFF59E0B), size: 16),
                  const SizedBox(width: 6),
                  Text(
                    '$_timeString  •  $_dateString',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.9),
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),

            // Bilingual Selector Pill
            Container(
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.16),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _LangOption(
                    label: 'English',
                    isSelected: !isAr,
                    onTap: () => kiosk.setLanguage(KioskLanguage.english),
                  ),
                  _LangOption(
                    label: 'العربية',
                    isSelected: isAr,
                    onTap: () => kiosk.setLanguage(KioskLanguage.arabic),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Live Featured Culinary Showcase ────────────────────────────────────────

  Widget _buildCulinaryShowcase(bool isAr) {
    if (widget.branchIds.isEmpty) {
      return _buildFallbackHeroBanner(isAr);
    }

    return StreamBuilder<List<KioskMenuItem>>(
      stream: CustomerKioskService.instance.watchMenuItems(
        branchIds: widget.branchIds,
      ),
      builder: (context, snapshot) {
        final items = snapshot.data ?? [];
        final itemsWithImages = items
            .where((i) =>
                i.imageUrl != null &&
                i.imageUrl!.isNotEmpty &&
                i.isAvailable)
            .toList();

        if (itemsWithImages.isEmpty) {
          return _buildFallbackHeroBanner(isAr);
        }

        final activeIndex = _currentDishIndex % itemsWithImages.length;
        final dish = itemsWithImages[activeIndex];
        final dishName =
            isAr && dish.nameAr.isNotEmpty ? dish.nameAr : dish.name;
        final currency = widget.settings.currency;

        return ClipRRect(
          borderRadius: BorderRadius.circular(28),
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: const Color(0xFF181B20),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.1),
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Dish Image with subtle gradient
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 600),
                  child: SizedBox(
                    key: ValueKey(dish.id),
                    width: double.infinity,
                    height: double.infinity,
                    child: KioskImageCacheManager.cachedImage(
                      url: dish.imageUrl,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),

                // Editorial Gradient Overlay
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.4),
                          Colors.black.withValues(alpha: 0.88),
                        ],
                        stops: const [0.3, 0.65, 1.0],
                      ),
                    ),
                  ),
                ),

                // Dish Info Pill on bottom
                Positioned(
                  bottom: 24,
                  left: 28,
                  right: 28,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFBC0D),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                isAr ? 'طبق مميز' : 'POPULAR CHOICE',
                                style: const TextStyle(
                                  color: Color(0xFF121212),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.8,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              dishName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 26,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            if (dish.calories.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                dish.calories,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.7),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      // Price Badge
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 18, vertical: 10),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Text(
                          '$currency ${dish.price.toStringAsFixed(2)}',
                          style: const TextStyle(
                            color: Color(0xFF111827),
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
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
      },
    );
  }

  Widget _buildFallbackHeroBanner(bool isAr) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF181B20),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.1),
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.touch_app_rounded,
                size: 38,
                color: Color(0xFFFFBC0D),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              isAr ? 'وجبات طازجة تُعد لأجلك' : 'Freshly Prepared For You',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isAr
                  ? 'المس الشاشة للاطلاع على القائمة الكاملة'
                  : 'Touch anywhere to view our full menu',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.6),
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Instant Dining Mode Launch Cards (Eat In vs Take Out) ──────────────────

  Widget _buildDiningActionCards(CustomerKioskProvider kiosk, bool isAr) {
    final showDineIn = widget.settings.supportsDineIn;
    final showTakeaway = widget.settings.supportsTakeaway;

    final dineInCard = showDineIn
        ? _ActionCard(
            title: isAr ? 'تناول هنا' : 'EAT IN',
            subtitle: isAr ? 'تناول وجبتك بالمطعم' : 'Eat inside restaurant',
            icon: Icons.restaurant_rounded,
            accentColor: const Color(0xFFDC2626),
            onTap: () {
              if (widget.onSelectOrderType != null) {
                widget.onSelectOrderType!(KioskOrderType.dineIn);
              } else {
                kiosk.setOrderType(KioskOrderType.dineIn);
                kiosk.goToPage(KioskPage.menu);
              }
            },
          )
        : null;

    final takeOutCard = showTakeaway
        ? _ActionCard(
            title: isAr ? 'طلب خارجي' : 'TAKE OUT',
            subtitle: isAr ? 'تغليف واستلام فوري' : 'Packaged to go',
            icon: Icons.shopping_bag_outlined,
            accentColor: const Color(0xFFF59E0B),
            textColor: const Color(0xFF111827),
            isGold: true,
            onTap: () {
              if (widget.onSelectOrderType != null) {
                widget.onSelectOrderType!(KioskOrderType.takeaway);
              } else {
                kiosk.setOrderType(KioskOrderType.takeaway);
                kiosk.goToPage(KioskPage.menu);
              }
            },
          )
        : null;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 820),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 680;
          if (isNarrow) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (dineInCard != null) dineInCard,
                if (dineInCard != null && takeOutCard != null)
                  const SizedBox(height: 14),
                if (takeOutCard != null) takeOutCard,
              ],
            );
          }
          return Row(
            children: [
              if (dineInCard != null) Expanded(child: dineInCard),
              if (dineInCard != null && takeOutCard != null)
                const SizedBox(width: 20),
              if (takeOutCard != null) Expanded(child: takeOutCard),
            ],
          );
        },
      ),
    );
  }

  // ── Accessibility & Trust Footer ──────────────────────────────────────────

  Widget _buildFooter(CustomerKioskProvider kiosk, bool isAr) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 8,
      children: [
        // Reachability Toggle (ADA Wheelchair button)
        if (widget.settings.allowAccessibilityMode)
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => kiosk.toggleAccessibilityMode(),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: kiosk.isAccessibilityMode
                    ? const Color(0xFFFEE2E2)
                    : Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: kiosk.isAccessibilityMode
                      ? const Color(0xFFDC2626)
                      : Colors.white.withValues(alpha: 0.15),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.accessible_forward_rounded,
                    size: 20,
                    color: kiosk.isAccessibilityMode
                        ? const Color(0xFFDC2626)
                        : Colors.white70,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    isAr ? 'إمكانية الوصول' : 'Accessibility',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: kiosk.isAccessibilityMode
                          ? const Color(0xFFDC2626)
                          : Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // Quality & Cleanliness Indicator
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: Color(0xFF16A34A),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                isAr
                    ? 'طلب رقمي سريع • ادفع عند الكاونتر أو للنادل'
                    : 'Fast Digital Ordering • Pay at Counter or Waiter',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.5),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),

        // Staff Help Prompt
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.help_outline_rounded,
                size: 16, color: Colors.white.withValues(alpha: 0.5)),
            const SizedBox(width: 6),
            Text(
              isAr ? 'بحاجة لمساعدة؟ اسأل فريقنا' : 'Need help? Ask staff',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ── Action Card Widget ────────────────────────────────────────────────────────

class _ActionCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accentColor;
  final Color? textColor;
  final bool isGold;
  final VoidCallback onTap;

  const _ActionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accentColor,
    this.textColor,
    this.isGold = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          height: 94,
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          decoration: BoxDecoration(
            color: isGold ? const Color(0xFFFFBC0D) : const Color(0xFF1E2228),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: isGold
                  ? const Color(0xFFFFBC0D)
                  : Colors.white.withValues(alpha: 0.16),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: isGold
                    ? const Color(0xFFFFBC0D).withValues(alpha: 0.25)
                    : Colors.black.withValues(alpha: 0.2),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: isGold
                      ? const Color(0xFF111827)
                      : accentColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Center(
                  child: Icon(
                    icon,
                    size: 28,
                    color: isGold ? const Color(0xFFFFBC0D) : accentColor,
                  ),
                ),
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.8,
                        color: isGold
                            ? const Color(0xFF111827)
                            : Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isGold
                            ? const Color(0xFF374151)
                            : Colors.white.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 18,
                color: isGold
                    ? const Color(0xFF111827)
                    : Colors.white.withValues(alpha: 0.4),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Language Option Pill ──────────────────────────────────────────────────────

class _LangOption extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _LangOption({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFBC0D) : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? const Color(0xFF121212) : Colors.white70,
            fontSize: 13,
            fontWeight: isSelected ? FontWeight.w900 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

// ── Architectural Background Subtle Pattern Painter ──────────────────────────

class _ArchitecturalPatternPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.015)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    const double step = 64.0;
    for (double x = 0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
