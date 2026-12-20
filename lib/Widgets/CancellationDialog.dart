import 'package:flutter/material.dart';

import '../theme/app_theme_tokens.dart';
import 'pos_touch_keyboard.dart';

/// Shared CancellationReasonDialog widget
/// 
/// Usage for order cancellation:
/// ```dart
/// final reason = await showDialog<String>(
///   context: context,
///   builder: (context) => const CancellationReasonDialog(),
/// );
/// if (reason != null && reason.trim().isNotEmpty) {
///   // Proceed with cancellation using the reason
/// }
/// ```
/// 
/// Can also be used for refunds:
/// ```dart
/// final reason = await showDialog<String>(
///   context: context,
///   builder: (context) => const CancellationReasonDialog(
///     title: 'Refund Order?',
///     confirmText: 'Confirm Refund',
///     reasons: CancellationReasons.refundReasons,
///   ),
/// );
/// ```

/// Standard cancellation reasons for orders
class CancellationReasons {
  CancellationReasons._(); // Prevent instantiation

  static const List<String> orderReasons = [
    'Customer Request',
    'Out of Stock',
    'Kitchen Busy / Closed',
    'Duplicate Order',
    'Payment Issue',
    'Delivery Issue',
    'Other',
  ];

  static const List<String> refundReasons = [
    'Customer Request',
    'Order Delayed',
    'Wrong Order',
    'Food Quality Issue',
    'Delivery Issue',
    'Other',
  ];

  static const List<String> riderRejectReasons = [
    'Too Far Away',
    'Vehicle Issue',
    'Already Busy',
    'Restaurant Closed',
    'Other',
  ];

  /// Reasons used when rejecting a pending aggregator order (Keeta, Snoonu, Talabat)
  static const List<String> aggregatorRejectReasons = [
    'Item Out of Stock',
    'Restaurant Too Busy',
    'Kitchen Closed',
    'Item Price Changed',
    'Cannot Deliver to Area',
    'Other',
  ];
}

/// A dialog for selecting a cancellation (or refund) reason
/// 
/// Returns the selected reason as a String, or null if cancelled
class CancellationReasonDialog extends StatefulWidget {
  /// Title shown at the top of the dialog
  final String title;

  /// Text for the confirm button
  final String confirmText;

  /// Text for the cancel button  
  final String cancelText;

  /// List of predefined reasons to choose from
  /// Defaults to [CancellationReasons.orderReasons]
  final List<String> reasons;

  /// Color theme for the dialog (defaults to red)
  final Color themeColor;

  const CancellationReasonDialog({
    super.key,
    this.title = 'Cancel Order?',
    this.confirmText = 'Confirm Cancel',
    this.cancelText = 'Keep Order',
    this.reasons = const [
      'Customer Request',
      'Out of Stock',
      'Kitchen Busy / Closed',
      'Duplicate Order',
      'Other',
    ],
    this.themeColor = Colors.red,
  });

  @override
  State<CancellationReasonDialog> createState() =>
      _CancellationReasonDialogState();
}

class _CancellationReasonDialogState extends State<CancellationReasonDialog> {
  String? _selectedReason;
  final TextEditingController _otherReasonController = TextEditingController();
  final FocusNode _otherFocusNode = FocusNode();
  BuildContext? _otherFieldContext;

  @override
  void dispose() {
    _otherFieldContext = null;
    _otherReasonController.dispose();
    _otherFocusNode.dispose();
    super.dispose();
  }

