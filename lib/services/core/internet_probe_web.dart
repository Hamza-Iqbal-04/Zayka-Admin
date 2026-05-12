Future<bool> hasInternetProbe() async {
  // connectivity_plus already maps browser online/offline events on web.
  // Avoid fetch-based probes here because CORS, service workers, and browser
  // cache can report false negatives or stale positives.
  return true;
}
