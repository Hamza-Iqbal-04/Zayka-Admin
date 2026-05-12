import 'dart:math' as math;
import 'dart:typed_data';

import 'package:firebase_storage/firebase_storage.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import '../../Widgets/AppErrorDialog.dart';

class UploadedImageResult {
  final String downloadUrl;
  final String storagePath;
  final String contentType;
  final int sizeBytes;
  final int originalSizeBytes;
  final String originalName;
  final bool compressed;

  const UploadedImageResult({
    required this.downloadUrl,
    required this.storagePath,
    required this.contentType,
    required this.sizeBytes,
    required this.originalSizeBytes,
    required this.originalName,
    required this.compressed,
  });

  Map<String, dynamic> toFirestore() => {
        'url': downloadUrl,
        'storagePath': storagePath,
        'contentType': contentType,
        'sizeBytes': sizeBytes,
        'originalSizeBytes': originalSizeBytes,
        'originalName': originalName,
        'compressed': compressed,
      };
}

/// Service for handling image upload operations.
/// Extracted to avoid code duplication across dialogs.
class ImageUploadService {
  static final ImageUploadService _instance = ImageUploadService._internal();
  factory ImageUploadService() => _instance;
  ImageUploadService._internal();

  /// Picks, compresses, and uploads an image to Firebase Storage.
  ///
  /// Returns the download URL of the uploaded image, or null if cancelled/failed.
  ///
  /// [maxFileSizeBytes] - Maximum allowed file size (default 2MB)
  Future<String?> pickAndUploadImage({
    required BuildContext context,
    required String storageFolder,
    String? filePrefix,
    int quality = 90,
    int maxWidth = 1200,
    int maxHeight = 1200,
    int maxFileSizeBytes = 2 * 1024 * 1024, // 2MB default
  }) async {
    final result = await pickCompressAndUploadImage(
      context: context,
      storageFolder: storageFolder,
      filePrefix: filePrefix,
      quality: quality,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxFileSizeBytes: maxFileSizeBytes,
    );
    return result?.downloadUrl;
  }

