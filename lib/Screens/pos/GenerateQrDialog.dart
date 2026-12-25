// lib/Screens/pos/GenerateQrDialog.dart
// Dialog for generating, viewing, and printing QR codes for table ordering.

import 'dart:ui' as ui;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_saver/file_saver.dart';
import 'package:firebase_core/firebase_core.dart' show Firebase;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/qr/qr_token_service.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../Widgets/PrintingService.dart';

class GenerateQrDialog extends StatefulWidget {
  final String branchId;
  final String tableId;
  final String tableName;

  const GenerateQrDialog({
    super.key,
    required this.branchId,
    required this.tableId,
    required this.tableName,
  });

  static Future<void> show(
    BuildContext context, {
    required String branchId,
    required String tableId,
    required String tableName,
  }) {
    return showDialog(
      context: context,
      builder: (_) => GenerateQrDialog(
        branchId: branchId,
        tableId: tableId,
        tableName: tableName,
      ),
    );
  }

  @override
  State<GenerateQrDialog> createState() => _GenerateQrDialogState();
}

class _GenerateQrDialogState extends State<GenerateQrDialog> {
  final _qrService = QrTokenService();
  bool _loading = true;
  bool _generating = false;
  bool _loadFailed = false;
  String? _qrUrl;
  String? _error;
  Map<String, dynamic>? _activeSession;

  @override
  void initState() {
    super.initState();
    _loadExistingToken();
  }

