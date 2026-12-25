/// Pure-Dart helpers for Customer Outreach audience normalization,
/// consent/opt-out enforcement, branch scoping, campaign validation,
/// personalization, SMS segment estimation, and CSV safety.
///
/// Intentionally free of Flutter and Firebase dependencies so it can be
/// exercised directly by unit tests.
class CustomerOutreachHelpers {
  const CustomerOutreachHelpers._();

  static const Set<String> supportedTokens = {
    'name',
    'customerName',
    'firstName',
    'offer',
    'code',
    'branch',
    'points',
  };

  static const List<String> _globalOptOutKeys = [
    'marketingOptOut',
    'promoOptOut',
    'optOutMarketing',
    'doNotContact',
    'unsubscribed',
  ];

  static const Map<String, List<String>> _channelOptOutKeys = {
    'sms': ['smsOptOut', 'optOutSms', 'smsUnsubscribed'],
    'whatsapp': ['whatsappOptOut', 'optOutWhatsapp', 'whatsappUnsubscribed'],
    'email': ['emailOptOut', 'optOutEmail', 'emailUnsubscribed'],
  };

  static const Map<String, List<String>> _channelConsentKeys = {
    'sms': ['smsConsent'],
    'whatsapp': ['whatsappConsent'],
    'email': ['emailConsent'],
  };

