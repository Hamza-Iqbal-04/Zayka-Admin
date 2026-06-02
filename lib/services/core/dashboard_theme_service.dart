import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../theme/app_theme_tokens.dart';

class DashboardThemeService with ChangeNotifier {
  static const String _themePrefKey = 'dashboard_is_dark_mode';
  static const String _primaryColorPrefKey = 'dashboard_primary_color';

  late SharedPreferences _prefs;
  bool _isDarkMode =
      false; // Default to light mode (white background, blue text)
  Color _primaryColor = AppThemeColors.defaultPrimary;

  bool get isDarkMode => _isDarkMode;
  Color get primaryColor => _primaryColor;

  /// Initializes SharedPreferences and loads the saved theme preference.
  Future<void> initialize() async {
    _prefs = await SharedPreferences.getInstance();
    _isDarkMode = _prefs.getBool(_themePrefKey) ?? _isDarkMode;
    final colorValue = _prefs.getInt(_primaryColorPrefKey);
    if (colorValue != null) {
      _primaryColor = AppThemeColors.normalizePrimary(Color(colorValue));
    }
    notifyListeners();
  }

  /// Toggles the dark mode state and saves the preference.
  Future<void> toggleDarkMode() async {
    _isDarkMode = !_isDarkMode;
    await _prefs.setBool(_themePrefKey, _isDarkMode);
    notifyListeners();
  }

  /// Explicitly sets the dark mode state and saves the preference.
  Future<void> setDarkMode(bool isDark) async {
    if (_isDarkMode != isDark) {
      _isDarkMode = isDark;
      await _prefs.setBool(_themePrefKey, _isDarkMode);
      notifyListeners();
    }
  }

  /// Sets the primary brand color and saves the preference.
  Future<void> setPrimaryColor(Color color) async {
    final safeColor = AppThemeColors.normalizePrimary(color);
    if (_primaryColor != safeColor) {
      _primaryColor = safeColor;
      await _prefs.setInt(_primaryColorPrefKey, safeColor.value);
      notifyListeners();
    }
  }
}
