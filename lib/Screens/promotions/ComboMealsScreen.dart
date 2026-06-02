import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../Models/promo_models.dart';
import '../../utils/responsive_helper.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/BranchSelectorDialog.dart';
import '../large/promotions_screen_large.dart';
import '../../utils/currency_formatter.dart';

class ComboMealsScreen extends StatelessWidget {
  const ComboMealsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // ── Responsive routing ──────────────────────────────────────────────────
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return const PromotionsScreenLarge();
    }
    final comboCollection = FirebaseFirestore.instance.collection('combos');
    final userScope = Provider.of<UserScopeService>(context);
    final branchFilter = Provider.of<BranchFilterService>(context);
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    Query query = comboCollection.orderBy('sortOrder');

    if (effectiveBranchIds.isNotEmpty) {
      query = query.where('branchIds', arrayContainsAny: effectiveBranchIds);
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: colorScheme.surface,
        centerTitle: true,
        iconTheme: IconThemeData(color: colorScheme.primary),
        title: Text(
          'Manage Combo Deals',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: colorScheme.primary,
            fontSize: 24,
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton(
              icon: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.add, color: colorScheme.primary),
              ),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const ComboMealAddEditScreen(),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      body: StreamBuilder(
        stream: query.snapshots(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.fastfood_outlined,
                    size: 80,
                    color: theme.hintColor,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'No combo meals found',
                    style: TextStyle(
                      fontSize: 18,
                      color: theme.textTheme.bodyLarge?.color,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Create your first combo deal to boost sales',
                    style: TextStyle(fontSize: 14, color: theme.hintColor),
                  ),
                ],
              ),
            );
          }

          final docs = snapshot.data!.docs;

          if (ResponsiveHelper.isTablet(context) ||
              ResponsiveHelper.isDesktop(context)) {
            return GridView.builder(
              padding: const EdgeInsets.all(20),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: ResponsiveHelper.isDesktop(context) ? 3 : 2,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 0.85,
              ),
              itemCount: docs.length,
              itemBuilder: (context, index) {
                final doc = docs[index];
                return _ComboCard(doc: doc, comboCollection: comboCollection);
              },
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.all(20),
            itemCount: docs.length,
            itemBuilder: (context, index) {
              final doc = docs[index];
              return _ComboCard(doc: doc, comboCollection: comboCollection);
            },
          );
        },
      ),
    );
  }
}

class _ComboCard extends StatelessWidget {
  final DocumentSnapshot doc;
  final CollectionReference comboCollection;

  const _ComboCard({required this.doc, required this.comboCollection});

