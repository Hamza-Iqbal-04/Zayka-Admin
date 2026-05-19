import 'package:firebase_core/firebase_core.dart';

String workspaceErrorText(Object error) {
  if (error is FirebaseException) {
    return '${error.code} ${error.message ?? ''}'.trim();
  }
  return error.toString();
}

bool isFirestoreWebCacheError(Object error) {
  final text = workspaceErrorText(error).toLowerCase();
  return text.contains('indexeddb') ||
      text.contains('indexeddbtransactionerror') ||
      text.contains('allocate target') ||
      text.contains('version change') ||
      text.contains('upgradeneeded') ||
      text.contains('aborterror');
}

bool isRecoverableWorkspaceLoadError(Object error) {
  final text = workspaceErrorText(error).toLowerCase();
  return isFirestoreWebCacheError(error) ||
      text.contains('unavailable') ||
      text.contains('deadline-exceeded') ||
      text.contains('timeout') ||
      text.contains('network') ||
      text.contains('offline') ||
      text.contains('client has already been terminated') ||
      text.contains('firestore has already been terminated') ||
      text.contains('firebase is shutting down');
}

String friendlyWorkspaceLoadError(Object error) {
  final text = workspaceErrorText(error);
  if (isFirestoreWebCacheError(error)) {
    return 'The browser workspace cache needs a refresh. Reload the app once, then sign in again.';
  }
  if (text.toLowerCase().contains('timeout')) {
    return 'Credential verification timed out. Please check the internet connection and try again.';
  }
  if (isRecoverableWorkspaceLoadError(error)) {
    return 'Workspace data could not be loaded right now. Please check the connection and try again.';
  }
  if (text.contains('permission-denied')) {
    return 'Your login succeeded, but Firestore rejected the staff profile lookup. Make sure the staff document ID or email matches the authenticated email.';
  }
  return 'Workspace could not load safely. Please reload the app and try again.';
}
