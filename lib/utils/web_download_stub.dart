// lib/utils/web_download_stub.dart
// Stub for non-web platforms — does nothing.

void downloadCsvBytes(List<int> bytes, String filename) {
  // No-op on non-web platforms
}

void downloadRawBytes(List<int> bytes, String filename, {String mimeType = 'application/octet-stream'}) {
  // No-op on non-web platforms
}
