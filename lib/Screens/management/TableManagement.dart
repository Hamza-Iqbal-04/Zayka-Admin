import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';

import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../main.dart'; // UserScopeService
import '../../Widgets/BranchFilterService.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../services/pos/pos_service.dart';
import '../../utils/responsive_helper.dart';
import '../pos/force_clear_pin_dialog.dart';
import 'TableDialogHelper.dart';
import 'table_data_utils.dart';

class TableManagementScreen extends StatefulWidget {
  static final globalKey = GlobalKey<_TableManagementScreenState>();
  const TableManagementScreen({super.key});

  @override
  State<TableManagementScreen> createState() => _TableManagementScreenState();
}

class _TableManagementScreenState extends State<TableManagementScreen> {
  String _searchQuery = '';
  String?
      _selectedViewBranchId; // ✅ Tracks the active branch in Master-Detail view

  // ✅ Stable stream references to prevent UI reloading on state changes
  Stream<List<QueryDocumentSnapshot<Map<String, dynamic>>>>? _branchStream;
  List<String>? _lastFilterBranchIds;

  void updateSearchQuery(String query) {
    setState(() {
      _searchQuery = query.toLowerCase().trim();
    });
  }

  Future<void> _showForceClearPinSetup({
    required String branchId,
    required String branchName,
  }) async {
    final userScope = context.read<UserScopeService>();
    if (!PosService.canManageForceClearPin(userScope)) {
      showAppErrorDialog(
        context,
        Exception('Only managers and admins can set the Force Clear PIN.'),
      );
      return;
    }

    final pin = await showSetForceClearPinDialog(
      context,
      branchName: branchName,
    );
    if (pin == null || !mounted) return;

    try {
      await context.read<PosService>().setForceClearPin(
            branchId: branchId,
            pin: pin,
            userScope: userScope,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Force Clear PIN saved for $branchName.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        Exception(PosService.displayTableActionError(e)),
      );
    }
  }

  void _updateBranchStream(
      List<String> filterBranchIds, bool canSeeAllBranches) {
    final normalized = BranchQuerySnapshotHelper.normalizeBranchIds(
      filterBranchIds,
    );
    final bool branchIdsChanged = _lastFilterBranchIds == null ||
        _lastFilterBranchIds!.length != normalized.length ||
        !_lastFilterBranchIds!.every((id) => normalized.contains(id));

    if (branchIdsChanged) {
      if (normalized.isNotEmpty) {
        final streams = BranchQuerySnapshotHelper.chunks(normalized).map(
          (chunk) {
            return FirebaseFirestore.instance
                .collection('Branch')
                .where(FieldPath.documentId, whereIn: chunk)
                .snapshots()
                .map((snapshot) => snapshot.docs)
                .onErrorReturnWith((error, stackTrace) {
              debugPrint('Table branch stream failed: $error');
              return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
            });
          },
        ).toList();
        _branchStream = Rx.combineLatestList(streams).map((chunks) {
          final byId = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
          for (final docs in chunks) {
            for (final doc in docs) {
              byId[doc.id] = doc;
            }
          }
          final docs = byId.values.toList();
          docs.sort((a, b) {
            final nameA = (a.data()['name'] ?? a.id).toString();
            final nameB = (b.data()['name'] ?? b.id).toString();
            return nameA.compareTo(nameB);
          });
          return docs;
        });
      } else if (canSeeAllBranches) {
        _branchStream = FirebaseFirestore.instance
            .collection('Branch')
            .snapshots()
            .map((snapshot) => snapshot.docs)
            .onErrorReturnWith((error, stackTrace) {
          debugPrint('Table all-branch stream failed: $error');
          return <QueryDocumentSnapshot<Map<String, dynamic>>>[];
        });
      } else {
        _branchStream =
            Stream.value(<QueryDocumentSnapshot<Map<String, dynamic>>>[]);
      }
      _lastFilterBranchIds = List.from(normalized);
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final isLargeScreen = ResponsiveHelper.isDesktop(context) ||
        ResponsiveHelper.isTablet(context);

    // ✅ Premium Design Tokens (Google Dark Mode Palette)
    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final Color appText = isDark ? const Color(0xFFE8EAED) : Colors.black87;
    final Color appTextVariant = isDark ? const Color(0xFF9AA0A6) : Colors.grey;
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    // ✅ Initialize/Update stable stream before building UI
    final filterBranchIds =
        branchFilter.getFilterBranchIds(userScope.branchIds);
    _updateBranchStream(
      filterBranchIds,
      userScope.isSuperAdmin || userScope.isDevAdmin,
    );

    return Scaffold(
      backgroundColor:
          Colors.transparent, // ✅ Allows parent wrapper to show through
      appBar: isLargeScreen
          ? null
          : AppBar(
              elevation: 0,
              backgroundColor: isDark ? const Color(0xFF1A1A1A) : Colors.white,
              centerTitle: true,
              title: Text(
                'Table Management',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: appText,
                  fontSize: 20,
                ),
              ),
            ),
      body: Center(
        child: ConstrainedBox(
          constraints:
              const BoxConstraints(maxWidth: 1600), // Max width for ultra-wides
          child: Padding(
            padding: EdgeInsets.all(isLargeScreen ? 32.0 : 16.0),
            child: _buildMainContent(
                context,
                userScope,
                branchFilter,
                cardBg,
                innerBoxBg,
                glassBorder,
                premiumShadow,
                appText,
                appTextVariant,
                primaryColor,
                isLargeScreen),
          ),
        ),
      ),
    );
  }

