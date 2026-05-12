import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../main.dart';
import '../../services/inventory/inventory_service.dart';
import '../../services/inventory/purchase_order_service.dart';
import '../../services/inventory/single_purchase_order_pdf_service.dart';
import '../../Models/inventory/supplier.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';

class CreatePurchaseOrderScreen extends StatefulWidget {
  final bool isDrawer;
  final String? initialSupplierId;
  final String initialSupplierName;
  final String initialSupplierEmail;
  final Map<String, dynamic>? editingPo;
  final bool createAsRequest;

  // AI Feature Pre-fills
  final String? prefilledIngredient;
  final String? prefilledIngredientName;
  final String? prefilledUnit;
  final double? prefilledCost;
  final double? prefilledQty;
  final String? prefilledSupplierId;
  final List<String>? branchIdsOverride;

  const CreatePurchaseOrderScreen({
    super.key,
    this.isDrawer = false,
    this.initialSupplierId,
    this.initialSupplierName = '',
    this.initialSupplierEmail = '',
    this.editingPo,
    this.createAsRequest = false,
    this.prefilledIngredient,
    this.prefilledIngredientName,
    this.prefilledUnit,
    this.prefilledCost,
    this.prefilledQty,
    this.prefilledSupplierId,
    this.branchIdsOverride,
  });

  @override
  State<CreatePurchaseOrderScreen> createState() =>
      _CreatePurchaseOrderScreenState();
}

class _CreatePurchaseOrderScreenState extends State<CreatePurchaseOrderScreen> {
  late final PurchaseOrderService _service;
  late final InventoryService _inventoryService;
  bool _servicesInitialized = false;
  final TextEditingController _notesCtrl = TextEditingController();
  final List<_PoLine> _lines = [_PoLine()];
  final List<_PoLine> _garbageLines = [];
  String? _supplierId;
  String _supplierName = '';
  String _supplierEmail = '';
  String _poNumber = '';
  final DateTime _orderDate = DateTime.now();
  DateTime? _expectedDate;
  bool _isSaving = false;
  String? _selectedBranchIdForPo;

  UserScopeService get userScope =>
      Provider.of<UserScopeService>(context, listen: false);
  BranchFilterService get branchFilter =>
      Provider.of<BranchFilterService>(context, listen: false);
  bool get _canCreateDirectPurchaseOrder {
    final scope = userScope;
    final role =
        scope.role.toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
    return scope.isSuperAdmin ||
        role == 'branch_admin' ||
        role == 'branchadmin' ||
        scope.can(Permissions.canMakePurchaseOrder);
  }

  bool get _isRequestMode =>
      widget.editingPo == null &&
      (widget.createAsRequest || !_canCreateDirectPurchaseOrder);
  String get _documentLabel =>
      _isRequestMode ? 'Purchase Request' : 'Purchase Order';
  String get _numberLabel => _isRequestMode ? 'Request Number' : 'PO Number';
  double get _grandTotal => _lines.fold<double>(0.0, (runningTotal, l) {
        final qty = double.tryParse(l.qtyCtrl.text.trim()) ?? 0.0;
        final cost = double.tryParse(l.costCtrl.text.trim()) ?? 0.0;
        return runningTotal + (qty * cost);
      });

  List<String> _effectiveBranchIds(
    UserScopeService userScope,
    BranchFilterService branchFilter,
  ) {
    if (_selectedBranchIdForPo != null) {
      return [_selectedBranchIdForPo!];
    }

    final override = widget.branchIdsOverride
        ?.where((id) => id.trim().isNotEmpty)
        .toSet()
        .toList();
    if (override != null && override.isNotEmpty) {
      return override;
    }
    return branchFilter.getFilterBranchIds(userScope.branchIds);
  }

