import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'AppErrorDialog.dart';
import 'TimeUtils.dart';
import '../constants.dart';
import '../services/aggregators/aggregator_service.dart';
import '../services/pos/bulk_order_model.dart';
import '../services/print/printer_config_service.dart';
import '../utils/order_address_formatter.dart';

/// Internal job definition for FIFO sequential printing
class _PrintJob {
  final String id;
  final String jobName;
  final PrinterSlot slot;
  final Future<Uint8List> Function(PdfPageFormat format) onLayout;
  final BuildContext? context;
  final Completer<void> completer;

  _PrintJob({
    required this.id,
    required this.jobName,
    required this.slot,
    required this.onLayout,
    required this.context,
    required this.completer,
  });
}

/// Helper class to track cache expiration for branch data
class _CachedBranch {
  final Map<String, dynamic> data;
  final DateTime cachedAt;

  _CachedBranch(this.data) : cachedAt = DateTime.now();

  bool get isExpired =>
      DateTime.now().difference(cachedAt) > AppConstants.branchCacheExpiration;
}

class _CachedSourceConfig {
  final _ReceiptSourceConfig data;
  final DateTime cachedAt;

  _CachedSourceConfig(this.data) : cachedAt = DateTime.now();

  bool get isExpired =>
      DateTime.now().difference(cachedAt) > AppConstants.branchCacheExpiration;
}

class PrintingService {
  static pw.Font? _cachedArabicFont;
  static pw.Font? _cachedRegularFont;
  static ByteData? _cachedLogo;
  static bool _logoLoadAttempted = false;

  // Cache with expiration tracking
  static final Map<String, _CachedBranch> _branchCache = {};
  static final Map<String, _CachedSourceConfig> _sourceConfigCache = {};
  static final Map<String, pw.ImageProvider> _receiptImageCache = {};

  // ── Sequential FIFO Print Queue ─────────────────────────────────────────────
  static final List<_PrintJob> _printQueue = [];
  static bool _isQueueProcessing = false;

  /// Internal dispatcher: Enqueues jobs into FIFO queue for serialized, thread-safe execution
  static Future<void> _dispatchPrintJob({
    required BuildContext? context,
    required String jobName,
    required PrinterSlot slot,
    required Future<Uint8List> Function(PdfPageFormat format) onLayout,
  }) {
    final completer = Completer<void>();
    final job = _PrintJob(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      jobName: jobName,
      slot: slot,
      onLayout: onLayout,
      context: context,
      completer: completer,
    );
    _printQueue.add(job);
    _processPrintQueue();
    return completer.future;
  }

  static void _processPrintQueue() async {
    if (_isQueueProcessing) return;
    _isQueueProcessing = true;

    while (_printQueue.isNotEmpty) {
      final job = _printQueue.removeAt(0);
      try {
        await _executeSinglePrintJob(job);
        if (!job.completer.isCompleted) {
          job.completer.complete();
        }
      } catch (e, st) {
        debugPrint('❌ [PrintingService] Print job ${job.jobName} failed: $e\n$st');
        if (!job.completer.isCompleted) {
          job.completer.completeError(e, st);
        }
      } finally {
        // Hardware settle delay between jobs (allows physical thermal paper cutter to reset cleanly)
        await Future.delayed(const Duration(milliseconds: 300));
      }
    }

    _isQueueProcessing = false;
  }

  static Future<void> _executeSinglePrintJob(_PrintJob job) async {
    final config = PrinterConfigService.instance;
    final isSilent = config.isSilentEnabled(job.slot);
    final isConfigured = config.isConfigured(job.slot);

    if (isSilent && isConfigured) {
      final targetPrinter = await config.resolvePrinter(job.slot);
      if (targetPrinter != null) {
        debugPrint('🖨️ [PrintingService] Silent printing to ${targetPrinter.name} (${job.slot.name})');
        final success = await Printing.directPrintPdf(
          printer: targetPrinter,
          onLayout: job.onLayout,
          name: job.jobName,
        );
        if (!success) {
          debugPrint('⚠️ [PrintingService] directPrintPdf returned false for ${targetPrinter.name}');
        }
        return;
      } else {
        // Configured printer is missing / offline - DO NOT fall back to printers.first
        final configuredName = config.getPrinterName(job.slot) ?? 'Configured Printer';
        final slotLabel = job.slot == PrinterSlot.receipt ? 'Receipt' : 'Kitchen';
        debugPrint('⚠️ [PrintingService] $slotLabel Printer "$configuredName" is offline or not found.');
        _notifyPrinterOffline(job.context, slotLabel, configuredName, job.jobName, job.onLayout);
        return;
      }
    }

    // Interactive fallback: Shows system print dialog
    debugPrint('🖨️ [PrintingService] Interactive layout print: ${job.jobName}');
    await Printing.layoutPdf(
      name: job.jobName,
      onLayout: job.onLayout,
    );
  }

