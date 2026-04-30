import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart';
import '../../services/inventory/PurchaseOrderService.dart';
import '../../services/inventory/SupplierImportService.dart';
import '../../Models/inventory/supplier.dart';
import '../../Models/IngredientModel.dart';
import '../../services/ingredients/IngredientService.dart';
import 'supplier_import_format_dialog.dart';
import 'components/supplier_card.dart';
import 'components/supplier_form_sheet.dart';
import '../../Widgets/AppScreenHeader.dart';
import '../../services/core/GlobalSearchService.dart';
import '../../services/core/ScreenActionService.dart';

class SuppliersScreen extends StatefulWidget {
  const SuppliersScreen({
    super.key,
    this.initialSearchQuery = '',
  });

  final String initialSearchQuery;

  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends State<SuppliersScreen> {
  String _filter = 'all';
  String _categoryFilter = 'All';
  String _searchQuery = '';
  bool _isImportingSuppliers = false;
  final TextEditingController _searchCtrl = TextEditingController();
  String? _expandedSupplierId;

  List<IngredientModel> _allIngredients = [];
  IngredientModel? _selectedIngredientFilter;
  StreamSubscription? _ingredientSub;

  final List<String> availableCategories = [
    'Produce', 'Dairy', 'Meat', 'Poultry', 'Seafood',
    'Spices', 'Dry Goods', 'Beverages', 'Packaging', 'Other'
  ];

  @override
  void initState() {
    super.initState();
    final initialQuery = widget.initialSearchQuery.trim();
    if (initialQuery.isNotEmpty) {
      _searchCtrl.text = initialQuery;
      _searchQuery = initialQuery.toLowerCase();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadIngredients();
    });
  }

  void _loadIngredients() {
    final userScope = context.read<UserScopeService>();
    final branchIds = context.read<BranchFilterService>().getFilterBranchIds(userScope.branchIds);
    final service = context.read<IngredientService>();
    _ingredientSub = service.streamAllIngredients(branchIds).listen((list) {
      if (mounted) {
        setState(() => _allIngredients = list);
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _ingredientSub?.cancel();
    super.dispose();
  }

  void _showSnackBar(String message, {Color backgroundColor = Colors.red}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Future<void> _handleSupplierImport(List<String> branchIds) async {
    if (_isImportingSuppliers) return;

    final progress = ValueNotifier<String>('Preparing supplier import');
    setState(() => _isImportingSuppliers = true);

    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          content: ValueListenableBuilder<String>(
            valueListenable: progress,
            builder: (_, val, __) => Row(
              children: [
                const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 16),
                Expanded(child: Text(val)),
              ],
            ),
          ),
        ),
      );

      final result = await SupplierImportService().pickAndImportSuppliers(
        branchIds: branchIds,
        onProgress: (msg) => progress.value = msg,
      );

      if (mounted) Navigator.pop(context);

      if (result != null) {
        _showSnackBar(
          'Import complete: ${result.createdCount} added, ${result.updatedCount} updated',
          backgroundColor: Colors.green,
        );
      }
    } catch (e) {
      if (mounted) Navigator.pop(context);
      _showSnackBar('Import failed: $e');
    } finally {
      if (mounted) setState(() => _isImportingSuppliers = false);
    }
  }

