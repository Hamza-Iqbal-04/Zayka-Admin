import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class InventoryBarcodeInput {
  static const int defaultMinLength = 4;
  static const int defaultMaxLength = 128;
  static final RegExp _allowedBarcodePattern =
      RegExp(r'^[A-Za-z0-9 _.\-+/:%#]+$');

  const InventoryBarcodeInput._();

  static String? normalizeAndValidate(
    String raw, {
    int minLength = defaultMinLength,
    int maxLength = defaultMaxLength,
  }) {
    final normalized = raw
        .replaceAll(RegExp(r'[\r\n\t]'), '')
        .replaceAll(RegExp(r' +'), ' ')
        .trim();

    if (normalized.length < minLength || normalized.length > maxLength) {
      return null;
    }
    if (!_allowedBarcodePattern.hasMatch(normalized)) {
      return null;
    }
    return normalized;
  }

  static bool isDuplicateScan({
    required String barcode,
    required String? lastBarcode,
    required DateTime? lastScannedAt,
    Duration window = const Duration(seconds: 2),
    DateTime? now,
  }) {
    if (lastBarcode != barcode || lastScannedAt == null) {
      return false;
    }
    return (now ?? DateTime.now()).difference(lastScannedAt) < window;
  }
}

class InventoryCameraBarcodeScanner extends StatefulWidget {
  final String title;
  final String helperText;
  final int minBarcodeLength;

  const InventoryCameraBarcodeScanner({
    super.key,
    this.title = 'Scan Barcode',
    this.helperText = 'Point the camera at the barcode.',
    this.minBarcodeLength = InventoryBarcodeInput.defaultMinLength,
  });

  static Future<String?> open(
    BuildContext context, {
    String title = 'Scan Barcode',
    String helperText = 'Point the camera at the barcode.',
    int minBarcodeLength = InventoryBarcodeInput.defaultMinLength,
  }) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        fullscreenDialog: true,
        builder: (_) => InventoryCameraBarcodeScanner(
          title: title,
          helperText: helperText,
          minBarcodeLength: minBarcodeLength,
        ),
      ),
    );
  }

  @override
  State<InventoryCameraBarcodeScanner> createState() =>
      _InventoryCameraBarcodeScannerState();
}

