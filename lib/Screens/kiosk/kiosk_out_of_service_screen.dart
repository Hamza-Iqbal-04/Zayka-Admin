// lib/Screens/kiosk/kiosk_out_of_service_screen.dart
// Clean Chowking Out of Service / Paused display.
// Preserves 4-second secret logo long-press for Manager Panel access.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import 'kiosk_brand_theme.dart';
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
    _secretTimer = Timer(const Duration(seconds: 4), _showManagerPanel);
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
        ? 'جهاز الخدمة الذاتية متوقف مؤقتاً'
        : 'Temporarily Out of Service';
    final subtitle = isAr
        ? (widget.settings.outOfServiceMessageAr.isNotEmpty
            ? widget.settings.outOfServiceMessageAr
            : 'يرجى التفضل بتقديم طلبك مباشرة عند الكاشير.')
        : (widget.settings.outOfServiceMessage.trim().isNotEmpty
            ? widget.settings.outOfServiceMessage.trim()
            : (kiosk.outOfServiceReason.isNotEmpty
                ? kiosk.outOfServiceReason
                : 'Please place your order with our team at the front counter.'));

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        backgroundColor: KioskBrandTheme.creamCanvas,
        body: SafeArea(
          child: Stack(
            children: [
              Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(28),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 580),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 36, vertical: 40),
                      decoration: BoxDecoration(
                        color: KioskBrandTheme.surfaceWhite,
                        borderRadius: BorderRadius.circular(28),
                        border: Border.all(color: KioskBrandTheme.borderSubtle),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GestureDetector(
                            onTapDown: _onLogoLongPressDown,
                            onTapUp: (_) => _onLogoLongPressCancel(),
                            onTapCancel: _onLogoLongPressCancel,
                            child: ChowkingBrandLogo(
                              settings: widget.settings,
                              height: 112,
                            ),
                          ),
                          const SizedBox(height: 24),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 7),
                            decoration: BoxDecoration(
                              color: KioskBrandTheme.primaryRedTint,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              isAr ? 'مغلق مؤقتاً' : 'KIOSK PAUSED',
                              style: const TextStyle(
                                color: KioskBrandTheme.primaryRed,
                                fontSize: 12,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.0,
                              ),
                            ),
                          ),
                          const SizedBox(height: 18),
                          Text(
                            title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: KioskBrandTheme.textPrimary,
                              fontSize: 28,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            subtitle,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: KioskBrandTheme.textSecondary,
                              fontSize: 16,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 28),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 20, vertical: 14),
                            decoration: BoxDecoration(
                              color: KioskBrandTheme.creamCanvas,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                  color: KioskBrandTheme.borderSubtle),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.point_of_sale_rounded,
                                  color: KioskBrandTheme.primaryRed,
                                  size: 22,
                                ),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    isAr
                                        ? 'فريقنا جاهز لخدمتك عند الكاشير'
                                        : 'Our cashiers are ready to serve you at the counter',
                                    style: const TextStyle(
                                      color: KioskBrandTheme.textPrimary,
                                      fontSize: 14,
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
              ),
              PositionedDirectional(
                top: 20,
                end: 20,
                child: TextButton.icon(
                  onPressed: () => kiosk.toggleLanguage(),
                  icon: const Icon(
                    Icons.language_rounded,
                    color: KioskBrandTheme.textSecondary,
                  ),
                  label: Text(
                    isAr ? 'English' : 'العربية',
                    style: const TextStyle(
                      color: KioskBrandTheme.textPrimary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    backgroundColor: KioskBrandTheme.surfaceWhite,
                    side: const BorderSide(color: KioskBrandTheme.borderSubtle),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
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
