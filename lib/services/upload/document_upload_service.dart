import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Represents an uploaded document's metadata
class UploadedDocument {
  final String url;
  final String fileName;
  final String extension;

  UploadedDocument({required this.url, required this.fileName, required this.extension});

  Map<String, dynamic> toMap() {
    return {
      'url': url,
      'name': fileName,
      'ext': extension,
    };
  }

  factory UploadedDocument.fromMap(Map<String, dynamic> map) {
    return UploadedDocument(
      url: map['url'] ?? '',
      fileName: map['name'] ?? '',
      extension: map['ext'] ?? '',
    );
  }
}

/// Service for handling robust document and image uploads.
class DocumentUploadService {
  static final DocumentUploadService _instance = DocumentUploadService._internal();
  factory DocumentUploadService() => _instance;
  DocumentUploadService._internal();

  /// Picks a document (PDF, DOC, or Image) and uploads it to Firebase Storage.
  Future<UploadedDocument?> pickAndUploadDocument({
    required BuildContext context,
    required String storageFolder,
    int maxFileSizeBytes = 5 * 1024 * 1024, // 5MB default for documents
  }) async {
    try {
      // 1. Pick File using file_picker
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'doc', 'docx', 'jpg', 'jpeg', 'png'],
        withData: kIsWeb, // Required for Web compatibility
      );

      if (result == null || result.files.isEmpty) return null;
      if (!context.mounted) return null;

      final PlatformFile pickedFile = result.files.first;

      // 2. Validate file size
      if (pickedFile.size > maxFileSizeBytes) {
        _showErrorSnackBar(
          context, 
          '❌ File too large (${(pickedFile.size / (1024 * 1024)).toStringAsFixed(3)}MB). '
          'Maximum size is ${maxFileSizeBytes ~/ (1024 * 1024)}MB.'
        );
        return null;
      }

      // 3. Show Loading Indicator
      _showLoadingDialog(context);

      // 4. Upload File
      final String safeFileName = '${DateTime.now().millisecondsSinceEpoch}_${pickedFile.name.replaceAll(" ", "_")}';
      final String storagePath = '$storageFolder/$safeFileName';
      final Reference storageRef = FirebaseStorage.instance.ref().child(storagePath);
      
      UploadTask uploadTask;

      // Handle Web (bytes) vs Mobile (path)
      if (kIsWeb || pickedFile.path == null) {
        if (pickedFile.bytes == null) throw Exception("File bytes are null");
        
        // Add content type metadata to ensure browser renders PDFs/Images properly instead of downloading
        final metadata = SettableMetadata(contentType: _getContentType(pickedFile.extension));
        uploadTask = storageRef.putData(pickedFile.bytes!, metadata);
      } else {
        final File file = File(pickedFile.path!);
        final metadata = SettableMetadata(contentType: _getContentType(pickedFile.extension));
        uploadTask = storageRef.putFile(file, metadata);
      }

      // Wait for upload
      final TaskSnapshot snapshot = await uploadTask;
      final String downloadUrl = await snapshot.ref.getDownloadURL();

      // 5. Dismiss Loading
      if (context.mounted) Navigator.of(context).pop();

      return UploadedDocument(
        url: downloadUrl,
        fileName: pickedFile.name,
        extension: pickedFile.extension ?? '',
      );

    } catch (e) {
      if (context.mounted) {
        // Attempt to pop only if a dialog might be open. 
        // In a real app, you'd track if the dialog is open.
        try { Navigator.of(context).pop(); } catch (_) {} 
        _showErrorSnackBar(context, 'Failed to upload document. Please try again.');
      }
      debugPrint('DocumentUploadService error: $e');
      return null;
    }
  }

  // Helper: Infer MIME type so Firebase serves the file correctly
  String _getContentType(String? extension) {
    switch (extension?.toLowerCase()) {
      case 'pdf': return 'application/pdf';
      case 'doc': return 'application/msword';
      case 'docx': return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'png': return 'image/png';
      case 'jpg':
      case 'jpeg': return 'image/jpeg';
      default: return 'application/octet-stream';
    }
  }

  void _showLoadingDialog(BuildContext context) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text('Uploading document...'),
          ],
        ),
      ),
    );
  }

  void _showErrorSnackBar(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.red),
    );
  }
}