class _InventoryCameraBarcodeScannerState
    extends State<InventoryCameraBarcodeScanner> {
  late final MobileScannerController _controller;
  bool _isCompleting = false;
  String? _lastBarcode;
  DateTime? _lastScannedAt;
  String? _inlineMessage;
  DateTime? _lastInlineMessageAt;

  static const List<BarcodeFormat> _inventoryFormats = [
    BarcodeFormat.ean13,
    BarcodeFormat.ean8,
    BarcodeFormat.upcA,
    BarcodeFormat.upcE,
    BarcodeFormat.code128,
    BarcodeFormat.code39,
    BarcodeFormat.code93,
    BarcodeFormat.codabar,
    BarcodeFormat.itf14,
    BarcodeFormat.itf2of5,
    BarcodeFormat.itf2of5WithChecksum,
    BarcodeFormat.qrCode,
    BarcodeFormat.dataMatrix,
  ];

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      detectionTimeoutMs: 350,
      facing: CameraFacing.back,
      formats: _inventoryFormats,
      autoZoom: true,
    );
  }

  @override
  void dispose() {
    unawaited(_controller.dispose());
    super.dispose();
  }

  void _handleCapture(BarcodeCapture capture) {
    if (_isCompleting || capture.barcodes.isEmpty) {
      return;
    }

    final rawValue = capture.barcodes
        .map((barcode) => barcode.rawValue ?? barcode.displayValue ?? '')
        .firstWhere((value) => value.trim().isNotEmpty, orElse: () => '');

    final barcode = InventoryBarcodeInput.normalizeAndValidate(
      rawValue,
      minLength: widget.minBarcodeLength,
    );
    if (barcode == null) {
      _showInlineMessage(
          'That barcode could not be read clearly. Try again or enter it manually.');
      return;
    }

    final now = DateTime.now();
    if (InventoryBarcodeInput.isDuplicateScan(
      barcode: barcode,
      lastBarcode: _lastBarcode,
      lastScannedAt: _lastScannedAt,
      now: now,
    )) {
      return;
    }

    _lastBarcode = barcode;
    _lastScannedAt = now;
    _finish(barcode);
  }

  void _handleDetectError(Object error, StackTrace stackTrace) {
    debugPrint('Inventory camera barcode detect error: $error\n$stackTrace');
    _showInlineMessage(
        'Camera scanning paused. You can retry or enter the barcode manually.');
  }

  void _showInlineMessage(String message) {
    if (!mounted) return;
    final now = DateTime.now();
    if (_inlineMessage == message &&
        _lastInlineMessageAt != null &&
        now.difference(_lastInlineMessageAt!) <
            const Duration(milliseconds: 900)) {
      return;
    }
    _lastInlineMessageAt = now;
    setState(() => _inlineMessage = message);
  }

  Future<void> _finish(String barcode) async {
    if (_isCompleting || !mounted) return;
    setState(() => _isCompleting = true);
    try {
      await _controller.stop();
    } catch (e, stackTrace) {
      debugPrint('Inventory camera scanner stop failed: $e\n$stackTrace');
    }
    if (mounted) {
      Navigator.of(context).pop(barcode);
    }
  }

  Future<void> _openManualEntry() async {
    final controller = TextEditingController();
    String? errorText;

    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Enter Barcode'),
              content: TextField(
                controller: controller,
                autofocus: true,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: 'Barcode',
                  helperText: 'Use this if the camera cannot read the code.',
                  errorText: errorText,
                ),
                onSubmitted: (_) => _submitManualBarcode(
                  dialogContext,
                  controller,
                  setDialogState,
                  (message) => errorText = message,
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  onPressed: () => _submitManualBarcode(
                    dialogContext,
                    controller,
                    setDialogState,
                    (message) => errorText = message,
                  ),
                  icon: const Icon(Icons.check_rounded),
                  label: const Text('Use Barcode'),
                ),
              ],
            );
          },
        );
      },
    );

    controller.dispose();
    if (result != null) {
      await _finish(result);
    }
  }

  void _submitManualBarcode(
    BuildContext dialogContext,
    TextEditingController controller,
    StateSetter setDialogState,
    ValueChanged<String?> setError,
  ) {
    final barcode = InventoryBarcodeInput.normalizeAndValidate(
      controller.text,
      minLength: widget.minBarcodeLength,
    );
    if (barcode == null) {
      setDialogState(() {
        setError('Enter a valid barcode.');
      });
      return;
    }
    Navigator.of(dialogContext).pop(barcode);
  }

  Future<void> _toggleTorch() async {
    try {
      await _controller.toggleTorch();
    } catch (e, stackTrace) {
      debugPrint('Inventory camera torch toggle failed: $e\n$stackTrace');
      _showInlineMessage('Torch is not available on this device.');
    }
  }

  Future<void> _switchCamera() async {
    try {
      await _controller.switchCamera();
    } catch (e, stackTrace) {
      debugPrint('Inventory camera switch failed: $e\n$stackTrace');
      _showInlineMessage('Camera switch is not available on this device.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.title),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Enter barcode manually',
            onPressed: _isCompleting ? null : _openManualEntry,
            icon: const Icon(Icons.keyboard_alt_outlined),
          ),
        ],
      ),
      body: Stack(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final scanWidth = size.width.clamp(240.0, 360.0).toDouble();
              final scanWindow = kIsWeb
                  ? null
                  : Rect.fromCenter(
                      center: Offset(size.width / 2, size.height / 2),
                      width: scanWidth,
                      height: 190,
                    );

              return MobileScanner(
                controller: _controller,
                scanWindow: scanWindow,
                onDetect: _handleCapture,
                onDetectError: _handleDetectError,
                errorBuilder: _buildCameraError,
                placeholderBuilder: (_) => const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              );
            },
          ),
          _buildScannerOverlay(theme),
          Positioned(
            left: 16,
            right: 16,
            bottom: 24 + MediaQuery.of(context).padding.bottom,
            child: _buildBottomPanel(theme),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraError(
    BuildContext context,
    MobileScannerException error,
  ) {
    debugPrint(
        'Inventory camera scanner error: ${error.errorCode} ${error.errorDetails?.message}');
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.no_photography_outlined,
              color: Colors.white, size: 52),
          const SizedBox(height: 16),
          const Text(
            'Camera scanner unavailable',
            style: TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            _friendlyCameraError(error),
            style: const TextStyle(color: Colors.white70, height: 1.4),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _openManualEntry,
            icon: const Icon(Icons.keyboard_alt_outlined),
            label: const Text('Enter Manually'),
          ),
        ],
      ),
    );
  }

  String _friendlyCameraError(MobileScannerException error) {
    final code = error.errorCode.name;
    if (code.contains('permission')) {
      return 'Camera permission was denied. Allow camera access in the browser or device settings, then try again.';
    }
    if (code.contains('unsupported')) {
      return 'This browser or device does not support live camera scanning. Manual barcode entry is still available.';
    }
    if (code.contains('noCamera')) {
      return 'No camera was found on this device. Connect a camera or enter the barcode manually.';
    }
    if (kIsWeb) {
      return 'On iPad or browser, camera scanning requires HTTPS and browser camera permission. You can enter the barcode manually if needed.';
    }
    return 'The camera could not start. Try again, switch camera, or enter the barcode manually.';
  }

  Widget _buildScannerOverlay(ThemeData theme) {
    return IgnorePointer(
      child: Column(
        children: [
          const Spacer(),
          Center(
            child: Container(
              width: 280,
              height: 180,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: [
                  BoxShadow(
                    color: theme.colorScheme.primary.withValues(alpha: 0.45),
                    blurRadius: 24,
                    spreadRadius: 1,
                  ),
                ],
              ),
              child: Stack(
                children: [
                  Center(
                    child: Container(
                      height: 2,
                      margin: const EdgeInsets.symmetric(horizontal: 24),
                      color: theme.colorScheme.primary.withValues(alpha: 0.9),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Spacer(flex: 2),
        ],
      ),
    );
  }

  Widget _buildBottomPanel(ThemeData theme) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _inlineMessage ?? widget.helperText,
              style: TextStyle(
                color: _inlineMessage == null
                    ? Colors.white
                    : theme.colorScheme.errorContainer,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
            if (kIsWeb) ...[
              const SizedBox(height: 6),
              const Text(
                'Browser camera scanning needs HTTPS and camera permission.',
                style: TextStyle(color: Colors.white70, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ],
            const SizedBox(height: 14),
            ValueListenableBuilder<MobileScannerState>(
              valueListenable: _controller,
              builder: (context, state, _) {
                final canSwitch = (state.availableCameras ?? 2) > 1;
                final torchUnavailable =
                    state.torchState == TorchState.unavailable;
                return Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    OutlinedButton.icon(
                      onPressed: torchUnavailable || _isCompleting
                          ? null
                          : _toggleTorch,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.45),
                        ),
                      ),
                      icon: Icon(
                        state.torchState == TorchState.on
                            ? Icons.flash_on_rounded
                            : Icons.flash_off_rounded,
                      ),
                      label: const Text('Torch'),
                    ),
                    OutlinedButton.icon(
                      onPressed:
                          canSwitch && !_isCompleting ? _switchCamera : null,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.45),
                        ),
                      ),
                      icon: const Icon(Icons.cameraswitch_outlined),
                      label: const Text('Switch'),
                    ),
                    FilledButton.icon(
                      onPressed: _isCompleting ? null : _openManualEntry,
                      icon: const Icon(Icons.keyboard_alt_outlined),
                      label: const Text('Manual'),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class InventoryScanActionButton extends StatefulWidget {
  final String title;
  final String helperText;
  final String label;
  final String? tooltip;
  final FutureOr<void> Function(String barcode) onBarcodeScanned;
  final bool expanded;

  const InventoryScanActionButton({
    super.key,
    required this.onBarcodeScanned,
    this.title = 'Scan Barcode',
    this.helperText = 'Point the camera at the barcode.',
    this.label = 'Scan with Camera',
    this.tooltip,
    this.expanded = false,
  });

  @override
  State<InventoryScanActionButton> createState() =>
      _InventoryScanActionButtonState();
}

class _InventoryScanActionButtonState extends State<InventoryScanActionButton> {
  bool _opening = false;

  Future<void> _scan() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final barcode = await InventoryCameraBarcodeScanner.open(
        context,
        title: widget.title,
        helperText: widget.helperText,
      );
      if (!mounted || barcode == null) return;
      await widget.onBarcodeScanned(barcode);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final button = FilledButton.icon(
      onPressed: _opening ? null : _scan,
      icon: _opening
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.qr_code_scanner_rounded),
      label: Text(widget.label),
    );

    final child = widget.expanded
        ? SizedBox(width: double.infinity, child: button)
        : button;

    if (widget.tooltip == null) {
      return child;
    }
    return Tooltip(message: widget.tooltip!, child: child);
  }
}
