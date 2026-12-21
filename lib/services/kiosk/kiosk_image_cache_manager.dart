// lib/services/kiosk/kiosk_image_cache_manager.dart
// Dedicated image cache manager for the customer kiosk.
// Uses cached_network_image's CacheManager with kiosk-specific config
// so kiosk images are cached separately from other app images.

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

class KioskImageCacheManager {
  KioskImageCacheManager._();

  static const String _key = 'kiosk_image_cache';

  static final CacheManager instance = CacheManager(
    Config(
      _key,
      stalePeriod: const Duration(days: 7),
      maxNrOfCacheObjects: 500,
      repo: JsonCacheInfoRepository(databaseName: _key),
      fileService: HttpFileService(),
    ),
  );

  /// Build a [CachedNetworkImage] pre-wired to the kiosk cache manager.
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
    final bool isValid = safeUrl.isNotEmpty &&
        (safeUrl.startsWith('http://') || safeUrl.startsWith('https://'));

    Widget child;
    if (!isValid) {
      child = errorWidget ?? _buildFallback(width: width, height: height);
    } else {
      child = CachedNetworkImage(
        imageUrl: safeUrl,
        cacheManager: kIsWeb ? null : instance,
        width: width,
        height: height,
        fit: fit,
        memCacheWidth: (width != null && width.isFinite) ? (width * 2).round() : 1200,
        memCacheHeight: (height != null && height.isFinite) ? (height * 2).round() : 1200,
        fadeInDuration: const Duration(milliseconds: 180),
        fadeOutDuration: const Duration(milliseconds: 80),
        placeholder: (_, __) =>
            placeholder ?? _buildPlaceholder(width: width, height: height),
        errorWidget: (_, __, ___) =>
            errorWidget ?? _buildFallback(width: width, height: height),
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
      color: const Color(0xFFF3F4F6),
      child: const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Color(0xFF9CA3AF),
          ),
        ),
      ),
    );
  }

  static Widget _buildFallback({double? width, double? height}) {
    return Container(
      width: width,
      height: height,
      color: const Color(0xFFF3F4F6),
      child: const Icon(
        Icons.fastfood_rounded,
        color: Color(0xFF9CA3AF),
        size: 32,
      ),
    );
  }
}
