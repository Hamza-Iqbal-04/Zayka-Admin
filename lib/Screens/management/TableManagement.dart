import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../../main.dart'; // UserScopeService
import '../../Widgets/BranchFilterService.dart';
import '../../utils/responsive_helper.dart';
import 'TableDialogHelper.dart';

class TableManagementScreen extends StatefulWidget {
  static final globalKey = GlobalKey<_TableManagementScreenState>();
  const TableManagementScreen({super.key});

  @override
  State<TableManagementScreen> createState() => _TableManagementScreenState();
}

class _TableManagementScreenState extends State<TableManagementScreen> {
  String _searchQuery = '';

  void updateSearchQuery(String query) {
    setState(() {
      _searchQuery = query.toLowerCase().trim();
    });
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: (ResponsiveHelper.isTablet(context) ||
              ResponsiveHelper.isDesktop(context))
          ? null
          : AppBar(
              elevation: 0,
              backgroundColor: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
              centerTitle: true,
              title: Text(
                'Table Management',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).textTheme.bodyLarge?.color,
                  fontSize: 24,
                ),
              ),
            ),
      // Constrain the entire body width for ultra-wide desktop monitors
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1200),
          child: Column(
            children: [
              if (!ResponsiveHelper.isDesktop(context))
                _buildMasterFilterCard(context, userScope, branchFilter),
              const SizedBox(height: 12),

              // Enhanced Branch List
              Expanded(
                child: _buildBranchList(context, userScope, branchFilter),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMasterFilterCard(BuildContext context,
      UserScopeService userScope, BranchFilterService branchFilter) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.fromLTRB(20, 24, 20, 0),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          // Search Bar
          Expanded(
            child: Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.search_rounded,
                      color: Theme.of(context).hintColor, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      onChanged: (v) =>
                          setState(() => _searchQuery = v.toLowerCase().trim()),
                      decoration: InputDecoration(
                        hintText: 'Search branches for table layout...',
                        hintStyle: TextStyle(
                            color: Theme.of(context).hintColor, fontSize: 14),
                        border: InputBorder.none,
                        isDense: true,
                      ),
                    ),
                  ),
                  if (_searchQuery.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.clear, size: 18),
                      onPressed: () => setState(() => _searchQuery = ''),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBranchList(BuildContext context, UserScopeService userScope,
      BranchFilterService branchFilter) {
    Stream<QuerySnapshot> branchStream;

    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);

    if (filterBranchIds.isNotEmpty) {
      branchStream = FirebaseFirestore.instance
          .collection('Branch')
          .where(FieldPath.documentId,
              whereIn: filterBranchIds.take(10).toList())
          .snapshots();
    } else {
      branchStream =
          FirebaseFirestore.instance.collection('Branch').snapshots();
    }

    return StreamBuilder<QuerySnapshot>(
      stream: branchStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(
            child: CircularProgressIndicator(
              valueColor:
                  AlwaysStoppedAnimation(Theme.of(context).colorScheme.primary),
            ),
          );
        }

        if (snapshot.hasError) {
          return Center(child: Text('Error: ${snapshot.error}'));
        }

        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return _buildEmptyState('No branches found.',
              'Add a branch to get started.', Icons.business_outlined);
        }

        final allBranches = snapshot.data!.docs;

        // Apply client-side search filtering
        final branches = _searchQuery.isEmpty
            ? allBranches
            : allBranches.where((doc) {
                final branchData = doc.data() as Map<String, dynamic>;
                final name =
                    (branchData['name'] ?? '').toString().toLowerCase();
                final branchId = doc.id.toLowerCase();
                return name.contains(_searchQuery) ||
                    branchId.contains(_searchQuery);
              }).toList();

        if (branches.isEmpty && _searchQuery.isNotEmpty) {
          return _buildEmptyState('No matches found',
              'Try a different search term.', Icons.search_off_rounded);
        }

        return ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          itemCount: branches.length,
          itemBuilder: (context, index) {
            final branchDoc = branches[index];
            final branchData = branchDoc.data() as Map<String, dynamic>;
            final name = branchData['name'] ?? 'Unnamed Branch';
            final Map<String, dynamic> tables = Map<String, dynamic>.from(
                branchData['Tables'] as Map<String, dynamic>? ?? {});

            return _BranchTableCard(
              branchId: branchDoc.id,
              branchName: name,
              tables: tables,
            );
          },
        );
      },
    );
  }

  Widget _buildEmptyState(String title, String subtitle, IconData icon) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 64, color: Colors.grey[400]),
          const SizedBox(height: 16),
          Text(
            title,
            style: TextStyle(
                color: Theme.of(context)
                    .textTheme
                    .bodyLarge
                    ?.color
                    ?.withOpacity(0.7),
                fontSize: 18,
                fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: TextStyle(color: Colors.grey[500], fontSize: 14),
          ),
        ],
      ),
    );
  }
}

class _BranchTableCard extends StatelessWidget {
  final String branchId;
  final String branchName;
  final Map<String, dynamic> tables;

