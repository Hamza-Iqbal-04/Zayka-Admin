// lib/Screens/management/TableDialogHelper.dart

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import 'table_data_utils.dart';

class TableDialogHelper {
  static void showTableDialog(
    BuildContext context, {
    required String branchId,
    bool isEdit = false,
    String? existingTableId,
    Map<String, dynamic>? existingTableData,
    String? initialZone,
    List<String>? availableZones,
    void Function(String tableId, String zone)? onTableSaved,
  }) {
    final nameController = TextEditingController(
        text: !isEdit || existingTableData == null
            ? ''
            : TableDataUtils.name(existingTableId ?? '', existingTableData));

    final String defaultZone = (initialZone != null &&
            initialZone.trim().isNotEmpty &&
            initialZone.trim().toLowerCase() != 'all')
        ? initialZone.trim()
        : (isEdit && existingTableData != null
            ? TableDataUtils.zone(existingTableData)
            : 'Main');

    final Set<String> knownZonesSet = {'Main'};
    if (availableZones != null) {
      for (final z in availableZones) {
        final clean = z.trim();
        if (clean.isNotEmpty && clean.toLowerCase() != 'all') {
          knownZonesSet.add(clean);
        }
      }
    }
    if (defaultZone.isNotEmpty && defaultZone.toLowerCase() != 'all') {
      knownZonesSet.add(defaultZone);
    }
    final List<String> knownZonesList = knownZonesSet.toList()..sort();

    bool isCreatingNewZone = false;
    String selectedZone = defaultZone;
    final zoneController = TextEditingController(text: defaultZone);

    final seatsController = TextEditingController(
        text: TableDataUtils.seats(existingTableData ?? const {}).toString());

    // Normalize shape for dropdown
    String selectedShape =
        TableDataUtils.normalizeShape(existingTableData?['shape']);

    String status =
        TableDataUtils.normalizeStatus(existingTableData?['status']);
    bool isSavingLocal = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return TouchDialogKeyboardHost(
          child: StatefulBuilder(
            builder: (context, setDialogState) {
              final bool isNameValid = nameController.text.trim().isNotEmpty;
              final parsedSeats =
                  TableDataUtils.parseSeats(seatsController.text);
              final bool isSeatValid = parsedSeats != null;
              final bool isZoneValid = !isCreatingNewZone ||
                  zoneController.text.trim().isNotEmpty;

              return AlertDialog(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(24)),
                titlePadding: EdgeInsets.zero,
                title: Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: const Color(0xFF8AB4F8),
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(24)),
                    gradient: LinearGradient(
                      colors: [
                        const Color(0xFF8AB4F8),
                        const Color(0xFF8AB4F8).withValues(alpha: 0.8)
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                          isEdit
                              ? Icons.edit_note_rounded
                              : Icons.add_circle_outline_rounded,
                          color: Colors.white,
                          size: 28),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          isEdit ? 'Update Table Profile' : 'Register New Table',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.outfit(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                content: SizedBox(
                  width: (MediaQuery.sizeOf(context).width - 64)
                      .clamp(280.0, 480.0),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 16),
                      _buildSectionHeader(
                          'Standard Details', Icons.info_outline, context),
                      _buildModernInput(
                        label: 'Table Alias / Label',
                        controller: nameController,
                        icon: Icons.badge_outlined,
                        hint: 'e.g. Table 01, VIP-A',
                        onChanged: (v) => setDialogState(() {}),
                        context: context,
                      ),
                      const SizedBox(height: 16),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _buildModernInput(
                              label: 'Capacity',
                              controller: seatsController,
                              icon: Icons.chair_rounded,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              maxLength: 3,
                              initialSymbols: false,
                              onChanged: (v) => setDialogState(() {}),
                              context: context,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: _buildModernDropdown(
                              label: 'Floor / Area',
                              value: isCreatingNewZone ? '__NEW__' : selectedZone,
                              icon: Icons.layers_outlined,
                              items: [
                                ...knownZonesList.map((z) => {
                                      'value': z,
                                      'label': z,
                                      'icon': Icons.layers_outlined,
                                    }),
                                {
                                  'value': '__NEW__',
                                  'label': '+ Add New Floor...',
                                  'icon': Icons.add_circle_outline,
                                },
                              ],
                              onChanged: (val) {
                                if (val == null) return;
                                setDialogState(() {
                                  if (val == '__NEW__') {
                                    isCreatingNewZone = true;
                                    zoneController.clear();
                                  } else {
                                    isCreatingNewZone = false;
                                    selectedZone = val;
                                    zoneController.text = val;
                                  }
                                });
                              },
                              context: context,
                            ),
                          ),
                        ],
                      ),
                      if (isCreatingNewZone) ...[
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: _buildModernInput(
                                label: 'New Floor / Area Name',
                                controller: zoneController,
                                icon: Icons.create_new_folder_outlined,
                                hint: 'e.g. 2nd Floor, Rooftop, Terrace',
                                onChanged: (v) => setDialogState(() {}),
                                context: context,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Padding(
                              padding: const EdgeInsets.only(top: 24),
                              child: IconButton(
                                tooltip: 'Cancel new floor and pick existing',
                                icon: const Icon(Icons.close_rounded,
                                    color: Colors.grey),
                                onPressed: () {
                                  setDialogState(() {
                                    isCreatingNewZone = false;
                                    selectedZone = knownZonesList.first;
                                    zoneController.text = selectedZone;
                                  });
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (!isSeatValid) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Capacity must be between ${TableDataUtils.minSeats} and ${TableDataUtils.maxSeats}.',
                          style: GoogleFonts.inter(
                            color: Theme.of(context).colorScheme.error,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      _buildSectionHeader('Geometric Profile',
                          Icons.architecture_rounded, context),
                      _buildModernDropdown(
                        label: 'Furniture Shape',
                        value: selectedShape,
                        icon: Icons.category_outlined,
                        items: [
                          {
                            'value': 'rectangle',
                            'label': 'Standard Rectangle',
                            'icon': Icons.rectangle_outlined
                          },
                          {
                            'value': 'square',
                            'label': 'Square Table',
                            'icon': Icons.crop_square_rounded
                          },
                          {
                            'value': 'circle',
                            'label': 'Circular / Round',
                            'icon': Icons.circle_outlined
                          },
                          {
                            'value': 'oval',
                            'label': 'Oval / Capsule',
                            'icon': Icons.vignette_outlined
                          },
                          {
                            'value': 'corner_sofa',
                            'label': 'Corner Sofa / Lounge',
                            'icon': Icons.weekend_outlined
                          },
                          {
                            'value': 'booth',
                            'label': 'Booth / Sofa',
                            'icon': Icons.event_seat_outlined
                          },
                          {
                            'value': 'bar_stool',
                            'label': 'High Bar Stool',
                            'icon': Icons.chair_alt_rounded
                          },
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            setDialogState(() => selectedShape = val);
                          }
                        },
                        context: context,
                      ),
                      if (isEdit) ...[
                        const SizedBox(height: 24),
                        _buildSectionHeader('Operational Status',
                            Icons.settings_outlined, context),
                        _buildModernDropdown(
                          label: 'Current Status',
                          value: status,
                          icon: Icons.sync_rounded,
                          items: [
                            {
                              'value': 'available',
                              'label': 'Available',
                              'icon': Icons.check_circle_outline
                            },
                            {
                              'value': 'reserved',
                              'label': 'Reserved',
                              'icon': Icons.bookmark_outline
                            },
                            {
                              'value': 'occupied',
                              'label': 'Occupied',
                              'icon': Icons.person_outline
                            },
                            {
                              'value': 'dirty',
                              'label': 'Needs Cleaning',
                              'icon': Icons.cleaning_services_outlined
                            },
                          ],
                          onChanged: (val) {
                            if (val != null) setDialogState(() => status = val);
                          },
                          context: context,
                        ),
                      ],
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
              actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              actions: [
                TextButton(
                  onPressed:
                      isSavingLocal ? null : () => Navigator.pop(dialogContext),
                  child: Text('Cancel',
                      style: GoogleFonts.inter(
                          color: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.color
                              ?.withValues(alpha: 0.6),
                          fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF8AB4F8),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    elevation: 0,
                  ),
                  onPressed: (!isNameValid || !isSeatValid || !isZoneValid || isSavingLocal)
                      ? null
                      : () async {
                          setDialogState(() => isSavingLocal = true);
                          final name = nameController.text.trim();
                          final rawZone = (isCreatingNewZone
                                  ? zoneController.text.trim()
                                  : selectedZone)
                              .trim();
                          final zone = rawZone.isEmpty ? 'Main' : rawZone;
                          final seats = parsedSeats;

                          try {
                            final branchRef = FirebaseFirestore.instance
                                .collection('Branch')
                                .doc(branchId);
                            final targetId = isEdit
                                ? existingTableId
                                : 'T${DateTime.now().millisecondsSinceEpoch}';

                            if (targetId == null || targetId.trim().isEmpty) {
                              throw Exception('Table ID is missing.');
                            }

                            String? previousTableName;
                            await FirebaseFirestore.instance
                                .runTransaction((transaction) async {
                              final branchSnap =
                                  await transaction.get(branchRef);
                              if (!branchSnap.exists) {
                                throw Exception('Branch not found.');
                              }

                              final branchData = branchSnap.data() ?? {};
                              final tables =
                                  TableDataUtils.tablesFromBranch(branchData);
                              final cleanTargetId = targetId.trim();
                              final existing = TableDataUtils.tableMap(
                                  tables[cleanTargetId]);

                              if (isEdit && existing.isEmpty) {
                                throw Exception(
                                    'This table no longer exists. Refresh and try again.');
                              }
                              if (isEdit) {
                                previousTableName =
                                    TableDataUtils.name(cleanTargetId, existing)
                                        .trim();
                              }

                              final normalizedName = name.toLowerCase();
                              final duplicateName = tables.entries.any((entry) {
                                if (entry.key == cleanTargetId) return false;
                                final otherData =
                                    TableDataUtils.tableMap(entry.value);
                                return TableDataUtils.name(entry.key, otherData)
                                        .trim()
                                        .toLowerCase() ==
                                    normalizedName;
                              });
                              if (duplicateName) {
                                throw Exception(
                                    'A table with name "$name" already exists in this branch. Please choose a unique name.');
                              }

                              final normalizedStatus =
                                  TableDataUtils.normalizeStatus(status);
                              final previousStatus =
                                  TableDataUtils.normalizeStatus(
                                      existing['status']);
                              if (isEdit &&
                                  existing['qrSessionActive'] == true &&
                                  normalizedStatus != previousStatus) {
                                throw Exception(
                                    'This table has an active QR session. Close the QR session before changing its status.');
                              }
                              if (TableDataUtils.hasActiveOrderReference(
                                      existing) &&
                                  normalizedStatus != 'occupied') {
                                throw Exception(
                                    'This table has an active order. Complete, cancel, or move the order before changing its status.');
                              }

                              final tableMap =
                                  Map<String, dynamic>.from(existing)
                                    ..addAll({
                                      'name': name,
                                      'zone': zone,
                                      'floor': zone,
                                      'seats': seats,
                                      'capacity': seats,
                                      'shape': TableDataUtils.normalizeShape(
                                          selectedShape),
                                      'status': normalizedStatus,
                                      'branchIds': [branchId],
                                      'updatedAt': FieldValue.serverTimestamp(),
                                      if (!isEdit)
                                        'createdAt':
                                            FieldValue.serverTimestamp(),
                                      if (!isEdit) 'qrSessionActive': false,
                                    });

                              final nextTables =
                                  Map<String, dynamic>.from(tables)
                                    ..[cleanTargetId] = tableMap;
                              final updates = <String, dynamic>{
                                'Tables': nextTables,
                              };
                              // Keep lowercase tables in sync if present to prevent split-brain state
                              if (branchData.containsKey('tables') ||
                                  branchData['tables'] is Map) {
                                updates['tables'] = nextTables;
                              }
                              transaction.update(branchRef, updates);
                            });

                            if (isEdit &&
                                previousTableName != null &&
                                previousTableName != name) {
                              await _syncRenamedTableToQrDocs(
                                branchId: branchId,
                                tableId: targetId.trim(),
                                newTableName: name,
                              );
                            }

                            if (context.mounted) {
                              Navigator.pop(dialogContext);
                              onTableSaved?.call(targetId, zone);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(isEdit
                                      ? 'Table parameters updated'
                                      : 'Table "$name" on floor "$zone" registered successfully'),
                                  backgroundColor: Colors.green,
                                  behavior: SnackBarBehavior.floating,
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                ),
                              );
                            }
                          } catch (e) {
                            if (context.mounted) {
                              showAppErrorDialog(context, e);
                              setDialogState(() => isSavingLocal = false);
                            }
                          }
                        },
                  child: isSavingLocal
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2))
                      : Text(isEdit ? 'Save Changes' : 'Register Table',
                          style:
                              GoogleFonts.inter(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        ),
      );
      },
    ).then((_) {
      // Cleanup controllers when dialog is closed
      nameController.dispose();
      seatsController.dispose();
      zoneController.dispose();
    });
  }

  static Future<void> _syncRenamedTableToQrDocs({
    required String branchId,
    required String tableId,
    required String newTableName,
  }) async {
    try {
      final db = FirebaseFirestore.instance;
      final results = await Future.wait([
        db
            .collection('qr_tokens')
            .where('branchIds', arrayContains: branchId)
            .where('tableId', isEqualTo: tableId)
            .where('isActive', isEqualTo: true)
            .get(),
        db
            .collection('qr_sessions')
            .where('branchIds', arrayContains: branchId)
            .where('tableId', isEqualTo: tableId)
            .where('status', whereIn: ['open', 'ordering', 'waiting_payment'])
            .get(),
        db
            .collection('qr_service_requests')
            .where('branchIds', arrayContains: branchId)
            .where('tableId', isEqualTo: tableId)
            .where('status',
                whereIn: ['pending', 'acknowledged', 'open', 'in_progress'])
            .get(),
      ]);

      final updates = <(DocumentReference<Map<String, dynamic>>, Map<String, dynamic>)>[
        for (final doc in results[0].docs)
          (
            doc.reference,
            {
              'tableName': newTableName,
              'updatedAt': FieldValue.serverTimestamp(),
            }
          ),
        for (final doc in results[1].docs)
          (
            doc.reference,
            {
              'tableName': newTableName,
              'lastUpdated': FieldValue.serverTimestamp(),
            }
          ),
        for (final doc in results[2].docs)
          (
            doc.reference,
            {
              'tableName': newTableName,
              'lastUpdatedAt': FieldValue.serverTimestamp(),
            }
          ),
      ];

      const maxBatchOps = 450;
      for (var i = 0; i < updates.length; i += maxBatchOps) {
        final batch = db.batch();
        final end =
            (i + maxBatchOps) > updates.length ? updates.length : i + maxBatchOps;
        for (var j = i; j < end; j++) {
          batch.update(updates[j].$1, updates[j].$2);
        }
        await batch.commit();
      }
    } catch (e) {
      debugPrint('Non-fatal: failed to sync renamed tableName to QR docs: $e');
    }
  }

  static Widget _buildSectionHeader(
      String title, IconData icon, BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          Icon(icon, size: 18, color: const Color(0xFF8AB4F8)),
          const SizedBox(width: 8),
          Text(
            title.toUpperCase(),
            style: GoogleFonts.outfit(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF8AB4F8),
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Divider(color: Theme.of(context).dividerColor)),
        ],
      ),
    );
  }

