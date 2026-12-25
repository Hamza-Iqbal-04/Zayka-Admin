import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../Widgets/TimeUtils.dart';

class OfflineAttendanceQueue {
  static const collection = 'offline_attendance_operations';
  static const _localQueueKey = 'offline_attendance_local_queue_v1';
  static const _storageSalt = 'ZaykaAttendanceSealedQueueSalt_2026';
  static const pending = 'pending';
  static const processing = 'processing';
  static const completed = 'completed';
  static const failed = 'failed';
  static const skippedFeatureDisabled = 'skipped_feature_disabled';
  static const skippedPayrollLocked = 'skipped_payroll_locked';
  static const skippedBranchDenied = 'skipped_branch_denied';
  static const skippedStaffInactive = 'skipped_staff_inactive';
  static const skippedPayloadInvalid = 'skipped_payload_invalid';
  static const skippedDuplicateOperation = 'skipped_duplicate_operation';
  static const skippedPrivilegedOperation = 'skipped_privileged_operation';

  static const skippedStatuses = {
    skippedFeatureDisabled,
    skippedPayrollLocked,
    skippedBranchDenied,
    skippedStaffInactive,
    skippedPayloadInvalid,
    skippedDuplicateOperation,
    skippedPrivilegedOperation,
  };

  static const privilegedTypes = {
    'staff.add',
    'staff.update',
    'staff.deactivate',
    'staff.delete',
    'shift.add',
    'shift.update',
    'shift.delete',
    'attendance.approve_unscheduled',
    'attendance.reject_unscheduled',
    'attendance.regularize',
    'attendance.approve_record',
    'attendance.mark_absent',
  };

  static Future<String> queueOperation({
    required String type,
    required Map<String, dynamic> payload,
    Iterable<dynamic> branchIds = const [],
    String? createdBy,
    String? description,
    String? idempotencyKey,
  }) async {
    if (privilegedTypes.contains(type.trim())) {
      throw UnsupportedError(
        'Privileged operation "$type" cannot be queued offline. Privileged mutations require online server authorization.',
      );
    }
    final normalizedBranches = normalizeBranchIds(branchIds);
    final ref = FirebaseFirestore.instance.collection(collection).doc();
    // [C-4 FIX] Use TimeUtils.nowQatar() so all queue timestamps are in restaurant
    // timezone, not the device's local time (which may be wrong on non-QAT devices).
    final now = Timestamp.fromDate(TimeUtils.nowQatar());

    final record = {
      'id': ref.id,
      'type': type,
      'payload': _sanitize(payload),
      'branchIds': normalizedBranches,
      'status': pending,
      'attempts': 0,
      'description': description ?? type,
      'createdBy': createdBy ?? '',
      'idempotencyKey': idempotencyKey ?? ref.id,
      'createdAt': now,
      'updatedAt': now,
      'lastError': null,
    };

    // [OFF-01] Persist to local disk (SharedPreferences) first as primary offline store
    await _saveToLocalStore(ref.id, record);

    // Attempt to sync to Firestore (will update Firestore offline cache if network is down)
    try {
      await ref.set(record).timeout(const Duration(milliseconds: 1500));
    } catch (_) {
      // Local queue holds copy until sync
    }

    return ref.id;
  }

  static String _sealPayload(String jsonStr) {
    final bytes = utf8.encode(jsonStr);
    final b64 = base64Encode(bytes);
    final hash = sha256.convert(utf8.encode(b64 + _storageSalt)).toString();
    return jsonEncode({'_sealed': true, 'payload': b64, 'sig': hash});
  }

  static String? _unsealPayload(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['_sealed'] == true) {
        final b64 = decoded['payload']?.toString() ?? '';
        final sig = decoded['sig']?.toString() ?? '';
        final expectedSig = sha256.convert(utf8.encode(b64 + _storageSalt)).toString();
        if (sig != expectedSig) {
          debugPrint('⚠️ [OfflineAttendanceQueue] Tampering detected in offline queue entry! Signature mismatch.');
          return null;
        }
        return utf8.decode(base64Decode(b64));
      }
      return raw;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _saveToLocalStore(String id, Map<String, dynamic> data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_localQueueKey) ?? [];
      final encodable = _makeEncodable(data);
      final jsonStr = jsonEncode(encodable);
      list.add(_sealPayload(jsonStr));
      await prefs.setStringList(_localQueueKey, list);
    } catch (_) {}
  }

  static Future<List<Map<String, dynamic>>> getLocalPendingQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_localQueueKey) ?? [];
      final results = <Map<String, dynamic>>[];
      for (final s in list) {
        final unsealed = _unsealPayload(s);
        if (unsealed != null && unsealed.isNotEmpty) {
          try {
            results.add(jsonDecode(unsealed) as Map<String, dynamic>);
          } catch (_) {}
        }
      }
      return results;
    } catch (_) {
      return [];
    }
  }

  static Future<void> removeFromLocalQueue(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_localQueueKey) ?? [];
      list.removeWhere((item) {
        try {
          final unsealed = _unsealPayload(item);
          if (unsealed == null) return true; // remove tampered/corrupt
          final map = jsonDecode(unsealed) as Map<String, dynamic>;
          return map['id'] == id;
        } catch (_) {
          return true;
        }
      });
      await prefs.setStringList(_localQueueKey, list);
    } catch (_) {}
  }

  static Future<void> syncLocalQueueToFirestore() async {
    try {
      final localItems = await getLocalPendingQueue();
      if (localItems.isEmpty) return;
      final firestore = FirebaseFirestore.instance;
      for (final item in localItems) {
        final id = item['id']?.toString();
        if (id == null || id.isEmpty) continue;
        final docRef = firestore.collection(collection).doc(id);
        final snap = await docRef.get();
        if (!snap.exists) {
          final rehydrated = _rehydrateFromLocal(item);
          await docRef.set(rehydrated, SetOptions(merge: true));
        }
      }
    } catch (_) {}
  }

  static dynamic _makeEncodable(dynamic value) {
    if (value is Timestamp) {
      return {'_isTimestamp': true, 'iso': value.toDate().toIso8601String()};
    }
    if (value is DateTime) {
      return {'_isTimestamp': true, 'iso': value.toIso8601String()};
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), _makeEncodable(v)));
    }
    if (value is Iterable) {
      return value.map(_makeEncodable).toList();
    }
    return value;
  }

  static dynamic _rehydrateFromLocal(dynamic value) {
    if (value is Map && value['_isTimestamp'] == true && value['iso'] is String) {
      final dt = DateTime.tryParse(value['iso'] as String);
      if (dt != null) return Timestamp.fromDate(dt);
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), _rehydrateFromLocal(v)));
    }
    if (value is Iterable) {
      return value.map(_rehydrateFromLocal).toList();
    }
    return value;
  }

  static List<String> normalizeBranchIds(Iterable<dynamic> ids) {
    return ids
        .map((id) => id.toString().trim())
        .where((id) {
          if (id.isEmpty) return false;
          final lower = id.toLowerCase();
          return lower != 'all' && lower != '*';
        })
        .toSet()
        .toList()
      ..sort();
  }

  static dynamic _sanitize(dynamic value) {
    if (value == null ||
        value is String ||
        value is num ||
        value is bool ||
        value is Timestamp) {
      return value;
    }
    if (value is DateTime) return Timestamp.fromDate(value);
    if (value is Iterable) return value.map(_sanitize).toList();
    if (value is Map) {
      return value.map(
        (key, child) => MapEntry(key.toString(), _sanitize(child)),
      );
    }
    return value.toString();
  }
}
