import 'package:flutter/material.dart';

class KioskModeProvider extends ChangeNotifier {
  bool _isFullscreen = false;
  bool _isKioskUser = false;

  bool get isFullscreen => _isFullscreen;
  bool get isKioskUser => _isKioskUser;
  bool get isKioskModeActive => _isKioskUser || _isFullscreen;

  void setFullscreen(bool value) {
    if (_isFullscreen != value) {
      _isFullscreen = value;
      notifyListeners();
    }
  }

  void setKioskUser(bool value) {
    if (_isKioskUser != value) {
      _isKioskUser = value;
      notifyListeners();
    }
  }
}
