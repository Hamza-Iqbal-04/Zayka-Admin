import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/theme/app_theme_tokens.dart';

void main() {
  group('Central Kitchen Create Transfer Theme & Contrast Tests', () {
    test('Light theme tokens have high contrast for dialog text', () {
      final light = AppThemeColors.light(const Color(0xFF8AB4F8));

      // Surface is white, textPrimary is dark
      expect(light.surface, const Color(0xFFFFFFFF));
      expect(light.textPrimary, const Color(0xFF111827));
      expect(light.textSecondary, const Color(0xFF4B5563));
      expect(light.textMuted, const Color(0xFF6B7280));

      // Verify textPrimary brightness vs surface brightness
      final surfaceLum = light.surface.computeLuminance();
      final textLum = light.textPrimary.computeLuminance();
      expect(surfaceLum, greaterThan(0.9));
      expect(textLum, lessThan(0.1));
    });

    test('Dark theme tokens have high contrast for dialog text', () {
      final dark = AppThemeColors.dark(const Color(0xFF8AB4F8));

      // Surface is dark slate, textPrimary is light
      expect(dark.surface, const Color(0xFF303134));
      expect(dark.textPrimary, const Color(0xFFE8EAED));
      expect(dark.textSecondary, const Color(0xFFC5C7CC));
      expect(dark.textMuted, const Color(0xFF9AA0A6));

      // Verify textPrimary brightness vs surface brightness
      final surfaceLum = dark.surface.computeLuminance();
      final textLum = dark.textPrimary.computeLuminance();
      expect(surfaceLum, lessThan(0.2));
      expect(textLum, greaterThan(0.7));
    });

    test('Theme switching provides distinct, non-invisible tokens', () {
      final light = AppThemeColors.light(const Color(0xFF8AB4F8));
      final dark = AppThemeColors.dark(const Color(0xFF8AB4F8));

      // Text colors must not equal surface in either theme
      expect(light.textPrimary, isNot(equals(light.surface)));
      expect(light.textSecondary, isNot(equals(light.surface)));
      expect(light.textMuted, isNot(equals(light.surface)));

      expect(dark.textPrimary, isNot(equals(dark.surface)));
      expect(dark.textSecondary, isNot(equals(dark.surface)));
      expect(dark.textMuted, isNot(equals(dark.surface)));

      // Neither textPrimary is transparent or low opacity
      expect(light.textPrimary.alpha, 255);
      expect(dark.textPrimary.alpha, 255);
    });
  });
}
