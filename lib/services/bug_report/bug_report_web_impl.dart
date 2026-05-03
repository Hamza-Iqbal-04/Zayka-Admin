import 'dart:html' as html;

/// Web implementation: gathers browser/device info for bug reports.
Map<String, dynamic> getWebDeviceInfo() {
  return {
    'userAgent': html.window.navigator.userAgent,
    'screenSize':
        '${html.window.screen?.width ?? 0}x${html.window.screen?.height ?? 0}',
    'windowSize':
        '${html.window.innerWidth ?? 0}x${html.window.innerHeight ?? 0}',
    'language': html.window.navigator.language,
    'url': html.window.location.href,
  };
}