  Widget _buildMainContent(
      BuildContext context,
      UserScopeService userScope,
      BranchFilterService branchFilter,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant,
      Color primaryColor,
      bool isLargeScreen) {
    return StreamBuilder<List<QueryDocumentSnapshot<Map<String, dynamic>>>>(
      stream:
          _branchStream, // ✅ Uses stable stream so tapping branches won't cause a reload
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Center(child: CircularProgressIndicator(color: primaryColor));
        }

        if (snapshot.hasError) {
          return LargeScreenErrorState(
            title: 'Tables could not load',
            message:
                'Refresh Tables. If table setup still does not load, contact an admin.',
            source: 'TableManagement.branches',
            error: snapshot.error,
            compact: true,
          );
        }

        final allBranches = snapshot.data ?? [];
        if (allBranches.isEmpty) {
          return _buildEmptyState(
              'No branches found.',
              'Add a branch to get started.',
              Icons.business_outlined,
              appText,
              appTextVariant);
        }

        // Apply client-side search filtering
        final branches = _searchQuery.isEmpty
            ? allBranches
            : allBranches.where((doc) {
                final branchData = doc.data();
                final name =
                    (branchData['name'] ?? '').toString().toLowerCase();
                final branchId = doc.id.toLowerCase();
                return name.contains(_searchQuery) ||
                    branchId.contains(_searchQuery);
              }).toList();

        if (branches.isEmpty && _searchQuery.isNotEmpty) {
          return Column(
            children: [
              if (!isLargeScreen)
                _buildMobileSearchBox(
                    innerBoxBg, glassBorder, appText, appTextVariant),
              Expanded(
                  child: _buildEmptyState(
                      'No matches found',
                      'Try a different search term.',
                      Icons.search_off_rounded,
                      appText,
                      appTextVariant)),
            ],
          );
        }

        // ✅ Return Master-Detail for Large Screens, Accordion List for Mobile
        if (isLargeScreen) {
          return _buildMasterDetailLayout(
              branches,
              userScope,
              cardBg,
              innerBoxBg,
              glassBorder,
              premiumShadow,
              appText,
              appTextVariant,
              primaryColor);
        } else {
          return Column(
            children: [
              _buildMobileSearchBox(
                  innerBoxBg, glassBorder, appText, appTextVariant),
              const SizedBox(height: 16),
              Expanded(
                child: ListView.builder(
                  itemCount: branches.length,
                  itemBuilder: (context, index) {
                    final branchDoc = branches[index];
                    final branchData = branchDoc.data();
                    final name = branchData['name'] ?? 'Unnamed Branch';
                    final tables = TableDataUtils.tablesFromBranch(branchData);

                    return _BranchTableAccordion(
                      branchId: branchDoc.id,
                      branchName: name,
                      tables: tables,
                      cardBg: cardBg,
                      innerBoxBg: innerBoxBg,
                      glassBorder: glassBorder,
                      premiumShadow: premiumShadow,
                      appText: appText,
                      appTextVariant: appTextVariant,
                    );
                  },
                ),
              ),
            ],
          );
        }
      },
    );
  }

  // ─── MASTER-DETAIL LAYOUT (Desktop / Tablet) ──────────────────────────────
  Widget _buildMasterDetailLayout(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> branches,
      UserScopeService userScope,
      Color cardBg,
      Color innerBoxBg,
      Color glassBorder,
      List<BoxShadow> premiumShadow,
      Color appText,
      Color appTextVariant,
      Color primaryColor) {
    // Automatically select the first branch if none is selected
    // ✅ FIX: Avoid using `firstWhere` with `orElse` closure to prevent Dart TypeError mismatch
    final activeBranchId = _selectedViewBranchId ?? branches.first.id;
    final activeBranchIndex =
        branches.indexWhere((b) => b.id == activeBranchId);
    final activeBranch =
        activeBranchIndex != -1 ? branches[activeBranchIndex] : branches.first;

    final branchData = activeBranch.data();
    final branchName = branchData['name'] ?? 'Unnamed Branch';
    final tables = TableDataUtils.tablesFromBranch(branchData);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactTables = constraints.maxWidth < 960;
        final double sidebarWidth = constraints.maxWidth < 800
            ? 220.0
            : (compactTables ? 250.0 : 360.0);
        final double gap = compactTables ? 16.0 : 32.0;
        final double panePadding = compactTables ? 16.0 : 32.0;

        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // ── Sidebar: Branch List ──
          Container(
              width: sidebarWidth,
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: glassBorder),
                boxShadow: premiumShadow,
              ),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                        padding: EdgeInsets.all(compactTables ? 16 : 24),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Locations',
                                  style: TextStyle(
                                      fontSize: compactTables ? 18 : 20,
                                      fontWeight: FontWeight.w900,
                                      color: appText,
                                      letterSpacing: -0.5)),
                            ])),
                    Divider(height: 1, color: glassBorder),
                    Expanded(
                        child: ListView.builder(
                      padding: EdgeInsets.all(compactTables ? 10 : 16),
                      itemCount: branches.length,
                      itemBuilder: (ctx, i) => _buildSidebarBranchItem(
                          branches[i],
                          activeBranch.id == branches[i].id,
                          primaryColor,
                          innerBoxBg,
                          glassBorder,
                          appText,
                          appTextVariant),
                    ))
                  ])),
          SizedBox(width: gap),
          // ── Main Area: Tables Grid ──
          Expanded(
              child: Container(
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: glassBorder),
                    boxShadow: premiumShadow,
                  ),
                  child: Column(children: [
                    Padding(
                        padding: EdgeInsets.all(panePadding),
                        child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color:
                                                  primaryColor.withOpacity(0.1),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Icon(Icons.business_rounded,
                                                color: primaryColor, size: 20),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Text(branchName,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                    fontSize:
                                                        compactTables ? 20 : 24,
                                                    fontWeight: FontWeight.w900,
                                                    color: appText,
                                                    letterSpacing: -0.5)),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Text('${tables.length} Active Tables',
                                          style: TextStyle(
                                              fontSize: 13,
                                              color: appTextVariant,
                                              fontWeight: FontWeight.w600)),
                                    ]),
                              ),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            alignment: WrapAlignment.end,
                            children: [
                              if (PosService.canManageForceClearPin(userScope))
                                OutlinedButton.icon(
                                  onPressed: () => _showForceClearPinSetup(
                                    branchId: activeBranch.id,
                                    branchName: branchName.toString(),
                                  ),
                                  icon: const Icon(Icons.lock_reset_rounded,
                                      size: 18),
                                  label: const Text('Force Clear PIN',
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13)),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: primaryColor,
                                    side: BorderSide(
                                        color: primaryColor.withOpacity(0.45)),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 18, vertical: 16),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(12)),
                                  ),
                                ),
                              ElevatedButton.icon(
                                onPressed: () =>
                                    TableDialogHelper.showTableDialog(
                                  context,
                                  branchId: activeBranch.id,
                                  existingTableData: const {},
                                  isEdit: false,
                                  availableZones: tables.values
                                      .map((v) => TableDataUtils.zone(
                                          TableDataUtils.tableMap(v)))
                                      .toSet()
                                      .toList(),
                                ),
                                icon: const Icon(Icons.add, size: 18),
                                label: const Text('New Table',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13)),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: primaryColor,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 20, vertical: 16),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12)),
                                  elevation: 0,
                                ),
                              ),
                            ],
                          )
                        ])),
                Divider(height: 1, color: glassBorder),
                Expanded(
                    child: tables.isEmpty
                        ? _buildEmptyState(
                            'No tables in this branch',
                            'Click New Table to configure the layout',
                            Icons.table_restaurant_outlined,
                            appText,
                            appTextVariant)
                        : GridView.builder(
                            padding: EdgeInsets.all(panePadding),
                            gridDelegate:
                                SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: compactTables ? 310 : 380,
                              mainAxisExtent: 145,
                              crossAxisSpacing: compactTables ? 14 : 20,
                              mainAxisSpacing: compactTables ? 14 : 20,
                            ),
                            itemCount: tables.length,
                            itemBuilder: (ctx, i) {
                              final entry = tables.entries.elementAt(i);
                              return _TableCardLarge(
                                branchId: activeBranch.id,
                                tableId: entry.key,
                                tableData: TableDataUtils.tableMap(entry.value),
                                allTables: tables,
                                innerBoxBg: innerBoxBg,
                                glassBorder: glassBorder,
                                appText: appText,
                              );
                            },
                          ))
              ])))
        ]);
      },
    );
  }

  Widget _buildSidebarBranchItem(
      DocumentSnapshot<Map<String, dynamic>> doc,
      bool isSelected,
      Color primaryColor,
      Color innerBoxBg,
      Color glassBorder,
      Color appText,
      Color appTextVariant) {
    final data = doc.data() ?? <String, dynamic>{};
    final name = data['name'] ?? 'Unnamed';
    final tables = TableDataUtils.tablesFromBranch(data);

    return InkWell(
        onTap: () => setState(() => _selectedViewBranchId =
            doc.id), // ✅ Triggers fast local state update
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isSelected ? primaryColor.withOpacity(0.08) : innerBoxBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                  color:
                      isSelected ? primaryColor.withOpacity(0.5) : glassBorder),
            ),
            child: Row(children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color:
                      isSelected ? primaryColor : primaryColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.business,
                    color: isSelected ? Colors.white : primaryColor, size: 18),
              ),
              const SizedBox(width: 14),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(name,
                        style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: isSelected ? primaryColor : appText),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 4),
                    Text('${tables.length} Tables',
                        style: TextStyle(
                            fontSize: 12,
                            color: isSelected
                                ? primaryColor.withOpacity(0.8)
                                : appTextVariant,
                            fontWeight: FontWeight.w600)),
                  ])),
              if (isSelected)
                Icon(Icons.chevron_right, color: primaryColor, size: 20)
            ])));
  }

  // ─── MOBILE SEARCH BOX ──────────────────────────────────────────────────
  Widget _buildMobileSearchBox(Color innerBoxBg, Color glassBorder,
      Color appText, Color appTextVariant) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glassBorder),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, color: appTextVariant, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              onChanged: updateSearchQuery,
              decoration: InputDecoration(
                hintText: 'Search branches...',
                hintStyle: TextStyle(color: appTextVariant, fontSize: 14),
                border: InputBorder.none,
                isDense: true,
              ),
              style: TextStyle(
                  color: appText, fontSize: 14, fontWeight: FontWeight.w500),
            ),
          ),
          if (_searchQuery.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.clear, size: 18),
              onPressed: () => updateSearchQuery(''),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(String title, String subtitle, IconData icon,
      Color appText, Color appTextVariant) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 64, color: appTextVariant.withOpacity(0.4)),
          const SizedBox(height: 16),
          Text(
            title,
            style: TextStyle(
                color: appText, fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: TextStyle(color: appTextVariant, fontSize: 14),
          ),
        ],
      ),
    );
  }
}

