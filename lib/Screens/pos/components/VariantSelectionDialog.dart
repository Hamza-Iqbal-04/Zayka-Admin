// lib/Screens/pos/components/VariantSelectionDialog.dart

import 'package:flutter/material.dart';
import '../../../../../constants.dart';
import '../../../../../services/pos/pos_models.dart';

class VariantSelectionDialog extends StatefulWidget {
  final String productName;
  final Map<String, dynamic> variants;

  const VariantSelectionDialog({
    super.key,
    required this.productName,
    required this.variants,
  });

  @override
  State<VariantSelectionDialog> createState() => _VariantSelectionDialogState();
}

class _VariantSelectionDialogState extends State<VariantSelectionDialog> {
  final Map<String, int> _addonCounts = {};

  double get _totalCustomizationPrice {
    double sum = 0.0;
    for (final entry in _addonCounts.entries) {
      if (entry.value <= 0) continue;
      final raw = widget.variants[entry.key];
      if (raw is! Map) continue;
      final rawPrice = raw['variantprice'] ?? raw['price'] ?? raw['amount'];
      final price = (rawPrice is num)
          ? rawPrice.toDouble()
          : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
      sum += price * entry.value;
    }
    return sum;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final surfaceBg = isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final borderColor = isDark
        ? const Color(0xFF3C4043).withValues(alpha: 0.3)
        : Colors.black.withValues(alpha: 0.08);

    final viewport = MediaQuery.sizeOf(context);
    final dialogWidth =
        viewport.width < 480 ? (viewport.width - 32).clamp(280.0, 440.0) : 440.0;
    final dialogMaxHeight = (viewport.height - 48).clamp(320.0, 650.0);

    return Dialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: borderColor),
      ),
      child: Container(
        width: dialogWidth,
        constraints: BoxConstraints(maxHeight: dialogMaxHeight),
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'CUSTOMIZE DISH & ADD-ONS',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF8AB4F8),
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.productName,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                  style: IconButton.styleFrom(
                    backgroundColor: surfaceBg,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text(
              'Select custom ingredients, patties & modifiers:',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.grey,
              ),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: widget.variants.entries.map((entry) {
                    final variantId = entry.key;
                    final rawData = entry.value;
                    final variantData = rawData is Map
                        ? Map<String, dynamic>.from(rawData)
                        : <String, dynamic>{};
                    final name = (variantData['name'] ??
                            variantData['title'] ??
                            'Addon')
                        .toString();
                    final rawPrice = variantData['variantprice'] ??
                        variantData['price'] ??
                        variantData['amount'];
                    final price = rawPrice is num
                        ? rawPrice.toDouble()
                        : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
                    final ingQty = variantData['ingredientQuantity'] ??
                        variantData['quantity'];
                    final ingUnit = variantData['ingredientUnit'] ??
                        variantData['unit'];

                    final rawMax = variantData['maxQuantity'] ??
                        variantData['maxCount'] ??
                        variantData['max'];
                    final parsedMax = rawMax is num
                        ? rawMax.toInt()
                        : (int.tryParse(rawMax?.toString() ?? '') ?? 10);
                    final maxQuantity = parsedMax > 0 ? parsedMax : 10;

                    final int currentCount = _addonCounts[variantId] ?? 0;
                    final bool isSelected = currentCount > 0;

                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? const Color(0xFF8AB4F8).withValues(alpha: 0.08)
                            : surfaceBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isSelected
                              ? const Color(0xFF8AB4F8)
                              : borderColor,
                          width: isSelected ? 1.8 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: isSelected
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: isSelected
                                        ? (isDark
                                            ? const Color(0xFF8AB4F8)
                                            : const Color(0xFF1A73E8))
                                        : (isDark
                                            ? Colors.white
                                            : Colors.black87),
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      '+ ${AppConstants.currencySymbol}${price.toStringAsFixed(2)} each',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: isDark
                                            ? Colors.white70
                                            : Colors.grey[700],
                                      ),
                                    ),
                                    if (ingQty != null &&
                                        ingQty.toString().isNotEmpty)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? Colors.white10
                                              : Colors.grey[200],
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          '$ingQty ${ingUnit ?? ''}'.trim(),
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color: isDark
                                                ? Colors.white70
                                                : Colors.black54,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          // Stepper
                          Container(
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: borderColor),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.remove, size: 16),
                                  constraints: const BoxConstraints(
                                      minWidth: 32, minHeight: 32),
                                  padding: EdgeInsets.zero,
                                  onPressed: currentCount > 0
                                      ? () {
                                          setState(() {
                                            if (currentCount == 1) {
                                              _addonCounts.remove(variantId);
                                            } else {
                                              _addonCounts[variantId] =
                                                  currentCount - 1;
                                            }
                                          });
                                        }
                                      : null,
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8),
                                  child: Text(
                                    '$currentCount',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      color: isSelected
                                          ? const Color(0xFF8AB4F8)
                                          : (isDark
                                              ? Colors.white54
                                              : Colors.grey),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.add, size: 16),
                                  constraints: const BoxConstraints(
                                      minWidth: 32, minHeight: 32),
                                  padding: EdgeInsets.zero,
                                  onPressed: currentCount < maxQuantity
                                      ? () {
                                          setState(() {
                                            _addonCounts[variantId] =
                                                currentCount + 1;
                                          });
                                        }
                                      : null,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (_totalCustomizationPrice > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Total Add-on Cost:',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '+ ${AppConstants.currencySymbol}${_totalCustomizationPrice.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF8AB4F8),
                      ),
                    ),
                  ],
                ),
              ),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: () {
                  final List<PosAddon> selectedAddons = [];
                  for (final entry in _addonCounts.entries) {
                    final id = entry.key;
                    final count = entry.value;
                    if (count <= 0) continue;

                    final raw = widget.variants[id];
                    if (raw is! Map) continue;
                    final data = Map<String, dynamic>.from(raw);
                    final name = (data['name'] ?? data['title'] ?? 'Addon').toString();
                    final rawPrice = data['variantprice'] ??
                        data['price'] ??
                        data['amount'];
                    final price = rawPrice is num
                        ? rawPrice.toDouble()
                        : (double.tryParse(rawPrice?.toString() ?? '') ?? 0.0);
                    final recipeId = data['recipeId']?.toString();
                    final ingredientId = data['ingredientId']?.toString();
                    final rawIngQty = data['ingredientQuantity'] ??
                        data['quantity'] ??
                        data['qty'];
                    final ingredientQuantity = rawIngQty is num
                        ? rawIngQty.toDouble()
                        : double.tryParse(rawIngQty?.toString() ?? '');
                    final ingredientUnit =
                        (data['ingredientUnit'] ?? data['unit'])?.toString();
                    final rawIngredients = data['ingredients'];
                    List<Map<String, dynamic>>? ingList;
                    if (rawIngredients is Iterable) {
                      ingList = rawIngredients
                          .whereType<Map>()
                          .map((m) => Map<String, dynamic>.from(m))
                          .toList();
                    }

                    selectedAddons.add(PosAddon(
                      name: name,
                      price: price,
                      count: count,
                      id: id,
                      recipeId: recipeId,
                      ingredientId: ingredientId,
                      ingredientQuantity: ingredientQuantity,
                      ingredientUnit: ingredientUnit,
                      ingredients: ingList,
                    ));
                  }
                  Navigator.pop(context, selectedAddons);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF8AB4F8),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  elevation: 0,
                ),
                child: const Text(
                  'Confirm Choices',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
