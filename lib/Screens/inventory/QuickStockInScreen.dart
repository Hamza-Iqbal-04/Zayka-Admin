import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Models/IngredientModel.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../services/ingredients/ingredient_service.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../utils/perishable_batch_utils.dart';
import '../../Widgets/BarcodeScannerListener.dart';
import '../../Widgets/inventory_barcode_scanner.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/core/screen_action_service.dart';

class QuickStockInScreen extends StatefulWidget {
  const QuickStockInScreen({super.key});

  @override
  State<QuickStockInScreen> createState() => _QuickStockInScreenState();
}

class _QuickStockInScreenState extends State<QuickStockInScreen> {
  // Map of Ingredient ID -> { 'ingredient': IngredientModel, 'scannedQty': double }
  final Map<String, Map<String, dynamic>> _sessionItems = {};
  final Set<String> _lookupInFlightBarcodes = {};
  bool _isSaving = false;
  String _lastBranchKey = '';

  Future<void> _openCameraScanner() async {
    final barcode = await InventoryCameraBarcodeScanner.open(
      context,
      title: 'Quick Stock-In Scanner',
      helperText:
          'Scan an ingredient barcode to add it to this stock-in session.',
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
    final requirement = FeatureAccessMatrix.requirementForScreenAction(
      ScreenAction.quickStockIn,
    );
    try {
      if (!requirement.allowsOperational(context.read<AppFeatureService>())) {
        if (mounted) {
          showAppErrorDialog(
            context,
            Exception(FeatureAccessMatrix.unavailableMessage(requirement)),
          );
        }
        return;
      }
      final ingService = Provider.of<IngredientService>(context, listen: false);
      final userScope = Provider.of<UserScopeService>(context, listen: false);
      final branchFilter =
          Provider.of<BranchFilterService>(context, listen: false);
      final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
      String targetBranch;
      try {
        targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
          branchIds,
          action: 'scanning stock into inventory',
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

  // FIX M11: allow setting a precise decimal quantity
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
          decoration: const InputDecoration(labelText: 'Quantity'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              final v = double.tryParse(ctrl.text.trim());
              Navigator.pop(ctx, (v != null && v.isFinite) ? v : null);
            },
            child: const Text('Set'),
          ),
        ],
      ),
    ).then((v) {
      ctrl.dispose();
      if (!mounted || v == null || !v.isFinite) return;
      if (v <= 0) {
        setState(() => _sessionItems.remove(id));
      } else {
        setState(() => _sessionItems[id]!['scannedQty'] = v);
      }
    });
  }

  Future<void> _commitSession() async {
    if (_isSaving || _sessionItems.isEmpty) return;
    final requirement = FeatureAccessMatrix.requirementForScreenAction(
      ScreenAction.quickStockIn,
    );
    if (!requirement.allowsOperational(context.read<AppFeatureService>())) {
      showAppErrorDialog(
        context,
        Exception(FeatureAccessMatrix.unavailableMessage(requirement)),
      );
      return;
    }
    final ingService = Provider.of<IngredientService>(context, listen: false);
    final userScope = Provider.of<UserScopeService>(context, listen: false);
    final branchFilter =
        Provider.of<BranchFilterService>(context, listen: false);

    // FIX H19: confirm before committing — protects against accidental taps.
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Stock-In'),
        content: Text(
          'You are about to add ${_sessionItems.length} item${_sessionItems.length == 1 ? '' : 's'} '
          'to stock. This cannot be undone without a manual adjustment.\n\n'
          'Proceed?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isSaving = true);

    try {
      final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

      final targetBranch = InventoryBranchQueryHelper.requireSingleBranchId(
        branchIds,
        action: 'saving quick stock-in',
      );
      final recordedBy = userScope.userIdentifier.isNotEmpty
          ? userScope.userIdentifier
          : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'system');
      final recordedByName = userScope.displayName.isNotEmpty
          ? userScope.displayName
          : (userScope.userEmail.isNotEmpty ? userScope.userEmail : recordedBy);

      // Run all adjustments in parallel, retaining only failed items so staff
      // can retry without re-scanning everything.
      final errors = <String>[];
      final succeededIds = <String>[];
      final snapshot = Map<String, Map<String, dynamic>>.from(_sessionItems);
      await Future.wait(
        snapshot.entries.map((entry) async {
          final ingredient = entry.value['ingredient'] as IngredientModel;
          final qty = entry.value['scannedQty'] as double;
          try {
            // Avoid stamping a fresh receipt with a stale/expired batch date.
            final DateTime? effectiveExpiry = ingredient.isPerishable
                ? PerishableBatchUtils.expiryFromShelfLife(
                    receivedAt: TimeUtils.nowQatar(),
                    shelfLifeDays: ingredient.shelfLifeDays ?? 0,
                  )
                : null;
            await ingService.adjustStock(
              ingredientId: ingredient.id,
              branchIds: [targetBranch],
              delta: qty,
              movementType: 'receiving',
              reason: 'Quick Stock-In',
              expiryDate: effectiveExpiry,
              recordedBy: recordedBy,
              recordedByName: recordedByName,
              recordedByEmail: userScope.userEmail,
              recordedByUid: userScope.userIdentifier,
            );
            succeededIds.add(entry.key);
          } catch (e) {
            errors.add('${ingredient.name}: $e');
          }
        }),
      );

      if (mounted) {
        setState(() {
          for (final id in succeededIds) {
            _sessionItems.remove(id);
          }
        });
        if (errors.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
              '${succeededIds.length} items saved. '
              '${errors.length} failed and kept in queue:\n${errors.join('\n')}',
            ),
            backgroundColor: Colors.orange,
            duration: const Duration(seconds: 6),
          ));
        } else {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Stock successfully added!'),
              backgroundColor: Colors.green));
        }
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
    final requirement = FeatureAccessMatrix.requirementForScreenAction(
      ScreenAction.quickStockIn,
    );
    final featureAllowed = context.select<AppFeatureService, bool>(
      (features) => requirement.allowsOperational(features),
    );
    if (!featureAllowed) {
      return Scaffold(
        appBar: AppBar(title: const Text('Quick Stock-In')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              FeatureAccessMatrix.unavailableMessage(requirement),
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final branchKey = (List<String>.from(branchIds)..sort()).join('|');
    if (_lastBranchKey.isNotEmpty &&
        _lastBranchKey != branchKey &&
        _sessionItems.isNotEmpty) {
      _sessionItems.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Branch changed — cleared scanned items from the previous branch.'),
            backgroundColor: Colors.orange,
          ),
        );
      });
    }
    _lastBranchKey = branchKey;
    final bool singleBranchSelected = branchIds.length == 1;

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
                title: const Text('Discard unsaved items?'),
                content: const Text('You have scanned items that have not been saved. If you leave, your progress will be lost.'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('Cancel'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: const Text('Discard', style: TextStyle(color: Colors.red)),
                  ),
                ],
              );
            },
          );
          if (shouldPop == true) {
            if (context.mounted) {
              Navigator.of(context).pop();
            }
          }
        },
        child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        appBar: AppBar(
          title: const Text('Quick Stock-In'),
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? Colors.white.withValues(alpha: 0.02)
              : const Color(0xFFF1F5F9),
          elevation: 1,
          centerTitle: true,
          actions: [
            IconButton(
              tooltip: singleBranchSelected
                  ? 'Scan with camera'
                  : 'Select one branch before scanning',
              onPressed: singleBranchSelected ? _openCameraScanner : null,
              icon: const Icon(Icons.qr_code_scanner_rounded),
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
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF303134)
                          : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.05),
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
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withValues(alpha: 0.08),
                          width: double.infinity,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Scan barcodes to increase stock. Use the camera on iPad/mobile, or keep using an external USB/Bluetooth scanner on desktop.',
                                style: TextStyle(
                                    color:
                                        Theme.of(context).colorScheme.primary,
                                    fontWeight: FontWeight.w600),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 12),
                              InventoryScanActionButton(
                                title: 'Quick Stock-In Scanner',
                                helperText:
                                    'Scan an ingredient barcode to add it to this stock-in session.',
                                onBarcodeScanned: _handleBarcodeScanned,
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
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primary
                                              .withValues(alpha: 0.7),
                                        ),
                                        const SizedBox(height: 12),
                                        const Text(
                                          'Scan an item to begin',
                                          style: TextStyle(
                                              color: Colors.grey,
                                              fontSize: 16,
                                              fontWeight: FontWeight.w600),
                                        ),
                                        const SizedBox(height: 12),
                                        InventoryScanActionButton(
                                          title: 'Quick Stock-In Scanner',
                                          helperText:
                                              'Scan an ingredient barcode to add it to this stock-in session.',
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
                                    final expiryDate = ingredient.isPerishable
                                        ? (PerishableBatchUtils
                                                .expiryFromShelfLife(
                                                receivedAt:
                                                    TimeUtils.nowQatar(),
                                                shelfLifeDays: ingredient
                                                        .shelfLifeDays ??
                                                    0,
                                              ) ??
                                            ingredient.expiryDate)
                                        : null;

                                    return Card(
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(12)),
                                      elevation: 1,
                                      margin: const EdgeInsets.only(bottom: 12),
                                      child: ListTile(
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                                horizontal: 16, vertical: 8),
                                        title: Text(ingredient.name,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.bold)),
                                        subtitle: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                                'SKU: ${ingredient.sku ?? 'N/A'}'),
                                            if (ingredient.isPerishable)
                                              Text(
                                                expiryDate == null
                                                    ? 'Expiry: needs review after save'
                                                    : 'New batch expiry: ${_formatDate(expiryDate)}',
                                                style: TextStyle(
                                                  color: expiryDate == null
                                                      ? Colors.amber.shade800
                                                      : Colors.green.shade700,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                          ],
                                        ),
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            IconButton(
                                              icon: const Icon(
                                                  Icons.remove_circle_outline,
                                                  color: Colors.orange),
                                              onPressed: () => _adjustQty(
                                                  ingredient.id, -1.0),
                                            ),
                                            // FIX M11: allow decimal quantity entry
                                            // via a tap-to-edit text field.
                                            GestureDetector(
                                              onTap: () => _showQtyEditor(
                                                  ingredient.id, scannedQty),
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 12,
                                                        vertical: 6),
                                                decoration: BoxDecoration(
                                                  color: Theme.of(context)
                                                      .dividerColor,
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                child: Text(
                                                  scannedQty ==
                                                          scannedQty
                                                              .truncateToDouble()
                                                      ? scannedQty
                                                          .toStringAsFixed(0)
                                                      : scannedQty
                                                          .toStringAsFixed(2),
                                                  style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 16),
                                                ),
                                              ),
                                            ),
                                            IconButton(
                                              icon: const Icon(
                                                  Icons.add_circle_outline,
                                                  color: Colors.green),
                                              onPressed: () => _adjustQty(
                                                  ingredient.id, 1.0),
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
                                child: ElevatedButton(
                                  onPressed: _isSaving ? null : _commitSession,
                                  style: ElevatedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 16),
                                    backgroundColor:
                                        Theme.of(context).colorScheme.primary,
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
                                          'Save ${_sessionItems.length} Items to Stock',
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

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  Widget _buildSelectBranchPrompt(
      BuildContext context, List<String> branchIds) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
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
                isNoBranch ? 'No Branch Selected' : 'Select Branch for Stock-In',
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
                    ? 'Quick Stock-In requires a target branch. Please select a branch below to begin scanning.'
                    : 'Quick Stock-In receives inventory into one branch at a time. Select the destination branch to proceed:',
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
