import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme_tokens.dart';

/// Shared touch-first numeric keypad for keyboardless 1024x768 POS screens.
/// Supports PIN entry, currency floats (Open/Close Register), discounts & phone numbers.
class PosTouchNumpad extends StatelessWidget {
  final TextEditingController controller;
  final bool allowDecimal;
  final int maxDecimals;
  final int? maxLength;
  final bool replaceDefaultZero;
  final List<String> presets;
  final String? presetPrefix;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onSubmit;
  final String submitLabel;
  final bool compact;
  final bool hideDotInIntMode;

  const PosTouchNumpad({
    super.key,
    required this.controller,
    this.allowDecimal = true,
    this.maxDecimals = 2,
    this.maxLength,
    this.replaceDefaultZero = true,
    this.presets = const [],
    this.presetPrefix,
    this.onChanged,
    this.onSubmit,
    this.submitLabel = 'OK',
    this.compact = false,
    this.hideDotInIntMode = false,
  });

  void _emit(String next) {
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    onChanged?.call(next);
  }

  void _handleKeyTap(String key) {
    final current = controller.text;

    if (key == 'CLEAR') {
      _emit('');
      return;
    }

    if (key == 'BACKSPACE') {
      if (current.isEmpty) return;
      final sel = controller.selection;
      if (sel.isValid && sel.start != sel.end && sel.end <= current.length) {
        final next = current.replaceRange(sel.start, sel.end, '');
        controller.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: sel.start),
        );
        onChanged?.call(next);
        return;
      }
      _emit(current.substring(0, current.length - 1));
      return;
    }

    if (key == '.') {
      if (!allowDecimal) return;
      if (replaceDefaultZero && (current == '0.00' || current == '0' || current.isEmpty)) {
        _emit('0.');
        return;
      }
      if (current.contains('.')) return;
      if (maxLength != null && current.length >= maxLength!) return;
      _emit('$current.');
      return;
    }

    // Numeric digit 0-9
    if (replaceDefaultZero && allowDecimal && (current == '0.00' || current == '0')) {
      _emit(key);
      return;
    }

    if (maxLength != null && current.length >= maxLength!) {
      return;
    }

    if (allowDecimal && current.contains('.')) {
      final dotIdx = current.indexOf('.');
      final decimalsAfterDot = current.length - dotIdx - 1;
      if (decimalsAfterDot >= maxDecimals) {
        return;
      }
    }

    final next = '$current$key';
    _emit(next);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final double keyHeight = compact ? 44 : 52;
    final double gap = compact ? 6 : 8;

    final media = MediaQuery.of(context);
    final clampedMedia = media.copyWith(
      textScaler: media.textScaler.clamp(
        minScaleFactor: 0.85,
        maxScaleFactor: 1.25,
      ),
    );

    Widget buildKey(
      String label, {
      IconData? icon,
      VoidCallback? onTap,
      Color? bg,
      Color? fg,
      bool isPrimary = false,
    }) {
      final effectiveBg = isPrimary
          ? colors.primary
          : bg ?? (isDark ? colors.surfaceRaised : colors.surface);
      final rawFg = isPrimary
          ? colors.onPrimary
          : fg ?? colors.textPrimary;
      final bgBrightness = ThemeData.estimateBrightnessForColor(effectiveBg);
      final fgBrightness = ThemeData.estimateBrightnessForColor(rawFg);
      final effectiveFg = bgBrightness == fgBrightness
          ? (bgBrightness == Brightness.dark
              ? Colors.white
              : const Color(0xFF111827))
          : rawFg;

      return Expanded(
        child: Material(
          color: effectiveBg,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: onTap ?? () => _handleKeyTap(label),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: keyHeight,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isPrimary ? colors.primary : colors.border,
                ),
              ),
              child: icon != null
                  ? Icon(icon, size: compact ? 18 : 20, color: effectiveFg)
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          maxLines: 1,
                          softWrap: false,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            inherit: false,
                            fontFamily: 'Roboto',
                            fontFamilyFallback: const [
                              'NotoSansArabic',
                              'sans-serif',
                            ],
                            fontSize: compact ? 16 : 19,
                            fontWeight: FontWeight.w700,
                            height: 1.1,
                            color: effectiveFg,
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      );
    }

    final bottomLeftKey = allowDecimal
        ? buildKey('.')
        : (hideDotInIntMode
            ? buildKey(
                'CLR',
                onTap: () => _handleKeyTap('CLEAR'),
                bg: colors.surfaceSubtle,
                fg: colors.textSecondary,
              )
            : buildKey(
                'Clear',
                onTap: () => _handleKeyTap('CLEAR'),
                bg: colors.surfaceSubtle,
                fg: colors.textSecondary,
              ));

    return Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: clampedMedia,
        child: Container(
          padding: EdgeInsets.all(compact ? 8 : 10),
          decoration: BoxDecoration(
            color: colors.surfaceSubtle,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.border),
          ),
          child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (presets.isNotEmpty) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: presets.map((preset) {
                  return ActionChip(
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      presetPrefix != null ? '$presetPrefix$preset' : preset,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: colors.primary,
                      ),
                    ),
                    backgroundColor:
                        colors.primary.withValues(alpha: isDark ? 0.16 : 0.10),
                    side: BorderSide(
                      color: colors.primary.withValues(alpha: 0.30),
                    ),
                    onPressed: () => _emit(preset),
                  );
                }).toList(),
              ),
            ),
            SizedBox(height: gap),
          ],
          Row(
            children: [
              buildKey('1'),
              SizedBox(width: gap),
              buildKey('2'),
              SizedBox(width: gap),
              buildKey('3'),
            ],
          ),
          SizedBox(height: gap),
          Row(
            children: [
              buildKey('4'),
              SizedBox(width: gap),
              buildKey('5'),
              SizedBox(width: gap),
              buildKey('6'),
            ],
          ),
          SizedBox(height: gap),
          Row(
            children: [
              buildKey('7'),
              SizedBox(width: gap),
              buildKey('8'),
              SizedBox(width: gap),
              buildKey('9'),
            ],
          ),
          SizedBox(height: gap),
          Row(
            children: [
              bottomLeftKey,
              SizedBox(width: gap),
              buildKey('0'),
              SizedBox(width: gap),
              buildKey(
                'BACKSPACE',
                icon: Icons.backspace_outlined,
                onTap: () => _handleKeyTap('BACKSPACE'),
                bg: colors.surfaceSubtle,
                fg: colors.danger,
              ),
            ],
          ),
          if (allowDecimal || onSubmit != null) ...[
            SizedBox(height: gap),
            Row(
              children: [
                if (allowDecimal)
                  buildKey(
                    'Clear',
                    onTap: () => _handleKeyTap('CLEAR'),
                    bg: colors.surfaceRaised,
                    fg: colors.textSecondary,
                  ),
                if (allowDecimal && onSubmit != null) SizedBox(width: gap),
                if (onSubmit != null)
                  buildKey(
                    submitLabel,
                    onTap: onSubmit,
                    isPrimary: true,
                  ),
              ],
            ),
          ],
        ],
      ),
        ),
      ),
    );
  }
}

