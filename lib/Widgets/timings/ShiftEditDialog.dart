import 'package:flutter/material.dart';

class ShiftEditDialog extends StatefulWidget {
  final Map<String, dynamic> initialData;
  final Future<String?> Function(Map<String, dynamic>)? onValidate;

  const ShiftEditDialog({
    super.key, 
    required this.initialData,
    this.onValidate,
  });

  @override
  State<ShiftEditDialog> createState() => _ShiftEditDialogState();
}

class _ShiftEditDialogState extends State<ShiftEditDialog> {
  late String _open;
  late String _close;
  late int _staff;
  late int _required;
  late bool _is24Hours;
  bool _isValidating = false;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _open = widget.initialData['open']?.toString() ??
        widget.initialData['startTime']?.toString() ??
        '09:00';
    _close = widget.initialData['close']?.toString() ??
        widget.initialData['endTime']?.toString() ??
        '22:00';
    _staff = (widget.initialData['staffCount'] as num?)?.toInt() ?? 4;
    final rawReq = (widget.initialData['requiredStaff'] as num?)?.toInt() ?? 4;
    _required = rawReq < 1 ? 1 : rawReq;
    _is24Hours = widget.initialData['is24Hours'] == true;
  }

  bool _crossesMidnight() {
    if (_is24Hours) return false;
    int toMinutes(String hhmm) {
      final parts = hhmm.split(':');
      final h = parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 0) : 0;
      final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
      return h * 60 + m;
    }

    return toMinutes(_close) < toMinutes(_open);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final primary = theme.colorScheme.primary;

    final maxWidth =
        (MediaQuery.sizeOf(context).width - 48).clamp(280.0, 420.0).toDouble();
    return PopScope(
      canPop: !_isValidating,
      child: Dialog(
        backgroundColor: cardBg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: Container(
          width: maxWidth,
          padding: const EdgeInsets.all(28),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'EDIT SHIFT',
                  style: TextStyle(
                      color: theme.textTheme.bodyLarge?.color,
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.5),
                ),
                const SizedBox(height: 20),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _is24Hours,
                  title: Text(
                    'Open 24 Hours',
                    style: TextStyle(
                      color: theme.textTheme.bodyLarge?.color,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  subtitle: Text(
                    'Keeps this shift open continuously across midnight',
                    style: TextStyle(color: theme.hintColor, fontSize: 11),
                  ),
                  onChanged: _isValidating
                      ? null
                      : (v) => setState(() {
                            _is24Hours = v;
                            _errorMsg = null;
                            if (v) {
                              _open = '00:00';
                              _close = '00:00';
                            } else if (_open == _close) {
                              _open = '09:00';
                              _close = '22:00';
                            }
                          }),
                ),
                if (!_is24Hours) ...[
                  const SizedBox(height: 12),
                  _buildTimePicker(
                      'START TIME',
                      _open,
                      (v) => setState(() {
                            _open = v;
                            _errorMsg = null;
                          }),
                      innerBoxBg,
                      glassBorder,
                      primary,
                      theme),
                  const SizedBox(height: 16),
                  _buildTimePicker(
                      'END TIME',
                      _close,
                      (v) => setState(() {
                            _close = v;
                            _errorMsg = null;
                          }),
                      innerBoxBg,
                      glassBorder,
                      primary,
                      theme),
                  if (_crossesMidnight())
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Row(
                        children: [
                          Icon(Icons.nights_stay_outlined,
                              size: 14, color: primary),
                          const SizedBox(width: 6),
                          Text(
                            'Crosses midnight (+1 day)',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                if (_errorMsg != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Row(
                      children: [
                        const Icon(Icons.error_outline,
                            color: Colors.red, size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _errorMsg!,
                            style: const TextStyle(
                                color: Colors.red, fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 24),
                _buildCounter(
                    'STAFF ON DUTY',
                    _staff,
                    (v) => setState(() => _staff = v),
                    primary,
                    theme,
                    isDark,
                    min: 0),
                const SizedBox(height: 16),
                _buildCounter(
                    'REQUIRED STAFF',
                    _required,
                    (v) => setState(() => _required = v),
                    primary,
                    theme,
                    isDark,
                    min: 1),
                const SizedBox(height: 28),
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        onPressed: _isValidating
                            ? null
                            : () => Navigator.pop(context),
                        child: Text('CANCEL',
                            style: TextStyle(
                                color: theme.hintColor,
                                fontWeight: FontWeight.bold)),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _isValidating
                            ? null
                            : () async {
                                if (!_is24Hours && _open == _close) {
                                  setState(() {
                                    _errorMsg =
                                        'Start and end time cannot be identical. Enable "Open 24 Hours" for a full-day shift.';
                                  });
                                  return;
                                }
                                final draft = <String, dynamic>{
                                  'open': _is24Hours ? '00:00' : _open,
                                  'close': _is24Hours ? '00:00' : _close,
                                  'staffCount': _staff,
                                  'requiredStaff': _required < 1 ? 1 : _required,
                                  if (_is24Hours) 'is24Hours': true,
                                };

                                if (widget.onValidate != null) {
                                  setState(() {
                                    _isValidating = true;
                                    _errorMsg = null;
                                  });
                                  try {
                                    final error =
                                        await widget.onValidate!(draft);
                                    if (!mounted) return;
                                    if (error != null) {
                                      setState(() {
                                        _isValidating = false;
                                        _errorMsg = error;
                                      });
                                      return;
                                    }
                                  } catch (_) {
                                    if (!mounted) return;
                                    setState(() {
                                      _isValidating = false;
                                      _errorMsg =
                                          'Could not validate shift. Please try again.';
                                    });
                                    return;
                                  }
                                }

                                if (mounted) Navigator.pop(context, draft);
                              },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primary,
                          foregroundColor: theme.colorScheme.onPrimary,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                          elevation: 0,
                        ),
                        child: _isValidating
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Text('SAVE',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 1)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTimePicker(String label, String value, Function(String) onChanged,
      Color bg, Color border, Color primary, ThemeData theme) {
    return InkWell(
      onTap: _isValidating
          ? null
          : () async {
              final parts = value.split(':');
              final parsedHour =
                  parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 9) : 9;
              final parsedMinute =
                  parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
              final time = await showTimePicker(
                context: context,
                initialTime: TimeOfDay(
                  hour: parsedHour.clamp(0, 23),
                  minute: parsedMinute.clamp(0, 59),
                ),
                builder: (context, child) {
                  return Theme(
                    data: Theme.of(context).copyWith(
                      timePickerTheme: TimePickerThemeData(
                        dayPeriodBorderSide: BorderSide(color: primary),
                        dialHandColor: primary,
                      ),
                    ),
                    child: child!,
                  );
                },
              );
              if (!mounted) return;
              if (time != null) {
                final h = time.hour.toString().padLeft(2, '0');
                final m = time.minute.toString().padLeft(2, '0');
                onChanged('$h:$m');
              }
            },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: bg,
          border: Border.all(color: border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: TextStyle(
                    color: theme.hintColor,
                    fontSize: 12,
                    fontWeight: FontWeight.bold)),
            Row(
              children: [
                Text(value,
                    style: TextStyle(
                        color: theme.textTheme.bodyLarge?.color,
                        fontSize: 16,
                        fontWeight: FontWeight.w600)),
                const SizedBox(width: 8),
                Icon(Icons.access_time, size: 16, color: primary),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCounter(String label, int value, Function(int) onChanged,
      Color primary, ThemeData theme, bool isDark,
      {int min = 0}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label,
            style: TextStyle(
                color: theme.hintColor,
                fontSize: 12,
                fontWeight: FontWeight.bold)),
        Row(
          children: [
            _buildRoundBtn(
                Icons.remove,
                _isValidating
                    ? null
                    : () {
                        if (value > min) onChanged(value - 1);
                      },
                theme,
                isDark),
            SizedBox(
              width: 48,
              child: Text(
                value.toString(),
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: theme.textTheme.bodyLarge?.color,
                    fontSize: 16,
                    fontWeight: FontWeight.w600),
              ),
            ),
            _buildRoundBtn(
                Icons.add, _isValidating ? null : () => onChanged(value + 1), theme, isDark),
          ],
        ),
      ],
    );
  }

  Widget _buildRoundBtn(
      IconData icon, VoidCallback? onTap, ThemeData theme, bool isDark) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF404145) : const Color(0xFFF3F4F6),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 16, color: theme.textTheme.bodyLarge?.color),
      ),
    );
  }
}
