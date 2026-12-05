import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../Models/promo_models.dart';
import '../../utils/responsive_helper.dart';
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/BranchSelectorDialog.dart';
import '../../Widgets/mobile/qore_mobile_components.dart';
import '../large/promotions_screen_large.dart';
import '../../theme/app_theme_tokens.dart';

class PromoSalesScreen extends StatelessWidget {
  const PromoSalesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // ── Responsive routing ──────────────────────────────────────────────────
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return const PromotionsScreenLarge(initialCategory: 'sales');
    }
    final salesCollection = FirebaseFirestore.instance.collection('promoSales');
    final userScope = Provider.of<UserScopeService>(context);
    final branchFilter = Provider.of<BranchFilterService>(context);
    final effectiveBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    Query query = salesCollection.orderBy('priority', descending: true);

    if (effectiveBranchIds.isNotEmpty) {
      query = query.where('branchIds', arrayContainsAny: effectiveBranchIds);
    }

    final colors = context.appColors;

    return QoreMobileScaffold(
      appBar: AppBar(
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: colors.surface,
        foregroundColor: colors.textPrimary,
        title: const Text(
          'Promo Sales',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: IconButton.filledTonal(
              icon: const Icon(Icons.add_rounded),
              tooltip: 'Add promo sale',
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const PromoSaleAddEditScreen(),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      child: StreamBuilder(
        stream: query.snapshots(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const QoreMobileAsyncState(
              title: 'Loading promo sales',
              message: 'Preparing active sales campaigns.',
              isLoading: true,
            );
          }

          if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
            return const QoreMobileAsyncState(
              title: 'No promo sales found',
              message: 'Create your first timed sale or discount campaign.',
              icon: Icons.campaign_outlined,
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
                return _PromoSaleCard(
                  doc: doc,
                  salesCollection: salesCollection,
                );
              },
            );
          }

          return ListView.builder(
            padding: qoreMobileScreenPadding,
            itemCount: docs.length,
            itemBuilder: (context, index) {
              final doc = docs[index];
              return _PromoSaleCard(doc: doc, salesCollection: salesCollection);
            },
          );
        },
      ),
    );
  }
}

class _PromoSaleCard extends StatelessWidget {
  final DocumentSnapshot doc;
  final CollectionReference salesCollection;

  const _PromoSaleCard({required this.doc, required this.salesCollection});

