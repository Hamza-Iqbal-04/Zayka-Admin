// lib/Screens/kiosk/kiosk_out_of_service_screen.dart
// McDonald's Out of Service display:
// Shown when branch is closed or kiosk is put into maintenance/cleaning mode.
// Secret long-press or corner-tap triggers the Manager Panel.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import 'kiosk_manager_panel_dialog.dart';

class KioskOutOfServiceScreen extends StatefulWidget {
  final KioskSettings settings;
  final VoidCallback onExitConfirmed;

  const KioskOutOfServiceScreen({
    super.key,
    required this.settings,
    required this.onExitConfirmed,
  });

  @override
  State<KioskOutOfServiceScreen> createState() =>
      _KioskOutOfServiceScreenState();
}

class _KioskOutOfServiceScreenState extends State<KioskOutOfServiceScreen> {
  Timer? _secretTimer;

  void _onLogoLongPressDown(TapDownDetails _) {
    _secretTimer = Timer(const Duration(seconds: 4), () {
      _showManagerPanel();
    });
  }

  void _onLogoLongPressCancel() {
    _secretTimer?.cancel();
  }

  void _showManagerPanel() {
    _secretTimer?.cancel();
    KioskManagerPanelDialog.show(context).then((exitConfirmed) {
      if (exitConfirmed == true && mounted) {
        widget.onExitConfirmed();
      }
    });
  }

  @override
  void dispose() {
    _secretTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kiosk = context.watch<CustomerKioskProvider>();
    final isAr = kiosk.isArabic;
    final title = isAr
        ? 'جهاز الخدمة الذاتية مغلق مؤقتاً'
        : 'This Kiosk is Temporarily Out of Service';
    final subtitle = isAr
        ? (widget.settings.outOfServiceMessageAr.isNotEmpty
            ? widget.settings.outOfServiceMessageAr
            : 'يرجى التفضل بتقديم طلبك مباشرة عند كاونتر الاستقبال')
        : (kiosk.outOfServiceReason.isNotEmpty
            ? kiosk.outOfServiceReason
            : 'Please place your order with a cashier at the front counter.');

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        backgroundColor: const Color(0xFF1E1E1E),
        body: SafeArea(
          child: Stack(
          children: [
            // Center Maintenance Content
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // Secret Manager Logo trigger
                      GestureDetector(
                        onTapDown: _onLogoLongPressDown,
                        onTapUp: (_) => _onLogoLongPressCancel(),
                        onTapCancel: _onLogoLongPressCancel,
                        child: Container(
                          width: 130,
                          height: 130,
                          decoration: BoxDecoration(
                            color: const Color(0xFFDA291C).withValues(alpha: 0.15),
                            shape: BoxShape.circle,
                            border: Border.all(
                                color: const Color(0xFFDA291C), width: 3),
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.storefront_rounded,
                              size: 68,
                              color: Color(0xFFDA291C), // McDonald's Red
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 36),

                      // Notice Pill
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFBC0D).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                              color: const Color(0xFFFFBC0D), width: 1.5),
                        ),
                        child: Text(
                          isAr ? 'صيانة / تنظيف' : 'PAUSED FOR MAINTENANCE',
                          style: const TextStyle(
                            color: Color(0xFFFFBC0D),
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.2,
                          ),
                        ),
                      ),

                      const SizedBox(height: 24),

                      // Title
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 32,
                          fontWeight: FontWeight.w900,
                          height: 1.2,
                        ),
                      ),

                      const SizedBox(height: 16),

                      // Subtitle
                      Text(
                        subtitle,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.75),
                          fontSize: 18,
                          fontWeight: FontWeight.w400,
                          height: 1.4,
                        ),
                      ),

                      const SizedBox(height: 48),

                      // Front counter direction card
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 18),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                              color: Colors.white.withValues(alpha: 0.15)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isAr
                                  ? Icons.arrow_back_rounded
                                  : Icons.arrow_forward_rounded,
                              color: const Color(0xFFF59E0B),
                              size: 28,
                            ),
                            const SizedBox(width: 16),
                            Flexible(
                              child: Text(
                                isAr
                                    ? 'الكاونتر في خدمتكم الآن'
                                    : 'Cashiers ready to serve you at counter',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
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

            // Top language switch (directional for RTL)
            PositionedDirectional(
              top: 20,
              end: 20,
              child: TextButton.icon(
                onPressed: () => kiosk.toggleLanguage(),
                icon: const Icon(Icons.language_rounded, color: Colors.white70),
                label: Text(
                  isAr ? 'English' : 'العربية',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  backgroundColor: Colors.white.withValues(alpha: 0.1),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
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
