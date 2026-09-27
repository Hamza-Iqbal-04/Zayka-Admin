import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Models/IngredientModel.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../Widgets/BarcodeScannerListener.dart';
import '../../Widgets/inventory_barcode_scanner.dart';
import '../../theme/app_theme_tokens.dart';

class WasteLoggingScannerScreen extends StatefulWidget {
  const WasteLoggingScannerScreen({super.key});

  @override
  State<WasteLoggingScannerScreen> createState() =>
      _WasteLoggingScannerScreenState();
}

class _WasteLoggingScannerScreenState extends State<WasteLoggingScannerScreen> {
  // Map of Ingredient ID -> { 'ingredient': IngredientModel, 'scannedQty': double }
  final Map<String, Map<String, dynamic>> _sessionItems = {};
  final Set<String> _lookupInFlightBarcodes = {};
  bool _isSaving = false;
  String _selectedReason = 'spoilage';

  static const List<String> _wasteReasons = [
    'expired',
    'spoilage',
    'spilled',
    'preparation error',
    'customer return',
    'other',
  ];

  Future<void> _openCameraScanner() async {
    final barcode = await InventoryCameraBarcodeScanner.open(
      context,
      title: 'Waste Barcode Scanner',
      helperText: 'Scan an ingredient barcode to add it to the waste session.',
    );
    if (!mounted || barcode == null) return;
    await _handleBarcodeScanned(barcode);
  }