/// Manages active controller binding for the built-in QWERTY touch keyboard.
class TouchKeyboardController extends ChangeNotifier {
  TextEditingController? _activeController;
  ValueChanged<String>? _onChanged;
  VoidCallback? _onSubmitted;
  String? _fieldLabel;
  bool _visible = false;
  bool _shift = false;
  bool _symbolsMode = false;
  List<TextInputFormatter>? _inputFormatters;
  int? _maxLength;

  bool get isVisible => _visible && _activeController != null;
  bool get isShift => _shift;
  bool get isSymbolsMode => _symbolsMode;
  String? get fieldLabel => _fieldLabel;
  TextEditingController? get activeController => _activeController;

  void openFor(
    TextEditingController controller, {
    String? label,
    ValueChanged<String>? onChanged,
    VoidCallback? onSubmitted,
    bool initialSymbols = false,
    List<TextInputFormatter>? inputFormatters,
    int? maxLength,
  }) {
    _activeController = controller;
    _fieldLabel = label;
    _onChanged = onChanged;
    _onSubmitted = onSubmitted;
    _symbolsMode = initialSymbols;
    _inputFormatters = inputFormatters;
    _maxLength = maxLength;
    _visible = true;
    notifyListeners();
  }

  void hide() {
    if (!_visible) return;
    _visible = false;
    notifyListeners();
  }

  void detachIfMatching(TextEditingController controller) {
    if (_activeController == controller) {
      _activeController = null;
      _visible = false;
      notifyListeners();
    }
  }

  void toggleShift() {
    _shift = !_shift;
    notifyListeners();
  }

  void toggleSymbols() {
    _symbolsMode = !_symbolsMode;
    notifyListeners();
  }

