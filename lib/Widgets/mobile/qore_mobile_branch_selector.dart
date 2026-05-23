import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../main.dart';
import '../../theme/app_theme_tokens.dart';
import '../BranchFilterService.dart';
import 'qore_mobile_components.dart';

class QoreMobileBranchSelector extends StatefulWidget {
  const QoreMobileBranchSelector({
    super.key,
    this.allowAllBranches = true,
    this.compact = true,
    this.margin = EdgeInsets.zero,
  });

  final bool allowAllBranches;
  final bool compact;
  final EdgeInsetsGeometry margin;

  @override
  State<QoreMobileBranchSelector> createState() =>
      _QoreMobileBranchSelectorState();
}

class _QoreMobileBranchSelectorState extends State<QoreMobileBranchSelector> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = context.read<UserScopeService>();
    if (scope.branchIds.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<BranchFilterService>().loadBranchNames(scope.branchIds);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = scope.branchIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);

    if (branchIds.length <= 1) return const SizedBox.shrink();

    final selected = branchFilter.effectiveSelectedBranchId(branchIds);
    final label = selected == null
        ? (widget.allowAllBranches ? 'All branches' : 'Select branch')
        : branchFilter.getBranchName(selected);
    final colors = context.appColors;

    return Padding(
      padding: widget.margin,
      child: OutlinedButton.icon(
        onPressed: () => _showBranchSheet(context, branchIds),
        icon: const Icon(Icons.storefront_rounded, size: 18),
        label: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: widget.compact ? 130 : 220),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: selected == null && !widget.allowAllBranches
              ? colors.warning
              : colors.primary,
          side: BorderSide(
            color: selected == null && !widget.allowAllBranches
                ? colors.warning.withValues(alpha: 0.45)
                : colors.primary.withValues(alpha: 0.35),
          ),
          backgroundColor: colors.surface,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
    );
  }

  Future<void> _showBranchSheet(
    BuildContext context,
    List<String> branchIds,
  ) {
    final branchFilter = context.read<BranchFilterService>();
    return showQoreMobileBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final colors = sheetContext.appColors;
        return SafeArea(
          top: false,
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
            children: [
              Text(
                'Select branch',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                widget.allowAllBranches
                    ? 'Choose a location or view all assigned branches.'
                    : 'POS and KDS actions need one concrete branch.',
                style: TextStyle(color: colors.textMuted, fontSize: 13),
              ),
              const SizedBox(height: 14),
              if (widget.allowAllBranches)
                _BranchSheetTile(
                  label: 'All branches',
                  icon: Icons.all_inclusive_rounded,
                  selected: branchFilter.selectedBranchId == null,
                  onTap: () {
                    branchFilter.selectBranch(null);
                    Navigator.of(sheetContext).pop();
                  },
                ),
              for (final branchId in branchIds)
                _BranchSheetTile(
                  label: branchFilter.getBranchName(branchId),
                  subtitle: branchId,
                  icon: Icons.storefront_rounded,
                  selected: branchFilter.selectedBranchId == branchId ||
                      (branchFilter.selectedBranchId == null &&
                          branchIds.length == 1),
                  onTap: () {
                    branchFilter.selectBranch(branchId);
                    Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        );
      },
    );
  }
}

class _BranchSheetTile extends StatelessWidget {
  const _BranchSheetTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final String label;
  final String? subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.10)
            : colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(icon, color: selected ? colors.primary : colors.textMuted),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if ((subtitle ?? '').isNotEmpty)
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(color: colors.textMuted, fontSize: 11),
                        ),
                    ],
                  ),
                ),
                if (selected)
                  Icon(Icons.check_circle_rounded, color: colors.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
