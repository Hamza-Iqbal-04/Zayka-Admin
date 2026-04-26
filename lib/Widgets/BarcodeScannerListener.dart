import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
    this.maxKeystrokeGap = const Duration(milliseconds: 50),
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
      final barcode = _buffer.toString().trim();
      _buffer.clear();

      final now = DateTime.now();
      if (_lastScannedBarcode == barcode && _lastScannedTime != null) {
        if (now.difference(_lastScannedTime!) < const Duration(seconds: 2)) {
          print('[Barcode Debug] Dropping duplicate scan');
          return;
        }
      }

      _lastScannedBarcode = barcode;
      _lastScannedTime = now;

      // Ensure regex matches
      // Allowing alphanumerics, hyphens, underscores, dots, spaces (for standard barcode/QR)
      if (RegExp(r'^[a-zA-Z0-9\-_ .]+$').hasMatch(barcode)) {
        print('[Barcode Debug] Triggering onBarcodeScanned for: "$barcode"');
        _triggerSuccessFeedback(barcode);
        widget.onBarcodeScanned(barcode);
      } else {
         print('[Barcode Debug] Failed regex validation: "$barcode"');
      }
    } else {
      _buffer.clear();
    }
  }

  bool _handleKeyEvent(KeyEvent event) {
    // Only process KeyDown events
    if (event is! KeyDownEvent) return false;

    final now = DateTime.now();
    bool isScannerKeystroke = false;
    
    final gapMs = _lastKeystrokeTime != null ? now.difference(_lastKeystrokeTime!).inMilliseconds : -1;
    print('[Barcode Debug] Key: ${event.logicalKey.keyLabel} | Char: ${event.character} | Gap: ${gapMs}ms | Buffer length: ${_buffer.length}');

    // Cancel existing timer since we have a new keystroke
    _flushTimer?.cancel();

    // Check gap time
    if (_lastKeystrokeTime != null) {
      if (gapMs <= widget.maxKeystrokeGap.inMilliseconds) {
        isScannerKeystroke = true;
      } else {
        print('[Barcode Debug] Gap > ${widget.maxKeystrokeGap.inMilliseconds}ms. Checking if buffer constitutes a scan.');
        _triggerScan(); // Try to trigger before clearing, just in case
        _buffer.clear();
      }
    }
    _lastKeystrokeTime = now;

    // Handle Enter/Suffix Key
    if (event.logicalKey == widget.suffixKey || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      print('[Barcode Debug] Enter pressed! Current buffer: "${_buffer.toString()}"');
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
          print('[Barcode Debug] Timer flushed! No keystroke for ${widget.maxKeystrokeGap.inMilliseconds}ms.');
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
            behavior: SnackBarBehavior.floating, // To not overlap with bottom nav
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
                  color: Colors.black.withOpacity(0.5),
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
                  border: Border.all(color: Colors.green.withOpacity(0.8), width: 6.0),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
