import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/aggregators/aggregator_controls_service.dart';

/// Opens the Item 86 Omnichannel Availability Sheet for a menu item.
void showItem86Sheet({
  required BuildContext context,
  required String itemId,
  required Map<String, dynamic> itemData,
  required String branchId,
}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Item86Sheet(
      itemId: itemId,
      initialData: itemData,
      branchId: branchId,
    ),
  );
}

class Item86Sheet extends StatefulWidget {
  final String itemId;
  final Map<String, dynamic> initialData;
  final String branchId;

  const Item86Sheet({
    super.key,
    required this.itemId,
    required this.initialData,
    required this.branchId,
  });

  @override
  State<Item86Sheet> createState() => _Item86SheetState();
}

class _Item86SheetState extends State<Item86Sheet> {
  final AggregatorControlsService _controlsService = AggregatorControlsService();

  late Map<String, bool> _channelAvailability;
  final Map<String, bool> _channelLoading = {};
  bool _masterLoading = false;

  @override
  void initState() {
    super.initState();
    final rawAvail = widget.initialData['channelAvailability'] as Map<String, dynamic>? ?? {};
    final isAvailableBase = widget.initialData['isAvailable'] != false;

    _channelAvailability = {
      'pos': rawAvail['pos'] ?? isAvailableBase,
      'web': rawAvail['web'] ?? isAvailableBase,
      'talabat': rawAvail['talabat'] ?? isAvailableBase,
      'keeta': rawAvail['keeta'] ?? isAvailableBase,
      'snoonu': rawAvail['snoonu'] ?? isAvailableBase,
    };
  }

  bool get _allChannelsEnabled =>
      _channelAvailability.values.every((v) => v == true);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF242528) : Colors.white;

    final name = widget.initialData['name'] ?? 'Menu Item';
    final imageUrl = widget.initialData['imageUrl'] as String?;

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 12,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Drag handle
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade400,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Header with Dish info
          Row(
            children: [
              if (imageUrl != null && imageUrl.isNotEmpty)
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.network(
                    imageUrl,
                    width: 48,
                    height: 48,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const Icon(Icons.fastfood, size: 36),
                  ),
                )
              else
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: Colors.amber.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.fastfood, color: Colors.amber),
                ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: GoogleFonts.outfit(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: theme.textTheme.bodyLarge?.color,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      'Omnichannel Availability (86 Item)',
                      style: GoogleFonts.outfit(
                        fontSize: 12,
                        color: Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // Master Toggle Card
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: _allChannelsEnabled
                  ? Colors.green.withOpacity(0.1)
                  : Colors.orange.withOpacity(0.1),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: _allChannelsEnabled ? Colors.green.shade400 : Colors.orange.shade400,
                width: 1.2,
              ),
            ),
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(
                'All Channels Available',
                style: GoogleFonts.outfit(
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                  color: _allChannelsEnabled ? Colors.green.shade700 : Colors.orange.shade800,
                ),
              ),
              subtitle: Text(
                _allChannelsEnabled
                    ? 'Item is available across all ordering channels'
                    : 'Item is disabled on one or more channels',
                style: GoogleFonts.outfit(fontSize: 12, color: Colors.grey.shade600),
              ),
              value: _allChannelsEnabled,
              onChanged: _masterLoading
                  ? null
                  : (newVal) => _toggleAllChannels(newVal),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            'Channel-Specific Controls',
            style: GoogleFonts.outfit(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.grey,
            ),
          ),
          const SizedBox(height: 8),

          _buildChannelTile(
            key: 'pos',
            label: 'POS (In-Store Dine-in / Takeaway)',
            icon: Icons.point_of_sale_rounded,
            color: Colors.blue,
          ),
          _buildChannelTile(
            key: 'web',
            label: 'Direct Web & Mobile App',
            icon: Icons.language_rounded,
            color: Colors.teal,
          ),
          _buildChannelTile(
            key: 'talabat',
            label: 'Talabat (Delivery Hero)',
            icon: Icons.delivery_dining_rounded,
            color: Colors.orange,
            syncBadge: 'Live API Sync',
          ),
          _buildChannelTile(
            key: 'keeta',
            label: 'Keeta',
            icon: Icons.shopping_bag_outlined,
            color: Colors.amber.shade800,
            syncBadge: 'Live API Sync',
          ),
          _buildChannelTile(
            key: 'snoonu',
            label: 'Snoonu',
            icon: Icons.storefront_rounded,
            color: Colors.red,
            syncBadge: 'Portal Reminder',
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _buildChannelTile({
    required String key,
    required String label,
    required IconData icon,
    required Color color,
    String? syncBadge,
  }) {
    final isEnabled = _channelAvailability[key] ?? true;
    final isLoading = _channelLoading[key] == true;

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: color, size: 20),
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: GoogleFonts.outfit(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (syncBadge != null)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.grey.withOpacity(0.15),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                syncBadge,
                style: GoogleFonts.outfit(fontSize: 10, color: Colors.grey.shade700),
              ),
            ),
        ],
      ),
      trailing: isLoading
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Switch.adaptive(
              value: isEnabled,
              onChanged: (val) => _toggleChannel(key, val),
            ),
    );
  }

  Future<void> _toggleChannel(String channel, bool isAvailable) async {
    setState(() {
      _channelAvailability[channel] = isAvailable;
      _channelLoading[channel] = true;
    });

    try {
      await _controlsService.syncItemAvailability(
        itemId: widget.itemId,
        branchId: widget.branchId,
        isAvailable: isAvailable,
        channels: [channel],
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${channel.toUpperCase()} availability set to ${isAvailable ? "Available" : "Out of Stock"}',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _channelAvailability[channel] = !isAvailable; // Rollback
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to sync $channel. Please try again.'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _channelLoading[channel] = false);
    }
  }

  Future<void> _toggleAllChannels(bool isAvailable) async {
    setState(() {
      _masterLoading = true;
      _channelAvailability.updateAll((key, value) => isAvailable);
    });

    try {
      await _controlsService.syncItemAvailability(
        itemId: widget.itemId,
        branchId: widget.branchId,
        isAvailable: isAvailable,
        channels: _channelAvailability.keys.toList(),
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('All channels set to ${isAvailable ? "Available" : "Out of Stock"}'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: const Text('Failed to update all channels. Please try again.'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _masterLoading = false);
    }
  }
}
