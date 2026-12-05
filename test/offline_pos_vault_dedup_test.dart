import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mdd/services/pos/offline_pos_storage_queue.dart';
import 'package:mdd/services/pos/pos_deduplication_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('OfflinePosStorageQueue — Hard Drive Persistence & Cryptographic Vault', () {
    test('generates persistent terminal device ID', () async {
      final id1 = await OfflinePosStorageQueue.getTerminalDeviceId();
      expect(id1.startsWith('pos_term_'), isTrue);

      final id2 = await OfflinePosStorageQueue.getTerminalDeviceId();
      expect(id1, equals(id2), reason: 'Terminal ID must be persistent across calls');
    });

    test('calculates invariant semantic fingerprint regardless of item order', () {
      final itemsA = [
        {'productId': 'prod_biryani_chicken', 'quantity': 2, 'price': 30.0},
        {'productId': 'prod_coke_can', 'quantity': 1, 'price': 5.0},
      ];

      final itemsB = [
        {'productId': 'prod_coke_can', 'quantity': 1, 'price': 5.0},
        {'productId': 'prod_biryani_chicken', 'quantity': 2, 'price': 30.0},
      ];

      final fpA = OfflinePosStorageQueue.calculateSemanticFingerprint(
        branchId: 'branch_doha_main',
        tableId: 'table_04',
        customerPhone: '+974 555-1234',
        items: itemsA,
        totalAmount: 65.00,
      );

      final fpB = OfflinePosStorageQueue.calculateSemanticFingerprint(
        branchId: 'branch_doha_main',
        tableId: 'table_04',
        customerPhone: '9745551234', // Normalizes spaces and dashes
        items: itemsB,
        totalAmount: 65.00,
      );

      expect(fpA, equals(fpB), reason: 'Reordered items and normalized phone must produce identical semantic hash');
    });

    test('semantic fingerprint changes when quantity, total, or table differ', () {
      final itemsA = [
        {'productId': 'prod_biryani_chicken', 'quantity': 2, 'price': 30.0},
      ];
      final itemsDiffQty = [
        {'productId': 'prod_biryani_chicken', 'quantity': 3, 'price': 30.0},
      ];

      final fpBase = OfflinePosStorageQueue.calculateSemanticFingerprint(
        branchId: 'branch_doha_main',
        tableId: 'table_04',
        items: itemsA,
        totalAmount: 60.00,
      );

      final fpDiffQty = OfflinePosStorageQueue.calculateSemanticFingerprint(
        branchId: 'branch_doha_main',
        tableId: 'table_04',
        items: itemsDiffQty,
        totalAmount: 90.00,
      );

      final fpDiffTable = OfflinePosStorageQueue.calculateSemanticFingerprint(
        branchId: 'branch_doha_main',
        tableId: 'table_05',
        items: itemsA,
        totalAmount: 60.00,
      );

      expect(fpBase, isNot(equals(fpDiffQty)));
      expect(fpBase, isNot(equals(fpDiffTable)));
    });

    test('safely locks offline order to disk and retrieves it intact', () async {
      final orderPayload = {
        'items': [
          {'productId': 'prod_butter_chicken', 'quantity': 1, 'price': 42.0},
          {'productId': 'prod_garlic_naan', 'quantity': 2, 'price': 8.0},
        ],
        'totalAmount': 58.00,
        'tableId': 'table_12',
        'tableName': 'Table 12',
      };

      final queued = await OfflinePosStorageQueue.queueOrder(
        branchId: 'branch_al_sadd',
        orderPayload: orderPayload,
        orderType: 'dineIn',
        tableId: 'table_12',
        tableName: 'Table 12',
        totalAmount: 58.00,
        itemCount: 3,
      );

      expect(queued.localVaultId.startsWith('vault_'), isTrue);
      expect(queued.branchId, equals('branch_al_sadd'));
      expect(queued.status, equals('pending'));

      final pending = await OfflinePosStorageQueue.getPendingOrders(
        branchId: 'branch_al_sadd',
      );
      expect(pending.length, 1);
      expect(pending.first.localVaultId, equals(queued.localVaultId));
      expect(pending.first.totalAmount, 58.00);
      expect(pending.first.tableName, equals('Table 12'));
    });

    test('HMAC seal rejects tampered or corrupted vault entries', () async {
      final queued = await OfflinePosStorageQueue.queueOrder(
        branchId: 'branch_al_sadd',
        orderPayload: {'test': 'genuine_order'},
        orderType: 'takeaway',
        totalAmount: 25.00,
        itemCount: 1,
      );

      // Verify it's there
      var pending = await OfflinePosStorageQueue.getPendingOrders();
      expect(pending.length, 1);

      // Manually tamper with localStorage content
      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(OfflinePosStorageQueue.storageKey)!;
      final tamperedList = rawList.map((entry) {
        final decoded = jsonDecode(entry) as Map<String, dynamic>;
        // Tamper with payload while keeping signature
        decoded['payload'] = base64Encode(utf8.encode('{"tampered": true}'));
        return jsonEncode(decoded);
      }).toList();
      await prefs.setStringList(OfflinePosStorageQueue.storageKey, tamperedList);

      // Reading again should detect tamper signature mismatch and safely ignore
      pending = await OfflinePosStorageQueue.getPendingOrders();
      expect(pending.isEmpty, isTrue, reason: 'Tampered entry must be rejected due to HMAC mismatch');
    });

    test('removes synced order from vault cleanly', () async {
      final order = await OfflinePosStorageQueue.queueOrder(
        branchId: 'branch_1',
        orderPayload: {'test': true},
        orderType: 'dineIn',
        totalAmount: 100.0,
        itemCount: 2,
      );

      var pending = await OfflinePosStorageQueue.getPendingOrders();
      expect(pending.length, 1);

      await OfflinePosStorageQueue.removeOrder(order.localVaultId);

      pending = await OfflinePosStorageQueue.getPendingOrders();
      expect(pending.isEmpty, isTrue);
    });
  });

  group('PosDeduplicationService — Multi-Device Crash & Re-entry Edge Case', () {
    test('semantic deduplication detects identical order re-entered on another device', () {
      final queuedOrder = QueuedOfflineOrder(
        localVaultId: 'vault_1234567890',
        branchId: 'branch_qatar_main',
        terminalDeviceId: 'pos_term_cashier1',
        createdAt: DateTime.now().subtract(const Duration(minutes: 30)),
        orderPayload: {
          'items': [
            {'productId': 'item_biryani', 'quantity': 2, 'price': 30.0},
            {'productId': 'item_pepsi', 'quantity': 1, 'price': 5.0},
          ],
          'totalAmount': 65.0,
          'tableId': 'table_07',
        },
        semanticFingerprint: OfflinePosStorageQueue.calculateSemanticFingerprint(
          branchId: 'branch_qatar_main',
          tableId: 'table_07',
          items: [
            {'productId': 'item_biryani', 'quantity': 2},
            {'productId': 'item_pepsi', 'quantity': 1},
          ],
          totalAmount: 65.0,
        ),
        orderType: 'dineIn',
        tableId: 'table_07',
        tableName: 'Table 7',
        totalAmount: 65.0,
        itemCount: 3,
      );

      // Cloud order created on Terminal 2 while Terminal 1 was down
      final cloudOrderData = {
        'orderNumber': '10482',
        'branchIds': ['branch_qatar_main'],
        'orderType': 'dineIn',
        'tableId': 'table_07',
        'totalAmount': 65.0,
        'items': [
          {'productId': 'item_biryani', 'quantity': 2},
          {'productId': 'item_pepsi', 'quantity': 1},
        ],
        'placedByName': 'Terminal 2 (Cashier Fatima)',
      };

      // Test semantic comparison
      final isMatch = PosDeduplicationService.isSemanticDuplicate(
        queuedOrder,
        cloudOrderData,
      );

      expect(isMatch, isTrue,
          reason:
              'Must detect that Cashier Fatima re-entered this exact ticket on Terminal 2');
    });

    test('does not flag collision if items or table are different', () {
      final queuedOrder = QueuedOfflineOrder(
        localVaultId: 'vault_123',
        branchId: 'branch_qatar_main',
        terminalDeviceId: 'pos_term_cashier1',
        createdAt: DateTime.now().subtract(const Duration(minutes: 10)),
        orderPayload: {
          'items': [{'productId': 'item_biryani', 'quantity': 2}],
          'totalAmount': 60.0,
          'tableId': 'table_01',
        },
        semanticFingerprint: 'hash_table_1',
        orderType: 'dineIn',
        tableId: 'table_01',
        totalAmount: 60.0,
        itemCount: 2,
      );

      final differentOrderCloud = {
        'orderNumber': '10483',
        'branchIds': ['branch_qatar_main'],
        'orderType': 'dineIn',
        'tableId': 'table_02', // Different table
        'totalAmount': 60.0,
        'items': [{'productId': 'item_biryani', 'quantity': 2}],
      };

      final isMatch = PosDeduplicationService.isSemanticDuplicate(
        queuedOrder,
        differentOrderCloud,
      );
      expect(isMatch, isFalse,
          reason: 'Different table must not be considered duplicate');
    });
  });
}
