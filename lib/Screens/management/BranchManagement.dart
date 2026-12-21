import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import '../../utils/responsive_helper.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/RestaurantStatusService.dart';
import '../operations/RestaurantTimingScreen.dart';
import '../large/BranchManagementScreenLarge.dart';
import '../../utils/currency_formatter.dart';
import '../../services/branch/branch_service.dart'; // ✅ Added
import '../../services/upload/image_upload_service.dart';
import '../../theme/app_theme_tokens.dart';

Map<String, dynamic> _safeDocData(dynamic raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return <String, dynamic>{};
}

double _safeDouble(dynamic value, [double fallback = 0.0]) {
  if (value == null) return fallback;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString()) ?? fallback;
}

String _safeNumStr(dynamic value, [String fallback = '0']) {
  if (value == null) return fallback;
  if (value is num) return value.toString();
  final n = num.tryParse(value.toString());
  return n != null ? n.toString() : fallback;
}

class MultiBranchSelector extends StatefulWidget {
  final List<String> selectedIds;
  final ValueChanged<List<String>> onChanged;
  final List<String>? allowedBranchIds;
  final bool shrinkWrap;
  final double? maxHeight;

  const MultiBranchSelector({
    super.key,
    required this.selectedIds,
    required this.onChanged,
    this.allowedBranchIds,
    this.shrinkWrap = false,
    this.maxHeight,
  });

  @override
  State<MultiBranchSelector> createState() => _MultiBranchSelectorState();
}

class _MultiBranchSelectorState extends State<MultiBranchSelector> {
  late List<String> _selectedIds;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _selectedIds = List.from(widget.selectedIds);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _handleSelectionChange(String branchId, bool selected) {
    if (!mounted) return; // ADD THIS CHECK

    setState(() {
      if (selected) {
        _selectedIds.add(branchId);
      } else {
        _selectedIds.remove(branchId);
      }
    });

    if (mounted) {
      // ADD THIS CHECK
      widget.onChanged(_selectedIds);
    }
  }

  void _handleSelectAll(List<QueryDocumentSnapshot> branches) {
    if (!mounted) return; // ADD THIS CHECK

    setState(() {
      _selectedIds = branches.map((doc) => doc.id).toList();
    });

    if (mounted) {
      // ADD THIS CHECK
      widget.onChanged(_selectedIds);
    }
  }

  void _handleClearAll() {
    if (!mounted) return; // ADD THIS CHECK

    setState(() {
      _selectedIds = [];
    });

    if (mounted) {
      // ADD THIS CHECK
      widget.onChanged(_selectedIds);
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance.collection('Branch').snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }

        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Branches could not load',
            message:
                'Refresh this selector. If branches still do not load, contact an admin.',
            source: 'BranchManagement.multiSelector',
            error: snapshot.error,
            compact: true,
          );
        }

        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.grey[50],
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.grey.shade300),
            ),
            child: const Center(
              child: Text(
                'No branches available',
                style: TextStyle(color: Colors.grey),
              ),
            ),
          );
        }

        final rawBranches = snapshot.data!.docs;
        final branches = widget.allowedBranchIds != null
            ? rawBranches.where((doc) => widget.allowedBranchIds!.contains(doc.id)).toList()
            : rawBranches;

        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.grey[50],
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.grey.shade300),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header with selection count
              Row(
                children: [
                  const Icon(Icons.business,
                      color: Color(0xFF8AB4F8), size: 20),
                  const SizedBox(width: 8),
                  const Text(
                    'Select Branches',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFF8AB4F8).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '${_selectedIds.length} selected',
                      style: const TextStyle(
                        color: Color(0xFF8AB4F8),
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Select All / None buttons
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _handleSelectAll(branches),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF8AB4F8),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                      child: const Text('Select All'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _handleClearAll,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                      child: const Text('Clear All'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Branches list
              widget.shrinkWrap
                  ? Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(8),
                        color: Colors.white,
                      ),
                      padding: const EdgeInsets.only(top: 4, bottom: 8),
                      child: Column(
                        children: branches.map((doc) {
                          final data = _safeDocData(doc.data());
                          final branchName = data['name']?.toString() ?? doc.id;
                          final isSelected = _selectedIds.contains(doc.id);

                          return Container(
                            margin: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFF8AB4F8).withValues(alpha: 0.08)
                                  : null,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFF8AB4F8).withValues(alpha: 0.4)
                                    : Colors.transparent,
                              ),
                            ),
                            child: CheckboxListTile(
                              dense: true,
                              title: Text(
                                branchName,
                                style: TextStyle(
                                  fontWeight: isSelected
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                  color: isSelected
                                      ? const Color(0xFF8AB4F8)
                                      : Colors.black87,
                                ),
                              ),
                              value: isSelected,
                              onChanged: (bool? selected) {
                                if (selected != null) {
                                  _handleSelectionChange(doc.id, selected);
                                }
                              },
                              activeColor: Theme.of(context).colorScheme.primary,
                              controlAffinity: ListTileControlAffinity.leading,
                            ),
                          );
                        }).toList(),
                      ),
                    )
                  : Container(
                      constraints: BoxConstraints(
                          maxHeight: widget.maxHeight ?? 220),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(8),
                        color: Colors.white,
                      ),
                      child: Scrollbar(
                        controller: _scrollController,
                        thumbVisibility: branches.length > 2,
                        child: SingleChildScrollView(
                          controller: _scrollController,
                          primary: false,
                          padding: const EdgeInsets.only(top: 4, bottom: 12),
                          child: Column(
                            children: branches.map((doc) {
                              final data = _safeDocData(doc.data());
                              final branchName = data['name']?.toString() ?? doc.id;
                              final isSelected = _selectedIds.contains(doc.id);

                              return Container(
                                margin: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? const Color(0xFF8AB4F8).withValues(alpha: 0.08)
                                      : null,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: isSelected
                                        ? const Color(0xFF8AB4F8).withValues(alpha: 0.4)
                                        : Colors.transparent,
                                  ),
                                ),
                                child: CheckboxListTile(
                                  dense: true,
                                  title: Text(
                                    branchName,
                                    style: TextStyle(
                                      fontWeight: isSelected
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                      color: isSelected
                                          ? const Color(0xFF8AB4F8)
                                          : Colors.black87,
                                    ),
                                  ),
                                  value: isSelected,
                                  onChanged: (bool? selected) {
                                    if (selected != null) {
                                      _handleSelectionChange(doc.id, selected);
                                    }
                                  },
                                  activeColor: Theme.of(context).colorScheme.primary,
                                  controlAffinity: ListTileControlAffinity.leading,
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    ),
            ],
          ),
        );
      },
    );
  }
}

class BranchManagementScreen extends StatefulWidget {
  const BranchManagementScreen({super.key});

  @override
  State<BranchManagementScreen> createState() => _BranchManagementScreenState();
}

class _BranchManagementScreenState extends State<BranchManagementScreen> {
  String _searchQuery = '';