  @override
  Widget build(BuildContext context) {
    final combo = ComboModel.fromMap(
      doc.data() as Map<String, dynamic>,
      doc.id,
    );
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textColor = theme.textTheme.bodyLarge?.color ?? colorScheme.onSurface;
    final mutedColor =
        theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.72) ??
            theme.hintColor;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Status and Sort Order
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: combo.isActive
                        ? Colors.green.withValues(alpha: 0.1)
                        : Colors.red.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        combo.isActive ? Icons.check_circle : Icons.cancel,
                        size: 14,
                        color: combo.isActive ? Colors.green : Colors.red,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        combo.isActive ? 'ACTIVE' : 'INACTIVE',
                        style: TextStyle(
                          color: combo.isActive ? Colors.green : Colors.red,
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Order: ${combo.sortOrder}',
                    style: const TextStyle(
                      color: Colors.orange,
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 16),

            // Title & Items count
            Text(
              combo.name,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 18,
                color: textColor,
              ),
            ),
            if (combo.nameAr != null && combo.nameAr!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                combo.nameAr!,
                textDirection: TextDirection.rtl,
                style: TextStyle(
                  fontWeight: FontWeight.w500,
                  fontSize: 15,
                  color: mutedColor,
                ),
              ),
            ],
            const SizedBox(height: 4),
            Text(
              '${combo.itemIds.length} items included',
              style: TextStyle(fontSize: 13, color: mutedColor),
            ),

            const SizedBox(height: 12),
            Divider(height: 1, color: theme.dividerColor),
            const SizedBox(height: 12),

            // Pricing
            Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Combo Price',
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.primary.withValues(alpha: 0.76),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      CurrencyFormatter.format(combo.comboPrice),
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 20,
                        color: colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'Original Value',
                      style: TextStyle(fontSize: 12, color: mutedColor),
                    ),
                    Text(
                      CurrencyFormatter.format(combo.originalTotalPrice),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                        color: mutedColor,
                        decoration: TextDecoration.lineThrough,
                      ),
                    ),
                  ],
                ),
              ],
            ),

            if (combo.isLimitedTime) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.blue.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.timer_outlined,
                      size: 16,
                      color: Colors.blue,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Limited Time Offer',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.blue,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const Spacer(),

            // Actions
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => ComboMealAddEditScreen(
                            docId: combo.comboId,
                            comboModel: combo,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Edit'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF8AB4F8),
                      side: const BorderSide(color: Color(0xFF8AB4F8)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () => _confirmDelete(context),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Delete'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red[50],
                      foregroundColor: Colors.red,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final res = await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Delete Combo?'),
        content: const Text(
          'Are you sure you want to delete this combo? This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (res == true) {
      await comboCollection.doc(doc.id).delete();
    }
  }
}

// --------------------------------------------------------------------------
// ADD / EDIT SCREEN
// --------------------------------------------------------------------------

class ComboMealAddEditScreen extends StatefulWidget {
  final String? docId;
  final ComboModel? comboModel;

  const ComboMealAddEditScreen({super.key, this.docId, this.comboModel});

  @override
  State<ComboMealAddEditScreen> createState() => _ComboMealAddEditScreenState();
}

