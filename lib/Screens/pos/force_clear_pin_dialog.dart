import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../Widgets/pos_touch_keyboard.dart';

Future<String?> showForceClearPinDialog(
  BuildContext context, {
  required String tableName,
  String message =
      'This will forcefully reset the table status to available and unbind any stuck orders or QR sessions. Default PIN is 1234 if not customized.',
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ForceClearPinDialog(
      title: 'Force Clear $tableName',
      message: message,
      confirmLabel: 'Force Clear',
      destructive: true,
      requireConfirmationPin: false,
    ),
  );
}

Future<String?> showSetForceClearPinDialog(
  BuildContext context, {
  required String branchName,
}) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ForceClearPinDialog(
      title: 'Set Force Clear PIN',
      message:
          'Create a branch-specific manager PIN for force-clearing stuck POS tables in $branchName.',
      confirmLabel: 'Save PIN',
      destructive: false,
      requireConfirmationPin: true,
    ),
  );
}

class _ForceClearPinDialog extends StatefulWidget {
  final String title;
  final String message;
  final String confirmLabel;
  final bool destructive;
  final bool requireConfirmationPin;

  const _ForceClearPinDialog({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.destructive,
    required this.requireConfirmationPin,
  });

  @override
  State<_ForceClearPinDialog> createState() => _ForceClearPinDialogState();
}

class _ForceClearPinDialogState extends State<_ForceClearPinDialog> {
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  final FocusNode _pinFocus = FocusNode();
  final FocusNode _confirmFocus = FocusNode();
  bool _obscure = true;
  bool _editingConfirm = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pinFocus.addListener(() {
      if (_pinFocus.hasFocus && mounted) {
        setState(() => _editingConfirm = false);
      }
    });
    _confirmFocus.addListener(() {
      if (_confirmFocus.hasFocus && mounted) {
        setState(() => _editingConfirm = true);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pinFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _pinController.dispose();
    _confirmController.dispose();
    _pinFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  void _submit() {
    final pin = _pinController.text.trim();
    final confirm = _confirmController.text.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      setState(() => _error = 'PIN must be 4-8 digits.');
      return;
    }
    if (widget.requireConfirmationPin && pin != confirm) {
      setState(() => _error = 'PINs do not match.');
      _confirmFocus.requestFocus();
      return;
    }
    Navigator.of(context).pop(pin);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final actionColor = widget.destructive ? scheme.error : scheme.primary;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: actionColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              widget.destructive
                  ? Icons.warning_amber_rounded
                  : Icons.lock_reset_rounded,
              color: actionColor,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(widget.title)),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.message,
                style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _pinController,
                focusNode: _pinFocus,
                obscureText: _obscure,
                keyboardType: TextInputType.number,
                textInputAction: widget.requireConfirmationPin
                    ? TextInputAction.next
                    : TextInputAction.done,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(8),
                ],
                onTap: () => setState(() => _editingConfirm = false),
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) {
                  if (widget.requireConfirmationPin) {
                    setState(() => _editingConfirm = true);
                    _confirmFocus.requestFocus();
                  } else {
                    _submit();
                  }
                },
                decoration: InputDecoration(
                  labelText: 'Manager PIN',
                  hintText: '4-8 digits (default: 1234)',
                  helperText:
                      'Default PIN is 1234 if not customized in Table Management',
                  prefixIcon: const Icon(Icons.pin_rounded),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? 'Show PIN' : 'Hide PIN',
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              if (widget.requireConfirmationPin) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _confirmController,
                  focusNode: _confirmFocus,
                  obscureText: _obscure,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(8),
                  ],
                  onTap: () => setState(() => _editingConfirm = true),
                  onChanged: (_) => setState(() => _error = null),
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: 'Confirm PIN',
                    prefixIcon: const Icon(Icons.verified_user_outlined),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(
                    color: scheme.error,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              PosTouchNumpad(
                controller: (_editingConfirm && widget.requireConfirmationPin)
                    ? _confirmController
                    : _pinController,
                allowDecimal: false,
                maxLength: 8,
                replaceDefaultZero: false,
                hideDotInIntMode: true,
                compact: true,
                onChanged: (_) => setState(() => _error = null),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: actionColor,
            foregroundColor: widget.destructive ? scheme.onError : null,
          ),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
