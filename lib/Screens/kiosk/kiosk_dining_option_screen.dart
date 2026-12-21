// lib/Screens/kiosk/kiosk_dining_option_screen.dart
// Iconic McDonald's "Eat In" vs "Take Out" screen.
// Direct touch-first cards with high contrast, haptic visual feedback, and bilingual support.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';

class KioskDiningOptionScreen extends StatefulWidget {
  final KioskSettings settings;
  const KioskDiningOptionScreen({super.key, required this.settings});

  @override
  State<KioskDiningOptionScreen> createState() =>
      _KioskDiningOptionScreenState();
}

class _KioskDiningOptionScreenState extends State<KioskDiningOptionScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animController;
  late final Animation<double> _fadeAnim;
  late final Animation<Offset> _slideAnim;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _fadeAnim = CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _slideAnim = Tween<Offset>(
      begin: const Offset(0, 0.06),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _animController, curve: Curves.easeOutCubic));

    _animController.forward();
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  void _selectOption(KioskOrderType type) {
    final kiosk = context.read<CustomerKioskProvider>();
    kiosk.setOrderType(type);
    kiosk.goToPage(KioskPage.menu);
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        backgroundColor: const Color(0xFF1E1E1E), // Deep QSR Charcoal
        body: SafeArea(
          child: FadeTransition(
            opacity: _fadeAnim,
            child: SlideTransition(
              position: _slideAnim,
              child: LayoutBuilder(
                builder: (context, outerConstraints) => SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: outerConstraints.maxHeight),
                    child: IntrinsicHeight(
                      child: Column(
                children: [
                  // ── Top Bar ──
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 32, vertical: 24),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        // Back to attract
                        Material(
                          color: Colors.white.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(16),
                          child: InkWell(
                            onTap: () => kiosk.goToPage(KioskPage.attract),
                            borderRadius: BorderRadius.circular(16),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 20, vertical: 12),
                              child: Row(
                                children: [
                                  Icon(
                                    isAr
                                        ? Icons.arrow_forward_ios_rounded
                                        : Icons.arrow_back_ios_new_rounded,
                                    color: Colors.white,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    isAr ? 'رجوع' : 'Back',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                        // Language Toggle
                        Material(
                          color: const Color(0xFFFFBC0D), // McDonald's Golden Yellow
                          borderRadius: BorderRadius.circular(16),
                          child: InkWell(
                            onTap: () => kiosk.toggleLanguage(),
                            borderRadius: BorderRadius.circular(16),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 22, vertical: 12),
                              child: Text(
                                isAr ? 'English' : 'العربية',
                                style: const TextStyle(
                                  color: Color(0xFF121212),
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const Spacer(flex: 2),

                  // ── Center Question Header ──
                  Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFDA291C).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(
                              color: const Color(0xFFDA291C), width: 1.5),
                        ),
                        child: Text(
                          isAr ? 'الخطوة ١ من ٣' : 'STEP 1 OF 3',
                          style: const TextStyle(
                            color: Color(0xFFFF4D4D),
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.5,
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        isAr
                            ? 'أين ستتناول وجبتك اليوم؟'
                            : 'Where will you be eating today?',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 38,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.5,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        isAr
                            ? 'يرجى اختيار طريقة استلام الطلب لمتابعة القائمة'
                            : 'Please choose your dining preference to view our menu',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.7),
                          fontSize: 18,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),

                  const Spacer(flex: 3),

                  // ── The Two Iconic Options (Eat In vs Take Out) ──
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final isNarrow = constraints.maxWidth < 650;
                        final showEatIn = widget.settings.supportsDineIn;
                        final showTakeOut = widget.settings.supportsTakeaway;

                        if (!showEatIn && !showTakeOut) {
                          return Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              isAr
                                  ? 'لا توجد خيارات طلب مفعلة حالياً.'
                                  : 'No ordering options are enabled right now.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          );
                        }

                        return Flex(
                          direction:
                              isNarrow ? Axis.vertical : Axis.horizontal,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            // 1. Eat In
                            if (showEatIn)
                              isNarrow
                                  ? _DiningChoiceCard(
                                      icon: Icons.restaurant_rounded,
                                      title: isAr ? 'تناول هنا' : 'Eat In',
                                      subtitle: isAr
                                          ? 'استمتع بوجبتك في صالة المطعم'
                                          : 'Enjoy your meal in our dining space',
                                      badgeText: isAr ? 'تناول بالمطعم' : 'Eat In',
                                      isPrimary: true,
                                      onTap: () =>
                                          _selectOption(KioskOrderType.dineIn),
                                    )
                                  : Expanded(
                                      child: _DiningChoiceCard(
                                        icon: Icons.restaurant_rounded,
                                        title: isAr ? 'تناول هنا' : 'Eat In',
                                        subtitle: isAr
                                            ? 'استمتع بوجبتك في صالة المطعم'
                                            : 'Enjoy your meal in our dining space',
                                        badgeText: isAr ? 'تناول بالمطعم' : 'Eat In',
                                        isPrimary: true,
                                        onTap: () =>
                                            _selectOption(KioskOrderType.dineIn),
                                      ),
                                    ),
                            if (showEatIn && showTakeOut)
                              SizedBox(
                                width: isNarrow ? 0 : 32,
                                height: isNarrow ? 24 : 0,
                              ),
                            // 2. Take Out
                            if (showTakeOut)
                              isNarrow
                                  ? _DiningChoiceCard(
                                      icon: Icons.shopping_bag_rounded,
                                      title: isAr ? 'طلب سفري' : 'Take Out',
                                      subtitle: isAr
                                          ? 'وجبة مغلفة وجاهزة للاستلام'
                                          : 'Freshly packed & bagged to go',
                                      badgeText: isAr ? 'استلام سريع' : 'To Go',
                                      isPrimary: false,
                                      onTap: () =>
                                          _selectOption(KioskOrderType.takeaway),
                                    )
                                  : Expanded(
                                      child: _DiningChoiceCard(
                                        icon: Icons.shopping_bag_rounded,
                                        title: isAr ? 'طلب سفري' : 'Take Out',
                                        subtitle: isAr
                                            ? 'وجبة مغلفة وجاهزة للاستلام'
                                            : 'Freshly packed & bagged to go',
                                        badgeText: isAr ? 'استلام سريع' : 'To Go',
                                        isPrimary: false,
                                        onTap: () =>
                                            _selectOption(KioskOrderType.takeaway),
                                      ),
                                    ),
                          ],
                        );
                      },
                    ),
                  ),

                  const Spacer(flex: 4),

                  // ── Bottom Brand Accent Bar ──
                  Container(
                    width: double.infinity,
                    height: 8,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Color(0xFFDC2626),
                          Color(0xFFF59E0B),
                        ],
                      ),
                    ),
                  ),
                ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DiningChoiceCard extends StatefulWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String badgeText;
  final bool isPrimary;
  final VoidCallback onTap;

  const _DiningChoiceCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.badgeText,
    required this.isPrimary,
    required this.onTap,
  });

  @override
  State<_DiningChoiceCard> createState() => _DiningChoiceCardState();
}

class _DiningChoiceCardState extends State<_DiningChoiceCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          transform: Matrix4.diagonal3Values(
              _isHovered ? 1.03 : 1.0, _isHovered ? 1.03 : 1.0, 1.0),
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: _isHovered
                  ? const Color(0xFFFFBC0D)
                  : Colors.transparent,
              width: 3.5,
            ),
            boxShadow: [
              BoxShadow(
                color: _isHovered
                    ? const Color(0xFFFFBC0D).withValues(alpha: 0.3)
                    : Colors.black.withValues(alpha: 0.25),
                blurRadius: _isHovered ? 36 : 20,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Badge
              Align(
                alignment: AlignmentDirectional.topEnd,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: widget.isPrimary
                        ? const Color(0xFFDA291C)
                        : const Color(0xFF1E1E1E),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    widget.badgeText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Circle Icon
              Container(
                width: 100,
                height: 100,
                decoration: BoxDecoration(
                  color: widget.isPrimary
                      ? const Color(0xFFDA291C).withValues(alpha: 0.1)
                      : const Color(0xFFFFBC0D).withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Icon(
                    widget.icon,
                    size: 52,
                    color: widget.isPrimary
                        ? const Color(0xFFDA291C)
                        : const Color(0xFFD97706),
                  ),
                ),
              ),
              const SizedBox(height: 24),

              // Title
              Text(
                widget.title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF111827),
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 10),

              // Subtitle
              Text(
                widget.subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF6B7280),
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 24),

              // Tap Button Indicator
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 14),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFBC0D), // McDonald's Gold
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Center(
                  child: Text(
                    'SELECT',
                    style: TextStyle(
                      color: Color(0xFF121212),
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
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
