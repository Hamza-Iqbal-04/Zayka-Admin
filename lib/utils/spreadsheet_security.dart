/// Dependency-free spreadsheet security helpers (CWE-1236 formula injection).
///
/// Use [sanitizeCell] before writing user-supplied strings to CSV or Excel
/// cells so spreadsheet applications treat them as literal text instead of
/// executable formulas.
class SpreadsheetSecurity {
  SpreadsheetSecurity._();

  /// Neutralizes CWE-1236 spreadsheet formula injection.
  ///
  /// - `null` is returned as `''`.
  /// - `num` and `bool` values are preserved as plain strings.
  /// - Strings whose raw text starts with `\t`, `\r`, or `\n`, or whose
  ///   left-trimmed text starts with `=`, `+`, `-`, or `@`, are prefixed with
  ///   a leading apostrophe (`'`).
  static String sanitizeCell(dynamic value) {
    if (value == null) return '';
    if (value is num || value is bool) return value.toString();

    final text = value.toString();
    if (text.isEmpty) return '';

    final firstChar = text[0];
    if (firstChar == '\t' || firstChar == '\r' || firstChar == '\n') {
      return "'$text";
    }

    final trimmedLeft = text.trimLeft();
    if (trimmedLeft.isNotEmpty) {
      final firstNonWs = trimmedLeft[0];
      if (firstNonWs == '=' ||
          firstNonWs == '+' ||
          firstNonWs == '-' ||
          firstNonWs == '@') {
        return "'$text";
      }
    }

    return text;
  }
}