  @override
  Widget build(BuildContext context) {
    // ── Responsive routing ──────────────────────────────────────────────────
    if (ResponsiveHelper.isLargeWorkspace(context)) {
      return const BranchManagementScreenLarge();
    }
    final branchCollection = FirebaseFirestore.instance.collection('Branch');

    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        elevation: 0,
        backgroundColor: Colors.white,
        centerTitle: true,
        title: const Text(
          'Branch Management',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: Color(0xFF8AB4F8),
            fontSize: 24,
          ),
        ),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 16),
            decoration: BoxDecoration(
              color: const Color(0xFF8AB4F8),
              borderRadius: BorderRadius.circular(12),
            ),
            child: IconButton(
              icon: const Icon(Icons.add, color: Colors.white),
              onPressed: () {
                showDialog(
                  context: context,
                  builder: (_) => const BranchDialog(),
                );
              },
              tooltip: 'Add New Branch',
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Enhanced Search Section
          Container(
            margin: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF8AB4F8).withOpacity(0.1),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: TextField(
              decoration: InputDecoration(
                hintText: 'Search branches by name or city...',
                hintStyle: TextStyle(color: Colors.grey[400]),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: Colors.white,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: Colors.deepPurple.shade300,
                  size: 24,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 16,
                ),
              ),
              onChanged: (query) {
                setState(() {
                  _searchQuery = query.toLowerCase();
                });
              },
            ),
          ),
          // Enhanced Branch List
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('Branch')
                  .orderBy('name')
                  .snapshots(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CircularProgressIndicator(
                          valueColor: AlwaysStoppedAnimation(
                            const Color(0xFF8AB4F8),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Loading branches...',
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                  );
                }

                if (snapshot.hasError) {
                  return Center(
                    child: LargeScreenErrorState(
                      title: 'Branches could not load',
                      message:
                          'Refresh Branches. If branch setup still does not load, contact an admin.',
                      source: 'BranchManagement.branchesStream',
                      error: snapshot.error,
                      compact: true,
                    ),
                  );
                }

                if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.business_outlined,
                          size: 64,
                          color: Colors.grey[400],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'No branches found.',
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 18,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Add your first branch to get started.',
                          style: TextStyle(
                            color: Colors.grey[500],
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  );
                }

                final docs = snapshot.data!.docs;

                // Filter branches based on search query
                final filteredDocs = docs.where((doc) {
                  final data = _safeDocData(doc.data());
                  final name = (data['name'] ?? '').toString().toLowerCase();
                  final address = data['address'] as Map? ?? {};
                  final city = (address['city'] ?? '').toString().toLowerCase();

                  return name.contains(_searchQuery) ||
                      city.contains(_searchQuery);
                }).toList();

                if (filteredDocs.isEmpty && _searchQuery.isNotEmpty) {
                  return Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.search_off,
                          size: 64,
                          color: Colors.grey[400],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'No branches match your search.',
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 18,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Try a different search term.',
                          style: TextStyle(
                            color: Colors.grey[500],
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  );
                }

                // ✅ RESPONSIVE BRANCH GRID
                if (ResponsiveHelper.isTablet(context) ||
                    ResponsiveHelper.isDesktop(context)) {
                  return GridView.builder(
                    padding: const EdgeInsets.all(20),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount:
                          ResponsiveHelper.isDesktop(context) ? 3 : 2,
                      crossAxisSpacing: 16,
                      mainAxisSpacing: 16,
                      childAspectRatio: 0.9, // Premium large card ratio
                    ),
                    itemCount: filteredDocs.length,
                    itemBuilder: (context, index) {
                      final doc = filteredDocs[index];
                      return _BranchCardLarge(
                        doc: doc,
                        onEdit: () {
                          final data = _safeDocData(doc.data());
                          showDialog(
                            context: context,
                            builder: (_) => BranchDialog(
                              docId: doc.id,
                              initialData: data,
                            ),
                          );
                        },
                        onDelete: () => _handleDelete(context, doc),
                      );
                    },
                  );
                }

                return ListView.separated(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  itemCount: filteredDocs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 16),
                  itemBuilder: (context, index) {
                    final doc = filteredDocs[index];
                    return _BranchCard(
                      doc: doc,
                      onEdit: () {
                        final data = _safeDocData(doc.data());
                        showDialog(
                          context: context,
                          builder: (_) => BranchDialog(
                            docId: doc.id,
                            initialData: data,
                          ),
                        );
                      },
                      onDelete: () => _handleDelete(context, doc),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleDelete(BuildContext context, QueryDocumentSnapshot doc) async {
    final data = _safeDocData(doc.data());
    final branchName = data['name']?.toString() ?? doc.id;
    final branchId = doc.id;

    try {
      final activeOrdersSnap = await FirebaseFirestore.instance
          .collection('Orders')
          .where('status', whereIn: [
            'pending',
            'confirmed',
            'preparing',
            'ready',
            'out_for_delivery'
          ])
          .get();

      final activeDocs = activeOrdersSnap.docs.where((d) {
        final oData = _safeDocData(d.data());
        final bIds = (oData['branchIds'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            [];
        final bId = oData['branchId']?.toString() ?? '';
        return bIds.contains(branchId) || bId == branchId;
      }).toList();

      if (!context.mounted) return;

      bool shouldDelete = false;
      bool autoCancelOrders = false;

      if (activeDocs.isNotEmpty) {
        final action = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Delete "$branchName"?',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            content: Text(
              'Branch "$branchName" has ${activeDocs.length} active order(s) in progress.\n\n'
              'Deleting will cancel these active orders and permanently remove the branch.\n\n'
              'This action cannot be undone.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'cancel'),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () => Navigator.pop(ctx, 'force_delete'),
                child: const Text('Cancel Orders & Delete Branch',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        );

        if (action == 'force_delete') {
          shouldDelete = true;
          autoCancelOrders = true;
        }
      } else {
        shouldDelete = await _confirmDelete(context);
      }

      if (!shouldDelete || !context.mounted) return;

      if (autoCancelOrders && activeDocs.isNotEmpty) {
        final batch = FirebaseFirestore.instance.batch();
        for (final oDoc in activeDocs) {
          batch.update(oDoc.reference, {
            'status': 'cancelled',
            'orderStatus': 'cancelled',
            'cancellationReason': 'Branch deleted by administrator',
            'cancelledAt': FieldValue.serverTimestamp(),
          });
        }
        await batch.commit();
      }

      await FirebaseFirestore.instance.collection('Branch').doc(branchId).delete();

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Branch "$branchName" deleted successfully.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        showAppErrorDialog(context, Exception('Failed to delete branch. Please try again.'));
      }
    }
  }

  static Future<bool> _confirmDelete(BuildContext context) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 28),
            const SizedBox(width: 12),
            const Text('Delete Branch?',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
        content: const Text(
          'Are you sure you want to delete this branch? This action cannot be undone. All associated tables and data will be lost.',
          style: TextStyle(fontSize: 16),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            style: TextButton.styleFrom(
              foregroundColor: Colors.grey[600],
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            child: const Text('Cancel',
                style: TextStyle(fontWeight: FontWeight.w500)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            child: const Text('Delete',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    return result ?? false;
  }
}

class _BranchCard extends StatelessWidget {
  final QueryDocumentSnapshot doc;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _BranchCard({
    required this.doc,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final data = _safeDocData(doc.data());
    final name = data['name']?.toString() ?? 'Unnamed Branch';
    final email = data['email']?.toString() ?? '';
    final phone = data['phone']?.toString() ?? '';
    final address = data['address'] as Map? ?? {};
    final city = address['city']?.toString() ?? '';
    final street = address['street']?.toString() ?? '';
    final isOpen = data['isOpen'] ?? false;
    final logoUrl = data['logoUrl'] as String? ?? '';
    final estimatedTime = (data['estimatedTime'] ?? '').toString();
    final deliveryFee = _safeDouble(data['deliveryFee']);
    final freeDeliveryRange = _safeDouble(data['freeDeliveryRange']);
    final noDeliveryRange = _safeDouble(data['noDeliveryRange']);
    final tables = data['Tables'] as Map? ?? {};
    final isCentralKitchen = data['isCentralKitchen'] ?? false;
    final brand = data['brand'] as String? ?? '';

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withOpacity(0.4)
                : Colors.black.withOpacity(0.06),
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _showBranchDetails(context),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header Row
              Row(
                children: [
                  // Branch Logo/Icon
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      color: const Color(0xFF8AB4F8).withOpacity(0.1),
                    ),
                    child: logoUrl.isNotEmpty
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Image.network(
                              logoUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) =>
                                  Icon(
                                Icons.business_rounded,
                                color: const Color(0xFF8AB4F8),
                                size: 32,
                              ),
                            ),
                          )
                        : Icon(
                            Icons.business_rounded,
                            color: const Color(0xFF8AB4F8),
                            size: 32,
                          ),
                  ),
                  const SizedBox(width: 16),
                  // Branch Info
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 18,
                                  color: Colors.black87,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            // Status Switch
                            // Status Switch with proper safety checks
                            // Status Switch with proper safety checks
                            _BranchStatusSwitch(
                              branchId: doc.id,
                              initialIsOpen: isOpen,
                            ),
                          ],
                        ),
                        if (brand.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.orange.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                  color: Colors.orange.withOpacity(0.3)),
                            ),
                            child: Text(
                              brand.toUpperCase(),
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.orange,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 4),
                        if (city.isNotEmpty)
                          Row(
                            children: [
                              Icon(
                                Icons.location_on_rounded,
                                size: 16,
                                color: Colors.grey[600],
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  city,
                                  style: TextStyle(
                                    color: Colors.grey[600],
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 16),

              // Status Badge
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: isOpen
                          ? Colors.green.withOpacity(0.1)
                          : Colors.red.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: isOpen
                            ? Colors.green.withOpacity(0.3)
                            : Colors.red.withOpacity(0.3),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isOpen
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          size: 16,
                          color: isOpen ? Colors.green : Colors.red,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          isOpen ? 'OPEN' : 'CLOSED',
                          style: TextStyle(
                            color: isOpen ? Colors.green : Colors.red,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isCentralKitchen) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFF8AB4F8).withOpacity(0.1),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                            color: const Color(0xFF8AB4F8).withOpacity(0.3)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.factory,
                              size: 14, color: Color(0xFF8AB4F8)),
                          const SizedBox(width: 4),
                          const Text(
                            'CENTRAL KITCHEN',
                            style: TextStyle(
                              color: Color(0xFF8AB4F8),
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (tables.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.blue.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.table_restaurant_rounded,
                            size: 14,
                            color: Colors.blue,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '${tables.length}',
                            style: const TextStyle(
                              color: Colors.blue,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),

              const SizedBox(height: 16),

              // Quick Info Row
              if ((estimatedTime.isNotEmpty && estimatedTime != '0') ||
                  deliveryFee > 0 ||
                  freeDeliveryRange > 0)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.grey[50],
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey[200]!),
                  ),
                  child: Row(
                    children: [
                      if (estimatedTime.isNotEmpty && estimatedTime != '0') ...[
                        Icon(
                          Icons.timer_outlined,
                          size: 16,
                          color: Colors.grey[600],
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$estimatedTime min',
                          style: TextStyle(
                            color: Colors.grey[700],
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 16),
                      ],
                      if (deliveryFee > 0) ...[
                        Icon(
                          Icons.delivery_dining_outlined,
                          size: 16,
                          color: Colors.grey[600],
                        ),
                        const SizedBox(width: 4),
                        Text(
                          CurrencyFormatter.format(deliveryFee),
                          style: TextStyle(
                            color: Colors.grey[700],
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 16),
                      ],
                      if (freeDeliveryRange > 0) ...[
                        Icon(
                          Icons.local_shipping_outlined,
                          size: 16,
                          color: Colors.grey[600],
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Free: ${freeDeliveryRange.toStringAsFixed(3)}km',
                          style: TextStyle(
                            color: Colors.grey[700],
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

              const SizedBox(height: 16),

              // Action Buttons
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                      label: const Text('View Details'),
                      onPressed: () => _showBranchDetails(context),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF8AB4F8),
                        side: BorderSide(
                            color: const Color(0xFF8AB4F8).withOpacity(0.5)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                    onPressed: onEdit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF8AB4F8),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 20),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline_rounded,
                          color: Colors.red),
                      onPressed: onDelete,
                      tooltip: 'Delete Branch',
                      padding: const EdgeInsets.all(12),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showBranchDetails(BuildContext context) {
    final data = _safeDocData(doc.data());
    final name = data['name']?.toString() ?? 'Unnamed Branch';
    final email = data['email']?.toString() ?? 'Not provided';
    final phone = data['phone']?.toString() ?? 'Not provided';
    final address = data['address'] as Map? ?? {};
    final estimatedTime = (data['estimatedTime'] ?? 'Not set').toString();
    final deliveryFee = _safeDouble(data['deliveryFee']);
    final freeDeliveryRange = _safeDouble(data['freeDeliveryRange']);
    final noDeliveryRange = _safeDouble(data['noDeliveryRange']);
    final logoUrl = data['logoUrl']?.toString() ?? '';
    final isOpen = data['isOpen'] ?? false;
    final offerCarousel = List.from(data['offer_carousel'] is Iterable ? data['offer_carousel'] : []);
    final tables = data['Tables'] as Map? ?? {};
    final isCentralKitchen = data['isCentralKitchen'] ?? false;
    final brand = data['brand'] as String? ?? 'Not specified';

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            if (logoUrl.isNotEmpty)
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.network(
                  logoUrl,
                  width: 40,
                  height: 40,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFF8AB4F8).withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.business, color: Color(0xFF8AB4F8)),
                  ),
                ),
              )
            else
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF8AB4F8).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.business, color: Color(0xFF8AB4F8)),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                name,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: Container(
          width: 600,
          constraints: const BoxConstraints(maxWidth: 600),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildDetailSection('Contact Information', [
                  _buildDetailRow(
                      Icons.branding_watermark_outlined, 'Brand', brand),
                  _buildDetailRow(Icons.email_outlined, 'Email', email),
                  _buildDetailRow(Icons.phone_outlined, 'Phone', phone),
                ]),

                const SizedBox(height: 16),

                _buildDetailSection('Address', [
                  _buildDetailRow(Icons.location_city_outlined, 'City',
                      address['city'] ?? 'Not provided'),
                  _buildDetailRow(Icons.location_city_outlined, 'City (Arabic)',
                      address['city_ar'] ?? 'Not provided'), // Added Arabic
                  _buildDetailRow(Icons.location_on_outlined, 'Street',
                      address['street'] ?? 'Not provided'),
                  _buildDetailRow(Icons.location_on_outlined, 'Street (Arabic)',
                      address['street_ar'] ?? 'Not provided'), // Added Arabic
                ]),

                const SizedBox(height: 16),

                _buildDetailSection('Business Details', [
                  _buildDetailRow(
                      Icons.timer_outlined, 'Estimated Time', estimatedTime),
                  _buildDetailRow(Icons.delivery_dining_outlined,
                      'Delivery Fee', CurrencyFormatter.format(deliveryFee)),
                  _buildDetailRow(
                    Icons.local_shipping_outlined,
                    'Free Delivery Range',
                    freeDeliveryRange > 0
                        ? '${freeDeliveryRange.toStringAsFixed(3)} km'
                        : 'Not set',
                  ),
                  _buildDetailRow(
                    Icons.do_not_disturb_outlined,
                    'No Delivery Range',
                    noDeliveryRange > 0
                        ? '${noDeliveryRange.toStringAsFixed(3)} km'
                        : 'Not set',
                  ),
                  _buildDetailRow(
                    isOpen
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    'Status',
                    isOpen ? 'Open' : 'Closed',
                    color: isOpen ? Colors.green : Colors.red,
                  ),
                  _buildDetailRow(Icons.table_restaurant_outlined, 'Tables',
                      '${tables.length} configured'),
                  _buildDetailRow(
                    isCentralKitchen ? Icons.factory : Icons.store,
                    'Branch Type',
                    isCentralKitchen ? 'Central Kitchen' : 'Regular Branch',
                    color: isCentralKitchen
                        ? const Color(0xFF8AB4F8)
                        : Colors.grey,
                  ),
                ]),

                // AFTER
                if (offerCarousel.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  // --- New Image Carousel Section ---
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Offer Carousel',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: Color(0xFF8AB4F8),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height:
                            150, // Or any height you prefer for the carousel
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          itemCount: offerCarousel.length,
                          itemBuilder: (context, index) {
                            final imageUrl = offerCarousel[index];
                            return Padding(
                              padding: const EdgeInsets.only(right: 10.0),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12.0),
                                child: Image.network(
                                  imageUrl,
                                  width:
                                      250, // Width for each image in the carousel
                                  fit: BoxFit.cover,
                                  // Shows a loading indicator while the image loads
                                  loadingBuilder:
                                      (context, child, loadingProgress) {
                                    if (loadingProgress == null) return child;
                                    return Container(
                                      width: 250,
                                      color: Colors.grey[200],
                                      child: Center(
                                        child: CircularProgressIndicator(
                                          color: const Color(0xFF8AB4F8),
                                          value: loadingProgress
                                                      .expectedTotalBytes !=
                                                  null
                                              ? loadingProgress
                                                      .cumulativeBytesLoaded /
                                                  loadingProgress
                                                      .expectedTotalBytes!
                                              : null,
                                        ),
                                      ),
                                    );
                                  },
                                  // Shows a placeholder if an image fails to load
                                  errorBuilder: (context, error, stackTrace) {
                                    return Container(
                                      width: 250,
                                      color: Colors.grey[200],
                                      child: const Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(Icons.broken_image,
                                              color: Colors.grey, size: 40),
                                          SizedBox(height: 4),
                                          Text('Image failed',
                                              style: TextStyle(
                                                  color: Colors.grey)),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            style: TextButton.styleFrom(foregroundColor: Colors.grey[600]),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailSection(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 16,
            color: Color(0xFF8AB4F8),
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.grey[50],
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.grey[200]!),
          ),
          child: Column(
            children: children,
          ),
        ),
      ],
    );
  }

  Widget _buildDetailRow(IconData icon, String label, String value,
      {Color? color}) {
    // This helper function also needs to be updated to show Arabic in detail view if it was passed.
    // However, since the branch address fetching logic is outside this file, we can leave this as-is
    // since the Arabic fields are now added to the DB and will be available for the receipt (OrdersScreen.dart).
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: color ?? Colors.deepPurple.shade400),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: Text(
              '$label:',
              style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              value,
              style: TextStyle(fontSize: 14, color: color ?? Colors.black87),
            ),
          ),
        ],
      ),
    );
  }
}