  Future<void> _openSupplierForm(List<String> branchIds, {Supplier? existing}) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SupplierFormSheet(
        existingSupplier: existing,
        branchIds: branchIds,
        availableCategories: availableCategories,
      ),
    );

    if (result == true) {
      _showSnackBar(existing == null ? 'Supplier added' : 'Supplier updated', backgroundColor: Colors.green);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final poService = context.watch<PurchaseOrderService>();

    bool? streamIsActive;
    if (_filter == 'active') streamIsActive = true;
    if (_filter == 'inactive') streamIsActive = false;

    final searchService = context.watch<GlobalSearchService>();
    final actionService = context.watch<ScreenActionService>();
    final currentSearchQuery = searchService.query;

    // Handle AppBar actions
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (actionService.pendingAction == ScreenAction.importSuppliers) {
        actionService.clearAction();
        _handleSupplierImport(branchIds);
      } else if (actionService.pendingAction == ScreenAction.addSupplier) {
        actionService.clearAction();
        _openSupplierForm(branchIds);
      }
    });

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(32.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildFilterRow(theme),
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _buildCategoryFilter(theme)),
                      const SizedBox(width: 16),
                      SizedBox(width: 260, child: _buildIngredientFilter(theme)),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Expanded(
                    child: StreamBuilder<List<Supplier>>(
                            stream: poService.streamSuppliers(branchIds, isActive: streamIsActive),
                            builder: (context, snapshot) {
                              if (snapshot.connectionState == ConnectionState.waiting) {
                                return const Center(child: CircularProgressIndicator(color: Color(0xFF4A148C)));
                              }
                              if (snapshot.hasError) {
                                return _buildEmptyState('Error loading suppliers: ${snapshot.error}', theme);
                              }

                              var suppliers = snapshot.data ?? [];
                              if (currentSearchQuery.isNotEmpty) {
                                suppliers = suppliers.where((s) {
                                  final searchIn = '${s.companyName} ${s.contactPerson} ${s.email} ${s.phone}'.toLowerCase();
                                  return searchIn.contains(currentSearchQuery);
                                }).toList();
                              }

                              if (_categoryFilter != 'All') {
                                suppliers = suppliers.where((s) => s.supplierCategories.contains(_categoryFilter)).toList();
                              }

                              if (_selectedIngredientFilter != null) {
                                suppliers = suppliers.where((s) => s.ingredientIds.contains(_selectedIngredientFilter!.id)).toList();
                              }

                              if (suppliers.isEmpty) return _buildEmptyState('No suppliers found matching your criteria.', theme);

                              return _buildSupplierGrid(suppliers, branchIds);
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(List<String> branchIds, ThemeData theme) {
    return AppScreenHeader(
      title: 'Supplier Management',
      subtitle: 'Manage relationships, contacts, and purchase history.',
      actions: [
        _buildSearchBar(theme),
        AppHeaderButton(
          icon: Icons.upload_file_outlined,
          label: 'Import',
          onTap: () => _handleSupplierImport(branchIds),
        ),
        AppHeaderButton(
          icon: Icons.add,
          label: 'Add New Supplier',
          filled: true,
          onTap: () => _openSupplierForm(branchIds),
        ),
      ],
    );
  }

  Widget _buildSearchBar(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      width: 280,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF13111C) : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? const Color(0xFF4A4452).withOpacity(0.15) : Colors.black.withOpacity(0.06),
        ),
      ),
      child: TextField(
        controller: _searchCtrl,
        style: TextStyle(color: theme.textTheme.bodyLarge?.color),
        decoration: InputDecoration(
          hintText: 'Search suppliers...',
          hintStyle: TextStyle(color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5), fontSize: 14),
          prefixIcon: Icon(Icons.search, color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5), size: 20),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          isDense: true,
        ),
        onChanged: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
      ),
    );
  }

  Widget _buildFilterRow(ThemeData theme) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text('Supplier Directory', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: theme.textTheme.bodyLarge?.color)),
        Row(
          children: [
            _statusFilterButton('All', 'all', theme),
            const SizedBox(width: 8),
            _statusFilterButton('Active', 'active', theme),
            const SizedBox(width: 8),
            _statusFilterButton('Inactive', 'inactive', theme),
          ],
        ),
      ],
    );
  }

  Widget _statusFilterButton(String label, String value, ThemeData theme) {
    final isSelected = _filter == value;
    final isDark = theme.brightness == Brightness.dark;
    return InkWell(
      onTap: () => setState(() => _filter = value),
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? theme.colorScheme.primary.withOpacity(isDark ? 0.18 : 0.1)
              : (isDark ? const Color(0xFF1D1B26).withOpacity(0.5) : Colors.white),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected
                ? theme.colorScheme.primary.withOpacity(0.4)
                : (isDark ? const Color(0xFF4A4452).withOpacity(0.15) : Colors.black.withOpacity(0.06)),
          ),
          boxShadow: isSelected ? [] : [
            BoxShadow(
              color: isDark ? Colors.black.withOpacity(0.2) : Colors.black.withOpacity(0.03),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? theme.colorScheme.primary : theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            fontSize: 13,
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryFilter(ThemeData theme) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _categoryChip('All', theme),
          ...availableCategories.map((c) => Padding(
            padding: const EdgeInsets.only(left: 8),
            child: _categoryChip(c, theme),
          )),
        ],
      ),
    );
  }

  Widget _categoryChip(String label, ThemeData theme) {
    final selected = _categoryFilter == label;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _categoryFilter = label),
      selectedColor: theme.colorScheme.primary,
      backgroundColor: theme.brightness == Brightness.dark ? Colors.white.withOpacity(0.05) : const Color(0xFFF1F5F9),
      labelStyle: TextStyle(
        color: selected ? Colors.white : theme.textTheme.bodyMedium?.color?.withOpacity(0.8),
        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
      ),
    );
  }

  Widget _buildIngredientFilter(ThemeData theme) {
    return Autocomplete<IngredientModel>(
      displayStringForOption: (i) => i.name,
      optionsBuilder: (TextEditingValue textEditingValue) {
        if (textEditingValue.text.isEmpty) {
          return const Iterable<IngredientModel>.empty();
        }
        return _allIngredients.where((i) {
          return i.name.toLowerCase().contains(textEditingValue.text.toLowerCase());
        });
      },
      onSelected: (IngredientModel selection) {
        setState(() {
          _selectedIngredientFilter = selection;
        });
      },
      fieldViewBuilder: (context, textEditingController, focusNode, onFieldSubmitted) {
        // Keep the field text synced if selected
        if (_selectedIngredientFilter != null && textEditingController.text != _selectedIngredientFilter!.name) {
           textEditingController.text = _selectedIngredientFilter!.name;
        }

        return TextField(
          controller: textEditingController,
          focusNode: focusNode,
          style: TextStyle(color: theme.textTheme.bodyLarge?.color, fontSize: 14),
          decoration: InputDecoration(
            hintText: 'Filter by ingredient...',
            hintStyle: TextStyle(color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5), fontSize: 14),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            filled: true,
            fillColor: theme.brightness == Brightness.dark ? const Color(0xFF13111C) : const Color(0xFFF9FAFB),
            prefixIcon: Icon(Icons.eco_outlined, size: 18, color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5)),
            suffixIcon: _selectedIngredientFilter != null || textEditingController.text.isNotEmpty
                ? IconButton(
                    icon: Icon(Icons.clear, size: 16, color: theme.textTheme.bodyMedium?.color?.withOpacity(0.5)),
                    onPressed: () {
                      textEditingController.clear();
                      setState(() {
                        _selectedIngredientFilter = null;
                      });
                    },
                  )
                : null,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(
                color: theme.brightness == Brightness.dark
                    ? const Color(0xFF4A4452).withOpacity(0.15)
                    : Colors.black.withOpacity(0.06),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: theme.colorScheme.primary, width: 1.5),
            ),
          ),
          onChanged: (val) {
             if (val.isEmpty) {
               setState(() => _selectedIngredientFilter = null);
             } else {
               final exactMatch = _allIngredients.cast<IngredientModel?>().firstWhere(
                 (i) => i!.name.toLowerCase() == val.trim().toLowerCase(),
                 orElse: () => null,
               );
               if (exactMatch != null && exactMatch.id != _selectedIngredientFilter?.id) {
                 setState(() => _selectedIngredientFilter = exactMatch);
               } else if (exactMatch == null && _selectedIngredientFilter != null) {
                 setState(() => _selectedIngredientFilter = null);
               }
             }
          },
          onSubmitted: (val) {
             if (val.isNotEmpty && _selectedIngredientFilter == null) {
               final bestMatch = _allIngredients.cast<IngredientModel?>().firstWhere(
                 (i) => i!.name.toLowerCase().contains(val.trim().toLowerCase()),
                 orElse: () => null,
               );
               if (bestMatch != null) {
                 setState(() => _selectedIngredientFilter = bestMatch);
                 textEditingController.text = bestMatch.name;
               }
             }
             onFieldSubmitted();
          },
        );
      },
    );
  }

  Widget _buildSupplierGrid(List<Supplier> suppliers, List<String> branchIds) {
    return LayoutBuilder(
      builder: (context, constraints) {
        int crossAxisCount = constraints.maxWidth >= 1200 ? 3 : (constraints.maxWidth >= 800 ? 2 : 1);
        final cardWidth = (constraints.maxWidth - ((crossAxisCount - 1) * 24)) / crossAxisCount - 0.1;

        return SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 32),
          child: Wrap(
            spacing: 24,
            runSpacing: 24,
            children: suppliers.map((s) => SizedBox(
              width: cardWidth,
              child: SupplierCard(
                supplier: s,
                branchIds: branchIds,
                onEdit: () => _openSupplierForm(branchIds, existing: s),
                initiallyExpanded: _expandedSupplierId == s.id,
              ),
            )).toList(),
          ),
        );
      },
    );
  }

  Widget _buildEmptyState(String message, ThemeData theme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.inventory_2_outlined, size: 64, color: theme.dividerColor),
          const SizedBox(height: 16),
          Text(message, style: TextStyle(color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6), fontSize: 16)),
        ],
      ),
    );
  }
}
