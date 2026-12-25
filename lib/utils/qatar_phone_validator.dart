/// Validation and formatting helpers for Qatar mobile numbers (`+974 XXXX XXXX`).
class QatarPhoneValidator {
  QatarPhoneValidator._();

  static final RegExp _mobilePattern = RegExp(r'^[3567]\d{7}$');

  /// Converts Arabic-Indic (٠-٩) and Eastern Arabic/Persian (۰-۹) digits to ASCII `0-9`.
  static String normalizeArabicDigits(String raw) {
    final buffer = StringBuffer();
    for (final rune in raw.runes) {
      if (rune >= 0x0660 && rune <= 0x0669) {
        buffer.writeCharCode(0x30 + (rune - 0x0660));
      } else if (rune >= 0x06F0 && rune <= 0x06F9) {
        buffer.writeCharCode(0x30 + (rune - 0x06F0));
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  /// Strips non-digit characters (normalizing Arabic digits first) and removes
  /// a leading `974` / `00974` country code if present.
  static String digitsOnly(String raw) {
    var digits = normalizeArabicDigits(raw).replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('00974') && digits.length > 5) {
      digits = digits.substring(5);
    } else if (digits.startsWith('974') && digits.length > 8) {
      digits = digits.substring(3);
    }
    return digits;
  }

  /// Returns `true` when [raw] represents a valid 8-digit Qatar mobile number
  /// (starts with `3`, `5`, `6`, or `7`).
  static bool isValidQatarMobile(String raw) {
    return _mobilePattern.hasMatch(digitsOnly(raw));
  }

  /// Formats up to 8 local digits as `0000 0000` for display beside a `+974` prefix.
  static String formatLocal(String raw) {
    final d = digitsOnly(raw);
    final clipped = d.length > 8 ? d.substring(0, 8) : d;
    if (clipped.length <= 4) return clipped;
    return '${clipped.substring(0, 4)} ${clipped.substring(4)}';
  }

  /// Formats a valid Qatar number as `+974 0000 0000`.
  static String formatInternational(String raw) {
    final local = formatLocal(raw);
    if (local.isEmpty) return '';
    return '+974 $local';
  }
}