class BranchDialog extends StatefulWidget {
  final String? docId;
  final Map? initialData;
  const BranchDialog({this.docId, this.initialData, super.key});

  @override
  State<BranchDialog> createState() => _BranchDialogState();
}

class _BranchDialogState extends State<BranchDialog> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _nameCtrl,
      _emailCtrl,
      _phoneCtrl,
      _websiteCtrl,
      _estimatedTimeCtrl,
      _logoUrlCtrl,
      _deliveryFeeCtrl,
      _brandCtrl;
  late TextEditingController _cityCtrl, _streetCtrl, _latCtrl, _lngCtrl;
  late TextEditingController _cityArCtrl,
      _streetArCtrl; // <-- ADDED ARABIC CONTROLLERS
  late TextEditingController _freeDeliveryRangeCtrl, _noDeliveryRangeCtrl;
  late List<String> _offerCarousel;
  String _attendanceValidationMode = 'No Restriction';
  late TextEditingController _geofenceRadiusCtrl, _geofenceGraceBandCtrl, _maxGpsAccuracyCtrl;
  bool _isOpen = true;
  bool _isCentralKitchen = false;
  bool _isLoading = false;
  bool _isUploading = false;
  final Set<String> _deletingCarouselUrls = <String>{};
  bool _mapControllerDisposed = false; // ✅ Guard against double-dispose

  late MapController mapController;
  GeoPoint? selectedGeoPoint;
  LatLng? initialCenter;
  final TextEditingController searchController = TextEditingController();
  bool isMapLoading = true;

  @override
  void initState() {
    super.initState();

    mapController = MapController();

    final data = widget.initialData != null
        ? _safeDocData(widget.initialData)
        : <String, dynamic>{};

    _nameCtrl = TextEditingController(text: data['name']?.toString() ?? '');
    _emailCtrl = TextEditingController(text: data['email']?.toString() ?? '');
    _phoneCtrl = TextEditingController(text: data['phone']?.toString() ?? '');
    _websiteCtrl = TextEditingController(
        text: data['website']?.toString() ??
            data['websiteUrl']?.toString() ??
            data['url']?.toString() ??
            '');
    _estimatedTimeCtrl =
        TextEditingController(text: data['estimatedTime']?.toString() ?? '');
    _logoUrlCtrl = TextEditingController(text: data['logoUrl']?.toString() ?? '');
    _deliveryFeeCtrl = TextEditingController(
        text: _safeNumStr(data['deliveryFee'], '0'));
    _freeDeliveryRangeCtrl = TextEditingController(
        text: _safeNumStr(data['freeDeliveryRange'], '0'));
    _noDeliveryRangeCtrl = TextEditingController(
        text: _safeNumStr(data['noDeliveryRange'], '0'));

    final rawMode = data['attendanceValidationMode']?.toString().trim();
    const validModes = {
      'No Restriction',
      'GPS Geofence',
      'GPS Geofence + Manager Override',
      'Manager Approval Only',
    };
    if (validModes.contains(rawMode)) {
      _attendanceValidationMode = rawMode!;
    } else if (rawMode == 'strict' || rawMode == 'gps' || rawMode == 'geofence') {
      _attendanceValidationMode = 'GPS Geofence';
    } else if (rawMode == 'override' || rawMode == 'gps_override') {
      _attendanceValidationMode = 'GPS Geofence + Manager Override';
    } else if (rawMode == 'manager' || rawMode == 'approval') {
      _attendanceValidationMode = 'Manager Approval Only';
    } else {
      _attendanceValidationMode = 'No Restriction';
    }

    _geofenceRadiusCtrl =
        TextEditingController(text: _safeNumStr(data['geofenceRadius'], '100'));
    _geofenceGraceBandCtrl =
        TextEditingController(text: _safeNumStr(data['geofenceGraceBand'], '50'));
    _maxGpsAccuracyCtrl =
        TextEditingController(text: _safeNumStr(data['maxGpsAccuracy'], '50'));
    _brandCtrl = TextEditingController(text: data['brand']?.toString() ?? '');

    final rawAddress = data['address'];
    final Map<String, dynamic> address = rawAddress is Map
        ? Map<String, dynamic>.from(rawAddress)
        : <String, dynamic>{};
    _cityCtrl = TextEditingController(text: address['city']?.toString() ?? '');
    _streetCtrl =
        TextEditingController(text: address['street']?.toString() ?? '');

    // <-- INITIALIZE NEW ARABIC CONTROLLERS
    _cityArCtrl =
        TextEditingController(text: address['city_ar']?.toString() ?? '');
    _streetArCtrl =
        TextEditingController(text: address['street_ar']?.toString() ?? '');

    GeoPoint? geo;
    final rawGeo =
        address['geolocation'] ?? data['geolocation'] ?? data['location'];
    if (rawGeo is GeoPoint) {
      geo = rawGeo;
    } else if (rawGeo is Map) {
      final lat = rawGeo['latitude'] ?? rawGeo['lat'];
      final lng = rawGeo['longitude'] ?? rawGeo['lng'];
      final latD = lat is num
          ? lat.toDouble()
          : double.tryParse(lat?.toString() ?? '');
      final lngD = lng is num
          ? lng.toDouble()
          : double.tryParse(lng?.toString() ?? '');
      if (latD != null && lngD != null && (latD != 0 || lngD != 0)) {
        geo = GeoPoint(latD, lngD);
      }
    }

    if (geo != null && (geo.latitude != 0 || geo.longitude != 0)) {
      selectedGeoPoint = geo;
      initialCenter = LatLng(geo.latitude, geo.longitude);
      isMapLoading = false;
    } else {
      _initializeMapToCurrentUserLocation();
    }

    _latCtrl = TextEditingController(
        text: selectedGeoPoint?.latitude.toString() ?? '0');
    _lngCtrl = TextEditingController(
        text: selectedGeoPoint?.longitude.toString() ?? '0');

    final rawCarousel = data['offer_carousel'];
    if (rawCarousel is Iterable) {
      _offerCarousel = rawCarousel.map((e) => e.toString()).toList();
    } else {
      _offerCarousel = [];
    }
    _isOpen = data['isOpen'] == true || data['isOpen'] == null;
    _isCentralKitchen = data['isCentralKitchen'] == true;
  }

  Future<void> _initializeMapToCurrentUserLocation() async {
    try {
      Position position = await _determinePosition();
      if (mounted) {
        setState(() {
          initialCenter = LatLng(position.latitude, position.longitude);
          selectedGeoPoint = GeoPoint(position.latitude, position.longitude);
          _latCtrl.text = position.latitude.toString();
          _lngCtrl.text = position.longitude.toString();
          isMapLoading = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && initialCenter != null) {
            try {
              mapController.move(initialCenter!, 15.0);
            } catch (e) {
              debugPrint('⚠️ [BranchDialog] mapController.move safe catch: $e');
            }
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          initialCenter =
              LatLng(25.276987, 51.52002); // Default location (Doha)
          isMapLoading = false;
        });
      }
    }
  }

  Future<Position> _determinePosition() async {
    bool serviceEnabled;
    LocationPermission permission;

    serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return Future.error('Location services are disabled.');
    }

    permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        return Future.error('Location permissions are denied');
      }
    }

    if (permission == LocationPermission.deniedForever) {
      return Future.error('Location permissions are permanently denied.');
    }

    return await Geolocator.getCurrentPosition();
  }

  Future<void> reverseGeocode(LatLng point) async {
    final url = 'https://nominatim.openstreetmap.org/reverse'
        '?format=json&lat=${point.latitude}&lon=${point.longitude}&addressdetails=1';
    try {
      final response = await http.get(
        Uri.parse(url),
        headers: {
          'User-Agent': 'YourAppName/1.0',
          'Accept-Language': 'en', // Force English
        },
      );
      if (response.statusCode == 200 && mounted) {
        final data = json.decode(response.body);
        final address = data['address'];
        setState(() {
          _streetCtrl.text = address['road'] ?? data['display_name'] ?? '';
          _cityCtrl.text =
              address['city'] ?? address['town'] ?? address['village'] ?? '';

          // NOTE: Nominatim doesn't provide automatic Arabic reverse geocoding here,
          // so these fields will need to be manually entered by the user or
          // an additional call to a translation service would be needed.
          // We leave them empty on auto-update.
        });
      }
    } catch (e) {
      // Fail silently
    }
  }

  Future<void> forwardGeocode(String query) async {
    if (query.isEmpty) return;
    final url = 'https://nominatim.openstreetmap.org/search'
        '?format=json&q=$query&addressdetails=1&limit=1';
    try {
      final response = await http.get(
        Uri.parse(url),
        headers: {
          'User-Agent': 'YourAppName/1.0',
          'Accept-Language': 'en', // Force English
        },
      );
      if (response.statusCode == 200 && mounted) {
        final data = json.decode(response.body);
        if (data.isNotEmpty) {
          final result = data[0];
          final lat = double.parse(result['lat']);
          final lon = double.parse(result['lon']);
          final point = LatLng(lat, lon);
          setState(() {
            selectedGeoPoint = GeoPoint(lat, lon);
            _latCtrl.text = lat.toString();
            _lngCtrl.text = lon.toString();
            mapController.move(point, 15.0);
          });
          await reverseGeocode(point); // Will fill English city/street
        }
      }
    } catch (e) {
      // Fail silently
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    _websiteCtrl.dispose();
    _estimatedTimeCtrl.dispose();
    _logoUrlCtrl.dispose();
    _deliveryFeeCtrl.dispose();
    _freeDeliveryRangeCtrl.dispose();
    _noDeliveryRangeCtrl.dispose();
    _cityCtrl.dispose();
    _streetCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    _brandCtrl.dispose();
    _geofenceRadiusCtrl.dispose();
    _geofenceGraceBandCtrl.dispose();
    _maxGpsAccuracyCtrl.dispose();

    // <-- DISPOSE NEW ARABIC CONTROLLERS
    _cityArCtrl.dispose();
    _streetArCtrl.dispose();

    searchController.dispose();
    // ✅ Guard mapController dispose (it may throw if already disposed)
    if (!_mapControllerDisposed) {
      _mapControllerDisposed = true;
      mapController.dispose();
    }
    super.dispose();
  }

  Future<void> _saveBranch() async {
    if (!_formKey.currentState!.validate()) return;

    // ✅ Extra validation not covered by TextFormField validators
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      showAppErrorDialog(context, Exception('Branch name is required.'));
      return;
    }

    final estimatedTime = int.tryParse(_estimatedTimeCtrl.text.trim());
    if (estimatedTime == null || estimatedTime <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Estimated time must be a positive number.')));
      return;
    }

    final deliveryFee = double.tryParse(_deliveryFeeCtrl.text) ?? 0;
    if (deliveryFee < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Delivery fee cannot be negative.')));
      return;
    }

    if (mounted) setState(() => _isLoading = true);

    try {
      final isEdit = widget.docId != null;
      final newDocId = _branchDocIdFromName(name);
      final branchCol = FirebaseFirestore.instance.collection('Branch');

      if (!isEdit) {
        final exists = await branchCol.doc(newDocId).get();
        if (exists.exists) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text('A branch with this name already exists.')));
          }
          return;
        }
      }

      final branchData = {
        'name': name,
        'email': _emailCtrl.text.trim(),
        'phone': _phoneCtrl.text.trim(),
        'website': _websiteCtrl.text.trim(),
        'estimatedTime': estimatedTime,
        'logoUrl': _logoUrlCtrl.text.trim(),
        'deliveryFee': deliveryFee,
        'freeDeliveryRange': double.tryParse(_freeDeliveryRangeCtrl.text) ?? 0,
        'noDeliveryRange': double.tryParse(_noDeliveryRangeCtrl.text) ?? 0,
        'brand': _brandCtrl.text.trim(),
        'isOpen': _isOpen,
        'isCentralKitchen': _isCentralKitchen,
        'attendanceValidationMode': _attendanceValidationMode,
        'geofenceRadius': double.tryParse(_geofenceRadiusCtrl.text) ?? 100,
        'geofenceGraceBand': double.tryParse(_geofenceGraceBandCtrl.text) ?? 50,
        'maxGpsAccuracy': double.tryParse(_maxGpsAccuracyCtrl.text) ?? 50,
        'address': {
          'city': _cityCtrl.text.trim(),
          'street': _streetCtrl.text.trim(),
          'city_ar': _cityArCtrl.text.trim(),
          'street_ar': _streetArCtrl.text.trim(),
          'geolocation': GeoPoint(double.tryParse(_latCtrl.text) ?? 0,
              double.tryParse(_lngCtrl.text) ?? 0),
        },
        'offer_carousel': _offerCarousel,
      };

      if (isEdit) {
        // Branch IDs are immutable after creation because staff, orders, stock,
        // reports, and QR sessions all reference the existing document id.
        await branchCol
            .doc(widget.docId!)
            .set(branchData, SetOptions(merge: true));
        if (mounted) {
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Branch "$name" updated successfully!'),
            backgroundColor: Colors.green,
          ));
        }
      } else {
        // ✅ New branch: use BranchService with progress dialog
        if (!mounted) return;
        Navigator.pop(context); // Close the form dialog first
        final createBranchData = {
          ...branchData,
          'Tables': {},
          'id': newDocId,
          'isActive': true,
          'timezone': 'Asia/Qatar',
          'workingHours': {},
          'manuallyClosed': false,
          'manuallyOpened': false,
          'isScheduledOpen': false,
          'statusReason': 'New Branch Created',
          'lastStatusUpdate': FieldValue.serverTimestamp(),
        };

        // Show progress dialog
        if (mounted) {
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (_) => _BranchCreationProgressDialog(
              branchName: name,
              branchData: createBranchData,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception(_friendlyError(e)));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Converts Firestore/network errors to user-friendly messages.
  String _friendlyError(Object e) {
    final msg = e.toString().toLowerCase();
    if (msg.contains('permission-denied')) {
      return 'Permission denied. Contact your admin.';
    }
    if (msg.contains('unavailable') || msg.contains('network')) {
      return 'Network error. Check your connection.';
    }
    if (msg.contains('already-exists')) {
      return 'A branch with this name already exists.';
    }
    return 'Something went wrong. Please try again.';
  }

  String _branchDocIdFromName(String name) {
    final sanitized = name
        .trim()
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'[/#?\\]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return sanitized.isEmpty
        ? 'Branch_${DateTime.now().millisecondsSinceEpoch}'
        : sanitized;
  }

  Future<void> pickAndUploadImage() async {
    if (_isUploading) return;
    if (mounted) {
      setState(() {
        _isUploading = true;
      });
    }

    try {
      final result = await ImageUploadService().pickCompressAndUploadImage(
        context: context,
        storageFolder: 'branch_offer_carousel',
        filePrefix: widget.docId ?? _nameCtrl.text.trim(),
        quality: 82,
        maxWidth: 1600,
        maxHeight: 900,
        maxFileSizeBytes: 1200 * 1024,
        uploadMessage: 'Compressing and uploading carousel image...',
      );
      if (result == null || !mounted) return;

      setState(() {
        _offerCarousel.add(result.downloadUrl);
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Offer image added successfully.'),
          backgroundColor: Colors.green));
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Failed to upload image. Please try again.'));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
        });
      }
    }
  }

  Future<void> deleteImageFromStorage(String imageUrl) async {
    if (_deletingCarouselUrls.contains(imageUrl)) return;
    if (mounted) {
      setState(() {
        _deletingCarouselUrls.add(imageUrl);
      });
    }

    var storageDeleted = false;
    try {
      final storageRef = FirebaseStorage.instance.refFromURL(imageUrl);
      await storageRef.delete();
      storageDeleted = true;
    } on FirebaseException catch (e) {
      if (_isIgnorableStorageDeleteError(e)) {
        storageDeleted = true;
        debugPrint('Carousel image already unavailable, removing URL: $e');
      } else {
        debugPrint('Carousel image storage delete failed: $e');
      }
    } catch (e) {
      debugPrint('Carousel image delete skipped: $e');
    } finally {
      if (mounted) {
        setState(() {
          _offerCarousel.remove(imageUrl);
          _deletingCarouselUrls.remove(imageUrl);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(storageDeleted
                ? 'Image removed from carousel.'
                : 'Image removed from carousel. Storage cleanup was skipped.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    }
  }

  bool _isIgnorableStorageDeleteError(FirebaseException e) {
    final code = e.code.toLowerCase();
    final message = (e.message ?? '').toLowerCase();
    return code == 'object-not-found' ||
        code == 'not-found' ||
        message.contains('404') ||
        message.contains('does not exist');
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.docId != null;
    final colors = context.appColors;
    final mediaQuery = MediaQuery.of(context);
    final maxHeight = (mediaQuery.size.height * 0.88).clamp(420.0, 960.0);

    return Dialog(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.border),
      ),
      child: Container(
        padding: const EdgeInsets.all(24),
        constraints: BoxConstraints(maxWidth: 680, maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  isEdit ? 'Edit Branch' : 'Add New Branch',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, color: colors.textMuted),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            Divider(color: colors.border),
            const SizedBox(height: 10),
            Expanded(
              child: SingleChildScrollView(
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Basic Information Card
                      Card(
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15)),
                        child: Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Basic Information',
                                  style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF8AB4F8))),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _nameCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Branch Name *',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.business_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                validator: (v) => v?.isEmpty ?? true
                                    ? 'Branch name is required'
                                    : null,
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _brandCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Brand *',
                                  hintText: 'e.g., Zayka, Qore, etc.',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.branding_watermark_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                validator: (v) => v?.isEmpty ?? true
                                    ? 'Brand is required'
                                    : null,
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _emailCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Email *',
                                  helperText:
                                      'Used for branch notifications & contact',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(Icons.email_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                keyboardType: TextInputType.emailAddress,
                                validator: (v) {
                                  if (v == null || v.trim().isEmpty) {
                                    return 'Branch email is required';
                                  }
                                  final emailRegex =
                                      RegExp(r'^[\w.\-]+@[\w.\-]+\.\w{2,}$');
                                  if (!emailRegex.hasMatch(v.trim())) {
                                    return 'Enter a valid email address';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _phoneCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Phone',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(Icons.phone_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                keyboardType: TextInputType.phone,
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _websiteCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Website / QR Ordering Link',
                                  hintText: 'https://yourbrand.com/order',
                                  helperText:
                                      'Encoded into printed invoice QR codes so customers can scan & reorder',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.language_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                keyboardType: TextInputType.url,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      // Business Details Card
                      Card(
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15)),
                        child: Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Business Details',
                                  style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF8AB4F8))),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _estimatedTimeCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Estimated Time (minutes)',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(Icons.timer_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _deliveryFeeCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Delivery Fee',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(Icons.attach_money,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                keyboardType: TextInputType.number,
                              ),
                              const SizedBox(height: 16),
                              // NEW: Free Delivery Range Field
                              TextFormField(
                                controller: _freeDeliveryRangeCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Free Delivery Range (km)',
                                  hintText: 'e.g., 10',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.local_shipping_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                keyboardType: TextInputType.number,
                                validator: (value) {
                                  if (value != null && value.isNotEmpty) {
                                    final numValue = double.tryParse(value);
                                    if (numValue == null || numValue < 0) {
                                      return 'Please enter a valid positive number';
                                    }
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 16),
                              // NEW: No Delivery Range Field
                              TextFormField(
                                controller: _noDeliveryRangeCtrl,
                                decoration: InputDecoration(
                                  labelText: 'No Delivery Range (km)',
                                  hintText: 'e.g., 15',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.do_not_disturb_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                keyboardType: TextInputType.number,
                                validator: (value) {
                                  if (value != null && value.isNotEmpty) {
                                    final numValue = double.tryParse(value);
                                    if (numValue == null || numValue < 0) {
                                      return 'Please enter a valid positive number';
                                    }
                                    // Validate that noDeliveryRange is greater than freeDeliveryRange
                                    final freeRange = double.tryParse(
                                            _freeDeliveryRangeCtrl.text) ??
                                        0;
                                    if (numValue <= freeRange) {
                                      return 'No delivery range must be greater than free delivery range';
                                    }
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _logoUrlCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Logo URL',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(Icons.image_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      // Address Card with Map
                      Card(
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15)),
                        child: Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Address Information',
                                  style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF8AB4F8))),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _cityCtrl,
                                decoration: InputDecoration(
                                  labelText: 'City (English)',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.location_city_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller:
                                    _cityArCtrl, // <-- ADDED ARABIC CITY FIELD
                                textDirection: TextDirection.rtl,
                                textAlign: TextAlign.right,
                                decoration: InputDecoration(
                                  labelText: 'City (Arabic)',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.location_city_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _streetCtrl,
                                decoration: InputDecoration(
                                  labelText: 'Street (English)',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.location_on_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller:
                                    _streetArCtrl, // <-- ADDED ARABIC STREET FIELD
                                textDirection: TextDirection.rtl,
                                textAlign: TextAlign.right,
                                decoration: InputDecoration(
                                  labelText: 'Street (Arabic)',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.location_on_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                              ),
                              const SizedBox(height: 16),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Location on Map',
                                      style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                          color: const Color(0xFF8AB4F8))),
                                  const SizedBox(height: 8),
                                  TextFormField(
                                    controller: searchController,
                                    decoration: InputDecoration(
                                      labelText: 'Search for a location',
                                      prefixIcon: const Icon(Icons.search,
                                          color: Color(0xFF8AB4F8)),
                                      border: OutlineInputBorder(
                                          borderRadius:
                                              BorderRadius.circular(12.0)),
                                    ),
                                    onFieldSubmitted: (value) {
                                      forwardGeocode(value);
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                  SizedBox(
                                    height: 250,
                                    child: isMapLoading
                                        ? Center(
                                            child: CircularProgressIndicator(
                                                color: const Color(0xFF8AB4F8)))
                                        : ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(12.0),
                                            child: FlutterMap(
                                              mapController: mapController,
                                              options: MapOptions(
                                                center: initialCenter ??
                                                    LatLng(0, 0),
                                                zoom: 15.0,
                                                onTap: (tapPosition, point) {
                                                  setState(() {
                                                    selectedGeoPoint = GeoPoint(
                                                        point.latitude,
                                                        point.longitude);
                                                    _latCtrl.text = point
                                                        .latitude
                                                        .toString();
                                                    _lngCtrl.text = point
                                                        .longitude
                                                        .toString();

                                                    // Clear Arabic fields on map interaction, as reverse geocoding only provides English.
                                                    _cityArCtrl.clear();
                                                    _streetArCtrl.clear();
                                                  });
                                                  reverseGeocode(point);
                                                },
                                              ),
                                              children: [
                                                TileLayer(
                                                  urlTemplate:
                                                      'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                                                  userAgentPackageName:
                                                      'com.example.mdd',
                                                  tileProvider: NetworkTileProvider(),
                                                  errorTileCallback: (tile, error, stackTrace) {
                                                    // Silently catch exceptions to prevent UI crashes
                                                  },
                                                ),
                                                if (selectedGeoPoint != null)
                                                  MarkerLayer(
                                                    markers: [
                                                      Marker(
                                                        point: LatLng(
                                                            selectedGeoPoint!
                                                                .latitude,
                                                            selectedGeoPoint!
                                                                .longitude),
                                                        width: 80,
                                                        height: 80,
                                                        child: const Icon(
                                                            Icons.location_pin,
                                                            color: Colors.red,
                                                            size:
                                                                40), // Use 'child' instead of 'builder'
                                                      ),
                                                    ],
                                                  ),
                                              ],
                                            ),
                                          ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                      'Tap on the map to select the exact location.',
                                      style: TextStyle(
                                          color: Colors.grey.shade600,
                                          fontSize: 12)),
                                  const SizedBox(height: 16),
                                  // Row(
                                  //   children: [
                                  //     Expanded(
                                  //       child: TextFormField(
                                  //         controller: _latCtrl,
                                  //         readOnly: true,
                                  //         decoration: InputDecoration(
                                  //           labelText: 'Latitude',
                                  //           border: OutlineInputBorder(borderRadius: BorderRadius.circular(12.0)),
                                  //           prefixIcon: const Icon(Icons.my_location_outlined, color: const Color(0xFF8AB4F8)),
                                  //         ),
                                  //       ),
                                  //     ),
                                  //     const SizedBox(width: 8),
                                  //     Expanded(
                                  //       child: TextFormField(
                                  //         controller: _lngCtrl,
                                  //         readOnly: true,
                                  //         decoration: InputDecoration(
                                  //           labelText: 'Longitude',
                                  //           border: OutlineInputBorder(borderRadius: BorderRadius.circular(12.0)),
                                  //           prefixIcon: const Icon(Icons.place_outlined, color: const Color(0xFF8AB4F8)),
                                  //         ),
                                  //       ),
                                  //     ),
                                  //   ],
                                  // ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      // Offers Card
                      Card(
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15)),
                        child: Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('Offer Carousel',
                                      style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF8AB4F8))),
                                  _isUploading
                                      ? const SizedBox(
                                          width: 24,
                                          height: 24,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 3,
                                              color: Color(0xFF8AB4F8)))
                                      : IconButton(
                                          icon: const Icon(Icons
                                              .add_photo_alternate_outlined),
                                          color: const Color(0xFF8AB4F8),
                                          onPressed: pickAndUploadImage,
                                          tooltip: 'Add Offer Image',
                                        ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              if (_offerCarousel.isEmpty)
                                const Center(
                                  child: Padding(
                                    padding: EdgeInsets.all(16.0),
                                    child: Text('No offers added yet.',
                                        style: TextStyle(color: Colors.grey)),
                                  ),
                                )
                              else
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: _offerCarousel.map((url) {
                                    final isDeleting =
                                        _deletingCarouselUrls.contains(url);
                                    return Chip(
                                      avatar: CircleAvatar(
                                        backgroundColor: Colors.grey.shade200,
                                        child: ClipOval(
                                          child: Image.network(
                                            url,
                                            width: 28,
                                            height: 28,
                                            fit: BoxFit.cover,
                                            errorBuilder:
                                                (context, error, stackTrace) =>
                                                    const Icon(
                                              Icons.broken_image_outlined,
                                              size: 16,
                                              color: Colors.grey,
                                            ),
                                          ),
                                        ),
                                      ),
                                      label: const Text('Image',
                                          overflow: TextOverflow.ellipsis),
                                      deleteIcon: isDeleting
                                          ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: Color(0xFF8AB4F8),
                                              ),
                                            )
                                          : const Icon(Icons.close, size: 18),
                                      onDeleted: () async {
                                        if (isDeleting) return;
                                        await deleteImageFromStorage(url);
                                      },
                                      backgroundColor: const Color(0xFF8AB4F8)
                                          .withOpacity(0.1),
                                      deleteIconColor: const Color(0xFF8AB4F8),
                                    );
                                  }).toList(),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      // Attendance & Geofencing Card
                      Card(
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15)),
                        child: Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Attendance & Geofencing',
                                  style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF8AB4F8))),
                              const SizedBox(height: 12),
                              DropdownButtonFormField<String>(
                                dropdownColor: colors.surface,
                                value: const {
                                  'No Restriction',
                                  'GPS Geofence',
                                  'GPS Geofence + Manager Override',
                                  'Manager Approval Only',
                                }.contains(_attendanceValidationMode)
                                    ? _attendanceValidationMode
                                    : 'No Restriction',
                                decoration: InputDecoration(
                                  labelText: 'Attendance Validation Mode',
                                  border: OutlineInputBorder(
                                      borderRadius:
                                          BorderRadius.circular(12.0)),
                                  prefixIcon: const Icon(
                                      Icons.policy_outlined,
                                      color: Color(0xFF8AB4F8)),
                                ),
                                items: const [
                                  DropdownMenuItem(
                                      value: 'No Restriction',
                                      child: Text('No Restriction')),
                                  DropdownMenuItem(
                                      value: 'GPS Geofence',
                                      child: Text('GPS Geofence (Strict)')),
                                  DropdownMenuItem(
                                      value: 'GPS Geofence + Manager Override',
                                      child: Text(
                                          'Geofence + Manager Override')),
                                  DropdownMenuItem(
                                      value: 'Manager Approval Only',
                                      child: Text('Manager Approval Only')),
                                ],
                                onChanged: (val) {
                                  if (val != null) {
                                    setState(() =>
                                        _attendanceValidationMode = val);
                                  }
                                },
                              ),
                              if (_attendanceValidationMode == 'GPS Geofence' ||
                                  _attendanceValidationMode ==
                                      'GPS Geofence + Manager Override') ...[
                                const SizedBox(height: 16),
                                TextFormField(
                                  controller: _geofenceRadiusCtrl,
                                  keyboardType: TextInputType.number,
                                  decoration: InputDecoration(
                                    labelText: 'Geofence Radius (meters)',
                                    border: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(12.0)),
                                    prefixIcon: const Icon(
                                        Icons.radar,
                                        color: Color(0xFF8AB4F8)),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                TextFormField(
                                  controller: _geofenceGraceBandCtrl,
                                  keyboardType: TextInputType.number,
                                  decoration: InputDecoration(
                                    labelText: 'Grace Band (meters)',
                                    border: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(12.0)),
                                    prefixIcon: const Icon(
                                        Icons.settings_overscan,
                                        color: Color(0xFF8AB4F8)),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                TextFormField(
                                  controller: _maxGpsAccuracyCtrl,
                                  keyboardType: TextInputType.number,
                                  decoration: InputDecoration(
                                    labelText: 'Max GPS Accuracy (meters) - Default: 50',
                                    border: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(12.0)),
                                    prefixIcon: const Icon(
                                        Icons.gps_fixed,
                                        color: Color(0xFF8AB4F8)),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      // Status Card
                      Card(
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(15)),
                        child: Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Branch Status',
                                  style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF8AB4F8))),
                              const SizedBox(height: 12),
                              SwitchListTile(
                                title: const Text('Is Open'),
                                subtitle: Text(_isOpen
                                    ? 'Branch is currently open'
                                    : 'Branch is currently closed'),
                                value: _isOpen,
                                onChanged: (value) =>
                                    setState(() => _isOpen = value),
                                activeColor: Colors.green,
                                inactiveTrackColor: Colors.red.withOpacity(0.5),
                                inactiveThumbColor: Colors.red,
                                secondary: Icon(
                                    _isOpen
                                        ? Icons.radio_button_checked
                                        : Icons.radio_button_off,
                                    color: _isOpen ? Colors.green : Colors.red),
                              ),
                              const Divider(height: 24),
                              SwitchListTile(
                                title: const Text('Central Kitchen'),
                                subtitle: Text(_isCentralKitchen
                                    ? 'This branch is a central kitchen (production & distribution hub)'
                                    : 'Regular branch'),
                                value: _isCentralKitchen,
                                onChanged: (value) =>
                                    setState(() => _isCentralKitchen = value),
                                activeColor:
                                    Theme.of(context).colorScheme.primary,
                                inactiveTrackColor:
                                    Colors.grey.withOpacity(0.3),
                                inactiveThumbColor: Colors.grey,
                                secondary: Icon(
                                    _isCentralKitchen
                                        ? Icons.factory
                                        : Icons.store,
                                    color: _isCentralKitchen
                                        ? const Color(0xFF8AB4F8)
                                        : Colors.grey),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            // Action Buttons
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _isLoading ? null : () => Navigator.pop(context),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 15),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      side: BorderSide(color: colors.border),
                    ),
                    child: Text(
                      'Cancel',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 15),
                Expanded(
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _saveBranch,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: colors.primary,
                      foregroundColor: colors.buttonText,
                      padding: const EdgeInsets.symmetric(vertical: 15),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            isEdit ? 'Update Branch' : 'Add Branch',
                            style: TextStyle(
                              color: colors.buttonText,
                              fontWeight: FontWeight.bold,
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
}

/// Stateful widget to handle branch status toggling with proper safety checks
class _BranchStatusSwitch extends StatefulWidget {
  final String branchId;
  final bool initialIsOpen;

  const _BranchStatusSwitch({
    required this.branchId,
    required this.initialIsOpen,
  });

  @override
  State<_BranchStatusSwitch> createState() => _BranchStatusSwitchState();
}

class _BranchStatusSwitchState extends State<_BranchStatusSwitch> {
  late bool _isOpen;
  bool _isToggling = false;

  @override
  void initState() {
    super.initState();
    _isOpen = widget.initialIsOpen;
  }

  @override
  void didUpdateWidget(covariant _BranchStatusSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialIsOpen != widget.initialIsOpen) {
      _isOpen = widget.initialIsOpen;
    }
  }

  Future<void> _onToggle(bool newValue) async {
    // Get schedule status using the centralized helper
    final scheduleStatus =
        await RestaurantStatusService.checkBranchScheduleStatus(
            widget.branchId);
    final isScheduleOpen = scheduleStatus['isScheduleOpen'] as bool;

    // CHECK: If trying to OPEN but schedule says CLOSED
    if (newValue == true && !isScheduleOpen) {
      if (!mounted) return;
      _showOutsideScheduleDialog();
      return;
    }

    // CHECK: If trying to CLOSE but schedule says OPEN
    if (newValue == false && isScheduleOpen) {
      if (!mounted) return;
      _showClosingDuringScheduleDialog(isScheduleOpen);
      return;
    }

    // Standard confirmation for other cases
    _showStandardConfirmation(newValue, isScheduleOpen);
  }

  void _showOutsideScheduleDialog() {
    final colors = context.appColors;
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.border),
        ),
        title: Row(
          children: [
            const Icon(Icons.schedule, color: Colors.orange),
            const SizedBox(width: 10),
            Text('Outside Schedule',
                style: TextStyle(color: colors.textPrimary)),
          ],
        ),
        content: Text(
          'The branch is closed according to the current schedule. Opening now will create a manual override until the next scheduled transition.',
          style: TextStyle(color: colors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text('Cancel', style: TextStyle(color: colors.textMuted)),
          ),
          TextButton.icon(
            onPressed: () {
              Navigator.pop(dialogContext);
              Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (context) => const RestaurantTimingScreen()),
              );
            },
            icon: Icon(Icons.edit_calendar, size: 16, color: colors.primary),
            label:
                Text('Update Timings', style: TextStyle(color: colors.primary)),
          ),
          ElevatedButton.icon(
            onPressed: () async {
              Navigator.pop(dialogContext);
              await _executeToggle(true, false);
            },
            icon: const Icon(Icons.storefront, size: 16),
            label: const Text('Open Now'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  void _showClosingDuringScheduleDialog(bool isScheduleOpen) {
    final colors = context.appColors;
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.border),
        ),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.orange),
            const SizedBox(width: 10),
            Text('Schedule is Active',
                style: TextStyle(color: colors.textPrimary)),
          ],
        ),
        content: Text(
          'The branch is currently scheduled to be OPEN.\n\nClosing it now will manually override the schedule. Are you sure?',
          style: TextStyle(color: colors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text('Cancel', style: TextStyle(color: colors.textMuted)),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              await _executeToggle(false, isScheduleOpen);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Yes, Close'),
          ),
        ],
      ),
    );
  }

  void _showStandardConfirmation(bool newValue, bool isScheduleOpen) {
    final colors = context.appColors;
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.border),
        ),
        title: Row(
          children: [
            Icon(
              newValue ? Icons.storefront : Icons.storefront_outlined,
              color: newValue ? Colors.green : Colors.red,
            ),
            const SizedBox(width: 12),
            Text(
              newValue ? 'Open Branch?' : 'Close Branch?',
              style: TextStyle(
                color: newValue ? Colors.green : Colors.red,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Text(
          newValue
              ? 'The branch will be set to OPEN.'
              : 'The branch will be CLOSED immediately.',
          style: TextStyle(color: colors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text('Cancel', style: TextStyle(color: colors.textMuted)),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              await _executeToggle(newValue, isScheduleOpen);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: newValue ? Colors.green : Colors.red,
              foregroundColor: Colors.white,
            ),
            child: Text(
              newValue ? 'Open Branch' : 'Close Branch',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _executeToggle(bool newValue, bool isScheduleOpen) async {
    setState(() => _isToggling = true);

    try {
      await RestaurantStatusService.setBranchOpenStatus(
        branchId: widget.branchId,
        isOpen: newValue,
      );

      setState(() => _isOpen = newValue);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text('Branch ${newValue ? "opened" : "closed"} successfully!'),
            backgroundColor: newValue ? Colors.green : Colors.orange,
          ),
        );
      }
    } catch (e) {
      debugPrint('Error toggling branch status: $e');
      if (mounted) {
        showAppErrorDialog(
          context,
          Exception(RestaurantStatusService.displayError(e)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isToggling = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isToggling) {
      return const SizedBox(
        width: 48,
        height: 24,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }

    return Transform.scale(
      scale: 0.8,
      child: Switch(
        value: _isOpen,
        onChanged: _onToggle,
        activeColor: Colors.green,
        inactiveThumbColor: Colors.red,
        inactiveTrackColor: Colors.red.withOpacity(0.5),
      ),
    );
  }
}

class _BranchCardLarge extends StatelessWidget {
  final QueryDocumentSnapshot doc;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _BranchCardLarge({
    required this.doc,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final data = _safeDocData(doc.data());
    final name = data['name']?.toString() ?? 'Unnamed Branch';
    final address = data['address'] as Map? ?? {};
    final city = address['city']?.toString() ?? '';
    final isOpen = data['isOpen'] ?? false;
    final logoUrl = data['logoUrl']?.toString() ?? '';
    final estimatedTime = (data['estimatedTime'] ?? '').toString();
    final deliveryFee = _safeDouble(data['deliveryFee']);
    final tables = data['Tables'] as Map? ?? {};

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withOpacity(0.4)
                : Colors.black.withOpacity(0.06),
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header with Logo and Status overlay
          Stack(
            children: [
              Container(
                height: 140,
                decoration: BoxDecoration(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                  color: const Color(0xFF8AB4F8).withOpacity(0.05),
                  image: logoUrl.isNotEmpty
                      ? DecorationImage(
                          image: NetworkImage(logoUrl),
                          fit: BoxFit.cover,
                        )
                      : null,
                ),
                child: logoUrl.isEmpty
                    ? Center(
                        child: Icon(
                          Icons.business_rounded,
                          color: const Color(0xFF8AB4F8).withOpacity(0.3),
                          size: 64,
                        ),
                      )
                    : null,
              ),
              // Gradient Overlay
              Positioned.fill(
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(20)),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withOpacity(0.0),
                        Colors.black.withOpacity(0.4),
                      ],
                    ),
                  ),
                ),
              ),
              // Status Badge
              Positioned(
                top: 12,
                right: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: isOpen ? Colors.green : Colors.red,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.2),
                        blurRadius: 4,
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isOpen
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: Colors.white,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isOpen ? 'OPEN' : 'CLOSED',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),

          // Content
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            height: 1.2,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      _BranchStatusSwitch(
                        branchId: doc.id,
                        initialIsOpen: isOpen,
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  if (city.isNotEmpty)
                    Row(
                      children: [
                        Icon(Icons.location_on,
                            size: 14, color: Colors.grey[600]),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            city,
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey[600],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),

                  const Spacer(),

                  // Stats Row
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildMiniStat(Icons.timer_outlined, '$estimatedTime m',
                          Colors.blue),
                      _buildMiniStat(Icons.delivery_dining,
                          'QAR ${deliveryFee.toInt()}', Colors.orange),
                      _buildMiniStat(Icons.table_restaurant, '${tables.length}',
                          Colors.purple),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // Actions Footer
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: Colors.grey[100]!)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _BranchCard(
                            doc: doc, onEdit: onEdit, onDelete: onDelete)
                        ._showBranchDetails(context),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF8AB4F8),
                      visualDensity: VisualDensity.compact,
                      side: BorderSide(
                          color: const Color(0xFF8AB4F8).withOpacity(0.3)),
                    ),
                    child: const Text('View'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    onPressed: onEdit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF8AB4F8),
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('Edit'),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: onDelete,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.delete_outline,
                        size: 20, color: Colors.red),
                  ),
                )
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniStat(IconData icon, String text, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Colors.grey[800],
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// BRANCH CREATION PROGRESS DIALOG
// Shows live progress while BranchService creates the branch and inherits
// all global data (ingredients, menu items, recipes).
// ═══════════════════════════════════════════════════════════════════════════
class _BranchCreationProgressDialog extends StatefulWidget {
  final String branchName;
  final Map<String, dynamic> branchData;

  const _BranchCreationProgressDialog({
    required this.branchName,
    required this.branchData,
  });

  @override
  State<_BranchCreationProgressDialog> createState() =>
      _BranchCreationProgressDialogState();
}

class _BranchCreationProgressDialogState
    extends State<_BranchCreationProgressDialog> {
  String _phase = 'Creating branch…';
  int _done = 0;
  int _total = 0;
  bool _finished = false;
  bool _hasErrors = false;
  String _summary = '';
  final _branchService = BranchService();

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    try {
      final newBranchId = await _branchService.createBranch(
        widget.branchData,
        onProgress: (phase, done, total) {
          if (mounted) {
            setState(() {
              _phase = phase;
              _done = done;
              _total = total;
            });
          }
        },
      );

      // Re-fetch result summary from the last run (we don't expose it from createBranch directly)
      if (mounted) {
        setState(() {
          _finished = true;
          _summary = 'Branch "${widget.branchName}" created successfully!\n'
              'Branch ID: $newBranchId';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _finished = true;
          _hasErrors = true;
          _summary = 'Branch creation failed:\n$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;

    return PopScope(
      canPop: _finished,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
        contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
        title: Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: primary.withOpacity(0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.business_outlined, color: primary, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _finished
                  ? (_hasErrors ? 'Partial Success' : 'Branch Created!')
                  : 'Creating Branch…',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
            ),
          ),
        ]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!_finished) ...[
              const SizedBox(height: 8),
              Text(_phase,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).textTheme.bodyLarge?.color)),
              const SizedBox(height: 12),
              if (_total > 0) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: _total > 0 ? _done / _total : null,
                    minHeight: 8,
                    backgroundColor: primary.withOpacity(0.1),
                    color: primary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '$_done / $_total',
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).textTheme.bodySmall?.color),
                ),
              ] else
                LinearProgressIndicator(
                  minHeight: 8,
                  backgroundColor: primary.withOpacity(0.1),
                  color: primary,
                ),
            ] else ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _hasErrors
                      ? Colors.orange.withOpacity(0.08)
                      : Colors.green.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _hasErrors
                        ? Colors.orange.withOpacity(0.3)
                        : Colors.green.withOpacity(0.3),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _hasErrors
                          ? Icons.warning_amber_rounded
                          : Icons.check_circle,
                      color: _hasErrors ? Colors.orange : Colors.green,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _summary,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          color: Theme.of(context).textTheme.bodyMedium?.color,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: _finished
            ? [
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  child: const Text('Done',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ]
            : null,
      ),
    );
  }
}
