import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../Widgets/pos_touch_keyboard.dart';
import '../../constants.dart';
import '../../main.dart';
import '../../services/pos/pos_firestore_mutation_service.dart';
import '../../services/pos/pos_service.dart';

Future<String?> showForceClearPinDialog(
  BuildContext context, {
  required String tableName,
  String message =
      'Enter any authorized branch manager\'s login PIN to forcefully reset the table status to available and unbind any stuck orders or QR sessions.',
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
      title: 'Set Backup Branch PIN',
      message:
          'Individual manager login PINs work automatically for approvals in $branchName. This sets an optional shared backup PIN.',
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
                  hintText: 'Enter 4-8 digit PIN',
                  helperText:
                      'Use the branch manager PIN configured in Table Management',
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

/// Displays a blocking loading animation dialog while [task] executes and
/// closes it automatically when [task] finishes or throws.
Future<T> runWithPosLoadingOverlay<T>(
  BuildContext context, {
  required String message,
  String? subtitle,
  required Future<T> Function() task,
}) async {
  var overlayOpen = true;
  final navigator = Navigator.of(context, rootNavigator: true);
  unawaited(
    showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (_) => _PosLoadingDialog(
        message: message,
        subtitle: subtitle,
      ),
    ).whenComplete(() {
      overlayOpen = false;
    }),
  );

  // Yield one microtask so the dialog mounts cleanly before fast failures pop it.
  await Future<void>.delayed(Duration.zero);
  try {
    return await task();
  } finally {
    if (overlayOpen && navigator.canPop()) {
      navigator.pop();
    }
  }
}

class _PosLoadingDialog extends StatelessWidget {
  final String message;
  final String? subtitle;

  const _PosLoadingDialog({
    required this.message,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      child: Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 18),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      message,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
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

/// Formats a concise operational summary after force clearing a table.
String formatForceClearSummary(
  TableForceClearResult result, {
  String? tableName,
}) {
  final target = (tableName != null && tableName.trim().isNotEmpty)
      ? 'Table ${tableName.trim()}'
      : 'Table';
  final parts = <String>[];
  if (result.unpaidOrdersCancelled > 0) {
    parts.add('${result.unpaidOrdersCancelled} unpaid cancelled');
  }
  if (result.paidOrdersCompleted > 0) {
    parts.add('${result.paidOrdersCompleted} paid completed');
  }
  if (result.paidOrdersReleasedToKitchen > 0) {
    parts.add('${result.paidOrdersReleasedToKitchen} kept in kitchen');
  }
  if (result.qrSessionsClosed > 0) {
    parts.add('${result.qrSessionsClosed} QR session(s) closed');
  }
  if (parts.isEmpty) {
    return '$target cleared.';
  }
  return '$target cleared: ${parts.join(', ')}.';
}

/// Prompts for Manager PIN, executes force clear with a loading indicator,
/// and if prepaid orders are still active in the kitchen, asks whether to
/// release only the table or complete those orders too.
Future<TableForceClearResult?> executeForceClearWithPrompts(
  BuildContext context, {
  required PosService posService,
  required UserScopeService userScope,
  required String branchId,
  required String tableId,
  String? tableName,
  String dialogMessage =
      'This will forcefully reset the table status to available and unbind any stuck orders or QR sessions. Only use it if the table is stuck after payment.',
  String reason = 'Table forcefully cleared',
}) async {
  final displayTable = tableName ?? tableId;
  final managerPin = await showForceClearPinDialog(
    context,
    tableName: displayTable,
    message: dialogMessage,
  );
  if (managerPin == null || !context.mounted) return null;

  try {
    return await runWithPosLoadingOverlay(
      context,
      message: 'Force clearing $displayTable...',
      subtitle: 'Verifying Manager PIN and updating table state',
      task: () => posService.forceClearTable(
        branchId: branchId,
        tableId: tableId,
        tableName: tableName,
        userScope: userScope,
        managerPin: managerPin,
        reason: reason,
      ),
    );
  } on PosTableActionException catch (e) {
    if (e.reason != 'prepaid_in_flight_confirmation_required' ||
        !context.mounted) {
      rethrow;
    }
    final rawOrders = e.details?['prepaidInFlightOrders'];
    final inFlightOrders = rawOrders is List
        ? rawOrders
            .whereType<Map>()
            .map((entry) => Map<String, dynamic>.from(entry))
            .toList(growable: false)
        : const <Map<String, dynamic>>[];

    final resolution = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _PrepaidInFlightForceClearDialog(
        tableName: displayTable,
        orders: inFlightOrders,
      ),
    );
    if (resolution == null || !context.mounted) return null;

    return await runWithPosLoadingOverlay(
      context,
      message: resolution == 'release_table_only'
          ? 'Releasing $displayTable...'
          : 'Completing paid orders & clearing $displayTable...',
      subtitle: 'Finalizing atomic table update',
      task: () => posService.forceClearTable(
        branchId: branchId,
        tableId: tableId,
        tableName: tableName,
        userScope: userScope,
        managerPin: managerPin,
        reason: reason,
        prepaidInFlightResolution: resolution,
      ),
    );
  }
}

class _PrepaidInFlightForceClearDialog extends StatelessWidget {
  final String tableName;
  final List<Map<String, dynamic>> orders;

  const _PrepaidInFlightForceClearDialog({
    required this.tableName,
    required this.orders,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final currency = AppConstants.currencySymbol;
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.restaurant_rounded, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Prepaid Kitchen Orders ($tableName)'),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'The following prepaid dine-in order(s) are still active in the kitchen. Choose how to proceed:',
            ),
            const SizedBox(height: 12),
            if (orders.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: orders.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (_, index) {
                    final order = orders[index];
                    final numLabel =
                        (order['orderNumber'] ?? order['id'] ?? '').toString();
                    final status = (order['status'] ?? 'pending').toString();
                    final paid =
                        (order['paidAmount'] as num?)?.toDouble() ?? 0.0;
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest
                            .withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Order #$numLabel • ${status.toUpperCase()}',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          Text(
                            '$currency${paid.toStringAsFixed(2)} paid',
                            style: TextStyle(
                              color: Colors.green.shade700,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            const SizedBox(height: 12),
            Text(
              '• Release Table Only: Frees the table now and keeps KDS tickets active until served.\n'
              '• Complete Paid Orders: Marks those prepaid orders completed now and removes them from KDS.',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop('release_table_only'),
          child: const Text('Release Table Only'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop('complete_orders'),
          style: ElevatedButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
          child: const Text('Complete Paid Orders'),
        ),
      ],
    );
  }
}