  String _normalizeTableQrUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return trimmed;
    final projectId = Firebase.apps.isNotEmpty
        ? Firebase.app().options.projectId.trim()
        : '';
    if (projectId == 'qa-chowking') {
      return trimmed.replaceFirst(
        RegExp(r'^https?://qr-qa-chowking\.web\.app(?=/|$|\?)', caseSensitive: false),
        'https://chowking-qr.web.app',
      );
    }
    return trimmed;
  }

  Future<String?> _resolveQrDomain() async {
    if (Firebase.apps.isNotEmpty) {
      final projectId = Firebase.app().options.projectId.trim();
      if (projectId == 'qa-chowking') {
        return 'chowking-qr.web.app';
      }
    }
    try {
      final qrConfig = await FirebaseFirestore.instance
          .collection('settings')
          .doc('qr_config')
          .get();
      final rawCustom = qrConfig.data()?['customDomain']?.toString().trim();
      if (rawCustom != null && rawCustom.isNotEmpty) {
        final cleaned = rawCustom
            .replaceFirst(RegExp(r'^https?://'), '')
            .replaceAll(RegExp(r'/+$'), '');
        if (cleaned.isNotEmpty) return cleaned;
      }
    } catch (e) {
      debugPrint('Failed to read settings/qr_config customDomain: $e');
    }
    if (Firebase.apps.isNotEmpty) {
      final projectId = Firebase.app().options.projectId.trim();
      if (projectId.isNotEmpty) {
        return 'qr-$projectId.web.app';
      }
    }
    return null;
  }

  Future<void> _loadExistingToken() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
      _error = null;
    });
    try {
      final token = await _qrService.getActiveToken(
        branchId: widget.branchId,
        tableId: widget.tableId,
      );
      if (!mounted) return;
      if (token != null) {
        // Prefer the canonical qrUrl stored by the Cloud Function.
        // Fallback to reconstructing only if qrUrl is missing (legacy tokens).
        final storedUrl = token['qrUrl'] as String?;
        if (storedUrl != null && storedUrl.trim().isNotEmpty) {
          _qrUrl = _normalizeTableQrUrl(storedUrl);
        } else {
          // Legacy fallback: reconstruct from token fields + settings/qr_config.customDomain
          final payload = token['payload'] as String?;
          final sig = token['token'] as String?;
          final rotKey = token['rotationKey'];
          if (payload != null && sig != null && rotKey != null) {
            final domain = await _resolveQrDomain();
            if (!mounted) return;
            if (domain != null && domain.isNotEmpty) {
              _qrUrl =
                  'https://$domain/scan/${Uri.encodeComponent(widget.branchId)}/${Uri.encodeComponent(widget.tableId)}?token=${Uri.encodeComponent(sig)}&r=${Uri.encodeComponent(rotKey.toString())}';
            } else {
              _error =
                  'Could not determine the QR ordering domain. Configure settings/qr_config or rotate the QR code.';
            }
          } else {
            // Token exists but is corrupted — flag it so staff knows to rotate
            _error =
                'A QR token exists for this table but its data is incomplete. '
                'Use "Rotate QR" to generate a fresh, valid code.';
          }
        }
      }

      // Check for active session
      final session = await _qrService.getActiveSession(
        branchId: widget.branchId,
        tableId: widget.tableId,
      );
      if (!mounted) return;
      _activeSession = session;
    } catch (e) {
      if (mounted) {
        _loadFailed = true;
        _error =
            'Could not load the existing QR code. Check your connection and retry before generating a new sticker.\n($e)';
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _generateNew() async {
    setState(() {
      _generating = true;
      _error = null;
    });
    try {
      final result = await _qrService.generateQrToken(
        branchId: widget.branchId,
        tableId: widget.tableId,
        tableName: widget.tableName,
      );
      if (!mounted) return;
      final rawUrl = result['qrUrl'] as String?;
      _qrUrl = rawUrl != null ? _normalizeTableQrUrl(rawUrl) : null;
      _loadFailed = false;
    } catch (e) {
      if (mounted) _error = 'Failed to generate QR: $e';
    }
    if (mounted) setState(() => _generating = false);
  }

  Future<void> _rotateToken() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange[700]),
            const SizedBox(width: 8),
            const Text('Rotate QR Code?'),
          ],
        ),
        content: const Text(
          'This will invalidate the current QR code and disconnect any active customer sessions. '
          'A new QR code will be generated.\n\n'
          'Use this if the QR image was shared online or compromised.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Rotate'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() {
      _generating = true;
      _error = null;
    });
    try {
      final result = await _qrService.rotateQrToken(
        branchId: widget.branchId,
        tableId: widget.tableId,
      );
      if (!mounted) return;
      final rawUrl = result['qrUrl'] as String?;
      _qrUrl = rawUrl != null ? _normalizeTableQrUrl(rawUrl) : null;
      _activeSession = null; // Session was closed by rotation
    } catch (e) {
      if (mounted) _error = 'Failed to rotate QR: $e';
    }
    if (mounted) setState(() => _generating = false);
  }

  Future<void> _downloadQrImage() async {
    if (_qrUrl == null) return;
    try {
      final painter = QrPainter(
        data: _qrUrl!,
        version: QrVersions.auto,
        gapless: true,
        eyeStyle: const QrEyeStyle(
          eyeShape: QrEyeShape.square,
          color: Color(0xFF000000),
        ),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Color(0xFF000000),
        ),
      );
      final picData = await painter.toImageData(512, format: ui.ImageByteFormat.png);
      if (picData == null) {
        throw Exception('Could not render QR code image data.');
      }
      final bytes = picData.buffer.asUint8List();
      final safeName = widget.tableName.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      await FileSaver.instance.saveFile(
        name: 'QR_$safeName',
        bytes: bytes,
        fileExtension: 'png',
        mimeType: MimeType.png,
      );
      if (mounted) {
        /* snackbar suppressed in POS */
      }
    } catch (e) {
      if (mounted) {
        /* snackbar suppressed in POS */
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Dialog(
      backgroundColor: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(
            color: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF3C4043).withOpacity(0.15)
                : Colors.black.withOpacity(0.06),
          )),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF4A148C), Color(0xFF7B1FA2)],
                ),
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.qr_code_2,
                        color: Colors.white, size: 28),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'QR Code — ${widget.tableName}',
                          style: GoogleFonts.outfit(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Customers scan this to order from their phone',
                          style: GoogleFonts.inter(
                            color: Colors.white70,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_qrUrl != null) ...[
                    IconButton(
                      icon: const Icon(Icons.download_rounded, color: Colors.white70),
                      tooltip: 'Download QR as PNG',
                      onPressed: _downloadQrImage,
                    ),
                    IconButton(
                      icon: const Icon(Icons.print, color: Colors.white70),
                      tooltip: 'Print QR Code',
                      onPressed: () => PrintingService.printTableQR(
                        context,
                        tableName: widget.tableName,
                        qrUrl: _qrUrl!,
                      ),
                    ),
                  ],
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white70),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),

            // Content
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: _loading
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(40),
                          child: CircularProgressIndicator(),
                        ),
                      )
                    : Column(
                        children: [
                          if (_error != null) ...[
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.red.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                    color: Colors.red.withOpacity(0.3)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.error_outline,
                                          color: Colors.red, size: 20),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(_error!,
                                            style: const TextStyle(
                                                color: Colors.red,
                                                fontSize: 13)),
                                      ),
                                    ],
                                  ),
                                  if (_loadFailed) ...[
                                    const SizedBox(height: 10),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: OutlinedButton.icon(
                                        onPressed: _loading
                                            ? null
                                            : _loadExistingToken,
                                        icon: const Icon(Icons.refresh,
                                            size: 16),
                                        label: const Text('Retry'),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],

                          // QR Display
                          if (_qrUrl != null) ...[
                            // QR Code visual placeholder (actual QR rendered via URL)
                            Container(
                              width: 220,
                              height: 220,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(20),
                                border:
                                    Border.all(color: Colors.grey[300]!, width: 2),
                                boxShadow: [
                                  BoxShadow(
                                    color: const Color(0xFF8AB4F8).withOpacity(0.1),
                                    blurRadius: 20,
                                    offset: const Offset(0, 8),
                                  ),
                                ],
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  QrImageView(
                                    data: _qrUrl!,
                                    version: QrVersions.auto,
                                    size: 140,
                                    backgroundColor: Colors.white,
                                    eyeStyle: const QrEyeStyle(
                                      eyeShape: QrEyeShape.square,
                                      color: Colors.black,
                                    ),
                                    dataModuleStyle: const QrDataModuleStyle(
                                      dataModuleShape: QrDataModuleShape.square,
                                      color: Colors.black,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    widget.tableName,
                                    style: GoogleFonts.outfit(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.deepPurple[800],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 20),

                            // QR URL with copy button
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withOpacity(0.05)
                                    : Colors.grey[100],
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                    color: isDark
                                        ? Colors.white12
                                        : Colors.grey[300]!),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.link,
                                      size: 16, color: Colors.grey),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _qrUrl!,
                                      style: const TextStyle(
                                          fontSize: 11, color: Colors.grey),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.copy, size: 18),
                                    tooltip: 'Copy URL',
                                    onPressed: () {
                                      Clipboard.setData(
                                          ClipboardData(text: _qrUrl!));
                                      /* snackbar suppressed in POS */
                                    },
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),

                            // Active session indicator
                            if (_activeSession != null) ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.cyan.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                      color: Colors.cyan.withOpacity(0.3)),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.phone_android,
                                        color: Colors.cyan, size: 20),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Active Session',
                                            style: GoogleFonts.outfit(
                                              fontWeight: FontWeight.w600,
                                              color: Colors.cyan[800],
                                              fontSize: 14,
                                            ),
                                          ),
                                          Text(
                                            '${(_activeSession!['deviceIds'] as List?)?.length ?? 0} device(s) connected · '
                                            '${(_activeSession!['orderIds'] as List?)?.length ?? 0} order(s) placed',
                                            style: TextStyle(
                                                fontSize: 12,
                                                color: Colors.cyan[700]),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                            ],

                            // Action button
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: _generating ? null : _rotateToken,
                                icon: _generating
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white),
                                      )
                                    : const Icon(Icons.refresh, size: 20),
                                label: Text(_generating
                                    ? 'Rotating...'
                                    : 'Rotate QR Code'),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.orange[700],
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 16),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Rotating invalidates the old code and disconnects active sessions.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 12, color: Colors.grey[500]),
                            ),
                          ] else if (_loadFailed) ...[
                            const SizedBox.shrink(),
                          ] else ...[
                            // No QR exists — show generate button
                            Container(
                              padding: const EdgeInsets.all(32),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withOpacity(0.03)
                                    : Colors.grey[50],
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: isDark
                                      ? Colors.white10
                                      : Colors.grey[200]!,
                                  width: 2,
                                ),
                              ),
                              child: Column(
                                children: [
                                  Icon(Icons.qr_code_scanner,
                                      size: 64, color: Colors.grey[400]),
                                  const SizedBox(height: 16),
                                  Text(
                                    'No QR Code Generated',
                                    style: GoogleFonts.outfit(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.grey[600],
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Generate a QR code so customers can scan and order directly from their phone.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                        fontSize: 13, color: Colors.grey[500]),
                                  ),
                                  const SizedBox(height: 24),
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton.icon(
                                      onPressed:
                                          _generating ? null : _generateNew,
                                      icon: _generating
                                          ? const SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: Colors.white),
                                            )
                                          : const Icon(Icons.qr_code_2),
                                      label: Text(_generating
                                          ? 'Generating...'
                                          : 'Generate QR Code'),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFF1A73E8),
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 16),
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(14),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