  static void _notifyPrinterOffline(
    BuildContext? context,
    String slotLabel,
    String configuredName,
    String jobName,
    Future<Uint8List> Function(PdfPageFormat format) onLayout,
  ) {
    if (context != null && context.mounted) {
      try {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.print_disabled_rounded, color: Colors.amberAccent, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '$slotLabel Printer "$configuredName" is offline or not found.',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            backgroundColor: const Color(0xFF1E293B),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
              label: 'Print Dialog',
              textColor: Colors.amberAccent,
              onPressed: () {
                Printing.layoutPdf(name: jobName, onLayout: onLayout);
              },
            ),
          ),
        );
      } catch (e) {
        debugPrint('⚠️ [PrintingService] Could not show snackbar: $e');
      }
    }
  }

  /// Test print for a given printer slot
  static Future<void> testPrint(BuildContext context, PrinterSlot slot) async {
    final slotLabel = slot == PrinterSlot.receipt ? 'Receipt' : 'Kitchen';
    await _dispatchPrintJob(
      context: context,
      jobName: 'Test_Print_$slotLabel.pdf',
      slot: slot,
      onLayout: (PdfPageFormat format) async {
        final pdf = pw.Document();
        final pageFormat = PrinterConfigService.instance.pdfPageFormat;
        pdf.addPage(
          pw.Page(
            pageFormat: pageFormat,
            margin: const pw.EdgeInsets.all(12),
            build: (pw.Context ctx) {
              return pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  pw.Text('QORE POS TEST PRINT',
                      style: pw.TextStyle(
                          fontSize: 14, fontWeight: pw.FontWeight.bold)),
                  pw.SizedBox(height: 4),
                  pw.Text('--- $slotLabel Printer ---',
                      style: const pw.TextStyle(fontSize: 10)),
                  pw.SizedBox(height: 8),
                  pw.Divider(thickness: 1),
                  pw.SizedBox(height: 8),
                  pw.Text('Status: Connected & Ready',
                      style: pw.TextStyle(
                          fontSize: 11, fontWeight: pw.FontWeight.bold)),
                  pw.SizedBox(height: 4),
                  pw.Text(
                      'Time: ${DateFormat('dd/MM/yyyy hh:mm:ss a').format(DateTime.now())}',
                      style: const pw.TextStyle(fontSize: 8)),
                  pw.SizedBox(height: 4),
                  pw.Text(
                      'Format: ${PrinterConfigService.instance.paperSize == ThermalPaperSize.roll58 ? "58mm Roll" : "80mm Roll"}',
                      style: const pw.TextStyle(fontSize: 8)),
                  pw.SizedBox(height: 12),
                  pw.Divider(thickness: 1),
                  pw.SizedBox(height: 6),
                  pw.Text('*** TEST OK ***',
                      style: pw.TextStyle(
                          fontSize: 10, fontWeight: pw.FontWeight.bold)),
                ],
              );
            },
          ),
        );
        return pdf.save();
      },
    );
  }

  static Future<void> _loadAssets() async {
    // 1. Load Arabic Font (supports Arabic text)
    if (_cachedArabicFont == null) {
      try {
        final fontData =
            await rootBundle.load("assets/fonts/NotoSansArabic-Regular.ttf");
        _cachedArabicFont = pw.Font.ttf(fontData);
        debugPrint("✅ Arabic font loaded successfully");
      } catch (e) {
        debugPrint("⚠️ Error loading Arabic font from assets: $e");
        // Try Google Fonts Fallback
        try {
          _cachedArabicFont = await PdfGoogleFonts.notoSansArabicRegular();
          debugPrint("✅ Fallback Arabic font (Google Fonts) loaded");
        } catch (e2) {
          debugPrint("⚠️ Google Fonts fallback failed: $e2");
        }
      }
    }

    // 2. Load Regular Font (for English text)
    // Note: Roboto-Regular.ttf is not in assets, we use Google Fonts fallback.
    if (_cachedRegularFont == null) {
      try {
        _cachedRegularFont = await PdfGoogleFonts.robotoRegular();
        debugPrint("✅ Regular font (Google Fonts) loaded");
      } catch (e2) {
        debugPrint("⚠️ Roboto font failed: $e2");
      }
    }

    // 3. Load Logo (only attempt once to avoid repeated errors)
    if (_cachedLogo == null && !_logoLoadAttempted) {
      _logoLoadAttempted = true;
      try {
        _cachedLogo = await rootBundle.load("assets/mitranlogo.jpg");
        debugPrint("✅ Logo loaded successfully");
      } catch (e) {
        debugPrint(
            "⚠️ Logo asset not found - receipts will print without logo.");
      }
    }
  }

  static pw.ImageProvider? _assetLogoImage() {
    if (_cachedLogo == null) return null;
    return pw.MemoryImage(_cachedLogo!.buffer
        .asUint8List(_cachedLogo!.offsetInBytes, _cachedLogo!.lengthInBytes));
  }

  static Future<pw.ImageProvider?> _branchLogoImage(
    Map<String, dynamic>? branchData, {
    bool fallbackToAsset = true,
  }) async {
    final logoUrl = _firstNonEmpty([
      branchData?['logoUrl'],
      branchData?['logoURL'],
      branchData?['logo'],
      branchData?['imageUrl'],
    ]);
    if (!logoUrl.startsWith('http')) {
      return fallbackToAsset ? _assetLogoImage() : null;
    }
    final image = await _networkReceiptImage(logoUrl);
    if (image != null) return image;
    return fallbackToAsset ? _assetLogoImage() : null;
  }

  static Future<pw.ImageProvider?> _networkReceiptImage(String rawUrl) async {
    final logoUrl = rawUrl.trim();
    if (!logoUrl.startsWith('http')) return null;
    final cached = _receiptImageCache[logoUrl];
    if (cached != null) return cached;
    try {
      final response = await http
          .get(Uri.parse(logoUrl))
          .timeout(const Duration(seconds: 6));
      final contentType =
          (response.headers['content-type'] ?? '').toLowerCase();
      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          (contentType.contains('png') ||
              contentType.contains('jpeg') ||
              contentType.contains('jpg') ||
              contentType.contains('webp') ||
              _looksLikeImage(response.bodyBytes))) {
        final image = pw.MemoryImage(response.bodyBytes);
        _receiptImageCache[logoUrl] = image;
        return image;
      }
    } catch (e) {
      debugPrint('⚠️ Failed to load receipt logo $logoUrl: $e');
    }
    return null;
  }

  static bool _looksLikeImage(List<int> bytes) {
    if (bytes.length < 12) return false;
    final isPng = bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47;
    final isJpeg = bytes[0] == 0xFF && bytes[1] == 0xD8;
    final isGif = bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46;
    final isWebp = bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50;
    return isPng || isJpeg || isGif || isWebp;
  }

  /// Clear expired branch cache entries
  static void _clearExpiredCache() {
    final now = DateTime.now();
    _branchCache.removeWhere((key, cached) =>
        now.difference(cached.cachedAt) > AppConstants.branchCacheExpiration);
    _sourceConfigCache.removeWhere((key, cached) =>
        now.difference(cached.cachedAt) > AppConstants.branchCacheExpiration);
  }

  /// Force clear the branch cache (useful when branch data is updated)
  static void clearBranchCache([String? branchId]) {
    if (branchId != null) {
      _branchCache.remove(branchId);
    } else {
      _branchCache.clear();
    }
    _sourceConfigCache.clear();
  }

  static bool _hasPrintableOrderNumber(Map<String, dynamic>? data) {
    return !OrderNumberHelper.isLoading(data);
  }

  static Future<DocumentSnapshot> _resolvePrintableOrderDoc(
      DocumentSnapshot orderDoc) async {
    final initialData = orderDoc.data() as Map<String, dynamic>?;
    if (_hasPrintableOrderNumber(initialData)) {
      return orderDoc;
    }

    for (int attempt = 0; attempt < 6; attempt++) {
      await Future.delayed(const Duration(milliseconds: 500));
      final refreshed =
          await orderDoc.reference.get().timeout(AppConstants.firestoreTimeout);
      final refreshedData = refreshed.data() as Map<String, dynamic>?;
      if (_hasPrintableOrderNumber(refreshedData)) {
        return refreshed;
      }
    }

    return orderDoc;
  }

  static Future<Map<String, dynamic>?> _branchDataForOrder(
      Map<String, dynamic> order) async {
    final primaryBranchId = _receiptBranchId(order);
    if (primaryBranchId.isEmpty) return null;

    _clearExpiredCache();
    final cached = _branchCache[primaryBranchId];
    if (cached != null && !cached.isExpired) return cached.data;

    try {
      final branchSnap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .doc(primaryBranchId)
          .get()
          .timeout(AppConstants.firestoreTimeout);
      if (branchSnap.exists && branchSnap.data() != null) {
        _branchCache[primaryBranchId] = _CachedBranch(branchSnap.data()!);
        return branchSnap.data()!;
      }
    } catch (e) {
      debugPrint('⚠️ Failed to fetch receipt branch $primaryBranchId: $e');
    }
    return null;
  }

  static Future<_ReceiptSourceConfig?> _sourceConfigForOrder(
      Map<String, dynamic> order) async {
    if (!AggregatorService.isAggregatorOrderData(order)) return null;
    final sourceKey = AggregatorService.sourceFromOrder(order);
    if (sourceKey.isEmpty) return null;

    _clearExpiredCache();
    final cached = _sourceConfigCache[sourceKey];
    if (cached != null && !cached.isExpired) return cached.data;

    try {
      final db = FirebaseFirestore.instance;
      DocumentSnapshot<Map<String, dynamic>>? doc;
      final direct = await db
          .collection(AppConstants.collectionAggregators)
          .doc(sourceKey)
          .get()
          .timeout(AppConstants.firestoreTimeout);
      if (direct.exists) {
        doc = direct;
      } else {
        final query = await db
            .collection(AppConstants.collectionAggregators)
            .where('sourceKey', isEqualTo: sourceKey)
            .limit(1)
            .get()
            .timeout(AppConstants.firestoreTimeout);
        if (query.docs.isNotEmpty) doc = query.docs.first;
      }

      final data = doc?.data() ?? const <String, dynamic>{};
      final config = _ReceiptSourceConfig(
        sourceKey: sourceKey,
        displayName: _firstNonEmpty([
          order['aggregatorName'],
          data['name'],
          AggregatorService.displayNameForSource(sourceKey, orderData: order),
        ]),
        logoUrl: _firstNonEmpty([
          order['aggregatorLogoUrl'],
          order['aggregatorLogoURL'],
          data['logoUrl'],
          data['logoURL'],
        ]),
      );
      _sourceConfigCache[sourceKey] = _CachedSourceConfig(config);
      return config;
    } catch (e) {
      debugPrint('⚠️ Failed to fetch receipt source config $sourceKey: $e');
      final fallback = _ReceiptSourceConfig(
        sourceKey: sourceKey,
        displayName:
            AggregatorService.displayNameForSource(sourceKey, orderData: order),
        logoUrl: _firstNonEmpty([
          order['aggregatorLogoUrl'],
          order['aggregatorLogoURL'],
        ]),
      );
      _sourceConfigCache[sourceKey] = _CachedSourceConfig(fallback);
      return fallback;
    }
  }

  static Future<void> printReceipt(
      BuildContext context, DocumentSnapshot orderDoc) async {
    try {
      await _loadAssets();
      final resolvedOrderDoc = await _resolvePrintableOrderDoc(orderDoc);
      final rawData = resolvedOrderDoc.data();
      final order = rawData is Map
          ? rawData.map((key, value) => MapEntry(key.toString(), value))
          : <String, dynamic>{};
      final branchData = await _branchDataForOrder(order);
      final sourceConfig = await _sourceConfigForOrder(order);
      final receipt = _buildReceiptData(
        order: order,
        orderId: resolvedOrderDoc.id,
        branchData: branchData,
        sourceConfig: sourceConfig,
      );

      // Order receipts must use only the order branch logo. If it is missing
      // or broken, the receipt falls back to text branding instead of a global
      // bundled logo from another branch/brand.
      final logoImage = await _branchLogoImage(
        branchData,
        fallbackToAsset: false,
      );
      final sourceLogoImage = receipt.sourceLogoUrl.isEmpty
          ? null
          : await _networkReceiptImage(receipt.sourceLogoUrl);

      await _dispatchPrintJob(
        context: context,
        jobName: 'Order_${_safeFilePart(receipt.orderNumber)}_receipt.pdf',
        slot: PrinterSlot.receipt,
        onLayout: (PdfPageFormat format) async {
          final arabicFont = _cachedArabicFont;
          final regularFont = _cachedRegularFont;
          final pdf = pw.Document();

          pw.TextStyle style(
            String value, {
            double size = 9,
            bool bold = false,
            PdfColor? color,
            pw.FontStyle? fontStyle,
          }) {
            final useArabic = arabicFont != null && _containsArabic(value);
            return pw.TextStyle(
              font: useArabic ? arabicFont : regularFont,
              fontSize: size,
              color: color,
              fontStyle: fontStyle,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
            );
          }

          final fontSmall = style('', size: 7.5);
          final fontReg = style('', size: 8.6);
          final fontBold = style('', size: 8.8, bold: true);
          final fontArSmall = arabicFont == null
              ? fontSmall
              : pw.TextStyle(font: arabicFont, fontSize: 7.2);
          final fontArBold = arabicFont == null
              ? fontBold
              : pw.TextStyle(
                  font: arabicFont,
                  fontSize: 8,
                  fontWeight: pw.FontWeight.bold,
                );

          String money(double amount) =>
              '${receipt.currency} ${amount.toStringAsFixed(2)}';

          pw.Widget text(
            String value, {
            double size = 9,
            bool bold = false,
            PdfColor? color,
            pw.TextAlign? align,
            pw.FontStyle? fontStyle,
            int? maxLines,
            bool clip = false,
          }) {
            return pw.Text(
              value,
              style: style(value,
                  size: size, bold: bold, color: color, fontStyle: fontStyle),
              textAlign: align,
              maxLines: maxLines,
              overflow: maxLines == null
                  ? null
                  : clip
                      ? pw.TextOverflow.clip
                      : pw.TextOverflow.visible,
              textDirection: _containsArabic(value)
                  ? pw.TextDirection.rtl
                  : pw.TextDirection.ltr,
            );
          }

          pw.Widget row(String label, String value,
              {bool bold = false, bool hideEmpty = true}) {
            if (hideEmpty && value.trim().isEmpty) return pw.SizedBox.shrink();
            final valueText = value.isEmpty ? '-' : value;
            final shouldStack = label.length > 16 || valueText.length > 28;
            if (shouldStack) {
              return pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 3),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(label, style: bold ? fontBold : fontReg),
                    text(valueText, bold: bold, maxLines: 5),
                  ],
                ),
              );
            }
            return pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 2),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(
                    width: 62,
                    child: pw.Text(label, style: bold ? fontBold : fontReg),
                  ),
                  pw.Expanded(
                    child:
                        text(valueText, bold: bold, align: pw.TextAlign.right),
                  ),
                ],
              ),
            );
          }

          pw.Widget divider({double thickness = 0.8}) => pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 7),
                child: pw.Container(
                  width: double.infinity,
                  height: thickness,
                  color: PdfColors.black,
                ),
              );

          pw.Widget sectionTitle(String title, String arabic) => pw.Padding(
                padding: const pw.EdgeInsets.only(top: 7, bottom: 4),
                child: pw.Row(children: [
                  pw.Expanded(child: pw.Divider(color: PdfColors.black)),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 5),
                    child: pw.Column(
                      children: [
                        pw.Text(title.toUpperCase(), style: fontBold),
                        if (arabicFont != null && arabic.isNotEmpty)
                          pw.Text(
                            arabic,
                            style: fontArSmall,
                            textDirection: pw.TextDirection.rtl,
                          ),
                      ],
                    ),
                  ),
                  pw.Expanded(child: pw.Divider(color: PdfColors.black)),
                ]),
              );

          pw.Widget detailsBox(List<pw.Widget> children,
                  {PdfColor borderColor = PdfColors.grey500}) =>
              pw.Container(
                width: double.infinity,
                padding:
                    const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: borderColor, width: 0.5),
                  borderRadius: pw.BorderRadius.circular(4),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: children,
                ),
              );

          pw.Widget bilingualRow(
            String english,
            String arabic,
            String value, {
            bool bold = false,
            bool hideEmpty = true,
            double labelWidth = 70,
            PdfColor? valueColor,
          }) {
            if (hideEmpty && value.trim().isEmpty) return pw.SizedBox.shrink();
            final valueText = value.isEmpty ? '-' : value;
            final shouldStack = english.length > 13 ||
                arabic.length > 12 ||
                valueText.length > 22;
            if (shouldStack) {
              return pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 4),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Expanded(
                          child: pw.Text(english,
                              style: bold ? fontBold : fontReg),
                        ),
                        if (arabicFont != null && arabic.isNotEmpty)
                          pw.Expanded(
                            child: pw.Text(
                              arabic,
                              style: bold ? fontArBold : fontArSmall,
                              textDirection: pw.TextDirection.rtl,
                              textAlign: pw.TextAlign.right,
                            ),
                          ),
                      ],
                    ),
                    pw.SizedBox(height: 1),
                    text(
                      valueText,
                      bold: bold,
                      color: valueColor,
                      maxLines: 6,
                    ),
                  ],
                ),
              );
            }
            return pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 3),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(
                    width: labelWidth,
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(english,
                            style: bold ? fontBold : fontReg, maxLines: 1),
                        if (arabicFont != null && arabic.isNotEmpty)
                          pw.Text(
                            arabic,
                            style: bold ? fontArBold : fontArSmall,
                            textDirection: pw.TextDirection.rtl,
                            maxLines: 1,
                          ),
                      ],
                    ),
                  ),
                  pw.Expanded(
                    child: text(
                      valueText,
                      bold: bold,
                      color: valueColor,
                      align: pw.TextAlign.right,
                      maxLines: 4,
                    ),
                  ),
                ],
              ),
            );
          }

          pw.Widget topBadge({
            required String title,
            required String value,
            required String subtitle,
          }) {
            final badgeValue = value.length > 8 ? value.substring(0, 8) : value;
            return pw.Expanded(
              child: pw.Column(
                children: [
                  pw.Container(
                    width: 34,
                    height: 34,
                    decoration: pw.BoxDecoration(
                      borderRadius: pw.BorderRadius.circular(17),
                      border: pw.Border.all(color: PdfColors.black, width: 1),
                    ),
                    child: pw.Center(
                      child: pw.Text(badgeValue,
                          style: style(badgeValue, size: 9, bold: true),
                          textAlign: pw.TextAlign.center,
                          maxLines: 2),
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(title.toUpperCase(),
                      style: style(title, size: 6.7, bold: true),
                      textAlign: pw.TextAlign.center,
                      maxLines: 1),
                  if (subtitle.isNotEmpty)
                    pw.Text(subtitle.toUpperCase(),
                        style: style(subtitle, size: 6.2),
                        textAlign: pw.TextAlign.center,
                        maxLines: 1),
                ],
              ),
            );
          }

          pw.Widget sourceBadge() {
            final badge = receipt.sourceBadge.isEmpty
                ? receipt.orderSource.toUpperCase()
                : receipt.sourceBadge;
            if (sourceLogoImage != null) {
              return pw.Column(
                children: [
                  pw.Container(
                    height: 36,
                    width: 64,
                    padding: const pw.EdgeInsets.all(3),
                    decoration: pw.BoxDecoration(
                      border: pw.Border.all(color: PdfColors.black, width: 1),
                      borderRadius: pw.BorderRadius.circular(4),
                    ),
                    child: pw.Image(sourceLogoImage, fit: pw.BoxFit.contain),
                  ),
                  pw.SizedBox(height: 2),
                  text(receipt.sourceArabicLabel,
                      size: 6.5, align: pw.TextAlign.center, maxLines: 1),
                ],
              );
            }
            return pw.Container(
              width: double.infinity,
              padding:
                  const pw.EdgeInsets.symmetric(vertical: 5, horizontal: 6),
              decoration: pw.BoxDecoration(
                color: receipt.sourceKind == 'pos'
                    ? PdfColors.white
                    : PdfColors.black,
                border: pw.Border.all(color: PdfColors.black, width: 1),
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Column(
                children: [
                  pw.Text(
                    badge,
                    style: style(
                      badge,
                      size: receipt.sourceKind == 'aggregator' ? 12 : 9,
                      bold: true,
                      color: receipt.sourceKind == 'pos'
                          ? PdfColors.black
                          : PdfColors.white,
                    ),
                    textAlign: pw.TextAlign.center,
                    maxLines: 2,
                  ),
                  if (arabicFont != null &&
                      receipt.sourceArabicLabel.isNotEmpty)
                    pw.Text(
                      receipt.sourceArabicLabel,
                      style: pw.TextStyle(
                        font: arabicFont,
                        fontSize: 7,
                        color: receipt.sourceKind == 'pos'
                            ? PdfColors.black
                            : PdfColors.white,
                      ),
                      textDirection: pw.TextDirection.rtl,
                      textAlign: pw.TextAlign.center,
                    ),
                ],
              ),
            );
          }

          pw.Widget notePanel() {
            final combined = _joinNonEmpty([
              receipt.specialInstructions,
              receipt.notes,
            ]);
            if (combined.isEmpty) return pw.SizedBox.shrink();
            return pw.Column(
              children: [
                divider(thickness: 0.6),
                text(
                  combined,
                  size: 15,
                  bold: true,
                  align: pw.TextAlign.center,
                  maxLines: 8,
                ),
              ],
            );
          }

          pw.Widget itemTable() {
            if (receipt.items.isEmpty) {
              return detailsBox([
                text('No item lines were found for this order.',
                    color: PdfColors.grey700),
              ]);
            }
            return pw.Table(
              columnWidths: const {
                0: pw.FlexColumnWidth(0.65),
                1: pw.FlexColumnWidth(4.4),
                2: pw.FlexColumnWidth(1.55),
              },
              border: const pw.TableBorder(
                bottom: pw.BorderSide(width: 0.5, color: PdfColors.black),
              ),
              children: [
                pw.TableRow(
                  children: [
                    pw.Padding(
                        padding: const pw.EdgeInsets.all(2),
                        child: pw.Text('QTY', style: fontBold)),
                    pw.Padding(
                        padding: const pw.EdgeInsets.all(2),
                        child: pw.Text('ITEM / الصنف', style: fontBold)),
                    pw.Padding(
                        padding: const pw.EdgeInsets.all(2),
                        child: pw.Text('AMT',
                            style: fontBold, textAlign: pw.TextAlign.right)),
                  ],
                ),
                ...receipt.items.map((item) {
                  final hasDiscount =
                      item.originalUnitPrice > item.unitPrice && !item.isVoided;
                  return pw.TableRow(children: [
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(vertical: 4),
                      child: text(_formatQty(item.quantity),
                          bold: true, align: pw.TextAlign.left),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(vertical: 3),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Row(children: [
                            if (item.isVoided)
                              pw.Container(
                                margin: const pw.EdgeInsets.only(right: 3),
                                padding: const pw.EdgeInsets.symmetric(
                                    horizontal: 3, vertical: 1),
                                decoration: pw.BoxDecoration(
                                  border:
                                      pw.Border.all(color: PdfColors.red700),
                                  borderRadius: pw.BorderRadius.circular(2),
                                ),
                                child: pw.Text('VOID',
                                    style: style('', size: 6, bold: true)
                                        .copyWith(color: PdfColors.red700)),
                              ),
                            pw.Expanded(
                              child: text(item.name,
                                  bold: true,
                                  color: item.isVoided
                                      ? PdfColors.red700
                                      : PdfColors.black,
                                  maxLines: 3),
                            ),
                          ]),
                          if (item.nameAr.isNotEmpty)
                            text(item.nameAr, size: 8, maxLines: 2),
                          text('@ ${money(item.unitPrice)}',
                              size: 7.5, color: PdfColors.grey700),
                          if (hasDiscount)
                            text('Original @ ${money(item.originalUnitPrice)}',
                                size: 7,
                                color: PdfColors.grey600,
                                fontStyle: pw.FontStyle.italic),
                          for (final addon in item.addons)
                            text(addon, size: 7.2, color: PdfColors.grey700),
                          if (item.notes.isNotEmpty)
                            text('Note: ${item.notes}',
                                size: 7.2,
                                color: PdfColors.grey700,
                                fontStyle: pw.FontStyle.italic),
                        ],
                      ),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(vertical: 4),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.end,
                        children: [
                          if (hasDiscount)
                            pw.Text(
                              money(item.originalLineTotal),
                              style: fontSmall.copyWith(
                                decoration: pw.TextDecoration.lineThrough,
                                color: PdfColors.grey600,
                              ),
                              textAlign: pw.TextAlign.right,
                            ),
                          text(money(item.lineTotal),
                              bold: true,
                              color: item.isVoided
                                  ? PdfColors.red700
                                  : PdfColors.black,
                              align: pw.TextAlign.right),
                        ],
                      ),
                    ),
                  ]);
                }),
              ],
            );
          }

          pw.Widget totalsBox() {
            final rows = <pw.Widget>[
              bilingualRow(
                  'Items', 'الأصناف', _formatQty(receipt.totalItemCount),
                  hideEmpty: false),
              bilingualRow(
                  'Subtotal', 'المجموع الفرعي', money(receipt.subtotal),
                  hideEmpty: false),
            ];
            if (receipt.itemSavings > 0.01) {
              rows.add(bilingualRow('Item Disc.', 'خصم الصنف',
                  '- ${money(receipt.itemSavings)}'));
            }
            if (receipt.discountAmount > 0.01) {
              rows.add(bilingualRow(
                  'Discount', 'الخصم', '- ${money(receipt.discountAmount)}'));
            }
            if (receipt.couponCode.isNotEmpty) {
              rows.add(bilingualRow(
                  'Coupon', 'القسيمة', receipt.couponCode.toUpperCase()));
            }
            if (receipt.deliveryCharge > 0.01) {
              rows.add(bilingualRow('Delivery Fee', 'رسوم التوصيل',
                  money(receipt.deliveryCharge)));
            }
            if (receipt.serviceCharge > 0.01) {
              rows.add(bilingualRow(
                  'Service Fee', 'رسوم الخدمة', money(receipt.serviceCharge)));
            }
            rows.add(pw.Divider(thickness: 1));
            rows.add(bilingualRow(
                'TOTAL', 'الإجمالي', money(receipt.totalAmount),
                bold: true, hideEmpty: false, valueColor: PdfColors.black));
            rows.add(bilingualRow('Paid', 'المدفوع', money(receipt.amountPaid),
                hideEmpty: false));
            if (receipt.balanceDue > 0.01) {
              rows.add(bilingualRow(
                  'Balance', 'المتبقي', money(receipt.balanceDue),
                  bold: true));
            }
            if (receipt.changeDue > 0.01) {
              rows.add(
                  bilingualRow('Change', 'الباقي', money(receipt.changeDue)));
            }
            return pw.Container(
              width: double.infinity,
              child: pw.Column(children: rows),
            );
          }

          pw.Widget paymentBox() {
            if (receipt.payments.isEmpty) {
              return detailsBox([
                bilingualRow('Method', 'طريقة الدفع', receipt.paymentMethod,
                    hideEmpty: false),
                bilingualRow('Status', 'الحالة', receipt.paymentStatus,
                    hideEmpty: false),
              ]);
            }
            return detailsBox([
              for (final payment in receipt.payments)
                bilingualRow(
                  payment.label.isNotEmpty ? payment.label : payment.method,
                  'طريقة الدفع',
                  money(payment.amount),
                  hideEmpty: false,
                ),
              bilingualRow('Status', 'الحالة', receipt.paymentStatus,
                  hideEmpty: false),
            ]);
          }

          pw.Widget splitBox() {
            if (receipt.itemAssignments.isEmpty) return pw.SizedBox.shrink();
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                sectionTitle('SPLIT BILL', 'تقسيم الفاتورة'),
                detailsBox([
                  for (final entry in receipt.itemAssignments.entries) ...[
                    row(entry.key, money(entry.value.total),
                        bold: true, hideEmpty: false),
                    for (final line in entry.value.lines)
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(left: 8, bottom: 1),
                        child: row(line.label, money(line.amount),
                            hideEmpty: false),
                      ),
                  ],
                ]),
              ],
            );
          }

          pdf.addPage(
            pw.Page(
              pageFormat: PdfPageFormat.roll80,
              margin: const pw.EdgeInsets.fromLTRB(9, 8, 9, 10),
              build: (pw.Context pdfContext) {
                return pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        topBadge(
                          title: receipt.sourceKind == 'qr'
                              ? 'Table'
                              : receipt.sourceKind == 'aggregator'
                                  ? 'Platform'
                                  : receipt.orderType,
                          value: receipt.sourceKind == 'aggregator'
                              ? receipt.sourceBadge
                              : receipt.orderType.toUpperCase(),
                          subtitle: receipt.sourceKind == 'aggregator'
                              ? receipt.sourceArabicLabel
                              : receipt.sourceBadge,
                        ),
                        topBadge(
                          title:
                              receipt.orderType.toLowerCase().contains('dine')
                                  ? 'Table'
                                  : receipt.orderType
                                          .toLowerCase()
                                          .contains('delivery')
                                      ? 'Deliver At'
                                      : 'Pickup At',
                          value: receipt.timeText,
                          subtitle: receipt.dateText,
                        ),
                        topBadge(
                          title: receipt.paymentStatus,
                          value: receipt.paymentStatus
                                  .toLowerCase()
                                  .contains('paid')
                              ? 'PAID'
                              : 'DUE',
                          subtitle: receipt.paymentMethod,
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 7),
                    divider(thickness: 1),
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        if (logoImage != null)
                          pw.Container(
                            height: 42,
                            width: 42,
                            margin: const pw.EdgeInsets.only(right: 7),
                            child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                          ),
                        pw.Expanded(
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              text(receipt.branch.name,
                                  size: 12, bold: true, maxLines: 2),
                              if (receipt.branch.nameAr.isNotEmpty)
                                text(receipt.branch.nameAr,
                                    size: 10, bold: true, maxLines: 2),
                              if (receipt.branch.phone.isNotEmpty)
                                text('TEL: ${receipt.branch.phone}',
                                    size: 7.5, maxLines: 1),
                            ],
                          ),
                        ),
                        pw.SizedBox(width: 5),
                        pw.SizedBox(width: 66, child: sourceBadge()),
                      ],
                    ),
                    pw.SizedBox(height: 7),
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Expanded(
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              text('#${receipt.orderNumber}',
                                  size: 28, bold: true, maxLines: 1),
                              if (receipt.aggregatorExternalOrderId.isNotEmpty)
                                text(
                                  'Ext: ${receipt.aggregatorExternalOrderId}',
                                  size: 7.5,
                                  color: PdfColors.grey700,
                                  maxLines: 2,
                                ),
                            ],
                          ),
                        ),
                        pw.SizedBox(width: 6),
                        pw.Container(
                          width: 86,
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.end,
                            children: [
                              text(
                                  receipt.customerName.isEmpty
                                      ? 'Walk-in Customer'
                                      : receipt.customerName,
                                  bold: true,
                                  align: pw.TextAlign.right,
                                  maxLines: 3),
                              if (receipt.customerPhone.isNotEmpty)
                                text('TEL: ${receipt.customerPhone}',
                                    size: 7.5,
                                    align: pw.TextAlign.right,
                                    maxLines: 2),
                              if (receipt.tableName.isNotEmpty)
                                text('Table: ${receipt.tableName}',
                                    size: 7.5,
                                    align: pw.TextAlign.right,
                                    maxLines: 1),
                            ],
                          ),
                        ),
                      ],
                    ),
                    notePanel(),
                    divider(thickness: 0.8),
                    itemTable(),
                    splitBox(),
                    sectionTitle('PAYMENT', 'الدفع'),
                    paymentBox(),
                    sectionTitle('TOTALS', 'الإجماليات'),
                    totalsBox(),
                    if (receipt.customerEmail.isNotEmpty ||
                        receipt.deliveryAddress.isNotEmpty ||
                        receipt.guestCount.isNotEmpty ||
                        receipt.carPlateNumber.isNotEmpty ||
                        receipt.createdBy.isNotEmpty ||
                        receipt.registerSessionId.isNotEmpty ||
                        receipt.aggregatorRiderMode.isNotEmpty) ...[
                      sectionTitle('DETAILS', 'التفاصيل'),
                      detailsBox([
                        bilingualRow('Source', 'المصدر', receipt.orderSource),
                        bilingualRow('Type', 'نوع الطلب', receipt.orderType),
                        bilingualRow(
                            'Order Status', 'حالة الطلب', receipt.orderStatus),
                        bilingualRow('Cashier', 'الموظف', receipt.createdBy),
                        bilingualRow(
                            'Register', 'الصندوق', receipt.registerSessionId),
                        bilingualRow('Guests', 'الضيوف', receipt.guestCount),
                        bilingualRow(
                            'Car Plate', 'رقم السيارة', receipt.carPlateNumber),
                        bilingualRow('Email', 'البريد الإلكتروني',
                            receipt.customerEmail),
                        bilingualRow(
                            'Address', 'العنوان', receipt.deliveryAddress),
                        bilingualRow(
                            'Rider', 'التوصيل', receipt.aggregatorRiderMode),
                      ]),
                    ],
                    pw.SizedBox(height: 9),
                    divider(thickness: 0.8),
                    pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        pw.Expanded(
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              text(receipt.branch.name,
                                  size: 15, bold: true, maxLines: 3),
                              if (receipt.branch.nameAr.isNotEmpty)
                                text(receipt.branch.nameAr,
                                    size: 11, bold: true, maxLines: 2),
                              if (receipt.branch.address.isNotEmpty)
                                text(receipt.branch.address,
                                    size: 7,
                                    color: PdfColors.grey700,
                                    maxLines: 4),
                            ],
                          ),
                        ),
                        pw.SizedBox(width: 8),
                        pw.Expanded(
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.end,
                            children: [
                              text('Thanks for your order',
                                  size: 14,
                                  bold: true,
                                  align: pw.TextAlign.right,
                                  maxLines: 3),
                              if (arabicFont != null)
                                text('شكرا لطلبكم',
                                    size: 11,
                                    bold: true,
                                    align: pw.TextAlign.right,
                                    maxLines: 2),
                              pw.SizedBox(height: 4),
                              text('${receipt.dateText} ${receipt.timeText}',
                                  size: 7.5,
                                  align: pw.TextAlign.right,
                                  maxLines: 1),
                              text('ORDER NR: ${receipt.shortOrderId}',
                                  size: 7.5,
                                  align: pw.TextAlign.right,
                                  maxLines: 2),
                            ],
                          ),
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 7),
                    pw.Container(
                      height: 40,
                      width: 40,
                      child: pw.BarcodeWidget(
                        barcode: pw.Barcode.qrCode(),
                        data: receipt.qrPayload,
                        drawText: false,
                      ),
                    ),
                  ],
                );
              },
            ),
          );

          return pdf.save();
        },
      );
    } catch (e, st) {
      debugPrint('Error printing receipt: $e $st');
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Print Error: $e'));
      }
    }
  }

  static _ReceiptData _buildReceiptData({
    required Map<String, dynamic> order,
    required String orderId,
    required Map<String, dynamic>? branchData,
    required _ReceiptSourceConfig? sourceConfig,
  }) {
    final branchId = _receiptBranchId(order);
    final branchAddress = _branchAddress(branchData, order);
    final branch = _ReceiptBranchInfo(
      id: branchId,
      name: _firstNonEmpty([
        branchData?['name'],
        branchData?['branchName'],
        order['branchName'],
        branchId,
      ], fallback: 'Restaurant'),
      nameAr: _firstNonEmpty([branchData?['name_ar'], branchData?['nameAr']]),
      brand:
          _firstNonEmpty([branchData?['brand'], branchData?['businessName']]),
      phone: _firstNonEmpty([branchData?['phone'], branchData?['mobile']]),
      email: _firstNonEmpty([branchData?['email']]),
      address: branchAddress,
      currency: _firstNonEmpty([
        branchData?['currency'],
        order['currency'],
        AppConstants.currencySymbol.trim(),
      ], fallback: 'QAR'),
    );

    final orderDate = _dateFromValue(_firstNonEmptyValue([
      order['timestamp'],
      order['createdAt'],
      order['orderTime'],
      order['paidAt'],
    ]));
    final restaurantDate =
        orderDate != null ? TimeUtils.getRestaurantTime(orderDate) : null;
    final items = _receiptItems(order);
    final payments = _receiptPayments(order);
    final subtotal = _firstPositiveDouble([
      order['subtotal'],
      order['subTotal'],
      order['itemsSubtotal'],
      items.fold<double>(0, (running, item) => running + item.lineTotal),
    ]);
    final discount = _firstPositiveDouble([
      order['discountAmount'],
      order['discount'],
      order['couponDiscount'],
      order['promoDiscount'],
    ]);
    final deliveryCharge = _firstPositiveDouble([
      order['riderPaymentAmount'],
      order['deliveryCharge'],
      order['deliveryFee'],
      order['delivery'],
    ]);
    final serviceCharge = _firstPositiveDouble([
      order['serviceCharge'],
      order['serviceFee'],
    ]);
    final totalAmount = _firstPositiveDouble([
      order['totalAmount'],
      order['grandTotal'],
      order['netAmount'],
      order['total'],
      subtotal - discount + deliveryCharge + serviceCharge,
    ]);
    final amountPaid = _firstPositiveDouble([
      order['amountPaid'],
      order['paymentAppliedAmount'],
      order['paymentAmount'],
      payments.fold<double>(0, (running, payment) => running + payment.amount),
    ]);
    final balanceDue = _firstPositiveDouble([
      order['balanceDue'],
      totalAmount > amountPaid ? totalAmount - amountPaid : 0,
    ]);

    final customer = _safeMap(order['customer']);
    final orderType = _prettyText(_firstNonEmpty([
      order['Order_type'],
      order['orderType'],
      order['type'],
    ], fallback: 'order'));
    final sourceInfo = _receiptSourceInfo(order, sourceConfig);
    final orderSource = sourceInfo.displayName;
    final paymentMethod = _prettyText(_firstNonEmpty([
      order['paymentMethod'],
      _safeMap(order['payment'])['method'],
      payments.isNotEmpty ? payments.map((p) => p.method).join(', ') : null,
    ], fallback: 'not recorded'));
    final orderNumber =
        OrderNumberHelper.getDisplayNumber(order, orderId: orderId)
            .replaceAll('#', '')
            .trim();
    final receiptOrderNumber = orderNumber.isEmpty ? orderId : orderNumber;
    final totalItemCount = items.fold<double>(
      0,
      (running, item) => running + (item.isVoided ? 0 : item.quantity),
    );
    final itemSavings = items.fold<double>(
      0,
      (running, item) =>
          running +
          (item.originalLineTotal - item.lineTotal)
              .clamp(0, double.infinity)
              .toDouble(),
    );

    return _ReceiptData(
      orderId: orderId,
      shortOrderId: orderId.length > 8 ? orderId.substring(0, 8) : orderId,
      orderNumber: receiptOrderNumber,
      branch: branch,
      dateText: restaurantDate == null
          ? 'N/A'
          : DateFormat('dd/MM/yyyy').format(restaurantDate),
      timeText: restaurantDate == null
          ? 'N/A'
          : DateFormat('hh:mm a').format(restaurantDate),
      orderType: orderType,
      orderSource: orderSource,
      sourceKey: sourceInfo.sourceKey,
      sourceKind: sourceInfo.kind,
      sourceBadge: sourceInfo.badge,
      sourceArabicLabel: sourceInfo.arabicLabel,
      sourceLogoUrl: sourceInfo.logoUrl,
      orderStatus: _prettyText(_firstNonEmpty([
        order['status'],
        order['orderStatus'],
      ], fallback: 'unknown')),
      paymentStatus: _prettyText(_firstNonEmpty([
        order['paymentStatus'],
        _safeMap(order['payment'])['status'],
        order['isPaid'] == true ? 'paid' : null,
      ], fallback: amountPaid > 0 ? 'paid' : 'unpaid')),
      paymentMethod: paymentMethod,
      createdBy: _cleanUserLabel(_firstNonEmpty([
        order['createdByName'],
        order['cashierName'],
        order['serverName'],
        order['createdBy'],
        order['acceptedBy'],
      ])),
      registerSessionId: _firstNonEmpty([
        order['registerSessionId'],
        order['registerId'],
        order['shiftId'],
      ]),
      customerName: _firstNonEmpty([
        order['customerName'],
        customer['name'],
        order['name'],
      ]),
      customerPhone: _firstNonEmpty([
        order['customerPhone'],
        customer['phone'],
        customer['mobile_number'],
        order['phone'],
      ]),
      customerEmail: _firstNonEmpty([
        order['customerEmail'],
        customer['email'],
        order['email'],
      ]),
      deliveryAddress:
          OrderAddressFormatter.fromOrder(order, emptyFallback: ''),
      tableName: _firstNonEmpty([
        order['tableName'],
        order['tableNumber'],
        order['tableId'],
      ]),
      guestCount: _firstNonEmpty([
        order['guestCount'],
        order['numberOfGuests'],
        order['partySize'],
      ]),
      carPlateNumber: _firstNonEmpty([
        order['carPlateNumber'],
        order['carPlate'],
        order['vehicleNumber'],
      ]),
      aggregatorName: sourceInfo.isAggregator
          ? sourceInfo.displayName
          : _firstNonEmpty([
              order['aggregatorName'],
              order['aggregatorSource'],
              order['platform'],
            ]),
      aggregatorExternalOrderId: _firstNonEmpty([
        order['aggregatorExternalOrderId'],
        order['externalOrderId'],
        _safeMap(order['externalDelivery'])['externalOrderId'],
      ]),
      aggregatorRiderMode: _prettyText(_firstNonEmpty([
        order['aggregatorRiderMode'],
        order['deliveryHandledBy'],
        order['fulfillmentMode'],
      ])),
      notes: _firstNonEmpty([order['notes'], order['customerNote']]),
      specialInstructions: _firstNonEmpty([
        order['specialInstructions'],
        order['instructions'],
        order['deliveryInstructions'],
      ]),
      subtotal: subtotal,
      discountAmount: discount,
      deliveryCharge: deliveryCharge,
      serviceCharge: serviceCharge,
      totalAmount: totalAmount,
      amountPaid: amountPaid,
      balanceDue: balanceDue,
      changeDue:
          _firstPositiveDouble([order['paymentChange'], order['changeDue']]),
      couponCode: _firstNonEmpty([order['couponCode'], order['promoCode']]),
      itemSavings: itemSavings,
      totalItemCount: totalItemCount,
      items: items,
      payments: payments,
      itemAssignments: _receiptItemAssignments(order),
      currency: branch.currency.trim().isEmpty ? 'QAR' : branch.currency.trim(),
      qrPayload: [
        'Order: $receiptOrderNumber',
        'OrderId: $orderId',
        if (branchId.isNotEmpty) 'Branch: $branchId',
        'Amount: ${totalAmount.toStringAsFixed(2)}',
      ].join('\n'),
    );
  }

  static String _receiptBranchId(Map<String, dynamic> order) {
    final branchIds = _stringList(order['branchIds']);
    if (branchIds.isNotEmpty) return branchIds.first;
    return _firstNonEmpty([
      order['branchId'],
      order['branch_id'],
      order['branch'],
    ]);
  }

  static String _branchAddress(
      Map<String, dynamic>? branchData, Map<String, dynamic> order) {
    if (branchData == null) {
      return _firstNonEmpty([order['branchAddress']], fallback: 'Doha, Qatar');
    }
    final address = _safeMap(branchData['address']);
    return _firstNonEmpty([
      address['formatted'],
      branchData['addressText'],
      branchData['addressLine'],
      address['addressLine'],
      _joinNonEmpty([
        address['street'],
        address['city'],
        address['country'],
      ]),
      _joinNonEmpty([
        branchData['street'],
        branchData['city'],
        branchData['country'],
      ]),
    ], fallback: 'Doha, Qatar');
  }

  static List<_ReceiptItem> _receiptItems(Map<String, dynamic> order) {
    final rawItems = [
      ..._safeList(order['items']).map((item) => (item, false)),
      ..._safeList(order['orderItems'])
          .where((item) => _safeList(order['items']).isEmpty)
          .map((item) => (item, false)),
      ..._safeList(order['cancelledItems']).map((item) => (item, true)),
      ..._safeList(order['voidedItems']).map((item) => (item, true)),
    ];
    final items = <_ReceiptItem>[];
    for (final entry in rawItems) {
      final map = _safeMap(entry.$1);
      if (map.isEmpty) continue;
      final forcedVoided = entry.$2;
      final quantity = _firstPositiveDouble([
        map['quantity'],
        map['qty'],
        map['count'],
        1,
      ]);
      final unitPrice = _firstPositiveDouble([
        map['price'],
        map['unitPrice'],
        map['amount'],
        map['rate'],
      ]);
      final lineTotal = _firstPositiveDouble([
        map['total'],
        map['lineTotal'],
        map['totalPrice'],
        map['amountTotal'],
        unitPrice * quantity,
      ]);
      final originalUnitPrice = _firstPositiveDouble([
        map['originalPrice'],
        map['originalUnitPrice'],
        map['listPrice'],
        unitPrice,
      ]);
      final status =
          _firstNonEmpty([map['status'], map['itemStatus']]).toLowerCase();
      final isVoided = forcedVoided ||
          map['isCancelled'] == true ||
          map['isVoided'] == true ||
          status.contains('cancel') ||
          status.contains('void');
      items.add(_ReceiptItem(
        name: _firstNonEmpty([map['name'], map['itemName']], fallback: 'Item'),
        nameAr:
            _firstNonEmpty([map['name_ar'], map['nameAr'], map['arabicName']]),
        quantity: quantity,
        unitPrice: unitPrice,
        originalUnitPrice:
            originalUnitPrice > unitPrice ? originalUnitPrice : unitPrice,
        lineTotal: isVoided ? 0 : lineTotal,
        originalLineTotal: originalUnitPrice > unitPrice
            ? originalUnitPrice * quantity
            : lineTotal,
        addons: _receiptAddonLines(map),
        notes: _firstNonEmpty([map['notes'], map['specialInstructions']]),
        isVoided: isVoided,
      ));
    }
    return items;
  }

  static List<String> _receiptAddonLines(Map<String, dynamic> item) {
    final lines = <String>[];
    for (final source in [
      item['addons'],
      item['addOns'],
      item['modifiers'],
      item['extras'],
    ]) {
      for (final raw in _safeList(source)) {
        if (raw is String) {
          if (raw.trim().isNotEmpty) lines.add('+ ${raw.trim()}');
          continue;
        }
        final map = _safeMap(raw);
        if (map.isEmpty) continue;
        final name =
            _firstNonEmpty([map['name'], map['title'], map['itemName']]);
        if (name.isEmpty) continue;
        final qty = _firstPositiveDouble([map['quantity'], map['qty'], 1]);
        final price = _firstPositiveDouble(
            [map['price'], map['amount'], map['unitPrice']]);
        final qtyText = qty > 1 ? ' x${_formatQty(qty)}' : '';
        final priceText = price > 0
            ? ' (${AppConstants.currencySymbol.trim()} ${price.toStringAsFixed(2)})'
            : '';
        lines.add('+ $name$qtyText$priceText');
      }
    }
    return lines;
  }

  static List<_ReceiptPayment> _receiptPayments(Map<String, dynamic> order) {
    final payments = <_ReceiptPayment>[];
    for (final raw in _safeList(order['payments'])) {
      final map = _safeMap(raw);
      if (map.isEmpty) continue;
      final amount = _firstPositiveDouble([
        map['appliedAmount'],
        map['amount'],
        map['paidAmount'],
        map['paymentAmount'],
      ]);
      payments.add(_ReceiptPayment(
        method: _prettyText(_firstNonEmpty([
          map['method'],
          map['paymentMethod'],
          map['mode'],
        ], fallback: 'payment')),
        label:
            _firstNonEmpty([map['label'], map['payerName'], map['guestName']]),
        amount: amount,
      ));
    }
    if (payments.isEmpty) {
      final amount = _firstPositiveDouble([
        order['paymentAppliedAmount'],
        order['paymentAmount'],
        order['amountPaid'],
      ]);
      final method = _firstNonEmpty([
        order['paymentMethod'],
        _safeMap(order['payment'])['method'],
      ]);
      if (amount > 0 || method.isNotEmpty) {
        payments.add(_ReceiptPayment(
          method: _prettyText(method.isEmpty ? 'payment' : method),
          label: '',
          amount: amount,
        ));
      }
    }
    return payments;
  }

  static Map<String, _ReceiptSplitAssignment> _receiptItemAssignments(
      Map<String, dynamic> order) {
    final raw = _safeMap(order['itemAssignments']);
    final result = <String, _ReceiptSplitAssignment>{};
    raw.forEach((key, value) {
      final lines = <_ReceiptSplitLine>[];
      double total = 0;
      for (final rawLine in _safeList(value)) {
        final map = _safeMap(rawLine);
        if (map.isEmpty) continue;
        final amount = _firstPositiveDouble(
            [map['amount'], map['total'], map['lineTotal']]);
        total += amount;
        final qty = _firstPositiveDouble([map['qty'], map['quantity'], 1]);
        final name =
            _firstNonEmpty([map['name'], map['itemName']], fallback: 'Item');
        final sharedBy = _firstNonEmpty([map['sharedBy']]);
        lines.add(_ReceiptSplitLine(
          label:
              '${_formatQty(qty)}x $name${sharedBy.isEmpty ? '' : ' (shared ÷$sharedBy)'}',
          amount: amount,
        ));
      }
      if (lines.isNotEmpty) {
        result[key.toString()] =
            _ReceiptSplitAssignment(lines: lines, total: total);
      }
    });
    return result;
  }

  static String _firstNonEmpty(Iterable<dynamic> values,
      {String fallback = ''}) {
    for (final raw in values) {
      final value = raw?.toString().trim() ?? '';
      if (value.isNotEmpty && value.toLowerCase() != 'null') return value;
    }
    return fallback;
  }

  static dynamic _firstNonEmptyValue(Iterable<dynamic> values) {
    for (final raw in values) {
      if (raw == null) continue;
      final value = raw.toString().trim();
      if (value.isNotEmpty && value.toLowerCase() != 'null') return raw;
    }
    return null;
  }

  static double _firstPositiveDouble(Iterable<dynamic> values) {
    for (final raw in values) {
      final value = _safeDouble(raw);
      if (value > 0) return value;
    }
    return 0;
  }

  static double _safeDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString().trim() ?? '') ?? 0;
  }

  static Map<String, dynamic> _safeMap(dynamic value) {
    if (value is Map<String, dynamic>) return Map<String, dynamic>.from(value);
    if (value is Map) {
      return value.map((key, item) => MapEntry(key.toString(), item));
    }
    return <String, dynamic>{};
  }

  static List<dynamic> _safeList(dynamic value) {
    if (value is List) return value;
    if (value is Iterable) return value.toList();
    return const [];
  }

  static List<String> _stringList(dynamic value) {
    return _safeList(value)
        .map((item) => item?.toString().trim() ?? '')
        .where((item) => item.isNotEmpty && item.toLowerCase() != 'null')
        .toSet()
        .toList();
  }

  static DateTime? _dateFromValue(dynamic value) {
    if (value == null) return null;
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(value);
    }
    if (value is num) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    return DateTime.tryParse(value.toString());
  }

  static String _prettyText(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '';
    return trimmed
        .replaceAll('_', ' ')
        .replaceAll('-', ' ')
        .split(RegExp(r'\s+'))
        .map((part) => part.isEmpty
            ? part
            : '${part[0].toUpperCase()}${part.substring(1).toLowerCase()}')
        .join(' ');
  }

  static _ReceiptSourceInfo _receiptSourceInfo(
    Map<String, dynamic> order,
    _ReceiptSourceConfig? sourceConfig,
  ) {
    if (AggregatorService.isAggregatorOrderData(order)) {
      final sourceKey = sourceConfig?.sourceKey.isNotEmpty == true
          ? sourceConfig!.sourceKey
          : AggregatorService.sourceFromOrder(order);
      final display = _firstNonEmpty([
        sourceConfig?.displayName,
        order['aggregatorName'],
        AggregatorService.displayNameForSource(sourceKey, orderData: order),
      ], fallback: 'Aggregator');
      return _ReceiptSourceInfo(
        sourceKey: sourceKey,
        displayName: display,
        badge: display.toUpperCase(),
        arabicLabel: 'طلب من منصة',
        kind: 'aggregator',
        logoUrl: _firstNonEmpty([
          sourceConfig?.logoUrl,
          order['aggregatorLogoUrl'],
          order['aggregatorLogoURL'],
        ]),
      );
    }

    final raw = _firstNonEmpty([
      order['order_source'],
      order['Order_source'],
      order['orderSource'],
      order['source'],
      order['platform'],
    ], fallback: AppConstants.orderSourcePos);
    final normalized = raw.trim().toLowerCase().replaceAll('-', '_');
    if (normalized == AppConstants.orderSourceWebsite ||
        normalized == 'web' ||
        normalized == 'web_app') {
      return const _ReceiptSourceInfo(
        sourceKey: 'website',
        displayName: 'Website',
        badge: 'WEBSITE',
        arabicLabel: 'الموقع الإلكتروني',
        kind: 'website',
        logoUrl: '',
      );
    }
    if (normalized == AppConstants.orderSourceQr || normalized == 'qr_table') {
      return const _ReceiptSourceInfo(
        sourceKey: 'qr_table',
        displayName: 'QR Table',
        badge: 'QR ORDER',
        arabicLabel: 'طلب عبر رمز QR',
        kind: 'qr',
        logoUrl: '',
      );
    }
    if (normalized == AppConstants.orderSourceApp ||
        normalized == 'mobile_app' ||
        normalized == 'customer_app') {
      return const _ReceiptSourceInfo(
        sourceKey: 'app',
        displayName: 'App',
        badge: 'APP ORDER',
        arabicLabel: 'طلب من التطبيق',
        kind: 'app',
        logoUrl: '',
      );
    }
    return const _ReceiptSourceInfo(
      sourceKey: 'pos',
      displayName: 'POS',
      badge: 'POS',
      arabicLabel: 'نقطة البيع',
      kind: 'pos',
      logoUrl: '',
    );
  }

  static String _cleanUserLabel(String value) {
    final trimmed = value.trim();
    if (trimmed.contains('@')) return trimmed.split('@').first;
    return trimmed;
  }

  static String _joinNonEmpty(Iterable<dynamic> values) {
    final seen = <String>{};
    final parts = <String>[];
    for (final raw in values) {
      final value = raw?.toString().trim() ?? '';
      if (value.isEmpty || value.toLowerCase() == 'null') continue;
      if (seen.add(value.toLowerCase())) parts.add(value);
    }
    return parts.join(', ');
  }

  static String _formatQty(double value) {
    if ((value - value.roundToDouble()).abs() < 0.001) {
      return value.round().toString();
    }
    return value
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  static String _safeFilePart(String value) {
    final cleaned = value
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned.isEmpty ? 'order' : cleaned;
  }

  static bool _containsArabic(String value) {
    return RegExp(r'[\u0600-\u06FF]').hasMatch(value);
  }

  /// Print Kitchen Order Ticket (KOT)
  /// Simplified ticket: items + quantities only, no prices, larger fonts
  static Future<void> printKOT(
      BuildContext context, DocumentSnapshot orderDoc) async {
    try {
      await _loadAssets();
      pw.Font? regularFont = _cachedRegularFont;
      pw.Font? arabicFont = _cachedArabicFont;

      final Map<String, dynamic> order =
          Map<String, dynamic>.from(orderDoc.data() as Map);
      final String dailyOrderNumber =
          OrderNumberHelper.getDisplayNumber(order, orderId: orderDoc.id)
              .replaceAll('#', '');

      await _dispatchPrintJob(
          context: context,
          jobName: 'Order_${_safeFilePart(dailyOrderNumber)}_KOT.pdf',
          slot: PrinterSlot.kitchen,
          onLayout: (PdfPageFormat format) async {
        final List<dynamic> rawItems = (order['items'] ?? []) as List<dynamic>;
        final List<dynamic> rawCancelled =
            (order['cancelledItems'] ?? []) as List<dynamic>;

        // Combine active and cancelled items
        final List<Map<String, dynamic>> combinedItems = [
          ...rawItems.map((e) =>
              {...Map<String, dynamic>.from(e as Map), 'isCancelled': false}),
          ...rawCancelled.map((e) =>
              {...Map<String, dynamic>.from(e as Map), 'isCancelled': true}),
        ];

        final items = combinedItems.map((m) {
          final bool isCancelled = m['isCancelled'] == true;
          final String baseName = (m['name'] ?? 'Item').toString();
          final String baseNameAr =
              (m['name_ar'] ?? m['nameAr'] ?? '').toString();

          return {
            'name': (isCancelled ? '$baseName (CANCELLED)' : baseName),
            'name_ar': (isCancelled && baseNameAr.isNotEmpty
                ? '$baseNameAr (ملغاة)'
                : baseNameAr),
            'isCancelled': isCancelled,
            'qty':
                int.tryParse((m['quantity'] ?? m['qty'] ?? '1').toString()) ??
                    1,
            'addons': (m['addons'] as List<dynamic>? ?? []),
          };
        }).toList();

        final DateTime? rawDate = (order['timestamp'] as Timestamp?)?.toDate();
        final DateTime? orderDate =
            rawDate != null ? TimeUtils.getRestaurantTime(rawDate) : null;
        final String formattedTime =
            orderDate != null ? DateFormat('hh:mm a').format(orderDate) : "N/A";

        final String orderType = (order['Order_type'] ?? 'Unknown')
            .toString()
            .toUpperCase()
            .replaceAll('_', ' ');
        final String tableName =
            (order['tableName'] ?? order['tableNumber'] ?? '').toString();
        final String previousTableName =
            (order['previousTableName'] ?? '').toString();
        final String specialInstructions =
            (order['specialInstructions'] ?? order['notes'] ?? '').toString();

        final pdf = pw.Document();
        final pw.TextStyle fontLarge = pw.TextStyle(
            font: regularFont, fontSize: 14, fontWeight: pw.FontWeight.bold);
        final pw.TextStyle fontMed =
            pw.TextStyle(font: regularFont, fontSize: 12);
        final pw.TextStyle fontMedBold = pw.TextStyle(
            font: regularFont, fontSize: 12, fontWeight: pw.FontWeight.bold);
        final pw.TextStyle fontSmall =
            pw.TextStyle(font: regularFont, fontSize: 10);

        // Arabic styles
        final pw.TextStyle fontArLarge = arabicFont != null
            ? pw.TextStyle(
                font: arabicFont, fontSize: 14, fontWeight: pw.FontWeight.bold)
            : fontLarge;
        final pw.TextStyle fontArMedBold = arabicFont != null
            ? pw.TextStyle(
                font: arabicFont, fontSize: 12, fontWeight: pw.FontWeight.bold)
            : fontMedBold;

        pdf.addPage(pw.Page(
            pageFormat: PdfPageFormat.roll80,
            margin: const pw.EdgeInsets.all(10),
            build: (pw.Context context) {
              return pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    // Header
                    pw.Center(
                        child: pw.Text('KITCHEN ORDER TICKET',
                            style: fontLarge.copyWith(fontSize: 16))),
                    pw.Center(child: pw.Text('--- KOT ---', style: fontMed)),
                    pw.SizedBox(height: 8),
                    pw.Divider(thickness: 2),
                    pw.SizedBox(height: 8),

                    // Order info
                    pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text('Order #$dailyOrderNumber', style: fontLarge),
                          pw.Text(formattedTime, style: fontMed),
                        ]),
                    pw.SizedBox(height: 4),
                    pw.Text('Type: $orderType', style: fontMedBold),
                    if (tableName.isNotEmpty)
                      pw.Row(children: [
                        pw.Text('Table: $tableName', style: fontMedBold),
                        if (previousTableName.isNotEmpty) ...[
                          pw.SizedBox(width: 6),
                          pw.Text('<- from $previousTableName',
                              style: fontMed.copyWith(
                                  color: PdfColors.grey700,
                                  fontStyle: pw.FontStyle.italic)),
                        ]
                      ]),
                    pw.SizedBox(height: 8),
                    pw.Divider(thickness: 1),
                    pw.SizedBox(height: 8),

                    // Items - large font, no prices
                    ...items.map((item) {
                      return pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(vertical: 4),
                          child: pw.Row(
                              mainAxisAlignment:
                                  pw.MainAxisAlignment.spaceBetween,
                              children: [
                                pw.Expanded(
                                  child: pw.Column(
                                    crossAxisAlignment:
                                        pw.CrossAxisAlignment.start,
                                    children: [
                                      pw.Text(item['name'].toString(),
                                          style: fontLarge.copyWith(
                                            decoration: item['isCancelled'] ==
                                                    true
                                                ? pw.TextDecoration.lineThrough
                                                : null,
                                            color: item['isCancelled'] == true
                                                ? PdfColors.red
                                                : PdfColors.black,
                                          )),
                                      if (item['name_ar']
                                              .toString()
                                              .isNotEmpty &&
                                          arabicFont != null)
                                        pw.Text(
                                            item['name_ar'].toString(),
                                            style: fontArLarge.copyWith(
                                                fontSize: 12,
                                                decoration:
                                                    item['isCancelled'] == true
                                                        ? pw.TextDecoration
                                                            .lineThrough
                                                        : null,
                                                color:
                                                    item['isCancelled'] == true
                                                        ? PdfColors.red
                                                        : PdfColors.black),
                                            textDirection:
                                                pw.TextDirection.rtl),
                                      if ((item['addons'] as List).isNotEmpty)
                                        ...(item['addons'] as List)
                                            .map((addon) {
                                          final a = Map<String, dynamic>.from(
                                              addon as Map);
                                          final String aName = a['name'] ?? '';
                                          final String aNameAr =
                                              a['name_ar'] ?? '';
                                          return pw.Column(
                                            crossAxisAlignment:
                                                pw.CrossAxisAlignment.start,
                                            children: [
                                              pw.Text("  + $aName",
                                                  style: fontMedBold.copyWith(
                                                      color:
                                                          PdfColors.grey800)),
                                              if (aNameAr.isNotEmpty &&
                                                  arabicFont != null)
                                                pw.Padding(
                                                  padding:
                                                      const pw.EdgeInsets.only(
                                                          left: 10),
                                                  child: pw.Text(aNameAr,
                                                      style: fontArMedBold
                                                          .copyWith(
                                                              fontSize: 10,
                                                              color: PdfColors
                                                                  .grey800),
                                                      textDirection:
                                                          pw.TextDirection.rtl),
                                                ),
                                            ],
                                          );
                                        }),
                                    ],
                                  ),
                                ),
                                pw.Text('x${item['qty']}',
                                    style: fontLarge.copyWith(fontSize: 16)),
                              ]));
                    }),

                    pw.SizedBox(height: 8),
                    pw.Divider(thickness: 1),

                    // Special Instructions
                    if (specialInstructions.isNotEmpty) ...[
                      pw.SizedBox(height: 8),
                      pw.Container(
                          padding: const pw.EdgeInsets.all(8),
                          decoration: pw.BoxDecoration(
                              border: pw.Border.all(
                                  color: PdfColors.grey600, width: 1),
                              borderRadius: pw.BorderRadius.circular(4)),
                          child: pw.Column(
                              crossAxisAlignment: pw.CrossAxisAlignment.start,
                              children: [
                                pw.Text('SPECIAL INSTRUCTIONS:',
                                    style: fontMedBold),
                                pw.SizedBox(height: 4),
                                pw.Text(specialInstructions, style: fontMed),
                              ])),
                    ],

                    pw.SizedBox(height: 12),
                    pw.Center(
                        child: pw.Text(
                            'Total Items: ${items.fold<int>(0, (total, i) => total + (i['qty'] as int))}',
                            style: fontSmall)),
                  ]);
            }));

        return pdf.save();
      });
    } catch (e, st) {
      debugPrint("Error printing KOT: $e $st");
      if (context.mounted) {
        showAppErrorDialog(context, Exception("KOT Print Error: $e"));
      }
    }
  }

  static Future<void> printBulkOrderReceipt(BuildContext context,
      BulkOrder order, Map<String, dynamic>? branchData) async {
    try {
      await _loadAssets();
      pw.Font? arabicFont = _cachedArabicFont;
      pw.Font? regularFont = _cachedRegularFont;

      final pw.ImageProvider? logoImage = await _branchLogoImage(branchData);

      await _dispatchPrintJob(
          context: context,
          jobName: 'Bulk_Order_Receipt_${order.eventName.replaceAll(' ', '_')}',
          slot: PrinterSlot.receipt,
          onLayout: (PdfPageFormat format) async {
            final String formattedDate =
                DateFormat('dd/MM/yyyy hh:mm a').format(order.eventDate);

            String branchName = "MITRAN Restaurant";
            String branchNameAr = "مطعم ميت ران";
            String branchPhone = "";
            String branchAddress = "Doha, Qatar";

            if (branchData != null) {
              branchName = branchData['name'] ?? branchName;
              branchNameAr = branchData['name_ar'] ?? branchNameAr;
              branchPhone = branchData['phone'] ?? "";

              final addressMap =
                  branchData['address'] as Map<String, dynamic>? ?? {};
              final street = addressMap['street'] ?? '';
              final city = addressMap['city'] ?? '';
              branchAddress = (street.isNotEmpty || city.isNotEmpty)
                  ? "$street, $city"
                  : branchAddress;
            }

            final pdf = pw.Document();
            const double fontSizeSmall = 8;
            const double fontSizeRegular = 9;

            final pw.TextStyle fontReg =
                pw.TextStyle(font: regularFont, fontSize: fontSizeRegular);
            final pw.TextStyle fontBold = pw.TextStyle(
                font: regularFont,
                fontSize: fontSizeRegular,
                fontWeight: pw.FontWeight.bold);
            final pw.TextStyle fontSmall =
                pw.TextStyle(font: regularFont, fontSize: fontSizeSmall);

            final pw.TextStyle fontArReg = arabicFont != null
                ? pw.TextStyle(font: arabicFont, fontSize: fontSizeRegular)
                : fontReg;
            final pw.TextStyle fontArBold = arabicFont != null
                ? pw.TextStyle(
                    font: arabicFont,
                    fontSize: fontSizeRegular,
                    fontWeight: pw.FontWeight.bold)
                : fontBold;

            pw.Widget bilingualRow(String en, String ar, String value,
                {bool isBold = false}) {
              return pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(en, style: isBold ? fontBold : fontReg),
                      if (ar.isNotEmpty && arabicFont != null)
                        pw.Text(ar,
                            style: isBold ? fontArBold : fontArReg,
                            textDirection: pw.TextDirection.rtl),
                    ],
                  ),
                  pw.Text(value, style: isBold ? fontBold : fontReg),
                ],
              );
            }

            pdf.addPage(pw.Page(
                pageFormat: PdfPageFormat.roll80,
                margin: const pw.EdgeInsets.all(10),
                build: (pw.Context context) {
                  return pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        if (logoImage != null)
                          pw.Container(
                            height: 50,
                            width: 50,
                            margin: const pw.EdgeInsets.only(bottom: 5),
                            child: pw.Image(logoImage),
                          ),
                        pw.Text(branchName,
                            style: fontBold.copyWith(fontSize: 12)),
                        if (arabicFont != null)
                          pw.Text(branchNameAr,
                              style: fontArBold.copyWith(fontSize: 12),
                              textDirection: pw.TextDirection.rtl),
                        if (branchAddress.isNotEmpty)
                          pw.Text(branchAddress,
                              style: fontReg.copyWith(fontSize: fontSizeSmall),
                              textAlign: pw.TextAlign.center),
                        if (branchPhone.isNotEmpty)
                          pw.Text("Tel: $branchPhone",
                              style: fontReg.copyWith(fontSize: fontSizeSmall)),
                        pw.SizedBox(height: 5),
                        pw.Divider(thickness: 1),
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.center,
                          children: [
                            pw.Text("BULK ORDER RECEIPT",
                                style: fontBold.copyWith(fontSize: 11)),
                          ],
                        ),
                        pw.SizedBox(height: 5),
                        pw.Container(
                            padding: const pw.EdgeInsets.all(5),
                            decoration: pw.BoxDecoration(
                                border: pw.Border.all(color: PdfColors.grey400),
                                borderRadius: pw.BorderRadius.circular(5)),
                            child: pw.Column(children: [
                              bilingualRow("Event Name", "", order.eventName,
                                  isBold: true),
                              pw.SizedBox(height: 2),
                              bilingualRow("Customer", "", order.customerName),
                              if (order.customerPhone != null &&
                                  order.customerPhone!.isNotEmpty) ...[
                                pw.SizedBox(height: 2),
                                bilingualRow("Phone", "", order.customerPhone!),
                              ],
                              pw.SizedBox(height: 2),
                              bilingualRow("Event Date", "", formattedDate),
                              pw.SizedBox(height: 2),
                              bilingualRow(
                                  "Party Size", "", order.partySize.toString()),
                            ])),
                        pw.SizedBox(height: 10),
                        pw.Table(
                            columnWidths: {
                              0: const pw.FlexColumnWidth(4),
                              1: const pw.FlexColumnWidth(1),
                              2: const pw.FlexColumnWidth(2),
                            },
                            border: const pw.TableBorder(
                              bottom: pw.BorderSide(
                                  width: 0.5, color: PdfColors.black),
                            ),
                            children: [
                              pw.TableRow(
                                  decoration: const pw.BoxDecoration(
                                      color: PdfColors.grey200),
                                  children: [
                                    pw.Padding(
                                        padding: const pw.EdgeInsets.all(2),
                                        child:
                                            pw.Text("ITEM", style: fontBold)),
                                    pw.Padding(
                                        padding: const pw.EdgeInsets.all(2),
                                        child: pw.Text("QTY",
                                            style: fontBold,
                                            textAlign: pw.TextAlign.center)),
                                    pw.Padding(
                                        padding: const pw.EdgeInsets.all(2),
                                        child: pw.Text("AMT",
                                            style: fontBold,
                                            textAlign: pw.TextAlign.right)),
                                  ]),
                              ...order.lineItems.map((item) {
                                return pw.TableRow(children: [
                                  pw.Padding(
                                      padding: const pw.EdgeInsets.symmetric(
                                          vertical: 2),
                                      child: pw.Column(
                                          crossAxisAlignment:
                                              pw.CrossAxisAlignment.start,
                                          children: [
                                            pw.Text(item.menuItemName,
                                                style: fontReg),
                                            pw.Text(
                                                "@ ${item.unitPrice.toStringAsFixed(2)}",
                                                style: fontSmall.copyWith(
                                                    color: PdfColors.grey700)),
                                          ])),
                                  pw.Padding(
                                      padding: const pw.EdgeInsets.symmetric(
                                          vertical: 4),
                                      child: pw.Text(item.quantity.toString(),
                                          style: fontReg,
                                          textAlign: pw.TextAlign.center)),
                                  pw.Padding(
                                      padding: const pw.EdgeInsets.symmetric(
                                          vertical: 4),
                                      child: pw.Text(
                                          item.subtotal.toStringAsFixed(2),
                                          style: fontReg,
                                          textAlign: pw.TextAlign.right)),
                                ]);
                              })
                            ]),
                        pw.SizedBox(height: 10),
                        pw.Row(
                            mainAxisAlignment: pw.MainAxisAlignment.end,
                            children: [
                              pw.Container(
                                  width: 150,
                                  child: pw.Column(children: [
                                    bilingualRow("Subtotal", "المجموع",
                                        order.totalAmount.toStringAsFixed(2)),
                                    pw.Divider(thickness: 1),
                                    pw.Row(
                                        mainAxisAlignment:
                                            pw.MainAxisAlignment.spaceBetween,
                                        children: [
                                          pw.Text("TOTAL",
                                              style: fontBold.copyWith(
                                                  fontSize: 14)),
                                          pw.Text(
                                              "${AppConstants.currencySymbol}${order.totalAmount.toStringAsFixed(2)}",
                                              style: fontBold.copyWith(
                                                  fontSize: 14)),
                                        ]),
                                    if (order.advanceDeposit > 0) ...[
                                      pw.SizedBox(height: 4),
                                      bilingualRow("Advance Deposit", "",
                                          "- ${order.advanceDeposit.toStringAsFixed(2)}",
                                          isBold: false),
                                      pw.Divider(thickness: 1),
                                      pw.Row(
                                          mainAxisAlignment:
                                              pw.MainAxisAlignment.spaceBetween,
                                          children: [
                                            pw.Text("BALANCE DUE",
                                                style: fontBold.copyWith(
                                                    fontSize: 12,
                                                    color: PdfColors.red)),
                                            pw.Text(
                                                "${AppConstants.currencySymbol}${order.remainingBalance.toStringAsFixed(2)}",
                                                style: fontBold.copyWith(
                                                    fontSize: 12,
                                                    color: PdfColors.red)),
                                          ]),
                                    ],
                                  ]))
                            ]),
                        pw.SizedBox(height: 15),
                        pw.Row(
                            mainAxisAlignment: pw.MainAxisAlignment.center,
                            crossAxisAlignment: pw.CrossAxisAlignment.center,
                            children: [
                              pw.Text("Thank you!", style: fontBold),
                            ]),
                      ]);
                }));
            return pdf.save();
          });
    } catch (e, st) {
      debugPrint("Error printing bulk order receipt: $e $st");
      if (context.mounted) {
        showAppErrorDialog(context, Exception("Print Error: $e"));
      }
    }
  }

  static Future<void> printBulkOrderKOT(
      BuildContext context, BulkOrder order) async {
    try {
      await _loadAssets();
      pw.Font? regularFont = _cachedRegularFont;

      await _dispatchPrintJob(
          context: context,
          jobName: 'Bulk_Order_KOT_${order.eventName.replaceAll(' ', '_')}',
          slot: PrinterSlot.kitchen,
          onLayout: (PdfPageFormat format) async {
            final pdf = pw.Document();
            final pw.TextStyle fontLarge = pw.TextStyle(
                font: regularFont,
                fontSize: 14,
                fontWeight: pw.FontWeight.bold);
            final pw.TextStyle fontMed =
                pw.TextStyle(font: regularFont, fontSize: 12);
            final pw.TextStyle fontMedBold = pw.TextStyle(
                font: regularFont,
                fontSize: 12,
                fontWeight: pw.FontWeight.bold);
            final pw.TextStyle fontSmall =
                pw.TextStyle(font: regularFont, fontSize: 10);

            final String formattedDate =
                DateFormat('dd/MM/yyyy hh:mm a').format(order.eventDate);

            pdf.addPage(pw.Page(
                pageFormat: PdfPageFormat.roll80,
                margin: const pw.EdgeInsets.all(10),
                build: (pw.Context context) {
                  return pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Center(
                            child: pw.Text('BULK ORDER KOT',
                                style: fontLarge.copyWith(fontSize: 16))),
                        pw.Center(
                            child: pw.Text('--- KITCHEN TICKET ---',
                                style: fontMed)),
                        pw.SizedBox(height: 8),
                        pw.Divider(thickness: 2),
                        pw.SizedBox(height: 8),
                        pw.Text('Event: ${order.eventName}', style: fontLarge),
                        pw.SizedBox(height: 4),
                        pw.Text('Date/Time: $formattedDate',
                            style: fontMedBold),
                        pw.Text('Party Size: ${order.partySize}',
                            style: fontMedBold),
                        pw.SizedBox(height: 8),
                        pw.Divider(thickness: 1),
                        pw.SizedBox(height: 8),
                        ...order.lineItems.map((item) {
                          return pw.Padding(
                              padding:
                                  const pw.EdgeInsets.symmetric(vertical: 4),
                              child: pw.Row(
                                  mainAxisAlignment:
                                      pw.MainAxisAlignment.spaceBetween,
                                  children: [
                                    pw.Expanded(
                                      child: pw.Column(
                                        crossAxisAlignment:
                                            pw.CrossAxisAlignment.start,
                                        children: [
                                          pw.Text(item.menuItemName,
                                              style: fontLarge),
                                          if (item.notes != null &&
                                              item.notes!.isNotEmpty)
                                            pw.Text('Note: ${item.notes}',
                                                style: fontMed.copyWith(
                                                    fontStyle:
                                                        pw.FontStyle.italic)),
                                        ],
                                      ),
                                    ),
                                    pw.Text('x${item.quantity}',
                                        style:
                                            fontLarge.copyWith(fontSize: 16)),
                                  ]));
                        }),
                        pw.SizedBox(height: 8),
                        pw.Divider(thickness: 1),
                        if (order.notes != null && order.notes!.isNotEmpty) ...[
                          pw.SizedBox(height: 8),
                          pw.Container(
                              padding: const pw.EdgeInsets.all(8),
                              decoration: pw.BoxDecoration(
                                  border: pw.Border.all(
                                      color: PdfColors.grey600, width: 1),
                                  borderRadius: pw.BorderRadius.circular(4)),
                              child: pw.Column(
                                  crossAxisAlignment:
                                      pw.CrossAxisAlignment.start,
                                  children: [
                                    pw.Text('EVENT NOTES:', style: fontMedBold),
                                    pw.SizedBox(height: 4),
                                    pw.Text(order.notes!, style: fontMed),
                                  ])),
                        ],
                        pw.SizedBox(height: 12),
                        pw.Center(
                            child: pw.Text(
                                'Total Items: ${order.lineItems.fold<int>(0, (total, i) => total + i.quantity)}',
                                style: fontSmall)),
                      ]);
                }));
            return pdf.save();
          });
    } catch (e, st) {
      debugPrint("Error printing bulk order KOT: $e $st");
      if (context.mounted) {
        showAppErrorDialog(context, Exception("KOT Print Error: $e"));
      }
    }
  }

  /// Print Table QR Code for ordering
  static Future<void> printTableQR(BuildContext context,
      {required String tableName, required String qrUrl}) async {
    try {
      await _loadAssets();
      pw.Font? regularFont = _cachedRegularFont;

      final pw.ImageProvider? logoImage = _cachedLogo != null
          ? pw.MemoryImage(_cachedLogo!.buffer.asUint8List(
              _cachedLogo!.offsetInBytes, _cachedLogo!.lengthInBytes))
          : null;

      await _dispatchPrintJob(
          context: context,
          jobName: "QR_${tableName.replaceAll(' ', '_')}",
          slot: PrinterSlot.receipt,
          onLayout: (PdfPageFormat format) async {
            final pdf = pw.Document();
            pdf.addPage(pw.Page(
                pageFormat: PdfPageFormat.roll80,
                margin: const pw.EdgeInsets.all(10),
                build: (pw.Context context) {
                  return pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.center,
                      children: [
                        if (logoImage != null)
                          pw.Container(
                            height: 50,
                            width: 50,
                            margin: const pw.EdgeInsets.only(bottom: 10),
                            child: pw.Image(logoImage),
                          ),
                        pw.Text("ORDER FROM YOUR PHONE",
                            style: pw.TextStyle(
                                font: regularFont,
                                fontSize: 10,
                                fontWeight: pw.FontWeight.bold)),
                        pw.SizedBox(height: 10),
                        pw.Container(
                          width: 140,
                          height: 140,
                          child: pw.BarcodeWidget(
                            barcode: pw.Barcode.qrCode(),
                            data: qrUrl,
                            drawText: false,
                          ),
                        ),
                        pw.SizedBox(height: 10),
                        pw.Text(tableName,
                            style: pw.TextStyle(
                                font: regularFont,
                                fontSize: 16,
                                fontWeight: pw.FontWeight.bold)),
                        pw.SizedBox(height: 5),
                        pw.Text("Scan to view menu & order",
                            style:
                                pw.TextStyle(font: regularFont, fontSize: 9)),
                        pw.SizedBox(height: 2),
                        pw.Text("www.mitran-restaurant.com",
                            style: pw.TextStyle(
                                font: regularFont,
                                fontSize: 7,
                                color: PdfColors.grey700)),
                      ]);
                }));
            return pdf.save();
          });
    } catch (e) {
      debugPrint("🔴 Error printing QR: $e");
      if (context.mounted) {
        showAppErrorDialog(context, Exception("Print Error: $e"));
      }
    }
  }
}

