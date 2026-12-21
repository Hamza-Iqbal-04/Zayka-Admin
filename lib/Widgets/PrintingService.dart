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
import '../services/pos/pos_order_lifecycle.dart';
import '../services/print/printer_config_service.dart';
import '../utils/order_address_formatter.dart';
import '../utils/safe_web_map.dart';

enum KotTicketType {
  initial,
  addOn,
  cancel,
  modify,
  reprint,
}

/// Internal job definition for FIFO sequential printing
class _PrintJob {
  final String id;
  final String jobName;
  final PrinterSlot slot;
  final Future<Uint8List> Function(PdfPageFormat format) onLayout;
  final BuildContext? context;
  final Completer<bool> completer;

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

  // ── Central Print Deduplication Ledger (Petpooja-Grade Idempotency) ────────
  static final Map<String, DateTime> _recentPrintJobs = {};
  static final Set<String> _inFlightKotJobs = {};
  static final Map<String, DateTime> _recentReceiptJobs = {};
  static final Set<String> _inFlightReceiptJobs = {};

  // Petpooja-grade dedup window — must exceed the KDS auto-accept deadline
  // (20s from order creation) plus any network/processing lag so that the
  // 2-second polling timer and the notification 15s timer cannot both fire
  // a KOT after the POS-submit print already ran.
  static const Duration defaultKotDebounceWindow = Duration(seconds: 60);
  static const Duration defaultReceiptDebounceWindow = Duration(seconds: 4);

  /// Key format: KOT_{orderId}_R{round}
  static String getKotJobKey(String orderId, {int? round}) {
    final cleanId = orderId.trim();
    final effectiveRound = (round != null && round > 1) ? round : 1;
    return 'KOT_${cleanId}_R$effectiveRound';
  }

  /// Checks if a KOT print was dispatched within the debounce window
  static bool hasRecentlyPrintedKot(String orderId, {int? round, Duration? window}) {
    if (orderId.trim().isEmpty) return false;
    final key = getKotJobKey(orderId, round: round);
    if (_inFlightKotJobs.contains(key)) return true;
    final lastTime = _recentPrintJobs[key];
    if (lastTime == null) return false;
    final effectiveWindow = window ?? defaultKotDebounceWindow;
    final isRecent = DateTime.now().difference(lastTime) < effectiveWindow;
    if (!isRecent) {
      _recentPrintJobs.remove(key);
    }
    return isRecent;
  }

  /// Manually or automatically records a KOT print into the central deduplication ledger
  static void recordKotPrinted(String orderId, {int? round}) {
    if (orderId.trim().isEmpty) return;
    final key = getKotJobKey(orderId, round: round);
    _recentPrintJobs[key] = DateTime.now();
    _pruneExpiredPrintJobs();
  }

  /// Clears the recent print record so a re-print or retry can occur if needed
  static void clearKotPrintedRecord(String orderId, {int? round}) {
    if (orderId.trim().isEmpty) return;
    final key = getKotJobKey(orderId, round: round);
    _recentPrintJobs.remove(key);
  }