  static final RegExp _e164Regex = RegExp(r'^\+[1-9]\d{7,14}$');
  static final RegExp _qatarE164Regex = RegExp(r'^\+974\d{8}$');
  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
  static final RegExp _tokenRegex = RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)\}');

  static const String _gsm7Basic =
      '@£\$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !"#¤%&\'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà';
  static const String _gsm7Extended = '^{}\\[~]|€';

  static final Set<int> _gsm7BasicRunes = _gsm7Basic.runes.toSet();
  static final Set<int> _gsm7ExtendedRunes = _gsm7Extended.runes.toSet();

  /// Safely interprets booleans, numbers (`!= 0`), and truthy strings.
  static bool safeBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      return normalized == 'true' || normalized == 'yes' || normalized == '1';
    }
    return false;
  }

  /// Returns `true` only when [value] explicitly represents `false`.
  static bool isExplicitFalse(dynamic value) {
    if (value == null) return false;
    if (value is bool) return value == false;
    if (value is num) return value == 0;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      return normalized == 'false' || normalized == 'no' || normalized == '0';
    }
    return false;
  }

  /// Evaluates marketing opt-out by OR-ing ALL opt-out flags so an explicit
  /// `false` on an earlier key can never short-circuit a `true` on a later key.
  ///
  /// Also respects explicit `marketingConsent == false` and, when [channel] is
  /// provided, per-channel opt-out/consent flags.
  static bool isOptedOut(Map<String, dynamic> data, {String? channel}) {
    for (final key in _globalOptOutKeys) {
      if (safeBool(data[key])) return true;
    }
    if (data.containsKey('marketingConsent') &&
        isExplicitFalse(data['marketingConsent'])) {
      return true;
    }
    if (channel != null && channel.trim().isNotEmpty) {
      final normalizedChannel = channel.trim().toLowerCase();
      final optOutKeys = _channelOptOutKeys[normalizedChannel] ?? const [];
      for (final key in optOutKeys) {
        if (safeBool(data[key])) return true;
      }
      final consentKeys = _channelConsentKeys[normalizedChannel] ?? const [];
      for (final key in consentKeys) {
        if (data.containsKey(key) && isExplicitFalse(data[key])) {
          return true;
        }
      }
    }
    return false;
  }

  /// Returns the set of outreach channels explicitly opted out in [data].
  static Set<String> optedOutChannels(Map<String, dynamic> data) {
    final result = <String>{};
    for (final channel in const ['whatsapp', 'sms', 'email']) {
      if (isOptedOut(data, channel: channel)) {
        result.add(channel);
      }
    }
    return result;
  }

  /// Normalizes a phone number to strict E.164 format (8–15 digits) with a
  /// strict Qatar (`+974\d{8}`) rule. Returns `''` if invalid.
  static String cleanPhone(String raw) {
    final stripped = raw.replaceAll(RegExp(r'[^0-9+]'), '');
    if (stripped.isEmpty) return '';

    // Reject stray '+' characters anywhere after index 0.
    final plusIndex = stripped.indexOf('+');
    if (plusIndex > 0 || (plusIndex == 0 && stripped.indexOf('+', 1) != -1)) {
      return '';
    }

    String candidate;
    if (stripped.startsWith('+')) {
      candidate = stripped;
    } else if (stripped.startsWith('00')) {
      candidate = '+${stripped.substring(2)}';
    } else if (stripped.length == 8) {
      candidate = '+974$stripped';
    } else if (stripped.length == 11 && stripped.startsWith('974')) {
      candidate = '+$stripped';
    } else if (stripped.startsWith('974')) {
      // Malformed Qatar number (wrong digit count).
      return '';
    } else if (stripped.length >= 9 && stripped.length <= 15) {
      candidate = '+$stripped';
    } else {
      return '';
    }

    if (!_e164Regex.hasMatch(candidate)) return '';
    if (candidate.startsWith('+974') && !_qatarE164Regex.hasMatch(candidate)) {
      return '';
    }
    return candidate;
  }

  /// Returns `true` when [raw] normalizes to a valid strict E.164 phone number
  /// (8–15 digits, Qatar numbers strictly `+974\d{8}`).
  static bool isValidPhone(String raw) => cleanPhone(raw).isNotEmpty;

  static String cleanEmail(String raw) {
    final email = raw.trim().toLowerCase();
    if (!_emailRegex.hasMatch(email)) return '';
    return email;
  }

  static String cleanName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'guest') return 'Guest';
    if (trimmed.contains('@')) return trimmed.split('@').first;
    return trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed;
  }

  static String buildCustomerKey({
    required String name,
    required String phone,
    required String email,
    required String fallbackId,
  }) {
    final normalizedPhone = cleanPhone(phone);
    if (normalizedPhone.isNotEmpty) return 'phone:$normalizedPhone';
    final normalizedEmail = cleanEmail(email);
    if (normalizedEmail.isNotEmpty) return 'email:$normalizedEmail';
    final fallback = fallbackId.trim().isEmpty
        ? 'guest:${name.trim().toLowerCase()}'
        : fallbackId.trim();
    return 'guest:${name.trim().toLowerCase()}:$fallback';
  }

  /// Strictly resolves a customer's last order timestamp from `lastOrderAt`
  /// only. Never falls back to `updatedAt`, `createdAt`, or `lastActivityAt`
  /// so profile edits cannot corrupt `'At Risk'` segmentation.
  static DateTime? resolveLastOrderAt(
    Map<String, dynamic> data, {
    DateTime? Function(dynamic value)? timestampParser,
    DateTime Function(DateTime value)? normalize,
  }) {
    return safeDate(
      data['lastOrderAt'],
      timestampParser: timestampParser,
      normalize: normalize,
    );
  }

  /// Extracts an order's timestamp from an Order document.
  static DateTime? extractOrderDate(
    Map<String, dynamic> data, {
    DateTime? Function(dynamic value)? timestampParser,
    DateTime Function(DateTime value)? normalize,
  }) {
    const candidates = [
      'timestamp',
      'createdAt',
      'createdAtMs',
      'orderDate',
      'date',
      'time',
    ];
    for (final key in candidates) {
      final value = data[key];
      if (value == null) continue;
      final parsed = safeDate(
        value,
        timestampParser: timestampParser,
        normalize: normalize,
      );
      if (parsed != null) return parsed;
    }
    return null;
  }

  static DateTime? safeDate(
    dynamic value, {
    DateTime? Function(dynamic value)? timestampParser,
    DateTime Function(DateTime value)? normalize,
  }) {
    if (value == null) return null;
    DateTime? result;
    if (timestampParser != null) {
      result = timestampParser(value);
    }
    if (result == null) {
      if (value is DateTime) {
        result = value;
      } else if (value is num) {
        final ms = value > 1000000000000
            ? value.toInt()
            : (value * 1000).toInt();
        result = DateTime.fromMillisecondsSinceEpoch(ms);
      } else if (value is String) {
        result = DateTime.tryParse(value);
      }
    }
    if (result == null) return null;
    return normalize != null ? normalize(result) : result;
  }

  static double safeDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }

  static int safeInt(dynamic value, {int fallback = 0}) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  static List<String> stringList(dynamic value) {
    if (value is Iterable) {
      return value
          .map((id) => id.toString().trim())
          .where((id) => id.isNotEmpty)
          .toList();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : <String>[single];
  }

  static String firstString(Map<String, dynamic> data, List<String> keys) {
    for (final key in keys) {
      final value = data[key];
      if (value == null) continue;
      if (value is Map) {
        for (final nestedKey in const ['name', 'phone', 'email']) {
          final nested = value[nestedKey]?.toString().trim() ?? '';
          if (nested.isNotEmpty) return nested;
        }
      }
      final text = value.toString().trim();
      if (text.isNotEmpty && text.toLowerCase() != 'null') return text;
    }
    return '';
  }

  static List<String> normalizeBranchIds(Iterable<String> ids) {
    final set = <String>{};
    for (final id in ids) {
      final trimmed = id.trim();
      if (trimmed.isNotEmpty) set.add(trimmed);
    }
    return set.toList()..sort();
  }

  static String branchMatchKey(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_');

  static List<String> extractBranchIds(Map<String, dynamic> data) {
    final result = <String>{
      ...stringList(data['branchIds']),
    };
    final branchId = (data['branchId'] ?? data['branch'] ?? '').toString().trim();
    if (branchId.isNotEmpty) result.add(branchId);
    return result.toList()..sort();
  }

  /// Checks whether [data] falls within [branchIds].
  ///
  /// When [branchIds] is empty, returns `true` **only** when
  /// [isSuperAdmin] is `true`, preventing scoped users with missing branch
  /// assignments from viewing cross-branch records.
  static bool matchesBranchScope(
    Map<String, dynamic> data,
    List<String> branchIds, {
    required bool isSuperAdmin,
    bool includeGlobal = false,
  }) {
    final normalizedFilter = branchIds
        .map(branchMatchKey)
        .where((b) => b.isNotEmpty)
        .toSet();
    if (normalizedFilter.isEmpty) {
      return isSuperAdmin;
    }
    final docBranches = <String>{
      ...stringList(data['branchIds']),
      if (data['branchId'] != null &&
          data['branchId'].toString().trim().isNotEmpty)
        data['branchId'].toString().trim(),
      if (data['branch'] != null && data['branch'].toString().trim().isNotEmpty)
        data['branch'].toString().trim(),
    };
    if (docBranches.isEmpty) return includeGlobal;
    return docBranches
        .any((branchId) => normalizedFilter.contains(branchMatchKey(branchId)));
  }

  /// Protects CSV cells from spreadsheet formula injection.
  static String sanitizeCsvCell(dynamic value) {
    if (value == null) return '';
    final s = value.toString();
    if (s.isEmpty) return '';
    final first = s[0];
    if (first == '=' ||
        first == '+' ||
        first == '-' ||
        first == '@' ||
        first == '\t' ||
        first == '\r') {
      return "'$s";
    }
    final trimmedLeft = s.trimLeft();
    if (trimmedLeft.isNotEmpty) {
      final lead = trimmedLeft[0];
      if (lead == '=' || lead == '+' || lead == '-' || lead == '@') {
        return "'$s";
      }
    }
    return s;
  }

  /// Replaces supported personalization placeholders without fabricating fake
  /// values such as `'loyalty points'` or `'today'`.
  static String personalizeMessage(
    String template, {
    required String name,
    required String firstName,
    required String offerText,
    String code = '',
    String branch = '',
    String points = '',
  }) {
    return template
        .replaceAll('{name}', name)
        .replaceAll('{customerName}', name)
        .replaceAll('{firstName}', firstName)
        .replaceAll('{offer}', offerText)
        .replaceAll('{code}', code.trim())
        .replaceAll('{branch}', branch.trim())
        .replaceAll('{points}', points.trim());
  }

  /// Returns distinct `{token}` placeholders found in [template] that are not
  /// in [supportedTokens], preserving first-seen order.
  static List<String> findUnknownTokens(String template) {
    final unknown = <String>[];
    final seen = <String>{};
    for (final match in _tokenRegex.allMatches(template)) {
      final token = match.group(1);
      if (token == null || token.isEmpty) continue;
      if (!supportedTokens.contains(token) && seen.add(token)) {
        unknown.add(token);
      }
    }
    return unknown;
  }

  /// Estimates SMS encoding and segment count using GSM-7 (160/153) vs
  /// Unicode UCS-2/UTF-16 (70/67).
  static SmsSegmentEstimate estimateSmsSegments(String text) {
    if (text.isEmpty) {
      return const SmsSegmentEstimate(
        charCount: 0,
        segments: 0,
        encoding: 'GSM-7',
        charsPerSegment: 160,
      );
    }

    var isGsm7 = true;
    var gsmSeptets = 0;
    for (final rune in text.runes) {
      if (_gsm7BasicRunes.contains(rune)) {
        gsmSeptets += 1;
      } else if (_gsm7ExtendedRunes.contains(rune)) {
        gsmSeptets += 2;
      } else {
        isGsm7 = false;
        break;
      }
    }

    if (isGsm7) {
      if (gsmSeptets <= 160) {
        return SmsSegmentEstimate(
          charCount: gsmSeptets,
          segments: 1,
          encoding: 'GSM-7',
          charsPerSegment: 160,
        );
      }
      return SmsSegmentEstimate(
        charCount: gsmSeptets,
        segments: (gsmSeptets / 153).ceil(),
        encoding: 'GSM-7',
        charsPerSegment: 153,
      );
    }

    // Unicode SMS uses UTF-16 code units (Dart String.length).
    final units = text.length;
    if (units <= 70) {
      return SmsSegmentEstimate(
        charCount: units,
        segments: 1,
        encoding: 'Unicode',
        charsPerSegment: 70,
      );
    }
    return SmsSegmentEstimate(
      charCount: units,
      segments: (units / 67).ceil(),
      encoding: 'Unicode',
      charsPerSegment: 67,
    );
  }

  /// Strict `https://` allowlist for outreach media URLs.
  static bool isHttpsMediaUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    return uri != null &&
        uri.scheme.toLowerCase() == 'https' &&
        uri.host.isNotEmpty;
  }

  /// Case-insensitive percentage discount check.
  static bool isPercentageDiscountType(dynamic raw) {
    final normalized = (raw ?? '').toString().trim().toLowerCase();
    return normalized == 'percentage' || normalized == 'percent';
  }

  /// Formats an offer description cleanly with case-insensitive `discountType`.
  static String formatOfferDescription(
    Map<String, dynamic> data, {
    required String fallbackName,
    String currencyCode = 'QAR',
  }) {
    final value = data['value'] ?? data['discountValue'] ?? data['comboPrice'];
    if (value == null) return fallbackName;
    final discountType = data['type'] ?? data['discountType'];
    if (isPercentageDiscountType(discountType)) {
      return '$value% off';
    }
    final currency = currencyCode.trim().isEmpty ? 'QAR' : currencyCode.trim();
    return '$value $currency offer';
  }

  /// Evaluates whether an offer/coupon/sale/combo is currently valid by
  /// checking start/end/expiry dates and usage limits.
  static bool isOfferCurrentlyValid(
    Map<String, dynamic> data, {
    DateTime? now,
    DateTime? Function(dynamic value)? timestampParser,
    DateTime Function(DateTime value)? normalize,
  }) {
    final referenceNow = now ?? DateTime.now();

    for (final key in const [
      'valid_from',
      'validFrom',
      'startDate',
      'startAt',
      'startsAt',
    ]) {
      final start = safeDate(
        data[key],
        timestampParser: timestampParser,
        normalize: normalize,
      );
      if (start != null && start.isAfter(referenceNow)) return false;
    }

    for (final key in const [
      'valid_until',
      'validUntil',
      'endDate',
      'endAt',
      'endsAt',
      'expiresAt',
      'expiryDate',
    ]) {
      final end = safeDate(
        data[key],
        timestampParser: timestampParser,
        normalize: normalize,
      );
      if (end != null && end.isBefore(referenceNow)) return false;
    }

    final maxUsesRaw =
        data['maxUses'] ?? data['usageLimit'] ?? data['maxRedemptions'];
    if (maxUsesRaw != null) {
      final maxUses = safeInt(maxUsesRaw, fallback: -1);
      if (maxUses > 0) {
        final usageCount = safeInt(
          data['usageCount'] ?? data['usedCount'] ?? data['redemptionCount'],
          fallback: 0,
        );
        if (usageCount >= maxUses) return false;
      }
    }

    return true;
  }

  /// Resolves and unifies a customer profile key across secondary phone/email
  /// indexes so phone-only and email-only records sharing a phone or email
  /// merge into a single canonical profile regardless of arrival order.
  static CustomerKeyResolution resolveAndUnifyKey({
    required String name,
    required String phone,
    required String email,
    required String fallbackId,
    required Map<String, String> phoneToKey,
    required Map<String, String> emailToKey,
  }) {
    final normalizedPhone = cleanPhone(phone);
    final normalizedEmail = cleanEmail(email);

    final matchedKeys = <String>{};
    if (normalizedPhone.isNotEmpty) {
      final existingByPhone = phoneToKey[normalizedPhone];
      if (existingByPhone != null) matchedKeys.add(existingByPhone);
    }
    if (normalizedEmail.isNotEmpty) {
      final existingByEmail = emailToKey[normalizedEmail];
      if (existingByEmail != null) matchedKeys.add(existingByEmail);
    }

    String canonicalKey;
    if (matchedKeys.isEmpty) {
      canonicalKey = buildCustomerKey(
        name: name,
        phone: normalizedPhone,
        email: normalizedEmail,
        fallbackId: fallbackId,
      );
    } else {
      // Prefer phone: keys over email: keys over guest: keys, then deterministic sort.
      final ordered = matchedKeys.toList()
        ..sort((a, b) {
          final rankA = _keyPriority(a);
          final rankB = _keyPriority(b);
          if (rankA != rankB) return rankA.compareTo(rankB);
          return a.compareTo(b);
        });
      canonicalKey = ordered.first;
      // Upgrade an email:/guest: key to phone: when a phone becomes known.
      if (normalizedPhone.isNotEmpty && !canonicalKey.startsWith('phone:')) {
        canonicalKey = 'phone:$normalizedPhone';
      }
    }

    final mergedFromKeys = <String>[
      for (final key in matchedKeys)
        if (key != canonicalKey) key,
    ];

    if (mergedFromKeys.isNotEmpty) {
      final mergedSet = mergedFromKeys.toSet();
      phoneToKey.updateAll(
        (_, value) => mergedSet.contains(value) ? canonicalKey : value,
      );
      emailToKey.updateAll(
        (_, value) => mergedSet.contains(value) ? canonicalKey : value,
      );
    }

    if (normalizedPhone.isNotEmpty) {
      phoneToKey[normalizedPhone] = canonicalKey;
    }
    if (normalizedEmail.isNotEmpty) {
      emailToKey[normalizedEmail] = canonicalKey;
    }

    return CustomerKeyResolution(
      canonicalKey: canonicalKey,
      mergedFromKeys: mergedFromKeys,
    );
  }

  static int _keyPriority(String key) {
    if (key.startsWith('phone:')) return 0;
    if (key.startsWith('email:')) return 1;
    return 2;
  }
}

class SmsSegmentEstimate {
  const SmsSegmentEstimate({
    required this.charCount,
    required this.segments,
    required this.encoding,
    required this.charsPerSegment,
  });

  final int charCount;
  final int segments;
  final String encoding;
  final int charsPerSegment;
}

class CustomerKeyResolution {
  const CustomerKeyResolution({
    required this.canonicalKey,
    required this.mergedFromKeys,
  });

  final String canonicalKey;
  final List<String> mergedFromKeys;
}
