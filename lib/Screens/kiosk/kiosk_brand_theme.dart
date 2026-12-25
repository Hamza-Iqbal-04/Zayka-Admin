// lib/Screens/kiosk/kiosk_brand_theme.dart
// Authentic Chowking Customer Self-Service Kiosk visual design tokens & logo.

import 'package:flutter/material.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';

class KioskBrandTheme {
  KioskBrandTheme._();

  // Brand Palette (matched to assets/chowking.webp)
  static const Color primaryRed = Color(0xFFC82313);
  static const Color primaryRedDark = Color(0xFF9F1A0D);
  static const Color primaryRedTint = Color(0xFFFDF0EE);

  // Used sparingly for offer/combo badges only
  static const Color accentGold = Color(0xFFD99B26);
  static const Color accentGoldTint = Color(0xFFFCF6E8);
  static const Color accentGoldDark = Color(0xFF8C620F);

  // Light, appetizing surfaces
  static const Color creamCanvas = Color(0xFFFAF7F2);
  static const Color surfaceWhite = Color(0xFFFFFFFF);
  static const Color surfaceMuted = Color(0xFFF3EEE7);
  static const Color borderSubtle = Color(0xFFE6DFD5);

  // Typography
  static const Color textPrimary = Color(0xFF1A1614);
  static const Color textSecondary = Color(0xFF6B625B);
  static const Color textMuted = Color(0xFF9A9088);

  // Status
  static const Color successGreen = Color(0xFF15803D);
  static const Color successGreenTint = Color(0xFFEAF7EE);
  static const Color pendingAmber = Color(0xFFB45309);
  static const Color pendingAmberTint = Color(0xFFFEF3C7);

  static const String bundledLogoAsset = 'assets/chowking.webp';
}

/// Renders the authentic Chowking logo/wordmark.
/// Uses `settings.logoUrl` when explicitly configured by admin; otherwise
/// renders the bundled `assets/chowking.webp` asset.
class ChowkingBrandLogo extends StatelessWidget {
  final KioskSettings? settings;
  final double height;
  final bool showWordmark;

  const ChowkingBrandLogo({
    super.key,
    this.settings,
    this.height = 48,
    this.showWordmark = false,
  });

  @override
  Widget build(BuildContext context) {
    final remoteUrl = settings?.logoUrl?.trim() ?? '';
    final fallbackLogo = Image.asset(
      KioskBrandTheme.bundledLogoAsset,
      height: height,
      fit: BoxFit.contain,
    );
    final logoWidget = remoteUrl.isNotEmpty
        ? KioskImageCacheManager.cachedImage(
            url: remoteUrl,
            height: height,
            fit: BoxFit.contain,
            placeholder: fallbackLogo,
            errorWidget: fallbackLogo,
          )
        : fallbackLogo;

    if (!showWordmark) {
      return logoWidget;
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        logoWidget,
        const SizedBox(width: 10),
        Text(
          'CHOWKING',
          style: TextStyle(
            color: KioskBrandTheme.primaryRed,
            fontSize: height * 0.42,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.6,
          ),
        ),
      ],
    );
  }
}
