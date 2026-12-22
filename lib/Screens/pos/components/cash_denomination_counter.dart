// lib/Screens/pos/components/cash_denomination_counter.dart
// Touch-first QAR note/coin denomination counter for POS Register Opening & Blind Closing.

import 'package:flutter/material.dart';

import '../../../Models/pos/cash_denomination_breakdown.dart';
import '../../../constants.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../utils/currency_formatter.dart';

class CashDenominationCounter extends StatelessWidget {
  final CashDenominationBreakdown breakdown;
  final double? selectedDenomination;
  final ValueChanged<double> onSelectDenomination;
  final ValueChanged<CashDenominationBreakdown> onChanged;
  final bool compact;

  const CashDenominationCounter({
    super.key,
    required this.breakdown,
    required this.selectedDenomination,
    required this.onSelectDenomination,
    required this.onChanged,
    this.compact = true,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final currency = AppConstants.currencySymbol.trim();
    final entries = breakdown.orderedEntries;
    final rowPadV = compact ? 5.0 : 8.0;

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(13)),
              border: Border(bottom: BorderSide(color: colors.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Text(
                    'NOTE ($currency)',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: colors.textMuted,
                    ),
                  ),
                ),
                Expanded(
                  flex: 5,
                  child: Text(
                    'COUNT',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: colors.textMuted,
                    ),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: Text(
                    'TOTAL',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: colors.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Rows
          for (final entry in entries) ...[
            Builder(
              builder: (_) {
                final denom = entry.key;
                final qty = entry.value;
                final isSelected = selectedDenomination != null &&
                    (selectedDenomination! - denom).abs() < 0.0001;
                final lineTotal = breakdown.lineTotal(denom);
                return InkWell(
                  onTap: () => onSelectDenomination(denom),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: rowPadV,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? colors.primary.withValues(alpha: 0.10)
                          : Colors.transparent,
                      border: Border(
                        bottom: BorderSide(
                          color: colors.border.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        // Denomination label
                        Expanded(
                          flex: 3,
                          child: Row(
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: isSelected
                                      ? colors.primary
                                      : (denom >= 1
                                          ? colors.textMuted
                                              .withValues(alpha: 0.35)
                                          : colors.warning
                                              .withValues(alpha: 0.6)),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                CashDenominationBreakdown.labelFor(denom),
                                style: TextStyle(
                                  fontSize: compact ? 13 : 14,
                                  fontWeight: isSelected
                                      ? FontWeight.w900
                                      : FontWeight.w700,
                                  color: isSelected
                                      ? colors.primary
                                      : colors.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        // - / qty / +
                        Expanded(
                          flex: 5,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _StepButton(
                                icon: Icons.remove,
                                onTap: qty > 0
                                    ? () {
                                        onSelectDenomination(denom);
                                        onChanged(breakdown.copyWithCount(
                                            denom, qty - 1));
                                      }
                                    : null,
                                colors: colors,
                                compact: compact,
                              ),
                              GestureDetector(
                                onTap: () => onSelectDenomination(denom),
                                child: Container(
                                  constraints:
                                      const BoxConstraints(minWidth: 42),
                                  margin:
                                      const EdgeInsets.symmetric(horizontal: 5),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? colors.surface
                                        : colors.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: isSelected
                                          ? colors.primary
                                          : colors.border,
                                      width: isSelected ? 1.5 : 1.0,
                                    ),
                                  ),
                                  child: Text(
                                    '$qty',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: compact ? 13 : 14,
                                      fontWeight: FontWeight.w800,
                                      color: qty > 0
                                          ? colors.textPrimary
                                          : colors.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                              _StepButton(
                                icon: Icons.add,
                                onTap: () {
                                  onSelectDenomination(denom);
                                  onChanged(
                                      breakdown.copyWithCount(denom, qty + 1));
                                },
                                colors: colors,
                                compact: compact,
                              ),
                            ],
                          ),
                        ),
                        // Line total
                        Expanded(
                          flex: 4,
                          child: Text(
                            lineTotal > 0
                                ? lineTotal.toStringAsFixed(2)
                                : '—',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontSize: compact ? 12.5 : 13.5,
                              fontWeight: qty > 0
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: qty > 0
                                  ? colors.textPrimary
                                  : colors.textMuted,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
          // Footer total
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(13)),
            ),
            child: Row(
              children: [
                Text(
                  '${breakdown.totalPieces} pcs',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                if (breakdown.totalPieces > 0)
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => onChanged(CashDenominationBreakdown.empty()),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      child: Text(
                        'Clear',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: colors.danger,
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                Text(
                  'Total: ',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
                Text(
                  CurrencyFormatter.format(breakdown.grandTotal),
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w900,
                    color: colors.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final AppThemeColors colors;
  final bool compact;

  const _StepButton({
    required this.icon,
    required this.onTap,
    required this.colors,
    required this.compact,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final size = compact ? 26.0 : 30.0;
    return Material(
      color: enabled
          ? colors.surface
          : colors.surfaceSubtle.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: enabled
                  ? colors.borderStrong
                  : colors.border.withValues(alpha: 0.5),
            ),
          ),
          child: Icon(
            icon,
            size: compact ? 14 : 16,
            color: enabled
                ? colors.textPrimary
                : colors.textMuted.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
  }
}