class _ReceiptBranchInfo {
  final String id;
  final String name;
  final String nameAr;
  final String brand;
  final String phone;
  final String email;
  final String address;
  final String currency;

  const _ReceiptBranchInfo({
    required this.id,
    required this.name,
    required this.nameAr,
    required this.brand,
    required this.phone,
    required this.email,
    required this.address,
    required this.currency,
  });
}

class _ReceiptSourceConfig {
  final String sourceKey;
  final String displayName;
  final String logoUrl;

  const _ReceiptSourceConfig({
    required this.sourceKey,
    required this.displayName,
    required this.logoUrl,
  });
}

class _ReceiptSourceInfo {
  final String sourceKey;
  final String displayName;
  final String badge;
  final String arabicLabel;
  final String kind;
  final String logoUrl;

  const _ReceiptSourceInfo({
    required this.sourceKey,
    required this.displayName,
    required this.badge,
    required this.arabicLabel,
    required this.kind,
    required this.logoUrl,
  });

  bool get isAggregator => kind == 'aggregator';
}

class _ReceiptItem {
  final String name;
  final String nameAr;
  final double quantity;
  final double unitPrice;
  final double originalUnitPrice;
  final double lineTotal;
  final double originalLineTotal;
  final List<String> addons;
  final String notes;
  final bool isVoided;