  static Widget _buildModernInput({
    required String label,
    required TextEditingController controller,
    required IconData icon,
    String? hint,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? inputFormatters,
    int? maxLength,
    bool initialSymbols = false,
    ValueChanged<String>? onChanged,
    required BuildContext context,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.7))),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          onChanged: onChanged,
          keyboardType: keyboardType,
          inputFormatters: inputFormatters,
          maxLength: maxLength,
          onTap: () => TouchKeyboardScope.openFor(
            context,
            controller,
            label: label,
            initialSymbols: initialSymbols,
            inputFormatters: inputFormatters,
            maxLength: maxLength,
            onChanged: onChanged,
          ),
          style: GoogleFonts.inter(
              fontSize: 14, color: theme.textTheme.bodyLarge?.color),
          decoration: InputDecoration(
            counterText: '',
            hintText: hint,
            hintStyle: TextStyle(
                color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.5)),
            prefixIcon: Icon(icon, size: 18, color: const Color(0xFF8AB4F8)),
            suffixIcon: TouchKeyboardSuffixButton(
              textController: controller,
              label: label,
              initialSymbols: initialSymbols,
              inputFormatters: inputFormatters,
              maxLength: maxLength,
              onChanged: onChanged,
            ),
            filled: true,
            fillColor: theme.brightness == Brightness.dark
                ? Colors.white.withValues(alpha: 0.02)
                : Colors.grey[50],
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.dividerColor)),
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: theme.dividerColor)),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide:
                    const BorderSide(color: Color(0xFF8AB4F8), width: 2)),
          ),
        ),
      ],
    );
  }

  static Widget _buildModernDropdown({
    required String label,
    required String value,
    required IconData icon,
    required List<Map<String, dynamic>> items,
    required void Function(String?) onChanged,
    required BuildContext context,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.7))),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.dark
                ? Colors.white.withValues(alpha: 0.02)
                : Colors.grey[50],
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: theme.dividerColor),
          ),
          child: DropdownButtonHideUnderline(
            child: Builder(builder: (context) {
              final safeItems = SafeDropdown.uniqueItems<String>(
                items.map((item) {
                  return DropdownMenuItem<String>(
                    value: item['value'],
                    child: Row(
                       children: [
                        Icon(item['icon'],
                            size: 18,
                            color: theme.textTheme.bodySmall?.color
                                ?.withValues(alpha: 0.6)),
                        const SizedBox(width: 12),
                        Text(item['label'],
                            style: TextStyle(
                                color: theme.textTheme.bodyLarge?.color)),
                      ],
                    ),
                  );
                }),
              );
              final safeValue = SafeDropdown.value<String>(value, safeItems) ??
                  SafeDropdown.fallbackValue(safeItems);
              return DropdownButton<String>(
                value: safeValue,
                isExpanded: true,
                dropdownColor: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF303134)
                    : Colors.white,
                icon: const Icon(Icons.keyboard_arrow_down_rounded,
                    color: Color(0xFF8AB4F8)),
                style: GoogleFonts.inter(
                    fontSize: 14, color: theme.textTheme.bodyLarge?.color),
                items: safeItems,
                onChanged: safeItems.isEmpty ? null : onChanged,
              );
            }),
          ),
        ),
      ],
    );
  }
}
