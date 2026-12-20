// lib/Screens/pos/components/BulkOrderDialog.dart
// A premium bottom-sheet for adding multiple quantities of a menu item to cart

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../Widgets/pos_touch_keyboard.dart';
import '../../../constants.dart';
import '../../../services/pos/pos_models.dart';

/// Shows a beautiful bulk-quantity picker dialog.
/// Returns [BulkOrderResult] if confirmed, or null if cancelled.
Future<BulkOrderResult?> showBulkOrderDialog(
  BuildContext context, {
  required String productId,
  required String productName,
  required double price,
  String? imageUrl,
  String? categoryName,
  List<PosAddon> addons = const [],
  int initialQuantity = 1,
  String initialNotes = '',
  int maxQuantity = 99,
  String? confirmButtonLabel,
}) {
  return showModalBottomSheet<BulkOrderResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _BulkOrderSheet(
      productId: productId,
      productName: productName,
      price: price,
      imageUrl: imageUrl,
      categoryName: categoryName,
      addons: addons,
      initialQuantity: initialQuantity,
      initialNotes: initialNotes,
      maxQuantity: maxQuantity,
      confirmButtonLabel: confirmButtonLabel,
    ),
  );
}

class BulkOrderResult {
  final int quantity;
  final String notes;

  const BulkOrderResult({required this.quantity, required this.notes});
}

class _BulkOrderSheet extends StatefulWidget {
  final String productId;
  final String productName;
  final double price;
  final String? imageUrl;
  final String? categoryName;
  final List<PosAddon> addons;
  final int initialQuantity;
  final String initialNotes;
  final int maxQuantity;
  final String? confirmButtonLabel;

  const _BulkOrderSheet({
    required this.productId,
    required this.productName,
    required this.price,
    this.imageUrl,
    this.categoryName,
    this.addons = const [],
    this.initialQuantity = 1,
    this.initialNotes = '',
    this.maxQuantity = 99,
    this.confirmButtonLabel,
  });

  @override
  State<_BulkOrderSheet> createState() => _BulkOrderSheetState();
}