  @override
  void initState() {
    super.initState();
    if (widget.editingPo != null) {
      final po = widget.editingPo!;
      _supplierId = (po['supplierId'] ?? '').toString();
      _supplierName = (po['supplierName'] ?? '').toString();
      _poNumber = (po['poNumber'] ?? '').toString();
      _notesCtrl.text = (po['notes'] ?? '').toString();

      final expected = po['expectedDeliveryDate'] as Timestamp?;
      if (expected != null) _expectedDate = expected.toDate();

      final lineItems = po['lineItems'] as List? ?? [];
      if (lineItems.isNotEmpty) {
        _lines.clear();
        for (final item in lineItems) {
          final line = _PoLine();
          line.ingredientIdCtrl.text = (item['ingredientId'] ?? '').toString();
          line.ingredientNameCtrl.text =
              (item['ingredientName'] ?? '').toString();
          line.qtyCtrl.text = (item['orderedQty'] ?? '').toString();
          line.unitCtrl.text = (item['unit'] ?? 'pieces').toString();
          line.costCtrl.text = (item['unitCost'] ?? '').toString();
          _lines.add(line);
        }
      }
    } else {
      _supplierId = widget.prefilledSupplierId ?? widget.initialSupplierId;
      _supplierName = widget.initialSupplierName;
      _supplierEmail = widget.initialSupplierEmail;

      if (widget.prefilledIngredient != null) {
        _lines.first.ingredientIdCtrl.text = widget.prefilledIngredient!;
        _lines.first.ingredientNameCtrl.text =
            widget.prefilledIngredientName ?? '';
        _lines.first.unitCtrl.text = widget.prefilledUnit ?? 'pieces';
        _lines.first.costCtrl.text = widget.prefilledCost?.toString() ?? '';

        if (widget.prefilledQty != null) {
          _lines.first.qtyCtrl.text = widget.prefilledQty.toString();
        }
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_servicesInitialized) {
      _servicesInitialized = true;
      _service = Provider.of<PurchaseOrderService>(context, listen: false);
      _inventoryService = Provider.of<InventoryService>(context, listen: false);

      // Initialize branch ID from provider
      final bp = Provider.of<BranchFilterService>(context, listen: false);
      final scope = Provider.of<UserScopeService>(context, listen: false);
      if (bp.selectedBranchId != null) {
        _selectedBranchIdForPo = bp.selectedBranchId;
      } else {
        final scopedBranchIds = bp.getFilterBranchIds(scope.branchIds);
        if (scopedBranchIds.length == 1) {
          _selectedBranchIdForPo = scopedBranchIds.first;
        }
      }

      _preparePoNumber();
    }
  }

  @override
  void didUpdateWidget(covariant CreatePurchaseOrderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSupplierId != oldWidget.initialSupplierId ||
        widget.initialSupplierName != oldWidget.initialSupplierName ||
        widget.initialSupplierEmail != oldWidget.initialSupplierEmail) {
      setState(() {
        _supplierId = widget.initialSupplierId;
        _supplierName = widget.initialSupplierName;
        _supplierEmail = widget.initialSupplierEmail;
      });
    }
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    for (final l in _garbageLines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _preparePoNumber() async {
    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final branchIds = _effectiveBranchIds(userScope, branchFilter);

    final po = _isRequestMode
        ? await _service.generateRequestNumber(branchIds)
        : await _service.generatePoNumber(branchIds);
    if (mounted) {
      setState(() => _poNumber = po);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = _effectiveBranchIds(userScope, branchFilter);
    final branchOptions =
        _buildBranchOptions(userScope.branchIds, branchFilter);
    final canChooseBranch = widget.editingPo == null &&
        branchFilter.selectedBranchId == null &&
        branchOptions.length > 1;
    final panelBackground =
        widget.isDrawer ? colors.surface : theme.scaffoldBackgroundColor;
    final bodyBackground =
        widget.isDrawer ? colors.surfaceSubtle : theme.scaffoldBackgroundColor;

    // ✅ RE-TRIGGER GENERATION IF IT FAILED DURING DIDCHANGEDEPENDENCIES
    if (_poNumber.isEmpty && branchIds.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _preparePoNumber());
    }

    final content = Column(
      children: [
        if (widget.isDrawer)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            decoration: BoxDecoration(
              color: colors.surface,
              border: Border(bottom: BorderSide(color: colors.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.editingPo != null
                            ? 'Edit Purchase Order'
                            : 'New $_documentLabel',
                        style: GoogleFonts.outfit(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: colors.primary,
                        ),
                      ),
                      Text(
                        'Fill in the details to continue',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded, color: colors.textSecondary),
                  onPressed: () => Navigator.pop(context),
                  style: IconButton.styleFrom(
                    backgroundColor: colors.surfaceSubtle,
                    padding: const EdgeInsets.all(8),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: ColoredBox(
            color: bodyBackground,
            child: StreamBuilder<List<Supplier>>(
              stream: _service.streamSuppliers(branchIds, isActive: true),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Could not load suppliers. Please check your connection and try again.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: theme.textTheme.bodyMedium?.color
                              ?.withOpacity(0.7),
                        ),
                      ),
                    ),
                  );
                }
                final suppliers = snapshot.data ?? [];
                final supplierOptions = _buildSupplierOptions(suppliers);
                final selectedSupplier = suppliers.cast<Supplier?>().firstWhere(
                      (s) => s?.id == (_supplierId ?? ''),
                      orElse: () => null,
                    );
                if (_supplierId != null &&
                    _supplierName.isEmpty &&
                    selectedSupplier != null) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    setState(() {
                      _supplierName = selectedSupplier.companyName;
                      _supplierEmail = selectedSupplier.email;
                    });
                  });
                }
                final supplierIngredientIds =
                    selectedSupplier?.ingredientIds ?? [];
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 850),
                    child: ListView(
                      padding: EdgeInsets.symmetric(
                        horizontal: widget.isDrawer ? 16 : 24,
                        vertical: widget.isDrawer ? 20 : 32,
                      ),
                      children: [
                        // Header text for non-drawer view
                        if (!widget.isDrawer) ...[
                          Text(
                            widget.editingPo != null
                                ? 'Edit Purchase Order'
                                : 'New $_documentLabel',
                            style: GoogleFonts.outfit(
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              color: theme.brightness == Brightness.dark
                                  ? Colors.white
                                  : theme.primaryColor,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _isRequestMode
                                ? 'Submit a request for admin approval.'
                                : 'Fill in the details below to generate a new PO.',
                            style: TextStyle(
                                fontSize: 14,
                                color: theme.textTheme.bodyMedium?.color
                                    ?.withOpacity(0.7)),
                          ),
                          const SizedBox(height: 24),
                        ],
                        _card(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Order Details',
                                style: GoogleFonts.outfit(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                  color: theme.brightness == Brightness.dark
                                      ? Colors.white
                                      : theme.primaryColor,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 12),
                                decoration: BoxDecoration(
                                  color: theme.primaryColor.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                      color:
                                          theme.primaryColor.withOpacity(0.2)),
                                ),
                                child: _kv(
                                  _numberLabel,
                                  _poNumber.isNotEmpty
                                      ? _poNumber
                                      : 'Generating...',
                                ),
                              ),
                              const SizedBox(height: 16),
                              if (canChooseBranch) ...[
                                _buildSelector(
                                  label: 'Branch *',
                                  value: _selectedBranchIdForPo == null
                                      ? 'Select Branch'
                                      : _selectedOptionTitle(branchOptions,
                                          _selectedBranchIdForPo!),
                                  selectedId: _selectedBranchIdForPo,
                                  items: branchOptions,
                                  onChanged: (selected) {
                                    setState(() {
                                      _selectedBranchIdForPo = selected.id;
                                      _poNumber = 'Generating...';
                                    });
                                    _preparePoNumber();
                                  },
                                  icon: Icons.storefront_outlined,
                                ),
                                const SizedBox(height: 16),
                              ],
                              LayoutBuilder(
                                builder: (context, constraints) {
                                  final supplierSelector = _buildSelector(
                                    label: 'Supplier *',
                                    value: _supplierName.isEmpty
                                        ? 'Select Supplier'
                                        : _supplierName,
                                    selectedId: _supplierId,
                                    items: supplierOptions,
                                    emptyMessage: 'No active suppliers found',
                                    onChanged: (selected) {
                                      final hit = suppliers.firstWhere(
                                        (s) => s.id == selected.id,
                                        orElse: () => Supplier(
                                          id: selected.id,
                                          companyName: selected.title,
                                        ),
                                      );
                                      setState(() {
                                        _supplierId = hit.id;
                                        _supplierName = hit.companyName;
                                        _supplierEmail = hit.email;
                                      });
                                    },
                                    icon: Icons.business_outlined,
                                  );
                                  final dateSelector =
                                      _buildExpectedDateSelector(theme);
                                  if (constraints.maxWidth < 560) {
                                    return Column(
                                      children: [
                                        supplierSelector,
                                        const SizedBox(height: 12),
                                        dateSelector,
                                      ],
                                    );
                                  }
                                  return Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(child: supplierSelector),
                                      const SizedBox(width: 16),
                                      Expanded(child: dateSelector),
                                    ],
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        StreamBuilder<List<dynamic>>(
                          stream:
                              _inventoryService.streamIngredients(branchIds),
                          builder: (context, invSnapshot) {
                            final ingredientsError = invSnapshot.hasError;
                            final ingredients =
                                (invSnapshot.data ?? []).map((i) {
                              return {
                                'id': i.id,
                                'name': i.name,
                                'unit': i.unit,
                                'costPerUnit': i.costPerUnit,
                                'category': i.category,
                              };
                            }).toList();
                            return _card(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Line Items',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.outfit(
                                            fontSize: 18,
                                            fontWeight: FontWeight.w600,
                                            color: colors.primary,
                                          ),
                                        ),
                                      ),
                                      TextButton.icon(
                                        onPressed: () => setState(
                                            () => _lines.add(_PoLine())),
                                        icon: const Icon(Icons.add, size: 18),
                                        label: const Text('Add Row'),
                                        style: TextButton.styleFrom(
                                          foregroundColor: theme.primaryColor,
                                          backgroundColor: theme.primaryColor
                                              .withOpacity(0.1),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 16, vertical: 8),
                                          shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8)),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (ingredientsError) ...[
                                    const SizedBox(height: 12),
                                    _inlineWarning(
                                      'Ingredients could not be loaded. Existing lines can still be saved, but new ingredient selection may be unavailable.',
                                    ),
                                  ],
                                  const SizedBox(height: 16),
                                  ..._lines.asMap().entries.map((entry) {
                                    final index = entry.key;
                                    final line = entry.value;
                                    return StatefulBuilder(
                                      key: ObjectKey(line),
                                      builder: (ctx, setLineState) {
                                        final qty = double.tryParse(
                                                line.qtyCtrl.text.trim()) ??
                                            0.0;
                                        final cost = double.tryParse(
                                                line.costCtrl.text.trim()) ??
                                            0.0;
                                        final lineTotal = qty * cost;
                                        final hasTotal = qty > 0 && cost > 0;
                                        return Container(
                                          margin:
                                              const EdgeInsets.only(bottom: 12),
                                          decoration: BoxDecoration(
                                            color: colors.surface,
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                                color: colors.border),
                                            boxShadow: theme.brightness ==
                                                    Brightness.dark
                                                ? null
                                                : colors.panelShadow(
                                                    blur: 10,
                                                    y: 3,
                                                  ),
                                          ),
                                          child: Column(
                                            children: [
                                              Padding(
                                                padding:
                                                    const EdgeInsets.all(16),
                                                child: LayoutBuilder(
                                                  builder:
                                                      (context, constraints) {
                                                    final badge =
                                                        _lineNumberBadge(
                                                            index, theme);
                                                    final controls = Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .stretch,
                                                      children: [
                                                        _buildItemSelector(
                                                          line,
                                                          ingredients,
                                                          supplierIngredientIds,
                                                        ),
                                                        const SizedBox(
                                                            height: 12),
                                                        _buildLineControls(
                                                            line),
                                                      ],
                                                    );
                                                    final deleteButton =
                                                        _removeLineButton(
                                                            index, line);

                                                    if (constraints.maxWidth <
                                                        560) {
                                                      return Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .stretch,
                                                        children: [
                                                          Row(
                                                            children: [
                                                              badge,
                                                              const SizedBox(
                                                                  width: 10),
                                                              Expanded(
                                                                child: Text(
                                                                  'Line ${index + 1}',
                                                                  maxLines: 1,
                                                                  overflow:
                                                                      TextOverflow
                                                                          .ellipsis,
                                                                  style:
                                                                      TextStyle(
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w700,
                                                                    color: theme
                                                                        .textTheme
                                                                        .bodyLarge
                                                                        ?.color,
                                                                  ),
                                                                ),
                                                              ),
                                                              deleteButton,
                                                            ],
                                                          ),
                                                          const SizedBox(
                                                              height: 12),
                                                          controls,
                                                        ],
                                                      );
                                                    }

                                                    return Row(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        badge,
                                                        const SizedBox(
                                                            width: 12),
                                                        Expanded(
                                                            child: controls),
                                                        const SizedBox(
                                                            width: 12),
                                                        deleteButton,
                                                      ],
                                                    );
                                                  },
                                                ),
                                              ),
                                              // ── Total Value row ──────────────────────────────
                                              if (hasTotal)
                                                Container(
                                                  width: double.infinity,
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 16,
                                                      vertical: 10),
                                                  decoration: BoxDecoration(
                                                    color: colors.surfaceSubtle,
                                                    borderRadius:
                                                        const BorderRadius
                                                            .vertical(
                                                            bottom:
                                                                Radius.circular(
                                                                    12)),
                                                    border: Border(
                                                        top: BorderSide(
                                                            color:
                                                                colors.border)),
                                                  ),
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                          Icons
                                                              .calculate_outlined,
                                                          size: 14,
                                                          color:
                                                              colors.primary),
                                                      const SizedBox(width: 8),
                                                      Expanded(
                                                        child: Text(
                                                          '${qty.toStringAsFixed(qty.truncateToDouble() == qty ? 0 : 2)} ${line.unitCtrl.text.trim().isNotEmpty ? line.unitCtrl.text.trim() : 'units'}  ×  QAR ${cost.toStringAsFixed(2)}  =',
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                              fontSize: 12,
                                                              color: theme
                                                                  .textTheme
                                                                  .bodyMedium
                                                                  ?.color
                                                                  ?.withOpacity(
                                                                      0.7)),
                                                        ),
                                                      ),
                                                      ConstrainedBox(
                                                        constraints:
                                                            const BoxConstraints(
                                                                maxWidth: 170),
                                                        child: Container(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                                  horizontal:
                                                                      12,
                                                                  vertical: 4),
                                                          decoration:
                                                              BoxDecoration(
                                                            color: theme
                                                                .primaryColor,
                                                            borderRadius:
                                                                BorderRadius
                                                                    .circular(
                                                                        8),
                                                          ),
                                                          child: FittedBox(
                                                            fit: BoxFit
                                                                .scaleDown,
                                                            alignment: Alignment
                                                                .centerRight,
                                                            child: Text(
                                                              'Total  QAR ${lineTotal.toStringAsFixed(2)}',
                                                              style: const TextStyle(
                                                                  fontSize: 13,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  color: Colors
                                                                      .white),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                )
                                              else
                                                Container(
                                                  width: double.infinity,
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 16,
                                                      vertical: 8),
                                                  decoration: BoxDecoration(
                                                    color: colors.surfaceSubtle,
                                                    borderRadius:
                                                        const BorderRadius
                                                            .vertical(
                                                            bottom:
                                                                Radius.circular(
                                                                    12)),
                                                    border: Border(
                                                        top: BorderSide(
                                                            color:
                                                                colors.border)),
                                                  ),
                                                  child: Text(
                                                    'Enter qty & cost to see Total Value',
                                                    style: TextStyle(
                                                        fontSize: 11,
                                                        color:
                                                            colors.textMuted),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        );
                                      },
                                    );
                                  }),
                                ],
                              ),
                            );
                          },
                        ),
                        // ── Grand Total Card ──────────────────────────────────
                        Builder(
                          builder: (ctx) {
                            final grandTotal = _grandTotal;
                            return Container(
                              margin: const EdgeInsets.only(top: 8),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 24, vertical: 18),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    theme.primaryColor,
                                    theme.primaryColor.withOpacity(0.8),
                                  ],
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                ),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final label = Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.receipt_long,
                                          color: Colors.white70, size: 22),
                                      const SizedBox(width: 12),
                                      Flexible(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              'GRAND TOTAL',
                                              style: TextStyle(
                                                  fontSize: 10,
                                                  color: Colors.white70,
                                                  fontWeight: FontWeight.w900,
                                                  letterSpacing: 1.5),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${_lines.where((l) => l.ingredientNameCtrl.text.isNotEmpty).length} line item(s)',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.white60),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  );
                                  final totalText = FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerRight,
                                    child: Text(
                                      CurrencyFormatter.format(grandTotal),
                                      style: const TextStyle(
                                          fontSize: 28,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white),
                                    ),
                                  );
                                  if (constraints.maxWidth < 360) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        label,
                                        const SizedBox(height: 12),
                                        Align(
                                            alignment: Alignment.centerRight,
                                            child: totalText),
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: [
                                      Expanded(child: label),
                                      const SizedBox(width: 16),
                                      Flexible(child: totalText),
                                    ],
                                  );
                                },
                              ),
                            );
                          },
                        ),
                        _card(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Additional Information',
                                style: GoogleFonts.outfit(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                  color: theme.brightness == Brightness.dark
                                      ? Colors.white
                                      : theme.primaryColor,
                                ),
                              ),
                              const SizedBox(height: 16),
                              _buildTextInput(
                                controller: _notesCtrl,
                                label:
                                    'Notes or special instructions for supplier',
                                icon: Icons.notes_outlined,
                                maxLines: 3,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 32),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            if (!_isRequestMode)
                              OutlinedButton.icon(
                                onPressed: () => _downloadCurrentPo(),
                                icon: const Icon(Icons.download_outlined,
                                    size: 18),
                                label: const Text('Download LPO'),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 16),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12)),
                                ),
                              ),
                            if (!_isRequestMode)
                              OutlinedButton(
                                onPressed: _isSaving
                                    ? null
                                    : () => _save(branchIds, status: 'draft'),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 32, vertical: 16),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12)),
                                ),
                                child: const Text('Save as Draft',
                                    style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600)),
                              ),
                            ElevatedButton(
                              onPressed: _isSaving
                                  ? null
                                  : () => _save(
                                        branchIds,
                                        status: _isRequestMode
                                            ? 'request_pending'
                                            : 'submitted',
                                      ),
                              style: ElevatedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 32, vertical: 16),
                                backgroundColor: theme.primaryColor,
                                foregroundColor: Colors.white,
                                elevation: 0,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              child: _isSaving
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                          color: Colors.white, strokeWidth: 2))
                                  : Text(
                                      _isRequestMode
                                          ? 'Submit Request'
                                          : 'Submit Order',
                                      style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );

    if (widget.isDrawer) {
      return Material(
        color: panelBackground,
        surfaceTintColor: Colors.transparent,
        child: SafeArea(
          bottom: false,
          child: content,
        ),
      );
    }

    return Scaffold(
      backgroundColor: panelBackground,
      appBar: AppBar(
        title: Text('Create $_documentLabel'),
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      body: content,
    );
  }

  Widget _buildItemSelector(
    _PoLine line,
    List<Map<String, dynamic>> items,
    List<String> supplierIngredientIds,
  ) {
    final colors = context.appColors;
    final hasSelection = line.ingredientIdCtrl.text.isNotEmpty;
    return InkWell(
      onTap: () {
        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (ctx) => _ItemPickerSheet(
            items: items,
            prioritizedIds: supplierIngredientIds,
            currentId: line.ingredientIdCtrl.text.isEmpty
                ? null
                : line.ingredientIdCtrl.text,
            onSelect: (id, name, item) {
              setState(() {
                line.ingredientIdCtrl.text = id;
                line.ingredientNameCtrl.text = name;
                line.unitCtrl.text = (item['unit'] ?? '').toString();
                line.costCtrl.text = (item['costPerUnit'] ?? '').toString();
              });
            },
          ),
        );
      },
      borderRadius: BorderRadius.circular(14),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: 'Ingredient *',
          filled: true,
          fillColor: colors.surface,
          prefixIcon: Icon(Icons.inventory_2_outlined,
              size: 20, color: colors.primary.withOpacity(0.7)),
          suffixIcon:
              Icon(Icons.keyboard_arrow_down_rounded, color: colors.textMuted),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.primary, width: 1.5),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        child: Text(
          hasSelection ? line.ingredientNameCtrl.text : 'Tap to select...',
          style: TextStyle(
              fontSize: 14,
              color: hasSelection ? colors.textPrimary : colors.textMuted),
        ),
      ),
    );
  }

  Widget _buildLineControls(_PoLine line) {
    final fields = [
      _buildTextInput(
        controller: line.qtyCtrl,
        label: 'Qty',
        onChanged: (_) => setState(() {}),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
      ),
      _buildTextInput(
        controller: line.unitCtrl,
        label: 'Unit',
        onChanged: (_) => setState(() {}),
      ),
      _buildTextInput(
        controller: line.costCtrl,
        label: 'Cost / Unit',
        onChanged: (_) => setState(() {}),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 440) {
          return Column(
            children: [
              fields[0],
              const SizedBox(height: 12),
              fields[1],
              const SizedBox(height: 12),
              fields[2],
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: fields[0]),
            const SizedBox(width: 12),
            Expanded(child: fields[1]),
            const SizedBox(width: 12),
            Expanded(child: fields[2]),
          ],
        );
      },
    );
  }

  Widget _lineNumberBadge(int index, ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.primaryColor.withOpacity(0.1),
        shape: BoxShape.circle,
      ),
      child: Text(
        '${index + 1}',
        style: TextStyle(
          fontWeight: FontWeight.bold,
          color: theme.primaryColor,
        ),
      ),
    );
  }

  Widget _removeLineButton(int index, _PoLine line) {
    return IconButton(
      onPressed: _lines.length == 1
          ? null
          : () {
              setState(() {
                _garbageLines.add(line);
                _lines.removeAt(index);
              });
            },
      icon: const Icon(Icons.delete_outline, color: Colors.red),
      tooltip: 'Remove Item',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
    );
  }

  Widget _inlineWarning(String message) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.orange.withOpacity(0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.withOpacity(0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded,
              color: Colors.orange, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: theme.textTheme.bodyMedium?.color?.withOpacity(0.75),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card({required Widget child}) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow:
            theme.brightness == Brightness.dark ? null : colors.panelShadow(),
      ),
      child: child,
    );
  }

  Widget _kv(String k, String v) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Text('$k: ',
            style: TextStyle(
                fontWeight: FontWeight.w600,
                color: theme.textTheme.bodyLarge?.color)),
        Expanded(
            child: Text(v,
                style: TextStyle(color: theme.textTheme.bodyLarge?.color))),
      ],
    );
  }

  Widget _buildTextInput({
    required TextEditingController controller,
    required String label,
    IconData? icon,
    TextInputType? keyboardType,
    int maxLines = 1,
    bool required = false,
    ValueChanged<String>? onChanged,
  }) {
    final colors = context.appColors;
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      maxLines: maxLines,
      onChanged: onChanged,
      style: TextStyle(color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: icon != null
            ? Icon(icon, color: colors.primary.withOpacity(0.7), size: 20)
            : null,
        filled: true,
        fillColor: colors.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: colors.primary, width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        labelStyle: TextStyle(color: colors.textSecondary, fontSize: 14),
        hintStyle: TextStyle(color: colors.textMuted),
      ),
      validator: required
          ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null
          : null,
    );
  }

  List<_SelectorOption> _buildBranchOptions(
    List<String> branchIds,
    BranchFilterService branchFilter,
  ) {
    final ids = branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final nameCounts = <String, int>{};
    for (final id in ids) {
      final name = branchFilter.getBranchName(id);
      nameCounts[name] = (nameCounts[name] ?? 0) + 1;
    }
    return ids.map((id) {
      final name = branchFilter.getBranchName(id);
      final duplicated = (nameCounts[name] ?? 0) > 1;
      return _SelectorOption(
        id: id,
        title: duplicated ? '$name ($id)' : name,
        subtitle: duplicated ? id : null,
      );
    }).toList();
  }

  List<_SelectorOption> _buildSupplierOptions(List<Supplier> suppliers) {
    final nameCounts = <String, int>{};
    for (final supplier in suppliers) {
      final name = supplier.companyName.trim().isEmpty
          ? 'Unnamed supplier'
          : supplier.companyName.trim();
      nameCounts[name] = (nameCounts[name] ?? 0) + 1;
    }
    return suppliers.map((supplier) {
      final baseName = supplier.companyName.trim().isEmpty
          ? 'Unnamed supplier'
          : supplier.companyName.trim();
      final duplicated = (nameCounts[baseName] ?? 0) > 1;
      final subtitleParts = [
        supplier.contactPerson.trim(),
        supplier.phone.trim(),
        supplier.email.trim(),
      ].where((value) => value.isNotEmpty).toList();
      return _SelectorOption(
        id: supplier.id,
        title: duplicated ? '$baseName (${supplier.id})' : baseName,
        subtitle: subtitleParts.isEmpty ? null : subtitleParts.join(' • '),
      );
    }).toList();
  }

  String _selectedOptionTitle(List<_SelectorOption> options, String id) {
    return options
            .cast<_SelectorOption?>()
            .firstWhere((option) => option?.id == id, orElse: () => null)
            ?.title ??
        id;
  }

  Widget _buildSelector({
    required String label,
    required String value,
    required List<_SelectorOption> items,
    required void Function(_SelectorOption) onChanged,
    String? selectedId,
    IconData? icon,
    String emptyMessage = 'No options available',
  }) {
    final colors = context.appColors;
    return InkWell(
      onTap: () {
        if (items.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(emptyMessage),
              backgroundColor: Colors.orange,
            ),
          );
          return;
        }
        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          builder: (ctx) => Container(
            padding: const EdgeInsets.symmetric(vertical: 20),
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
            ),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 20),
                  decoration: BoxDecoration(
                    color: colors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Text(label,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 16),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (ctx, i) {
                      final item = items[i];
                      final selected = item.id == selectedId;
                      return ListTile(
                        onTap: () {
                          onChanged(item);
                          Navigator.pop(ctx);
                        },
                        leading: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: colors.surfaceSubtle,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: selected
                                  ? colors.primary.withOpacity(0.35)
                                  : colors.border,
                            ),
                          ),
                          child: Icon(icon ?? Icons.label_outline,
                              size: 18,
                              color:
                                  selected ? colors.primary : colors.textMuted),
                        ),
                        title: Text(item.title,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: selected
                                  ? colors.primary
                                  : colors.textPrimary,
                            )),
                        subtitle: item.subtitle == null
                            ? null
                            : Text(
                                item.subtitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.textMuted,
                                ),
                              ),
                        trailing: selected
                            ? Icon(Icons.check_circle,
                                color: colors.primary, size: 20)
                            : null,
                      );
                    },
                  ),
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        );
      },
      borderRadius: BorderRadius.circular(14),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          filled: true,
          fillColor: colors.surface,
          prefixIcon: Icon(icon ?? Icons.label_outline,
              size: 20, color: colors.primary.withOpacity(0.7)),
          suffixIcon:
              Icon(Icons.keyboard_arrow_down_rounded, color: colors.textMuted),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.primary, width: 1.5),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        child: Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 14, color: colors.textPrimary),
        ),
      ),
    );
  }

  Widget _buildExpectedDateSelector(ThemeData theme) {
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: ListTile(
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: _expectedDate ?? DateTime.now(),
            firstDate: DateTime.now().subtract(const Duration(days: 1)),
            lastDate: DateTime.now().add(const Duration(days: 365)),
            builder: (context, child) {
              return Theme(
                data: theme.copyWith(
                  colorScheme: theme.colorScheme.copyWith(
                    primary: theme.primaryColor,
                    surface: theme.brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white,
                    onSurface: theme.textTheme.bodyLarge?.color,
                  ),
                ),
                child: child!,
              );
            },
          );
          if (picked != null) {
            setState(() => _expectedDate = picked);
          }
        },
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: Icon(Icons.event_outlined, color: colors.primary),
        title: const Text('Expected delivery', style: TextStyle(fontSize: 14)),
        subtitle: Text(
          _expectedDate == null
              ? 'Select date'
              : DateFormat('dd MMM yyyy').format(_expectedDate!),
          style: TextStyle(
            color:
                _expectedDate == null ? colors.textMuted : colors.textPrimary,
            fontWeight:
                _expectedDate == null ? FontWeight.normal : FontWeight.w600,
          ),
        ),
        trailing: Icon(Icons.calendar_today_outlined,
            size: 20, color: colors.primary),
      ),
    );
  }

  Future<void> _downloadCurrentPo() async {
    final effectiveBranchIds = _effectiveBranchIds(userScope, branchFilter);
    final rows = _lines
        .map((l) {
          final qty = double.tryParse(l.qtyCtrl.text.trim()) ?? 0.0;
          final cost = double.tryParse(l.costCtrl.text.trim()) ?? 0.0;
          return {
            'ingredientId': l.ingredientIdCtrl.text.trim(),
            'ingredientName': l.ingredientNameCtrl.text.trim(),
            'unit': l.unitCtrl.text.trim(),
            'orderedQty': qty,
            'receivedQty': 0.0,
            'unitCost': cost,
            'lineTotal': qty * cost,
          };
        })
        .where((r) => (r['ingredientName'] as String).isNotEmpty)
        .toList();

    final total = rows.fold<double>(
        0.0, (acc, r) => acc + ((r['lineTotal'] as num).toDouble()));

    final poData = {
      'poNumber': _poNumber.isNotEmpty ? _poNumber : 'DRAFT',
      'supplierName': _supplierName,
      'supplierId': _supplierId,
      'orderDate': Timestamp.fromDate(_orderDate),
      'expectedDeliveryDate':
          _expectedDate != null ? Timestamp.fromDate(_expectedDate!) : null,
      'totalAmount': total,
      'notes': _notesCtrl.text.trim(),
      'lineItems': rows,
      'branchIds': effectiveBranchIds,
    };

    try {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Generating PDF...'), backgroundColor: Colors.blue));
      }
      await SinglePurchaseOrderPdfService.downloadPoPdf(poData);
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('Failed to download PDF: $e'),
        );
      }
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
  }

  Future<void> _save(List<String> branchIds, {required String status}) async {
    if (branchIds.isEmpty ||
        (branchIds.length > 1 && widget.editingPo == null)) {
      _showError('Please select a specific branch');
      return;
    }
    if (_supplierId == null || _supplierId!.isEmpty) {
      _showError('Please select supplier');
      return;
    }
    final rows = _lines
        .map((l) {
          final qty = double.tryParse(l.qtyCtrl.text.trim()) ?? 0.0;
          final cost = double.tryParse(l.costCtrl.text.trim()) ?? 0.0;
          return {
            'ingredientId': l.ingredientIdCtrl.text.trim(),
            'ingredientName': l.ingredientNameCtrl.text.trim(),
            'unit': l.unitCtrl.text.trim(),
            'orderedQty': qty,
            'receivedQty': 0.0,
            'unitCost': cost,
            'lineTotal': qty * cost,
          };
        })
        .where((r) => (r['ingredientName'] as String).isNotEmpty)
        .toList();

    if (rows.isEmpty) {
      _showError('Add at least one line item');
      return;
    }
    final invalidRow = rows.any((r) {
      final ingredientId = (r['ingredientId'] ?? '').toString().trim();
      final qty = (r['orderedQty'] as num?)?.toDouble() ?? 0.0;
      final cost = (r['unitCost'] as num?)?.toDouble() ?? 0.0;
      final unit = (r['unit'] ?? '').toString().trim();
      return ingredientId.isEmpty || unit.isEmpty || qty <= 0 || cost < 0;
    });
    if (invalidRow) {
      _showError(
        'Each line must have an ingredient, unit, and quantity greater than 0.',
      );
      return;
    }

    final total = rows.fold<double>(
      0.0,
      (acc, r) => acc + ((r['lineTotal'] as num).toDouble()),
    );

    if (_poNumber.isEmpty || _poNumber == 'Generating...') {
      _showError('Document number is still generating. Please wait.');
      return;
    }

    if (branchIds.isEmpty) {
      _showError('Select a branch before creating this document.');
      return;
    }
    setState(() => _isSaving = true);
    try {
      if (widget.editingPo != null) {
        await _service.updatePurchaseOrder(
          id: widget.editingPo!['id'].toString(),
          updates: {
            'supplierId': _supplierId,
            'supplierName': _supplierName,
            'lineItems': rows,
            'totalAmount': total,
            'status': status,
            'expectedDeliveryDate': _expectedDate != null
                ? Timestamp.fromDate(_expectedDate!)
                : null,
            'notes': _notesCtrl.text.trim(),
          },
          userId: userScope.userIdentifier,
          userName: userScope.userEmail,
        );
      } else {
        final isRequest = status.startsWith('request_');
        await _service.createPurchaseOrder(
          branchIds: branchIds,
          data: {
            'poNumber': _poNumber,
            if (isRequest) 'requestNumber': _poNumber,
            'supplierId': _supplierId,
            'supplierName': _supplierName,
            'lineItems': rows,
            'totalAmount': total,
            'status': status,
            'isPurchaseRequest': isRequest,
            if (isRequest) 'requestStatus': 'pending',
            if (isRequest) 'requestedById': userScope.userIdentifier,
            if (isRequest) 'requestedBy': userScope.userEmail,
            if (isRequest) 'requestedAt': Timestamp.fromDate(DateTime.now()),
            'orderDate': Timestamp.fromDate(_orderDate),
            'expectedDeliveryDate': _expectedDate != null
                ? Timestamp.fromDate(_expectedDate!)
                : null,
            'receivedDate': null,
            'notes': _notesCtrl.text.trim(),
          },
          userId: userScope.userIdentifier,
          userName: userScope.userEmail,
        );
      }
      if (status == 'submitted') {
        try {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Generating PDF for Email Attachment...'),
              backgroundColor: Colors.blue,
            ));
          }
          final poData = {
            'poNumber': _poNumber,
            'supplierName': _supplierName,
            'supplierId': _supplierId,
            'orderDate': Timestamp.fromDate(_orderDate),
            'expectedDeliveryDate': _expectedDate != null
                ? Timestamp.fromDate(_expectedDate!)
                : null,
            'totalAmount': total,
            'notes': _notesCtrl.text.trim(),
            'lineItems': rows,
            'branchIds': branchIds,
          };
          await SinglePurchaseOrderPdfService.downloadPoPdf(poData);
        } catch (e) {
          debugPrint('Failed to download PDF before email: $e');
        }
        await _openSupplierEmail(rows, total);
      }
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(status == 'request_pending'
                ? 'Purchase request $_poNumber submitted for approval'
                : status == 'submitted'
                    ? 'Purchase order $_poNumber submitted'
                    : widget.editingPo != null
                        ? 'Purchase order $_poNumber updated'
                        : 'Purchase order $_poNumber saved as draft'),
            backgroundColor: Colors.green,
            action: SnackBarAction(
              label: 'COPY ID',
              textColor: Colors.white,
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _poNumber));
              },
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Save failed: $e'));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _openSupplierEmail(
    List<Map<String, dynamic>> rows,
    double totalAmount,
  ) async {
    if (_supplierEmail.trim().isEmpty) return;
    final subject = Uri.encodeComponent('Purchase Order - $_poNumber');
    final itemLines = rows
        .map((item) =>
            '${item['ingredientName']}: ${item['orderedQty']} ${item['unit']} @ ${item['unitCost']} = ${item['lineTotal']}')
        .join('\n');
    final body = Uri.encodeComponent('Dear Supplier,\n\n'
        'Please find attached our Purchase Order ($_poNumber).\n\n'
        'Purchase Order: $_poNumber\n'
        'Date: ${DateFormat('dd/MM/yyyy').format(DateTime.now())}\n'
        'Expected Delivery: ${_expectedDate != null ? DateFormat('dd/MM/yyyy').format(_expectedDate!) : "TBD"}\n\n'
        'Items Summary:\n$itemLines\n\n'
        'Total: $totalAmount QAR\n\n'
        'Notes: ${_notesCtrl.text.trim().isEmpty ? "None" : _notesCtrl.text.trim()}\n\n'
        'Thank you.');

    final emailUri = Uri.parse(
        'mailto:${_supplierEmail.trim()}?subject=$subject&body=$body');
    if (await canLaunchUrl(emailUri)) {
      await launchUrl(emailUri, mode: LaunchMode.externalApplication);
    }
  }
}