  /// Automatically prints the customer receipt/bill after POS payment when
  /// `PrinterConfigService.instance.autoPrintReceiptOnPayment` is enabled.
  static Future<bool> autoPrintReceiptAfterPayment(
    BuildContext context, {
    String? orderId,
    DocumentSnapshot? orderDoc,
    bool showFeedback = false,
  }) async {
    if (!PrinterConfigService.instance.autoPrintReceiptOnPayment) {
      return false;
    }
    if (!context.mounted) return false;
    try {
      DocumentSnapshot? targetDoc = orderDoc;
      final cleanId = (orderId ?? orderDoc?.id ?? '').trim();
      if ((targetDoc == null || !targetDoc.exists) && cleanId.isNotEmpty) {
        for (int i = 0; i < 15; i++) {
          final snap = await FirebaseFirestore.instance
              .collection(AppConstants.collectionOrders)
              .doc(cleanId)
              .get();
          if (snap.exists) {
            targetDoc = snap;
            break;
          }
          await Future.delayed(const Duration(milliseconds: 250));
        }
      }
      if (targetDoc == null || !targetDoc.exists || !context.mounted) {
        return false;
      }
      await printReceipt(context, targetDoc);
      if (showFeedback && context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('Customer bill printed automatically'),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return true;
    } catch (e) {
      debugPrint('⚠️ [PrintingService] Auto-print receipt after payment failed: $e');
      return false;
    }
  }

  /// Checks if a Receipt print was dispatched within the debounce window or is in flight
  static bool hasRecentlyPrintedReceipt(String orderId, {Duration? window}) {
    final cleanId = orderId.trim();
    if (cleanId.isEmpty) return false;
    if (_inFlightReceiptJobs.contains(cleanId)) return true;
    final lastTime = _recentReceiptJobs[cleanId];
    if (lastTime == null) return false;
    final effectiveWindow = window ?? defaultReceiptDebounceWindow;
    final isRecent = DateTime.now().difference(lastTime) < effectiveWindow;
    if (!isRecent) {
      _recentReceiptJobs.remove(cleanId);
    }
    return isRecent;
  }

  static void recordReceiptPrinted(String orderId) {
    final cleanId = orderId.trim();
    if (cleanId.isEmpty) return;
    _recentReceiptJobs[cleanId] = DateTime.now();
  }

  static void clearReceiptPrintedRecord(String orderId) {
    final cleanId = orderId.trim();
    if (cleanId.isEmpty) return;
    _recentReceiptJobs.remove(cleanId);
  }

  static void _pruneExpiredPrintJobs() {
    if (_recentPrintJobs.length <= 100) return;
    final now = DateTime.now();
    _recentPrintJobs.removeWhere((_, time) =>
        now.difference(time) > const Duration(minutes: 5));
  }

  // ── Sequential FIFO Print Queue ─────────────────────────────────────────────
  static final List<_PrintJob> _printQueue = [];
  static bool _isQueueProcessing = false;

  /// Internal dispatcher: Enqueues jobs into FIFO queue for serialized, thread-safe execution
  static Future<bool> _dispatchPrintJob({
    required BuildContext? context,
    required String jobName,
    required PrinterSlot slot,
    required Future<Uint8List> Function(PdfPageFormat format) onLayout,
  }) {
    final completer = Completer<bool>();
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
        final ok = await _executeSinglePrintJob(job);
        if (!job.completer.isCompleted) {
          job.completer.complete(ok);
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

  static Future<bool> _executeSinglePrintJob(_PrintJob job) async {
    final config = PrinterConfigService.instance;
    final targetPrinterName = config.getPrinterName(job.slot);

    // 1. QoreHardware Agent: Zero-dialog silent printing across multiple printers
    if (config.isAgentConnected &&
        targetPrinterName != null &&
        targetPrinterName.trim().isNotEmpty) {
      debugPrint(
          '🖨️ [PrintingService] Silent QoreHardware Agent printing to $targetPrinterName (${job.slot.name})');
      try {
        final pdfBytes = await job.onLayout(config.pdfPageFormat);
        final success = await config.printViaAgent(
          printerName: targetPrinterName.trim(),
          pdfBytes: pdfBytes,
          jobName: job.jobName,
        );
        if (success) {
          debugPrint(
              '✅ [PrintingService] QoreHardware success for ${job.jobName} -> $targetPrinterName');
          return true;
        }
      } catch (e) {
        debugPrint(
            '⚠️ [PrintingService] QoreHardware failed: $e. Falling back to browser dialog...');
      }
    }

    final isSilent = config.isSilentEnabled(job.slot);
    final isConfigured = config.isConfigured(job.slot);

    if (isSilent && isConfigured) {
      final targetPrinter = await config.resolvePrinter(job.slot);
      if (targetPrinter != null) {
        debugPrint(
            '🖨️ [PrintingService] Silent printing to ${targetPrinter.name} (${job.slot.name})');
        final success = await Printing.directPrintPdf(
          printer: targetPrinter,
          onLayout: job.onLayout,
          name: job.jobName,
        );
        if (!success) {
          debugPrint(
              '⚠️ [PrintingService] directPrintPdf returned false for ${targetPrinter.name}');
        }
        return success;
      } else {
        // Configured printer is missing / offline - DO NOT fall back to printers.first
        final configuredName =
            config.getPrinterName(job.slot) ?? 'Configured Printer';
        final slotLabel =
            job.slot == PrinterSlot.receipt ? 'Receipt' : 'Kitchen';
        debugPrint(
            '⚠️ [PrintingService] $slotLabel Printer "$configuredName" is offline or not found.');
        _notifyPrinterOffline(
            job.context, slotLabel, configuredName, job.jobName, job.onLayout);
        return false;
      }
    }

    // Interactive fallback: Shows system print dialog
    debugPrint('🖨️ [PrintingService] Interactive layout print: ${job.jobName}');
    return await Printing.layoutPdf(
      name: job.jobName,
      onLayout: job.onLayout,
      format: config.pdfPageFormat,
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
                Printing.layoutPdf(
                  name: jobName,
                  onLayout: onLayout,
                  format: PrinterConfigService.instance.pdfPageFormat,
                );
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
        final is58 = PrinterConfigService.instance.paperSize == ThermalPaperSize.roll58;
        final rollWidth = (is58 ? 48.0 : 70.0) * PdfPageFormat.mm;
        // Enforce a portrait height (at least 130mm) so the browser PDF engine guarantees Portrait orientation
        final rollHeight = 130.0 * PdfPageFormat.mm;
        final pageFormat = PdfPageFormat(rollWidth, rollHeight);

        pdf.addPage(
          pw.Page(
            pageFormat: pageFormat,
            margin: const pw.EdgeInsets.fromLTRB(4, 6, 4, 6),
            build: (pw.Context ctx) {
              return pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  pw.Text('CHOWKING POS TEST PRINT',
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
                      'Format: ${is58 ? "58mm Roll" : "80mm Roll"}',
                      style: const pw.TextStyle(fontSize: 8)),
                  pw.SizedBox(height: 12),
                  pw.Divider(thickness: 1),
                  pw.SizedBox(height: 6),
                  pw.Text('*** TEST OK ***',
                      style: pw.TextStyle(
                          fontSize: 10, fontWeight: pw.FontWeight.bold)),
                  pw.SizedBox(height: 6),
                  pw.Text('Powered by QORE ERP',
                      style: const pw.TextStyle(fontSize: 8)),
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
        _cachedLogo = await rootBundle.load("assets/chowking.webp");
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
    final initialData = _safeMap(orderDoc.data());
    if (_hasPrintableOrderNumber(initialData)) {
      return orderDoc;
    }

    for (int attempt = 0; attempt < 6; attempt++) {
      await Future.delayed(const Duration(milliseconds: 500));
      final refreshed =
          await orderDoc.reference.get().timeout(AppConstants.firestoreTimeout);
      final refreshedData = _safeMap(refreshed.data());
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
      BuildContext context, DocumentSnapshot orderDoc,
      {bool forceReprint = false}) async {
    final cleanId = orderDoc.id.trim();
    if (!forceReprint && cleanId.isNotEmpty) {
      if (_inFlightReceiptJobs.contains(cleanId) ||
          hasRecentlyPrintedReceipt(cleanId)) {
        debugPrint(
            '🖨️ [PrintingService] Suppressed duplicate receipt print for order $cleanId');
        return;
      }
    }
    if (cleanId.isNotEmpty) {
      _inFlightReceiptJobs.add(cleanId);
      recordReceiptPrinted(cleanId);
    }

    try {
      await _loadAssets();
      final resolvedOrderDoc = await _resolvePrintableOrderDoc(orderDoc);
      final rawData = resolvedOrderDoc.data();
      final order = _safeMap(rawData);
      final isDuplicate = (order['receiptPrinted'] == true) ||
          (order['printCount'] is num && (order['printCount'] as num) > 0);
      final branchData = await _branchDataForOrder(order);
      final sourceConfig = await _sourceConfigForOrder(order);
      final receipt = _buildReceiptData(
        order: order,
        orderId: resolvedOrderDoc.id,
        branchData: branchData,
        sourceConfig: sourceConfig,
      );

      // Order receipts use Chowking logo fallback if branch logo is missing
      final logoImage = await _branchLogoImage(
        branchData,
        fallbackToAsset: true,
      );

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
            bool bold = true,
            PdfColor? color,
            pw.FontStyle? fontStyle,
          }) {
            final useArabic = arabicFont != null && _containsArabic(value);
            return pw.TextStyle(
              font: useArabic ? arabicFont : regularFont,
              fontFallback: [
                if (arabicFont != null) arabicFont,
                if (regularFont != null) regularFont,
              ],
              fontSize: size,
              color: PdfColors.black,
              fontStyle: fontStyle,
              fontWeight: pw.FontWeight.bold,
            );
          }

          final fontSmall = pw.TextStyle(
            font: regularFont,
            fontFallback: [if (arabicFont != null) arabicFont],
            fontSize: 7.8,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.black,
          );
          final fontReg = pw.TextStyle(
            font: regularFont,
            fontFallback: [if (arabicFont != null) arabicFont],
            fontSize: 8.5,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.black,
          );
          final fontBold = pw.TextStyle(
            font: regularFont,
            fontFallback: [if (arabicFont != null) arabicFont],
            fontSize: 9.0,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.black,
          );
          final fontArSmall = arabicFont == null
              ? fontSmall
              : pw.TextStyle(
                  font: arabicFont,
                  fontFallback: [if (regularFont != null) regularFont],
                  fontSize: 7.8,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.black,
                );
          final fontArBold = arabicFont == null
              ? fontBold
              : pw.TextStyle(
                  font: arabicFont,
                  fontFallback: [if (regularFont != null) regularFont],
                  fontSize: 8.8,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.black,
                );

          String money(double amount) =>
              '${receipt.currency} ${amount.toStringAsFixed(2)}';

          pw.Widget text(
            String value, {
            double size = 9,
            bool bold = true,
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

          pw.Widget divider({double thickness = 0.8}) => pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 3),
                child: pw.Container(
                  width: double.infinity,
                  height: thickness,
                  color: PdfColors.black,
                ),
              );

          pw.Widget sectionTitle(String title, String arabic) => pw.Padding(
                padding: const pw.EdgeInsets.only(top: 4, bottom: 2),
                child: pw.Row(children: [
                  pw.Expanded(child: pw.Divider(color: PdfColors.black)),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 4),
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
                    const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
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
                padding: const pw.EdgeInsets.only(bottom: 2),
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
              padding: const pw.EdgeInsets.only(bottom: 1.5),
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
                0: pw.FlexColumnWidth(0.9),
                1: pw.FlexColumnWidth(4.2),
                2: pw.FlexColumnWidth(1.7),
              },
              border: const pw.TableBorder(
                bottom: pw.BorderSide(width: 0.5, color: PdfColors.black),
              ),
              children: [
                pw.TableRow(
                  children: [
                    pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(
                            vertical: 2, horizontal: 1),
                        child: text('QTY', bold: true, size: 8.5)),
                    pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(
                            vertical: 2, horizontal: 1),
                        child: text('ITEM / الصنف', bold: true, size: 8.5)),
                    pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(
                            vertical: 2, horizontal: 1),
                        child: text('AMT',
                            bold: true, size: 8.5, align: pw.TextAlign.right)),
                  ],
                ),
                ...receipt.items.map((item) {
                  final hasDiscount =
                      item.originalUnitPrice > item.unitPrice && !item.isVoided;
                  return pw.TableRow(children: [
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(vertical: 4),
                      child: text(_formatQty(item.quantity),
                          size: 9.0, bold: true, align: pw.TextAlign.left),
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
                                    style: style('', size: 6.5, bold: true)
                                        .copyWith(color: PdfColors.red700)),
                              ),
                            pw.Expanded(
                              child: text(item.name,
                                  size: 9.2,
                                  bold: true,
                                  color: item.isVoided
                                      ? PdfColors.red700
                                      : PdfColors.black,
                                  maxLines: 3),
                            ),
                          ]),
                          if (item.nameAr.isNotEmpty)
                            text(item.nameAr,
                                size: 8.8, bold: true, maxLines: 2),
                          text('@ ${money(item.unitPrice)}',
                              size: 8.0,
                              bold: true,
                              color: PdfColors.black),
                          if (hasDiscount)
                            text('Original @ ${money(item.originalUnitPrice)}',
                                size: 7.8,
                                bold: true,
                                color: PdfColors.black,
                                fontStyle: pw.FontStyle.italic),
                          for (final addon in item.addons)
                            text(addon.startsWith('+') ? addon : '+ $addon',
                                size: 8.0,
                                bold: true,
                                color: PdfColors.black),
                          if (item.notes.isNotEmpty)
                            text('Note: ${item.notes}',
                                size: 8.0,
                                bold: true,
                                color: PdfColors.black,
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
                                color: PdfColors.black,
                              ),
                              textAlign: pw.TextAlign.right,
                            ),
                          text(money(item.lineTotal),
                              size: 9.2,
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
                  bold: true, hideEmpty: false),
              bilingualRow(
                  'Subtotal', 'المجموع الفرعي', money(receipt.subtotal),
                  bold: true, hideEmpty: false),
            ];
            if (receipt.itemSavings > 0.01) {
              rows.add(bilingualRow('Item Disc.', 'خصم الصنف',
                  '- ${money(receipt.itemSavings)}',
                  bold: true));
            }
            if (receipt.discountAmount > 0.01) {
              rows.add(bilingualRow(
                  'Discount', 'الخصم', '- ${money(receipt.discountAmount)}',
                  bold: true));
            }
            if (receipt.couponCode.isNotEmpty) {
              rows.add(bilingualRow(
                  'Coupon', 'القسيمة', receipt.couponCode.toUpperCase(),
                  bold: true));
            }
            if (receipt.taxAmount > 0.01) {
              final taxLabel = receipt.taxPercent != null && receipt.taxPercent! > 0
                  ? 'Tax (${_formatQty(receipt.taxPercent!)}%)'
                  : 'Tax / VAT';
              rows.add(bilingualRow(
                  taxLabel, 'الضريبة', money(receipt.taxAmount),
                  bold: true));
            }
            if (receipt.deliveryCharge > 0.01) {
              rows.add(bilingualRow('Delivery Fee', 'رسوم التوصيل',
                  money(receipt.deliveryCharge),
                  bold: true));
            }
            if (receipt.serviceCharge > 0.01) {
              rows.add(bilingualRow(
                  'Service Fee', 'رسوم الخدمة', money(receipt.serviceCharge),
                  bold: true));
            }
            rows.add(pw.Divider(thickness: 1.2));
            rows.add(bilingualRow(
                'TOTAL', 'الإجمالي', money(receipt.totalAmount),
                bold: true, hideEmpty: false, valueColor: PdfColors.black));

            final isPaid =
                receipt.paymentStatus.toLowerCase().contains('paid') ||
                    receipt.amountPaid >= receipt.totalAmount - 0.01;

            if (isPaid) {
              if (receipt.payments.length > 1 || receipt.isSplitBill) {
                final displayMethod = (receipt.paymentMethod.isNotEmpty &&
                        receipt.paymentMethod.toLowerCase() != 'split')
                    ? receipt.paymentMethod
                    : 'Split Payment';
                rows.add(bilingualRow(
                    'Paid ($displayMethod)',
                    'المدفوع',
                    money(receipt.amountPaid),
                    bold: true,
                    hideEmpty: false));
                for (final p in receipt.payments) {
                  final personLabel =
                      p.label.isNotEmpty ? p.label : p.method;
                  final methodDetail = p.isWallet && p.walletPoints != null
                      ? '${p.method} (${p.walletPoints} pts)'
                      : (p.label.isNotEmpty && p.label != p.method ? p.method : '');
                  final displayLabel = methodDetail.isNotEmpty
                      ? '  • $personLabel ($methodDetail)'
                      : '  • $personLabel';
                  final displayAmount = money(p.appliedAmount > 0
                      ? p.appliedAmount
                      : p.amount);
                  rows.add(
                    pw.Padding(
                      padding: const pw.EdgeInsets.only(bottom: 1.5),
                      child: pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Expanded(
                            child: pw.Text(displayLabel,
                                style: fontSmall.copyWith(fontSize: 7.5)),
                          ),
                          pw.Text(displayAmount,
                              style: fontSmall.copyWith(
                                  fontSize: 7.5,
                                  fontWeight: pw.FontWeight.bold)),
                        ],
                      ),
                    ),
                  );
                }
              } else if (receipt.hasWalletPayment) {
                final walletPts = receipt.totalWalletPoints > 0
                    ? ' (${receipt.totalWalletPoints} pts)'
                    : '';
                rows.add(bilingualRow(
                    'Paid (Wallet$walletPts)',
                    'المدفوع بالمحفظة',
                    money(receipt.amountPaid),
                    bold: true,
                    hideEmpty: false));
              } else {
                final payMethod = receipt.paymentMethod.isNotEmpty
                    ? receipt.paymentMethod
                    : 'Cash';
                rows.add(bilingualRow(
                    'Paid ($payMethod)',
                    'المدفوع',
                    money(receipt.amountPaid),
                    bold: true,
                    hideEmpty: false));
              }
            } else {
              rows.add(bilingualRow(
                  'Amount Due', 'المبلغ المستحق', money(receipt.balanceDue),
                  bold: true, hideEmpty: false));
              if (receipt.amountPaid > 0.01) {
                rows.add(bilingualRow(
                    'Paid so far', 'المدفوع حتى الآن', money(receipt.amountPaid),
                    bold: false));
                if (receipt.payments.isNotEmpty) {
                  for (final p in receipt.payments) {
                    final personLabel =
                        p.label.isNotEmpty ? p.label : p.method;
                    final methodDetail = p.isWallet && p.walletPoints != null
                        ? '${p.method} (${p.walletPoints} pts)'
                        : (p.label.isNotEmpty && p.label != p.method ? p.method : '');
                    final displayLabel = methodDetail.isNotEmpty
                        ? '  • $personLabel ($methodDetail)'
                        : '  • $personLabel';
                    final displayAmount = money(p.appliedAmount > 0
                        ? p.appliedAmount
                        : p.amount);
                    rows.add(
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(bottom: 1.5),
                        child: pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          children: [
                            pw.Expanded(
                              child: pw.Text(displayLabel,
                                  style: fontSmall.copyWith(fontSize: 7.5)),
                            ),
                            pw.Text(displayAmount,
                                style: fontSmall.copyWith(
                                    fontSize: 7.5,
                                    fontWeight: pw.FontWeight.bold)),
                          ],
                        ),
                      ),
                    );
                  }
                }
              }
            }
            if (receipt.changeDue > 0.01) {
              rows.add(bilingualRow(
                  'Change', 'الباقي', money(receipt.changeDue),
                  bold: true));
            }
            if (receipt.paymentRef.isNotEmpty) {
              rows.add(pw.Padding(
                padding: const pw.EdgeInsets.only(top: 2),
                child: bilingualRow(
                    'Ref / Txn', 'المرجع', receipt.paymentRef,
                    bold: false),
              ));
            }
            return pw.Container(
              width: double.infinity,
              child: pw.Column(children: rows),
            );
          }

