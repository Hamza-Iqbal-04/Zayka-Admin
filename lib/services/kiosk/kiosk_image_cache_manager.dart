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
      // Wrap in IgnorePointer so WebHtmlElementStrategy.fallback <img> platform
      // views NEVER swallow taps meant for the enclosing InkWell / GestureDetector.
      child = IgnorePointer(
        child: Image.network(
          safeUrl,
          width: width,
          height: height,
          fit: fit,
          gaplessPlayback: true,
          webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
          loadingBuilder: (_, widget, progress) {
            if (progress == null) return widget;
            return placeholder ??
                _buildPlaceholder(width: width, height: height);
          },
          errorBuilder: (_, error, __) {
            debugPrint('[KioskImage] Failed to load $safeUrl: $error');
            return errorWidget ?? _buildFallback(width: width, height: height);
          },
        ),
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
