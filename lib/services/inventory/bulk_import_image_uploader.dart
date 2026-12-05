import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';

class BulkImportImageUploader {
  final FirebaseStorage _storage;

  BulkImportImageUploader({FirebaseStorage? storage})
      : _storage = storage ?? FirebaseStorage.instance;

  static String normalizeName(String name) {
    return name
        .toLowerCase()
        .replaceAll(RegExp(r'\.[a-z0-9]+$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u0640]'), '')
        .replaceAll(RegExp(r'[^a-z0-9\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF]'), '');
  }

  Future<String?> uploadImageBytes({
    required Uint8List bytes,
    required String folder,
    required String entityName,
    String? mimeType,
  }) async {
    try {
      final cleanName = entityName
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u0640]'), '')
          .replaceAll(RegExp(r'[^a-z0-9_\u0600-\u06FF]'), '_');
      final fileName = '${DateTime.now().millisecondsSinceEpoch}_$cleanName.jpg';
      final storagePath = '$folder/$fileName';

      final ref = _storage.ref().child(storagePath);
      final metadata = SettableMetadata(
        contentType: mimeType ?? 'image/jpeg',
      );

      final uploadTask = ref.putData(bytes, metadata);
      final snapshot = await uploadTask;
      final downloadUrl = await snapshot.ref.getDownloadURL();
      return downloadUrl;
    } catch (e) {
      debugPrint('Error uploading bulk image for $entityName: $e');
      return null;
    }
  }
}