  const _ReceiptItem({
    required this.name,
    required this.nameAr,
    required this.quantity,
    required this.unitPrice,
    required this.originalUnitPrice,
    required this.lineTotal,
    required this.originalLineTotal,
    required this.addons,
    required this.notes,
    required this.isVoided,
  });
}

class _ReceiptPayment {
  final String method;
  final String label;
  final double amount;

  const _ReceiptPayment({
    required this.method,
    required this.label,
    required this.amount,
  });
}

class _ReceiptSplitLine {
  final String label;
  final double amount;

  const _ReceiptSplitLine({
    required this.label,
    required this.amount,
  });
}

class _ReceiptSplitAssignment {
  final List<_ReceiptSplitLine> lines;
  final double total;

  const _ReceiptSplitAssignment({
    required this.lines,
    required this.total,
  });
}

class _ReceiptData {
  final String orderId;
  final String shortOrderId;
  final String orderNumber;
  final _ReceiptBranchInfo branch;
  final String dateText;
  final String timeText;
  final String orderType;
  final String orderSource;
  final String sourceKey;
  final String sourceKind;
  final String sourceBadge;
  final String sourceArabicLabel;
  final String sourceLogoUrl;
  final String orderStatus;
  final String paymentStatus;
  final String paymentMethod;
  final String createdBy;
  final String registerSessionId;
  final String customerName;
  final String customerPhone;
  final String customerEmail;
  final String deliveryAddress;
  final String tableName;
  final String guestCount;
  final String carPlateNumber;
  final String aggregatorName;
  final String aggregatorExternalOrderId;
  final String aggregatorRiderMode;
  final String notes;
  final String specialInstructions;
  final double subtotal;
  final double discountAmount;
  final double deliveryCharge;
  final double serviceCharge;
  final double totalAmount;
  final double amountPaid;
  final double balanceDue;
  final double changeDue;
  final String couponCode;
  final double itemSavings;
  final double totalItemCount;
  final List<_ReceiptItem> items;
  final List<_ReceiptPayment> payments;
  final Map<String, _ReceiptSplitAssignment> itemAssignments;
  final String currency;
  final String qrPayload;

