// lib/Screens/kiosk/kiosk_attract_screen.dart
// Authentic Chowking Customer Self-Service Kiosk Attract Screen:
// Bright culinary palette, real Chowking logo, live moving offers/combos carousel
// driven by Firestore (combos -> promoSales -> featured menu items), and a single
// unmistakable "ORDER NOW" call to action.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/TimeUtils.dart';
import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import 'kiosk_brand_theme.dart';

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

class _KioskAttractScreenState extends State<KioskAttractScreen> {
  final PageController _pageController = PageController();
  Timer? _clockTimer;
  Timer? _carouselTimer;
  Timer? _logoTapResetTimer;

  Stream<List<KioskShowcaseSlide>>? _slidesStream;
  String _slidesKey = '';
  int _slideCount = 0;
  int _currentSlide = 0;

  String _timeString = '';
  String _dateString = '';
  int _logoTapCount = 0;

  @override
  void initState() {
    super.initState();
    _ensureSlidesStream();
    _updateClock();
    _clockTimer =
        Timer.periodic(const Duration(seconds: 30), (_) => _updateClock());
    _startCarouselTimer();
  }

  @override
  void didUpdateWidget(covariant KioskAttractScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ensureSlidesStream();
  }

  void _ensureSlidesStream() {
    final nextKey =
        '${widget.branchIds.join(",")}|${widget.settings.currency}';
    if (nextKey == _slidesKey && _slidesStream != null) return;
    _slidesKey = nextKey;
    _slidesStream = CustomerKioskService.instance.watchShowcaseSlides(
      branchIds: widget.branchIds,
      currency: widget.settings.currency,
    );
  }

