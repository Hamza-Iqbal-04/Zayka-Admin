import 'package:flutter/material.dart';
import '../../Models/industry_model.dart';
import '../../theme/app_theme_tokens.dart';
import 'package:provider/provider.dart';

class IndustryPickerWidget extends StatelessWidget {
  final IndustryType selected;
  final ValueChanged<IndustryType> onChanged;
  final bool showCapabilities;
  final bool compact;

  const IndustryPickerWidget({
    Key? key,
    required this.selected,
    required this.onChanged,
    this.showCapabilities = false,
    this.compact = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return _buildCompact(context);
    }
    return _buildFullGrid(context);
  }

  Widget _buildCompact(BuildContext context) {
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${selected.emoji} ${selected.label}',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: () => _showPickerSheet(context),
                icon: const Icon(Icons.swap_horiz, size: 16),
                label: const Text('Change Industry'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
          if (showCapabilities) ...[
            const SizedBox(height: 12),
            _buildCapabilitiesRow(context, selected),
          ]
        ],
      ),
    );
  }

  Widget _buildFullGrid(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = constraints.maxWidth > 600 ? 2 : 1;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            childAspectRatio: 3.5,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemCount: IndustryType.values.length,
          itemBuilder: (context, index) {
            final type = IndustryType.values[index];
            final isSelected = selected == type;
            return _buildIndustryTile(context, type, isSelected);
          },
        );
      },
    );
  }

  Widget _buildIndustryTile(BuildContext context, IndustryType type, bool isSelected) {
    final colors = context.appColors;
    return InkWell(
      onTap: () => onChanged(type),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected ? colors.primary.withOpacity(0.1) : colors.surfaceSubtle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? colors.primary : colors.border,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Text(type.emoji, style: const TextStyle(fontSize: 28)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    type.label,
                    style: TextStyle(
                      color: isSelected ? colors.primary : colors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    type.description,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 11,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (isSelected)
              Icon(Icons.check_circle, color: colors.primary)
          ],
        ),
      ),
    );
  }

  void _showPickerSheet(BuildContext context) {
    final colors = context.appColors;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(context).size.height * 0.7,
        decoration: BoxDecoration(
          color: colors.surfaceRaised,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                children: [
                  const Icon(Icons.storefront, size: 24),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Select Business Industry',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  )
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.all(20),
                itemCount: IndustryType.values.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (ctx, index) {
                  final type = IndustryType.values[index];
                  final isSelected = selected == type;
                  return InkWell(
                    onTap: () {
                      onChanged(type);
                      Navigator.pop(ctx);
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: isSelected ? colors.primary.withOpacity(0.08) : colors.surfaceSubtle,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isSelected ? colors.primary.withOpacity(0.5) : colors.border,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(type.emoji, style: const TextStyle(fontSize: 24)),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  type.label,
                                  style: TextStyle(
                                    color: isSelected ? colors.primary : colors.textPrimary,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                              if (isSelected)
                                Icon(Icons.check_circle, color: colors.primary)
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            type.description,
                            style: TextStyle(color: colors.textSecondary, fontSize: 13),
                          ),
                          if (showCapabilities) ...[
                            const SizedBox(height: 12),
                            _buildCapabilitiesRow(context, type),
                          ]
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCapabilitiesRow(BuildContext context, IndustryType type) {
    final colors = context.appColors;
    
    Widget buildChip(String label, bool isSupported) {
      if (!isSupported) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.only(right: 8, bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: colors.success.withOpacity(0.1),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colors.success.withOpacity(0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check, size: 12, color: colors.success),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: colors.success,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    return Wrap(
      children: [
        buildChip('Dine-in', type.supportsDineIn),
        buildChip('Delivery', type.supportsDelivery),
        buildChip('KDS', type.supportsKDS),
        buildChip('QR Ordering', type.supportsQrOrdering),
        buildChip('Floor Plan', type.supportsFloorPlan),
        buildChip('Aggregators', type.supportsAggregators),
        buildChip('Recipes', type.supportsRecipes),
      ],
    );
  }
}
