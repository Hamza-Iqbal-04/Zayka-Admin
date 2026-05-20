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

class QuickStockInScreen extends StatefulWidget {
  const QuickStockInScreen({super.key});

  @override
  State<QuickStockInScreen> createState() => _QuickStockInScreenState();
}

class _QuickStockInScreenState extends State<QuickStockInScreen> {
  // Map of Ingredient ID -> { 'ingredient': IngredientModel, 'scannedQty': double }
  final Map<String, Map<String, dynamic>> _sessionItems = {};
  bool _isSaving = false;

  void _handleBarcodeScanned(String barcode) async {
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

    final ingredient = await ingService.findByBarcode(barcode, [targetBranch]);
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
        action: 'saving quick stock-in',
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
          delta: qty, // Positive for stock in
          movementType: 'manual_adjustment',
          reason: 'Quick Stock-In',
          recordedBy: recordedBy,
          recordedByName: recordedByName,
          recordedByEmail: userScope.userEmail,
          recordedByUid: userScope.userIdentifier,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Stock successfully added!'),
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
    return BarcodeScannerListener(
      onBarcodeScanned: _handleBarcodeScanned,
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        appBar: AppBar(
          title: const Text('Quick Stock-In 🔫'),
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? Colors.white.withOpacity(0.02)
              : const Color(0xFFF1F5F9),
          elevation: 1,
          centerTitle: true,
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 650),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 24),
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? Colors.white.withOpacity(0.02)
                    : Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF303134)
                        : Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.05),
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
                    color:
                        Theme.of(context).colorScheme.primary.withOpacity(0.08),
                    width: double.infinity,
                    child: Text(
                      'Start scanning barcodes to increase stock. Adjust quantities if needed, then hit Save.',
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w600),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  Expanded(
                    child: _sessionItems.isEmpty
                        ? const Center(
                            child: Text('Scan an item to begin',
                                style: TextStyle(
                                    color: Colors.grey, fontSize: 16)),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: _sessionItems.values.length,
                            itemBuilder: (context, index) {
                              final item =
                                  _sessionItems.values.elementAt(index);
                              final ingredient =
                                  item['ingredient'] as IngredientModel;
                              final scannedQty = item['scannedQty'] as double;
                              final expiryDate = ingredient.isPerishable
                                  ? PerishableBatchUtils.expiryFromShelfLife(
                                      receivedAt: TimeUtils.nowQatar(),
                                      shelfLifeDays:
                                          ingredient.shelfLifeDays ?? 0,
                                    )
                                  : null;

                              return Card(
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                                elevation: 1,
                                margin: const EdgeInsets.only(bottom: 12),
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 8),
                                  title: Text(ingredient.name,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold)),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text('SKU: ${ingredient.sku ?? 'N/A'}'),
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
                                        onPressed: () =>
                                            _adjustQty(ingredient.id, -1.0),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context).dividerColor,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          scannedQty.toStringAsFixed(0),
                                          style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 16),
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(
                                            Icons.add_circle_outline,
                                            color: Colors.green),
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
                          child: ElevatedButton(
                            onPressed: _isSaving ? null : _commitSession,
                            style: ElevatedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              backgroundColor:
                                  Theme.of(context).colorScheme.primary,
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
                                    'Save ${_sessionItems.length} Items to Stock',
                                    style: const TextStyle(
                                        fontSize: 16, color: Colors.white)),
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
    );
  }

  String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }
}