  const _ReceiptData({
    required this.orderId,
    required this.shortOrderId,
    required this.orderNumber,
    required this.branch,
    required this.dateText,
    required this.timeText,
    required this.orderType,
    required this.orderSource,
    required this.sourceKey,
    required this.sourceKind,
    required this.sourceBadge,
    required this.sourceArabicLabel,
    required this.sourceLogoUrl,
    required this.orderStatus,
    required this.paymentStatus,
    required this.paymentMethod,
    required this.createdBy,
    required this.registerSessionId,
    required this.customerName,
    required this.customerPhone,
    required this.customerEmail,
    required this.deliveryAddress,
    required this.tableName,
    required this.guestCount,
    required this.carPlateNumber,
    required this.aggregatorName,
    required this.aggregatorExternalOrderId,
    required this.aggregatorRiderMode,
    required this.notes,
    required this.specialInstructions,
    required this.subtotal,
    required this.discountAmount,
    required this.deliveryCharge,
    required this.serviceCharge,
    required this.totalAmount,
    required this.amountPaid,
    required this.balanceDue,
    required this.changeDue,
    required this.couponCode,
    required this.itemSavings,
    required this.totalItemCount,
    required this.items,
    required this.payments,
    required this.itemAssignments,
    required this.currency,
    required this.qrPayload,
  });
}