  void _onReasonSelected(String? value) {
    setState(() {
      _selectedReason = value;
    });

    if (value == 'Other') {
      Future.delayed(const Duration(milliseconds: 100), () {
        if (!mounted) return;
        FocusScope.of(context).requestFocus(_otherFocusNode);
        final fieldCtx = _otherFieldContext;
        if (fieldCtx != null && fieldCtx.mounted) {
          TouchKeyboardScope.openFor(
            fieldCtx,
            _otherReasonController,
            label: 'Other Reason',
            onChanged: (_) {
              if (mounted) setState(() {});
            },
          );
        }
      });
    } else {
      _otherFocusNode.unfocus();
      TouchKeyboardScope.controllerOf(context)?.hide();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final bool isOther = _selectedReason == 'Other';
    final bool isValid = _selectedReason != null &&
        (!isOther || _otherReasonController.text.trim().isNotEmpty);

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 5,
      backgroundColor: colors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: TouchDialogKeyboardHost(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            // Header
            Container(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
              decoration: BoxDecoration(
                color: widget.themeColor.withValues(alpha: 0.1),
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      color: widget.themeColor.withValues(alpha: 0.8)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      widget.title,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: widget.themeColor.withValues(alpha: 0.9),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            
            // Reason List
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Please select a reason:",
                      style: TextStyle(
                        fontWeight: FontWeight.w500, 
                        color: colors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ...widget.reasons.map((reason) {
                      final bool isSelected = _selectedReason == reason;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8.0),
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: isSelected
                                  ? widget.themeColor
                                  : colors.border,
                              width: isSelected ? 2 : 1,
                            ),
                            borderRadius: BorderRadius.circular(8),
                            color: isSelected
                                ? widget.themeColor.withValues(alpha: 0.12)
                                : colors.surfaceSubtle,
                          ),
                          child: RadioListTile<String>(
                            title: Text(
                              reason,
                              style: TextStyle(
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                                color: colors.textPrimary,
                              ),
                            ),
                            value: reason,
                            // ignore: deprecated_member_use
                            groupValue: _selectedReason,
                            // ignore: deprecated_member_use
                            onChanged: _onReasonSelected,
                            activeColor: widget.themeColor,
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      );
                    }),
                    
                    // "Other" text field
                    AnimatedCrossFade(
                      firstChild: const SizedBox(width: double.infinity, height: 0),
                      secondChild: Padding(
                        padding: const EdgeInsets.only(top: 8.0, bottom: 8.0),
                        child: Builder(
                          builder: (fieldCtx) {
                            _otherFieldContext = fieldCtx;
                            return TextField(
                            controller: _otherReasonController,
                            focusNode: _otherFocusNode,
                            onTap: () => TouchKeyboardScope.openFor(
                              fieldCtx,
                              _otherReasonController,
                              label: 'Other Reason',
                              onChanged: (_) => setState(() {}),
                            ),
                            onChanged: (_) => setState(() {}),
                            style: TextStyle(color: colors.textPrimary),
                            decoration: InputDecoration(
                              labelText: 'Specify reason...',
                              hintText: 'e.g. Customer changed mind',
                              filled: true,
                              fillColor: colors.surfaceSubtle,
                              suffixIcon: TouchKeyboardSuffixButton(
                                textController: _otherReasonController,
                                label: 'Other Reason',
                                onChanged: (_) => setState(() {}),
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(
                                  color: widget.themeColor,
                                  width: 2,
                                ),
                              ),
                            ),
                            maxLines: 2,
                          );
                          },
                        ),
                      ),
                      crossFadeState: isOther
                          ? CrossFadeState.showSecond
                          : CrossFadeState.showFirst,
                      duration: const Duration(milliseconds: 200),
                    ),
                  ],
                ),
              ),
            ),
            
            const Divider(height: 1),
            
            // Action Buttons
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(null),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        foregroundColor: colors.textSecondary,
                      ),
                      child: Text(widget.cancelText),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: isValid
                          ? () {
                              String finalReason = _selectedReason!;
                              if (finalReason == 'Other') {
                                finalReason = _otherReasonController.text.trim();
                              }
                              Navigator.of(context).pop(finalReason);
                            }
                          : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: widget.themeColor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        disabledBackgroundColor: widget.themeColor.withValues(alpha: 0.3),
                      ),
                      child: Text(widget.confirmText),
                    ),
                  ),
                ],
              ),
            ),
          ],
          ),
        ),
      ),
    );
  }
}
