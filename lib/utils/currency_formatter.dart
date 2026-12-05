import 'package:intl/intl.dart';
import '../services/pos/pos_money.dart';

class CurrencyFormatter {
  static String _activeCurrencySymbol = 'QAR ';
  static int _activeDecimalPlaces = 2;

  /// Sets the dynamic currency symbol and decimal places used across the app.
  static void setCurrencySymbol(String symbol, [int? decimals]) {
    if (symbol.trim().isNotEmpty) {
      _activeCurrencySymbol = symbol.endsWith(' ') || symbol.length > 3
          ? symbol
          : '$symbol ';
    }
    if (decimals != null) {
      _activeDecimalPlaces = decimals.clamp(0, 3);
      PosMoney.setGlobalDecimalPlaces(_activeDecimalPlaces);
    } else {
      // Auto-detect based on currency symbol / code
      final clean = symbol.trim().toUpperCase();
      if (['KWD', 'BHD', 'OMR', 'JOD', 'TND'].contains(clean)) {
        _activeDecimalPlaces = 3;
        PosMoney.setGlobalDecimalPlaces(3);
      } else if (['JPY', 'KRW', 'VND', 'CLP'].contains(clean)) {
        _activeDecimalPlaces = 0;
        PosMoney.setGlobalDecimalPlaces(0);
      } else if (['QAR', 'SAR', 'AED', 'USD', 'EUR', 'GBP', 'INR'].contains(clean)) {
        _activeDecimalPlaces = 2;
        PosMoney.setGlobalDecimalPlaces(2);
      }
    }
  }

  /// Sets the decimal precision directly (0..3).
  static void setDecimalPlaces(int decimals) {
    _activeDecimalPlaces = decimals.clamp(0, 3);
    PosMoney.setGlobalDecimalPlaces(_activeDecimalPlaces);
  }

  /// Gets the currently configured active currency symbol.
  static String get defaultSymbol => _activeCurrencySymbol;

  /// Gets the currently configured active decimal precision.
  static int get decimalPlaces => _activeDecimalPlaces;

  static NumberFormat _getFormatter([int? decimals]) {
    final dp = decimals ?? _activeDecimalPlaces;
    final pattern = dp == 0
        ? '#,##0'
        : '#,##0.${'0' * dp}';
    return NumberFormat(pattern, 'en_US');
  }

  /// Formats the amount with configured currency symbol and thousands separators.
  /// Example: 1234.5 -> QAR 1,234.50 (or KWD 1,234.500)
  static String format(double amount, [String? overrideSymbol, int? overrideDecimals]) {
    final formatter = _getFormatter(overrideDecimals);
    final symbol = overrideSymbol ?? _activeCurrencySymbol;
    return '$symbol${formatter.format(amount)}';
  }

  /// Formats the amount without the currency symbol but with thousands separators.
  /// Example: 1234.5 -> 1,234.50
  static String formatNoSymbol(double amount, [int? overrideDecimals]) {
    final formatter = _getFormatter(overrideDecimals);
    return formatter.format(amount);
  }
}