  const _BranchTableCard({
    required this.branchId,
    required this.branchName,
    required this.tables,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          childrenPadding:
              const EdgeInsets.only(left: 20, right: 20, bottom: 20),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.business_rounded,
                    color: Theme.of(context).colorScheme.primary, size: 26),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      branchName,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 18,
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(Icons.table_restaurant_rounded,
                            size: 16, color: Colors.grey[600]),
                        const SizedBox(width: 4),
                        Text(
                          '${tables.length} tables',
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          initiallyExpanded: tables.isNotEmpty,
          trailing: ElevatedButton.icon(
            icon: const Icon(Icons.add_rounded, size: 20),
            label: const Text("Add Table"),
            onPressed: () => TableDialogHelper.showTableDialog(context,
                branchId: branchId, existingTableData: const {}, isEdit: false),
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
          children: tables.isEmpty
              ? [
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 30),
                    child: Column(
                      children: [
                        Icon(Icons.table_restaurant_outlined,
                            size: 48, color: Colors.grey[300]),
                        const SizedBox(height: 12),
                        Text(
                          'No tables in this branch',
                          style: TextStyle(
                              color: Colors.grey[600],
                              fontSize: 16,
                              fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
                ]
              : [
                  // Responsive adaptiveness - Use Grid exclusively for Tablet/Desktop
                  if (ResponsiveHelper.isTablet(context) ||
                      ResponsiveHelper.isDesktop(context))
                    GridView.builder(
                      physics: const NeverScrollableScrollPhysics(),
                      shrinkWrap: true,
                      // Fluid column widths adapting beautifully to any screen width
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 360,
                        mainAxisExtent:
                            145, // Fix: Increased to 145 to provide ample vertical space for metadata and actions
                        crossAxisSpacing: 16,
                        mainAxisSpacing: 16,
                      ),
                      itemCount: tables.length,
                      itemBuilder: (context, index) {
                        final entry = tables.entries.elementAt(index);
                        return _TableCardLarge(
                          branchId: branchId,
                          tableId: entry.key,
                          tableData: Map<String, dynamic>.from(entry.value),
                          allTables: tables,
                        );
                      },
                    )
                  else
                    // Mobile Fallback List
                    ...tables.entries.map((entry) {
                      return _TableListItem(
                        branchId: branchId,
                        tableId: entry.key,
                        tableData: Map<String, dynamic>.from(entry.value),
                        allTables: tables,
                      );
                    }),
                ],
        ),
      ),
    );
  }
}

// ── Shared Helper Functions for Dialogs & Deletions ─────────────────

// Removed _showStandardTableDialog and sub-helpers since they are now in TableDialogHelper.dart

Future<void> _confirmDeleteTable(BuildContext context, String branchId,
    String tableId, Map<String, dynamic> allTables) async {
  final confirm = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          const Icon(Icons.warning_rounded, color: Colors.red, size: 28),
          const SizedBox(width: 12),
          const Text('Confirm Delete',
              style: TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
      content: const Text(
          'Are you sure you want to delete this table? This action cannot be undone.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text('Cancel',
              style: TextStyle(
                  color: Colors.grey[600], fontWeight: FontWeight.w600)),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, true),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          ),
          child: const Text('Delete',
              style:
                  TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
        ),
      ],
    ),
  );

  if (confirm == true) {
    final updatedTables = Map<String, dynamic>.from(allTables);
    updatedTables.remove(tableId);
    await FirebaseFirestore.instance
        .collection('Branch')
        .doc(branchId)
        .update({'Tables': updatedTables});
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Table deleted successfully'),
            backgroundColor: Colors.green),
      );
    }
  }
}

// Removed redundant _buildDialogField Helper

// ── Mobile Table List Item ──────────────────────────────────────────────

class _TableListItem extends StatelessWidget {
  final String branchId;
  final String tableId;
  final Map<String, dynamic> tableData;
  final Map<String, dynamic> allTables;

  const _TableListItem(
      {required this.branchId,
      required this.tableId,
      required this.tableData,
      required this.allTables});

  @override
  Widget build(BuildContext context) {
    final name = tableData['name']?.toString() ?? 'Table $tableId';
    final seats = tableData['seats'] ?? 0;
    final status = (tableData['status'] ?? 'available').toString();
    final shape = (tableData['shape'] ?? 'rectangle').toString();

    // Updated signature with shape support
    final visual = _getTableVisualProperties(status, shape);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withOpacity(0.02)
            : Colors.grey[50],
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).dividerColor, width: 1),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: visual.bgColor,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: visual.color.withValues(alpha: 0.2)),
              ),
              child: Icon(visual.icon, color: visual.color, size: 24),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(name,
                      style: GoogleFonts.outfit(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: Theme.of(context).textTheme.bodyLarge?.color),
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.people_outline_rounded,
                              size: 16, color: Colors.grey[600]),
                          const SizedBox(width: 4),
                          Text('$seats seats',
                              style: GoogleFonts.inter(
                                  color: Colors.grey[600],
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500)),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: visual.color.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(status.toUpperCase(),
                            style: GoogleFonts.inter(
                                color: visual.color,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit_rounded,
                      color: Colors.blue, size: 20),
                  onPressed: () => TableDialogHelper.showTableDialog(context,
                      branchId: branchId,
                      existingTableData: tableData,
                      isEdit: true,
                      existingTableId: tableId),
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(8),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_rounded,
                      color: Colors.red, size: 20),
                  onPressed: () => _confirmDeleteTable(
                      context, branchId, tableId, allTables),
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(8),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Desktop / Tablet Grid Card (Premium Redesign) ────────────────────────

