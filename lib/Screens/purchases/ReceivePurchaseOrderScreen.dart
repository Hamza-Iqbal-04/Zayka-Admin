import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:image_picker/image_picker.dart';
import 'package:firebase_storage/firebase_storage.dart';
import '../../Models/IngredientModel.dart';
import '../../main.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/app_form_components.dart';
import '../../services/inventory/purchase_order_service.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../Widgets/BarcodeScannerListener.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/display_name_formatter.dart';

class ReceivePurchaseOrderScreen extends StatefulWidget {
  final Map<String, dynamic> purchaseOrder;
  const ReceivePurchaseOrderScreen({super.key, required this.purchaseOrder});

  @override
  State<ReceivePurchaseOrderScreen> createState() =>
      _ReceivePurchaseOrderScreenState();
}

class _ReceivePurchaseOrderScreenState
    extends State<ReceivePurchaseOrderScreen> {
  late final PurchaseOrderService _service;
  bool _serviceInitialized = false;
  final TextEditingController _notesCtrl = TextEditingController();
  final TextEditingController _supplierReviewCtrl = TextEditingController();
  final Map<int, TextEditingController> _receivedQtyCtrls = {};
  final Map<int, FocusNode> _receivedQtyFocusNodes = {};
  final Map<int, TextEditingController> _discrepancyNoteCtrls = {};
  final Map<int, Set<String>> _discrepancyFlags = {};
  final Map<String, IngredientModel> _ingredientCache = {};
  final Map<int, DateTime?> _expiryDates = {};
  final Map<int, bool> _isCustomExpiry = {};
  final Map<int, TextEditingController> _lotNumberCtrls = {};
  bool _isSaving = false;
  bool _fullReceipt = true;
  bool _userExplicitlySetFullReceipt = false;
  int _etaRating = 0;
  int _qualityRating = 0;
  DateTime _receivedDate = DateTime.now();
  late final String _receiptOperationId;

  String _friendlyError(Object error, String fallback) {
    final raw = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    if (raw.isEmpty ||
        raw.contains('cloud_firestore') ||
        raw.contains('package:') ||
        raw.contains('permission-denied')) {
      return fallback;
    }
    return raw;
  }

  Uint8List? _deliveryNoteBytes;
  String? _deliveryNoteFileName;
  final ImagePicker _picker = ImagePicker();

  List<Map<String, dynamic>> get _lineItems => List<Map<String, dynamic>>.from(
      widget.purchaseOrder['lineItems'] as List? ?? []);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _service = Provider.of<PurchaseOrderService>(context, listen: false);
      _loadIngredients();
    }
  }

  Future<void> _loadIngredients() async {
    final ingService = Provider.of<IngredientService>(context, listen: false);
    final ids = _lineItems
        .map((item) => (item['ingredientId'] ?? '').toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    if (ids.isEmpty) return;
    try {
      final futures = ids.map((id) => ingService.getIngredient(id));
      final results = await Future.wait(futures);
      for (final ing in results) {
        if (ing != null) {
          _ingredientCache[ing.id] = ing;
        }
      }
      _initializeExpiryDates();
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('Error loading ingredients for PO receipt: $e');
    }
  }

  void _initializeExpiryDates() {
    for (var i = 0; i < _lineItems.length; i++) {
      if (_isCustomExpiry[i] == true) continue;
      final ingredientId =
          (_lineItems[i]['ingredientId'] ?? '').toString().trim();
      final ing = _ingredientCache[ingredientId];
      if (ing != null && ing.shelfLifeDays != null && ing.shelfLifeDays! > 0) {
        _expiryDates[i] = _receivedDate.add(Duration(days: ing.shelfLifeDays!));
      } else if (_lineItems[i]['expiryDate'] != null) {
        final raw = _lineItems[i]['expiryDate'];
        if (raw is Timestamp) {
          _expiryDates[i] = raw.toDate();
        } else if (raw is DateTime) {
          _expiryDates[i] = raw;
        } else if (raw is String) {
          _expiryDates[i] = DateTime.tryParse(raw);
        }
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _receiptOperationId =
        'po_receive_${widget.purchaseOrder['id']}_${DateTime.now().millisecondsSinceEpoch}';
    bool allFulfilled = true;
    for (int i = 0; i < _lineItems.length; i++) {
      final ordered = _safeDouble(_lineItems[i]['orderedQty']);
      final alreadyReceived = _safeDouble(_lineItems[i]['receivedQty']);
      final remaining = (ordered - alreadyReceived).clamp(0.0, double.infinity);
      final defaultReceiveNow = remaining > 0 ? remaining : 0.0;
      final defaultText = defaultReceiveNow > 0
          ? (defaultReceiveNow == defaultReceiveNow.roundToDouble()
              ? defaultReceiveNow.toInt().toString()
              : defaultReceiveNow.toString())
          : '0';

      _receivedQtyCtrls[i] = TextEditingController(text: defaultText);
      _receivedQtyFocusNodes[i] = FocusNode();
      _discrepancyNoteCtrls[i] = TextEditingController(
        text: (_lineItems[i]['discrepancyNote'] ?? '').toString(),
      );
      _discrepancyFlags[i] = Set<String>.from(
        _lineItems[i]['discrepancyFlags'] as List? ?? const [],
      );
      _lotNumberCtrls[i] = TextEditingController(
        text: (_lineItems[i]['vendorBatchNumber'] ??
                _lineItems[i]['lotNumber'] ??
                '')
            .toString(),
      );
      _isCustomExpiry[i] = false;

      final rawExpiry = _lineItems[i]['expiryDate'];
      if (rawExpiry is Timestamp) {
        _expiryDates[i] = rawExpiry.toDate();
      } else if (rawExpiry is DateTime) {
        _expiryDates[i] = rawExpiry;
      } else if (rawExpiry is String) {
        _expiryDates[i] = DateTime.tryParse(rawExpiry);
      }

      if (alreadyReceived + defaultReceiveNow < ordered - 0.0001) {
        allFulfilled = false;
      }
    }
    _fullReceipt = allFulfilled;
  }

  void _recalculateFullReceipt() {
    if (_userExplicitlySetFullReceipt) return;
    bool allFulfilled = true;
    for (int i = 0; i < _lineItems.length; i++) {
      final ordered = _safeDouble(_lineItems[i]['orderedQty']);
      final alreadyReceived = _safeDouble(_lineItems[i]['receivedQty']);
      final receiveNow = _safeDouble(_qtyControllerFor(i, 0).text);
      if ((alreadyReceived + receiveNow) < ordered - 0.0001) {
        allFulfilled = false;
        break;
      }
    }
    if (_fullReceipt != allFulfilled) {
      setState(() => _fullReceipt = allFulfilled);
    }
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    _supplierReviewCtrl.dispose();
    for (final c in _receivedQtyCtrls.values) {
      c.dispose();
    }
    for (final f in _receivedQtyFocusNodes.values) {
      f.dispose();
    }
    for (final c in _discrepancyNoteCtrls.values) {
      c.dispose();
    }
    for (final c in _lotNumberCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _buildTextInput({
    required TextEditingController controller,
    FocusNode? focusNode,
    required String label,
    IconData? icon,
    TextInputType? keyboardType,
    int maxLines = 1,
    bool required = false,
    ValueChanged<String>? onChanged,
    TextInputAction? textInputAction,
    void Function(String)? onFieldSubmitted,
  }) {
    final colors = context.appColors;
    final primary = colors.primary;
    return TextFormField(
      controller: controller,
      focusNode: focusNode,
      onChanged: onChanged,
      keyboardType: keyboardType,
      maxLines: maxLines,
      textInputAction: textInputAction,
      onFieldSubmitted: onFieldSubmitted,
      style: GoogleFonts.inter(
          fontSize: 14, fontWeight: FontWeight.w500, color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: GoogleFonts.inter(
            color: colors.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w400),
        prefixIcon: icon != null
            ? Icon(icon, color: primary.withValues(alpha: 0.55), size: 18)
            : null,
        filled: true,
        fillColor: colors.surface,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.redAccent, width: 1),
        ),
        hintStyle: GoogleFonts.inter(color: colors.textMuted, fontSize: 13),
      ),
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
          : null,
    );
  }

  void _handleBarcodeScanned(String barcode) async {
    final ingService = Provider.of<IngredientService>(context, listen: false);
    final userScope = Provider.of<UserScopeService>(context, listen: false);

    final ingredient =
        await ingService.findByBarcode(barcode, userScope.branchIds);
    if (!mounted) return;

    if (ingredient == null) {
      showAppErrorDialog(
        context,
        Exception('Scanned barcode not found in inventory'),
      );
      return;
    }

    // Find in line items
    final index =
        _lineItems.indexWhere((item) => item['ingredientId'] == ingredient.id);
    if (index != -1) {
      final orderedQty = _safeDouble(_lineItems[index]['orderedQty']);
      final focusNode = _focusNodeFor(index);
      final ctrl = _qtyControllerFor(index, orderedQty);
      
      final currentQty = _safeDouble(ctrl.text);
      final newQty = currentQty + 1;
      ctrl.text = newQty == newQty.truncateToDouble()
          ? newQty.toStringAsFixed(0)
          : newQty.toStringAsFixed(2);

      if (newQty > orderedQty) {
        _flagsFor(index).add('over_delivery');
      }

      focusNode.requestFocus();
      ctrl.selection =
          TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);

      setState(() {});

      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Matched: ${ingredient.name} (+1)'),
          backgroundColor: Colors.green));
    } else {
      showAppErrorDialog(
        context,
        Exception('${ingredient.name} is not in this Purchase Order!'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return PopScope(
      canPop: !_isSaving,
      child: BarcodeScannerListener(
        onBarcodeScanned: _handleBarcodeScanned,
        child: Scaffold(
          backgroundColor: colors.pageBackground,
          appBar: AppBar(
            title: Text('Receive Purchase Order',
                style: GoogleFonts.outfit(
                    fontWeight: FontWeight.w600, color: colors.textPrimary)),
            backgroundColor: colors.surface,
            foregroundColor: colors.textPrimary,
            elevation: 0.5,
            leading: IconButton(
              icon: Icon(Icons.arrow_back_ios_new,
                  color: colors.textPrimary, size: 20),
              onPressed: _isSaving ? null : () => Navigator.pop(context),
            ),
          ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth > 950;
            if (isWide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Left Column: Scrollable Line Items
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 800),
                          child: _buildLineItemsSection(),
                        ),
                      ),
                    ),
                  ),
                  // Right Column: Fixed Sidebar
                  Container(
                    width: 380,
                    decoration: BoxDecoration(
                      color: colors.surface,
                      border: Border(left: BorderSide(color: colors.border)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.02),
                          blurRadius: 10,
                          offset: const Offset(-4, 0),
                        ),
                      ],
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        children: [
                          _buildOrderSummaryCard(),
                          const SizedBox(height: 24),
                          _buildReceiptSettingsCard(),
                          const SizedBox(height: 24),
                          _buildVendorRatingCard(),
                          const SizedBox(height: 16),
                          _buildPhotoAttachmentCard(),
                          const SizedBox(height: 24),
                          _buildActionArea(),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }

            // Mobile/Narrow Layout (Existing)
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 850),
                child: ListView(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
                  children: [
                    _buildOrderSummaryCard(),
                    const SizedBox(height: 24),
                    _buildLineItemsSection(),
                    const SizedBox(height: 24),
                    _buildReceiptSettingsCard(),
                    const SizedBox(height: 24),
                    _buildVendorRatingCard(),
                    const SizedBox(height: 24),
                    _buildPhotoAttachmentCard(),
                    const SizedBox(height: 32),
                    _buildActionArea(),
                    const SizedBox(height: 40),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      ),
    );
  }

  Widget _card({required Widget child, Color? color, EdgeInsets? padding}) {
    final colors = context.appColors;
    return Container(
      padding: padding ?? const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: color ?? colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 10, y: 4),
      ),
      child: child,
    );
  }

  Widget _kv(String k, String v, {bool isStatus = false}) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text('$k: ',
              style: GoogleFonts.inter(
                  fontWeight: FontWeight.w500,
                  color: colors.textMuted,
                  fontSize: 13)),
          const SizedBox(width: 4),
          if (isStatus)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: colors.warning.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
                border:
                    Border.all(color: colors.warning.withValues(alpha: 0.3)),
              ),
              child: Text(
                v.toUpperCase(),
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.bold,
                    color: colors.warning,
                    fontSize: 11,
                    letterSpacing: 0.5),
              ),
            )
          else
            Expanded(
              child: Text(v,
                  style: GoogleFonts.inter(
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                      fontSize: 14)),
            ),
        ],
      ),
    );
  }

  Widget _buildOrderSummaryCard() {
    final colors = context.appColors;
    final primary = colors.primary;
    return _card(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child:
                    Icon(Icons.description_outlined, color: primary, size: 24),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Order Details',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: colors.textPrimary)),
                    Text('Purchase Order Information',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                            fontSize: 12, color: colors.textMuted)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 16),
          _kv('PO Number', (widget.purchaseOrder['poNumber'] ?? '').toString()),
          const SizedBox(height: 6),
          _kv('Status', (widget.purchaseOrder['status'] ?? '').toString(),
              isStatus: true),
          const SizedBox(height: 6),
          _kv('Supplier',
              (widget.purchaseOrder['supplierName'] ?? '').toString()),
        ],
      ),
    );
  }

  Widget _buildLineItemsSection() {
    final colors = context.appColors;
    if (_lineItems.isEmpty) {
      return _card(
        child: Text(
          'This purchase order has no line items. Receiving is disabled until the PO is repaired.',
          style: GoogleFonts.inter(
            color: colors.textMuted,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 12),
          child: Text('Line Items',
              style: GoogleFonts.outfit(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary)),
        ),
        ..._lineItems.asMap().entries.map((entry) {
          final index = entry.key;
          final row = entry.value;
          final orderedQty = _safeDouble(row['orderedQty']);
          final alreadyReceivedQty = _safeDouble(row['receivedQty']);
          final remainingQty =
              (orderedQty - alreadyReceivedQty).clamp(0.0, double.infinity);
          final qtyController = _qtyControllerFor(index, remainingQty);
          final receivingNowText = qtyController.text.trim();
          final receivingNowQty = _safeDouble(receivingNowText);
          final newTotalReceived = alreadyReceivedQty + receivingNowQty;
          final hasDiscrepancy = receivingNowText.isNotEmpty &&
              (newTotalReceived > orderedQty + 0.0001 ||
                  (_fullReceipt && newTotalReceived < orderedQty - 0.0001));

          return Container(
            margin: const EdgeInsets.only(bottom: 16),
            child: _card(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: colors.surfaceSubtle,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Center(
                            child: Text('${index + 1}',
                                style: GoogleFonts.inter(
                                    fontWeight: FontWeight.bold,
                                    color: colors.textMuted)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text((row['ingredientName'] ?? '').toString(),
                                  style: GoogleFonts.inter(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 15,
                                      color: colors.textPrimary)),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Text('Ordered: ',
                                      style: GoogleFonts.inter(
                                          fontSize: 12,
                                          color: colors.textMuted)),
                                  Text(
                                      '${orderedQty.toStringAsFixed(2)} ${row['unit'] ?? ''}',
                                      style: GoogleFonts.inter(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: colors.textSecondary)),
                                ],
                              ),
                              if (alreadyReceivedQty > 0) ...[
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 4,
                                  children: [
                                    Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: 'Prev. Received: ',
                                            style: GoogleFonts.inter(
                                                fontSize: 12,
                                                color: colors.textMuted),
                                          ),
                                          TextSpan(
                                            text:
                                                '${alreadyReceivedQty.toStringAsFixed(2)} ${row['unit'] ?? ''}',
                                            style: GoogleFonts.inter(
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold,
                                                color: colors.info),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Text.rich(
                                      TextSpan(
                                        children: [
                                          TextSpan(
                                            text: 'Remaining: ',
                                            style: GoogleFonts.inter(
                                                fontSize: 12,
                                                color: colors.textMuted),
                                          ),
                                          TextSpan(
                                            text:
                                                '${remainingQty.toStringAsFixed(2)} ${row['unit'] ?? ''}',
                                            style: GoogleFonts.inter(
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold,
                                                color: remainingQty > 0
                                                    ? colors.warning
                                                    : colors.success),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            SizedBox(
                              width: 120,
                              child: _buildTextInput(
                                controller: qtyController,
                                focusNode: _focusNodeFor(index),
                                label: 'Receive Now',
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                onChanged: (_) {
                                  _recalculateFullReceipt();
                                  setState(() {});
                                },
                                textInputAction: index < _lineItems.length - 1
                                    ? TextInputAction.next
                                    : TextInputAction.done,
                                onFieldSubmitted: (_) {
                                  if (index < _lineItems.length - 1) {
                                    _focusNodeFor(index + 1).requestFocus();
                                  }
                                },
                              ),
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 6,
                              children: [
                                if (remainingQty > 0)
                                  InkWell(
                                    onTap: () {
                                      final valStr = remainingQty ==
                                              remainingQty.roundToDouble()
                                          ? remainingQty.toInt().toString()
                                          : remainingQty.toString();
                                      qtyController.text = valStr;
                                      _recalculateFullReceipt();
                                      setState(() {});
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: colors.primary
                                            .withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        'All (${remainingQty == remainingQty.roundToDouble() ? remainingQty.toInt() : remainingQty.toStringAsFixed(1)})',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          color: colors.primary,
                                        ),
                                      ),
                                    ),
                                  ),
                                InkWell(
                                  onTap: () {
                                    qtyController.text = '0';
                                    _recalculateFullReceipt();
                                    setState(() {});
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: colors.surfaceSubtle,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                          color: colors.border
                                              .withValues(alpha: 0.6)),
                                    ),
                                    child: Text(
                                      '0 / Skip',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Total: ${newTotalReceived.toStringAsFixed(2)} / ${orderedQty.toStringAsFixed(2)} ${row['unit'] ?? ''}',
                              style: GoogleFonts.inter(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: newTotalReceived > orderedQty + 0.0001
                                    ? Colors.deepOrange
                                    : (newTotalReceived >= orderedQty - 0.0001
                                        ? colors.success
                                        : (alreadyReceivedQty > 0
                                            ? colors.warning
                                            : colors.textMuted)),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  _buildDockExpiryAndLotSection(index, row, receivingNowQty),
                  if (hasDiscrepancy)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.warning.withValues(alpha: 0.08),
                        border: Border(
                            top: BorderSide(
                                color: colors.warning.withValues(alpha: 0.2))),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.warning_amber_rounded,
                                  color: Colors.orange.shade800, size: 16),
                              const SizedBox(width: 6),
                              Text('Quantity Discrepancy Found',
                                  style: GoogleFonts.inter(
                                      fontWeight: FontWeight.w600,
                                      color: Colors.orange.shade900,
                                      fontSize: 12)),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _flagChip(
                                  index, 'Short Delivery', 'short_delivery'),
                              _flagChip(index, 'Damaged', 'damaged'),
                              _flagChip(index, 'Wrong Item', 'wrong_item'),
                              _flagChip(
                                  index, 'Over Delivered', 'over_delivery'),
                              _flagChip(
                                  index, 'Short Shelf Life', 'short_shelf_life'),
                            ],
                          ),
                          const SizedBox(height: 12),
                          _buildTextInput(
                            controller: _discrepancyControllerFor(index),
                            label: 'Discrepancy notes',
                            maxLines: 2,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildDockExpiryAndLotSection(
    int index,
    Map<String, dynamic> row,
    double receivingNowQty,
  ) {
    if (receivingNowQty <= 0) return const SizedBox.shrink();

    final colors = context.appColors;
    final ingredientId = (row['ingredientId'] ?? '').toString().trim();
    final ing = _ingredientCache[ingredientId];
    final isPerishable = ing?.isPerishable ?? false;
    final shelfLifeDays = ing?.shelfLifeDays;
    final currentExpiry = _expiryDates[index];
    final isCustom = _isCustomExpiry[index] == true;
    final lotCtrl = _lotControllerFor(index);

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final expiryOnlyDate = currentExpiry != null
        ? DateTime(currentExpiry.year, currentExpiry.month, currentExpiry.day)
        : null;
    final isExpired =
        expiryOnlyDate != null && expiryOnlyDate.isBefore(today);
    final daysToExpiry = expiryOnlyDate?.difference(today).inDays;
    final isShortShelfLife =
        !isExpired && daysToExpiry != null && daysToExpiry <= 2;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceSubtle.withValues(alpha: 0.5),
        border: Border(
          top: BorderSide(color: colors.border.withValues(alpha: 0.6)),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isPerishable ? Icons.eco_outlined : Icons.fact_check_outlined,
                size: 15,
                color: isPerishable ? Colors.green.shade700 : colors.primary,
              ),
              const SizedBox(width: 6),
              Text(
                isPerishable ? 'Perishable Batch & Expiry' : 'Dock Lot & Expiry',
                style: GoogleFonts.inter(
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  color: colors.textPrimary,
                ),
              ),
              const Spacer(),
              if (isCustom)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                        color: colors.primary.withValues(alpha: 0.25)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Label Override',
                        style: GoogleFonts.inter(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: colors.primary,
                        ),
                      ),
                      if (shelfLifeDays != null && shelfLifeDays > 0) ...[
                        const SizedBox(width: 4),
                        InkWell(
                          onTap: () {
                            setState(() {
                              _isCustomExpiry[index] = false;
                              _expiryDates[index] = _receivedDate
                                  .add(Duration(days: shelfLifeDays));
                            });
                          },
                          child: Icon(Icons.refresh,
                              size: 12, color: colors.primary),
                        ),
                      ],
                    ],
                  ),
                )
              else if (shelfLifeDays != null && shelfLifeDays > 0)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    'Default: ${shelfLifeDays}d shelf life',
                    style: GoogleFonts.inter(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Colors.green.shade800,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final isNarrow = constraints.maxWidth < 480;
              final expiryField = InkWell(
                onTap: () async {
                  final initial = currentExpiry ??
                      _receivedDate
                          .add(Duration(days: shelfLifeDays ?? 30));
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: initial,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2100),
                    helpText: 'Select Printed Expiry Date',
                  );
                  if (picked != null) {
                    setState(() {
                      _expiryDates[index] = picked;
                      _isCustomExpiry[index] = true;
                    });
                  }
                },
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 12),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isExpired
                          ? Colors.redAccent
                          : (isShortShelfLife
                              ? Colors.orange
                              : colors.border),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.calendar_today_outlined,
                        size: 16,
                        color: isExpired
                            ? Colors.redAccent
                            : (isShortShelfLife
                                ? Colors.orange
                                : colors.textMuted),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Expiry Date',
                              style: GoogleFonts.inter(
                                fontSize: 10,
                                color: colors.textMuted,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              currentExpiry != null
                                  ? DateFormat('dd MMM, yyyy')
                                      .format(currentExpiry)
                                  : 'Select Expiry Date',
                              style: GoogleFonts.inter(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: currentExpiry != null
                                    ? colors.textPrimary
                                    : colors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.edit_calendar_outlined,
                          size: 16, color: colors.textMuted),
                    ],
                  ),
                ),
              );

              final lotField = _buildTextInput(
                controller: lotCtrl,
                label: 'Vendor Lot / Batch # (optional)',
                icon: Icons.qr_code_2_outlined,
                maxLines: 1,
              );

              if (isNarrow) {
                return Column(
                  children: [
                    expiryField,
                    const SizedBox(height: 8),
                    lotField,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 5, child: expiryField),
                  const SizedBox(width: 10),
                  Expanded(flex: 6, child: lotField),
                ],
              );
            },
          ),
          if (isExpired) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.red.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.cancel_outlined,
                      color: Colors.redAccent, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Warning: Expiry date is in the past (${daysToExpiry?.abs()} days ago)!',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.danger,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      _qtyControllerFor(index, 0).text = '0';
                      _flagsFor(index).add('damaged');
                      _flagsFor(index).add('short_shelf_life');
                      _discrepancyControllerFor(index).text =
                          'Rejected at dock: Product is expired (Exp: ${DateFormat('dd MMM yyyy').format(currentExpiry!)}).';
                      _recalculateFullReceipt();
                      setState(() {});
                    },
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      visualDensity: VisualDensity.compact,
                      foregroundColor: colors.danger,
                    ),
                    child: const Text('Reject Line (0 Qty)'),
                  ),
                ],
              ),
            ),
          ] else if (isShortShelfLife) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border:
                    Border.all(color: Colors.orange.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      color: Colors.orange.shade800, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Short Shelf Life: Only ${daysToExpiry == 0 ? "today" : "$daysToExpiry days"} remaining!',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.warning,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      _flagsFor(index).add('short_shelf_life');
                      final existingNote =
                          _discrepancyControllerFor(index).text.trim();
                      final shortNote =
                          'Short shelf life alert: Delivered with only $daysToExpiry days remaining.';
                      if (!existingNote.contains('Short shelf life')) {
                        _discrepancyControllerFor(index).text =
                            existingNote.isEmpty
                                ? shortNote
                                : '$existingNote • $shortNote';
                      }
                      setState(() {});
                    },
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      visualDensity: VisualDensity.compact,
                      foregroundColor: colors.warning,
                    ),
                    child: const Text('Flag Discrepancy'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReceiptSettingsCard() {
    final colors = context.appColors;
    final primary = colors.primary;
    return _card(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          SwitchListTile(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            title: Text('Full receipt',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: colors.textPrimary)),
            subtitle: Text(
                _fullReceipt
                    ? 'All items received in full. PO will be marked as Received.'
                    : 'Partial delivery. PO will remain open for subsequent deliveries.',
                style:
                    GoogleFonts.inter(fontSize: 12, color: colors.textMuted)),
            value: _fullReceipt,
            onChanged: (v) {
              _userExplicitlySetFullReceipt = true;
              setState(() => _fullReceipt = v);
            },
            secondary: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: (_fullReceipt ? colors.success : colors.warning)
                    .withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                _fullReceipt ? Icons.inventory : Icons.inventory_2_outlined,
                color: _fullReceipt ? colors.success : colors.warning,
                size: 20,
              ),
            ),
            activeColor: primary,
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            leading: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.calendar_today, color: primary, size: 20),
            ),
            title: Text('Received date',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: colors.textPrimary)),
            subtitle: Text(
              DateFormat('dd MMM, yyyy').format(_receivedDate),
              style: GoogleFonts.inter(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: colors.textPrimary),
            ),
            trailing: Icon(Icons.edit_calendar_outlined,
                size: 20, color: colors.textMuted),
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _receivedDate,
                firstDate: DateTime.now().subtract(const Duration(days: 365)),
                lastDate: DateTime.now().add(const Duration(days: 365)),
              );
              if (picked != null) {
                setState(() {
                  _receivedDate = picked;
                  _initializeExpiryDates();
                });
              }
            },
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: _buildTextInput(
              controller: _notesCtrl,
              label: 'Overall Receiving Notes',
              icon: Icons.notes_outlined,
              maxLines: 2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVendorRatingCard() {
    final colors = context.appColors;
    final supplierName =
        (widget.purchaseOrder['supplierName'] ?? '').toString().trim();
    return _card(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colors.warning.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.star_rate_rounded,
                    color: colors.warning, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Vendor Rating',
                      style: GoogleFonts.outfit(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      supplierName.isEmpty
                          ? 'Optional receipt scorecard'
                          : 'Optional scorecard for $supplierName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (_etaRating > 0 ||
                  _qualityRating > 0 ||
                  _supplierReviewCtrl.text.trim().isNotEmpty)
                TextButton(
                  onPressed: () {
                    setState(() {
                      _etaRating = 0;
                      _qualityRating = 0;
                      _supplierReviewCtrl.clear();
                    });
                  },
                  child: const Text('Clear'),
                ),
            ],
          ),
          const SizedBox(height: 18),
          _ratingRow(
            label: 'ETA',
            value: _etaRating,
            onChanged: (value) => setState(() => _etaRating = value),
          ),
          const SizedBox(height: 12),
          _ratingRow(
            label: 'Quality',
            value: _qualityRating,
            onChanged: (value) => setState(() => _qualityRating = value),
          ),
          const SizedBox(height: 16),
          _buildTextInput(
            controller: _supplierReviewCtrl,
            label: 'Review (optional)',
            icon: Icons.rate_review_outlined,
            maxLines: 2,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Text(
            'If you rate one area, rate both ETA and Quality.',
            style: GoogleFonts.inter(
              fontSize: 11,
              color: colors.textMuted,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoAttachmentCard() {
    final colors = context.appColors;
    return _card(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.receipt_long_outlined,
                    color: colors.primary, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Delivery Note',
                      style: GoogleFonts.outfit(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      'Optional photo of receipt or delivery note',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_deliveryNoteBytes != null)
            Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(
                    _deliveryNoteBytes!,
                    width: 140,
                    height: 140,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      width: 140,
                      height: 140,
                      color: colors.surfaceSubtle,
                      alignment: Alignment.center,
                      child: Icon(Icons.broken_image_outlined,
                          color: colors.textMuted, size: 32),
                    ),
                  ),
                ),
                Positioned(
                  top: -8,
                  right: -8,
                  child: IconButton(
                    onPressed: () => setState(() {
                      _deliveryNoteBytes = null;
                      _deliveryNoteFileName = null;
                    }),
                    icon: const Icon(Icons.cancel, color: Colors.red, size: 28),
                    splashRadius: 20,
                  ),
                ),
              ],
            )
          else
            InkWell(
              onTap: () async {
                final source = await showModalBottomSheet<ImageSource>(
                  context: context,
                  builder: (sheetContext) => SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          leading: const Icon(Icons.camera_alt_outlined),
                          title: const Text('Camera'),
                          onTap: () =>
                              Navigator.pop(sheetContext, ImageSource.camera),
                        ),
                        ListTile(
                          leading: const Icon(Icons.photo_library_outlined),
                          title: const Text('Gallery'),
                          onTap: () =>
                              Navigator.pop(sheetContext, ImageSource.gallery),
                        ),
                      ],
                    ),
                  ),
                );
                if (source == null || !mounted) return;
                try {
                  final picked =
                      await _picker.pickImage(source: source, imageQuality: 70);
                  if (picked != null && mounted) {
                    final bytes = await picked.readAsBytes();
                    if (bytes.length > 10 * 1024 * 1024) {
                      if (mounted) {
                        showAppErrorDialog(
                          context,
                          Exception('Photo must be 10 MB or smaller.'),
                        );
                      }
                      return;
                    }
                    setState(() {
                      _deliveryNoteBytes = bytes;
                      _deliveryNoteFileName = picked.name;
                    });
                  }
                } catch (_) {
                  if (mounted) {
                    showAppErrorDialog(
                      context,
                      Exception('Could not access camera or photo library.'),
                    );
                  }
                }
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                height: 140,
                width: 140,
                decoration: BoxDecoration(
                  color: colors.surfaceSubtle,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.border, style: BorderStyle.solid),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.add_a_photo_outlined, color: colors.textSecondary, size: 36),
                    const SizedBox(height: 8),
                    Text('Add Photo', style: GoogleFonts.inter(color: colors.textSecondary, fontSize: 13, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _ratingRow({
    required String label,
    required int value,
    required ValueChanged<int> onChanged,
  }) {
    final colors = context.appColors;
    return Row(
      children: [
        SizedBox(
          width: 68,
          child: Text(
            label,
            style: GoogleFonts.inter(
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
              fontSize: 13,
            ),
          ),
        ),
        Expanded(
          child: Wrap(
            spacing: 2,
            children: List.generate(5, (index) {
              final starValue = index + 1;
              final selected = starValue <= value;
              return InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => onChanged(starValue),
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(
                    selected ? Icons.star_rounded : Icons.star_border_rounded,
                    color: selected ? colors.warning : colors.textMuted,
                    size: 24,
                  ),
                ),
              );
            }),
          ),
        ),
        Text(
          value > 0 ? '$value/5' : 'Optional',
          style: GoogleFonts.inter(
            color: colors.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _buildActionArea() {
    final colors = context.appColors;
    final primary = colors.primary;
    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          height: 56,
          child: ElevatedButton(
            onPressed: _isSaving ? null : _confirmReceive,
            style: ElevatedButton.styleFrom(
              backgroundColor: primary,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            child: _isSaving
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2),
                  )
                : Text(
                    _fullReceipt ? 'Confirm Full Receipt' : 'Partial Receive',
                    style: GoogleFonts.outfit(
                        fontSize: 16, fontWeight: FontWeight.bold),
                  ),
          ),
        ),
        if (!_fullReceipt)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.info_outline, color: colors.textMuted, size: 14),
                const SizedBox(width: 4),
                Text('Partial receipt will keep this PO open',
                    style: GoogleFonts.inter(
                        fontSize: 12, color: colors.textMuted)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _flagChip(int index, String label, String value) {
    final colors = context.appColors;
    final selected = _flagsFor(index).contains(value);
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (isSelected) {
        setState(() {
          if (isSelected) {
            _flagsFor(index).add(value);
          } else {
            _flagsFor(index).remove(value);
          }
        });
      },
      selectedColor: colors.warning,
      checkmarkColor: Colors.white,
      backgroundColor: colors.surface,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: selected ? colors.warning : colors.border,
          width: 1,
        ),
      ),
      labelStyle: GoogleFonts.inter(
        fontSize: 12,
        fontWeight: selected ? FontWeight.bold : FontWeight.w500,
        color: selected ? Colors.white : colors.textSecondary,
      ),
    );
  }

  Future<void> _confirmReceive() async {
    if (_isSaving) return;
    final currentStatus =
        (widget.purchaseOrder['status'] ?? '').toString().toLowerCase();
    const receivableStatuses = {
      'submitted',
      'partial',
      'partially_received',
      'approved',
      'request_approved',
      'ordered',
    };
    if (!receivableStatuses.contains(currentStatus)) {
      showAppErrorDialog(
        context,
        Exception(
          'This purchase order is already "$currentStatus" and cannot be received again.',
        ),
      );
      return;
    }
    if (_lineItems.isEmpty) {
      showAppErrorDialog(
        context,
        Exception('This purchase order has no line items to receive.'),
      );
      return;
    }
    Map<String, dynamic>? supplierRating;
    try {
      supplierRating = _buildSupplierRatingInput();
    } catch (e) {
      showAppErrorDialog(context, e);
      return;
    }
    final user = context.read<UserScopeService>();
    final userId = user.userIdentifier;
    final userName = DisplayNameFormatter.preferName(
      displayName: user.displayName,
      email: user.userEmail,
    );
    setState(() => _isSaving = true);
    try {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final expiredItemNames = <String>[];
      for (final entry in _lineItems.asMap().entries) {
        final i = entry.key;
        final r = entry.value;
        final receivingNowQty = _safeDouble(_qtyControllerFor(i, 0).text);
        final exp = _expiryDates[i];
        if (receivingNowQty > 0 && exp != null) {
          final expDay = DateTime(exp.year, exp.month, exp.day);
          if (expDay.isBefore(today)) {
            expiredItemNames.add(
                '${r['ingredientName']} (Exp: ${DateFormat('dd MMM yyyy').format(exp)})');
          }
        }
      }

      if (expiredItemNames.isNotEmpty) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
                SizedBox(width: 8),
                Text('Accept Expired Stock?'),
              ],
            ),
            content: Text(
              'The following item(s) have an expiration date in the past:\n\n'
              '${expiredItemNames.map((n) => '• $n').join('\n')}\n\n'
              'Accepting expired stock is a food safety risk. Do you want to proceed?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel & Review'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Accept Anyway'),
              ),
            ],
          ),
        );
        if (proceed != true) {
          if (mounted) setState(() => _isSaving = false);
          return;
        }
      }

      final rows = <Map<String, dynamic>>[];
      final overReceivedRows = <Map<String, dynamic>>[];
      var totalReceivingNow = 0.0;
      for (final entry in _lineItems.asMap().entries) {
        final i = entry.key;
        final r = entry.value;
        final ingredientId = (r['ingredientId'] ?? '').toString().trim();
        if (ingredientId.isEmpty) {
          throw Exception(
            'Line ${i + 1} is missing an ingredient. Please repair the purchase order before receiving.',
          );
        }
        final orderedQty = _safeDouble(r['orderedQty']);
        final alreadyReceivedQty = _safeDouble(r['receivedQty']);
        final receivingNowQty = _safeDouble(_qtyControllerFor(i, 0).text);
        if (!receivingNowQty.isFinite || receivingNowQty < 0) {
          throw Exception(
            'Line ${i + 1} received quantity must be zero or greater.',
          );
        }
        final newTotalReceived = alreadyReceivedQty + receivingNowQty;
        totalReceivingNow += receivingNowQty;

        final hasDiscrepancy = (orderedQty - newTotalReceived).abs() > 0.0001;
        if (newTotalReceived > orderedQty + 0.0001) {
          _flagsFor(i).add('over_delivery');
        } else {
          _flagsFor(i).remove('over_delivery');
        }
        final expDate = _expiryDates[i];
        final lotText = _lotNumberCtrls[i]?.text.trim() ?? '';
        final receivedRow = {
          ...r,
          'receivedQty': newTotalReceived,
          'thisDeliveryQty': receivingNowQty,
          if (expDate != null) 'expiryDate': Timestamp.fromDate(expDate),
          if (lotText.isNotEmpty) 'vendorBatchNumber': lotText,
          'discrepancyFlags':
              hasDiscrepancy ? _flagsFor(i).toList() : <String>[],
          'discrepancyNote':
              hasDiscrepancy ? _discrepancyControllerFor(i).text.trim() : '',
        };
        if (newTotalReceived > orderedQty + 0.0001) {
          receivedRow['overReceived'] = true;
          receivedRow['varianceType'] = 'over_received';
          receivedRow['varianceQty'] = newTotalReceived - orderedQty;
          overReceivedRows.add(receivedRow);
        }
        rows.add(receivedRow);
      }

      if (totalReceivingNow <= 0.0001) {
        throw Exception(
          'Please enter a received quantity greater than 0 for at least one item being received today.',
        );
      }

      if (overReceivedRows.isNotEmpty) {
        final confirmed = await _confirmOverReceipt(overReceivedRows);
        if (confirmed != true) return;
      }
      if (!mounted) return;

      String? photoUrl;
      if (_deliveryNoteBytes != null) {
        try {
          final ext =
              _deliveryNoteFileName?.split('.').last.toLowerCase() ?? 'jpg';
          final contentType = switch (ext) {
            'png' => 'image/png',
            'webp' => 'image/webp',
            'heic' || 'heif' => 'image/heic',
            _ => 'image/jpeg',
          };
          final ref = FirebaseStorage.instance.ref().child(
              'purchase_orders/${widget.purchaseOrder['id']}/receipt_${DateTime.now().millisecondsSinceEpoch}.$ext');
          await ref.putData(
            _deliveryNoteBytes!,
            SettableMetadata(contentType: contentType),
          );
          photoUrl = await ref.getDownloadURL();
        } catch (e) {
          debugPrint('Failed to upload delivery note: $e');
          if (mounted) {
            final proceed = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Photo Upload Failed'),
                content: const Text(
                  'Could not upload the delivery note photo. Do you want to confirm receipt without attaching the photo?',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel & Retry'),
                  ),
                  ElevatedButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Proceed Without Photo'),
                  ),
                ],
              ),
            );
            if (proceed != true) {
              if (mounted) setState(() => _isSaving = false);
              return;
            }
          }
        }
      }

      await _service.receivePurchaseOrder(
        poId: widget.purchaseOrder['id'].toString(),
        userId: userId,
        userName: userName,
        receivedDate: _receivedDate,
        receivedItems: rows,
        fullReceipt: _fullReceipt,
        notes: _notesCtrl.text.trim(),
        supplierRating: supplierRating,
        receiptOperationId: _receiptOperationId,
        photoUrl: photoUrl,
      );

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_fullReceipt
                ? 'PO marked as received'
                : 'PO marked as partial'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(_friendlyError(e, 'Could not receive purchase order.')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Map<String, dynamic>? _buildSupplierRatingInput() {
    final review = _supplierReviewCtrl.text.trim();
    final hasAnyRating = _etaRating > 0 || _qualityRating > 0;
    final hasAnyInput = hasAnyRating || review.isNotEmpty;
    if (!hasAnyInput) return null;
    if (_etaRating == 0 || _qualityRating == 0) {
      throw Exception(
        'Select both ETA and Quality ratings, or clear the vendor rating.',
      );
    }
    return {
      'etaRating': _etaRating,
      'qualityRating': _qualityRating,
      'review': review,
    };
  }

  Future<bool?> _confirmOverReceipt(List<Map<String, dynamic>> rows) {
    final colors = context.appColors;
    final summary = rows.take(6).map((row) {
      final name = (row['ingredientName'] ?? 'Ingredient').toString();
      final ordered = _safeDouble(row['orderedQty']);
      final received = _safeDouble(row['receivedQty']);
      final unit = (row['unit'] ?? '').toString();
      return '$name: ordered ${ordered.toStringAsFixed(2)} $unit, receiving ${received.toStringAsFixed(2)} $unit';
    }).join('\n');
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: colors.border),
        ),
        title: Text(
          'Confirm over-receipt',
          style: TextStyle(color: colors.textPrimary),
        ),
        content: Text(
          '$summary\n\nThis will increase stock and supplier payable based on the actual received quantity, and save the variance on the PO.',
          style: TextStyle(color: colors.textSecondary, height: 1.35),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Review'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: AppFormStyles.warningButton(dialogContext),
            child: const Text('Confirm Receipt'),
          ),
        ],
      ),
    );
  }

  TextEditingController _qtyControllerFor(int index, double defaultQty) {
    return _receivedQtyCtrls.putIfAbsent(
      index,
      () => TextEditingController(
        text: defaultQty > 0
            ? (defaultQty == defaultQty.roundToDouble()
                ? defaultQty.toInt().toString()
                : defaultQty.toString())
            : '0',
      ),
    );
  }

  FocusNode _focusNodeFor(int index) =>
      _receivedQtyFocusNodes.putIfAbsent(index, FocusNode.new);

  TextEditingController _discrepancyControllerFor(int index) {
    return _discrepancyNoteCtrls.putIfAbsent(
      index,
      () => TextEditingController(),
    );
  }

  TextEditingController _lotControllerFor(int index) {
    return _lotNumberCtrls.putIfAbsent(
      index,
      () => TextEditingController(),
    );
  }

  Set<String> _flagsFor(int index) =>
      _discrepancyFlags.putIfAbsent(index, () => <String>{});

  double _safeDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '').trim()) ?? 0.0;
    }
    return 0.0;
  }
}
