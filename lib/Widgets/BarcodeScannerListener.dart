import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'inventory_barcode_scanner.dart';

class BarcodeScannerListener extends StatefulWidget {
  final Widget child;
  final void Function(String barcode) onBarcodeScanned;
  final int minBarcodeLength;
  final Duration maxKeystrokeGap;
  final LogicalKeyboardKey suffixKey;

  const BarcodeScannerListener({
    super.key,
    required this.child,
    required this.onBarcodeScanned,
    this.minBarcodeLength = 4,
    this.maxKeystrokeGap = const Duration(milliseconds: 90),
    this.suffixKey = LogicalKeyboardKey.enter,
  });

  @override
  State<BarcodeScannerListener> createState() => _BarcodeScannerListenerState();
}

class _BarcodeScannerListenerState extends State<BarcodeScannerListener> {
  final StringBuffer _buffer = StringBuffer();
  DateTime? _lastKeystrokeTime;

  // Duplicate protection
  String? _lastScannedBarcode;
  DateTime? _lastScannedTime;

  // Visual feedback
  bool _isFlashing = false;

  // Flush timer for scanners that don't send Enter
  Timer? _flushTimer;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    _flushTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  void _triggerScan() {
    if (_buffer.length >= widget.minBarcodeLength) {
      final barcode = InventoryBarcodeInput.normalizeAndValidate(
        _buffer.toString(),
        minLength: widget.minBarcodeLength,
      );
      _buffer.clear();

      if (barcode == null) {
        debugPrint('Barcode scanner ignored invalid barcode input.');
        return;
      }

      final now = DateTime.now();
      if (InventoryBarcodeInput.isDuplicateScan(
        barcode: barcode,
        lastBarcode: _lastScannedBarcode,
        lastScannedAt: _lastScannedTime,
        now: now,
      )) {
        debugPrint('Barcode scanner ignored duplicate barcode input.');
        return;
      }

      _lastScannedBarcode = barcode;
      _lastScannedTime = now;

      _triggerSuccessFeedback(barcode);
      widget.onBarcodeScanned(barcode);
    } else {
      _buffer.clear();
    }
  }

  bool _handleKeyEvent(KeyEvent event) {
    // Only process KeyDown events
    if (event is! KeyDownEvent) return false;

    final now = DateTime.now();
    bool isScannerKeystroke = false;

    final gapMs = _lastKeystrokeTime != null
        ? now.difference(_lastKeystrokeTime!).inMilliseconds
        : -1;

    // Cancel existing timer since we have a new keystroke
    _flushTimer?.cancel();

    // Check gap time
    if (_lastKeystrokeTime != null) {
      if (gapMs <= widget.maxKeystrokeGap.inMilliseconds) {
        isScannerKeystroke = true;
      } else {
        _triggerScan(); // Try to trigger before clearing, just in case
        _buffer.clear();
      }
    }
    _lastKeystrokeTime = now;

    // Handle Enter/Suffix Key
    if (event.logicalKey == widget.suffixKey ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _triggerScan();
      return true; // Consume the enter key
    }

    // Accumulate printable characters
    if (event.character != null && event.character!.isNotEmpty) {
      // Ignore control characters
      if (event.character!.codeUnitAt(0) > 31) {
        _buffer.write(event.character!);

        // Start the flush timer
        _flushTimer = Timer(widget.maxKeystrokeGap, () {
          _triggerScan();
        });

        // If it's rapid typing, consume it so it doesn't bleed into active TextFields
        if (isScannerKeystroke) {
          return true;
        }
      }
    }

    return false;
  }

  void _showSnackBar(String message, Color color, {int durationMs = 3000}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: color,
            duration: Duration(milliseconds: durationMs),
            behavior:
                SnackBarBehavior.floating, // To not overlap with bottom nav
          ),
        );
      }
    });
  }

  void _triggerSuccessFeedback(String barcode) {
    _showSnackBar('Barcode Scanned: $barcode', Colors.green, durationMs: 1500);
    setState(() => _isFlashing = true);

    // Attempt small beep if needed natively, but Flutter requires audio package.
    // Wait for user or implement visual flash
    Future.delayed(const Duration(milliseconds: 200), () {
      if (mounted) setState(() => _isFlashing = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,

        // Scan Active Indicator Overlay
        Positioned(
          top: kToolbarHeight + 16,
          right: 16,
          child: SafeArea(
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: Colors.greenAccent,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      "Scan Active",
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

        // Screen Flash Animation
        if (_isFlashing)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                decoration: BoxDecoration(
                  border: Border.all(
                      color: Colors.green.withValues(alpha: 0.8), width: 6.0),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
