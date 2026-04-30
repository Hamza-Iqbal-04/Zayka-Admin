import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../Models/inventory/supplier.dart';
import '../../../services/inventory/PurchaseOrderService.dart';
import 'package:provider/provider.dart';
import 'supplier_purchase_orders_list.dart';

class SupplierCard extends StatefulWidget {
  final Supplier supplier;
  final List<String> branchIds;
  final VoidCallback onEdit;
  final bool initiallyExpanded;

  const SupplierCard({
    super.key,
    required this.supplier,
    required this.branchIds,
    required this.onEdit,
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

  Future<void> _launchUri(Uri uri, String failureMsg) async {
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
      } else {
        _showError(failureMsg);
      }
    } catch (e) {
      _showError(failureMsg);
    }
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red),
    );
  }

  Future<void> _toggleStatus() async {
    setState(() => _isTogglingStatus = true);
    try {
      final poService = Provider.of<PurchaseOrderService>(context, listen: false);
      await poService.saveSupplier(widget.supplier.copyWith(isActive: !widget.supplier.isActive));
    } catch (e) {
      _showError('Failed to update status: $e');
    } finally {
      if (mounted) setState(() => _isTogglingStatus = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.supplier;
    final theme = Theme.of(context);

    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF1D1B26).withOpacity(0.85) : Colors.white;
    final glassBorder = isDark ? const Color(0xFF4A4452).withOpacity(0.15) : Colors.black.withOpacity(0.06);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: _isExpanded ? const Color(0xFF4A148C).withOpacity(0.5) : glassBorder,
          width: _isExpanded ? 1.5 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: _isExpanded
                ? const Color(0xFF4A148C).withOpacity(isDark ? 0.2 : 0.1)
                : (isDark ? const Color(0xFF4A148C).withOpacity(0.12) : Colors.black.withOpacity(0.05)),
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
                _buildAvatar(s, theme),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.companyName,
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: theme.textTheme.bodyLarge?.color),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      _buildStatusBadge(s.isActive, theme),
                    ],
                  ),
                ),
                _buildActionMenu(s, theme),
              ],
            ),
          ),
          
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              children: [
                _buildInfoRow(Icons.person_outline, s.contactPerson.isEmpty ? 'No contact person' : s.contactPerson, theme),
                const SizedBox(height: 10),
                _buildInfoRow(
                  Icons.phone_outlined,
                  s.phone.isEmpty ? 'No phone' : s.phone,
                  theme,
                  onTap: s.phone.isEmpty ? null : () => _launchUri(Uri.parse('tel:${s.phone}'), 'Cannot start call'),
                ),
                const SizedBox(height: 10),
                _buildInfoRow(
                  Icons.email_outlined,
                  s.email.isEmpty ? 'No email' : s.email,
                  theme,
                  onTap: s.email.isEmpty ? null : () => _launchUri(Uri.parse('mailto:${s.email}'), 'Cannot open email'),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),
          _buildMetricsSection(s, theme),

          if (!_isExpanded)
            Padding(
              padding: const EdgeInsets.all(20),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => setState(() => _isExpanded = true),
                  icon: const Icon(Icons.receipt_long_outlined, size: 18),
                  label: const Text('View Purchase History'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    foregroundColor: const Color(0xFF4A148C),
                    side: BorderSide(color: theme.dividerColor),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
            ),

          if (_isExpanded) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Divider(height: 32, color: theme.dividerColor),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'Recent Purchase Orders',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: theme.textTheme.bodyLarge?.color),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              constraints: const BoxConstraints(maxHeight: 300),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF13111C).withOpacity(0.6) : const Color(0xFFF9FAFB),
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
                label: const Text('Close History'),
                style: TextButton.styleFrom(foregroundColor: theme.textTheme.bodyMedium?.color?.withOpacity(0.6)),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildAvatar(Supplier s, ThemeData theme) {
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [const Color(0xFF4A148C).withOpacity(0.8), const Color(0xFF4A148C)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(color: const Color(0xFF4A148C).withOpacity(0.2), blurRadius: 8, offset: const Offset(0, 4)),
        ],
      ),
      child: Center(
        child: Text(
          s.initials,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 20),
        ),
      ),
    );
  }

  Widget _buildStatusBadge(bool isActive, ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isActive ? Colors.green.withOpacity(0.1) : theme.dividerColor.withOpacity(0.1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isActive ? Colors.green : Colors.grey,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            isActive ? 'Active' : 'Inactive',
            style: TextStyle(
              color: isActive ? Colors.green : theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
              fontSize: 10,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String text, ThemeData theme, {VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Icon(icon, size: 18, color: theme.textTheme.bodyMedium?.color?.withOpacity(0.4)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  color: onTap != null ? const Color(0xFF4A148C) : theme.textTheme.bodyMedium?.color?.withOpacity(0.6),
                  fontWeight: onTap != null ? FontWeight.w500 : FontWeight.normal,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (onTap != null)
              Icon(Icons.open_in_new, size: 14, color: const Color(0xFF4A148C).withOpacity(0.5)),
          ],
        ),
      ),
    );
  }

  Widget _buildMetricsSection(Supplier s, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      margin: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF13111C).withOpacity(0.5) : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? const Color(0xFF4A4452).withOpacity(0.15) : Colors.black.withOpacity(0.06),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildMetricItem('Categories', s.supplierCategories.isEmpty ? '-' : s.supplierCategories.take(2).join(', '), theme),
          ),
          Container(width: 1, height: 24, color: theme.dividerColor),
          Expanded(
            child: _buildMetricItem('Terms', s.paymentTerms, theme),
          ),
          Container(width: 1, height: 24, color: theme.dividerColor),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.star, color: Colors.amber, size: 16),
                const SizedBox(width: 4),
                Text(s.rating.toString(), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: theme.textTheme.bodyLarge?.color)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricItem(String label, String value, ThemeData theme) {
    return Column(
      children: [
        Text(label.toUpperCase(), style: TextStyle(fontSize: 10, color: theme.textTheme.bodyMedium?.color?.withOpacity(0.4), fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(value, style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: theme.textTheme.bodyLarge?.color), maxLines: 1, overflow: TextOverflow.ellipsis),
      ],
    );
  }

  Widget _buildActionMenu(Supplier s, ThemeData theme) {
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_vert, color: theme.textTheme.bodyMedium?.color?.withOpacity(0.4)),
      onSelected: (val) {
        if (val == 'edit') widget.onEdit();
        if (val == 'status') _toggleStatus();
      },
      itemBuilder: (ctx) => [
        const PopupMenuItem(value: 'edit', child: Text('Edit Profile')),
        PopupMenuItem(value: 'status', child: Text(s.isActive ? 'Deactivate' : 'Activate')),
      ],
    );
  }
}