  void insertText(String input) {
    final ctrl = _activeController;
    if (ctrl == null) return;
    final text = ctrl.text;
    final sel = ctrl.selection;
    final start = (sel.isValid && sel.start >= 0 && sel.start <= text.length)
        ? sel.start
        : text.length;
    final end = (sel.isValid && sel.end >= 0 && sel.end <= text.length)
        ? sel.end
        : text.length;
    final toInsert = (_shift && !_symbolsMode && input.length == 1)
        ? input.toUpperCase()
        : input;
    final next = text.replaceRange(start, end, toInsert);
    var candidate = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + toInsert.length),
    );
    final formatters = _inputFormatters;
    if (formatters != null && formatters.isNotEmpty) {
      final oldValue = ctrl.value;
      for (final formatter in formatters) {
        candidate = formatter.formatEditUpdate(oldValue, candidate);
      }
    }
    final limit = _maxLength;
    if (limit != null && limit > 0 && candidate.text.length > limit) {
      final truncated = candidate.text.substring(0, limit);
      candidate = TextEditingValue(
        text: truncated,
        selection: TextSelection.collapsed(
          offset: candidate.selection.baseOffset.clamp(0, truncated.length),
        ),
      );
    }
    ctrl.value = candidate;
    if (_shift && input.length == 1) {
      _shift = false;
      notifyListeners();
    }
    _onChanged?.call(candidate.text);
  }

  void backspace() {
    final ctrl = _activeController;
    if (ctrl == null) return;
    final text = ctrl.text;
    if (text.isEmpty) return;
    final sel = ctrl.selection;
    if (sel.isValid && sel.start >= 0 && sel.end <= text.length) {
      if (sel.start != sel.end) {
        final next = text.replaceRange(sel.start, sel.end, '');
        ctrl.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: sel.start),
        );
        _onChanged?.call(next);
        return;
      }
      if (sel.start > 0) {
        final next = text.replaceRange(sel.start - 1, sel.start, '');
        ctrl.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: sel.start - 1),
        );
        _onChanged?.call(next);
        return;
      }
    }
    final next = text.substring(0, text.length - 1);
    ctrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _onChanged?.call(next);
  }

  void clear() {
    final ctrl = _activeController;
    if (ctrl == null) return;
    ctrl.value = const TextEditingValue(
      text: '',
      selection: TextSelection.collapsed(offset: 0),
    );
    _onChanged?.call('');
  }

  void submit() {
    _visible = false;
    notifyListeners();
    _onSubmitted?.call();
  }
}

/// Inherited accessor for the nearest [TouchKeyboardController].
class TouchKeyboardScope extends InheritedNotifier<TouchKeyboardController> {
  const TouchKeyboardScope({
    super.key,
    required TouchKeyboardController controller,
    required super.child,
  }) : super(notifier: controller);

  static TouchKeyboardController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<TouchKeyboardScope>()
        ?.notifier;
  }

  /// Opens the nearest touch keyboard without registering a dependency.
  static void openFor(
    BuildContext context,
    TextEditingController textController, {
    String? label,
    ValueChanged<String>? onChanged,
    VoidCallback? onSubmitted,
    bool initialSymbols = false,
    List<TextInputFormatter>? inputFormatters,
    int? maxLength,
  }) {
    final scope = context
        .getInheritedWidgetOfExactType<TouchKeyboardScope>()
        ?.notifier;
    scope?.openFor(
      textController,
      label: label,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      initialSymbols: initialSymbols,
      inputFormatters: inputFormatters,
      maxLength: maxLength,
    );
  }

  /// Looks up the nearest [TouchKeyboardController] without registering a rebuild dependency.
  static TouchKeyboardController? controllerOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<TouchKeyboardScope>()
        ?.notifier;
  }
}

/// Hosts a collapsible docked [PosTouchQwertyKeyboard] below [child].
class TouchKeyboardHost extends StatefulWidget {
  final Widget child;
  final TouchKeyboardController? controller;

  const TouchKeyboardHost({
    super.key,
    required this.child,
    this.controller,
  });

  @override
  State<TouchKeyboardHost> createState() => _TouchKeyboardHostState();
}

class _TouchKeyboardHostState extends State<TouchKeyboardHost> {
  late TouchKeyboardController _controller;
  late bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? TouchKeyboardController();
  }

  @override
  void didUpdateWidget(covariant TouchKeyboardHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (_ownsController) _controller.dispose();
      _ownsController = widget.controller == null;
      _controller = widget.controller ?? TouchKeyboardController();
    }
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TouchKeyboardScope(
      controller: _controller,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Column(
            children: [
              Expanded(child: widget.child),
              if (_controller.isVisible)
                PosTouchQwertyKeyboard(controller: _controller),
            ],
          );
        },
      ),
    );
  }
}

/// Hosts a docked [PosTouchQwertyKeyboard] inside a modal dialog without overflow on 1024x768.
class TouchDialogKeyboardHost extends StatefulWidget {
  final Widget child;

  const TouchDialogKeyboardHost({super.key, required this.child});

  @override
  State<TouchDialogKeyboardHost> createState() =>
      _TouchDialogKeyboardHostState();
}

