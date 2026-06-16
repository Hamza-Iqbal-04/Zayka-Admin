import 'package:flutter/material.dart';

import '../theme/app_theme_tokens.dart';

class QoreLargeSegmentedTabs extends StatelessWidget {
  const QoreLargeSegmentedTabs({
    super.key,
    required this.selectedIndex,
    required this.labels,
    required this.onSelected,
    this.icons,
    this.margin = EdgeInsets.zero,
    this.compact = false,
  })  : assert(labels.length > 0),
        assert(icons == null || icons.length == labels.length);

  final int selectedIndex;
  final List<String> labels;
  final List<IconData>? icons;
  final ValueChanged<int> onSelected;
  final EdgeInsetsGeometry margin;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      margin: margin,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          for (var index = 0; index < labels.length; index++) ...[
            if (index > 0) const SizedBox(width: 4),
            Expanded(
              child: _QoreLargeSegmentedTab(
                label: labels[index],
                icon: icons == null ? null : icons![index],
                selected: index == selectedIndex,
                compact: compact,
                onTap: () => onSelected(index),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class QoreLargeTabControllerBar extends StatelessWidget {
  const QoreLargeTabControllerBar({
    super.key,
    required this.controller,
    required this.labels,
    this.icons,
    this.margin = EdgeInsets.zero,
    this.compact = false,
  })  : assert(labels.length > 0),
        assert(icons == null || icons.length == labels.length);

  final TabController controller;
  final List<String> labels;
  final List<IconData>? icons;
  final EdgeInsetsGeometry margin;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final selectedIndex =
            controller.index.clamp(0, labels.length - 1).toInt();
        return QoreLargeSegmentedTabs(
          selectedIndex: selectedIndex,
          labels: labels,
          icons: icons,
          margin: margin,
          compact: compact,
          onSelected: (index) {
            if (index == controller.index) return;
            controller.animateTo(index);
          },
        );
      },
    );
  }
}

class _QoreLargeSegmentedTab extends StatelessWidget {
  const _QoreLargeSegmentedTab({
    required this.label,
    required this.selected,
    required this.compact,
    required this.onTap,
    this.icon,
  });

  final String label;
  final IconData? icon;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: selected ? colors.primary : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 12,
              vertical: compact ? 10 : 12,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: compact ? 15 : 16,
                    color: selected ? Colors.white : colors.textSecondary,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label.toUpperCase(),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Colors.white : colors.textSecondary,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      fontSize: compact ? 12 : 13,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
