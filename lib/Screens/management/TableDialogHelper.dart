// lib/Screens/management/TableDialogHelper.dart

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

class TableDialogHelper {
  static void showTableDialog(
    BuildContext context, {
    required String branchId,
    bool isEdit = false,
    String? existingTableId,
    Map<String, dynamic>? existingTableData,
  }) {
    final nameController = TextEditingController(text: existingTableData?['name']?.toString() ?? '');
    final zoneController = TextEditingController(text: (existingTableData?['zone'] ?? existingTableData?['floor'] ?? 'Main').toString());
    final seatsController = TextEditingController(text: (existingTableData?['seats'] ?? '4').toString());
    
    // Normalize shape for dropdown
    String selectedShape = (existingTableData?['shape'] ?? 'rectangle').toString().toLowerCase();
    
    // Modern Normalization Logic
    if (selectedShape == 'square') {
      selectedShape = 'square';
    } else if (selectedShape == 'round' || selectedShape == 'circle') selectedShape = 'circle';
    else if (selectedShape == 'sofa' || selectedShape == 'booth') selectedShape = 'booth';
    else if (selectedShape == 'corner_sofa' || selectedShape == 'corner_booth') selectedShape = 'corner_sofa';
    else if (selectedShape == 'oval') selectedShape = 'oval';
    else if (selectedShape == 'bar_stool' || selectedShape == 'stool') selectedShape = 'bar_stool';
    else selectedShape = 'rectangle';

    String status = existingTableData?['status']?.toString() ?? 'available';
    bool isSavingLocal = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final bool isNameValid = nameController.text.trim().isNotEmpty;

            return AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              titlePadding: EdgeInsets.zero,
              title: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: const Color(0xFF8AB4F8),
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                  gradient: LinearGradient(
                    colors: [const Color(0xFF8AB4F8), const Color(0xFF8AB4F8).withValues(alpha: 0.8)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(isEdit ? Icons.edit_note_rounded : Icons.add_circle_outline_rounded, 
                      color: Colors.white, size: 28),
                    const SizedBox(width: 12),
                    Text(
                      isEdit ? 'Update Table Profile' : 'Register New Table',
                      style: GoogleFonts.outfit(
                        color: Colors.white, 
                        fontWeight: FontWeight.bold,
                        fontSize: 20,
                      ),
                    ),
                  ],
                ),
              ),
              content: SizedBox(
                width: 480, // Slightly wider for better field alignment
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 16),
                      _buildSectionHeader('Standard Details', Icons.info_outline, context),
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
                        children: [
                          Expanded(
                            child: _buildModernInput(
                              label: 'Capacity',
                              controller: seatsController,
                              icon: Icons.chair_rounded,
                              keyboardType: TextInputType.number,
                              onChanged: (v) => setDialogState(() {}),
                              context: context,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: _buildModernInput(
                              label: 'Zone / Area',
                              controller: zoneController,
                              icon: Icons.layers_outlined,
                              hint: 'Main, Roof...',
                              context: context,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      _buildSectionHeader('Geometric Profile', Icons.architecture_rounded, context),
                      _buildModernDropdown(
                        label: 'Furniture Shape',
                        value: selectedShape,
                        icon: Icons.category_outlined,
                        items: [
                          {'value': 'rectangle', 'label': 'Standard Rectangle', 'icon': Icons.rectangle_outlined},
                          {'value': 'square', 'label': 'Square Table', 'icon': Icons.crop_square_rounded},
                          {'value': 'circle', 'label': 'Circular / Round', 'icon': Icons.circle_outlined},
                          {'value': 'oval', 'label': 'Oval / Capsule', 'icon': Icons.vignette_outlined},
                          {'value': 'corner_sofa', 'label': 'Corner Sofa / Lounge', 'icon': Icons.weekend_outlined},
                          {'value': 'booth', 'label': 'Booth / Sofa', 'icon': Icons.event_seat_outlined},
                          {'value': 'bar_stool', 'label': 'High Bar Stool', 'icon': Icons.chair_alt_rounded},
                        ],
                        onChanged: (val) {
                          if (val != null) setDialogState(() => selectedShape = val);
                        },
                        context: context,
                      ),
                      if (isEdit) ...[
                        const SizedBox(height: 24),
                        _buildSectionHeader('Operational Status', Icons.settings_outlined, context),
                        _buildModernDropdown(
                          label: 'Current Status',
                          value: status,
                          icon: Icons.sync_rounded,
                          items: [
                            {'value': 'available', 'label': 'Available', 'icon': Icons.check_circle_outline},
                            {'value': 'reserved', 'label': 'Reserved', 'icon': Icons.bookmark_outline},
                            {'value': 'occupied', 'label': 'Occupied', 'icon': Icons.person_outline},
                            {'value': 'dirty', 'label': 'Needs Bussing', 'icon': Icons.cleaning_services_outlined},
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
                  onPressed: isSavingLocal ? null : () => Navigator.pop(dialogContext),
                  child: Text('Cancel', style: GoogleFonts.inter(color: Theme.of(context).textTheme.bodySmall?.color?.withOpacity(0.6), fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF8AB4F8),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    elevation: 0,
                  ),
                  onPressed: (!isNameValid || isSavingLocal) 
                  ? null 
                  : () async {
                    setDialogState(() => isSavingLocal = true);
                    final name = nameController.text.trim();
                    final zone = zoneController.text.trim();
                    final seats = int.tryParse(seatsController.text) ?? 4;

                    final tableMap = {
                      'name': name,
                      'zone': zone,
                      'seats': seats,
                      'shape': selectedShape,
                      'status': status,
                      'branchIds': [branchId],
                      'updatedAt': FieldValue.serverTimestamp(),
                      if (!isEdit) 'createdAt': FieldValue.serverTimestamp(),
                    };

                    try {
                      final branchRef = FirebaseFirestore.instance.collection('Branch').doc(branchId);
                      final targetId = isEdit ? existingTableId : 'T${DateTime.now().millisecondsSinceEpoch}';

                      if (targetId != null) {
                        await branchRef.update({'Tables.$targetId': tableMap});
                      }

                      if (context.mounted) {
                        Navigator.pop(dialogContext);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(isEdit ? 'Table parameters updated' : 'New table registered successfully'),
                            backgroundColor: Colors.green,
                            behavior: SnackBarBehavior.floating,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        );
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
                        setDialogState(() => isSavingLocal = false);
                      }
                    }
                  },
                  child: isSavingLocal 
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : Text(isEdit ? 'Save Changes' : 'Register Table', style: GoogleFonts.inter(fontWeight: FontWeight.bold)),
                ),
              ],
            );
          },
        );
      },
    ).then((_) {
      // Cleanup controllers when dialog is closed
      nameController.dispose();
      seatsController.dispose();
      zoneController.dispose();
    });
  }

  static Widget _buildSectionHeader(String title, IconData icon, BuildContext context) {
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
    ValueChanged<String>? onChanged,
    required BuildContext context,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.bold, color: theme.textTheme.bodySmall?.color?.withOpacity(0.7))),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          onChanged: onChanged,
          keyboardType: keyboardType,
          style: GoogleFonts.inter(fontSize: 14, color: theme.textTheme.bodyLarge?.color),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: theme.textTheme.bodySmall?.color?.withOpacity(0.5)),
            prefixIcon: Icon(icon, size: 18, color: const Color(0xFF8AB4F8)),
            filled: true,
            fillColor: theme.brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Colors.grey[50],
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: theme.dividerColor)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: theme.dividerColor)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: Color(0xFF8AB4F8), width: 2)),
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
        Text(label, style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.bold, color: theme.textTheme.bodySmall?.color?.withOpacity(0.7))),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.dark ? Colors.white.withOpacity(0.02) : Colors.grey[50],
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: theme.dividerColor),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: value,
              isExpanded: true,
              dropdownColor: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
              icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Color(0xFF8AB4F8)),
              style: GoogleFonts.inter(fontSize: 14, color: theme.textTheme.bodyLarge?.color),
              items: items.map((item) {
                return DropdownMenuItem<String>(
                  value: item['value'],
                  child: Row(
                    children: [
                      Icon(item['icon'], size: 18, color: theme.textTheme.bodySmall?.color?.withOpacity(0.6)),
                      const SizedBox(width: 12),
                      Text(item['label'], style: TextStyle(color: theme.textTheme.bodyLarge?.color)),
                    ],
                  ),
                );
              }).toList(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}