class _PoLine {
  final TextEditingController ingredientIdCtrl = TextEditingController();
  final TextEditingController ingredientNameCtrl = TextEditingController();
  final TextEditingController qtyCtrl = TextEditingController();
  final TextEditingController unitCtrl = TextEditingController(text: 'pieces');
  final TextEditingController costCtrl = TextEditingController();

  void dispose() {
    ingredientIdCtrl.dispose();
    ingredientNameCtrl.dispose();
    qtyCtrl.dispose();
    unitCtrl.dispose();
    costCtrl.dispose();
  }
}

class _SelectorOption {
  final String id;
  final String title;
  final String? subtitle;

  const _SelectorOption({
    required this.id,
    required this.title,
    this.subtitle,
  });
}

class _ItemPickerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final List<String> prioritizedIds;
  final String? currentId;
  final Function(String, String, Map<String, dynamic>) onSelect;

  const _ItemPickerSheet({
    required this.items,
    required this.prioritizedIds,
    required this.currentId,
    required this.onSelect,
  });

  @override
  State<_ItemPickerSheet> createState() => _ItemPickerSheetState();
}

class _ItemPickerSheetState extends State<_ItemPickerSheet> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filtered = widget.items.where((m) {
      final name = m['name']?.toString().toLowerCase() ?? '';
      return _search.isEmpty || name.contains(_search);
    }).toList();
    final prioritized = filtered
        .where((m) => widget.prioritizedIds.contains(m['id']?.toString()))
        .toList();
    final others = filtered
        .where((m) => !widget.prioritizedIds.contains(m['id']?.toString()))
        .toList();

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20),
      height: MediaQuery.of(context).size.height * 0.7,
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF303134)
            : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(bottom: 20),
            decoration: BoxDecoration(
              color: theme.dividerColor.withOpacity(0.1),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const Text('Select Ingredient',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              decoration: InputDecoration(
                hintText: 'Search ingredients…',
                prefixIcon: Icon(Icons.search,
                    color: theme.primaryColor.withOpacity(0.6)),
                filled: true,
                fillColor: theme.brightness == Brightness.dark
                    ? theme.scaffoldBackgroundColor
                    : Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide:
                      BorderSide(color: theme.dividerColor.withOpacity(0.1)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide:
                      BorderSide(color: theme.dividerColor.withOpacity(0.1)),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              ),
              onChanged: (v) => setState(() => _search = v.toLowerCase()),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text('No items found',
                        style: TextStyle(
                            color: theme.textTheme.bodyMedium?.color
                                ?.withOpacity(0.4))))
                : ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    children: [
                      if (prioritized.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                          child: Text(
                            'Supplier Ingredients',
                            style: TextStyle(
                              color: theme.primaryColor,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        ...prioritized.map((item) => _itemTile(item)),
                      ],
                      if (others.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                          child: Text(
                            prioritized.isEmpty
                                ? 'Ingredients'
                                : 'Other Ingredients',
                            style: TextStyle(
                              color: theme.textTheme.bodyMedium?.color
                                  ?.withOpacity(0.7),
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        ...others.map((item) => _itemTile(item)),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _itemTile(Map<String, dynamic> item) {
    final theme = Theme.of(context);
    final id = item['id'].toString();
    final name = (item['name'] ?? '').toString();
    final selected = id == widget.currentId;

    return ListTile(
      onTap: () {
        widget.onSelect(id, name, item);
        Navigator.pop(context);
      },
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: theme.dividerColor.withOpacity(0.05),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? theme.primaryColor.withOpacity(0.3)
                : theme.dividerColor.withOpacity(0.1),
          ),
        ),
        child: Icon(
          Icons.eco_outlined,
          size: 18,
          color: selected
              ? theme.primaryColor
              : theme.textTheme.bodyMedium?.color?.withOpacity(0.5),
        ),
      ),
      title: Text(
        name,
        style: TextStyle(
          fontSize: 15,
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          color:
              selected ? theme.primaryColor : theme.textTheme.bodyLarge?.color,
        ),
      ),
      subtitle: item['category'] != null
          ? Text(item['category'], style: const TextStyle(fontSize: 12))
          : null,
      trailing: selected
          ? Icon(Icons.check_circle, color: theme.primaryColor, size: 20)
          : null,
    );
  }
}
