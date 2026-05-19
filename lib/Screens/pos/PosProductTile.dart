// lib/Screens/pos/PosProductTile.dart
// Reusable product card for the POS grid

import 'package:flutter/material.dart';

import '../../theme/app_theme_tokens.dart';

class PosProductTile extends StatelessWidget {
  final String name;
  final double price;
  final int? sortOrder;
  final String? imageUrl;
  final bool isAvailable;
  final bool disableTapWhenUnavailable;
  final String unavailableLabel;
  final String? unavailableReason;
  final Color? chinColor;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const PosProductTile({
    super.key,
    required this.name,
    required this.price,
    this.sortOrder,
    this.imageUrl,
    this.isAvailable = true,
    this.disableTapWhenUnavailable = true,
    this.unavailableLabel = 'Unavailable',
    this.unavailableReason,
    this.chinColor,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    final isDark = theme.brightness == Brightness.dark;
    final innerBg = colors.surfaceSubtle;
    final glassBorder = colors.border;

    return LayoutBuilder(
      builder: (context, constraints) {
        final dense = constraints.maxWidth < 170;
        final radius = dense ? 14.0 : 16.0;
        final labelMaxWidth =
            (constraints.maxWidth.isFinite ? constraints.maxWidth - 24 : 120)
                .clamp(76.0, 150.0)
                .toDouble();

        return Tooltip(
          message: !isAvailable && unavailableReason != null
              ? unavailableReason!
              : (isAvailable && onLongPress != null
                  ? 'Hold for bulk order'
                  : ''),
          waitDuration: const Duration(seconds: 1),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: (isAvailable || !disableTapWhenUnavailable) ? onTap : null,
              onLongPress: isAvailable ? onLongPress : null,
              borderRadius: BorderRadius.circular(radius),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                decoration: BoxDecoration(
                  color: isAvailable
                      ? innerBg
                      : innerBg.withValues(alpha: isDark ? 0.55 : 0.68),
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: glassBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        dense ? 10 : 16,
                        dense ? 12 : 16,
                        dense ? 10 : 16,
                        dense ? 16 : 20,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Container(
                              alignment: Alignment.center,
                              child: Text(
                                name,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: dense ? 14 : 16,
                                  fontWeight: FontWeight.w700,
                                  color: isAvailable
                                      ? colors.textPrimary
                                      : theme.disabledColor,
                                  height: 1.25,
                                ),
                                maxLines: dense ? 2 : 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (chinColor != null)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: Container(
                          height: 4,
                          color: isAvailable
                              ? chinColor
                              : chinColor!.withValues(alpha: 0.3),
                        ),
                      ),
                    if (!isAvailable)
                      Positioned.fill(
                        child: Container(
                          decoration: BoxDecoration(
                            color: colors.surface.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(radius),
                          ),
                          child: Center(
                            child: Container(
                              constraints:
                                  BoxConstraints(maxWidth: labelMaxWidth),
                              padding: EdgeInsets.symmetric(
                                horizontal: dense ? 9 : 12,
                                vertical: dense ? 5 : 6,
                              ),
                              decoration: BoxDecoration(
                                color: colors.danger.withValues(alpha: 0.92),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                unavailableLabel,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color:
                                      AppThemeColors.readableOn(colors.danger),
                                  fontSize: dense ? 10 : 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (sortOrder != null)
                      Positioned(
                        top: dense ? 6 : 8,
                        left: dense ? 6 : 8,
                        child: Container(
                          constraints:
                              BoxConstraints(maxWidth: dense ? 48 : 56),
                          padding: EdgeInsets.symmetric(
                            horizontal: dense ? 6 : 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: colors.primary.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: AppThemeColors.readableOn(colors.primary)
                                  .withValues(alpha: 0.22),
                            ),
                          ),
                          child: Text(
                            '$sortOrder',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppThemeColors.readableOn(colors.primary),
                              fontSize: dense ? 9 : 10,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
