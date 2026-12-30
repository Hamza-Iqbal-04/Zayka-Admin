/// Formats staff names for UI and printed slips (Z-Reports, Purchase Requests,
/// POs) while allowing Firestore records to keep emails for audit trails.
class DisplayNameFormatter {
  const DisplayNameFormatter._();

  static final RegExp _trailingEmailParen =
      RegExp(r'\s*\([^()]*@[^()]*\)\s*$');
  static final RegExp _separatorSplit = RegExp(r'[._\-+]+');

  /// Returns [displayName] when present, otherwise derives a readable name
  /// from [email] (e.g. `aaron.mendoza@domain.com` -> `Aaron Mendoza`).
  static String preferName({
    String? displayName,
    String? email,
    String fallback = 'Staff',
  }) {
    final cleanName = (displayName ?? '').trim();
    if (cleanName.isNotEmpty && !cleanName.contains('@')) {
      return cleanName;
    }
    final candidate = cleanName.isNotEmpty ? cleanName : (email ?? '');
    return fromEmailOrName(candidate, fallback: fallback);
  }

  /// Cleans a raw string that may be a plain name, `Name (email)`, or an email.
  static String fromEmailOrName(String? raw, {String fallback = ''}) {
    var value = (raw ?? '').trim();
    if (value.isEmpty) return fallback;

    // Strip trailing "(email@domain.com)" from labels like "Alice (a@b.com)".
    if (_trailingEmailParen.hasMatch(value)) {
      value = value.replaceFirst(_trailingEmailParen, '').trim();
      if (value.isNotEmpty && !value.contains('@')) return value;
    }

    if (!value.contains('@')) return value;

    final localPart = value.split('@').first.trim();
    if (localPart.isEmpty) return fallback.isEmpty ? value : fallback;

    final words = localPart
        .split(_separatorSplit)
        .map((w) => w.trim())
        .where((w) => w.isNotEmpty)
        .map((w) =>
            w.length == 1 ? w.toUpperCase() : '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}')
        .toList();

    if (words.isEmpty) return fallback.isEmpty ? value : fallback;
    return words.join(' ');
  }
}
