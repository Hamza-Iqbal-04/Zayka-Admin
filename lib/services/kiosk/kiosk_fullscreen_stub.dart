// lib/services/kiosk/kiosk_fullscreen_stub.dart

bool isKioskFullscreenSupported() => false;

bool isKioskFullscreenActive() => true;

bool isKioskIosBrowserTab() => false;

Future<bool> enterKioskFullscreenLock() async => true;

Future<void> exitKioskFullscreenLock() async {}

void setKioskFullscreenLockActive(bool locked) {}

void setKioskFullscreenExitCallback(void Function()? onExited) {}