class _BulkOrderSheetState extends State<_BulkOrderSheet>
    with SingleTickerProviderStateMixin {
  late int _quantity;
  late TextEditingController _qtyController;
  late TextEditingController _notesController;
  late FocusNode _qtyFocusNode;
  late AnimationController _animController;
  late Animation<double> _scaleAnim;
  TouchKeyboardController? _touchKeyboard;

  int get _maxQty => widget.maxQuantity.clamp(1, 9999);
  int get _qtyMaxLength => _maxQty.toString().length;
  static const int _minQty = 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _touchKeyboard = TouchKeyboardScope.maybeOf(context);
  }

  @override
  void initState() {
    super.initState();
    _quantity = widget.initialQuantity.clamp(_minQty, _maxQty);
    _qtyController = TextEditingController(text: '$_quantity');
    _notesController = TextEditingController(text: widget.initialNotes);
    _qtyFocusNode = FocusNode()
      ..addListener(() {
        if (!_qtyFocusNode.hasFocus &&
            _qtyController.text.trim().isEmpty &&
            mounted) {
          _qtyController.text = '$_quantity';
          _qtyController.selection = TextSelection.collapsed(
            offset: _qtyController.text.length,
          );
        }
      });

    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 120),
      lowerBound: 0.92,
      upperBound: 1.0,
      value: 1.0,
    );
    _scaleAnim = _animController;
  }

  @override
  void dispose() {
    _touchKeyboard?.detachIfMatching(_qtyController);
    _touchKeyboard?.detachIfMatching(_notesController);
    _qtyFocusNode.dispose();
    _qtyController.dispose();
    _notesController.dispose();
    _animController.dispose();
    super.dispose();
  }

  void _setQty(int qty) {
    final clamped = qty.clamp(_minQty, _maxQty);
    final formatted = '$clamped';
    if (clamped == _quantity) {
      if (_qtyController.text != formatted) {
        _qtyController.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: formatted.length),
        );
      }
      return;
    }
    setState(() {
      _quantity = clamped;
      _qtyController.value = TextEditingValue(
        text: formatted,
        selection: TextSelection.collapsed(offset: formatted.length),
      );
    });
    _animController.reverse().then((_) => _animController.forward());
  }

  void _handleQtyChanged(String v) {
    final parsed = int.tryParse(v.trim());
    if (parsed != null) {
      _setQty(parsed);
    }
  }

  void _increment() => _setQty(_quantity + 1);
  void _decrement() => _setQty(_quantity - 1);

  double get _addonTotal =>
      widget.addons.fold(0.0, (s, a) => s + a.totalPrice) * _quantity;

  double get _subtotal => (widget.price * _quantity) + _addonTotal;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF303134) : Colors.white;
    final surfaceColor =
        isDark ? Colors.white.withOpacity(0.05) : Colors.grey[50]!;

    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(28)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.2),
              blurRadius: 24,
              offset: const Offset(0, -4),
            )
          ],
        ),
        child: TouchDialogKeyboardHost(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
            // Handle
            Container(
              margin: const EdgeInsets.only(top: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.withOpacity(0.3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),

            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF8AB4F8), Color(0xFF7C3AED)],
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.add_shopping_cart_rounded,
                        color: Colors.white, size: 22),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.productName,
                          style: GoogleFonts.outfit(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.grey[900],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (widget.categoryName != null)
                          Text(
                            widget.categoryName!,
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              color: const Color(0xFF8AB4F8),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close,
                        color: isDark ? Colors.white54 : Colors.grey[500]),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Price display
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFF8AB4F8).withOpacity(0.07),
                borderRadius: BorderRadius.circular(14),
                border:
                    Border.all(color: const Color(0xFF8AB4F8).withOpacity(0.15)),
              ),
              child: Row(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Unit Price',
                        style: GoogleFonts.inter(
                          fontSize: 11,
                          color: Colors.grey[500],
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        '${AppConstants.currencySymbol}${widget.price.toStringAsFixed(2)}',
                        style: GoogleFonts.outfit(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF8AB4F8),
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  if (widget.addons.isNotEmpty) ...[
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          'Add-ons',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            color: Colors.grey[500],
                          ),
                        ),
                        Text(
                          '+${AppConstants.currencySymbol}${(widget.addons.fold(0.0, (s, a) => s + a.totalPrice)).toStringAsFixed(2)}',
                          style: GoogleFonts.outfit(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.deepPurple[300],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 16),
                  ],
                  AnimatedBuilder(
                    animation: _scaleAnim,
                    builder: (_, child) =>
                        Transform.scale(scale: _scaleAnim.value, child: child),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          'Subtotal',
                          style: GoogleFonts.inter(
                            fontSize: 11,
                            color: Colors.grey[500],
                          ),
                        ),
                        Text(
                          '${AppConstants.currencySymbol}${_subtotal.toStringAsFixed(2)}',
                          style: GoogleFonts.outfit(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF8AB4F8),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Quantity selector
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: surfaceColor,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: isDark
                        ? Colors.white.withOpacity(0.08)
                        : Colors.grey[200]!,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'QUANTITY',
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.grey[500],
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        // Decrement
                        _QtyButton(
                          icon: Icons.remove_rounded,
                          onTap: _decrement,
                          enabled: _quantity > _minQty,
                          color: Colors.red,
                        ),
                        const SizedBox(width: 12),
                        // Quantity text input
                        Expanded(
                          child: Center(
                            child: SizedBox(
                              width: 100,
                              child: Builder(
                                builder: (kbCtx) => TextField(
                                  controller: _qtyController,
                                  focusNode: _qtyFocusNode,
                                  keyboardType: TextInputType.number,
                                  textAlign: TextAlign.center,
                                  onTap: () => TouchKeyboardScope.openFor(
                                    kbCtx,
                                    _qtyController,
                                    label: 'Quantity',
                                    initialSymbols: true,
                                    inputFormatters: [
                                      FilteringTextInputFormatter.digitsOnly,
                                    ],
                                    maxLength: _qtyMaxLength,
                                    onChanged: _handleQtyChanged,
                                  ),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(
                                        _qtyMaxLength),
                                  ],
                                  onChanged: _handleQtyChanged,
                                  style: GoogleFonts.outfit(
                                    fontSize: 36,
                                    fontWeight: FontWeight.bold,
                                    color:
                                        isDark ? Colors.white : Colors.grey[900],
                                  ),
                                  decoration: InputDecoration(
                                    border: InputBorder.none,
                                    contentPadding: EdgeInsets.zero,
                                    suffixIcon: TouchKeyboardSuffixButton(
                                      textController: _qtyController,
                                      label: 'Quantity',
                                      initialSymbols: true,
                                      inputFormatters: [
                                        FilteringTextInputFormatter.digitsOnly,
                                      ],
                                      maxLength: _qtyMaxLength,
                                      onChanged: _handleQtyChanged,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        // Increment
                        _QtyButton(
                          icon: Icons.add_rounded,
                          onTap: _increment,
                          enabled: _quantity < _maxQty,
                          color: Colors.green,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // Quick select chips
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        5,
                        10,
                        15,
                        20,
                        25,
                        50,
                        if (_maxQty >= 100) 100,
                      ].where((n) => n <= _maxQty).map((n) {
                        final isSelected = _quantity == n;
                        return InkWell(
                          onTap: () => _setQty(n),
                          borderRadius: BorderRadius.circular(20),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 6),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFF8AB4F8)
                                  : const Color(0xFF8AB4F8).withOpacity(0.08),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFF8AB4F8)
                                    : const Color(0xFF8AB4F8).withOpacity(0.2),
                              ),
                            ),
                            child: Text(
                              '$n',
                              style: GoogleFonts.outfit(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: isSelected
                                    ? Colors.white
                                    : const Color(0xFF8AB4F8),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 16),

            // Notes field
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Builder(
                builder: (kbCtx) => TextField(
                  controller: _notesController,
                  maxLines: 2,
                  maxLength: 200,
                  onTap: () => TouchKeyboardScope.openFor(
                    kbCtx,
                    _notesController,
                    label: 'Kitchen Notes',
                    maxLength: 200,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Kitchen notes (e.g. no onions, extra sauce)...',
                    hintStyle: TextStyle(
                      color: Colors.grey[400],
                      fontSize: 13,
                    ),
                    prefixIcon: Icon(Icons.notes_rounded,
                        color: Colors.orange[400], size: 20),
                    suffixIcon: TouchKeyboardSuffixButton(
                      textController: _notesController,
                      label: 'Kitchen Notes',
                      maxLength: 200,
                    ),
                  filled: true,
                  fillColor: surfaceColor,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: isDark
                          ? Colors.white.withOpacity(0.08)
                          : Colors.grey[200]!,
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(
                      color: isDark
                          ? Colors.white.withOpacity(0.08)
                          : Colors.grey[200]!,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                        color: Color(0xFF8AB4F8), width: 1.5),
                  ),
                  counterStyle: TextStyle(color: Colors.grey[400], fontSize: 10),
                ),
                style: GoogleFonts.inter(
                  fontSize: 13,
                  color: isDark ? Colors.white : Colors.grey[800],
                ),
              ),
              ),
            ),

            const SizedBox(height: 20),

            // Action Buttons
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        side: BorderSide(
                            color: isDark
                                ? Colors.white.withOpacity(0.1)
                                : Colors.grey[300]!),
                      ),
                      child: Text(
                        'Cancel',
                        style: GoogleFonts.outfit(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white70 : Colors.grey[600],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton.icon(
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        Navigator.pop(
                          context,
                          BulkOrderResult(
                            quantity: _quantity,
                            notes: _notesController.text.trim(),
                          ),
                        );
                      },
                      icon: const Icon(Icons.add_shopping_cart_rounded,
                          size: 20),
                      label: Text(
                        widget.confirmButtonLabel ?? 'Add $_quantity to Cart',
                        style: GoogleFonts.outfit(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF8AB4F8),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        elevation: 2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Quantity control button ────────────────────────────────────────────

class _QtyButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final bool enabled;
  final Color color;

  const _QtyButton({
    required this.icon,
    required this.onTap,
    required this.enabled,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: enabled ? 1.0 : 0.35,
      duration: const Duration(milliseconds: 150),
      child: GestureDetector(
        onTap: enabled ? () {
          HapticFeedback.selectionClick();
          onTap();
        } : null,
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withOpacity(0.3), width: 1.5),
          ),
          child: Icon(icon, color: color, size: 26),
        ),
      ),
    );
  }
}
