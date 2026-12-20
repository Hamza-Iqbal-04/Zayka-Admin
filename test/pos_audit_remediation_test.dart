import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/pos/offline_pos_storage_queue.dart';
import 'package:mdd/services/pos/pos_firestore_mutation_service.dart';
import 'package:mdd/services/pos/pos_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('POS-03 force-clear and table action diagnostics', () {
    test('displayTableActionError preserves PosTableActionException details', () {
      const error = PosTableActionException(
        reason: 'pin_invalid',
        message: 'Invalid Manager PIN. Please check the PIN and try again.',
        code: 'permission-denied',
        operationId: 'op_fc_123',
      );

      final formatted = PosService.displayTableActionError(error);
      expect(formatted, contains('Invalid Manager PIN'));
      expect(formatted, contains('permission-denied'));
      expect(formatted, contains('op_fc_123'));
    });

    test('displayTableActionError preserves StateError and FirebaseException hints', () {
      final stateMsg = PosService.displayTableActionError(
        StateError('Table 4 already closed on another terminal'),
      );
      expect(stateMsg, contains('Table 4 already closed'));
      expect(stateMsg, isNot(startsWith('Bad state:')));

      final firebaseMsg = PosService.displayTableActionError(
        FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
          message: 'Missing or insufficient permissions.',
        ),
      );
      expect(firebaseMsg, contains('Firestore rules'));
    });
  });

  group('POS-05 offline vault v2 encryption and tamper protection', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('queueOrder encrypts payload at rest and does not expose PII in localStorage', () async {
      final queued = await OfflinePosStorageQueue.queueOrder(
        branchId: 'branch_main',
        orderPayload: {
          'orderNumber': 'OFF-9001',
          'customerName': 'Alice Secret',
          'customerPhone': '55512345',
          'items': [
            {'productId': 'item_1', 'name': 'Halo-Halo', 'quantity': 2, 'price': 25.0},
          ],
          'totalAmount': 50.0,
        },
        orderType: 'dineIn',
        tableId: 'T1',
        tableName: 'Table 1',
        customerName: 'Alice Secret',
        customerPhone: '55512345',
        totalAmount: 50.0,
        itemCount: 2,
      );

      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(OfflinePosStorageQueue.storageKey) ?? [];
      expect(rawList, hasLength(1));

      final rawEntry = rawList.single;
      expect(rawEntry, isNot(contains('Alice Secret')));
      expect(rawEntry, isNot(contains('55512345')));
      expect(rawEntry, isNot(contains('Halo-Halo')));

      final envelope = jsonDecode(rawEntry) as Map<String, dynamic>;
      expect(envelope['_sealed'], isTrue);
      expect(envelope['v'], 2);
      expect(envelope['nonce'], isNotEmpty);
      expect(envelope['sig'], isNotEmpty);

      // Even base64-decoding the encrypted payload must not yield readable UTF-8 JSON.
      final cipherBytes = base64Decode(envelope['payload'].toString());
      final cipherAsLatin1 = String.fromCharCodes(cipherBytes);
      expect(cipherAsLatin1, isNot(contains('Alice Secret')));
      expect(cipherAsLatin1, isNot(contains('55512345')));

      final restored = await OfflinePosStorageQueue.getPendingOrders(branchId: 'branch_main');
      expect(restored, hasLength(1));
      expect(restored.single.localVaultId, queued.localVaultId);
      expect(restored.single.customerName, 'Alice Secret');
      expect(restored.single.customerPhone, '55512345');
      expect(restored.single.totalAmount, 50.0);
    });

    test('tampered v2 cipher payload is rejected during load', () async {
      await OfflinePosStorageQueue.queueOrder(
        branchId: 'branch_main',
        orderPayload: {
          'items': [
            {'productId': 'item_1', 'quantity': 1, 'price': 10.0},
          ],
        },
        orderType: 'takeaway',
        totalAmount: 10.0,
        itemCount: 1,
      );

      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(OfflinePosStorageQueue.storageKey) ?? [];
      final decoded = jsonDecode(rawList.single) as Map<String, dynamic>;
      decoded['payload'] = base64Encode(utf8.encode('tampered-ciphertext'));
      await prefs.setStringList(
        OfflinePosStorageQueue.storageKey,
        [jsonEncode(decoded)],
      );

      final restored = await OfflinePosStorageQueue.getPendingOrders(branchId: 'branch_main');
      expect(restored, isEmpty);
    });

    test('legacy v1 sealed entry migrates cleanly and rejects v1 tampering', () async {
      final prefs = await SharedPreferences.getInstance();
      final orderMap = {
        'localVaultId': 'vault_legacy_1',
        'branchId': 'branch_main',
        'terminalDeviceId': 'term_1',
        'createdAt': DateTime.now().toIso8601String(),
        'orderPayload': {'items': []},
        'semanticFingerprint': 'fp_legacy',
        'orderType': 'takeaway',
        'totalAmount': 12.0,
        'itemCount': 1,
        'status': 'pending',
      };
      final b64 = base64Encode(utf8.encode(jsonEncode(orderMap)));
      final validSig = sha256
          .convert(utf8.encode('${b64}ZaykaPosOfflineOrderVaultHmacSalt_2026'))
          .toString();
      final validLegacyEntry = jsonEncode({
        '_sealed': true,
        'payload': b64,
        'sig': validSig,
      });
      final tamperedLegacyEntry = jsonEncode({
        '_sealed': true,
        'payload': b64,
        'sig': '0' * 64,
      });
      await prefs.setStringList(
        OfflinePosStorageQueue.storageKey,
        [validLegacyEntry, tamperedLegacyEntry],
      );

      final restored = await OfflinePosStorageQueue.getPendingOrders(branchId: 'branch_main');
      expect(restored, hasLength(1));
      expect(restored.single.localVaultId, 'vault_legacy_1');
      expect(restored.single.totalAmount, 12.0);
    });
  });
}
