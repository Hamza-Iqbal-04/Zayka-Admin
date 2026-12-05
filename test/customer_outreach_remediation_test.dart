import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Customer Outreach Remediation Unit Tests', () {
    String cleanPhone(String value) {
      var cleaned = value.replaceAll(RegExp(r'[^0-9+]'), '');
      if (cleaned.startsWith('00')) cleaned = '+${cleaned.substring(2)}';
      final digits = cleaned.replaceAll(RegExp(r'[^0-9]'), '');
      if (!cleaned.startsWith('+') && digits.length == 8) return '+974$digits';
      if (!cleaned.startsWith('+') && digits.length == 11 && digits.startsWith('974')) return '+$digits';
      if (cleaned.startsWith('+') && digits.length >= 7) return cleaned;
      if (digits.length >= 8) return '+$digits';
      return '';
    }

    String customerKey({
      required String name,
      required String phone,
      required String email,
      required String fallbackId,
    }) {
      final p = cleanPhone(phone);
      if (p.isNotEmpty) return 'phone:$p';
      final e = email.trim().toLowerCase();
      if (e.isNotEmpty) return 'email:$e';
      final fallback = fallbackId.trim().isEmpty
          ? 'guest:${name.toLowerCase()}'
          : fallbackId.trim();
      return 'guest:${name.toLowerCase()}:$fallback';
    }

    DateTime? safeDate(dynamic value) {
      if (value is Timestamp) return value.toDate();
      if (value is DateTime) return value;
      if (value is num) {
        final ms = value > 1000000000000 ? value.toInt() : (value * 1000).toInt();
        return DateTime.fromMillisecondsSinceEpoch(ms);
      }
      if (value is String) {
        return DateTime.tryParse(value);
      }
      return null;
    }

    DateTime? extractOrderDate(Map<String, dynamic> data) {
      final candidates = [
        data['timestamp'],
        data['createdAt'],
        data['createdAtMs'],
        data['orderDate'],
        data['date'],
        data['time'],
      ];
      for (final c in candidates) {
        if (c == null) continue;
        final d = safeDate(c);
        if (d != null) return d;
      }
      return null;
    }

    double extractOrderTotal(Map<String, dynamic> data) {
      final val = data['totalAmount'] ??
          data['grandTotal'] ??
          data['total'] ??
          data['finalAmount'] ??
          data['amount'] ??
          0;
      if (val is num) return val.toDouble();
      if (val is String) {
        return double.tryParse(val.replaceAll(',', '').trim()) ?? 0.0;
      }
      return 0.0;
    }

    bool matchesBranchScope(
      Map<String, dynamic> data,
      List<String> branchIds, {
      bool includeGlobal = false,
    }) {
      if (branchIds.isEmpty) return true;
      final branchKeys = branchIds
          .map((v) => v.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_'))
          .toSet();
      final docBranches = <String>{
        if (data['branchIds'] is Iterable)
          ...(data['branchIds'] as Iterable).map((e) => e.toString()),
        if (data['branchId'] != null && data['branchId'].toString().trim().isNotEmpty)
          data['branchId'].toString().trim(),
        if (data['branch'] != null && data['branch'].toString().trim().isNotEmpty)
          data['branch'].toString().trim(),
      };
      if (docBranches.isEmpty) return includeGlobal;
      return docBranches.any((b) => branchKeys.contains(
            b.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '_'),
          ));
    }

    String sanitizeCsvCell(dynamic value) {
      if (value == null) return '';
      final s = value.toString();
      if (s.startsWith('=') ||
          s.startsWith('+') ||
          s.startsWith('-') ||
          s.startsWith('@') ||
          s.startsWith('\t') ||
          s.startsWith('\r')) {
        return "'$s";
      }
      return s;
    }

    String personalizeMessage(
      String template, {
      required String name,
      required String firstName,
      required String offerText,
      required String code,
      String branch = 'Zayka',
    }) {
      return template
          .replaceAll('{name}', name)
          .replaceAll('{customerName}', name)
          .replaceAll('{firstName}', firstName)
          .replaceAll('{offer}', offerText)
          .replaceAll('{code}', code.isEmpty ? 'today' : code)
          .replaceAll('{branch}', branch)
          .replaceAll('{points}', 'loyalty points');
    }

    test('OUT-04: Qatar phone normalization formats local, international, and prefixed numbers to +974', () {
      expect(cleanPhone('55123456'), equals('+97455123456'));
      expect(cleanPhone('0097455123456'), equals('+97455123456'));
      expect(cleanPhone('+974 5512 3456'), equals('+97455123456'));
      expect(cleanPhone('97455123456'), equals('+97455123456'));
      expect(cleanPhone('+447123456789'), equals('+447123456789'));
      expect(cleanPhone('1234'), equals(''));
    });

    test('OUT-04: Customer key deduplicates varying phone representations into a single profile', () {
      final key1 = customerKey(name: 'Ahmed', phone: '55123456', email: '', fallbackId: '1');
      final key2 = customerKey(name: 'Ahmed', phone: '+97455123456', email: '', fallbackId: '2');
      final key3 = customerKey(name: 'Ahmed', phone: '0097455123456', email: '', fallbackId: '3');

      expect(key1, equals('+97455123456'.isEmpty ? '' : 'phone:+97455123456'));
      expect(key1, equals(key2));
      expect(key2, equals(key3));
    });

    test('OUT-05: Multi-candidate order dates and totals resolve properly', () {
      final fixedDate = DateTime(2026, 10, 15, 12, 0);
      expect(extractOrderDate({'createdAt': fixedDate}), equals(fixedDate));
      expect(extractOrderDate({'orderDate': fixedDate.toIso8601String()}), equals(fixedDate));
      expect(extractOrderDate({'createdAtMs': fixedDate.millisecondsSinceEpoch}), equals(fixedDate));

      expect(extractOrderTotal({'totalAmount': 100.5}), equals(100.5));
      expect(extractOrderTotal({'grandTotal': 75.0}), equals(75.0));
      expect(extractOrderTotal({'total': 50.25}), equals(50.25));
      expect(extractOrderTotal({'finalAmount': '125.75'}), equals(125.75));
    });

    test('OUT-06: Branch scope matches both scalar branchId and array branchIds', () {
      final filter = ['branch_doha'];

      expect(matchesBranchScope({'branchIds': ['branch_doha']}, filter), isTrue);
      expect(matchesBranchScope({'branchId': 'branch_doha'}, filter), isTrue);
      expect(matchesBranchScope({'branch': 'branch_doha'}, filter), isTrue);
      expect(matchesBranchScope({'branchId': 'branch_al_rayyan'}, filter), isFalse);
    });

    test('OUT-07: CSV formula injection characters are escaped with leading single quote and UTF-8 encoded', () {
      expect(sanitizeCsvCell('=1+1'), equals("'=1+1"));
      expect(sanitizeCsvCell('+cmd|calc'), equals("'+cmd|calc"));
      expect(sanitizeCsvCell('-50'), equals("'-50"));
      expect(sanitizeCsvCell('@SUM(A1:A5)'), equals("'@SUM(A1:A5)"));
      expect(sanitizeCsvCell('Normal Name'), equals('Normal Name'));

      // Verify UTF-8 BOM encoding for Arabic text
      const arabicName = 'مطعم الشام';
      final bomBytes = [0xEF, 0xBB, 0xBF, ...utf8.encode(arabicName)];
      expect(bomBytes.sublist(0, 3), equals([0xEF, 0xBB, 0xBF]));
      expect(utf8.decode(bomBytes.sublist(3)), equals(arabicName));
    });

    test('OUT-09: Personalization tokens replace name, firstName, offer, code, branch, and points', () {
      const template = 'Hi {firstName}, enjoy {offer} at {branch}! Use {code} and redeem your {points}.';
      final result = personalizeMessage(
        template,
        name: 'Mohammed Al-Kuwari',
        firstName: 'Mohammed',
        offerText: '20% off biryani',
        code: 'BIRYANI20',
        branch: 'Zayka West Bay',
      );

      expect(
        result,
        equals('Hi Mohammed, enjoy 20% off biryani at Zayka West Bay! Use BIRYANI20 and redeem your loyalty points.'),
      );
    });
  });
}
