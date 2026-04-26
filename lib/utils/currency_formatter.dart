import 'package:intl/intl.dart';

class CurrencyFormatter {
  /// Formats the amount with QAR symbol and thousands separators.
  /// Example: 1234.5 -> QAR 1,234.50
  static String format(double amount) {
    final formatter = NumberFormat('#,##0.00', 'en_US');
    return 'QAR ${formatter.format(amount)}';
  }

  /// Formats the amount without the currency symbol but with thousands separators.
  /// Example: 1234.5 -> 1,234.50
  static String formatNoSymbol(double amount) {
    final formatter = NumberFormat('#,##0.00', 'en_US');
    return formatter.format(amount);
  }
}
