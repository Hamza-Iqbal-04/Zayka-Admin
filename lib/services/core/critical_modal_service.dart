import 'dart:async';

import 'package:flutter/widgets.dart';

class CriticalModalLease {
  CriticalModalLease._(this._service, this.reason, this._id);

  final CriticalModalService _service;
  final String reason;
  final int _id;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _service._release(_id);
  }
}

class CriticalModalService extends ChangeNotifier {
  int _nextId = 0;
  final Map<int, String> _activeLocks = <int, String>{};
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notifyStateChanged() {
    if (_disposed) return;
    try {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) {
          notifyListeners();
        }
      });
    } catch (_) {
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  bool get blocksOperationalPopups => _activeLocks.isNotEmpty;

  Set<String> get activeReasons =>
      Set.unmodifiable(_activeLocks.values.toSet());

  CriticalModalLease acquire(String reason) {
    final wasBlocked = blocksOperationalPopups;
    final cleanReason =
        reason.trim().isEmpty ? 'critical_modal' : reason.trim();
    final id = ++_nextId;
    _activeLocks[id] = cleanReason;
    if (!wasBlocked) {
      _notifyStateChanged();
    }
    return CriticalModalLease._(this, cleanReason, id);
  }

  Future<T> runLocked<T>(
    String reason,
    Future<T> Function() action,
  ) async {
    final lease = acquire(reason);
    try {
      return await action();
    } finally {
      lease.release();
    }
  }

  VoidCallback runAfterUnblocked(VoidCallback callback) {
    var active = true;

    void invoke() {
      if (!active) return;
      active = false;
      scheduleMicrotask(callback);
    }

    if (!blocksOperationalPopups) {
      invoke();
      return () => active = false;
    }

    late VoidCallback listener;
    listener = () {
      if (!active) {
        removeListener(listener);
        return;
      }
      if (!blocksOperationalPopups) {
        removeListener(listener);
        invoke();
      }
    };

    addListener(listener);
    return () {
      if (!active) return;
      active = false;
      removeListener(listener);
    };
  }

  void _release(int id) {
    final wasBlocked = blocksOperationalPopups;
    _activeLocks.remove(id);
    if (wasBlocked && !blocksOperationalPopups) {
      _notifyStateChanged();
    }
  }
}