class _TouchDialogKeyboardHostState extends State<TouchDialogKeyboardHost> {
  final TouchKeyboardController _controller = TouchKeyboardController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TouchKeyboardScope(
      controller: _controller,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: widget.child),
              if (_controller.isVisible) ...[
                const SizedBox(height: 8),
                PosTouchQwertyKeyboard(controller: _controller, compact: true),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Compact built-in on-screen QWERTY + Email/Symbols keyboard for touchscreen POS.
class PosTouchQwertyKeyboard extends StatelessWidget {
  final TouchKeyboardController controller;
  final bool compact;

  const PosTouchQwertyKeyboard({
    super.key,
    required this.controller,
    this.compact = false,
  });

  static const _alphaRows = [
    ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'],
    ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'],
    ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', '@'],
    ['z', 'x', 'c', 'v', 'b', 'n', 'm', '.', '_', '-'],
  ];

  static const _symbolRows = [
    ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'],
    ['!', '@', '#', r'$', '%', '&', '*', '(', ')', '/'],
    ['-', '_', '+', '=', ':', ';', ',', '.', '?', '!'],
    ['.com', '.qa', 'gmail.com', "'", '"', '#', '%', '+', '(', ')'],
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rows = controller.isSymbolsMode ? _symbolRows : _alphaRows;
    final double keyH = compact ? 34 : 38;

    Widget buildCharKey(
      String label, {
      int flex = 1,
      VoidCallback? onTap,
      IconData? icon,
      Color? bg,
      Color? fg,
    }) {
      final display = (!controller.isSymbolsMode && controller.isShift && label.length == 1)
          ? label.toUpperCase()
          : label;

      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Material(
            color: bg ?? (isDark ? colors.surfaceRaised : colors.surface),
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              onTap: onTap ?? () => controller.insertText(label),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                height: keyH,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.border),
                ),
                child: icon != null
                    ? Icon(icon, size: 17, color: fg ?? colors.textPrimary)
                    : Text(
                        display,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: label.length > 2 ? 11.5 : 14,
                          fontWeight: FontWeight.w600,
                          color: fg ?? colors.textPrimary,
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: colors.surfaceSubtle,
      elevation: 8,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(8, compact ? 4 : 6, 8, compact ? 6 : 8),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.borderStrong)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.keyboard_rounded, size: 15, color: colors.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    controller.fieldLabel != null
                        ? 'Typing: ${controller.fieldLabel}'
                        : 'On-Screen Keyboard',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: controller.clear,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('Clear', style: TextStyle(fontSize: 11.5)),
                ),
                TextButton.icon(
                  onPressed: controller.hide,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.keyboard_hide_rounded, size: 15),
                  label: const Text('Hide', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
            for (final row in rows)
              Row(
                children: row.map((key) => buildCharKey(key)).toList(),
              ),
            Row(
              children: [
                buildCharKey(
                  controller.isSymbolsMode ? 'ABC' : '?123',
                  flex: 2,
                  onTap: controller.toggleSymbols,
                  bg: colors.surfaceRaised,
                ),
                buildCharKey(
                  'Shift',
                  flex: 2,
                  icon: controller.isShift
                      ? Icons.keyboard_capslock_rounded
                      : Icons.arrow_upward_rounded,
                  onTap: controller.toggleShift,
                  bg: controller.isShift
                      ? colors.primary.withValues(alpha: 0.16)
                      : colors.surfaceRaised,
                  fg: controller.isShift ? colors.primary : colors.textPrimary,
                ),
                buildCharKey(
                  'Space',
                  flex: 4,
                  onTap: () => controller.insertText(' '),
                ),
                buildCharKey(
                  '⌫',
                  flex: 2,
                  icon: Icons.backspace_outlined,
                  onTap: controller.backspace,
                  bg: colors.surfaceRaised,
                  fg: colors.danger,
                ),
                buildCharKey(
                  'Done',
                  flex: 2,
                  onTap: controller.submit,
                  bg: colors.primary,
                  fg: colors.onPrimary,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Convenience keyboard toggle suffix icon for TextField / TextFormField inside POS/Login.
class TouchKeyboardSuffixButton extends StatelessWidget {
  final TextEditingController textController;
  final String? label;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onSubmitted;
  final bool initialSymbols;
  final List<TextInputFormatter>? inputFormatters;
  final int? maxLength;

  const TouchKeyboardSuffixButton({
    super.key,
    required this.textController,
    this.label,
    this.onChanged,
    this.onSubmitted,
    this.initialSymbols = false,
    this.inputFormatters,
    this.maxLength,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Open On-Screen Keyboard',
      icon: Icon(
        Icons.keyboard_alt_outlined,
        size: 19,
        color: context.appColors.textMuted,
      ),
      onPressed: () {
        TouchKeyboardScope.openFor(
          context,
          textController,
          label: label,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          initialSymbols: initialSymbols,
          inputFormatters: inputFormatters,
          maxLength: maxLength,
        );
      },
    );
  }
}