class _TableCardLarge extends StatelessWidget {
  final String branchId;
  final String tableId;
  final Map<String, dynamic> tableData;
  final Map<String, dynamic> allTables;

  const _TableCardLarge(
      {required this.branchId,
      required this.tableId,
      required this.tableData,
      required this.allTables});

  @override
  Widget build(BuildContext context) {
    final name = tableData['name']?.toString() ?? 'Table $tableId';
    final seats = tableData['seats'] ?? 0;
    final status = (tableData['status'] ?? 'available').toString();
    final shape = (tableData['shape'] ?? 'rectangle').toString().toLowerCase();
    final zone = (tableData['zone'] ?? tableData['floor'] ?? '').toString();

    final visual = _getTableVisualProperties(status, shape);
    final isRound = shape == 'circle' || shape == 'round';

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF3C4043) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Theme.of(context).dividerColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              // Dashboard-style visually accurate shape representation
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: visual.bgColor,
                  shape: isRound ? BoxShape.circle : BoxShape.rectangle,
                  borderRadius: isRound ? null : BorderRadius.circular(16),
                  border: Border.all(
                      color: visual.color.withValues(alpha: 0.3), width: 2),
                ),
                child: Center(
                  child: Icon(visual.icon, color: visual.color, size: 30),
                ),
              ),
              const SizedBox(width: 16),

              // Main Info Stacked
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      name,
                      style: GoogleFonts.outfit(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Theme.of(context).textTheme.bodyLarge?.color),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (zone.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(Icons.location_on_outlined,
                              size: 12, color: Colors.grey[500]),
                          const SizedBox(width: 4),
                          Text(
                            zone,
                            style: GoogleFonts.inter(
                                fontSize: 12,
                                color: Colors.grey[500],
                                fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ],
                    const Spacer(),
                    Row(
                      children: [
                        Icon(Icons.people_outline_rounded,
                            size: 14, color: Colors.grey[600]),
                        const SizedBox(width: 4),
                        Text(
                          '$seats Seats',
                          style: GoogleFonts.inter(
                              fontSize: 12,
                              color: Colors.grey[700],
                              fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: visual.color.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            status.toUpperCase(),
                            style: GoogleFonts.inter(
                                color: visual.color,
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              // Actions
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.edit_document,
                        color: Colors.blue, size: 20),
                    onPressed: () => TableDialogHelper.showTableDialog(context,
                        branchId: branchId,
                        existingTableData: tableData,
                        isEdit: true,
                        existingTableId: tableId),
                    tooltip: 'Edit Configuration',
                    constraints: const BoxConstraints(),
                    padding: const EdgeInsets.all(8),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded,
                        color: Colors.red, size: 22),
                    onPressed: () => _confirmDeleteTable(
                        context, branchId, tableId, allTables),
                    tooltip: 'Remove Table',
                    constraints: const BoxConstraints(),
                    padding: const EdgeInsets.all(8),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Simple Helper Class ──────────────────────────────────────────

class _TableVisual {
  final Color color;
  final Color bgColor;
  final IconData icon;
  _TableVisual(this.color, this.bgColor, this.icon);
}

_TableVisual _getTableVisualProperties(String status, String shape) {
  final s = status.toLowerCase();
  final sh = shape.toLowerCase();

  IconData shapeIcon;
  if (sh == 'corner_sofa' || sh == 'corner_booth') {
    shapeIcon = Icons.weekend_rounded;
  } else if (sh == 'booth' || sh == 'sofa') {
    shapeIcon = Icons.event_seat_outlined;
  } else if (sh == 'bar_stool' || sh == 'stool') {
    shapeIcon = Icons.chair_alt_rounded;
  } else if (sh == 'circle' || sh == 'round') {
    shapeIcon = Icons.circle_outlined;
  } else if (sh == 'square') {
    shapeIcon = Icons.crop_square_rounded;
  } else if (sh == 'oval') {
    shapeIcon = Icons.vignette_outlined;
  } else {
    shapeIcon = Icons.table_restaurant_rounded;
  }

  switch (s) {
    case 'available':
      return _TableVisual(
          Colors.green, Colors.green.withOpacity(0.1), shapeIcon);
    case 'occupied':
      return _TableVisual(
          Colors.orange, Colors.orange.withOpacity(0.1), shapeIcon);
    case 'reserved':
      return _TableVisual(
          Colors.blue, Colors.blue.withOpacity(0.1), Icons.bookmark_rounded);
    case 'dirty':
      return _TableVisual(Colors.brown, Colors.brown.withOpacity(0.1),
          Icons.cleaning_services_rounded);
    default:
      return _TableVisual(Colors.grey, Colors.grey.withOpacity(0.1), shapeIcon);
  }
}
