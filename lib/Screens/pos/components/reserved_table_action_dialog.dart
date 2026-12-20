import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../services/pos/reservation_model.dart';

enum ReservedTableAction {
  seatReservation,
  seatWalkInCancelReservation,
  seatWalkInKeepReservation,
}

Future<ReservedTableAction?> showReservedTableActionDialog({
  required BuildContext context,
  required String tableName,
  required TableReservation? hold,
}) async {
  final tableHeading = TableReservation.formatTableHeading(tableName);
  if (hold == null) {
    // Hold is inactive or manual marker
    return showDialog<ReservedTableAction>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.info_outline_rounded, color: Colors.orange[800]),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tableHeading,
                style: GoogleFonts.outfit(fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: Text(
          '$tableHeading was marked reserved, but no active reservation was found.\n\nUse this table for a walk-in guest?',
          style: GoogleFonts.inter(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text('Cancel', style: TextStyle(color: Colors.grey[600])),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(
              ctx,
              ReservedTableAction.seatWalkInKeepReservation,
            ),
            child: const Text('Use for Walk-in'),
          ),
        ],
      ),
    );
  }

  // Active reservation hold found
  return showDialog<ReservedTableAction>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Row(
        children: [
          Icon(Icons.event_seat_rounded, color: Colors.orange[800], size: 24),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$tableHeading is Reserved',
              style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Details Card
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.person_rounded, size: 18, color: Colors.orange),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          hold.customerName,
                          style: GoogleFonts.inter(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (hold.customerPhone != null &&
                      hold.customerPhone!.trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(Icons.phone_rounded, size: 16, color: Colors.grey[600]),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            hold.customerPhone!,
                            style: GoogleFonts.inter(fontSize: 13, color: Colors.grey[700]),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (hold.effectiveTableIds.length > 1) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Icon(Icons.layers_rounded, size: 16, color: Colors.orange[700]),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Combined Tables: ${hold.effectiveTableNames.isNotEmpty ? hold.effectiveTableNames.join(' + ') : hold.tableName}',
                            style: GoogleFonts.inter(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.orange[900],
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(Icons.people_outline_rounded,
                          size: 16, color: Colors.grey[600]),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Party of ${hold.partySize}',
                          style: GoogleFonts.inter(fontSize: 13, color: Colors.grey[700]),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Icon(Icons.access_time_rounded,
                          size: 16, color: Colors.grey[600]),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          hold.timeDisplay,
                          style: GoogleFonts.inter(fontSize: 13, color: Colors.grey[700]),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  if (hold.notes != null && hold.notes!.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Note: ${hold.notes}',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                        color: Colors.grey[600],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Who is being seated at this table?',
              style: GoogleFonts.inter(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            const SizedBox(height: 12),

            // Action 1: Seat Reservation Customer
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2E7D32),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () =>
                    Navigator.pop(ctx, ReservedTableAction.seatReservation),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle_outline, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Seat Reservation (${hold.customerName})',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          Text(
                            'Customer has arrived • Start dining session',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11,
                                color: Colors.white.withValues(alpha: 0.85)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),

            // Action 2: Seat Walk-In (Override)
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.orange[900],
                  side: BorderSide(color: Colors.orange.shade300),
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () async {
                  // Secondary choice: Cancel or Keep reservation
                  final walkInChoice = await showDialog<ReservedTableAction>(
                    context: ctx,
                    builder: (subCtx) => AlertDialog(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                      title: Text(
                        'Walk-In Override',
                        style: GoogleFonts.outfit(fontWeight: FontWeight.bold),
                      ),
                      content: Text(
                        'Keep ${hold.customerName}\'s reservation or cancel it?',
                        style: GoogleFonts.inter(),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(subCtx, null),
                          child: const Text('Back'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(
                            subCtx,
                            ReservedTableAction.seatWalkInKeepReservation,
                          ),
                          child: const Text('Keep Reservation'),
                        ),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red[700],
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => Navigator.pop(
                            subCtx,
                            ReservedTableAction.seatWalkInCancelReservation,
                          ),
                          child: const Text('Cancel Reservation'),
                        ),
                      ],
                    ),
                  );
                  if (walkInChoice != null && ctx.mounted) {
                    Navigator.pop(ctx, walkInChoice);
                  }
                },
                child: Row(
                  children: [
                    const Icon(Icons.person_add_alt_1_rounded, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Seat Walk-In Guest (Override)',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          Text(
                            'Give table to a different customer',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: Colors.grey[700]),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, null),
          child: Text('Close', style: TextStyle(color: Colors.grey[600])),
        ),
      ],
    ),
  );
}
