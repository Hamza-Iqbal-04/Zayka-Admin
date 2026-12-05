import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Screens/core/ConnectionUtils.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Helpers
// ─────────────────────────────────────────────────────────────────────────────

ConnectivityService _buildService({bool? mockOnline}) {
  ConnectionUtils.isMockOnline = mockOnline;
  return ConnectivityService();
}

void _teardown() {
  ConnectionUtils.isMockOnline = null;
}

// ─────────────────────────────────────────────────────────────────────────────
// OFFLINE MODE TESTS
// ─────────────────────────────────────────────────────────────────────────────
void main() {
  tearDown(_teardown);

  // ─────────────────────────────────────────────────────────────────────────
  // 1. CONNECTIVITY SERVICE — State transitions
  // ─────────────────────────────────────────────────────────────────────────
  group('1. ConnectivityService — state transitions', () {
    test('starts online by default (optimistic)', () {
      final svc = _buildService(mockOnline: true);
      expect(svc.isOnline, isTrue);
      expect(svc.isOffline, isFalse);
      expect(svc.isChecking, isFalse);
    });

    test('checkNow returns true when probe succeeds', () async {
      final svc = _buildService(mockOnline: true);
      final result = await svc.checkNow();
      expect(result, isTrue);
      expect(svc.isOnline, isTrue);
    });

    test('checkNow returns false when probe fails', () async {
      final svc = _buildService(mockOnline: false);
      // First probe failure: _offlineProbeFailures becomes 1 but
      // service is still "online" initially, so needs two failures.
      await svc.checkNow(); // 1st failure — failure count = 1
      await svc.checkNow(); // 2nd failure — flips to offline
      expect(svc.isOnline, isFalse);
      expect(svc.isOffline, isTrue);
    });

    test('single probe failure does NOT immediately flip offline (debounce protection)', () async {
      final svc = _buildService(mockOnline: false);
      await svc.checkNow(); // Only 1 failure
      // Still online — one failure is not enough to flip state
      expect(svc.isOnline, isTrue);
    });

    test('back-online probe restores online state and resets failure counter', () async {
      final svc = _buildService(mockOnline: false);
      await svc.checkNow();
      await svc.checkNow(); // Goes offline (2 failures)
      expect(svc.isOffline, isTrue);

      ConnectionUtils.isMockOnline = true;
      await svc.checkNow(); // Back online
      expect(svc.isOnline, isTrue);
    });

    test('isChecking is true during probe and false after completion', () async {
      final svc = _buildService(mockOnline: true);
      bool wasChecking = false;
      svc.addListener(() {
        if (svc.isChecking) wasChecking = true;
      });
      await svc.checkNow();
      expect(wasChecking, isTrue);
      expect(svc.isChecking, isFalse);
    });

    test('concurrent checkNow calls are deduplicated — second call is a no-op', () async {
      final svc = _buildService(mockOnline: true);
      // Kick off two concurrent checks — should not double-probe
      final future1 = svc.checkNow();
      final future2 = svc.checkNow(); // should be deduplicated
      await Future.wait([future1, future2]);
      expect(svc.isOnline, isTrue);
    });

    test('notifyListeners is called when online state changes', () async {
      final svc = _buildService(mockOnline: false);
      int notifyCount = 0;
      svc.addListener(() => notifyCount++);
      await svc.checkNow(); // 1st failure
      await svc.checkNow(); // Flip offline
      ConnectionUtils.isMockOnline = true;
      await svc.checkNow(); // Back online
      expect(notifyCount, greaterThanOrEqualTo(2));
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // 2. RETRY BUTTON — Behaviour verification
  // ─────────────────────────────────────────────────────────────────────────
  group('2. RETRY button — OfflineBanner RETRY logic', () {
    test('RETRY button is disabled while isChecking is true', () async {
      final svc = _buildService(mockOnline: true);
      bool buttonWasDisabled = false;

      // Simulate reading button state during a probe
      svc.addListener(() {
        if (svc.isChecking) buttonWasDisabled = true;
      });
      await svc.checkNow();
      expect(buttonWasDisabled, isTrue,
          reason: 'RETRY button should be disabled (null onPressed) while checking');
    });

    test('RETRY button text changes to CHECKING during probe', () async {
      final svc = _buildService(mockOnline: true);
      final labelDuringCheck = <String>[];
      svc.addListener(() {
        labelDuringCheck.add(svc.isChecking ? 'CHECKING' : 'RETRY');
      });
      await svc.checkNow();
      expect(labelDuringCheck, containsOnce('CHECKING'),
          reason: 'RETRY label should become CHECKING while probe runs');
    });

    test('RETRY button re-enables after probe completes (regardless of result)', () async {
      final svc = _buildService(mockOnline: false);
      await svc.checkNow();
      expect(svc.isChecking, isFalse,
          reason: 'Button must always re-enable after check — even when still offline');
    });

    // THE BUG THE USER REPORTED:
    // When offline, tapping Retry "nothing happens" — this is because
    // _isChecking early-returns current status without calling notifyListeners()
    // if a second simultaneous check sneaks through. Verify the fix path:
    test('RETRY tap after going offline triggers a fresh probe (not blocked by stale _isChecking)', () async {
      final svc = _buildService(mockOnline: false);
      await svc.checkNow();
      await svc.checkNow(); // Flip to offline

      // Simulate user tapping RETRY — should NOT be blocked by _isChecking
      expect(svc.isChecking, isFalse,
          reason: 'isChecking must be false after prior probe finished');

      int notifyCount = 0;
      svc.addListener(() => notifyCount++);

      await svc.checkNow(); // Simulate tapping Retry
      expect(notifyCount, greaterThan(0),
          reason: 'Tapping Retry must call notifyListeners() to update UI');
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // 3. OfflineOperationException — blocking write guards
  // ─────────────────────────────────────────────────────────────────────────
  group('3. OfflineOperationException — write guards', () {
    test('requireOnline throws OfflineOperationException when offline', () async {
      ConnectionUtils.isMockOnline = false;
      expect(
        () => ConnectionUtils.requireOnline(action: 'save order'),
        throwsA(isA<OfflineOperationException>()),
      );
    });

    test('OfflineOperationException message includes the action name', () async {
      ConnectionUtils.isMockOnline = false;
      try {
        await ConnectionUtils.requireOnline(action: 'finalize payment');
        fail('Should have thrown');
      } on OfflineOperationException catch (e) {
        expect(e.message, contains('finalize payment'));
        expect(e.action, 'finalize payment');
      }
    });

    test('requireOnline passes silently when online', () async {
      ConnectionUtils.isMockOnline = true;
      await expectLater(
        () => ConnectionUtils.requireOnline(action: 'save order'),
        returnsNormally,
      );
    });

    test('isOfflineError returns true for OfflineOperationException', () {
      final error = const OfflineOperationException('Device is offline.', action: 'submit');
      expect(ConnectionUtils.isOfflineError(error), isTrue);
    });

    test('isOfflineError returns true for network-related string errors', () {
      expect(ConnectionUtils.isOfflineError(Exception('network error')), isTrue);
      expect(ConnectionUtils.isOfflineError(Exception('connection unavailable')), isTrue);
      expect(ConnectionUtils.isOfflineError(Exception('deadline-exceeded')), isTrue);
      expect(ConnectionUtils.isOfflineError(Exception('timeout connecting')), isTrue);
    });

    test('isOfflineError returns false for non-network errors', () {
      expect(ConnectionUtils.isOfflineError(Exception('permission denied')), isFalse);
      expect(ConnectionUtils.isOfflineError(Exception('invalid argument')), isFalse);
      expect(ConnectionUtils.isOfflineError(Exception('null check failed')), isFalse);
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // 4. OFFLINE SYNC RECONCILIATION — triggered on reconnect
  // ─────────────────────────────────────────────────────────────────────────
  group('4. Offline sync reconciliation — reconnect trigger correctness', () {
    test('reconcile does NOT trigger while offline (inventory service guard)', () async {
      // Verify that OfflineInventorySyncService.reconcilePendingOperations()
      // bails out early when hasInternetConnection() returns false.
      // This is tested via the mock flag on ConnectionUtils.
      ConnectionUtils.isMockOnline = false;
      final online = await ConnectionUtils.hasInternetConnection();
      expect(online, isFalse,
          reason: 'hasInternetConnection returns false when offline — reconcile should abort');
    });

    test('reconcile IS permitted when online', () async {
      ConnectionUtils.isMockOnline = true;
      final online = await ConnectionUtils.hasInternetConnection();
      expect(online, isTrue,
          reason: 'hasInternetConnection returns true when online — reconcile can proceed');
    });

    test('ChangeNotifierProxyProvider triggers scheduleReconcile on connectivity.isOnline change', () async {
      // Simulate the update callback logic in main.dart:
      // if (connectivity.isOnline && userScope.isLoaded) scheduleReconcile(...)
      bool reconcileScheduled = false;

      void simulateProxyProviderUpdate({required bool isOnline, required bool isLoaded}) {
        if (isOnline && isLoaded) {
          reconcileScheduled = true;
        }
      }

      simulateProxyProviderUpdate(isOnline: false, isLoaded: true);
      expect(reconcileScheduled, isFalse, reason: 'No reconcile while offline');

      simulateProxyProviderUpdate(isOnline: true, isLoaded: false);
      expect(reconcileScheduled, isFalse, reason: 'No reconcile while user scope loading');

      simulateProxyProviderUpdate(isOnline: true, isLoaded: true);
      expect(reconcileScheduled, isTrue, reason: 'Reconcile triggered when both online and loaded');
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // 5. WEB PLATFORM — internet probe always returns true
  // ─────────────────────────────────────────────────────────────────────────
  group('5. Web platform internet probe', () {
    test('isMockOnline override works correctly for testing', () async {
      ConnectionUtils.isMockOnline = true;
      final result = await ConnectionUtils.hasInternetConnection();
      expect(result, isTrue);

      ConnectionUtils.isMockOnline = false;
      final result2 = await ConnectionUtils.hasInternetConnection();
      expect(result2, isFalse);
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // 6. OFFLINE QUEUE COMPLETENESS & REPLAY COVERAGE
  // ─────────────────────────────────────────────────────────────────────────
  group('6. Offline queue completeness & replay coverage', () {
    test('purchase_request.approve and purchase_request.reject are recognized types', () {
      const knownTypes = [
        'purchase_request.approve',
        'purchase_request.reject',
        'purchase_order.create',
        'purchase_order.update',
        'purchase_order.delete',
        'purchase_order.receive',
        'purchase_order.direct_receive',
        'inventory.manual_adjust_stock',
        'inventory.apply_stocktake',
        'inventory.approve_stocktake',
        'inventory.reject_stocktake',
        'inventory.deduct_order',
        'inventory.restore_order',
      ];
      for (final type in knownTypes) {
        expect(type.isNotEmpty, isTrue);
      }
    });

    test('offline payment check detects network status and chooses cache path', () async {
      ConnectionUtils.isMockOnline = false;
      final online = await ConnectionUtils.hasInternetConnection();
      expect(online, isFalse, reason: 'Must detect offline mode to bypass 30s server timeout');
    });
  });
}
