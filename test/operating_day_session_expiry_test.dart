import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/LoginScreen.dart';
import 'package:mdd/services/core/session_expiry_service.dart';
import 'package:mdd/theme/app_theme_tokens.dart';

Map<String, dynamic> _uniformSchedule(List<Map<String, dynamic>> slots) {
  const days = [
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
  ];
  return {
    for (final d in days)
      d: {
        'isOpen': true,
        'slots': slots,
      },
  };
}

void main() {
  group('SessionExpiryPolicy.computeNextSessionExpiry', () {
    test('daytime schedule 09:00-22:00 grants post-close grace until 04:00 AM next day (Asia/Qatar)', () {
      final schedule = _uniformSchedule([
        {'open': '09:00', 'close': '22:00'},
      ]);
      // Login Monday 08:30 Doha = 05:30 UTC
      final loginUtc = DateTime.utc(2026, 4, 6, 5, 30);
      final expiryUtc = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule,
        timeZoneName: 'Asia/Qatar',
      );
      // 22:00 Doha + 6h max grace = Tue 04:00 Doha = Tue 01:00 UTC
      expect(expiryUtc, DateTime.utc(2026, 4, 7, 1, 0));
    });

    test('login after closing time (22:30 Doha) stays active for EOD cleanup until 04:00 AM', () {
      final schedule = _uniformSchedule([
        {'open': '09:00', 'close': '22:00'},
      ]);
      // Mon 22:30 Doha = Mon 19:30 UTC
      final loginUtc = DateTime.utc(2026, 4, 6, 19, 30);
      final expiryUtc = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule,
        timeZoneName: 'Asia/Qatar',
      );
      expect(expiryUtc, DateTime.utc(2026, 4, 7, 1, 0));
      expect(expiryUtc.difference(loginUtc).inMinutes, 330); // 5.5h grace
    });

    test('login 10 min before cutoff (03:50 Doha) skips immediate logout and advances to next day', () {
      final schedule = _uniformSchedule([
        {'open': '09:00', 'close': '22:00'},
      ]);
      // Tue 03:50 Doha = Tue 00:50 UTC
      final loginUtc = DateTime.utc(2026, 4, 7, 0, 50);
      final expiryUtc = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule,
        timeZoneName: 'Asia/Qatar',
      );
      // Should advance to Wed 04:00 Doha capped at 24h from login (Wed 00:50 UTC)
      expect(expiryUtc.isAfter(loginUtc.add(const Duration(hours: 20))), isTrue);
      expect(
        expiryUtc.difference(loginUtc) <= SessionExpiryPolicy.maxSessionLifetime,
        isTrue,
      );
    });

    test('split shift (11:00-15:00 and 17:00-23:00) never logs out during midday break', () {
      final schedule = _uniformSchedule([
        {'open': '11:00', 'close': '15:00'},
        {'open': '17:00', 'close': '23:00'},
      ]);
      // Mon 11:00 Doha = Mon 08:00 UTC
      final loginUtc = DateTime.utc(2026, 4, 6, 8, 0);
      final expiryUtc = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule,
        timeZoneName: 'Asia/Qatar',
      );
      // 23:00 Doha + 6h = Tue 05:00 Doha = Tue 02:00 UTC
      expect(expiryUtc, DateTime.utc(2026, 4, 7, 2, 0));
    });

    test('overnight shift (12:00-02:00) does not expire at midnight or 02:00 close', () {
      final schedule = _uniformSchedule([
        {'open': '12:00', 'close': '02:00'},
      ]);
      // Mon 21:00 Doha = Mon 18:00 UTC
      final loginUtc = DateTime.utc(2026, 4, 6, 18, 0);
      final expiryUtc = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule,
        timeZoneName: 'Asia/Qatar',
      );
      // Close = Tue 02:00 Doha, +6h = Tue 08:00 Doha = Tue 05:00 UTC
      expect(expiryUtc, DateTime.utc(2026, 4, 7, 5, 0));
    });

    test('short overnight gap (06:00-02:00) sets cutoff 1h before next open (05:00 AM)', () {
      final schedule = _uniformSchedule([
        {'open': '06:00', 'close': '02:00'},
      ]);
      // Mon 18:00 Doha = Mon 15:00 UTC
      final loginUtc = DateTime.utc(2026, 4, 6, 15, 0);
      final expiryUtc = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule,
        timeZoneName: 'Asia/Qatar',
      );
      // Next open = Tue 06:00 Doha, -1h = Tue 05:00 Doha = Tue 02:00 UTC
      expect(expiryUtc, DateTime.utc(2026, 4, 7, 2, 0));
    });

    test('24-hour operation and empty schedule fall back cleanly to 04:00 AM branch cutoff', () {
      final schedule24h = _uniformSchedule([
        {'open': '00:00', 'close': '00:00', 'is24Hours': true},
      ]);
      final loginUtc = DateTime.utc(2026, 4, 6, 7, 0); // 10:00 Doha
      final exp24 = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule24h,
        timeZoneName: 'Asia/Qatar',
      );
      final expEmpty = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: const {},
        timeZoneName: 'Asia/Qatar',
      );
      // Tue 04:00 Doha = Tue 01:00 UTC
      expect(exp24, DateTime.utc(2026, 4, 7, 1, 0));
      expect(expEmpty, DateTime.utc(2026, 4, 7, 1, 0));
    });

    test('multi-day holiday closure still enforces bounded daily expiry', () {
      final schedule = _uniformSchedule([
        {'open': '09:00', 'close': '22:00'},
      ]);
      final holidays = [
        {
          'name': 'Eid Closure',
          'date': '2026-04-06T00:00:00.000+03:00',
          'endDate': '2026-04-10T00:00:00.000+03:00',
          'type': 'Fully Closed',
        },
      ];
      final loginUtc = DateTime.utc(2026, 4, 6, 7, 0); // Mon 10:00 Doha
      final expiryUtc = SessionExpiryPolicy.computeNextSessionExpiry(
        loginTime: loginUtc,
        workingHours: schedule,
        holidayClosures: holidays,
        timeZoneName: 'Asia/Qatar',
      );
      expect(
        expiryUtc.difference(loginUtc) <= SessionExpiryPolicy.maxSessionLifetime,
        isTrue,
      );
      expect(
        expiryUtc.difference(loginUtc) >=
            SessionExpiryPolicy.minSessionAfterLogin,
        isTrue,
      );
    });
  });

  group('SessionExpiryPolicy.evaluateSession', () {
    final start = DateTime.utc(2026, 4, 6, 6, 0);
    final exp = DateTime.utc(2026, 4, 7, 1, 0);

    test('valid inside operating-day window', () {
      final res = SessionExpiryPolicy.evaluateSession(
        currentUid: 'u1',
        storedUid: 'u1',
        startedAt: start,
        expiresAt: exp,
        lastActivityAt: start,
        now: DateTime.utc(2026, 4, 6, 20, 0),
      );
      expect(res.isValid, isTrue);
      expect(res.reason, SessionExpiryReason.none);
    });

    test('expires when operating-day boundary passes', () {
      final res = SessionExpiryPolicy.evaluateSession(
        currentUid: 'u1',
        storedUid: 'u1',
        startedAt: start,
        expiresAt: exp,
        lastActivityAt: DateTime.utc(2026, 4, 7, 0, 55),
        now: DateTime.utc(2026, 4, 7, 1, 0),
      );
      expect(res.isValid, isFalse);
      expect(res.reason, SessionExpiryReason.operatingDayEnded);
    });

    test('rejects UID mismatch, clock rollback, and >24h hard cap', () {
      final mismatch = SessionExpiryPolicy.evaluateSession(
        currentUid: 'u2',
        storedUid: 'u1',
        startedAt: start,
        expiresAt: exp,
        lastActivityAt: start,
        now: start.add(const Duration(hours: 1)),
      );
      expect(mismatch.isValid, isFalse);
      expect(mismatch.reason, SessionExpiryReason.accountMismatch);

      final rollback = SessionExpiryPolicy.evaluateSession(
        currentUid: 'u1',
        storedUid: 'u1',
        startedAt: start,
        expiresAt: exp,
        lastActivityAt: start,
        now: start.subtract(const Duration(minutes: 30)),
      );
      expect(rollback.isValid, isFalse);
      expect(rollback.reason, SessionExpiryReason.clockTampered);

      final hardCap = SessionExpiryPolicy.evaluateSession(
        currentUid: 'u1',
        storedUid: 'u1',
        startedAt: start,
        expiresAt: start.add(const Duration(hours: 48)),
        lastActivityAt: start.add(const Duration(hours: 23)),
        now: start.add(const Duration(hours: 24)),
      );
      expect(hardCap.isValid, isFalse);
      expect(hardCap.reason, SessionExpiryReason.maxLifetimeExceeded);
    });

    test('migrates legacy sessions and expires stale >24h legacy sessions', () {
      final recentLegacy = SessionExpiryPolicy.evaluateSession(
        currentUid: 'u1',
        storedUid: null,
        startedAt: null,
        expiresAt: null,
        lastActivityAt: DateTime.utc(2026, 4, 6, 10, 0),
        now: DateTime.utc(2026, 4, 6, 12, 0),
      );
      expect(recentLegacy.isValid, isTrue);
      expect(recentLegacy.needsLegacyMigration, isTrue);

      final staleLegacy = SessionExpiryPolicy.evaluateSession(
        currentUid: 'u1',
        storedUid: null,
        startedAt: null,
        expiresAt: null,
        lastActivityAt: DateTime.utc(2026, 4, 4, 10, 0),
        now: DateTime.utc(2026, 4, 6, 12, 0),
      );
      expect(staleLegacy.isValid, isFalse);
      expect(staleLegacy.reason, SessionExpiryReason.operatingDayEnded);
    });
  });

  testWidgets('LoginScreen displays operating-day sessionNotice banner cleanly at 1024x768',
      (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final notice = SessionExpiryReason.operatingDayEnded.userNotice!;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(
          extensions: [AppThemeColors.light(Colors.blue)],
        ),
        home: LoginScreen(sessionNotice: notice),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(notice), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