class _ComboMealAddEditScreenState extends State<ComboMealAddEditScreen> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _nameCtrl;
  late TextEditingController _nameArCtrl;
  late TextEditingController _descCtrl;
  late TextEditingController _descArCtrl;
  late TextEditingController _comboPriceCtrl;
  late TextEditingController _sortOrderCtrl;

  bool _isActive = true;
  bool _isLimitedTime = false;
  DateTime? _startDate;
  DateTime? _endDate;

  List<String> _selectedItemIds = [];
  List<String> _selectedBranchIds = [];
  double _calculatedOriginalPrice = 0.0;
  bool _isLoading = false;

  Map<String, Map<String, dynamic>> _menuItemsCache = {}; // id -> data

  @override
  void initState() {
    super.initState();
    final combo = widget.comboModel;

    _nameCtrl = TextEditingController(text: combo?.name ?? '');
    _nameArCtrl = TextEditingController(text: combo?.nameAr ?? '');
    _descCtrl = TextEditingController(text: combo?.description ?? '');
    _descArCtrl = TextEditingController(text: combo?.descriptionAr ?? '');
    _comboPriceCtrl = TextEditingController(
      text: combo?.comboPrice.toString() ?? '',
    );
    _sortOrderCtrl = TextEditingController(
      text: combo?.sortOrder.toString() ?? '0',
    );

    _isActive = combo?.isActive ?? true;
    _isLimitedTime = combo?.isLimitedTime ?? false;
    _startDate = combo?.startDate;
    _endDate = combo?.endDate;

    if (combo != null) {
      _selectedItemIds = List<String>.from(combo.itemIds);
      _selectedBranchIds = List<String>.from(combo.branchIds);
    }

    _fetchMenuItems();
  }

  Future<void> _fetchMenuItems() async {
    setState(() => _isLoading = true);
    try {
      final snap =
          await FirebaseFirestore.instance.collection('menu_items').get();
      final Map<String, Map<String, dynamic>> items = {};

      for (var doc in snap.docs) {
        items[doc.id] = doc.data();
      }

      if (mounted) {
        setState(() {
          _menuItemsCache = items;
          _isLoading = false;
          _recalculateOriginalPrice();
        });
      }
    } catch (e) {
      debugPrint("Error fetching menu items: $e");
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _recalculateOriginalPrice() {
    double total = 0;
    for (String id in _selectedItemIds) {
      if (_menuItemsCache.containsKey(id)) {
        final data = _menuItemsCache[id]!;
        final price = (data['price'] as num?)?.toDouble() ?? 0.0;
        // final discount = (data['discountedPrice'] as num?)?.toDouble();

        // Use regular price for original price baseline
        total += price;
      }
    }
    setState(() {
      _calculatedOriginalPrice = total;
    });
  }

  Future<void> _saveCombo() async {
    if (!_formKey.currentState!.validate()) return;

    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one branch.')),
      );
      return;
    }

    if (_selectedItemIds.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('A combo must contain at least 2 items.')),
      );
      return;
    }

    final price = double.tryParse(_comboPriceCtrl.text) ?? 0.0;

    if (price > _calculatedOriginalPrice) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Warning'),
          content: Text(
            'The combo price (QAR $price) is HIGHER than the original total price (QAR $_calculatedOriginalPrice). Customers will not save money. Are you sure?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Adjust Price'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
              child: const Text(
                'Save Anyway',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }

    setState(() => _isLoading = true);

    try {
      final db = FirebaseFirestore.instance;

      final comboId =
          widget.docId ?? _nameCtrl.text.replaceAll(' ', '_').toLowerCase();

      final combo = ComboModel(
        comboId: comboId,
        name: _nameCtrl.text,
        nameAr:
            _nameArCtrl.text.trim().isEmpty ? null : _nameArCtrl.text.trim(),
        description: _descCtrl.text,
        descriptionAr:
            _descArCtrl.text.trim().isEmpty ? null : _descArCtrl.text.trim(),
        itemIds: _selectedItemIds,
        originalTotalPrice: _calculatedOriginalPrice,
        comboPrice: price,
        isActive: _isActive,
        isLimitedTime: _isLimitedTime,
        startDate: _isLimitedTime ? _startDate : null,
        endDate: _isLimitedTime ? _endDate : null,
        sortOrder: int.tryParse(_sortOrderCtrl.text) ?? 0,
        orderCount: widget.comboModel?.orderCount ?? 0,
        branchIds: _selectedBranchIds,
      );

      await db.collection('combos').doc(comboId).set(combo.toMap());

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Combo saved successfully')),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      debugPrint("Error saving combo: $e");
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Failed to save combo')));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _selectDateTime(BuildContext context, bool isStart) async {
    final DateTime initialDate =
        (isStart ? _startDate : _endDate) ?? DateTime.now();
    final theme = Theme.of(context);
    final DateTime? pickedDate = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
      builder: (context, child) {
        return Theme(
          data: theme.copyWith(
            colorScheme: theme.colorScheme.copyWith(
              primary: theme.colorScheme.primary,
              onPrimary: theme.colorScheme.onPrimary,
              surface: theme.colorScheme.surface,
              onSurface: theme.textTheme.bodyLarge?.color,
            ),
          ),
          child: child!,
        );
      },
    );

    if (pickedDate != null) {
      if (!mounted) return;
      final TimeOfDay? pickedTime = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(initialDate),
        builder: (context, child) {
          return Theme(
            data: theme.copyWith(
              colorScheme: theme.colorScheme.copyWith(
                primary: theme.colorScheme.primary,
                onPrimary: theme.colorScheme.onPrimary,
                surface: theme.colorScheme.surface,
                onSurface: theme.textTheme.bodyLarge?.color,
              ),
            ),
            child: child!,
          );
        },
      );

      if (pickedTime != null) {
        if (!mounted) return;
        setState(() {
          final newDateTime = DateTime(
            pickedDate.year,
            pickedDate.month,
            pickedDate.day,
            pickedTime.hour,
            pickedTime.minute,
          );
          if (isStart) {
            _startDate = newDateTime;
          } else {
            _endDate = newDateTime;
          }
        });
      }
    }
  }

  Widget _buildDateTimePickerField(
      String label, DateTime? value, bool isStart) {
    final val = value ?? DateTime.now();
    final String formattedDate =
        '${val.day}/${val.month}/${val.year} ${val.hour.toString().padLeft(2, '0')}:${val.minute.toString().padLeft(2, '0')}';
    final theme = Theme.of(context);

    return InkWell(
      onTap: () => _selectDateTime(context, isStart),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                color: theme.hintColor,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  isStart ? Icons.calendar_today : Icons.event,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  value != null ? formattedDate : 'Select Date & Time',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight:
                        value != null ? FontWeight.w500 : FontWeight.normal,
                    color: value != null
                        ? theme.textTheme.bodyLarge?.color
                        : theme.hintColor,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showItemSelectionDialog() {
    // A simple dialog containing a checklist of all menu items grouped by category (or just a flat list for simplicity here)
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        final theme = Theme.of(context);
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Container(
              height: MediaQuery.of(context).size.height * 0.8,
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(20)),
              ),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Select Items',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: theme.textTheme.bodyLarge?.color,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ],
                    ),
                  ),
                  Divider(color: theme.dividerColor),
                  Expanded(
                    child: ListView.builder(
                      itemCount: _menuItemsCache.length,
                      itemBuilder: (context, index) {
                        final entry = _menuItemsCache.entries.elementAt(index);
                        final id = entry.key;
                        final data = entry.value;
                        final name = data['name'] ?? 'Unknown';
                        final price = data['price'] ?? 0;

                        final isSelected = _selectedItemIds.contains(id);

                        return CheckboxListTile(
                          title: Text(name),
                          subtitle: Text(
                            'QAR $price',
                            style: TextStyle(color: theme.hintColor),
                          ),
                          value: isSelected,
                          onChanged: (bool? val) {
                            setModalState(() {
                              if (val == true) {
                                _selectedItemIds.add(id);
                              } else {
                                _selectedItemIds.remove(id);
                              }
                            });
                            setState(() {
                              // Ensure main screen state is updated too
                              if (val == true &&
                                  !_selectedItemIds.contains(id)) {
                                _selectedItemIds.add(id);
                              } else if (val == false) {
                                _selectedItemIds.remove(id);
                              }
                              _recalculateOriginalPrice();
                            });
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16, top: 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: GoogleFonts.outfit(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: theme.textTheme.bodyLarge?.color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextInput({
    required TextEditingController controller,
    required String label,
    String? hint,
    IconData? icon,
    int maxLines = 1,
    TextInputType keyboardType = TextInputType.text,
    TextDirection? textDirection,
    String? Function(String?)? validator,
  }) {
    final theme = Theme.of(context);
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      textDirection: textDirection,
      style: GoogleFonts.inter(
        fontSize: 14,
        color: theme.textTheme.bodyLarge?.color,
      ),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null ? Icon(icon, size: 20) : null,
        filled: true,
        fillColor: theme.colorScheme.surface,
        labelStyle: GoogleFonts.inter(fontSize: 14, color: theme.hintColor),
        hintStyle: GoogleFonts.inter(fontSize: 14, color: theme.hintColor),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: theme.dividerColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: theme.dividerColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: theme.colorScheme.primary, width: 2),
        ),
      ),
      validator: validator,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: colorScheme.surface,
        centerTitle: true,
        title: Text(
          widget.docId == null ? 'Create Combo' : 'Edit Combo',
          style: GoogleFonts.outfit(
            color: theme.textTheme.bodyLarge?.color,
            fontWeight: FontWeight.bold,
          ),
        ),
        iconTheme: IconThemeData(color: theme.textTheme.bodyLarge?.color),
        actions: [
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.all(16.0),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
        ],
      ),
      body: _isLoading && _menuItemsCache.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 950;

                Widget buildMainContent() {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _sectionHeader('Basic Info', Icons.info_outline),
                      _buildTextInput(
                        controller: _nameCtrl,
                        label: 'Combo Name (English)',
                        hint: 'e.g. Family Feast',
                        icon: Icons.title,
                        validator: (v) => v!.isEmpty ? 'Required' : null,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _nameArCtrl,
                        label: 'Combo Name (Arabic)',
                        hint: 'اسم الكومبو',
                        icon: Icons.translate,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _descCtrl,
                        label: 'Description (English)',
                        icon: Icons.description_outlined,
                        maxLines: 3,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _descArCtrl,
                        label: 'Description (Arabic)',
                        icon: Icons.description_outlined,
                        maxLines: 3,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 32),

                      // Item Selection
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _sectionHeader('Included Items', Icons.fastfood),
                          TextButton.icon(
                            onPressed: _showItemSelectionDialog,
                            icon: const Icon(Icons.add),
                            label: Text('Add Items',
                                style: GoogleFonts.inter(
                                    fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (_selectedItemIds.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.warning_amber_rounded,
                                  color: Colors.orange),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Please select at least 2 items for this combo.',
                                  style: GoogleFonts.inter(
                                      color: Colors.deepOrange),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Container(
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            border: Border.all(color: theme.dividerColor),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            children: _selectedItemIds.map((id) {
                              final item = _menuItemsCache[id];
                              if (item == null) {
                                return ListTile(
                                  leading: const Icon(Icons.error,
                                      color: Colors.red),
                                  title: Text('Deleted Item',
                                      style: GoogleFonts.inter(
                                          color: Colors.red,
                                          fontWeight: FontWeight.w500)),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.close),
                                    onPressed: () {
                                      setState(() {
                                        _selectedItemIds.remove(id);
                                        _recalculateOriginalPrice();
                                      });
                                    },
                                  ),
                                );
                              }
                              return ListTile(
                                leading: ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: item['imageUrl'] != null
                                      ? Image.network(item['imageUrl'],
                                          width: 40,
                                          height: 40,
                                          fit: BoxFit.cover)
                                      : Container(
                                          width: 40,
                                          height: 40,
                                          color: colorScheme
                                              .surfaceContainerHighest,
                                          child: const Icon(Icons.fastfood,
                                              size: 20),
                                        ),
                                ),
                                title: Text(item['name'],
                                    style: GoogleFonts.inter(
                                        fontWeight: FontWeight.w500,
                                        fontSize: 14,
                                        color:
                                            theme.textTheme.bodyLarge?.color)),
                                subtitle: Text('QAR ${item['price']}',
                                    style: GoogleFonts.inter(
                                        fontSize: 12, color: theme.hintColor)),
                                trailing: IconButton(
                                  icon: const Icon(Icons.remove_circle_outline,
                                      color: Colors.redAccent, size: 20),
                                  onPressed: () {
                                    setState(() {
                                      _selectedItemIds.remove(id);
                                      _recalculateOriginalPrice();
                                    });
                                  },
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      if (!isWide) ...[
                        const SizedBox(height: 32),
                        _buildSettingsAndActions(),
                      ],
                    ],
                  );
                }

                if (isWide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(32),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 800),
                              child: Form(
                                  key: _formKey, child: buildMainContent()),
                            ),
                          ),
                        ),
                      ),
                      Container(
                        width: 380,
                        height: double.infinity,
                        decoration: BoxDecoration(
                          color: colorScheme.surface,
                          border: Border(
                              left: BorderSide(color: theme.dividerColor)),
                          boxShadow: [
                            BoxShadow(
                                color: Colors.black.withOpacity(0.02),
                                blurRadius: 10,
                                offset: const Offset(-4, 0))
                          ],
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: _buildSettingsAndActions(),
                        ),
                      ),
                    ],
                  );
                }

                return SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 850),
                      child: Form(key: _formKey, child: buildMainContent()),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildSettingsAndActions() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Status Card
        Card(
          elevation: 0,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: theme.dividerColor),
          ),
          child: SwitchListTile(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text('Combo Active',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.bold,
                    color: theme.textTheme.bodyLarge?.color)),
            subtitle: Text('Visible to customers',
                style: GoogleFonts.inter(fontSize: 12, color: theme.hintColor)),
            value: _isActive,
            onChanged: (v) => setState(() => _isActive = v),
            secondary: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: _isActive
                    ? Colors.green.withValues(alpha: 0.1)
                    : Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(_isActive ? Icons.check_circle : Icons.cancel,
                  color: _isActive ? Colors.green : Colors.red, size: 20),
            ),
            activeColor: colorScheme.primary,
          ),
        ),
        const SizedBox(height: 24),

        _sectionHeader('Inventory & Branch', Icons.business_outlined),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Applicable Branches',
                style: GoogleFonts.outfit(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: theme.textTheme.bodyLarge?.color)),
            TextButton(
              onPressed: () async {
                final branches = await showDialog<List<String>>(
                  context: context,
                  builder: (context) => BranchSelectorDialog(
                      initialSelectedBranchIds: _selectedBranchIds,
                      isMultiSelect: true),
                );
                if (branches != null) {
                  setState(() => _selectedBranchIds = branches);
                }
              },
              child: const Text('Select'),
            ),
          ],
        ),
        if (_selectedBranchIds.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Selection Required *',
                style: GoogleFonts.inter(
                    color: Colors.red,
                    fontSize: 12,
                    fontWeight: FontWeight.bold)),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: _selectedBranchIds
                .map((id) => Chip(
                      backgroundColor: colorScheme.surface,
                      side: BorderSide(color: theme.dividerColor),
                      label: Text(id,
                          style: TextStyle(
                              fontSize: 10,
                              color: theme.textTheme.bodyMedium?.color)),
                      onDeleted: () =>
                          setState(() => _selectedBranchIds.remove(id)),
                    ))
                .toList(),
          ),
        const SizedBox(height: 24),

        _sectionHeader('Pricing', Icons.payments_outlined),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.dividerColor)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Original Total',
                  style: GoogleFonts.inter(
                      color: theme.hintColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600)),
              Text(CurrencyFormatter.format(_calculatedOriginalPrice),
                  style: GoogleFonts.outfit(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: theme.textTheme.bodyLarge?.color)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildTextInput(
          controller: _comboPriceCtrl,
          label: 'Combo Price (QAR)',
          icon: Icons.sell,
          keyboardType: TextInputType.number,
          validator: (v) => v!.isEmpty ? 'Required' : null,
        ),
        const SizedBox(height: 24),

        _sectionHeader('Operational Settings', Icons.settings_outlined),
        _buildTextInput(
          controller: _sortOrderCtrl,
          label: 'Sort Order',
          icon: Icons.sort,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: 16),
        _sectionHeader('Time Limits', Icons.schedule),
        Card(
          elevation: 0,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: theme.dividerColor)),
          child: Column(
            children: [
              SwitchListTile(
                title: Text('Limited Time',
                    style: GoogleFonts.inter(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: theme.textTheme.bodyLarge?.color)),
                value: _isLimitedTime,
                activeColor: colorScheme.primary,
                onChanged: (v) => setState(() => _isLimitedTime = v),
              ),
              if (_isLimitedTime)
                Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: Column(
                    children: [
                      _buildDateTimePickerField('Start Date', _startDate, true),
                      const SizedBox(height: 8),
                      _buildDateTimePickerField('End Date', _endDate, false),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 32),
        SizedBox(
          width: double.infinity,
          height: 56,
          child: ElevatedButton(
            onPressed: _isLoading ? null : _saveCombo,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8AB4F8),
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            child: _isLoading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2))
                : const Text('Save Combo Meal',
                    style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ),
      ],
    );
  }
}
