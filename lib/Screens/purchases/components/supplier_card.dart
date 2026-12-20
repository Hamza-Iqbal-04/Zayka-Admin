import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../Models/inventory/supplier.dart';
import '../../../Widgets/AppErrorDialog.dart';
import '../../../services/inventory/purchase_order_service.dart';
import '../../../theme/app_theme_tokens.dart';
import 'package:provider/provider.dart';
import 'supplier_price_list_panel.dart';
import 'supplier_purchase_orders_list.dart';

class SupplierCard extends StatefulWidget {
  final Supplier supplier;
  final List<String> branchIds;
  final VoidCallback onEdit;
  final VoidCallback onEmail;
  final bool initiallyExpanded;

  const SupplierCard({
    super.key,
    required this.supplier,
    required this.branchIds,
    required this.onEdit,
    required this.onEmail,
    this.initiallyExpanded = false,
  });

  @override
  State<SupplierCard> createState() => _SupplierCardState();
}

class _SupplierCardState extends State<SupplierCard> {
  late bool _isExpanded;
  bool _isTogglingStatus = false;

  @override
  void initState() {
    super.initState();
    _isExpanded = widget.initiallyExpanded;
  }

  @override
  void didUpdateWidget(SupplierCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initiallyExpanded != oldWidget.initiallyExpanded) {
      _isExpanded = widget.initiallyExpanded;
    }
  }

  Future<void> _launchUri(Uri? uri, String failureMsg) async {
    if (uri == null) {
      _showError(failureMsg);
      return;
    }
    try {
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        _showError(failureMsg);
      }
    } catch (_) {
      _showError(failureMsg);
    }
  }

  void _showError(String msg) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(msg));
  }

  Future<void> _toggleStatus() async {
    final poService = Provider.of<PurchaseOrderService>(context, listen: false);
    
    if (widget.supplier.isActive) {
      setState(() => _isTogglingStatus = true);
      try {
        final allPos = await poService
            .streamPurchaseOrders(widget.branchIds, supplierId: widget.supplier.id)
            .first
            .timeout(const Duration(seconds: 10));
        final hasPending = allPos.any((po) => po.status != 'received' && po.status != 'cancelled' && po.status != 'deleted');
        
        if (hasPending && mounted) {
          final confirm = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Deactivate Supplier?'),
              content: const Text('This supplier has pending purchase orders. Are you sure you want to deactivate them?'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  style: TextButton.styleFrom(foregroundColor: Colors.red),
                  child: const Text('Deactivate'),
                ),
              ],
            ),
          );
          if (confirm != true) {
            if (mounted) setState(() => _isTogglingStatus = false);
            return;
          }
        }
      } catch (e) {
        _showError('Could not check pending purchase orders right now.');
        if (mounted) setState(() => _isTogglingStatus = false);
        return;
      }
    } else {
      setState(() => _isTogglingStatus = true);
    }

    try {
      await poService.saveSupplier(
        widget.supplier.copyWith(isActive: !widget.supplier.isActive),
      );
    } catch (_) {
      _showError('Could not update supplier status right now.');
    } finally {
      if (mounted) setState(() => _isTogglingStatus = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.supplier;
    final theme = Theme.of(context);
    final colors = context.appColors;
    final primary = colors.primary;
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = colors.surface;
    final glassBorder = colors.border;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: _isExpanded ? primary.withValues(alpha: 0.5) : glassBorder,
          width: _isExpanded ? 1.5 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: _isExpanded
                ? primary.withValues(alpha: isDark ? 0.22 : 0.12)
                : colors.shadow,
            blurRadius: _isExpanded ? 32 : 20,
            spreadRadius: -4,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildAvatar(s),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.companyName,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                          color: colors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      _buildStatusBadge(s.isActive),
                    ],
                  ),
                ),
                _buildActionMenu(s),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              children: [
                _buildInfoRow(
                  Icons.person_outline,
                  s.contactPerson.isEmpty
                      ? 'No contact person'
                      : s.contactPerson,
                ),
                const SizedBox(height: 10),
                _buildInfoRow(
                  Icons.phone_outlined,
                  s.phone.isEmpty ? 'No phone' : s.phone,
                  onTap: s.phone.isEmpty
                      ? null
                      : () => _launchUri(
                          Uri.tryParse(
                            'tel:${s.phone.replaceAll(RegExp(r'[^0-9+]'), '')}',
                          ),
                          'Cannot start call'),
                ),
                const SizedBox(height: 10),
                _buildInfoRow(
                  Icons.email_outlined,
                  s.email.isEmpty ? 'No email' : s.email,
                  onTap: widget.onEmail,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          _buildMetricsSection(s),
          if (!_isExpanded)
            Padding(
              padding: const EdgeInsets.all(20),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => setState(() => _isExpanded = true),
                  icon: const Icon(Icons.price_check_rounded, size: 18),
                  label: const Text('Price List & History'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    foregroundColor: primary,
                    side: BorderSide(color: colors.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ),
          if (_isExpanded) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Divider(height: 32, color: colors.border),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: SupplierPriceListPanel(
                supplier: s,
                branchIds: widget.branchIds,
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'Recent Purchase Orders',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              constraints: const BoxConstraints(maxHeight: 300),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: glassBorder),
              ),
              child: SupplierPurchaseOrdersList(
                supplierId: s.id,
                branchIds: widget.branchIds,
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: TextButton.icon(
                onPressed: () => setState(() => _isExpanded = false),
                icon: const Icon(Icons.keyboard_arrow_up, size: 18),
                label: const Text('Close Details'),
                style: TextButton.styleFrom(foregroundColor: colors.textMuted),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildAvatar(Supplier s) {
    final colors = context.appColors;
    final primary = colors.primary;
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            primary.withValues(alpha: 0.72),
            primary,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: colors.shadow,
            blurRadius: 8,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Center(
        child: Text(
          s.initials,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 20,
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBadge(bool isActive) {
    final colors = context.appColors;
    final statusColor = isActive ? colors.success : colors.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: statusColor.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: statusColor,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            isActive ? 'Active' : 'Inactive',
            style: TextStyle(
              color: statusColor,
              fontSize: 10,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String text, {VoidCallback? onTap}) {
    final colors = context.appColors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Icon(icon, size: 18, color: colors.textMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  color: onTap != null ? colors.primary : colors.textSecondary,
                  fontWeight:
                      onTap != null ? FontWeight.w500 : FontWeight.normal,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (onTap != null)
              Icon(Icons.open_in_new,
                  size: 14, color: colors.primary.withValues(alpha: 0.6)),
          ],
        ),
      ),
    );
  }

  Widget _buildMetricsSection(Supplier s) {
    final colors = context.appColors;
    final ratingText = s.hasReceiptRatings
        ? '${s.ratingAvg.toStringAsFixed(1)}/5'
        : 'Not rated';
    final ratingSubtext = s.hasReceiptRatings
        ? '${s.ratingCount} receipt${s.ratingCount == 1 ? '' : 's'}'
        : 'Receipts only';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      margin: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildMetricItem(
              'Categories',
              s.supplierCategories.isEmpty
                  ? '-'
                  : s.supplierCategories.take(2).join(', '),
            ),
          ),
          Container(width: 1, height: 24, color: colors.border),
          Expanded(
            child: _buildMetricItem('Terms', s.paymentTerms),
          ),
          Container(width: 1, height: 24, color: colors.border),
          Expanded(
            child: _buildRatingMetric(ratingText, ratingSubtext),
          ),
        ],
      ),
    );
  }

  Widget _buildRatingMetric(String value, String label) {
    final colors = context.appColors;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.star_rounded, color: colors.warning, size: 16),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          label.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 9,
            color: colors.textMuted,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildMetricItem(String label, String value) {
    final colors = context.appColors;
    return Column(
      children: [
        Text(
          label.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10,
            color: colors.textMuted,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: colors.textPrimary,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Widget _buildActionMenu(Supplier s) {
    final colors = context.appColors;
    return PopupMenuButton<String>(
      enabled: !_isTogglingStatus,
      icon: _isTogglingStatus
          ? SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.primary,
              ),
            )
          : Icon(Icons.more_vert, color: colors.textMuted),
      onSelected: (val) {
        if (val == 'priceList') setState(() => _isExpanded = true);
        if (val == 'edit') widget.onEdit();
        if (val == 'email') widget.onEmail();
        if (val == 'status') _toggleStatus();
      },
      itemBuilder: (ctx) => [
        const PopupMenuItem(value: 'priceList', child: Text('Price List')),
        const PopupMenuItem(value: 'email', child: Text('Email Supplier')),
        const PopupMenuItem(value: 'edit', child: Text('Edit Profile')),
        PopupMenuItem(
          value: 'status',
          child: Text(s.isActive ? 'Deactivate' : 'Activate'),
        ),
      ],
    );
  }
}
