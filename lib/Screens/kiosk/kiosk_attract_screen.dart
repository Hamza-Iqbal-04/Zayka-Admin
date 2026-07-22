// lib/Screens/kiosk/kiosk_attract_screen.dart
// Kiosk idle / attract screen — shown when no customer session is active.
// Rich animated UI: gradient, pulsing CTA, live clock, bilingual welcome.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';

class KioskAttractScreen extends StatefulWidget {
  final KioskSettings settings;
  final VoidCallback onTap;
  final VoidCallback onManagerLongPress;

  const KioskAttractScreen({
    super.key,
    required this.settings,
    required this.onTap,
    required this.onManagerLongPress,
  });

  @override
  State<KioskAttractScreen> createState() => _KioskAttractScreenState();
}

class _KioskAttractScreenState extends State<KioskAttractScreen>
    with TickerProviderStateMixin {
  // ── Animations ─────────────────────────────────────────────────────────────
  late final AnimationController _pulseController;
  late final AnimationController _fadeController;
  late final AnimationController _gradientController;
  late final Animation<double> _pulseAnim;
  late final Animation<double> _fadeAnim;
  late final Animation<double> _gradientAnim;

  // ── Clock ──────────────────────────────────────────────────────────────────
  Timer? _clockTimer;
  String _timeString = '';
  String _dateString = '';

  // ── Manager long-press ────────────────────────────────────────────────────
  Timer? _longPressTimer;

  @override
  void initState() {
    super.initState();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);

    _gradientController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..repeat();

    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );

    _pulseAnim = Tween<double>(begin: 1.0, end: 1.06).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _fadeAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _fadeController, curve: Curves.easeOut),
    );

    _gradientAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _gradientController, curve: Curves.linear),
    );

    _fadeController.forward();
    _updateClock();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) => _updateClock());
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _fadeController.dispose();
    _gradientController.dispose();
    _clockTimer?.cancel();
    _longPressTimer?.cancel();
    super.dispose();
  }

  void _updateClock() {
    if (!mounted) return;
    final now = DateTime.now();
    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    final second = now.second.toString().padLeft(2, '0');
    final weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    setState(() {
      _timeString = '$hour:$minute:$second';
      _dateString = '${weekdays[now.weekday - 1]}, ${now.day} ${months[now.month - 1]} ${now.year}';
    });
  }

  // ── Manager 3-finger 3-second press ───────────────────────────────────────

  void _onManagerTapDown(TapDownDetails _) {
    _longPressTimer = Timer(const Duration(seconds: 3), () {
      widget.onManagerLongPress();
    });
  }

  void _onManagerTapUp(TapUpDetails _) {
    _longPressTimer?.cancel();
  }

  void _onManagerTapCancel() {
    _longPressTimer?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final title = isAr ? widget.settings.welcomeTitleAr : widget.settings.welcomeTitle;
    final subtitle = isAr ? widget.settings.welcomeSubtitleAr : widget.settings.welcomeSubtitle;

    return GestureDetector(
      onTap: widget.onTap,
      child: Container(
        width: double.infinity,
        height: double.infinity,
        color: Colors.white,
        child: FadeTransition(
          opacity: _fadeAnim,
          child: Directionality(
            textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
            child: Stack(
              children: [
                // Main content
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // ── Logo ──
                        _buildLogo(),
                        const SizedBox(height: 36),

                        // ── Welcome title ──
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Color(0xFF111827),
                            fontSize: 48,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.5,
                            height: 1.1,
                          ),
                        ),
                        const SizedBox(height: 12),

                        // ── Subtitle ──
                        Text(
                          subtitle,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Color(0xFF4B5563),
                            fontSize: 20,
                            fontWeight: FontWeight.w400,
                            letterSpacing: 0.3,
                          ),
                        ),
                        const SizedBox(height: 64),

                        // ── Pulsing CTA ──
                        ScaleTransition(
                          scale: _pulseAnim,
                          child: _buildTapButton(isAr),
                        ),
                        const SizedBox(height: 48),

                        // ── Clock ──
                        Column(
                          children: [
                            Text(
                              _timeString,
                              style: const TextStyle(
                                color: Color(0xFF111827),
                                fontSize: 32,
                                fontWeight: FontWeight.w300,
                                letterSpacing: 4,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _dateString,
                              style: const TextStyle(
                                color: Color(0xFF6B7280),
                                fontSize: 14,
                                letterSpacing: 1,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

                // ── Language toggle (top-right) ──
                Positioned(
                  top: 24,
                  right: 24,
                  child: _LanguageToggleButton(),
                ),

                // ── Manager exit icon (top-left) ──
                Positioned(
                  top: 24,
                  left: 24,
                  child: GestureDetector(
                    onTapDown: _onManagerTapDown,
                    onTapUp: _onManagerTapUp,
                    onTapCancel: _onManagerTapCancel,
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: const BoxDecoration(
                        color: Color(0xFFF3F4F6),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.lock_rounded, color: Color(0xFF6B7280), size: 24),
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

  Widget _buildLogo() {
    final logoUrl = widget.settings.logoUrl;
    if (logoUrl != null && logoUrl.isNotEmpty) {
      return Container(
        width: 120,
        height: 120,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF4F8EF7).withValues(alpha: 0.4),
              blurRadius: 40,
              spreadRadius: 8,
            ),
          ],
        ),
        child: ClipOval(
          child: KioskImageCacheManager.cachedImage(
            url: logoUrl,
            width: 120,
            height: 120,
            fit: BoxFit.cover,
          ),
        ),
      );
    }

    // Fallback icon logo
    return Container(
      width: 110,
      height: 110,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF4F8EF7), Color(0xFF9B59B6)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF4F8EF7).withValues(alpha: 0.5),
            blurRadius: 40,
            spreadRadius: 8,
          ),
        ],
      ),
      child: const Icon(Icons.restaurant_rounded, size: 56, color: Colors.white),
    );
  }

  Widget _buildTapButton(bool isAr) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 20),
      decoration: BoxDecoration(
        color: const Color(0xFF4F8EF7), // Solid blue
        borderRadius: BorderRadius.circular(50),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF4F8EF7).withValues(alpha: 0.6),
            blurRadius: 32,
            spreadRadius: 0,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.touch_app_rounded, color: Colors.white, size: 28),
          const SizedBox(width: 14),
          Text(
            isAr ? 'اضغط للطلب' : 'TAP TO ORDER',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w900,
              letterSpacing: 2,
            ),
          ),
        ],
      ),
    );
  }


}

// ── Language Toggle Button ────────────────────────────────────────────────────

class _LanguageToggleButton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    return GestureDetector(
      onTap: () => context.read<CustomerKioskProvider>().toggleLanguage(),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: const Color(0xFFE5E7EB)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              isAr ? '🇸🇦' : '🇬🇧',
              style: const TextStyle(fontSize: 18),
            ),
            const SizedBox(width: 8),
            Text(
              isAr ? 'English' : 'عربي',
              style: const TextStyle(
                color: Color(0xFF111827),
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
