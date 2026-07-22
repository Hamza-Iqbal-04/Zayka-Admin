import 'package:intl/intl.dart';

class CurrencyFormatter {
  static String _activeCurrencySymbol = 'QAR ';

  /// Sets the dynamic currency symbol used across the app.
  static void setCurrencySymbol(String symbol) {
    if (symbol.trim().isEmpty) return;
    _activeCurrencySymbol = symbol.endsWith(' ') || symbol.length > 3
        ? symbol
        : '$symbol ';
  }

  /// Gets the currently configured active currency symbol.
  static String get defaultSymbol => _activeCurrencySymbol;

  /// Formats the amount with configured currency symbol and thousands separators.
  /// Example: 1234.5 -> QAR 1,234.50
  static String format(double amount, [String? overrideSymbol]) {
    final formatter = NumberFormat('#,##0.00', 'en_US');
    final symbol = overrideSymbol ?? _activeCurrencySymbol;
    return '$symbol${formatter.format(amount)}';
  }

  /// Formats the amount without the currency symbol but with thousands separators.
  /// Example: 1234.5 -> 1,234.50
  static String formatNoSymbol(double amount) {
    final formatter = NumberFormat('#,##0.00', 'en_US');
    return formatter.format(amount);
  }
}