          pw.Widget splitBox() {
            final hasAssignments = receipt.itemAssignments.isNotEmpty;
            final isSplitPayments = receipt.payments.length > 1 || receipt.isSplitBill;

            if (!hasAssignments && !isSplitPayments) {
              return pw.SizedBox.shrink();
            }

            final title =
                hasAssignments ? 'PAY BY DISH' : 'SPLIT BILL';
            final arabicTitle =
                hasAssignments ? 'الدفع حسب الصنف' : 'تقسيم الفاتورة';

            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                sectionTitle(title, arabicTitle),
                detailsBox([
                  if (hasAssignments) ...[
                    for (final entry in receipt.itemAssignments.entries) ...[
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(top: 2, bottom: 1),
                        child: pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          children: [
                            pw.Expanded(
                              child: pw.Row(
                                children: [
                                  pw.Text(entry.key, style: fontBold),
                                  if (entry.value.paymentMethod.isNotEmpty) ...[
                                    pw.SizedBox(width: 4),
                                    pw.Container(
                                      padding: const pw.EdgeInsets.symmetric(
                                          horizontal: 3, vertical: 0.5),
                                      decoration: pw.BoxDecoration(
                                        border: pw.Border.all(
                                            color: PdfColors.black, width: 0.5),
                                        borderRadius:
                                            pw.BorderRadius.circular(2),
                                      ),
                                      child: pw.Text(
                                        entry.value.isWallet &&
                                                entry.value.walletPoints != null
                                            ? 'Wallet (${entry.value.walletPoints} pts)'
                                            : entry.value.paymentMethod,
                                        style: fontSmall.copyWith(fontSize: 6.8),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            pw.Text(
                              money(entry.value.paidAmount > 0
                                  ? entry.value.paidAmount
                                  : entry.value.total),
                              style: fontBold,
                            ),
                          ],
                        ),
                      ),
                      for (final line in entry.value.lines)
                        pw.Padding(
                          padding: const pw.EdgeInsets.only(left: 6, bottom: 1),
                          child: pw.Row(
                            mainAxisAlignment:
                                pw.MainAxisAlignment.spaceBetween,
                            children: [
                              pw.Expanded(
                                child: pw.Text(
                                  line.label,
                                  style: fontSmall.copyWith(fontSize: 7.5),
                                  maxLines: 2,
                                ),
                              ),
                              pw.Text(
                                money(line.amount),
                                style: fontSmall.copyWith(fontSize: 7.5),
                              ),
                            ],
                          ),
                        ),
                      if (entry.value.change > 0.01)
                        pw.Padding(
                          padding:
                              const pw.EdgeInsets.only(left: 6, bottom: 1.5),
                          child: pw.Text(
                            'Change: ${money(entry.value.change)}',
                            style: fontSmall.copyWith(fontSize: 7.0),
                          ),
                        ),
                    ],
                  ] else ...[
                    for (final p in receipt.payments) ...[
                      pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
                        child: pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                          children: [
                            pw.Expanded(
                              child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text(
                                    p.label.isNotEmpty ? p.label : p.method,
                                    style: fontBold,
                                  ),
                                  if (p.label.isNotEmpty)
                                    pw.Text(
                                      p.isWallet && p.walletPoints != null
                                          ? '${p.method} (${p.walletPoints} pts)'
                                          : p.method,
                                      style: fontSmall.copyWith(fontSize: 7.0),
                                    ),
                                ],
                              ),
                            ),
                            pw.Column(
                              crossAxisAlignment: pw.CrossAxisAlignment.end,
                              children: [
                                pw.Text(
                                  money(p.appliedAmount > 0
                                      ? p.appliedAmount
                                      : p.amount),
                                  style: fontBold,
                                ),
                                if (p.change > 0.01)
                                  pw.Text(
                                    'Change: ${money(p.change)}',
                                    style: fontSmall.copyWith(fontSize: 7.0),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ]),
              ],
            );
          }

          pdf.addPage(
            pw.Page(
              pageFormat: PrinterConfigService.instance.pdfPageFormat,
              margin: const pw.EdgeInsets.fromLTRB(4, 6, 4, 8),
              build: (pw.Context pdfContext) {
                final shortToken = receipt.tokenNumber.isNotEmpty
                    ? OrderNumberHelper.formatShortNumber(
                        receipt.tokenNumber,
                        orderSequence: null,
                      )
                    : '';
                final orderTitle = shortToken.isNotEmpty &&
                        shortToken != receipt.orderNumber
                    ? 'Order #${receipt.orderNumber} (Token #$shortToken)'
                    : 'Order #${receipt.orderNumber}';
                final tableGuestInfo = [
                  if (receipt.tableName.isNotEmpty) 'Table: ${receipt.tableName}',
                  if (receipt.orderType.isNotEmpty) '(${receipt.orderType})',
                  if (receipt.guestCount.isNotEmpty && receipt.guestCount != '0')
                    '• ${receipt.guestCount} Guests',
                ].join(' ');
                final cashierInfo = [
                  if (receipt.createdBy.isNotEmpty) 'Cashier: ${receipt.createdBy}',
                  if (receipt.registerSessionId.isNotEmpty)
                    '• Reg: ${receipt.registerSessionId}',
                ].join(' ');

                return pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    // Anti-Theft Guard: Duplicate receipt watermark banner
                    if (isDuplicate) ...[
                      pw.Container(
                        width: double.infinity,
                        padding: const pw.EdgeInsets.symmetric(vertical: 2.5),
                        margin: const pw.EdgeInsets.only(bottom: 4),
                        decoration: pw.BoxDecoration(
                          border: pw.Border.all(color: PdfColors.black, width: 1.2),
                        ),
                        child: pw.Center(
                          child: pw.Text(
                            '*** DUPLICATE RECEIPT / نسخة مكررة ***',
                            style: fontBold.copyWith(fontSize: 8.5),
                          ),
                        ),
                      ),
                    ],
                    // 1. Header: Logo & Restaurant Branding
                    if (logoImage != null)
                      pw.Container(
                        height: 38,
                        width: 38,
                        margin: const pw.EdgeInsets.only(bottom: 3),
                        child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                      ),
                    text(receipt.branch.name.toUpperCase(),
                        size: 13.5, bold: true, align: pw.TextAlign.center),
                    if (receipt.branch.nameAr.isNotEmpty)
                      text(receipt.branch.nameAr,
                          size: 11.5, bold: true, align: pw.TextAlign.center),
                    if (receipt.branch.phone.isNotEmpty ||
                        receipt.branch.address.isNotEmpty) ...[
                      pw.SizedBox(height: 2),
                      text(
                        _joinNonEmpty([
                          if (receipt.branch.phone.isNotEmpty)
                            'TEL: ${receipt.branch.phone}',
                          if (receipt.branch.address.isNotEmpty)
                            receipt.branch.address,
                        ]),
                        size: 8.0,
                        bold: true,
                        color: PdfColors.black,
                        align: pw.TextAlign.center,
                      ),
                    ],

                    // Aggregator badge if order is from Talabat, Snoonu, etc.
                    if (receipt.sourceKind == 'aggregator') ...[
                      pw.SizedBox(height: 3),
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: pw.BoxDecoration(
                          border:
                              pw.Border.all(color: PdfColors.black, width: 1.2),
                          borderRadius: pw.BorderRadius.circular(3),
                        ),
                        child: pw.Text(
                          '${receipt.sourceBadge.toUpperCase()} ORDER ${receipt.aggregatorExternalOrderId.isNotEmpty ? "#${receipt.aggregatorExternalOrderId}" : ""}',
                          style: fontBold.copyWith(fontSize: 9.0),
                        ),
                      ),
                    ],

                    pw.SizedBox(height: 4),
                    divider(thickness: 1.4),
                    pw.SizedBox(height: 3),

                    // 2. Order Info & Table Info
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        text(orderTitle, size: 13.5, bold: true),
                        text(
                          tableGuestInfo.isNotEmpty
                              ? tableGuestInfo
                              : receipt.orderType.toUpperCase(),
                          size: 9.5,
                          bold: true,
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 2),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        text('${receipt.dateText}  ${receipt.timeText}',
                            size: 8.5, bold: true, color: PdfColors.black),
                        if (receipt.customerName.isNotEmpty &&
                            receipt.customerName.toLowerCase() !=
                                'walk-in customer')
                          text(receipt.customerName,
                              size: 8.5, bold: true, color: PdfColors.black)
                        else if (cashierInfo.isNotEmpty)
                          text(cashierInfo,
                              size: 8.5, bold: true, color: PdfColors.black),
                      ],
                    ),
                    if (receipt.customerPhone.isNotEmpty ||
                        receipt.customerEmail.isNotEmpty ||
                        (receipt.customerName.isNotEmpty &&
                            receipt.customerName.toLowerCase() !=
                                'walk-in customer' &&
                            cashierInfo.isNotEmpty))
                      pw.Padding(
                        padding: const pw.EdgeInsets.only(top: 2),
                        child: pw.Row(
                          mainAxisAlignment:
                              pw.MainAxisAlignment.spaceBetween,
                          children: [
                            if (receipt.customerPhone.isNotEmpty ||
                                receipt.customerEmail.isNotEmpty)
                              text(
                                [
                                  if (receipt.customerPhone.isNotEmpty)
                                    'TEL: ${receipt.customerPhone}',
                                  if (receipt.customerEmail.isNotEmpty &&
                                      receipt.customerEmail !=
                                          receipt.customerPhone)
                                    receipt.customerEmail,
                                ].join(' • '),
                                size: 8.5,
                                bold: true,
                                color: PdfColors.black,
                              )
                            else
                              pw.SizedBox.shrink(),
                            if (receipt.customerName.isNotEmpty &&
                                receipt.customerName.toLowerCase() !=
                                    'walk-in customer' &&
                                cashierInfo.isNotEmpty)
                              text(cashierInfo,
                                  size: 8.5,
                                  bold: true,
                                  color: PdfColors.black)
                            else
                              pw.SizedBox.shrink(),
                          ],
                        ),
                      ),
                    notePanel(),
                    pw.SizedBox(height: 3),
                    divider(thickness: 1.2),
                    pw.SizedBox(height: 2),

                    // 3. Item List
                    itemTable(),
                    splitBox(),
                    pw.SizedBox(height: 3),

                    // 4. Totals & Payment Summary
                    sectionTitle('TOTALS', 'الإجماليات'),
                    totalsBox(),

                    // 5. Delivery Details (only shown if delivery address exists)
                    if (receipt.deliveryAddress.isNotEmpty ||
                        receipt.carPlateNumber.isNotEmpty) ...[
                      pw.SizedBox(height: 4),
                      detailsBox([
                        if (receipt.deliveryAddress.isNotEmpty)
                          bilingualRow(
                              'Address', 'العنوان', receipt.deliveryAddress,
                              bold: true),
                        if (receipt.carPlateNumber.isNotEmpty)
                          bilingualRow(
                              'Car Plate', 'رقم السيارة', receipt.carPlateNumber,
                              bold: true),
                      ]),
                    ],

                    // 6. Thank You & QR Code
                    pw.SizedBox(height: 6),
                    divider(thickness: 1.0),
                    pw.SizedBox(height: 3),
                    text('Thank you for your order!',
                        size: 10.5, bold: true, align: pw.TextAlign.center),
                    if (arabicFont != null)
                      text('شكراً لزيارتكم',
                          size: 9.5, bold: true, align: pw.TextAlign.center),
                    pw.SizedBox(height: 5),
                    text('Order from our website for special discounts',
                        size: 8.2, bold: true, align: pw.TextAlign.center),
                    if (arabicFont != null)
                      text('اطلب من موقعنا للحصول على خصومات خاصة',
                          size: 8.0, bold: true, align: pw.TextAlign.center),
                    if (receipt.qrPayload.isNotEmpty) ...[
                      pw.SizedBox(height: 5),
                      pw.Center(
                        child: pw.Container(
                          height: 48,
                          width: 48,
                          child: pw.BarcodeWidget(
                            barcode: pw.Barcode.qrCode(),
                            data: receipt.qrPayload,
                            drawText: false,
                          ),
                        ),
                      ),
                      pw.SizedBox(height: 2),
                      text(
                        receipt.qrPayload
                            .replaceFirst(RegExp(r'^https?:\/\/'), '')
                            .replaceAll(RegExp(r'\/$'), ''),
                        size: 7.5,
                        bold: true,
                        align: pw.TextAlign.center,
                      ),
                    ],
                    pw.SizedBox(height: 5),
                    text('Powered by QORE ERP',
                        size: 7.5, bold: false, align: pw.TextAlign.center),
                  ],
                );
              },
            ),
          );

          return pdf.save();
        },
      );

      // Anti-Theft: Increment print count so subsequent prints show duplicate watermark
      try {
        await resolvedOrderDoc.reference.update({
          'receiptPrinted': true,
          'printCount': FieldValue.increment(1),
          'lastPrintedAt': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        debugPrint('⚠️ PrintingService: Could not update printCount: $e');
      }
    } catch (e, st) {
      debugPrint('Error printing receipt: $e $st');
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Printing failed. Please check the printer connection and try again.'));
      }
    } finally {
      if (cleanId.isNotEmpty) {
        _inFlightReceiptJobs.remove(cleanId);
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
      order['deliveryFee'],
      order['deliveryCharge'],
      order['riderPaymentAmount'],
      order['delivery'],
      _safeMap(order['deliveryAddress'])['fee'],
      _safeMap(order['deliveryDetails'])['fee'],
    ]);
    final serviceCharge = _firstPositiveDouble([
      order['serviceCharge'],
      order['serviceFee'],
    ]);
    final taxAmount = _firstPositiveDouble([
      order['taxAmount'],
      order['tax'],
      order['vatAmount'],
      order['vat'],
      _safeMap(order['tax'])['amount'],
    ]);
    final rawTaxPercent = _firstPositiveDouble([
      order['taxPercent'],
      order['taxRate'],
      order['vatPercent'],
    ]);
    final taxPercent = rawTaxPercent > 0 ? rawTaxPercent : null;
    final computedTotal =
        subtotal - discount + taxAmount + deliveryCharge + serviceCharge;
    final storedTotal = _firstPositiveDouble([
      order['totalAmount'],
      order['grandTotal'],
      order['netAmount'],
      order['total'],
    ]);
    final preFeeBase = subtotal - discount + taxAmount + serviceCharge;
    final totalAmount = (storedTotal > 0 &&
            deliveryCharge > 0 &&
            (storedTotal - preFeeBase).abs() < 0.01)
        ? computedTotal
        : (storedTotal > 0 ? storedTotal : computedTotal);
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
    final receiptOrderNumber = OrderNumberHelper.formatShortFromOrder(
      order,
      orderId: orderId,
    );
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
    final tokenNumber = _firstNonEmpty([
      order['dailyOrderNumber'],
      order['tokenNumber'],
      order['token'],
      order['orderToken'],
      order['pickupToken'],
    ]);
    final paymentRef = _firstNonEmpty([
      order['paymentRef'],
      order['transactionId'],
      order['txnId'],
      order['authCode'],
      _safeMap(order['payment'])['reference'],
      _safeMap(order['payment'])['transactionId'],
    ]);
    final itemAssignments = _receiptItemAssignments(order, payments);
    final isSplitBill = orderType.toLowerCase().contains('split') ||
        paymentMethod.toLowerCase().contains('split') ||
        order['paymentMode'] == 'split_bill' ||
        payments.length > 1 ||
        itemAssignments.isNotEmpty;
    final hasWalletPayment = payments.any((p) => p.isWallet) ||
        paymentMethod.toLowerCase().contains('wallet') ||
        order['walletPoints'] != null;
    final paymentsWalletPoints = payments.fold<int>(
        0, (acc, p) => acc + (p.walletPoints ?? 0));
    final totalWalletPoints = paymentsWalletPoints > 0
        ? paymentsWalletPoints
        : (_safeInt(order['walletPoints']) ?? 0);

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
      itemAssignments: itemAssignments,
      currency: branch.currency.trim().isEmpty ? 'QAR' : branch.currency.trim(),
      qrPayload: _firstNonEmpty([
        branchData?['website'],
        branchData?['websiteUrl'],
        branchData?['url'],
        order['websiteUrl'],
        order['website'],
      ], fallback: ''),
      taxAmount: taxAmount,
      taxPercent: taxPercent,
      tokenNumber: tokenNumber,
      paymentRef: paymentRef,
      isSplitBill: isSplitBill,
      hasWalletPayment: hasWalletPayment,
      totalWalletPoints: totalWalletPoints,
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
        final qty = _firstPositiveDouble(
            [map['count'], map['addonCount'], map['quantity'], map['qty'], 1]);
        final price = _firstPositiveDouble([
          map['totalPrice'],
          map['price'],
          map['amount'],
          map['unitPrice'],
          map['variantprice']
        ]);
        final unitPrice = _firstPositiveDouble(
            [map['price'], map['unitPrice'], map['variantprice']]);
        final effectivePrice = price > 0
            ? (qty > 1 && price == unitPrice ? price * qty : price)
            : 0.0;
        final qtyText = qty > 1 ? ' x${_formatQty(qty)}' : '';
        final priceText = effectivePrice > 0
            ? ' (${AppConstants.currencySymbol.trim()} ${effectivePrice.toStringAsFixed(2)})'
            : '';
        lines.add('+ $name$qtyText$priceText');
      }
    }
    return lines;
  }

  static List<_ReceiptPayment> _receiptPayments(Map<String, dynamic> order) {
    final payments = <_ReceiptPayment>[];
    final rawPayments = <Map<String, dynamic>>[];

    void extractPayments(dynamic source) {
      if (source == null) return;
      if (source is Iterable) {
        for (final item in source) {
          extractPayments(item);
        }
        return;
      }
      if (source is Map) {
        final map = _safeMap(source);
        if (map.isEmpty) return;

        final nestedSplits = _safeList(map['splits']).isNotEmpty
            ? _safeList(map['splits'])
            : (_safeList(map['paymentSplits']).isNotEmpty
                ? _safeList(map['paymentSplits'])
                : (_safeList(map['parts']).isNotEmpty
                    ? _safeList(map['parts'])
                    : const []));

        if (nestedSplits.isNotEmpty) {
          for (final split in nestedSplits) {
            extractPayments(split);
          }
        } else {
          rawPayments.add(map);
        }
      }
    }

    final pList = _safeList(order['payments']);
    final sList = [
      ..._safeList(order['splits']),
      ..._safeList(order['paymentSplits']),
      ..._safeList(_safeMap(order['payment'])['splits']),
      ..._safeList(_safeMap(order['payment'])['paymentSplits']),
      ..._safeList(_safeMap(order['splitPayment'])['splits']),
      ..._safeList(_safeMap(order['splitPayment'])['paymentSplits']),
    ];

    if (pList.isNotEmpty) {
      final isSingleSummarySplit = pList.length == 1 &&
          _safeMap(pList.first)['method']?.toString().toLowerCase() == 'split' &&
          _safeList(_safeMap(pList.first)['splits']).isEmpty &&
          _safeList(_safeMap(pList.first)['paymentSplits']).isEmpty;
      if (isSingleSummarySplit && sList.isNotEmpty) {
        extractPayments(sList);
      } else {
        extractPayments(pList);
      }
    } else if (sList.isNotEmpty) {
      extractPayments(sList);
    } else if (order['payment'] is Map) {
      extractPayments(order['payment']);
    } else if (order['splitPayment'] is Map) {
      extractPayments(order['splitPayment']);
    }

    for (final map in rawPayments) {
      final amount = _firstPositiveDouble([
        map['amount'],
        map['appliedAmount'],
        map['paidAmount'],
        map['paymentAmount'],
      ]);
      final appliedAmount = _firstPositiveDouble([
        map['appliedAmount'],
        map['amount'],
        map['paidAmount'],
      ]);
      final change = _firstPositiveDouble([
        map['change'],
        map['paymentChange'],
      ]);
      final rawMethod = _firstNonEmpty([
        map['method'],
        map['paymentMethod'],
        map['mode'],
      ], fallback: 'payment');
      final isWallet = rawMethod.toLowerCase().contains('wallet') ||
          map['walletHoldId'] != null ||
          map['walletPoints'] != null ||
          map['walletAccountId'] != null;
      final walletPoints = _safeInt(map['walletPoints'] ?? map['points']);
      final walletAccountId =
          _firstNonEmpty([map['walletAccountId'], map['walletId']]);
      final label = _firstNonEmpty([
        map['label'],
        map['payerName'],
        map['guestName'],
        map['name'],
        map['personName'],
      ]);

      payments.add(_ReceiptPayment(
        method: isWallet
            ? (rawMethod.toLowerCase().contains('point') ||
                    (walletPoints != null && walletPoints > 0)
                ? 'Wallet Points'
                : 'Wallet')
            : _prettyText(rawMethod),
        label: label,
        amount: amount,
        appliedAmount: appliedAmount > 0 ? appliedAmount : amount,
        change: change,
        walletPoints: walletPoints,
        walletAccountId: walletAccountId.isNotEmpty ? walletAccountId : null,
        isWallet: isWallet,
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
      final isWallet = method.toLowerCase().contains('wallet') ||
          order['walletHoldId'] != null ||
          order['walletPoints'] != null;
      final walletPoints = _safeInt(
          order['walletPoints'] ?? _safeMap(order['payment'])['walletPoints']);
      final walletAccountId = _firstNonEmpty([
        order['walletAccountId'],
        _safeMap(order['payment'])['walletAccountId']
      ]);
      final change =
          _firstPositiveDouble([order['paymentChange'], order['changeDue']]);

      if (amount > 0 || method.isNotEmpty) {
        payments.add(_ReceiptPayment(
          method: isWallet
              ? (method.toLowerCase().contains('point') ||
                      (walletPoints != null && walletPoints > 0)
                  ? 'Wallet Points'
                  : 'Wallet')
              : _prettyText(method.isEmpty ? 'payment' : method),
          label: '',
          amount: amount,
          appliedAmount: amount,
          change: change,
          walletPoints: walletPoints,
          walletAccountId: walletAccountId.isNotEmpty ? walletAccountId : null,
          isWallet: isWallet,
        ));
      }
    }
    return payments;
  }

  static Map<String, _ReceiptSplitAssignment> _receiptItemAssignments(
    Map<String, dynamic> order, [
    List<_ReceiptPayment> payments = const [],
  ]) {
    Map<String, dynamic> raw = _safeMap(order['itemAssignments']);
    if (raw.isEmpty) {
      raw = _safeMap(order['item_assignments']);
    }
    if (raw.isEmpty) {
      final paymentMap = _safeMap(order['payment']);
      raw = _safeMap(paymentMap['itemAssignments']);
    }
    if (raw.isEmpty) {
      for (final p in _safeList(order['payments'])) {
        final map = _safeMap(p);
        final nested = _safeMap(map['itemAssignments']);
        if (nested.isNotEmpty) {
          raw = nested;
          break;
        }
      }
    }

    final result = <String, _ReceiptSplitAssignment>{};
    raw.forEach((key, value) {
      final rawKey = key.toString().trim();
      if (rawKey.isEmpty) return;
      final lines = <_ReceiptSplitLine>[];
      String? innerPersonName;
      double total = 0;
      for (final rawLine in _safeList(value)) {
        final map = _safeMap(rawLine);
        if (map.isEmpty) continue;
        innerPersonName ??= _firstNonEmpty([map['personName']]);
        if (innerPersonName.isEmpty) innerPersonName = null;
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
      final personName =
          (innerPersonName != null && innerPersonName.trim().isNotEmpty)
              ? innerPersonName.trim()
              : rawKey;
      if (lines.isNotEmpty) {
        _ReceiptPayment? matchedPayment;
        final cleanPerson = personName.toLowerCase();
        final cleanKey = rawKey.toLowerCase();
        // Pass 1: exact match on full key or person name (prevents 'Alice' matching 'Alice (#2)')
        for (final p in payments) {
          final cleanLabel = p.label.trim().toLowerCase();
          if (cleanLabel.isNotEmpty &&
              (cleanLabel == cleanKey || cleanLabel == cleanPerson)) {
            matchedPayment = p;
            break;
          }
        }
        // Pass 2: prefix fallback for legacy labels
        if (matchedPayment == null) {
          for (final p in payments) {
            final cleanLabel = p.label.trim().toLowerCase();
            if (cleanLabel.isNotEmpty &&
                (cleanLabel.startsWith(cleanPerson) ||
                    cleanPerson.startsWith(cleanLabel))) {
              matchedPayment = p;
              break;
            }
          }
        }

        // Disambiguate duplicate resolved person names so entries never overwrite
        var resultKey = personName;
        var dupIdx = 2;
        while (result.containsKey(resultKey)) {
          resultKey = '$personName (#$dupIdx)';
          dupIdx++;
        }

        result[resultKey] = _ReceiptSplitAssignment(
          lines: lines,
          total: total,
          personName: personName,
          paymentMethod: matchedPayment?.method ?? '',
          paidAmount: matchedPayment != null
              ? (matchedPayment.appliedAmount > 0
                  ? matchedPayment.appliedAmount
                  : matchedPayment.amount)
              : total,
          change: matchedPayment?.change ?? 0.0,
          walletPoints: matchedPayment?.walletPoints,
          isWallet: matchedPayment?.isWallet ?? false,
        );
      }
    });
    return result;
  }

  static int? _safeInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString().trim());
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
    if (value == null) return <String, dynamic>{};
    final resolved = dartifyJsObject(value);
    if (resolved is Map<String, dynamic>) return Map<String, dynamic>.from(resolved);
    if (resolved is Map) {
      return resolved.map((key, item) => MapEntry(key.toString(), item));
    }
    return <String, dynamic>{};
  }

  static List<dynamic> _safeList(dynamic value) {
    if (value == null) return const [];
    final resolved = dartifyJsObject(value);
    if (resolved is List) return resolved;
    if (resolved is Iterable) return resolved.toList();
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
  /// - Kitchen printer(s): KOTs only
  /// - POS printer: Customer bills only, unless `alsoPrintKotAtPos` is enabled
  /// - Supports clear stamps: `ADD-ON` (new items only), `CANCEL`, `MODIFY`, `REPRINT`
  static Future<bool> printKOT(
    BuildContext context,
    DocumentSnapshot orderDoc, {
    int? targetRound,
    bool forceReprint = false,
    KotTicketType? ticketType,
    List<Map<String, dynamic>>? changeItems,
    String? changeReason,
    bool? isReprint,
  }) async {
    final Map<String, dynamic> order = _safeMap(orderDoc.data());
    final int docRound = (order['addOnRound'] as num?)?.toInt() ?? 1;
    final int effectiveRound = targetRound != null && targetRound > 1
        ? targetRound
        : (docRound > 1 ? docRound : 1);
    final bool hasChangeOverride =
        ticketType == KotTicketType.cancel || ticketType == KotTicketType.modify;
    final bool showReprintStamp =
        (isReprint ?? (forceReprint && !hasChangeOverride)) ||
            ticketType == KotTicketType.reprint;
    final bool isAddOnOrder =
        effectiveRound > 1 || order['hasActiveAddOns'] == true;
    final String normalizedOrderStatus = AppConstants.normalizeStatus(
      (order['status'] ?? order['orderStatus'])?.toString(),
    ).toLowerCase();

    final KotTicketType effectiveType = ticketType ??
        (showReprintStamp
            ? KotTicketType.reprint
            : isAddOnOrder
                ? KotTicketType.addOn
                : (normalizedOrderStatus == AppConstants.statusCancelled
                    ? KotTicketType.cancel
                    : KotTicketType.initial));

    final jobKey = getKotJobKey(orderDoc.id, round: effectiveRound);
    final bool bypassDedup = forceReprint ||
        showReprintStamp ||
        effectiveType == KotTicketType.cancel ||
        effectiveType == KotTicketType.modify;

    // ── Petpooja-Grade Deduplication Guard ─────────────────────────────────
    if (!bypassDedup &&
        (_inFlightKotJobs.contains(jobKey) ||
            hasRecentlyPrintedKot(orderDoc.id, round: effectiveRound))) {
      debugPrint(
          '🖨️ [PrintingService] Suppressed duplicate KOT print for order ${orderDoc.id} (R$effectiveRound). Already printed in last 60s.');
      return true;
    }

    final config = PrinterConfigService.instance;
    final resolvedSlots = config.resolveKotTargetSlots();
    if (resolvedSlots.isEmpty) {
      final hasPosReceiptOnly = config.isConfigured(PrinterSlot.receipt);
      if (!forceReprint && !hasChangeOverride) {
        // Automatic KOT triggers never leak onto POS printer when Kitchen isn't
        // set and "Also print KOT at POS" is OFF.
        debugPrint(
            '🖨️ [PrintingService] Skipping auto-KOT for ${orderDoc.id}: no Kitchen printer configured and "Also print KOT at POS" is OFF.');
        return false;
      }
      if (hasPosReceiptOnly) {
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(
              content: Text(
                'No Kitchen printer configured. Assign a Kitchen printer or turn on "Also print KOT at POS" in Printer Settings.',
              ),
              duration: Duration(seconds: 4),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return false;
      }
      // Neither Kitchen nor Receipt printer is configured: allow manual
      // interactive browser/OS print dialog for Kitchen slot.
      resolvedSlots.add(PrinterSlot.kitchen);
    }

    if (!hasChangeOverride) {
      _inFlightKotJobs.add(jobKey);
    }

    try {
      await _loadAssets();
      pw.Font? regularFont = _cachedRegularFont;
      pw.Font? arabicFont = _cachedArabicFont;

      final String dailyOrderNumber = OrderNumberHelper.formatShortFromOrder(
        order,
        orderId: orderDoc.id,
      );

      final branchData = await _branchDataForOrder(order);
      final restaurantName = _firstNonEmpty([
        branchData?['brand'],
        branchData?['businessName'],
        branchData?['restaurantName'],
        branchData?['restaurant'],
        order['restaurantName'],
      ], fallback: '');
      final branchName = _firstNonEmpty([
        branchData?['name'],
        branchData?['branchName'],
        order['branchName'],
      ], fallback: '');

      if (!context.mounted) return false;
      if (!hasChangeOverride) {
        recordKotPrinted(orderDoc.id, round: effectiveRound);
      }

      final roundSuffix = isAddOnOrder ? '_R$effectiveRound' : '';
      final timestampSuffix = '_${DateTime.now().millisecondsSinceEpoch}';

      Future<Uint8List> buildKotPdf(PdfPageFormat format) async {
        final List<dynamic> rawItems = _safeList(order['items']);
        final List<dynamic> rawCancelled = _safeList(order['cancelledItems']);
        final int previousItemCount =
            (order['previousItemCount'] as num?)?.toInt() ?? 0;

        // Build canonical item rows according to ticket type.
        late final List<Map<String, dynamic>> selectedRawItems;
        if (effectiveType == KotTicketType.cancel) {
          if (changeItems != null && changeItems.isNotEmpty) {
            selectedRawItems = changeItems
                .map((m) => {...m, 'isCancelled': true, '_changeStamp': 'CANCEL'})
                .toList();
          } else if (rawCancelled.isNotEmpty) {
            selectedRawItems = rawCancelled
                .map((e) =>
                    {..._safeMap(e), 'isCancelled': true, '_changeStamp': 'CANCEL'})
                .toList();
          } else {
            selectedRawItems = rawItems
                .map((e) =>
                    {..._safeMap(e), 'isCancelled': true, '_changeStamp': 'CANCEL'})
                .toList();
          }
        } else if (effectiveType == KotTicketType.modify) {
          if (changeItems != null && changeItems.isNotEmpty) {
            selectedRawItems = changeItems
                .map((m) => {...m, '_changeStamp': 'MODIFY'})
                .toList();
          } else {
            selectedRawItems = rawItems
                .map((e) => {..._safeMap(e), '_changeStamp': 'MODIFY'})
                .toList();
          }
        } else if (effectiveType == KotTicketType.addOn ||
            (showReprintStamp && targetRound != null && targetRound > 1)) {
          // Added items on an existing order: print ONLY the new items!
          final indexed = rawItems.asMap().entries.where((entry) {
            final m = _safeMap(entry.value);
            return !PosOrderLifecycle.isItemCancelled(m);
          }).toList();

          var roundMatches = indexed.where((entry) {
            final m = _safeMap(entry.value);
            return (m['addOnRound'] as num?)?.toInt() == effectiveRound;
          }).toList();

          if (roundMatches.isEmpty && previousItemCount > 0 && previousItemCount < rawItems.length) {
            roundMatches = indexed
                .where((entry) => entry.key >= previousItemCount)
                .toList();
          }
          if (roundMatches.isEmpty) {
            roundMatches = indexed
                .where((entry) => _safeMap(entry.value)['isAddOnItem'] == true)
                .toList();
          }
          if (roundMatches.isEmpty) {
            roundMatches = indexed;
          }

          selectedRawItems = roundMatches
              .map((entry) => {
                    ..._safeMap(entry.value),
                    '_changeStamp': 'ADD-ON',
                  })
              .toList();
        } else {
          // Standard initial order or manual full reprint: include active items
          // (and any explicitly cancelled items if not already active).
          selectedRawItems = [
            ...rawItems.map((e) {
              final m = _safeMap(e);
              final bool cancelled = PosOrderLifecycle.isItemCancelled(m);
              return {
                ...m,
                'isCancelled': cancelled,
                if (cancelled) '_changeStamp': 'CANCEL',
              };
            }),
            ...rawCancelled.map((e) => {
                  ..._safeMap(e),
                  'isCancelled': true,
                  '_changeStamp': 'CANCEL',
                }),
          ];
        }

        final items = selectedRawItems.map((m) {
          final bool isCancelled =
              effectiveType == KotTicketType.cancel || PosOrderLifecycle.isItemCancelled(m);
          final String stamp = (m['_changeStamp'] ?? '').toString().trim();
          final String baseName = _firstNonEmpty(
            [m['name'], m['menuItemName'], m['itemName'], m['dishName']],
            fallback: 'Item',
          );
          final String baseNameAr =
              (m['name_ar'] ?? m['nameAr'] ?? '').toString();
          final dynamic rawQty = m['quantity'] ?? m['qty'] ?? m['count'] ?? 1;
          final int qty = (rawQty is num)
              ? rawQty.toInt()
              : (int.tryParse(rawQty?.toString() ?? '') ?? 1);
          final int? oldQty = (m['previousQuantity'] as num?)?.toInt() ??
              (m['oldQty'] as num?)?.toInt();
          final String itemNotes =
              (m['notes'] ?? m['note'] ?? m['specialInstructions'] ?? '')
                  .toString()
                  .trim();

          return {
            'name': baseName,
            'name_ar': baseNameAr,
            'isCancelled': isCancelled,
            'stamp': stamp,
            'qty': qty,
            'oldQty': oldQty,
            'notes': itemNotes,
            'addons': (m['addons'] ?? m['addOns'] ?? m['modifiers'] ?? m['extras']) is Iterable
                ? ((m['addons'] ?? m['addOns'] ?? m['modifiers'] ?? m['extras']) as Iterable).toList()
                : const <dynamic>[],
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
        final String specialInstructions = _firstNonEmpty([
          changeReason,
          order['specialInstructions'],
          order['notes'],
          order['kitchenNotes'],
          order['allergyNote'],
          order['allergenWarnings'],
        ], fallback: '');

        final pdf = pw.Document();
        final pw.TextStyle fontLarge = pw.TextStyle(
            font: regularFont, fontSize: 14, fontWeight: pw.FontWeight.bold);
        final pw.TextStyle fontMed =
            pw.TextStyle(font: regularFont, fontSize: 12);
        final pw.TextStyle fontMedBold = pw.TextStyle(
            font: regularFont, fontSize: 12, fontWeight: pw.FontWeight.bold);
        final pw.TextStyle fontSmall =
            pw.TextStyle(font: regularFont, fontSize: 10);

        final pw.TextStyle fontArLarge = arabicFont != null
            ? pw.TextStyle(
                font: arabicFont, fontSize: 14, fontWeight: pw.FontWeight.bold)
            : fontLarge;
        final pw.TextStyle fontArMedBold = arabicFont != null
            ? pw.TextStyle(
                font: arabicFont, fontSize: 12, fontWeight: pw.FontWeight.bold)
            : fontMedBold;

        // Determine clear header stamps
        String? headerStamp;
        String? headerSubStamp;
        if (showReprintStamp) {
          headerStamp = 'REPRINT';
          headerSubStamp = isAddOnOrder
              ? 'ADD-ON ROUND #$effectiveRound • DO NOT DOUBLE COOK'
              : 'DO NOT DOUBLE COOK';
        } else if (effectiveType == KotTicketType.cancel) {
          headerStamp = 'CANCEL';
          headerSubStamp = 'STOP PREPARATION IMMEDIATELY';
        } else if (effectiveType == KotTicketType.modify) {
          headerStamp = 'MODIFY';
          headerSubStamp = 'ORDER ITEM UPDATED';
        } else if (effectiveType == KotTicketType.addOn) {
          headerStamp = 'ADD-ON';
          headerSubStamp = 'ROUND #$effectiveRound • NEW ITEMS ONLY';
        }

        pdf.addPage(pw.Page(
            pageFormat: config.pdfPageFormat,
            margin: const pw.EdgeInsets.fromLTRB(4, 6, 4, 6),
            build: (pw.Context context) {
              return pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (headerStamp != null) ...[
                      pw.Container(
                        width: double.infinity,
                        padding: const pw.EdgeInsets.symmetric(
                            vertical: 5, horizontal: 6),
                        decoration: pw.BoxDecoration(
                          color: PdfColors.black,
                          borderRadius: pw.BorderRadius.circular(3),
                        ),
                        child: pw.Column(
                          children: [
                            pw.Text(
                              '*** $headerStamp ***',
                              style: fontLarge.copyWith(
                                fontSize: 15,
                                color: PdfColors.white,
                                fontWeight: pw.FontWeight.bold,
                              ),
                              textAlign: pw.TextAlign.center,
                            ),
                            if (headerSubStamp != null)
                              pw.Text(
                                headerSubStamp,
                                style: fontSmall.copyWith(
                                  fontSize: 8.5,
                                  color: PdfColors.white,
                                  fontWeight: pw.FontWeight.bold,
                                ),
                                textAlign: pw.TextAlign.center,
                              ),
                          ],
                        ),
                      ),
                      pw.SizedBox(height: 5),
                    ],
                    if (restaurantName.isNotEmpty) ...[
                      pw.Center(
                          child: pw.Text(restaurantName.toUpperCase(),
                              style: fontLarge.copyWith(
                                  fontSize: 13,
                                  fontWeight: pw.FontWeight.bold))),
                      pw.SizedBox(height: 2),
                    ],
                    if (branchName.isNotEmpty &&
                        branchName.toLowerCase() !=
                            restaurantName.toLowerCase()) ...[
                      pw.Center(
                          child: pw.Text('Branch: $branchName',
                              style: fontMed.copyWith(
                                  fontSize: 10, color: PdfColors.grey800))),
                      pw.SizedBox(height: 2),
                    ],
                    pw.Center(
                        child: pw.Text(
                            effectiveType == KotTicketType.addOn
                                ? 'KITCHEN ORDER TICKET (ADD-ON #$effectiveRound)'
                                : 'KITCHEN ORDER TICKET',
                            style: fontLarge.copyWith(
                                fontSize: 12,
                                fontWeight: pw.FontWeight.bold))),
                    pw.SizedBox(height: 5),
                    pw.Divider(thickness: 1.5),
                    pw.SizedBox(height: 5),

                    // Order info
                    pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text('Order #$dailyOrderNumber',
                              style: fontLarge.copyWith(fontSize: 12)),
                          pw.Text(formattedTime,
                              style: fontMed.copyWith(fontSize: 10)),
                        ]),
                    pw.SizedBox(height: 3),
                    pw.Text('Type: $orderType',
                        style: fontMedBold.copyWith(fontSize: 11)),
                    if (tableName.isNotEmpty)
                      pw.Row(children: [
                        pw.Text('Table: $tableName',
                            style: fontMedBold.copyWith(fontSize: 11)),
                        if (previousTableName.isNotEmpty) ...[
                          pw.SizedBox(width: 4),
                          pw.Text('<- from $previousTableName',
                              style: fontMed.copyWith(
                                  fontSize: 10,
                                  color: PdfColors.grey700,
                                  fontStyle: pw.FontStyle.italic)),
                        ]
                      ]),
                    pw.SizedBox(height: 6),
                    pw.Divider(thickness: 1),
                    pw.SizedBox(height: 6),

                    // Items - large font, no prices, crisp change stamps
                    ...items.map((item) {
                      final bool isCancelled = item['isCancelled'] == true;
                      final String stamp = (item['stamp'] ?? '').toString();
                      final int qty = (item['qty'] as num?)?.toInt() ?? 1;
                      final int? oldQty = item['oldQty'] as int?;
                      final String itemNotes =
                          (item['notes'] ?? '').toString().trim();
                      final String prefix =
                          stamp.isNotEmpty ? '[$stamp] ' : '';

                      return pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(vertical: 3),
                          child: pw.Row(
                              mainAxisAlignment:
                                  pw.MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: pw.CrossAxisAlignment.start,
                              children: [
                                pw.Expanded(
                                  child: pw.Column(
                                    crossAxisAlignment:
                                        pw.CrossAxisAlignment.start,
                                    children: [
                                      pw.Text(
                                          '$prefix${item['name']}',
                                          style: fontLarge.copyWith(
                                            fontSize: 12,
                                            decoration: isCancelled
                                                ? pw.TextDecoration.lineThrough
                                                : null,
                                            color: isCancelled
                                                ? PdfColors.red
                                                : PdfColors.black,
                                          )),
                                      if (item['name_ar'] != null &&
                                          item['name_ar']
                                              .toString()
                                              .trim()
                                              .isNotEmpty &&
                                          item['name_ar'].toString() !=
                                              'null' &&
                                          arabicFont != null)
                                        pw.Text(
                                            item['name_ar'].toString(),
                                            style: fontArLarge.copyWith(
                                                fontSize: 11,
                                                decoration: isCancelled
                                                    ? pw.TextDecoration
                                                        .lineThrough
                                                    : null,
                                                color: isCancelled
                                                    ? PdfColors.red
                                                    : PdfColors.black),
                                            textDirection:
                                                pw.TextDirection.rtl),
                                      if (itemNotes.isNotEmpty)
                                        pw.Text('Note: $itemNotes',
                                            style: fontSmall.copyWith(
                                                fontStyle:
                                                    pw.FontStyle.italic)),
                                      if (_safeList(item['addons']).isNotEmpty)
                                        ..._safeList(item['addons'])
                                            .map((addon) {
                                          final a = _safeMap(addon);
                                          if (a.isNotEmpty) {
                                            final String aName =
                                                a['name'] ?? a['title'] ?? '';
                                            final String aNameAr =
                                                a['name_ar'] ??
                                                    a['nameAr'] ??
                                                    '';
                                            final rawCount = a['count'] ??
                                                a['quantity'] ??
                                                a['qty'] ??
                                                1;
                                            final int count = (rawCount is num)
                                                ? rawCount.toInt()
                                                : (int.tryParse(
                                                        rawCount.toString()) ??
                                                    1);
                                            final countPrefix =
                                                count > 1 ? '${count}x ' : '';
                                            return pw.Column(
                                              crossAxisAlignment:
                                                  pw.CrossAxisAlignment.start,
                                              children: [
                                                pw.Text(
                                                    "  + $countPrefix$aName",
                                                    style: fontMedBold.copyWith(
                                                        fontSize: 10,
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
                                                                fontSize: 9,
                                                                color: PdfColors
                                                                    .grey800),
                                                        textDirection: pw
                                                            .TextDirection.rtl),
                                                  ),
                                              ],
                                            );
                                          } else {
                                            final str =
                                                addon?.toString().trim() ?? '';
                                            if (str.isEmpty) {
                                              return pw.SizedBox.shrink();
                                            }
                                            return pw.Text(
                                                str.startsWith('+')
                                                    ? "  $str"
                                                    : "  + $str",
                                                style: fontMedBold.copyWith(
                                                    fontSize: 10,
                                                    color: PdfColors.grey800));
                                          }
                                        }),
                                    ],
                                  ),
                                ),
                                pw.Padding(
                                  padding: const pw.EdgeInsets.only(left: 6),
                                  child: pw.Text(
                                      (oldQty != null && oldQty != qty)
                                          ? 'x$oldQty -> x$qty'
                                          : 'x$qty',
                                      style: fontLarge.copyWith(
                                          fontSize: 13,
                                          fontWeight: pw.FontWeight.bold,
                                          color: isCancelled
                                              ? PdfColors.red
                                              : PdfColors.black)),
                                ),
                              ]));
                    }),

                    pw.SizedBox(height: 8),
                    pw.Divider(thickness: 1),

                    // Special Instructions / Cancellation / Modification Reason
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
                                pw.Text(
                                    effectiveType == KotTicketType.cancel
                                        ? 'CANCELLATION REASON:'
                                        : effectiveType == KotTicketType.modify
                                            ? 'MODIFICATION NOTE:'
                                            : 'SPECIAL INSTRUCTIONS:',
                                    style: fontMedBold),
                                pw.SizedBox(height: 4),
                                pw.Text(specialInstructions, style: fontMed),
                              ])),
                    ],

                    pw.SizedBox(height: 12),
                    pw.Center(
                        child: pw.Text(
                            effectiveType == KotTicketType.cancel
                                ? 'Cancelled Items: ${items.fold<int>(0, (total, i) => total + ((i['qty'] as num?)?.toInt() ?? 1))}'
                                : 'Total Items: ${items.where((i) => i['isCancelled'] != true).fold<int>(0, (total, i) => total + ((i['qty'] as num?)?.toInt() ?? int.tryParse(i['qty']?.toString() ?? '') ?? 1))}',
                            style: fontSmall)),
                  ]);
            }));

        return pdf.save();
      }

      bool anyPrinted = false;
      for (final slot in resolvedSlots) {
        if (!context.mounted) break;
        final slotTag = slot == PrinterSlot.receipt ? '_POSCOPY' : '';
        final ok = await _dispatchPrintJob(
          context: context,
          jobName:
              'Order_${_safeFilePart(dailyOrderNumber)}_KOT$roundSuffix$slotTag$timestampSuffix.pdf',
          slot: slot,
          onLayout: buildKotPdf,
        );
        if (ok) anyPrinted = true;
      }

      if (!anyPrinted && !hasChangeOverride) {
        clearKotPrintedRecord(orderDoc.id, round: effectiveRound);
      }
      return anyPrinted;
    } catch (e, st) {
      if (!hasChangeOverride) {
        clearKotPrintedRecord(orderDoc.id, round: effectiveRound);
      }
      debugPrint("Error printing KOT: $e $st");
      if (context.mounted) {
        showAppErrorDialog(context, Exception('KOT printing failed. Please check the kitchen printer and try again.'));
      }
      return false;
    } finally {
      if (!hasChangeOverride) {
        _inFlightKotJobs.remove(jobKey);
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
                DateFormat('dd/MM/yyyy hh:mm a').format(order.restaurantEventDate);

            String branchName = "Chowking Restaurant";
            String branchNameAr = "مطعم تشاوكينغ";
            String branchPhone = "";
            String branchAddress = "Doha, Qatar";

            if (branchData != null) {
              branchName = branchData['name'] ?? branchName;
              branchNameAr = branchData['name_ar'] ?? branchNameAr;
              branchPhone = branchData['phone'] ?? "";

              final addressMap = _safeMap(branchData['address']);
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
                pageFormat: PrinterConfigService.instance.pdfPageFormat,
                margin: const pw.EdgeInsets.fromLTRB(4, 6, 4, 6),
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
                                        order.effectiveSubtotal.toStringAsFixed(2)),
                                    if (order.discountAmount > 0.005)
                                      bilingualRow("Discount", "خصم",
                                          "- ${order.discountAmount.toStringAsFixed(2)}",
                                          isBold: false),
                                    if (order.taxAmount > 0.005)
                                      bilingualRow("Tax", "الضريبة",
                                          order.taxAmount.toStringAsFixed(2),
                                          isBold: false),
                                    if (order.serviceFeeAmount > 0.005)
                                      bilingualRow("Service Fee", "رسوم الخدمة",
                                          order.serviceFeeAmount.toStringAsFixed(2),
                                          isBold: false),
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
                                    if (order.paidAmount > 0 || order.advanceDeposit > 0) ...[
                                      pw.SizedBox(height: 4),
                                      bilingualRow(
                                          order.paidAmount > order.advanceDeposit + 0.01
                                              ? "Amount Paid"
                                              : "Advance Deposit",
                                          "",
                                          "- ${(order.paidAmount > 0 ? order.paidAmount : order.advanceDeposit).toStringAsFixed(2)}",
                                          isBold: false),
                                      pw.Divider(thickness: 1),
                                      pw.Row(
                                          mainAxisAlignment:
                                              pw.MainAxisAlignment.spaceBetween,
                                          children: [
                                            pw.Text("BALANCE DUE",
                                                style: fontBold.copyWith(
                                                    fontSize: 12,
                                                    color: order.remainingBalance <= 0.01
                                                        ? PdfColors.green900
                                                        : PdfColors.red)),
                                            pw.Text(
                                                "${AppConstants.currencySymbol}${order.remainingBalance.toStringAsFixed(2)}",
                                                style: fontBold.copyWith(
                                                    fontSize: 12,
                                                    color: order.remainingBalance <= 0.01
                                                        ? PdfColors.green900
                                                        : PdfColors.red)),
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
                        pw.SizedBox(height: 4),
                        pw.Row(
                            mainAxisAlignment: pw.MainAxisAlignment.center,
                            children: [
                              pw.Text("Powered by QORE ERP",
                                  style: const pw.TextStyle(
                                      fontSize: 8, color: PdfColors.grey700)),
                            ]),
                      ]);
                }));
            return pdf.save();
          });
    } catch (e, st) {
      debugPrint("Error printing bulk order receipt: $e $st");
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Printing failed. Please check the printer connection and try again.'));
      }
    }
  }

  static Future<void> printBulkOrderKOT(
      BuildContext context, BulkOrder order,
      {bool isReprint = false}) async {
    try {
      final config = PrinterConfigService.instance;
      final resolvedSlots = config.resolveKotTargetSlots();
      if (resolvedSlots.isEmpty) {
        if (config.isConfigured(PrinterSlot.receipt)) {
          if (context.mounted) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(
                content: Text(
                  'No Kitchen printer configured. Assign a Kitchen printer or turn on "Also print KOT at POS" in Printer Settings.',
                ),
                duration: Duration(seconds: 4),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }
        resolvedSlots.add(PrinterSlot.kitchen);
      }

      await _loadAssets();
      pw.Font? regularFont = _cachedRegularFont;

      Future<Uint8List> buildBulkKotPdf(PdfPageFormat format) async {
        final pdf = pw.Document();
        final pw.TextStyle fontLarge = pw.TextStyle(
            font: regularFont, fontSize: 14, fontWeight: pw.FontWeight.bold);
        final pw.TextStyle fontMed =
            pw.TextStyle(font: regularFont, fontSize: 12);
        final pw.TextStyle fontMedBold = pw.TextStyle(
            font: regularFont, fontSize: 12, fontWeight: pw.FontWeight.bold);
        final pw.TextStyle fontSmall =
            pw.TextStyle(font: regularFont, fontSize: 10);

        final String formattedDate =
            DateFormat('dd/MM/yyyy hh:mm a').format(order.restaurantEventDate);

        pdf.addPage(pw.Page(
            pageFormat: config.pdfPageFormat,
            margin: const pw.EdgeInsets.fromLTRB(4, 6, 4, 6),
            build: (pw.Context context) {
              return pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (isReprint) ...[
                      pw.Container(
                        width: double.infinity,
                        padding: const pw.EdgeInsets.symmetric(
                            vertical: 4, horizontal: 6),
                        color: PdfColors.black,
                        child: pw.Center(
                          child: pw.Text(
                            '*** REPRINT ***',
                            style: fontLarge.copyWith(
                              color: PdfColors.white,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ),
                      pw.SizedBox(height: 4),
                    ],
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
                    pw.Text('Type: ${order.fulfillmentType.displayName}',
                        style: fontMedBold),
                    pw.Text('Date/Time: $formattedDate', style: fontMedBold),
                    pw.Text('Party Size: ${order.partySize}',
                        style: fontMedBold),
                    if (order.effectiveTableIds.isNotEmpty)
                      pw.Text(
                          'Tables: ${order.effectiveTableNames.isNotEmpty ? order.effectiveTableNames.join(', ') : (order.tableName ?? order.effectiveTableIds.join(', '))}',
                          style: fontMedBold),
                    if (order.fulfillmentType ==
                        BulkOrderFulfillmentType.cateringDelivery) ...[
                      if (order.deliveryAddress?.trim().isNotEmpty == true)
                        pw.Text('Address: ${order.deliveryAddress!.trim()}',
                            style: fontSmall),
                      if (order.dispatchTime != null)
                        pw.Text(
                            'Dispatch: ${DateFormat('dd/MM/yyyy hh:mm a').format(TimeUtils.getRestaurantTime(order.dispatchTime!))}',
                            style: fontSmall),
                    ],
                    pw.SizedBox(height: 8),
                    pw.Divider(thickness: 1),
                    pw.SizedBox(height: 8),
                    ...order.lineItems.map((item) {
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
                                    style: fontLarge.copyWith(fontSize: 16)),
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
                              crossAxisAlignment: pw.CrossAxisAlignment.start,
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
      }

      for (final slot in resolvedSlots) {
        if (!context.mounted) break;
        final suffix = slot == PrinterSlot.receipt ? '_POSCOPY' : '';
        await _dispatchPrintJob(
          context: context,
          jobName:
              'Bulk_Order_KOT_${_safeFilePart(order.eventName)}$suffix',
          slot: slot,
          onLayout: buildBulkKotPdf,
        );
      }
    } catch (e, st) {
      debugPrint("Error printing bulk order KOT: $e $st");
      if (context.mounted) {
        showAppErrorDialog(context, Exception('KOT printing failed. Please check the kitchen printer and try again.'));
      }
    }
  }

  /// Print Table QR Code for ordering
  static Future<void> printTableQR(BuildContext context,
      {required String tableName, required String qrUrl}) async {
    try {
      await _loadAssets();
      pw.Font? regularFont = _cachedRegularFont;
      pw.Font? arabicFont = _cachedArabicFont;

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
                pageFormat: PrinterConfigService.instance.pdfPageFormat,
                margin: const pw.EdgeInsets.fromLTRB(4, 6, 4, 6),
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
                                fontFallback: [if (arabicFont != null) arabicFont],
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
                                fontFallback: [if (arabicFont != null) arabicFont],
                                fontSize: 16,
                                fontWeight: pw.FontWeight.bold)),
                        pw.SizedBox(height: 5),
                        pw.Text("Scan to view menu & order",
                            style:
                                pw.TextStyle(font: regularFont, fontSize: 9)),
                        pw.Text(
                          qrUrl
                              .replaceFirst(RegExp(r'^https?:\/\/'), '')
                              .replaceAll(RegExp(r'\/$'), ''),
                          style: pw.TextStyle(
                              font: regularFont,
                              fontSize: 7,
                              color: PdfColors.grey700),
                        ),
                      ]);
                }));
            return pdf.save();
          });
    } catch (e) {
      debugPrint("🔴 Error printing QR: $e");
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Printing failed. Please check the printer connection and try again.'));
      }
    }
  }

  @visibleForTesting
  static Map<String, dynamic> buildReceiptSummaryForTesting({
    required Map<String, dynamic> order,
    String orderId = 'test_order_123',
    Map<String, dynamic>? branchData,
  }) {
    final data = _buildReceiptData(
      order: order,
      orderId: orderId,
      branchData: branchData,
      sourceConfig: null,
    );
    return {
      'orderNumber': data.orderNumber,
      'isSplitBill': data.isSplitBill,
      'hasWalletPayment': data.hasWalletPayment,
      'totalWalletPoints': data.totalWalletPoints,
      'taxAmount': data.taxAmount,
      'taxPercent': data.taxPercent,
      'tokenNumber': data.tokenNumber,
      'paymentRef': data.paymentRef,
      'guestCount': data.guestCount,
      'registerSessionId': data.registerSessionId,
      'amountPaid': data.amountPaid,
      'totalAmount': data.totalAmount,
      'payments': data.payments
          .map((p) => {
                'method': p.method,
                'label': p.label,
                'amount': p.amount,
                'appliedAmount': p.appliedAmount,
                'change': p.change,
                'walletPoints': p.walletPoints,
                'isWallet': p.isWallet,
              })
          .toList(),
      'itemAssignments': data.itemAssignments.map(
        (key, value) => MapEntry(key, {
          'personName': value.personName,
          'paymentMethod': value.paymentMethod,
          'paidAmount': value.paidAmount,
          'total': value.total,
          'walletPoints': value.walletPoints,
          'isWallet': value.isWallet,
          'lines': value.lines
              .map((l) => {'label': l.label, 'amount': l.amount})
              .toList(),
        }),
      ),
    };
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
  final double appliedAmount;
  final double change;
  final int? walletPoints;
  final String? walletAccountId;
  final bool isWallet;

  const _ReceiptPayment({
    required this.method,
    required this.label,
    required this.amount,
    this.appliedAmount = 0.0,
    this.change = 0.0,
    this.walletPoints,
    this.walletAccountId,
    this.isWallet = false,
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
  final String personName;
  final String paymentMethod;
  final double paidAmount;
  final double change;
  final int? walletPoints;
  final bool isWallet;

  const _ReceiptSplitAssignment({
    required this.lines,
    required this.total,
    this.personName = '',
    this.paymentMethod = '',
    this.paidAmount = 0.0,
    this.change = 0.0,
    this.walletPoints,
    this.isWallet = false,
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
  final double taxAmount;
  final double? taxPercent;
  final String tokenNumber;
  final String paymentRef;
  final bool isSplitBill;
  final bool hasWalletPayment;
  final int totalWalletPoints;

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
    this.taxAmount = 0.0,
    this.taxPercent,
    this.tokenNumber = '',
    this.paymentRef = '',
    this.isSplitBill = false,
    this.hasWalletPayment = false,
    this.totalWalletPoints = 0,
  });
}