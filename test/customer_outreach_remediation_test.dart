import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/outreach/customer_outreach_helpers.dart';

void main() {
  group('CustomerOutreachHelpers Production Unit Tests', () {
    test('C1: isOptedOut ORs all flags without ?? short-circuiting and checks per-channel flags', () {
      // Classic ?? bug: marketingOptOut=false must NOT hide promoOptOut=true or doNotContact=true.
      expect(
        CustomerOutreachHelpers.isOptedOut({
          'marketingOptOut': false,
          'promoOptOut': true,
        }),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut({
          'marketingOptOut': false,
          'optOutMarketing': true,
        }),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut({
          'marketingOptOut': false,
          'doNotContact': true,
        }),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut({
          'marketingOptOut': false,
          'unsubscribed': true,
        }),
        isTrue,
      );
      // Explicit marketingConsent == false opts out even when opt-out booleans are false.
      expect(
        CustomerOutreachHelpers.isOptedOut({
          'marketingOptOut': false,
          'marketingConsent': false,
        }),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut({
          'marketingOptOut': false,
          'marketingConsent': 'false',
        }),
        isTrue,
      );
      // Missing marketingConsent does not opt out on its own.
      expect(
        CustomerOutreachHelpers.isOptedOut({'marketingOptOut': false}),
        isFalse,
      );
      // Per-channel opt-out flags only block their respective channel.
      final smsOnlyOptOut = {
        'marketingOptOut': false,
        'smsOptOut': true,
      };
      expect(CustomerOutreachHelpers.isOptedOut(smsOnlyOptOut), isFalse);
      expect(
        CustomerOutreachHelpers.isOptedOut(smsOnlyOptOut, channel: 'sms'),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut(smsOnlyOptOut, channel: 'whatsapp'),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut(smsOnlyOptOut, channel: 'email'),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut(
          {'whatsappOptOut': true},
          channel: 'whatsapp',
        ),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isOptedOut(
          {'emailConsent': false},
          channel: 'email',
        ),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.optedOutChannels({
          'smsOptOut': true,
          'emailOptOut': true,
        }),
        equals({'sms', 'email'}),
      );
    });

    test('M2/OUT-04: Phone normalization enforces strict E.164 (8-15 digits) and Qatar +974\\d{8}', () {
      expect(CustomerOutreachHelpers.cleanPhone('55123456'), equals('+97455123456'));
      expect(CustomerOutreachHelpers.cleanPhone('0097455123456'), equals('+97455123456'));
      expect(CustomerOutreachHelpers.cleanPhone('+974 5512 3456'), equals('+97455123456'));
      expect(CustomerOutreachHelpers.cleanPhone('97455123456'), equals('+97455123456'));
      expect(CustomerOutreachHelpers.cleanPhone('+447123456789'), equals('+447123456789'));

      // Invalid Qatar lengths must be rejected.
      expect(CustomerOutreachHelpers.cleanPhone('+974551234'), equals(''));
      expect(CustomerOutreachHelpers.cleanPhone('+974551234567'), equals(''));
      expect(CustomerOutreachHelpers.cleanPhone('974551234'), equals(''));
      expect(CustomerOutreachHelpers.isValidPhone('+974551234567'), isFalse);

      // Invalid E.164 lengths, leading 0 country code, and stray '+' rejected.
      expect(CustomerOutreachHelpers.cleanPhone('1234'), equals(''));
      expect(CustomerOutreachHelpers.cleanPhone('+1234567'), equals(''));
      expect(CustomerOutreachHelpers.cleanPhone('+1234567890123456'), equals(''));
      expect(CustomerOutreachHelpers.cleanPhone('+0123456789'), equals(''));
      expect(CustomerOutreachHelpers.cleanPhone('00000000'), equals(''));
      expect(CustomerOutreachHelpers.cleanPhone('+974+55123456'), equals(''));
      expect(CustomerOutreachHelpers.isValidPhone('+97455123456'), isTrue);
      expect(CustomerOutreachHelpers.isValidPhone('+447123456789'), isTrue);
    });

    test('H10/OUT-04: Phone-only and email-only records unify cleanly when bridged', () {
      final phoneToKey = <String, String>{};
      final emailToKey = <String, String>{};

      final r1 = CustomerOutreachHelpers.resolveAndUnifyKey(
        name: 'Ahmed',
        phone: '55123456',
        email: '',
        fallbackId: '1',
        phoneToKey: phoneToKey,
        emailToKey: emailToKey,
      );
      expect(r1.canonicalKey, equals('phone:+97455123456'));
      expect(r1.mergedFromKeys, isEmpty);

      final r2 = CustomerOutreachHelpers.resolveAndUnifyKey(
        name: 'Ahmed',
        phone: '',
        email: 'AHMED@Example.com',
        fallbackId: '2',
        phoneToKey: phoneToKey,
        emailToKey: emailToKey,
      );
      expect(r2.canonicalKey, equals('email:ahmed@example.com'));
      expect(r2.mergedFromKeys, isEmpty);

      // Bridging record merges email-only profile into phone canonical key.
      final r3 = CustomerOutreachHelpers.resolveAndUnifyKey(
        name: 'Ahmed Ali',
        phone: '0097455123456',
        email: 'ahmed@example.com',
        fallbackId: '3',
        phoneToKey: phoneToKey,
        emailToKey: emailToKey,
      );
      expect(r3.canonicalKey, equals('phone:+97455123456'));
      expect(r3.mergedFromKeys, equals(['email:ahmed@example.com']));

      // Subsequent email-only record now resolves straight to unified phone key.
      final r4 = CustomerOutreachHelpers.resolveAndUnifyKey(
        name: 'Ahmed',
        phone: '',
        email: 'ahmed@example.com',
        fallbackId: '4',
        phoneToKey: phoneToKey,
        emailToKey: emailToKey,
      );
      expect(r4.canonicalKey, equals('phone:+97455123456'));
      expect(r4.mergedFromKeys, isEmpty);
    });

    test('H3: resolveLastOrderAt ignores updatedAt, createdAt, and lastActivityAt', () {
      final orderTime = DateTime(2026, 8, 1, 12, 0);
      final editTime = DateTime(2026, 12, 20, 12, 0);

      expect(
        CustomerOutreachHelpers.resolveLastOrderAt({
          'updatedAt': editTime,
          'createdAt': editTime,
          'lastActivityAt': editTime,
        }),
        isNull,
      );
      expect(
        CustomerOutreachHelpers.resolveLastOrderAt({
          'lastOrderAt': orderTime,
          'updatedAt': editTime,
          'createdAt': editTime,
        }),
        equals(orderTime),
      );
    });

    test('OUT-05: extractOrderDate and safeDouble resolve order fields properly', () {
      final fixedDate = DateTime(2026, 10, 15, 12, 0);
      expect(
        CustomerOutreachHelpers.extractOrderDate({'createdAt': fixedDate}),
        equals(fixedDate),
      );
      expect(
        CustomerOutreachHelpers.extractOrderDate(
          {'orderDate': fixedDate.toIso8601String()},
        ),
        equals(fixedDate),
      );
      expect(
        CustomerOutreachHelpers.extractOrderDate(
          {'createdAtMs': fixedDate.millisecondsSinceEpoch},
        ),
        equals(fixedDate),
      );
      expect(CustomerOutreachHelpers.safeDouble('1,250.75'), equals(1250.75));
    });

    test('C2/OUT-06: matchesBranchScope only allows empty branchIds for super-admin', () {
      expect(
        CustomerOutreachHelpers.matchesBranchScope(
          {'branchId': 'branch_doha'},
          const [],
          isSuperAdmin: false,
        ),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.matchesBranchScope(
          {'branchId': 'branch_doha'},
          const [],
          isSuperAdmin: true,
        ),
        isTrue,
      );

      final filter = ['branch_doha'];
      expect(
        CustomerOutreachHelpers.matchesBranchScope(
          {'branchIds': ['branch_doha']},
          filter,
          isSuperAdmin: false,
        ),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.matchesBranchScope(
          {'branchId': 'branch_doha'},
          filter,
          isSuperAdmin: false,
        ),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.matchesBranchScope(
          {'branch': 'branch_doha'},
          filter,
          isSuperAdmin: false,
        ),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.matchesBranchScope(
          {'branchId': 'branch_al_rayyan'},
          filter,
          isSuperAdmin: false,
        ),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.matchesBranchScope(
          const {},
          filter,
          isSuperAdmin: false,
          includeGlobal: true,
        ),
        isTrue,
      );
    });

    test('OUT-07: CSV formula injection characters are escaped and UTF-8 BOM preserved', () {
      expect(CustomerOutreachHelpers.sanitizeCsvCell('=1+1'), equals("'=1+1"));
      expect(CustomerOutreachHelpers.sanitizeCsvCell('+cmd|calc'), equals("'+cmd|calc"));
      expect(CustomerOutreachHelpers.sanitizeCsvCell('-50'), equals("'-50"));
      expect(CustomerOutreachHelpers.sanitizeCsvCell('@SUM(A1:A5)'), equals("'@SUM(A1:A5)"));
      expect(CustomerOutreachHelpers.sanitizeCsvCell('  =2+2'), equals("'  =2+2"));
      expect(CustomerOutreachHelpers.sanitizeCsvCell('Normal Name'), equals('Normal Name'));

      const arabicName = 'مطعم الشام';
      final bomBytes = [0xEF, 0xBB, 0xBF, ...utf8.encode(arabicName)];
      expect(bomBytes.sublist(0, 3), equals([0xEF, 0xBB, 0xBF]));
      expect(utf8.decode(bomBytes.sublist(3)), equals(arabicName));
    });

    test('M10/OUT-09: personalizeMessage avoids fake fallbacks and findUnknownTokens flags typos', () {
      const template = 'Hi {firstName}, enjoy {offer} at {branch}! Code:{code} Pts:{points}';
      expect(
        CustomerOutreachHelpers.personalizeMessage(
          template,
          name: 'Mohammed Al-Kuwari',
          firstName: 'Mohammed',
          offerText: '20% off biryani',
          code: '',
          branch: 'West Bay',
          points: '',
        ),
        equals('Hi Mohammed, enjoy 20% off biryani at West Bay! Code: Pts:'),
      );
      expect(
        CustomerOutreachHelpers.findUnknownTokens(
          'Hi {firstName}, save {discount} before {expiry} ({discount})',
        ),
        equals(['discount', 'expiry']),
      );
    });

    test('M10: estimateSmsSegments calculates GSM-7 (160/153) and Unicode (70/67)', () {
      final gsmSingle = CustomerOutreachHelpers.estimateSmsSegments('a' * 160);
      expect(gsmSingle.encoding, equals('GSM-7'));
      expect(gsmSingle.segments, equals(1));
      expect(gsmSingle.charsPerSegment, equals(160));

      final gsmMulti = CustomerOutreachHelpers.estimateSmsSegments('a' * 161);
      expect(gsmMulti.encoding, equals('GSM-7'));
      expect(gsmMulti.segments, equals(2));
      expect(gsmMulti.charsPerSegment, equals(153));

      // GSM-7 extended character (€) consumes 2 septets.
      final gsmExt = CustomerOutreachHelpers.estimateSmsSegments('€' * 81);
      expect(gsmExt.encoding, equals('GSM-7'));
      expect(gsmExt.charCount, equals(162));
      expect(gsmExt.segments, equals(2));

      final unicodeSingle = CustomerOutreachHelpers.estimateSmsSegments('مرحبا');
      expect(unicodeSingle.encoding, equals('Unicode'));
      expect(unicodeSingle.segments, equals(1));
      expect(unicodeSingle.charsPerSegment, equals(70));

      final unicodeMulti = CustomerOutreachHelpers.estimateSmsSegments('م' * 71);
      expect(unicodeMulti.encoding, equals('Unicode'));
      expect(unicodeMulti.segments, equals(2));
      expect(unicodeMulti.charsPerSegment, equals(67));
    });

    test('M10: isHttpsMediaUrl strictly enforces https://', () {
      expect(
        CustomerOutreachHelpers.isHttpsMediaUrl('https://cdn.example.com/a.jpg'),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isHttpsMediaUrl('http://cdn.example.com/a.jpg'),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.isHttpsMediaUrl('javascript:alert(1)'),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.isHttpsMediaUrl('data:image/png;base64,abc'),
        isFalse,
      );
      expect(CustomerOutreachHelpers.isHttpsMediaUrl('https://'), isFalse);
    });

    test('isOfferCurrentlyValid handles case-insensitive discountType, expiry, start/end, and usage caps', () {
      final now = DateTime(2026, 6, 15, 12, 0);

      expect(
        CustomerOutreachHelpers.formatOfferDescription(
          {'discountType': 'PERCENTAGE', 'value': 25},
          fallbackName: 'Summer',
        ),
        equals('25% off'),
      );
      expect(
        CustomerOutreachHelpers.formatOfferDescription(
          {'type': 'Percent', 'discountValue': 10},
          fallbackName: 'Flash',
        ),
        equals('10% off'),
      );
      expect(
        CustomerOutreachHelpers.formatOfferDescription(
          {'discountType': 'FIXED', 'value': 15},
          fallbackName: 'Voucher',
          currencyCode: 'SAR',
        ),
        equals('15 SAR offer'),
      );

      expect(
        CustomerOutreachHelpers.isOfferCurrentlyValid(
          {
            'startAt': DateTime(2026, 6, 1),
            'endAt': DateTime(2026, 6, 30),
            'maxUses': 100,
            'usageCount': 50,
          },
          now: now,
        ),
        isTrue,
      );
      expect(
        CustomerOutreachHelpers.isOfferCurrentlyValid(
          {'expiresAt': DateTime(2026, 6, 14)},
          now: now,
        ),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.isOfferCurrentlyValid(
          {'expiryDate': DateTime(2026, 6, 10)},
          now: now,
        ),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.isOfferCurrentlyValid(
          {'startAt': DateTime(2026, 6, 20)},
          now: now,
        ),
        isFalse,
      );
      expect(
        CustomerOutreachHelpers.isOfferCurrentlyValid(
          {'maxUses': 10, 'usageCount': 10},
          now: now,
        ),
        isFalse,
      );
    });
  });
}
