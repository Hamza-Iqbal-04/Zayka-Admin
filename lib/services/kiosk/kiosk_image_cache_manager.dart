// lib/services/kiosk/kiosk_image_cache_manager.dart
// Dedicated image cache manager for the customer kiosk.
// - Mobile: disk-backed flutter_cache_manager (7-day stale period, 500 objects).
// - Web: Image.network with WebHtmlElementStrategy.fallback + gaplessPlayback
//   and in-memory precaching so switching categories never flickers or fails
//   on CORS / non-allowlisted connect-src hosts.

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import 'kiosk_web_cache.dart';

class KioskImageCacheManager {
  KioskImageCacheManager._();

  static const String _key = 'kiosk_image_cache';
  static const int _maxPrecachedEntries = 300;
  static final Set<String> _precachedUrls = <String>{};

  static final CacheManager instance = CacheManager(
    Config(
      _key,
      stalePeriod: const Duration(days: 7),
      maxNrOfCacheObjects: 500,
      repo: JsonCacheInfoRepository(databaseName: _key),
      fileService: HttpFileService(),
    ),
  );

  static bool _isValidUrl(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  /// Warms images in the background so switching categories & reloads feel instant.
  /// - Web: persists via image-only Service Worker (`kiosk_image_sw.js`) + warms
  ///   browser `Image()` cache in RAM (works on Chrome, Safari & iPadOS even when
  ///   cross-origin Storage buckets lack CORS headers).
  /// - Mobile: disk-backed `flutter_cache_manager`.
  static void precacheUrls(BuildContext context, Iterable<String?> urls) {
    if (!context.mounted) return;
    final webBatch = <String>[];
    for (final raw in urls) {
      final url = raw?.trim() ?? '';
      if (url.isEmpty || !_isValidUrl(url)) continue;
      if (_precachedUrls.contains(url)) continue;
      if (_precachedUrls.length >= _maxPrecachedEntries) break;
      _precachedUrls.add(url);

      if (kIsWeb) {
        webBatch.add(url);
      } else {
        instance.downloadFile(url).then<void>((_) {}, onError: (Object _) {
          _precachedUrls.remove(url);
        });
      }
    }
    if (kIsWeb && webBatch.isNotEmpty) {
      precacheKioskImagesOnWeb(webBatch);
    }
  }

  /// Clears the session precache tracker (plus web SW image cache / mobile disk cache).
  static Future<void> clearAllCaches() async {
    _precachedUrls.clear();
    if (kIsWeb) {
      await clearKioskImageCacheOnWeb();
    } else {
      await instance.emptyCache();
    }
  }

  /// Build a cached kiosk image resilient across web (Safari/iOS/Chrome) and mobile.
  static Widget cachedImage({
    required String? url,
    double? width,
    double? height,
    BoxFit fit = BoxFit.cover,
    Widget? placeholder,
    Widget? errorWidget,
    BorderRadius? borderRadius,
  }) {
    final safeUrl = url?.trim() ?? '';
    final bool isValid = safeUrl.isNotEmpty && _isValidUrl(safeUrl);

    Widget child;
    if (!isValid) {
      child = errorWidget ?? _buildFallback(width: width, height: height);
    } else if (kIsWeb) {
      // On Flutter Web CanvasKit, WebHtmlElementStrategy.fallback can create
      // native HTML <img> platform views that render above Dialog / ModalBottomSheet
      // overlays and ignore the dark modal barrier scrim. Suppress those DOM
      // image views whenever another route/dialog covers this widget's route so
      // background product photos never poke through or appear highlighted above
      // product customization / cart / manager popups.
      child = _WebModalSafeNetworkImage(
        url: safeUrl,
        width: width,
        height: height,
        fit: fit,
        placeholder: placeholder,
        errorWidget: errorWidget,
      );
    } else {
      child = CachedNetworkImage(
        imageUrl: safeUrl,
        cacheManager: instance,
        width: width,
        height: height,
        fit: fit,
        memCacheWidth:
            (width != null && width.isFinite) ? (width * 2).round() : 1200,
        memCacheHeight:
            (height != null && height.isFinite) ? (height * 2).round() : 1200,
        fadeInDuration: const Duration(milliseconds: 160),
        fadeOutDuration: const Duration(milliseconds: 80),
        placeholder: (_, __) =>
            placeholder ?? _buildPlaceholder(width: width, height: height),
        errorWidget: (_, url, error) {
          debugPrint('[KioskImage] Failed to load $url: $error');
          return errorWidget ?? _buildFallback(width: width, height: height);
        },
      );
    }

    if (borderRadius != null) {
      child = ClipRRect(borderRadius: borderRadius, child: child);
    }

    return SizedBox(width: width, height: height, child: child);
  }

  static Widget _buildPlaceholder({double? width, double? height}) {
    return Container(
      width: width,
      height: height,
      color: const Color(0xFFF3EEE7),
      child: const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Color(0xFFC82313),
          ),
        ),
      ),
    );
  }

  static Widget _buildFallback({double? width, double? height}) {
    return Container(
      width: width,
      height: height,
      color: const Color(0xFFF3EEE7),
      child: const Icon(
        Icons.fastfood_rounded,
        color: Color(0xFFB5A99E),
        size: 32,
      ),
    );
  }
}

