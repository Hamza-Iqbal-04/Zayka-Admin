// lib/services/core/firestore_session_guard_stub.dart
//
// No-op stub used on native platforms (Android, iOS, macOS, etc.) where
// sessionStorage does not exist.  All functions are safe to call; they
// simply return values that allow the Firestore configuration to proceed
// without any caching guard.

/// Returns `false` on native platforms so Firestore settings are always
/// re-applied (there is no sessionStorage concept on native).
bool isFirestoreAlreadyConfigured() => false;

/// No-op on native platforms.
void markFirestoreConfigured() {}

/// No-op on native platforms.
void clearFirestoreConfigured() {}
