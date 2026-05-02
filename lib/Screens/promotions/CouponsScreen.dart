import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/responsive_helper.dart'; // ✅ Added
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/BranchFilterService.dart';
import '../large/promotions_screen_large.dart';

class CouponManagementScreen extends StatelessWidget {
  const CouponManagementScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // ── Responsive routing ──────────────────────────────────────────────────
    if (ResponsiveHelper.isDesktop(context)) {
      return const PromotionsScreenLarge();
    }
    final couponCollection = FirebaseFirestore.instance.collection('coupons');
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final filterBranchIds = branchFilter.getFilterBranchIds(userScope.branchIds);

    Query query = couponCollection;
    if (filterBranchIds.isNotEmpty) {
      if (filterBranchIds.length == 1) {
        query = query.where('branchIds', arrayContains: filterBranchIds.first);
      } else {
        query = query.where('branchIds', arrayContainsAny: filterBranchIds);
      }
    }

    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        elevation: 0,
        backgroundColor: Colors.white,
        centerTitle: true,
        iconTheme: const IconThemeData(color: Color(0xFF8AB4F8)),
        title: Text(
          'Manage Coupons',
          style: GoogleFonts.outfit(
            fontWeight: FontWeight.bold,
            color: const Color(0xFF8AB4F8),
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
                  color: const Color(0xFF8AB4F8).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.add, color: Color(0xFF8AB4F8)),
              ),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CouponAddEditScreen()),
                );
              },
            ),
          ),
        ],
      ),
      body: StreamBuilder(
        stream: query.orderBy('created_at', descending: true).snapshots(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.card_giftcard_outlined,
                      size: 80, color: Colors.grey[400]),
                  const SizedBox(height: 16),
                  Text(
                    'No coupons found',
                    style: TextStyle(
                      fontSize: 18,
                      color: Colors.grey[600],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Add your first coupon',
                    style: TextStyle(fontSize: 14, color: Colors.grey[500]),
                  ),
                ],
              ),
            );
          }

          final docs = snapshot.data!.docs;

          // ✅ RESPONSIVE COUPONS GRID
          if (ResponsiveHelper.isTablet(context) ||
              ResponsiveHelper.isDesktop(context)) {
            return GridView.builder(
              padding: const EdgeInsets.all(20),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: ResponsiveHelper.isDesktop(context) ? 3 : 2,
                crossAxisSpacing: 16,
                mainAxisSpacing:
                    16, // Use mainAxisSpacing for vertical gaps in GridView
                childAspectRatio: 0.85,
              ),
              itemCount: docs.length,
              itemBuilder: (context, index) {
                final data = docs[index].data() as Map;
                final docId = docs[index].id;

                return _CouponCard(
                  docId: docId,
                  data: data,
                  couponCollection: couponCollection,
                );
              },
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.all(20),
            itemCount: docs.length,
            itemBuilder: (context, index) {
              final data = docs[index].data() as Map;
              final docId = docs[index].id;

              return _CouponCard(
                docId: docId,
                data: data,
                couponCollection: couponCollection,
              );
            },
          );
        },
      ),
    );
  }
}

class _CouponCard extends StatelessWidget {
  final String docId;
  final Map data;
  final CollectionReference couponCollection;

  const _CouponCard({
    required this.docId,
    required this.data,
    required this.couponCollection,
  });

