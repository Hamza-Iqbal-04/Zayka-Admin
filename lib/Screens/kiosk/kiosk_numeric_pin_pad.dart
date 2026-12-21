// lib/Screens/kiosk/kiosk_numeric_pin_pad.dart
// Touchscreen-optimized on-screen numeric keypad for Kiosk Manager PIN authorization.
// Eliminates the need for a physical keyboard on lobby kiosk touchscreens.

import 'package:flutter/material.dart';

class KioskNumericPinPad extends StatelessWidget {
  final ValueChanged<String> onDigitPressed;
  final VoidCallback onDeletePressed;
  final VoidCallback onClearPressed;
  final VoidCallback? onSubmitPressed;
  final bool isDark;
  final bool isSubmitting;

  const KioskNumericPinPad({
    super.key,
    required this.onDigitPressed,
    required this.onDeletePressed,
    required this.onClearPressed,
    this.onSubmitPressed,
    this.isDark = true,
    this.isSubmitting = false,
  });

  @override
  Widget build(BuildContext context) {
    final bgColor = isDark ? const Color(0xFF2A2A2A) : const Color(0xFFF3F4F6);
    final fgColor = isDark ? Colors.white : const Color(0xFF111827);
    final borderColor = isDark ? Colors.white12 : const Color(0xFFE5E7EB);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
      constraints: const BoxConstraints(maxWidth: 340),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildKey('1', bgColor, fgColor, borderColor),
              const SizedBox(width: 12),
              _buildKey('2', bgColor, fgColor, borderColor),
              const SizedBox(width: 12),
              _buildKey('3', bgColor, fgColor, borderColor),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildKey('4', bgColor, fgColor, borderColor),
              const SizedBox(width: 12),
              _buildKey('5', bgColor, fgColor, borderColor),
              const SizedBox(width: 12),
              _buildKey('6', bgColor, fgColor, borderColor),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildKey('7', bgColor, fgColor, borderColor),
              const SizedBox(width: 12),
              _buildKey('8', bgColor, fgColor, borderColor),
              const SizedBox(width: 12),
              _buildKey('9', bgColor, fgColor, borderColor),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Clear button
              Expanded(
                child: SizedBox(
                  height: 60,
                  child: OutlinedButton(
                    onPressed: isSubmitting ? null : onClearPressed,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFEF4444),
                      side: BorderSide(color: borderColor),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    child: const Text(
                      'C',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _buildKey('0', bgColor, fgColor, borderColor),
              const SizedBox(width: 12),
              // Backspace button
              Expanded(
                child: SizedBox(
                  height: 60,
                  child: OutlinedButton(
                    onPressed: isSubmitting ? null : onDeletePressed,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: fgColor,
                      backgroundColor: bgColor,
                      side: BorderSide(color: borderColor),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    child: const Icon(Icons.backspace_outlined, size: 22),
                  ),
                ),
              ),
            ],
          ),
          if (onSubmitPressed != null) ...[
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 54,
              child: ElevatedButton(
                onPressed: isSubmitting ? null : onSubmitPressed,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFBC0D),
                  foregroundColor: const Color(0xFF1E1E1E),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 0,
                ),
                child: isSubmitting
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF1E1E1E)),
                        ),
                      )
                    : const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.lock_open_rounded, size: 20),
                          SizedBox(width: 8),
                          Text(
                            'UNLOCK / ENTER',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ],
        ],
      ),
      ),
    );
  }

  Widget _buildKey(
    String digit,
    Color bg,
    Color fg,
    Color border,
  ) {
    return Expanded(
      child: SizedBox(
        height: 60,
        child: ElevatedButton(
          onPressed: isSubmitting ? null : () => onDigitPressed(digit),
          style: ElevatedButton.styleFrom(
            backgroundColor: bg,
            foregroundColor: fg,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: border),
            ),
          ),
          child: Text(
            digit,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ),
    );
  }
}