// ── Mobile / Fallback Accordion Card ────────────────────────────────────

class _BranchTableAccordion extends StatelessWidget {
  final String branchId;
  final String branchName;
  final Map<String, dynamic> tables;
  final Color cardBg;
  final Color innerBoxBg;
  final Color glassBorder;
  final List<BoxShadow> premiumShadow;
  final Color appText;
  final Color appTextVariant;

  const _BranchTableAccordion({
    required this.branchId,
    required this.branchName,
    required this.tables,
    required this.cardBg,
    required this.innerBoxBg,
    required this.glassBorder,
    required this.premiumShadow,
    required this.appText,
    required this.appTextVariant,
  });

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          childrenPadding:
              const EdgeInsets.only(left: 20, right: 20, bottom: 20),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: primaryColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child:
                    Icon(Icons.business_rounded, color: primaryColor, size: 24),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      branchName,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 18,
                        color: appText,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${tables.length} tables active',
                      style: TextStyle(
                        color: appTextVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          initiallyExpanded: tables.isNotEmpty,
          trailing: ElevatedButton.icon(
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text("New",
                style: TextStyle(fontWeight: FontWeight.bold)),
            onPressed: () => TableDialogHelper.showTableDialog(
              context,
              branchId: branchId,
              existingTableData: const {},
              isEdit: false,
              availableZones: tables.values
                  .map((v) =>
                      TableDataUtils.zone(TableDataUtils.tableMap(v)))
                  .toSet()
                  .toList(),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: primaryColor,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              elevation: 0,
            ),
          ),
          children: tables.isEmpty
              ? [
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 30),
                    child: Column(
                      children: [
                        Icon(Icons.table_restaurant_outlined,
                            size: 48, color: appTextVariant.withOpacity(0.4)),
                        const SizedBox(height: 16),
                        Text('No tables in this branch',
                            style: TextStyle(
                                color: appTextVariant,
                                fontSize: 14,
                                fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ]
              : [
                  ...tables.entries.map((entry) {
                    return _TableListItem(
                      branchId: branchId,
                      tableId: entry.key,
                      tableData: TableDataUtils.tableMap(entry.value),
                      allTables: tables,
                      innerBoxBg: innerBoxBg,
                      glassBorder: glassBorder,
                      appText: appText,
                      appTextVariant: appTextVariant,
                    );
                  }),
                ],
        ),
      ),
    );
  }
}