  @override
  Widget build(BuildContext context) {
    final sale = PromoSaleModel.fromMap(
      doc.data() as Map<String, dynamic>,
      doc.id,
    );
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textColor = theme.textTheme.bodyLarge?.color ?? colorScheme.onSurface;
    final mutedColor =
        theme.textTheme.bodyMedium?.color?.withOpacity(0.72) ?? theme.hintColor;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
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
            // Status and Priority
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: sale.isActive
                        ? Colors.green.withOpacity(0.1)
                        : Colors.red.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        sale.isActive ? Icons.check_circle : Icons.cancel,
                        size: 14,
                        color: sale.isActive ? Colors.green : Colors.red,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        sale.isActive ? 'ACTIVE' : 'INACTIVE',
                        style: TextStyle(
                          color: sale.isActive ? Colors.green : Colors.red,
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
                    color: Colors.orange.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Priority: ${sale.priority}',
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

            // Title
            Text(
              sale.name,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 18,
                color: textColor,
              ),
            ),
            if (sale.nameAr != null && sale.nameAr!.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                sale.nameAr!,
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
              'Scope: ${sale.targetType.toUpperCase()}',
              style: TextStyle(fontSize: 13, color: mutedColor),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: sale.channelScope.map((ch) => _buildChannelBadge(ch)).toList(),
            ),

            const SizedBox(height: 12),
            Divider(height: 1, color: theme.dividerColor),
            const SizedBox(height: 12),

            // Discount
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.pink.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    sale.discountType == "percentage"
                        ? Icons.percent
                        : Icons.attach_money,
                    color: Colors.pink,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Discount',
                        style: TextStyle(
                          fontSize: 12,
                          color: mutedColor,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sale.discountType == "percentage"
                            ? '${sale.discountValue}% off'
                            : 'QAR ${sale.discountValue} off',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 20,
                          color: textColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),
            Text(
              'Expires: ${sale.endDate.toString().split(' ')[0]}',
              style: TextStyle(fontSize: 13, color: mutedColor),
            ),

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
                          builder: (context) => PromoSaleAddEditScreen(
                            docId: sale.saleId,
                            saleModel: sale,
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

  Widget _buildChannelBadge(String channel) {
    String label;
    Color color;
    IconData icon;
    switch (channel) {
      case 'direct_web':
        label = 'Web & App';
        color = Colors.blue;
        icon = Icons.language_rounded;
        break;
      case 'pos':
        label = 'POS';
        color = Colors.purple;
        icon = Icons.point_of_sale_rounded;
        break;
      case 'talabat':
        label = 'Talabat';
        color = Colors.orange;
        icon = Icons.delivery_dining_rounded;
        break;
      case 'keeta':
        label = 'Keeta';
        color = Colors.amber.shade800;
        icon = Icons.shopping_bag_outlined;
        break;
      case 'snoonu':
        label = 'Snoonu';
        color = Colors.red;
        icon = Icons.storefront_rounded;
        break;
      default:
        label = channel;
        color = Colors.teal;
        icon = Icons.hub_outlined;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final res = await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Delete Sale?'),
        content: const Text('Are you sure you want to delete this sale?'),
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
      await salesCollection.doc(doc.id).delete();
    }
  }
}

// --------------------------------------------------------------------------
// ADD / EDIT SCREEN
// --------------------------------------------------------------------------

class PromoSaleAddEditScreen extends StatefulWidget {
  final String? docId;
  final PromoSaleModel? saleModel;

  const PromoSaleAddEditScreen({super.key, this.docId, this.saleModel});

  @override
  State<PromoSaleAddEditScreen> createState() => _PromoSaleAddEditScreenState();
}

class _PromoSaleAddEditScreenState extends State<PromoSaleAddEditScreen> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _nameCtrl;
  late TextEditingController _nameArCtrl;
  late TextEditingController _descCtrl;
  late TextEditingController _descArCtrl;
  late TextEditingController _discountValueCtrl;
  late TextEditingController _priorityCtrl;
  late TextEditingController _maxDiscountCapCtrl;
  late TextEditingController _minOrderValueCtrl;
  late TextEditingController _imageUrlCtrl;

  bool _isActive = true;
  bool _stackableWithCoupons = false;
  DateTime _startDate = DateTime.now();
  DateTime _endDate = DateTime.now().add(const Duration(days: 7));

  String _discountType = 'percentage';
  String _targetType = 'all';

  List<String> _selectedItemIds = [];
  List<String> _selectedCategoryIds = [];
  List<String> _selectedBranchIds = [];
  List<String> _channelScope = ['direct_web', 'pos'];

  bool _isLoading = false;

  Map<String, String> _menuCategoriesCache = {};
  Map<String, Map<String, dynamic>> _menuItemsCache = {};

  @override
  void initState() {
    super.initState();
    final sale = widget.saleModel;

    _nameCtrl = TextEditingController(text: sale?.name ?? '');
    _nameArCtrl = TextEditingController(text: sale?.nameAr ?? '');
    _descCtrl = TextEditingController(text: sale?.description ?? '');
    _descArCtrl = TextEditingController(text: sale?.descriptionAr ?? '');
    _discountValueCtrl = TextEditingController(
      text: sale?.discountValue.toString() ?? '',
    );
    _priorityCtrl = TextEditingController(
      text: sale?.priority.toString() ?? '0',
    );
    _maxDiscountCapCtrl = TextEditingController(
      text: sale?.maxDiscountCap?.toString() ?? '',
    );
    _minOrderValueCtrl = TextEditingController(
      text: sale?.minOrderValue?.toString() ?? '',
    );
    _imageUrlCtrl = TextEditingController(text: sale?.imageUrl ?? '');

    _isActive = sale?.isActive ?? true;
    _stackableWithCoupons = sale?.stackableWithCoupons ?? false;

    if (sale != null) {
      _startDate = sale.startDate;
      _endDate = sale.endDate;
      _discountType = sale.discountType;
      _targetType = sale.targetType;

      if (sale.targetItemIds != null) {
        _selectedItemIds = List<String>.from(sale.targetItemIds!);
      }
      if (sale.targetCategoryIds != null) {
        _selectedCategoryIds = List<String>.from(sale.targetCategoryIds!);
      }
      _selectedBranchIds = List<String>.from(sale.branchIds);
      _channelScope = List<String>.from(sale.channelScope);
    }

    _fetchLookups();
  }

  Future<void> _fetchLookups() async {
    setState(() => _isLoading = true);
    try {
      final db = FirebaseFirestore.instance;

      // Fetch categories
      final catSnap = await db.collection('menu_categories').get();
      final Map<String, String> cats = {};
      for (var doc in catSnap.docs) {
        final d = doc.data();
        final nameEn = (d['name'] ?? doc.id).toString();
        final nameAr = (d['name_ar'] ?? '').toString();
        cats[doc.id] = nameAr.isNotEmpty ? '$nameEn / $nameAr' : nameEn;
      }

      // Fetch items
      final itemSnap = await db.collection('menu_items').get();
      final Map<String, Map<String, dynamic>> items = {};
      for (var doc in itemSnap.docs) {
        items[doc.id] = doc.data();
      }

      if (mounted) {
        setState(() {
          _menuCategoriesCache = cats;
          _menuItemsCache = items;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint("Error fetching lookups: $e");
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _saveSale() async {
    if (!_formKey.currentState!.validate()) return;

    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one branch.')),
      );
      return;
    }

    if (_channelScope.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one channel (Web, POS, or Aggregator).')),
      );
      return;
    }

    if (_targetType == 'category' && _selectedCategoryIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least 1 category.')),
      );
      return;
    }
    if (_targetType == 'specific_items' && _selectedItemIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least 1 item.')),
      );
      return;
    }

    if (_endDate.isBefore(_startDate)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('End Date must be after Start Date.')),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      final db = FirebaseFirestore.instance;

      final saleId =
          widget.docId ?? _nameCtrl.text.replaceAll(' ', '_').toLowerCase();
      final discountValue = double.tryParse(_discountValueCtrl.text) ?? 0.0;

      final sale = PromoSaleModel(
        saleId: saleId,
        name: _nameCtrl.text,
        nameAr:
            _nameArCtrl.text.trim().isEmpty ? null : _nameArCtrl.text.trim(),
        description: _descCtrl.text,
        descriptionAr:
            _descArCtrl.text.trim().isEmpty ? null : _descArCtrl.text.trim(),
        imageUrl: _imageUrlCtrl.text,
        discountType: _discountType,
        discountValue: discountValue,
        targetType: _targetType,
        targetItemIds:
            _targetType == 'specific_items' ? _selectedItemIds : null,
        targetCategoryIds:
            _targetType == 'category' ? _selectedCategoryIds : null,
        startDate: _startDate,
        endDate: _endDate,
        isActive: _isActive,
        stackableWithCoupons: _stackableWithCoupons,
        minOrderValue: double.tryParse(_minOrderValueCtrl.text),
        maxDiscountCap: double.tryParse(_maxDiscountCapCtrl.text),
        priority: int.tryParse(_priorityCtrl.text) ?? 0,
        branchIds: _selectedBranchIds,
        channelScope: _channelScope,
      );

      await db.collection('promoSales').doc(saleId).set(sale.toMap());

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Promo Sale saved successfully')),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to save promo sale')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showMultiSelectDialog(
    String title,
    Map<String, String> lookupMap,
    List<String> selectedList,
  ) {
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
                          title,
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
                  const Divider(),
                  Expanded(
                    child: ListView.builder(
                      itemCount: lookupMap.length,
                      itemBuilder: (context, index) {
                        final id = lookupMap.keys.elementAt(index);
                        final name = lookupMap[id]!;
                        final isSelected = selectedList.contains(id);

                        return CheckboxListTile(
                          title: Text(name),
                          value: isSelected,
                          onChanged: (bool? val) {
                            setModalState(() {
                              if (val == true) {
                                selectedList.add(id);
                              } else {
                                selectedList.remove(id);
                              }
                            });
                            setState(() {}); // trigger main UI reload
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

  Future<void> _selectDateTime(BuildContext context, bool isStart) async {
    final DateTime initialDate = isStart ? _startDate : _endDate;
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
      if (!context.mounted) return;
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
        if (!context.mounted) return;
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

  Widget _buildDateTimePickerField(String label, DateTime value, bool isStart) {
    final String formattedDate =
        '${value.day}/${value.month}/${value.year} ${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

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
                  color: const Color(0xFF8AB4F8),
                ),
                const SizedBox(width: 8),
                Text(
                  formattedDate,
                  style: TextStyle(
                    color: theme.textTheme.bodyLarge?.color,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16, top: 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: GoogleFonts.outfit(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).textTheme.bodyLarge?.color,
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
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      textDirection: textDirection,
      style: GoogleFonts.inter(
          fontSize: 14, color: Theme.of(context).textTheme.bodyLarge?.color),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null ? Icon(icon, size: 20) : null,
        filled: true,
        fillColor: Theme.of(context).colorScheme.surface,
        labelStyle:
            GoogleFonts.inter(fontSize: 14, color: Theme.of(context).hintColor),
        hintStyle:
            GoogleFonts.inter(fontSize: 14, color: Theme.of(context).hintColor),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Theme.of(context).dividerColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Theme.of(context).dividerColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF8AB4F8), width: 2),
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
          widget.docId == null ? 'Create Promo Sale' : 'Edit Promo Sale',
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
      body: _isLoading && _menuCategoriesCache.isEmpty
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
                        label: 'Sale Name (English)',
                        hint: 'e.g. Eid Mega Sale',
                        icon: Icons.title,
                        validator: (v) => v!.isEmpty ? 'Required' : null,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _nameArCtrl,
                        label: 'Sale Name (Arabic)',
                        hint: 'اسم العرض',
                        icon: Icons.translate,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _descCtrl,
                        label: 'Description (English)',
                        icon: Icons.description_outlined,
                        maxLines: 2,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _descArCtrl,
                        label: 'Description (Arabic)',
                        icon: Icons.description_outlined,
                        maxLines: 2,
                        textDirection: TextDirection.rtl,
                      ),
                      const SizedBox(height: 16),
                      _buildTextInput(
                        controller: _imageUrlCtrl,
                        label: 'Banner Image URL (Optional)',
                        icon: Icons.image_outlined,
                      ),
                      const SizedBox(height: 32),

                      // Discount Scope
                      _sectionHeader('Discount Scope', Icons.ads_click),
                      DropdownButtonFormField<String>(
                        value: _targetType,
                        dropdownColor: colorScheme.surface,
                        style: GoogleFonts.inter(
                            color: theme.textTheme.bodyLarge?.color,
                            fontSize: 14),
                        decoration: InputDecoration(
                          labelText: 'Apply Discount To',
                          filled: true,
                          fillColor: colorScheme.surface,
                          labelStyle: TextStyle(color: theme.hintColor),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: theme.dividerColor),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: theme.dividerColor),
                          ),
                        ),
                        items: const [
                          DropdownMenuItem(
                              value: 'all', child: Text('Entire Store')),
                          DropdownMenuItem(
                              value: 'category',
                              child: Text('Specific Categories')),
                          DropdownMenuItem(
                              value: 'specific_items',
                              child: Text('Specific Menu Items')),
                        ],
                        onChanged: (v) => setState(() => _targetType = v!),
                      ),
                      const SizedBox(height: 16),

                      if (_targetType == 'category') ...[
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () => _showMultiSelectDialog(
                                'Select Categories',
                                _menuCategoriesCache,
                                _selectedCategoryIds),
                            icon: const Icon(Icons.list),
                            label: Text(
                                'Select Categories (${_selectedCategoryIds.length} chosen)',
                                style: GoogleFonts.inter(
                                    fontWeight: FontWeight.w600)),
                            style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12))),
                          ),
                        ),
                      ] else if (_targetType == 'specific_items') ...[
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Map<String, String> itemLookup = {};
                              _menuItemsCache
                                  .forEach((k, v) => itemLookup[k] = v['name']);
                              _showMultiSelectDialog(
                                  'Select Items', itemLookup, _selectedItemIds);
                            },
                            icon: const Icon(Icons.fastfood),
                            label: Text(
                                'Select Items (${_selectedItemIds.length} chosen)',
                                style: GoogleFonts.inter(
                                    fontWeight: FontWeight.w600)),
                            style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12))),
                          ),
                        ),
                      ],
                      if (!isWide) ...[
                        const SizedBox(height: 32),
                        _buildPromoSidebar(),
                      ],
                    ],
                  );
                }

                if (isWide) {
                  final compactRow = constraints.maxWidth < 1100;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: EdgeInsets.all(compactRow ? 18 : 32),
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
                        width: compactRow ? 330 : 380,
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
                          child: _buildPromoSidebar(),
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

  Widget _buildPromoSidebar() {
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
              side: BorderSide(color: theme.dividerColor)),
          child: SwitchListTile(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text('Sale Active',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.bold,
                    color: theme.textTheme.bodyLarge?.color)),
            subtitle: Text('Visible in app',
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
            activeColor: Theme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(height: 24),

        _sectionHeader('Channel Scope', Icons.hub_outlined),
        Text(
          'Select which sales channels apply this discount:',
          style: TextStyle(fontSize: 12, color: theme.hintColor),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _buildChannelFilterChip('direct_web', 'Web & App', Icons.language_rounded, Colors.blue),
            _buildChannelFilterChip('pos', 'POS In-Store', Icons.point_of_sale_rounded, Colors.purple),
            _buildChannelFilterChip('talabat', 'Talabat', Icons.delivery_dining_rounded, Colors.orange),
            _buildChannelFilterChip('keeta', 'Keeta', Icons.shopping_bag_outlined, Colors.amber.shade800),
            _buildChannelFilterChip('snoonu', 'Snoonu', Icons.storefront_rounded, Colors.red),
          ],
        ),
        if (_channelScope.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text('At least 1 channel required *',
                style: GoogleFonts.inter(
                    color: Colors.red,
                    fontSize: 12,
                    fontWeight: FontWeight.bold)),
          ),
        const SizedBox(height: 24),

        _sectionHeader('Branch Availability', Icons.business_outlined),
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
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text('Selection Required *',
                style: GoogleFonts.inter(
                    color: Colors.red,
                    fontSize: 12,
                    fontWeight: FontWeight.bold)),
          )
        else
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(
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
          ),
        const SizedBox(height: 12),

        _sectionHeader('Discount Configuration', Icons.percent),
        DropdownButtonFormField<String>(
          value: _discountType,
          dropdownColor: colorScheme.surface,
          style: GoogleFonts.inter(
              color: theme.textTheme.bodyLarge?.color, fontSize: 14),
          decoration: InputDecoration(
            labelText: 'Type',
            filled: true,
            fillColor: colorScheme.surface,
            labelStyle: TextStyle(color: theme.hintColor),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.dividerColor)),
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.dividerColor)),
          ),
          items: const [
            DropdownMenuItem(
                value: 'percentage', child: Text('Percentage (%)')),
            DropdownMenuItem(value: 'fixed', child: Text('Fixed Amount (QAR)')),
          ],
          onChanged: (v) => setState(() => _discountType = v!),
        ),
        const SizedBox(height: 12),
        _buildTextInput(
          controller: _discountValueCtrl,
          label: 'Value',
          icon: Icons.sell_outlined,
          keyboardType: TextInputType.number,
          validator: (v) {
            if (v == null || v.isEmpty) return 'Discount value is required';
            final val = double.tryParse(v);
            if (val == null || val <= 0) return 'Enter a valid positive number';
            return null;
          },
        ),
        const SizedBox(height: 12),
        if (_discountType == 'percentage')
          _buildTextInput(
            controller: _maxDiscountCapCtrl,
            label: 'Max Cap (Optional)',
            icon: Icons.vertical_align_top,
            keyboardType: TextInputType.number,
          ),
        const SizedBox(height: 24),

        _sectionHeader('Schedule', Icons.calendar_month),
        _buildDateTimePickerField('Start Date', _startDate, true),
        const SizedBox(height: 12),
        _buildDateTimePickerField('End Date', _endDate, false),
        const SizedBox(height: 24),

        _sectionHeader('Priority & Rules', Icons.settings_outlined),
        _buildTextInput(
          controller: _priorityCtrl,
          label: 'Priority (Higher first)',
          icon: Icons.priority_high,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: 12),
        Card(
          elevation: 0,
          color: colorScheme.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: theme.dividerColor)),
          child: SwitchListTile(
            title: Text('Stackable',
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: theme.textTheme.bodyLarge?.color)),
            value: _stackableWithCoupons,
            activeColor: Theme.of(context).colorScheme.primary,
            onChanged: (v) => setState(() => _stackableWithCoupons = v),
          ),
        ),
        const SizedBox(height: 32),
        SizedBox(
          width: double.infinity,
          height: 56,
          child: ElevatedButton(
            onPressed: _isLoading ? null : _saveSale,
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
                : const Text('Save Promo Sale',
                    style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ),
      ],
    );
  }

  Widget _buildChannelFilterChip(String channelKey, String label, IconData icon, Color activeColor) {
    final isSelected = _channelScope.contains(channelKey);
    return FilterChip(
      selected: isSelected,
      avatar: Icon(icon, size: 14, color: isSelected ? Colors.white : Colors.grey),
      label: Text(label),
      selectedColor: activeColor.withValues(alpha: 0.8),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        color: isSelected ? Colors.white : null,
      ),
      onSelected: (selected) {
        setState(() {
          if (selected) {
            if (!_channelScope.contains(channelKey)) _channelScope.add(channelKey);
          } else {
            _channelScope.remove(channelKey);
          }
        });
      },
    );
  }
}
