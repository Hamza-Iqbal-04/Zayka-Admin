import 'package:flutter/material.dart';
import '../../../Models/inventory/supplier.dart';
import '../../../theme/app_theme_tokens.dart';

class SupplierQuickGrid extends StatelessWidget {
  final List<Supplier> suppliers;
  final Function(Supplier) onCreatePO;
  final Function(Supplier) onViewSupplier;
  final Function(Supplier) onPriceList;
  final Function(Supplier) onCall;
  final Function(Supplier) onEmail;
  final String createLabel;

  const SupplierQuickGrid({
    super.key,
    required this.suppliers,
    required this.onCreatePO,
    required this.onViewSupplier,
    required this.onPriceList,
    required this.onCall,
    required this.onEmail,
    this.createLabel = 'Order',
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (suppliers.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text(
            'No active suppliers found.',
            style: TextStyle(
                color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
                fontSize: 14),
          ),
        ),
      );
    }

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 380,
        mainAxisExtent: 180,
        crossAxisSpacing: 20,
        mainAxisSpacing: 20,
      ),
      itemCount: suppliers.length > 3 ? 3 : suppliers.length,
      itemBuilder: (context, index) {
        final supplier = suppliers[index];
        return _SupplierQuickCard(
          supplier: supplier,
          onCreatePO: () => onCreatePO(supplier),
          onView: () => onViewSupplier(supplier),
          onPriceList: () => onPriceList(supplier),
          onCall: () => onCall(supplier),
          onEmail: () => onEmail(supplier),
          createLabel: createLabel,
        );
      },
    );
  }
}

class _SupplierQuickCard extends StatelessWidget {
  final Supplier supplier;
  final VoidCallback onCreatePO;
  final VoidCallback onView;
  final VoidCallback onPriceList;
  final VoidCallback onCall;
  final VoidCallback onEmail;
  final String createLabel;

  const _SupplierQuickCard({
    required this.supplier,
    required this.onCreatePO,
    required this.onView,
    required this.onPriceList,
    required this.onCall,
    required this.onEmail,
    required this.createLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.appColors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 24, y: 8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Text(
                  supplier.initials,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      supplier.companyName,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: supplier.isActive ? Colors.green : colors.textMuted,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          supplier.isActive ? 'Active' : 'Inactive',
                          style: TextStyle(
                              fontSize: 12,
                              color: theme.textTheme.bodyMedium?.color
                                  ?.withOpacity(0.5)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              _MoreActionsMenu(
                onCreatePO: onCreatePO,
                onView: onView,
                onPriceList: onPriceList,
                onCall: onCall,
                onEmail: onEmail,
                createLabel: createLabel,
                hasPhone: supplier.phone.isNotEmpty,
                hasEmail: true,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Text(
              supplier.notes.isNotEmpty
                  ? supplier.notes
                  : 'Standard supply terms apply.',
              style: TextStyle(
                  fontSize: 13,
                  color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
                  height: 1.4),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _QuickActionButton(
                  icon: Icons.add_circle_outline,
                  label: createLabel,
                  onTap: onCreatePO,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _QuickActionButton(
                  icon: Icons.price_check_rounded,
                  label: 'Prices',
                  onTap: onPriceList,
                  color: colors.primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MoreActionsMenu extends StatelessWidget {
  final VoidCallback onCreatePO;
  final VoidCallback onView;
  final VoidCallback onPriceList;
  final VoidCallback onCall;
  final VoidCallback onEmail;
  final String createLabel;
  final bool hasPhone;
  final bool hasEmail;

  const _MoreActionsMenu({
    required this.onCreatePO,
    required this.onView,
    required this.onPriceList,
    required this.onCall,
    required this.onEmail,
    required this.createLabel,
    required this.hasPhone,
    required this.hasEmail,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_horiz,
          color: theme.textTheme.bodyMedium?.color?.withOpacity(0.6)),
      padding: EdgeInsets.zero,
      onSelected: (val) {
        if (val == 'po') onCreatePO();
        if (val == 'view') onView();
        if (val == 'prices') onPriceList();
        if (val == 'call') onCall();
        if (val == 'email') onEmail();
      },
      itemBuilder: (context) => [
        PopupMenuItem(value: 'po', child: Text('Create $createLabel')),
        const PopupMenuItem(value: 'prices', child: Text('Price List')),
        const PopupMenuItem(value: 'view', child: Text('View Details')),
        if (hasPhone)
          const PopupMenuItem(value: 'call', child: Text('Call Supplier')),
        if (hasEmail)
          const PopupMenuItem(value: 'email', child: Text('Email Supplier')),
      ],
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color color;

  const _QuickActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: color.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withOpacity(0.15)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