  void _startCarouselTimer() {
    _carouselTimer?.cancel();
    _carouselTimer = Timer.periodic(const Duration(milliseconds: 4500), (_) {
      if (!mounted || _slideCount <= 1 || !_pageController.hasClients) return;
      final next = (_currentSlide + 1) % _slideCount;
      _pageController.animateToPage(
        next,
        duration: const Duration(milliseconds: 520),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    _clockTimer?.cancel();
    _carouselTimer?.cancel();
    _logoTapResetTimer?.cancel();
    super.dispose();
  }

  void _updateClock() {
    if (!mounted) return;
    final now = TimeUtils.nowQatar();
    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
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
      'Dec',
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

  void _startOrder(CustomerKioskProvider kiosk) {
    if (widget.onSelectOrderType != null) {
      widget.onSelectOrderType!(KioskOrderType.takeaway);
    } else {
      kiosk.setOrderType(KioskOrderType.takeaway);
      widget.onTap();
    }
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final hPad = screenWidth < 700 ? 18.0 : 32.0;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: ColoredBox(
        color: KioskBrandTheme.creamCanvas,
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 20),
            child: Column(
              children: [
                // ── Top Brand & Language Header ──
                _buildHeader(kiosk, isAr),

                const SizedBox(height: 16),

                // ── Full-Height Dynamic Moving Offers Carousel ──
                Expanded(
                  child: _buildOffersCarousel(kiosk, isAr),
                ),

                const SizedBox(height: 20),

                // ── Single Clean Order CTA Dock ──
                _buildOrderDock(kiosk, isAr),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(CustomerKioskProvider kiosk, bool isAr) {
    return Row(
      children: [
        // Chowking Logo (5-tap secret manager panel trigger preserved)
        GestureDetector(
          onTap: _handleLogoTap,
          behavior: HitTestBehavior.opaque,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ChowkingBrandLogo(
                settings: widget.settings,
                height: 52,
                showWordmark: true,
              ),
            ],
          ),
        ),
        const Spacer(),
        if (_timeString.isNotEmpty) ...[
          Text(
            '$_timeString  ·  $_dateString',
            style: const TextStyle(
              color: KioskBrandTheme.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 16),
        ],
        Container(
          decoration: BoxDecoration(
            color: KioskBrandTheme.surfaceMuted,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: KioskBrandTheme.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _LangOption(
                label: 'EN',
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
    );
  }

  Widget _buildOffersCarousel(CustomerKioskProvider kiosk, bool isAr) {
    return StreamBuilder<List<KioskShowcaseSlide>>(
      stream: _slidesStream,
      builder: (context, snapshot) {
        final slides = snapshot.data ?? const <KioskShowcaseSlide>[];

        if (slides.isEmpty) {
          _slideCount = 0;
          return _buildBrandedFallbackHero(kiosk, isAr);
        }

        if (_slideCount != slides.length) {
          _slideCount = slides.length;
          if (_currentSlide >= _slideCount) {
            _currentSlide = 0;
          }
        }

        return Column(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: Container(
                  decoration: BoxDecoration(
                    color: KioskBrandTheme.surfaceWhite,
                    border: Border.all(color: KioskBrandTheme.borderSubtle),
                    borderRadius: BorderRadius.circular(28),
                  ),
                  child: PageView.builder(
                    controller: _pageController,
                    itemCount: slides.length,
                    onPageChanged: (index) {
                      setState(() => _currentSlide = index);
                      _startCarouselTimer();
                    },
                    itemBuilder: (context, index) {
                      final slide = slides[index];
                      return _OfferCarouselSlide(
                        slide: slide,
                        isAr: isAr,
                        onTap: () => _startOrder(kiosk),
                      );
                    },
                  ),
                ),
              ),
            ),
            if (slides.length > 1) ...[
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(slides.length, (idx) {
                  final active = idx == _currentSlide;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: active ? 28 : 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: active
                          ? KioskBrandTheme.primaryRed
                          : KioskBrandTheme.borderSubtle,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  );
                }),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildBrandedFallbackHero(CustomerKioskProvider kiosk, bool isAr) {
    final title =
        isAr ? widget.settings.welcomeTitleAr : widget.settings.welcomeTitle;
    final subtitle = isAr
        ? widget.settings.welcomeSubtitleAr
        : widget.settings.welcomeSubtitle;

    return GestureDetector(
      onTap: () => _startOrder(kiosk),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
        decoration: BoxDecoration(
          color: KioskBrandTheme.surfaceWhite,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: KioskBrandTheme.borderSubtle),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ChowkingBrandLogo(settings: widget.settings, height: 148),
            const SizedBox(height: 24),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: KioskBrandTheme.textPrimary,
                fontSize: 34,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: KioskBrandTheme.textSecondary,
                fontSize: 18,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOrderDock(CustomerKioskProvider kiosk, bool isAr) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 920),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (widget.settings.allowAccessibilityMode) ...[
                Material(
                  color: kiosk.isAccessibilityMode
                      ? KioskBrandTheme.primaryRedTint
                      : KioskBrandTheme.surfaceWhite,
                  borderRadius: BorderRadius.circular(18),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(18),
                    onTap: () => kiosk.toggleAccessibilityMode(),
                    child: Container(
                      height: 74,
                      width: 74,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: kiosk.isAccessibilityMode
                              ? KioskBrandTheme.primaryRed
                              : KioskBrandTheme.borderSubtle,
                          width: kiosk.isAccessibilityMode ? 2 : 1,
                        ),
                      ),
                      child: Icon(
                        Icons.accessible_forward_rounded,
                        size: 30,
                        color: kiosk.isAccessibilityMode
                            ? KioskBrandTheme.primaryRed
                            : KioskBrandTheme.textSecondary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: SizedBox(
                  height: 74,
                  child: ElevatedButton(
                    key: const Key('kiosk_start_order_button'),
                    onPressed: () => _startOrder(kiosk),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: KioskBrandTheme.primaryRed,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          isAr ? 'اطلب الآن' : 'ORDER NOW',
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.0,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Icon(
                          isAr
                              ? Icons.arrow_back_rounded
                              : Icons.arrow_forward_rounded,
                          size: 28,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            isAr
                ? 'اطلب من هنا  ·  ادفع عند الكاشير  ·  يُحضّر طازجاً لك'
                : 'Order here  ·  Pay at the cashier  ·  Freshly prepared for you',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: KioskBrandTheme.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _OfferCarouselSlide extends StatelessWidget {
  final KioskShowcaseSlide slide;
  final bool isAr;
  final VoidCallback onTap;

  const _OfferCarouselSlide({
    required this.slide,
    required this.isAr,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final title = isAr ? slide.titleAr : slide.title;
    final subtitle = isAr ? slide.subtitleAr : slide.subtitle;
    final badge = isAr ? slide.badgeAr : slide.badgeEn;
    final isOffer = slide.type == KioskShowcaseSlideType.combo ||
        slide.type == KioskShowcaseSlideType.promo;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Stack(
        fit: StackFit.expand,
        children: [
          KioskImageCacheManager.cachedImage(
            url: slide.imageUrl,
            fit: BoxFit.cover,
          ),
          // Clean bottom scrim only — preserves appetizing food photography
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 220,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.72),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 28,
            right: 28,
            bottom: 24,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                          color: isOffer
                              ? KioskBrandTheme.primaryRed
                              : KioskBrandTheme.primaryRed,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(
                            color: isOffer
                                ? KioskBrandTheme.textPrimary
                                : Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.8,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 30,
                          fontWeight: FontWeight.w900,
                          height: 1.1,
                        ),
                      ),
                      if (subtitle.trim().isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.86),
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (slide.priceLabel != null) ...[
                  const SizedBox(width: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 10),
                    decoration: BoxDecoration(
                      color: KioskBrandTheme.surfaceWhite,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (slide.originalPriceLabel != null)
                          Text(
                            slide.originalPriceLabel!,
                            style: const TextStyle(
                              color: KioskBrandTheme.textMuted,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              decoration: TextDecoration.lineThrough,
                            ),
                          ),
                        Text(
                          slide.priceLabel!,
                          style: const TextStyle(
                            color: KioskBrandTheme.primaryRed,
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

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
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(
          color:
              isSelected ? KioskBrandTheme.primaryRed : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            color:
                isSelected ? Colors.white : KioskBrandTheme.textSecondary,
            fontSize: 13,
            fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