  Future<UploadedImageResult?> pickCompressAndUploadImage({
    required BuildContext context,
    required String storageFolder,
    String? filePrefix,
    int quality = 82,
    int maxWidth = 1400,
    int maxHeight = 1400,
    int maxFileSizeBytes = 1200 * 1024,
    String uploadMessage = 'Compressing and uploading image...',
  }) async {
    bool loadingShown = false;
    try {
      final XFile? image = await _pickImageFile(
        quality: quality,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );

      if (image == null) return null;

      if (!context.mounted) return null;

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          content: Row(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(width: 16),
              Expanded(child: Text(uploadMessage)),
            ],
          ),
        ),
      );
      loadingShown = true;

      final result = await uploadPickedImage(
        image: image,
        storageFolder: storageFolder,
        filePrefix: filePrefix,
        quality: quality,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        maxFileSizeBytes: maxFileSizeBytes,
      );

      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        loadingShown = false;
      }

      return result;
    } catch (e) {
      if (context.mounted) {
        if (loadingShown) {
          Navigator.of(context, rootNavigator: true).pop();
        }
        showAppErrorDialog(
          context,
          Exception('Failed to upload image: ${_cleanError(e)}'),
        );
      }
      debugPrint('ImageUploadService error: $e');
      return null;
    }
  }

  Future<UploadedImageResult> uploadPickedImage({
    required XFile image,
    required String storageFolder,
    String? filePrefix,
    int quality = 82,
    int maxWidth = 1400,
    int maxHeight = 1400,
    int maxFileSizeBytes = 1200 * 1024,
  }) async {
    final Uint8List originalBytes = await image.readAsBytes();
    if (originalBytes.isEmpty) {
      throw Exception('The selected image file is empty.');
    }

    final _PreparedImage prepared = await _prepareImageBytes(
      originalBytes: originalBytes,
      imageName: image.name,
      mimeType: image.mimeType,
      quality: quality,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxFileSizeBytes: maxFileSizeBytes,
    );

    if (prepared.bytes.lengthInBytes > maxFileSizeBytes) {
      throw Exception(
        'Image is still too large after compression '
        '(${_formatBytes(prepared.bytes.lengthInBytes)}). '
        'Maximum allowed size is ${_formatBytes(maxFileSizeBytes)}.',
      );
    }

    final safeFolder = storageFolder
        .split('/')
        .where((part) => part.trim().isNotEmpty)
        .map(_sanitizePathPart)
        .join('/');
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final prefix = _sanitizePathPart(filePrefix ?? 'image');
    final storagePath =
        '$safeFolder/${prefix}_$timestamp.${prepared.extension}';

    final Reference storageRef =
        FirebaseStorage.instance.ref().child(storagePath);
    final UploadTask uploadTask = storageRef.putData(
      prepared.bytes,
      SettableMetadata(
        contentType: prepared.contentType,
        cacheControl: 'public,max-age=31536000,immutable',
        customMetadata: {
          'originalName': image.name,
          'originalSizeBytes': originalBytes.lengthInBytes.toString(),
          'compressed': prepared.compressed.toString(),
        },
      ),
    );

    final TaskSnapshot snapshot = await uploadTask;
    final downloadUrl = await snapshot.ref.getDownloadURL();

    return UploadedImageResult(
      downloadUrl: downloadUrl,
      storagePath: storagePath,
      contentType: prepared.contentType,
      sizeBytes: prepared.bytes.lengthInBytes,
      originalSizeBytes: originalBytes.lengthInBytes,
      originalName: image.name,
      compressed: prepared.compressed,
    );
  }

  Future<void> deleteImageByPath(String? storagePath) async {
    final path = storagePath?.trim();
    if (path == null || path.isEmpty) return;
    try {
      await FirebaseStorage.instance.ref().child(path).delete();
    } catch (e) {
      debugPrint('ImageUploadService delete skipped for $path: $e');
    }
  }

  Future<XFile?> _pickImageFile({
    required int quality,
    required int maxWidth,
    required int maxHeight,
  }) async {
    if (kIsWeb) {
      return _pickImageWithFilePicker();
    }

    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: maxWidth.toDouble(),
        maxHeight: maxHeight.toDouble(),
        imageQuality: quality,
      );
      if (picked != null) return picked;
      return null;
    } catch (e) {
      debugPrint('ImagePicker failed, using FilePicker fallback: $e');
    }

    return _pickImageWithFilePicker();
  }

  Future<XFile?> _pickImageWithFilePicker() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;

    final file = result.files.single;
    final name = file.name.trim().isEmpty ? 'image' : file.name.trim();
    final bytes = file.bytes;
    if (bytes != null && bytes.isNotEmpty) {
      return XFile.fromData(
        bytes,
        name: name,
        mimeType: _contentTypeFromName(name, null),
      );
    }
    final path = file.path;
    if (path != null && path.trim().isNotEmpty) {
      return XFile(
        path,
        name: name,
        mimeType: _contentTypeFromName(name, null),
      );
    }

    throw Exception('Could not read the selected image.');
  }

  Future<_PreparedImage> _prepareImageBytes({
    required Uint8List originalBytes,
    required String imageName,
    required String? mimeType,
    required int quality,
    required int maxWidth,
    required int maxHeight,
    required int maxFileSizeBytes,
  }) async {
    Uint8List bestBytes = originalBytes;
    var bestContentType = _contentTypeFromName(imageName, mimeType);
    var bestExtension = _extensionForContentType(bestContentType);
    var bestCompressed = false;

    for (final q in _qualitySteps(quality)) {
      try {
        final compressed = await FlutterImageCompress.compressWithList(
          originalBytes,
          minWidth: maxWidth,
          minHeight: maxHeight,
          quality: q,
          format: CompressFormat.jpeg,
        );
        if (compressed.isEmpty) continue;

        final shouldUse = compressed.lengthInBytes < bestBytes.lengthInBytes ||
            (bestBytes.lengthInBytes > maxFileSizeBytes && !bestCompressed);
        if (shouldUse) {
          bestBytes = compressed;
          bestContentType = 'image/jpeg';
          bestExtension = 'jpg';
          bestCompressed = true;
        }
        if (compressed.lengthInBytes <= maxFileSizeBytes) break;
      } catch (e) {
        debugPrint('Image compression attempt failed at quality $q: $e');
      }
    }

    final dartCompressed = _compressWithDartImage(
      originalBytes: originalBytes,
      quality: quality,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxFileSizeBytes: maxFileSizeBytes,
    );
    if (dartCompressed != null &&
        (dartCompressed.bytes.lengthInBytes < bestBytes.lengthInBytes ||
            bestBytes.lengthInBytes > maxFileSizeBytes)) {
      bestBytes = dartCompressed.bytes;
      bestContentType = dartCompressed.contentType;
      bestExtension = dartCompressed.extension;
      bestCompressed = true;
    }

    return _PreparedImage(
      bytes: bestBytes,
      contentType: bestContentType,
      extension: bestExtension,
      compressed: bestCompressed,
    );
  }

  _PreparedImage? _compressWithDartImage({
    required Uint8List originalBytes,
    required int quality,
    required int maxWidth,
    required int maxHeight,
    required int maxFileSizeBytes,
  }) {
    try {
      final decoded = img.decodeImage(originalBytes);
      if (decoded == null) {
        return null;
      }

      img.Image working = img.bakeOrientation(decoded);
      working = _resizeToFit(
        working,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );

      Uint8List? best;
      for (final q in _qualitySteps(quality)) {
        final encoded = Uint8List.fromList(img.encodeJpg(working, quality: q));
        if (best == null || encoded.lengthInBytes < best.lengthInBytes) {
          best = encoded;
        }
        if (encoded.lengthInBytes <= maxFileSizeBytes) {
          return _PreparedImage(
            bytes: encoded,
            contentType: 'image/jpeg',
            extension: 'jpg',
            compressed: true,
          );
        }
      }

      while (best != null &&
          best.lengthInBytes > maxFileSizeBytes &&
          working.width > 320 &&
          working.height > 320) {
        working = img.copyResize(
          working,
          width: math.max(320, (working.width * 0.85).round()),
          height: math.max(320, (working.height * 0.85).round()),
          interpolation: img.Interpolation.average,
        );
        final encoded = Uint8List.fromList(img.encodeJpg(
          working,
          quality: math.min(quality.clamp(45, 82).toInt(), 70),
        ));
        if (encoded.lengthInBytes < best.lengthInBytes) {
          best = encoded;
        }
      }

      if (best == null) return null;
      return _PreparedImage(
        bytes: best,
        contentType: 'image/jpeg',
        extension: 'jpg',
        compressed: true,
      );
    } catch (e) {
      debugPrint('Dart image compression fallback failed: $e');
      return null;
    }
  }

  img.Image _resizeToFit(
    img.Image source, {
    required int maxWidth,
    required int maxHeight,
  }) {
    if (source.width <= maxWidth && source.height <= maxHeight) {
      return source;
    }
    final scale = math.min(maxWidth / source.width, maxHeight / source.height);
    final targetWidth = math.max(1, (source.width * scale).round());
    final targetHeight = math.max(1, (source.height * scale).round());
    return img.copyResize(
      source,
      width: targetWidth,
      height: targetHeight,
      interpolation: img.Interpolation.average,
    );
  }

  List<int> _qualitySteps(int initialQuality) {
    final normalized = initialQuality.clamp(45, 95).toInt();
    final steps = <int>{normalized, 82, 72, 62, 52, 45}.toList();
    steps.sort((a, b) => b.compareTo(a));
    return steps;
  }

  String _contentTypeFromName(String name, String? mimeType) {
    final lowerMime = mimeType?.toLowerCase().trim();
    if (lowerMime != null && lowerMime.startsWith('image/')) {
      return lowerMime;
    }
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    return 'image/jpeg';
  }

  String _extensionForContentType(String contentType) {
    switch (contentType.toLowerCase()) {
      case 'image/png':
        return 'png';
      case 'image/webp':
        return 'webp';
      case 'image/gif':
        return 'gif';
      default:
        return 'jpg';
    }
  }

  static String _sanitizePathPart(String value) {
    final sanitized = value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return sanitized.isEmpty ? 'image' : sanitized;
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  static String _cleanError(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }
}

class _PreparedImage {
  final Uint8List bytes;
  final String contentType;
  final String extension;
  final bool compressed;

  const _PreparedImage({
    required this.bytes,
    required this.contentType,
    required this.extension,
    required this.compressed,
  });
}
