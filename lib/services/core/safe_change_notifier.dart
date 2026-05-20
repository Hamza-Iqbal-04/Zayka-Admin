import 'package:flutter/scheduler.dart';

/// Defers ChangeNotifier dispatches when Flutter is in the middle of a build.
///
/// Provider-backed services that are started/stopped from shell lifecycle code
/// can otherwise call notifyListeners while an inherited provider is building,
/// which causes "setState() or markNeedsBuild() called during build".
class SafeChangeNotifierDispatch {
  bool _scheduled = false;

  void notify({
    required bool Function() isDisposed,
    required bool Function() hasListeners,
    required VoidCallback notifyListeners,
    bool forcePostFrame = false,
  }) {
    if (isDisposed() || !hasListeners()) return;

    SchedulerBinding binding;
    try {
      binding = SchedulerBinding.instance;
    } catch (_) {
      notifyListeners();
      return;
    }

    final shouldDefer = forcePostFrame ||
        binding.schedulerPhase == SchedulerPhase.transientCallbacks ||
        binding.schedulerPhase == SchedulerPhase.midFrameMicrotasks ||
        binding.schedulerPhase == SchedulerPhase.persistentCallbacks;

    if (!shouldDefer) {
      notifyListeners();
      return;
    }

    if (_scheduled) return;
    _scheduled = true;
    binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (!isDisposed() && hasListeners()) {
        notifyListeners();
      }
    });
  }
}