  Future<void> _handleBarcodeScanned(String rawBarcode) async {
    final barcode = InventoryBarcodeInput.normalizeAndValidate(rawBarcode);
    if (barcode == null) {
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception('That barcode is not valid. Try scanning again.'),
        );
      }
      return;
    }
    if (_lookupInFlightBarcodes.contains(barcode)) {
      return;
    }
    _lookupInFlightBarcodes.add(barcode);

    try {
      final ingService = Provider.of<IngredientService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
      String targetBranch;
      try {
        targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
          branchIds,
          action: 'scanning waste',
        );
      } catch (e) {
        if (mounted) showAppErrorDialog(context, e);
        return;
      }

      final ingredient =
          await ingService.findByBarcode(barcode, [targetBranch]);
      if (!mounted) return;

      if (ingredient == null) {
        showAppErrorDialog(
          context,
          Exception('Scanned barcode not found in inventory'),
        );
        return;
      }

      setState(() {
        if (_sessionItems.containsKey(ingredient.id)) {
          _sessionItems[ingredient.id]!['scannedQty'] =
              (_sessionItems[ingredient.id]!['scannedQty'] as double) + 1.0;
        } else {
          _sessionItems[ingredient.id] = {
            'ingredient': ingredient,
            'scannedQty': 1.0,
          };
        }
      });
    } finally {
      _lookupInFlightBarcodes.remove(barcode);
    }
  }

  void _adjustQty(String id, double delta) {
    setState(() {
      if (_sessionItems.containsKey(id)) {
        final newQty = (_sessionItems[id]!['scannedQty'] as double) + delta;
        if (newQty <= 0) {
          _sessionItems.remove(id);
        } else {
          _sessionItems[id]!['scannedQty'] = newQty;
        }
      }
    });
  }

  void _showQtyEditor(String id, double currentQty) {
    final ctrl = TextEditingController(text: currentQty.toStringAsFixed(2));
    showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Set Quantity'),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Quantity to Waste'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              final v = double.tryParse(ctrl.text.trim());
              Navigator.pop(ctx, v);
            },
            child: const Text('Set'),
          ),
        ],
      ),
    ).then((newQty) {
      if (newQty != null && newQty > 0 && mounted) {
        setState(() {
          if (_sessionItems.containsKey(id)) {
            _sessionItems[id]!['scannedQty'] = newQty;
          }
        });
      }
    });
  }

  Future<void> _commitSession() async {
    if (_sessionItems.isEmpty) return;

    setState(() => _isSaving = true);

    try {
      final ingService = Provider.of<IngredientService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

      final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
        branchIds,
        action: 'saving scanned waste',
      );
      final recordedBy = userScope.userIdentifier.isNotEmpty
          ? userScope.userIdentifier
          : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'system');
      final recordedByName = userScope.displayName.isNotEmpty
          ? userScope.displayName
          : (userScope.userEmail.isNotEmpty ? userScope.userEmail : recordedBy);

      for (final item in _sessionItems.values) {
        final ingredient = item['ingredient'] as IngredientModel;
        final qty = item['scannedQty'] as double;

        await ingService.adjustStock(
          ingredientId: ingredient.id,
          branchIds: [targetBranch],
          delta: -qty, // Negative for waste
          movementType: 'waste',
          reason: _selectedReason,
          recordedBy: recordedBy,
          recordedByName: recordedByName,
          recordedByEmail: userScope.userEmail,
          recordedByUid: userScope.userIdentifier,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Waste successfully logged!'),
            backgroundColor: Colors.green));
        setState(() {
          _sessionItems.clear();
        });
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final bool singleBranchSelected = branchIds.length == 1;
    final colors = context.appColors;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return BarcodeScannerListener(
      onBarcodeScanned: _handleBarcodeScanned,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          if (_sessionItems.isEmpty) {
            Navigator.of(context).pop();
            return;
          }
          final bool? shouldPop = await showDialog<bool>(
            context: context,
            builder: (context) {
              return AlertDialog(
                title: const Text('Discard unsaved waste logs?'),
                content: const Text(
                    'You have scanned items that have not been submitted. If you leave, your progress will be lost.'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Cancel'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child:
                        const Text('Discard', style: TextStyle(color: Colors.red)),
                  ),
                ],
              );
            },
          );
          if (shouldPop == true && context.mounted) {
            Navigator.of(context).pop();
          }
        },
        child: Scaffold(
          backgroundColor: colors.pageBackground,
          appBar: AppBar(
            title: Text('Scan Waste', style: TextStyle(color: colors.textPrimary, fontWeight: FontWeight.bold)),
            backgroundColor: colors.surface,
            foregroundColor: colors.textPrimary,
            elevation: 1,
            centerTitle: true,
            actions: [
              IconButton(
                tooltip: singleBranchSelected
                    ? 'Scan with camera'
                    : 'Select one branch before scanning',
                onPressed: singleBranchSelected ? _openCameraScanner : null,
                icon: Icon(Icons.qr_code_scanner_rounded, color: colors.primary),
              ),
            ],
          ),
          body: !singleBranchSelected
              ? _buildSelectBranchPrompt(context, branchIds)
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 24),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: colors.border),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.05),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          )
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(16),
                            color: isDark ? Colors.red.withOpacity(0.12) : Colors.red.shade50,
                            width: double.infinity,
                            child: Column(
                              children: [
                                const Text(
                                  'Scan barcodes to add items to the waste log. Use the camera on iPad/mobile or an external scanner on desktop. Items are deducted only when you confirm.',
                                  style: TextStyle(
                                      color: Colors.red, fontWeight: FontWeight.w500),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 12),
                                InventoryScanActionButton(
                                  title: 'Waste Barcode Scanner',
                                  helperText:
                                      'Scan an ingredient barcode to add it to the waste session.',
                                  label: 'Scan Waste Item',
                                  onBarcodeScanned: _handleBarcodeScanned,
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Text('Reason: ',
                                        style: TextStyle(fontWeight: FontWeight.bold)),
                                    const SizedBox(width: 8),
                                    DropdownButton<String>(
                                      value: _selectedReason,
                                      items: _wasteReasons.map((String reason) {
                                        return DropdownMenuItem<String>(
                                          value: reason,
                                          child: Text(reason),
                                        );
                                      }).toList(),
                                      onChanged: (String? newValue) {
                                        setState(() {
                                          if (newValue != null) {
                                            _selectedReason = newValue;
                                          }
                                        });
                                      },
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: _sessionItems.isEmpty
                                ? Center(
                                    child: Padding(
                                      padding: const EdgeInsets.all(24),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.qr_code_scanner_rounded,
                                            size: 46,
                                            color: Colors.red.withValues(alpha: 0.7),
                                          ),
                                          const SizedBox(height: 12),
                                          const Text(
                                            'Scan an item to begin',
                                            style: TextStyle(
                                              color: Colors.grey,
                                              fontSize: 16,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          InventoryScanActionButton(
                                            title: 'Waste Barcode Scanner',
                                            helperText:
                                                'Scan an ingredient barcode to add it to the waste session.',
                                            label: 'Scan with Camera',
                                            onBarcodeScanned:
                                                _handleBarcodeScanned,
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : ListView.builder(
                                    padding: const EdgeInsets.all(16),
                                    itemCount: _sessionItems.values.length,
                                    itemBuilder: (context, index) {
                                      final item =
                                          _sessionItems.values.elementAt(index);
                                      final ingredient =
                                          item['ingredient'] as IngredientModel;
                                      final scannedQty =
                                          item['scannedQty'] as double;

                                      return Card(
                                        shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(12)),
                                        elevation: 1,
                                        margin:
                                            const EdgeInsets.only(bottom: 12),
                                        child: ListTile(
                                          contentPadding:
                                              const EdgeInsets.symmetric(
                                                  horizontal: 16, vertical: 8),
                                          title: Text(ingredient.name,
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold)),
                                          subtitle: Text(
                                              'SKU: ${ingredient.sku ?? 'N/A'} • Unit: ${ingredient.unit}'),
                                          trailing: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              IconButton(
                                                icon: const Icon(
                                                    Icons.remove_circle_outline,
                                                    color: Colors.orange),
                                                onPressed: () =>
                                                    _adjustQty(ingredient.id, -1.0),
                                              ),
                                              InkWell(
                                                onTap: () => _showQtyEditor(
                                                    ingredient.id, scannedQty),
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                child: Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                          horizontal: 12,
                                                          vertical: 6),
                                                  decoration: BoxDecoration(
                                                    color: Colors.grey.shade100,
                                                    borderRadius:
                                                        BorderRadius.circular(8),
                                                    border: Border.all(
                                                        color: Colors.grey
                                                            .shade300),
                                                  ),
                                                  child: Text(
                                                    '${scannedQty.toStringAsFixed(scannedQty.truncateToDouble() == scannedQty ? 0 : 2)} ${ingredient.unit}',
                                                    style: const TextStyle(
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        fontSize: 14,
                                                        color: Colors.red),
                                                  ),
                                                ),
                                              ),
                                              IconButton(
                                                icon: const Icon(
                                                    Icons.add_circle_outline,
                                                    color: Colors.red),
                                                onPressed: () =>
                                                    _adjustQty(ingredient.id, 1.0),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          if (_sessionItems.isNotEmpty)
                            SafeArea(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: ElevatedButton(
                                    onPressed: _isSaving ? null : _commitSession,
                                    style: ElevatedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 16),
                                      backgroundColor: Colors.red,
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(12)),
                                    ),
                                    child: _isSaving
                                        ? const SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                                color: Colors.white,
                                                strokeWidth: 2))
                                        : Text(
                                            'Confirm Waste for ${_sessionItems.length} Items',
                                            style: const TextStyle(
                                                fontSize: 16,
                                                color: Colors.white)),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildSelectBranchPrompt(
      BuildContext context, List<String> branchIds) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = Colors.red;
    final isNoBranch = branchIds.isEmpty;
    final branchFilterService = context.watch<BranchFilterService>();
    final userScope = context.watch<UserScopeService>();
    final availableBranchIds =
        userScope.branchIds.isNotEmpty ? userScope.branchIds : branchIds;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      primary.withValues(alpha: 0.12),
                      primary.withValues(alpha: 0.04)
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: primary.withValues(alpha: 0.2), width: 1.5),
                ),
                child: Icon(
                  isNoBranch ? Icons.store_outlined : Icons.call_split_rounded,
                  size: 36,
                  color: primary.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                isNoBranch ? 'No Branch Selected' : 'Select Branch for Waste Logging',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: theme.textTheme.bodyLarge?.color,
                  letterSpacing: -0.3,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                isNoBranch
                    ? 'Waste logging requires a target branch. Please select a branch below to begin scanning.'
                    : 'Waste is deducted from one branch at a time. Select the active branch to proceed:',
                style: TextStyle(
                  fontSize: 14,
                  color:
                      theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.65),
                  height: 1.5,
                ),
                textAlign: TextAlign.center,
              ),
              if (availableBranchIds.isNotEmpty) ...[
                const SizedBox(height: 24),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: availableBranchIds.map((bId) {
                    final name = branchFilterService.getBranchName(bId);
                    return ElevatedButton.icon(
                      onPressed: () {
                        branchFilterService.selectBranch(bId);
                      },
                      icon: const Icon(Icons.storefront_outlined, size: 18),
                      label: Text(name.isNotEmpty ? name : bId),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isDark
                            ? Colors.white.withValues(alpha: 0.08)
                            : Colors.white,
                        foregroundColor: primary,
                        elevation: 1,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                              color: primary.withValues(alpha: 0.3)),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
