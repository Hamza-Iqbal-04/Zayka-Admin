import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../theme/app_theme_tokens.dart';

enum DisplayScaleMode {
  manual,
  auto;

  static DisplayScaleMode fromStorage(String? value) {
    switch (value) {
      case 'auto':
        return DisplayScaleMode.auto;
      case 'manual':
      default:
        return DisplayScaleMode.manual;
    }
  }

  String get storageValue => this == DisplayScaleMode.auto ? 'auto' : 'manual';
}

class DashboardThemeService with ChangeNotifier {
  static const String _themePrefKey = 'dashboard_is_dark_mode';
  static const String _primaryColorPrefKey = 'dashboard_primary_color';
  static const String _displayScaleModePrefKey = 'dashboard_display_scale_mode';
  static const String _uiScalePrefKey = 'dashboard_ui_scale';
  static const String _textScalePrefKey = 'dashboard_text_scale';

  static const double minUiScale = 0.50;
  static const double maxUiScale = 2.00;
  static const double minTextScale = 0.50;
  static const double maxTextScale = 2.00;

  SharedPreferences? _prefs;
  bool _isDarkMode =
      false; // Default to light mode (white background, brand red accents)
  Color _primaryColor = AppThemeColors.defaultPrimary;
  DisplayScaleMode _displayScaleMode = DisplayScaleMode.manual;
  double _uiScale = 1.0;
  double _textScale = 1.0;

  bool get isDarkMode => _isDarkMode;
  Color get primaryColor => _primaryColor;
  DisplayScaleMode get displayScaleMode => _displayScaleMode;
  bool get isAutoDisplayScale => _displayScaleMode == DisplayScaleMode.auto;
  double get uiScale => _uiScale;
  double get textScale => _textScale;

  static double clampUiScale(double value) =>
      _clampScale(value, minUiScale, maxUiScale);

  static double clampTextScale(double value) =>
      _clampScale(value, minTextScale, maxTextScale);

  static double _clampScale(double value, double min, double max) {
    if (!value.isFinite) return 1.0;
    return value.clamp(min, max).toDouble();
  }

  /// Initializes SharedPreferences and loads the saved theme preference.
  Future<void> initialize() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      _isDarkMode = _prefs?.getBool(_themePrefKey) ?? _isDarkMode;
      final colorValue = _prefs?.getInt(_primaryColorPrefKey);
      const legacyDefaultBlueValue = 0xFF8AB4F8;
      if (colorValue != null && colorValue != legacyDefaultBlueValue) {
        _primaryColor = AppThemeColors.normalizePrimary(Color(colorValue));
      } else {
        _primaryColor = AppThemeColors.defaultPrimary;
        if (colorValue == legacyDefaultBlueValue) {
          await _prefs?.setInt(
            _primaryColorPrefKey,
            AppThemeColors.defaultPrimary.toARGB32(),
          );
        }
      }
      _displayScaleMode = DisplayScaleMode.fromStorage(
        _prefs?.getString(_displayScaleModePrefKey),
      );
      _uiScale = clampUiScale(_prefs?.getDouble(_uiScalePrefKey) ?? _uiScale);
      _textScale =
          clampTextScale(_prefs?.getDouble(_textScalePrefKey) ?? _textScale);
    } catch (e) {
      debugPrint('⚠️ [DashboardThemeService] SharedPreferences initialization failed: $e');
    } finally {
      notifyListeners();
    }
  }

  /// Toggles the dark mode state and saves the preference.
  Future<void> toggleDarkMode() async {
    _isDarkMode = !_isDarkMode;
    try {
      await _prefs?.setBool(_themePrefKey, _isDarkMode);
    } catch (e) {
      debugPrint('⚠️ [DashboardThemeService] Failed to save dark mode: $e');
    }
    notifyListeners();
  }

  /// Explicitly sets the dark mode state and saves the preference.
  Future<void> setDarkMode(bool isDark) async {
    if (_isDarkMode != isDark) {
      _isDarkMode = isDark;
      try {
        await _prefs?.setBool(_themePrefKey, _isDarkMode);
      } catch (e) {
        debugPrint('⚠️ [DashboardThemeService] Failed to save dark mode: $e');
      }
      notifyListeners();
    }
  }

  /// Sets the primary brand color and saves the preference.
  Future<void> setPrimaryColor(Color color) async {
    final safeColor = AppThemeColors.normalizePrimary(color);
    if (_primaryColor != safeColor) {
      _primaryColor = safeColor;
      try {
        await _prefs?.setInt(_primaryColorPrefKey, safeColor.toARGB32());
      } catch (e) {
        debugPrint('⚠️ [DashboardThemeService] Failed to save primary color: $e');
      }
      notifyListeners();
    }
  }

  Future<void> setDisplayScaleMode(DisplayScaleMode mode) async {
    if (_displayScaleMode != mode) {
      _displayScaleMode = mode;
      try {
        await _prefs?.setString(_displayScaleModePrefKey, mode.storageValue);
      } catch (e) {
        debugPrint('⚠️ [DashboardThemeService] Failed to save scale mode: $e');
      }
      notifyListeners();
    }
  }

  Future<void> setAutoDisplayScale(bool isAuto) {
    return setDisplayScaleMode(
      isAuto ? DisplayScaleMode.auto : DisplayScaleMode.manual,
    );
  }

  /// Sets the app-wide UI zoom. This is intentionally clamped so users cannot
  /// make the admin workspace too small or too large to recover from.
  Future<void> setUiScale(double scale) async {
    final safeScale = clampUiScale(scale);
    if (_uiScale != safeScale) {
      _uiScale = safeScale;
      try {
        await _prefs?.setDouble(_uiScalePrefKey, _uiScale);
      } catch (e) {
        debugPrint('⚠️ [DashboardThemeService] Failed to save UI scale: $e');
      }
      notifyListeners();
    }
  }

  /// Sets app-wide text scaling separately from UI zoom.
  Future<void> setTextScale(double scale) async {
    final safeScale = clampTextScale(scale);
    if (_textScale != safeScale) {
      _textScale = safeScale;
      try {
        await _prefs?.setDouble(_textScalePrefKey, _textScale);
      } catch (e) {
        debugPrint('⚠️ [DashboardThemeService] Failed to save text scale: $e');
      }
      notifyListeners();
    }
  }

  Future<void> resetDisplayPreferences() async {
    var changed = false;
    try {
      if (_displayScaleMode != DisplayScaleMode.manual) {
        _displayScaleMode = DisplayScaleMode.manual;
        await _prefs?.setString(
          _displayScaleModePrefKey,
          DisplayScaleMode.manual.storageValue,
        );
        changed = true;
      }
      if (_uiScale != 1.0) {
        _uiScale = 1.0;
        await _prefs?.setDouble(_uiScalePrefKey, _uiScale);
        changed = true;
      }
      if (_textScale != 1.0) {
        _textScale = 1.0;
        await _prefs?.setDouble(_textScalePrefKey, _textScale);
        changed = true;
      }
    } catch (e) {
      debugPrint('⚠️ [DashboardThemeService] Failed to reset display preferences: $e');
    }
    if (changed) notifyListeners();
  }
}