  @override
  Widget build(BuildContext context) {
    // Basic Info
    final code = data['code'] ?? '';
    final titleEn = data['title'] ?? '';
    final titleAr = data['title_ar'] ?? '';

    // Display Title logic: Show Title (EN) if exists, else Code.
    final displayTitle =
        (titleEn != null && titleEn.isNotEmpty) ? titleEn : code;

    final value = data['value'] ?? 0;
    final type = data['type'] ?? 'fixed';
    final minSubtotal = data['min_subtotal'];
    final isActive = data['active'] ?? false;

    // Robust branch parsing
    List<String> bIds = [];
    if (data['branchIds'] is List) {
      bIds = List<String>.from(data['branchIds']);
    } else if (data['branchids'] is List) {
      bIds = List<String>.from(data['branchids']);
    } else if (data['branchId'] is String &&
        (data['branchId'] as String).isNotEmpty) {
      bIds = [data['branchId'] as String];
    }
    final branchIds = bIds;
    final branchesText =
        branchIds.isNotEmpty ? branchIds.join(', ') : 'All Branches';

    final valueLabel = type == "percentage" ? "$value% off" : "QAR $value off";
    final restriction = (minSubtotal != null && minSubtotal > 0)
        ? "Min. order: QAR $minSubtotal"
        : "No minimum";

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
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
            // Header Row - Status and Code/Title
            Row(
              children: [
                // Status Badge
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: isActive
                        ? Colors.green.withOpacity(0.1)
                        : Colors.red.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isActive ? Icons.check_circle : Icons.cancel,
                        size: 14,
                        color: isActive ? Colors.green : Colors.red,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isActive ? 'ACTIVE' : 'INACTIVE',
                        style: TextStyle(
                          color: isActive ? Colors.green : Colors.red,
                          fontWeight: FontWeight.bold,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                // Coupon Code Badge
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [const Color(0xFF8AB4F8), Colors.deepPurple.shade300],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    code,
                    style: GoogleFonts.outfit(
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.5,
                      color: Colors.white,
                      fontSize: 16,
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 16),

            // Display Titles if available
            if (titleEn.isNotEmpty || titleAr.isNotEmpty) ...[
              Text(
                titleEn,
                style: GoogleFonts.inter(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: Colors.black87),
              ),
              if (titleAr.isNotEmpty)
                Text(
                  titleAr,
                  style: GoogleFonts.inter(
                      fontWeight: FontWeight.w500,
                      fontSize: 14,
                      color: Colors.grey[700]),
                  textDirection: TextDirection.rtl,
                ),
              const SizedBox(height: 8),
              const Divider(height: 1),
              const SizedBox(height: 16),
            ] else ...[
              const Divider(height: 1),
              const SizedBox(height: 16),
            ],

            // Discount Value
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    type == "percentage" ? Icons.percent : Icons.attach_money,
                    color: Colors.orange,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Discount',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey[600],
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      valueLabel,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 20,
                        color: Colors.black87,
                      ),
                    ),
                  ],
                ),
              ],
            ),

            const SizedBox(height: 12),

            // Info Chips Row
            Row(
              children: [
                Expanded(
                  child: _InfoChip(
                    icon: Icons.shopping_cart_outlined,
                    label: restriction,
                    color: Colors.blue,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _InfoChip(
                    icon: Icons.business_outlined,
                    label: '${branchIds.length} branches',
                    color: Colors.teal,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),

            // Branches Detail
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.grey[100],
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.location_on_outlined,
                      size: 16, color: Colors.grey[600]),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      branchesText,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey[700],
                        fontWeight: FontWeight.w500,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Action Buttons
            Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF8AB4F8).withOpacity(0.1),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('Edit',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => CouponAddEditScreen(
                              docId: docId,
                              initialData: data,
                            ),
                          ),
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF8AB4F8),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 0,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.red.withOpacity(0.1),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Delete',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      onPressed: () async {
                        final shouldDelete = await _confirmDelete(context);
                        if (shouldDelete) {
                          await couponCollection.doc(docId).delete();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('Coupon deleted successfully')),
                            );
                          }
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 0,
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

  static Future<bool> _confirmDelete(BuildContext context) async {
    final res = await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.warning_amber_rounded, color: Colors.red),
            ),
            const SizedBox(width: 12),
            const Text('Delete Coupon?',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
        content: const Text(
            'Are you sure you want to delete this coupon? This action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            child: const Text('Delete',
                style: TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    return res ?? false;
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const _InfoChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: color,
                fontWeight: FontWeight.bold,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

// Refactored to Full Screen Responsive Add/Edit
class CouponAddEditScreen extends StatefulWidget {
  final String? docId;
  final Map? initialData;

  const CouponAddEditScreen({this.docId, this.initialData, super.key});

  @override
  State<CouponAddEditScreen> createState() => _CouponAddEditScreenState();
}

class _CouponAddEditScreenState extends State<CouponAddEditScreen> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _codeCtrl, _typeCtrl, _valueCtrl;
  late TextEditingController _minSubtotalCtrl, _maxDiscountCtrl;
  late TextEditingController _maxUsesPerUserCtrl;
  late TextEditingController _titleEnCtrl, _titleArCtrl;
  late TextEditingController _descEnCtrl, _descArCtrl;

  DateTime? _validFrom, _validUntil;
  bool _loading = false;
  bool _isActive = true;

  List<String> _selectedBranchIds = [];
  Map<String, String> _allBranches = {};
  bool _branchesLoading = true;

  @override
  void initState() {
    super.initState();
    final data = widget.initialData ?? {};

    _codeCtrl = TextEditingController(text: data['code'] ?? '');
    _typeCtrl = TextEditingController(text: data['type'] ?? 'percentage');
    _valueCtrl = TextEditingController(text: data['value']?.toString() ?? '');
    _minSubtotalCtrl = TextEditingController(text: data['min_subtotal']?.toString() ?? '');
    _maxDiscountCtrl = TextEditingController(text: data['max_discount']?.toString() ?? '0');
    _maxUsesPerUserCtrl = TextEditingController(text: data['maxUsesPerUser']?.toString() ?? '');
    _isActive = data['active'] ?? true;

    _titleEnCtrl = TextEditingController(text: data['title'] ?? '');
    _titleArCtrl = TextEditingController(text: data['title_ar'] ?? '');
    _descEnCtrl = TextEditingController(text: data['description'] ?? '');
    _descArCtrl = TextEditingController(text: data['description_ar'] ?? '');

    _validFrom = (data['valid_from'] is Timestamp)
        ? (data['valid_from'] as Timestamp).toDate()
        : DateTime.now();
    _validUntil = (data['valid_until'] is Timestamp)
        ? (data['valid_until'] as Timestamp).toDate()
        : DateTime.now().add(const Duration(days: 7));

    _selectedBranchIds = data['branchIds'] != null ? List<String>.from(data['branchIds']) : [];
    _fetchBranches();
  }

  Future<void> _fetchBranches() async {
    try {
      final snapshot = await FirebaseFirestore.instance.collection('Branch').get();
      final branches = {for (var doc in snapshot.docs) doc.id: doc.data()['name'] as String? ?? doc.id};
      if (mounted) setState(() { _allBranches = branches; _branchesLoading = false; });
    } catch (e) { setState(() => _branchesLoading = false); }
  }

  @override
  void dispose() {
    _codeCtrl.dispose(); _typeCtrl.dispose(); _valueCtrl.dispose();
    _minSubtotalCtrl.dispose(); _maxDiscountCtrl.dispose(); _maxUsesPerUserCtrl.dispose();
    _titleEnCtrl.dispose(); _titleArCtrl.dispose(); _descEnCtrl.dispose(); _descArCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width > 950;
    final isEdit = widget.docId != null;

    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        elevation: 0,
        backgroundColor: Colors.white,
        centerTitle: true,
        title: Text(isEdit ? 'Edit Coupon' : 'Create Coupon',
            style: GoogleFonts.outfit(color: Colors.black87, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.black87),
        actions: [
          if (_loading) const Padding(padding: EdgeInsets.all(16), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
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
                        child: Form(key: _formKey, child: _buildMainForm()),
                      ),
                    ),
                  ),
                ),
                Container(
                  width: 380,
                  height: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border(left: BorderSide(color: Colors.grey.shade200)),
                    boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.02), blurRadius: 10, offset: const Offset(-4, 0))],
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: _buildSidebar(),
                  ),
                ),
              ],
            );
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Form(key: _formKey, child: Column(children: [_buildMainForm(), const SizedBox(height: 32), _buildSidebar()])),
          );
        },
      ),
    );
  }

  Widget _buildMainForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Identification', Icons.badge_outlined),
        _buildTextInput(controller: _codeCtrl, label: 'Coupon Code (Unique)', icon: Icons.vpn_key_outlined, validator: (v) => v!.isEmpty ? 'Required' : null),
        const SizedBox(height: 24),
        _sectionHeader('Localization', Icons.translate),
        Row(
          children: [
            Expanded(child: _buildTextInput(controller: _titleEnCtrl, label: 'Title (English)', icon: Icons.title, validator: (v) => v!.isEmpty ? 'Required' : null)),
            const SizedBox(width: 16),
            Expanded(child: _buildTextInput(controller: _titleArCtrl, label: 'Title (Arabic)', icon: Icons.translate, textDirection: TextDirection.rtl)),
          ],
        ),
        const SizedBox(height: 16),
        _buildTextInput(controller: _descEnCtrl, label: 'Description (English)', icon: Icons.description_outlined, maxLines: 2),
        const SizedBox(height: 16),
        _buildTextInput(controller: _descArCtrl, label: 'Description (Arabic)', icon: Icons.description_outlined, maxLines: 2, textDirection: TextDirection.rtl),
        const SizedBox(height: 32),
        _sectionHeader('Usage Limits', Icons.rule_outlined),
        Row(
          children: [
            Expanded(child: _buildTextInput(controller: _minSubtotalCtrl, label: 'Min Subtotal (QAR)', icon: Icons.shopping_bag_outlined, keyboardType: TextInputType.number)),
            const SizedBox(width: 16),
            Expanded(child: _buildTextInput(controller: _maxUsesPerUserCtrl, label: 'Max Uses Per User', icon: Icons.person_outline, keyboardType: TextInputType.number)),
          ],
        ),
      ],
    );
  }

  Widget _buildSidebar() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader('Status', Icons.toggle_on_outlined),
        Card(
          elevation: 0,
          color: Colors.grey[50],
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: Colors.grey[200]!)),
          child: SwitchListTile(
            title: Text('Active', style: GoogleFonts.inter(fontWeight: FontWeight.w600)),
            value: _isActive,
            onChanged: (v) => setState(() => _isActive = v),
            activeThumbColor: Theme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(height: 24),
        _sectionHeader('Branch Access', Icons.business_outlined),
        _buildBranchSelector(),
        const SizedBox(height: 24),
        _sectionHeader('Discount Value', Icons.sell_outlined),
        DropdownButtonFormField<String>(
          initialValue: _typeCtrl.text.isEmpty ? 'percentage' : _typeCtrl.text,
          style: GoogleFonts.inter(color: Colors.black87, fontSize: 14),
          decoration: InputDecoration(
            labelText: 'Type',
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: Colors.grey[300]!)),
          ),
          items: const [
            DropdownMenuItem(value: 'percentage', child: Text('Percentage (%)')),
            DropdownMenuItem(value: 'fixed', child: Text('Fixed Amount (QAR)')),
          ],
          onChanged: (v) => setState(() => _typeCtrl.text = v!),
        ),
        const SizedBox(height: 12),
        _buildTextInput(
          controller: _valueCtrl,
          label: 'Value',
          icon: Icons.percent,
          keyboardType: TextInputType.number,
          validator: (v) {
            if (v == null || v.isEmpty) return 'Value is required';
            final val = double.tryParse(v);
            if (val == null || val <= 0) return 'Enter a valid positive number';
            return null;
          },
        ),
        const SizedBox(height: 12),
        _buildTextInput(controller: _maxDiscountCtrl, label: 'Max Discount (QAR)', icon: Icons.money_off, keyboardType: TextInputType.number),
        const SizedBox(height: 24),
        _sectionHeader('Validity Period', Icons.calendar_month_outlined),
        _dateRow('Valid From', _validFrom, true),
        const SizedBox(height: 8),
        _dateRow('Valid Until', _validUntil, false),
        const SizedBox(height: 48),
        SizedBox(
          width: double.infinity,
          height: 56,
          child: ElevatedButton(
            onPressed: _loading ? null : (widget.docId != null ? _editCoupon : _addCoupon),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8AB4F8),
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            child: _loading ? const CircularProgressIndicator(color: Colors.white) : Text(widget.docId != null ? 'Update Coupon' : 'Create Coupon', style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          Icon(icon, size: 20, color: const Color(0xFF8AB4F8)),
          const SizedBox(width: 8),
          Text(title, style: GoogleFonts.outfit(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.black87)),
        ],
      ),
    );
  }

  Widget _buildTextInput({required TextEditingController controller, required String label, String? hint, IconData? icon, int maxLines = 1, TextInputType keyboardType = TextInputType.text, TextDirection? textDirection, String? Function(String?)? validator}) {
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      textDirection: textDirection,
      style: GoogleFonts.inter(fontSize: 14),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null ? Icon(icon, size: 20) : null,
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: Colors.grey[200]!)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: Colors.grey[200]!)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Color(0xFF8AB4F8), width: 2)),
      ),
      validator: validator,
    );
  }

  Widget _buildBranchSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: _allBranches.entries.map((entry) {
            final isSelected = _selectedBranchIds.contains(entry.key);
            return FilterChip(
              label: Text(entry.value, style: const TextStyle(fontSize: 11)),
              selected: isSelected,
              selectedColor: const Color(0xFF8AB4F8),
              onSelected: (val) => setState(() => val ? _selectedBranchIds.add(entry.key) : _selectedBranchIds.remove(entry.key)),
            );
          }).toList(),
        ),
        if (_selectedBranchIds.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('Please select at least one branch *', style: GoogleFonts.inter(color: Colors.red, fontSize: 12, fontWeight: FontWeight.bold)),
          ),
      ],
    );
  }

  Widget _dateRow(String label, DateTime? date, bool isStart) {
    return InkWell(
      onTap: () async {
        final d = await showDatePicker(context: context, initialDate: date ?? DateTime.now(), firstDate: DateTime(2022), lastDate: DateTime(2100));
        if (d != null) {
          final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(date ?? DateTime.now()));
          if (t != null) {
            setState(() {
            final next = DateTime(d.year, d.month, d.day, t.hour, t.minute);
            if (isStart) {
              _validFrom = next;
            } else {
              _validUntil = next;
            }
          });
          }
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey[300]!)),
        child: Row(
          children: [
            Icon(Icons.calendar_today, size: 16, color: const Color(0xFF8AB4F8)),
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(fontSize: 12)),
            const Spacer(),
            Text(date != null ? '${date.day}/${date.month}/${date.year}' : 'Select', style: const TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Future<void> _addCoupon() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please select at least one branch.')));
      return;
    }
    setState(() => _loading = true);
    final code = _codeCtrl.text.toUpperCase();
    try {
      final snap = await FirebaseFirestore.instance.collection('coupons').doc(code).get();
      if (snap.exists) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Coupon $code exists')));
        return;
      }
      await FirebaseFirestore.instance.collection('coupons').doc(code).set(_formData(newCoupon: true));
      Navigator.pop(context);
    } catch (e) { print(e); }
    finally { setState(() => _loading = false); }
  }

  Future<void> _editCoupon() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedBranchIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please select at least one branch.')));
      return;
    }
    setState(() => _loading = true);
    try {
      await FirebaseFirestore.instance.collection('coupons').doc(widget.docId).update(_formData(newCoupon: false));
      Navigator.pop(context);
    } catch (e) { print(e); }
    finally { setState(() => _loading = false); }
  }

  Map<String, dynamic> _formData({bool newCoupon = false}) {
    final data = {
      'title': _titleEnCtrl.text, 'title_ar': _titleArCtrl.text,
      'description': _descEnCtrl.text, 'description_ar': _descArCtrl.text,
      'code': _codeCtrl.text.toUpperCase(), 'type': _typeCtrl.text,
      'value': num.tryParse(_valueCtrl.text) ?? 0,
      'min_subtotal': num.tryParse(_minSubtotalCtrl.text) ?? 0,
      'max_discount': num.tryParse(_maxDiscountCtrl.text) ?? 0,
      'maxUsesPerUser': num.tryParse(_maxUsesPerUserCtrl.text) ?? 0,
      'valid_from': _validFrom, 'valid_until': _validUntil,
      'active': _isActive, 'branchIds': _selectedBranchIds,
    };
    if (newCoupon) data['created_at'] = FieldValue.serverTimestamp();
    return data;
  }
}