// ── Mobile Table List Item ──────────────────────────────────────────────

class _TableListItem extends StatelessWidget {
  final String branchId;
  final String tableId;
  final Map<String, dynamic> tableData;
  final Map<String, dynamic> allTables;
  final Color innerBoxBg;
  final Color glassBorder;
  final Color appText;
  final Color appTextVariant;

  const _TableListItem({
    required this.branchId,
    required this.tableId,
    required this.tableData,
    required this.allTables,
    required this.innerBoxBg,
    required this.glassBorder,
    required this.appText,
    required this.appTextVariant,
  });

  @override
  Widget build(BuildContext context) {
    final name = TableDataUtils.name(tableId, tableData);
    final seats = TableDataUtils.seats(tableData);
    final status = TableDataUtils.normalizeStatus(tableData['status']);
    final shape = TableDataUtils.normalizeShape(tableData['shape']);

    final visual = _getTableVisualProperties(status, shape);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: innerBoxBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder, width: 1),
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
                border: Border.all(color: visual.color.withOpacity(0.2)),
              ),
              child: Icon(visual.icon, color: visual.color, size: 20),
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
                          color: appText),
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text(TableDataUtils.seatLabel(seats),
                          style: GoogleFonts.inter(
                              color: appTextVariant,
                              fontSize: 12,
                              fontWeight: FontWeight.w600)),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: visual.color.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(status.toUpperCase(),
                            style: GoogleFonts.inter(
                                color: visual.color,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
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
                  icon: const Icon(Icons.edit_document,
                      color: Colors.blue, size: 18),
                  onPressed: () => TableDialogHelper.showTableDialog(
                    context,
                    branchId: branchId,
                    existingTableData: tableData,
                    isEdit: true,
                    existingTableId: tableId,
                    availableZones: allTables.values
                        .map((v) =>
                            TableDataUtils.zone(TableDataUtils.tableMap(v)))
                        .toSet()
                        .toList(),
                  ),
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(8),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded,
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

// ── Desktop / Tablet Grid Card (Premium Clean Inner Box) ─────────────────

class _TableCardLarge extends StatelessWidget {
  final String branchId;
  final String tableId;
  final Map<String, dynamic> tableData;
  final Map<String, dynamic> allTables;
  final Color innerBoxBg;
  final Color glassBorder;
  final Color appText;

  const _TableCardLarge({
    required this.branchId,
    required this.tableId,
    required this.tableData,
    required this.allTables,
    required this.innerBoxBg,
    required this.glassBorder,
    required this.appText,
  });

  @override
  Widget build(BuildContext context) {
    final name = TableDataUtils.name(tableId, tableData);
    final seats = TableDataUtils.seats(tableData);
    final status = TableDataUtils.normalizeStatus(tableData['status']);
    final shape = TableDataUtils.normalizeShape(tableData['shape']);
    final zone = TableDataUtils.zone(tableData);

    final visual = _getTableVisualProperties(status, shape);
    final isRound = shape == 'circle' || shape == 'round';

    return Container(
      decoration: BoxDecoration(
        color: innerBoxBg, // ✅ Clean inner box color
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glassBorder),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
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
                      color: visual.color.withOpacity(0.3), width: 2),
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
                          color: appText),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (zone.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(Icons.location_on_outlined,
                              size: 12, color: Theme.of(context).hintColor),
                          const SizedBox(width: 4),
                          Text(
                            zone,
                            style: GoogleFonts.inter(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                                fontWeight: FontWeight.w600),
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
                            size: 14, color: Theme.of(context).hintColor),
                        const SizedBox(width: 4),
                        Text(
                          TableDataUtils.seatLabel(seats),
                          style: GoogleFonts.inter(
                              fontSize: 12,
                              color: Theme.of(context).hintColor,
                              fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: visual.color.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            status.toUpperCase(),
                            style: GoogleFonts.inter(
                                color: visual.color,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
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
                    onPressed: () => TableDialogHelper.showTableDialog(
                      context,
                      branchId: branchId,
                      existingTableData: tableData,
                      isEdit: true,
                      existingTableId: tableId,
                      availableZones: allTables.values
                          .map((v) =>
                              TableDataUtils.zone(TableDataUtils.tableMap(v)))
                          .toSet()
                          .toList(),
                    ),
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

// ── Shared Helper Functions for Dialogs & Deletions ─────────────────

Future<void> _confirmDeleteTable(BuildContext context, String branchId,
    String tableId, Map<String, dynamic> allTables) async {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
  final tableData = TableDataUtils.tableMap(allTables[tableId]);
  final tableName = TableDataUtils.name(tableId, tableData);
  final status = TableDataUtils.normalizeStatus(tableData['status']);

  if (status == 'occupied' ||
      status == 'reserved' ||
      TableDataUtils.hasActiveOrderReference(tableData)) {
    final blocker =
        status == 'reserved' ? 'an active reservation' : 'an active order';
    await showAppErrorDialog(
      context,
      Exception(
          '$tableName has $blocker. Complete, cancel, or move it before deleting this table.'),
      title: 'Table In Use',
    );
    return;
  }

  final confirm = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(
        children: [
          const Icon(Icons.warning_rounded, color: Colors.red, size: 28),
          const SizedBox(width: 12),
          const Text('Confirm Delete',
              style: TextStyle(fontWeight: FontWeight.w900)),
        ],
      ),
      content: Text(
          'Delete $tableName? This action cannot be undone. Historical orders will keep the table name, but the table will be removed from this branch layout.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text('Cancel',
              style: TextStyle(
                  color: Theme.of(context).hintColor,
                  fontWeight: FontWeight.bold)),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, true),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            elevation: 0,
          ),
          child: const Text('Delete',
              style: TextStyle(fontWeight: FontWeight.w800)),
        ),
      ],
    ),
  );

  if (confirm == true) {
    try {
      final branchRef =
          FirebaseFirestore.instance.collection('Branch').doc(branchId);
      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final snap = await transaction.get(branchRef);
        if (!snap.exists) throw Exception('Branch not found.');
        final branchData = snap.data() ?? {};
        final updatedTables = TableDataUtils.tablesFromBranch(branchData)
          ..remove(tableId);

        final updates = <String, dynamic>{'Tables': updatedTables};
        final legacyLowercaseTables = branchData['tables'];
        if (legacyLowercaseTables is Map) {
          final cleanedLegacy = legacyLowercaseTables
              .map((key, value) => MapEntry(key.toString(), value));
          cleanedLegacy.remove(tableId);
          updates['tables'] = cleanedLegacy;
        }
        transaction.update(branchRef, updates);
      });

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Table deleted successfully'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (context.mounted) {
        await showAppErrorDialog(context, e, title: 'Could Not Delete Table');
      }
    }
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
