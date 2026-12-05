import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Analytics Large Screen Remediation Unit Tests', () {
    DateTime? orderTimestamp(Map<String, dynamic> data) {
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
        if (c is Timestamp) return c.toDate();
        if (c is DateTime) return c;
        if (c is num) {
          final ms = c > 1000000000000 ? c.toInt() : (c * 1000).toInt();
          return DateTime.fromMillisecondsSinceEpoch(ms);
        }
        if (c is String) {
          final parsed = DateTime.tryParse(c);
          if (parsed != null) return parsed;
        }
      }
      return null;
    }

    double orderTotal(Map<String, dynamic> data) {
      final val = data['totalAmount'] ??
          data['grandTotal'] ??
          data['total'] ??
          data['finalAmount'] ??
          data['amount'] ??
          data['subtotal'] ??
          0;
      return (val is num) ? val.toDouble() : (double.tryParse(val.toString()) ?? 0.0);
    }

    String customerKey(Map<String, dynamic> data) {
      final phone = (data['customerPhone'] ?? data['phone'] ?? '').toString().trim();
      if (phone.isNotEmpty) return phone;
      final email = (data['customerEmail'] ?? data['email'] ?? '').toString().trim();
      if (email.isNotEmpty) return email;
      final name = (data['customerName'] ?? data['name'] ?? '').toString().trim();
      if (name.isNotEmpty) return name;
      return '';
    }

    test('Timestamp extractor resolves Timestamp, DateTime, epoch ms, epoch s, and ISO strings', () {
      final now = DateTime(2026, 10, 21, 14, 30);

      expect(orderTimestamp({'timestamp': Timestamp.fromDate(now)}), equals(now));
      expect(orderTimestamp({'createdAt': now}), equals(now));
      expect(orderTimestamp({'createdAtMs': now.millisecondsSinceEpoch}), equals(now));
      expect(orderTimestamp({'orderDate': now.toIso8601String()}), equals(now));
      expect(orderTimestamp({'time': now.millisecondsSinceEpoch ~/ 1000}), equals(DateTime.fromMillisecondsSinceEpoch((now.millisecondsSinceEpoch ~/ 1000) * 1000)));
      expect(orderTimestamp({'empty': 'field'}), isNull);
    });

    test('Order total extractor resolves totalAmount, grandTotal, total, finalAmount, and string numbers', () {
      expect(orderTotal({'totalAmount': 150.5}), equals(150.5));
      expect(orderTotal({'grandTotal': 200}), equals(200.0));
      expect(orderTotal({'total': 75.25}), equals(75.25));
      expect(orderTotal({'finalAmount': '123.45'}), equals(123.45));
      expect(orderTotal({}), equals(0.0));
    });

    test('In-memory date bounding rejects orders outside requested window', () {
      final range = DateTimeRange(
        start: DateTime(2026, 10, 21, 0, 0, 0),
        end: DateTime(2026, 10, 21, 23, 59, 59, 999),
      );

      final insideOrder = {'orderDate': DateTime(2026, 10, 21, 12, 0).toIso8601String()};
      final pastOrder = {'orderDate': DateTime(2026, 10, 20, 23, 59).toIso8601String()};
      final futureOrder = {'orderDate': DateTime(2026, 10, 22, 0, 1).toIso8601String()};

      bool isWithin(Map<String, dynamic> order) {
        final ts = orderTimestamp(order);
        if (ts == null) return false;
        if (ts.isBefore(range.start) || ts.isAfter(range.end)) return false;
        return true;
      }

      expect(isWithin(insideOrder), isTrue);
      expect(isWithin(pastOrder), isFalse);
      expect(isWithin(futureOrder), isFalse);
    });

    test('Customer key extractor filters out anonymous/walk-in guests', () {
      final anonymousGuest = {'customerName': 'Guest', 'phone': ''};
      final walkIn = {'name': 'Walk-in Customer'};
      final namedCustomer = {'customerPhone': '+97455123456', 'customerName': 'Ahmed'};

      String getValidCustomerKey(Map<String, dynamic> data) {
        final key = customerKey(data);
        if (key.isEmpty ||
            key.toLowerCase() == 'guest' ||
            key.toLowerCase().contains('walk-in') ||
            key.toLowerCase() == 'anonymous') {
          return '';
        }
        return key;
      }

      expect(getValidCustomerKey(anonymousGuest), isEmpty);
      expect(getValidCustomerKey(walkIn), isEmpty);
      expect(getValidCustomerKey(namedCustomer), equals('+97455123456'));
    });

    test('Staff ID resolution falls back gracefully from staffId to staffEmail to id', () {
      String resolveStaffId(Map<String, dynamic> r) {
        final staffId = (r['staffId'] ?? '').toString().trim();
        if (staffId.isNotEmpty) return staffId;
        final staffEmail = (r['staffEmail'] ?? '').toString().trim();
        if (staffEmail.isNotEmpty) return staffEmail;
        final docId = (r['id'] ?? '').toString().trim();
        return docId;
      }

      expect(resolveStaffId({'staffId': 'EMP001', 'staffEmail': 'test@example.com'}), equals('EMP001'));
      expect(resolveStaffId({'staffId': '', 'staffEmail': 'test@example.com'}), equals('test@example.com'));
      expect(resolveStaffId({'staffId': '', 'staffEmail': '', 'id': 'doc_123'}), equals('doc_123'));
    });
  });
}
