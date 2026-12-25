import 'package:flutter/material.dart';

import '../../services/kiosk/customer_kiosk_service.dart';

/// Live 10-inch touch-friendly table picker synced with Admin POS Floor Plan & Waiter app.
/// - Available tables: Green (selectable)
/// - Occupied tables: Red (blocked/unselectable, matching Admin POS)
/// - Needs Cleaning / Dirty: Amber-grey (blocked)
/// - Reserved: Purple (blocked)
class KioskTablePickerSheet extends StatelessWidget {
  final String branchId;
  final String? selectedTableId;
  final bool isArabic;

  const KioskTablePickerSheet({
    super.key,
    required this.branchId,
    required this.isArabic,
    this.selectedTableId,
  });

  static Future<KioskTable?> show(
    BuildContext context, {
    required String branchId,
    required bool isArabic,
    String? selectedTableId,
  }) {
    return showModalBottomSheet<KioskTable>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => KioskTablePickerSheet(
        branchId: branchId,
        isArabic: isArabic,
        selectedTableId: selectedTableId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.of(context).size.height;
    return Directionality(
      textDirection: isArabic ? TextDirection.rtl : TextDirection.ltr,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 760,
            maxHeight: screenH * 0.85,
          ),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: Column(
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 16, 12),
                  child: Row(
                    children: [
                      const Icon(Icons.table_restaurant_rounded,
                          color: Color(0xFF1F2937), size: 28),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isArabic ? 'اختر طاولتك' : 'Choose Your Table',
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF1F2937),
                              ),
                            ),
                            Text(
                              isArabic
                                  ? 'اختر طاولة متاحة باللون الأخضر'
                                  : 'Tap an available green table',
                              style: const TextStyle(
                                fontSize: 13,
                                color: Color(0xFF6B7280),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        iconSize: 28,
                        constraints:
                            const BoxConstraints(minWidth: 48, minHeight: 48),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),

                // Legend
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Wrap(
                    spacing: 14,
                    runSpacing: 6,
                    children: [
                      _legendDot(
                        const Color(0xFF16A34A),
                        isArabic ? 'متاحة' : 'Available',
                      ),
                      _legendDot(
                        const Color(0xFFDC2626),
                        isArabic ? 'مشغولة' : 'Occupied',
                      ),
                      _legendDot(
                        const Color(0xFFC82313),
                        isArabic ? 'تنظيف' : 'Cleaning',
                      ),
                      _legendDot(
                        const Color(0xFF7C3AED),
                        isArabic ? 'محجوزة' : 'Reserved',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),

                // Live table grid
                Expanded(
                  child: StreamBuilder<List<KioskTable>>(
                    stream:
                        CustomerKioskService.instance.watchBranchTables(branchId),
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              isArabic
                                  ? 'تعذر تحميل الطاولات. يرجى المحاولة مرة أخرى.'
                                  : 'Could not load tables right now. Please try again.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFF6B7280),
                                fontSize: 16,
                              ),
                            ),
                          ),
                        );
                      }
                      final tables = snapshot.data ?? const [];
                      if (tables.isEmpty) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              isArabic
                                  ? 'لا توجد طاولات مهيأة لهذا الفرع.'
                                  : 'No dine-in tables are configured for this branch yet.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFF6B7280),
                                fontSize: 16,
                              ),
                            ),
                          ),
                        );
                      }

                      return GridView.builder(
                        padding: const EdgeInsets.all(20),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 150,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 14,
                          childAspectRatio: 1.05,
                        ),
                        itemCount: tables.length,
                        itemBuilder: (context, index) {
                          final table = tables[index];
                          final isSelected = table.id == selectedTableId;
                          final isSelectable = table.isAvailable || isSelected;

                          final Color bg;
                          final Color border;
                          final Color fg;
                          final String statusLabel;

                          if (table.isOccupied) {
                            // Occupied tables are RED like Admin POS Floor Plan
                            bg = const Color(0xFFFEE2E2);
                            border = const Color(0xFFDC2626);
                            fg = const Color(0xFF991B1B);
                            statusLabel = isArabic ? 'مشغولة' : 'Occupied';
                          } else if (table.isDirty) {
                            bg = const Color(0xFFFDF0EE);
                            border = const Color(0xFFC82313);
                            fg = const Color(0xFF92400E);
                            statusLabel = isArabic ? 'تنظيف' : 'Cleaning';
                          } else if (table.isReserved) {
                            bg = const Color(0xFFF3E8FF);
                            border = const Color(0xFF7C3AED);
                            fg = const Color(0xFF5B21B6);
                            statusLabel = isArabic ? 'محجوزة' : 'Reserved';
                          } else {
                            bg = isSelected
                                ? const Color(0xFF16A34A)
                                : const Color(0xFFDCFCE7);
                            border = const Color(0xFF16A34A);
                            fg = isSelected
                                ? Colors.white
                                : const Color(0xFF14532D);
                            statusLabel = isSelected
                                ? (isArabic ? 'مختارة' : 'Selected')
                                : (isArabic ? 'متاحة' : 'Available');
                          }

                          return Semantics(
                            button: isSelectable,
                            enabled: isSelectable,
                            label: '${table.name}, $statusLabel',
                            child: Material(
                              color: bg,
                              borderRadius: BorderRadius.circular(18),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(18),
                                onTap: isSelectable
                                    ? () => Navigator.of(context).pop(table)
                                    : null,
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(
                                      color: border,
                                      width: isSelected ? 3 : 1.5,
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        table.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w900,
                                          color: fg,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        statusLabel,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: fg,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(Icons.chair_alt_rounded,
                                              size: 13,
                                              color:
                                                  fg.withValues(alpha: 0.8)),
                                          const SizedBox(width: 3),
                                          Text(
                                            '${table.capacity}',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color:
                                                  fg.withValues(alpha: 0.8),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Color(0xFF4B5563),
          ),
        ),
      ],
    );
  }
}