/// Web image wrapper:
/// - For CORS-enabled hosts (Firebase Storage / Google Cloud Storage / Google
///   CDNs — now configured via `storage_cors.json`), renders with
///   `WebHtmlElementStrategy.never` directly on Flutter Web's GPU canvas so
///   images stay **visible and smoothly dimmed** behind dialogs/bottom sheets,
///   never poke above modals, and scroll at full 120Hz on iPad Pro.
/// - For any unknown third-party host that may lack CORS headers, falls back to
///   `WebHtmlElementStrategy.fallback` and hides the DOM `<img>` view while a
///   modal covers the enclosing route so it can never bleed over popups.
class _WebModalSafeNetworkImage extends StatelessWidget {
  final String url;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Widget? placeholder;
  final Widget? errorWidget;

  const _WebModalSafeNetworkImage({
    required this.url,
    required this.width,
    required this.height,
    required this.fit,
    this.placeholder,
    this.errorWidget,
  });

  static bool _isCorsCanvasHost(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    final host = uri.host.toLowerCase();
    return host == 'firebasestorage.googleapis.com' ||
        host == 'storage.googleapis.com' ||
        host.endsWith('.firebasestorage.app') ||
        host.endsWith('.appspot.com') ||
        host.endsWith('.googleusercontent.com');
  }

  @override
  Widget build(BuildContext context) {
    final useCanvasOnly = _isCorsCanvasHost(url);
    if (!useCanvasOnly) {
      final route = ModalRoute.of(context);
      final isRouteCurrent = route?.isCurrent ?? true;
      if (!isRouteCurrent) {
        return KioskImageCacheManager._buildFallback(
          width: width,
          height: height,
        );
      }
    }

    final w = width;
    final h = height;
    final int decodeW = (w != null && w.isFinite && w > 0)
        ? (w * 2).round().clamp(64, 900)
        : 600;
    final int? decodeH = (h != null && h.isFinite && h > 0)
        ? (h * 2).round().clamp(64, 900)
        : null;

    return IgnorePointer(
      child: Image.network(
        url,
        width: width,
        height: height,
        cacheWidth: decodeW,
        cacheHeight: decodeH,
        fit: fit,
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
        webHtmlElementStrategy: useCanvasOnly
            ? WebHtmlElementStrategy.never
            : WebHtmlElementStrategy.fallback,
        loadingBuilder: (_, widget, progress) {
          if (progress == null) return widget;
          return placeholder ??
              KioskImageCacheManager._buildPlaceholder(
                width: width,
                height: height,
              );
        },
        errorBuilder: (_, error, __) {
          debugPrint('[KioskImage] Failed to load $url: $error');
          return errorWidget ??
              KioskImageCacheManager._buildFallback(
                width: width,
                height: height,
              );
        },
      ),
    );
  }
}
