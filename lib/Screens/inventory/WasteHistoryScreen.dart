import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/LargeScreenErrorState.dart';
import '../../Widgets/qore_shimmer.dart';
import '../../services/inventory/waste_service.dart';
import '../../services/export/csv_export_service.dart';
import '../../main.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/safe_firestore_value.dart';
import '../../utils/unit_utils.dart';

class WasteHistoryScreen extends StatefulWidget {
  const WasteHistoryScreen({super.key});

  @override
  State<WasteHistoryScreen> createState() => _WasteHistoryScreenState();
}

class _WasteHistoryScreenState extends State<WasteHistoryScreen> {
  late final WasteService _service;
  bool _serviceInitialized = false;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _minCtrl = TextEditingController();
  final TextEditingController _maxCtrl = TextEditingController();
  String _reason = 'all';
  String _datePreset = 'all'; // New state for dropdown
  DateTimeRange? _range;
  final Set<String> _deletingIds = <String>{};
  bool _isExporting = false;
  Stream<List<Map<String, dynamic>>>? _historyStream;
  String _historyStreamKey = '';

  Stream<List<Map<String, dynamic>>> _getHistoryStream(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final sorted = List<String>.from(branchIds)..sort();
    final startKey = _range == null
        ? 'null'
        : '${_range!.start.year}-${_range!.start.month}-${_range!.start.day}';
    final endKey = _range == null
        ? 'null'
        : '${_range!.end.year}-${_range!.end.month}-${_range!.end.day}';
    final key = '${sorted.join('|')}::$isSuperAdmin::$startKey::$endKey';
    if (_historyStream == null || _historyStreamKey != key) {
      _historyStreamKey = key;
      _historyStream = _service.streamWasteEntries(
        branchIds,
        isSuperAdmin: isSuperAdmin,
        startDate: _range?.start,
        endDate: _range?.end,
        limit: 5000,
      );
    }
    return _historyStream!;
  }

  void _applyDatePreset(String preset) async {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final todayEnd = DateTime(now.year, now.month, now.day, 23, 59, 59);

    if (preset == 'all') {
      setState(() {
        _datePreset = preset;
        _range = null;
      });
    } else if (preset == 'today') {
      setState(() {
        _datePreset = preset;
        _range = DateTimeRange(start: todayStart, end: todayEnd);
      });
    } else if (preset == 'last7') {
      setState(() {
        _datePreset = preset;
        _range = DateTimeRange(
            start: todayStart.subtract(const Duration(days: 6)), end: todayEnd);
      });
    } else if (preset == 'last30') {
      setState(() {
        _datePreset = preset;
        _range = DateTimeRange(
            start: todayStart.subtract(const Duration(days: 29)),
            end: todayEnd);
      });
    } else if (preset == 'custom') {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: now.subtract(const Duration(days: 365)),
        lastDate: now.add(const Duration(days: 365)),
        initialDateRange: _range,
      );
      if (picked != null) {
        setState(() {
          _datePreset = preset;
          _range = DateTimeRange(
            start: DateTime(
              picked.start.year,
              picked.start.month,
              picked.start.day,
            ),
            end: DateTime(
              picked.end.year,
              picked.end.month,
              picked.end.day,
              23,
              59,
              59,
            ),
          );
        });
      } else {
        // User cancelled, keep previous preset or revert to all
        if (_range == null) {
          setState(() => _datePreset = 'all');
        } else {
          setState(() => _datePreset = 'custom');
        }
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_serviceInitialized) {
      _serviceInitialized = true;
      _service = Provider.of<WasteService>(context, listen: false);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _minCtrl.dispose();
    _maxCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final colors = context.appColors;

    return Scaffold(
      backgroundColor: colors.pageBackground,
      appBar: AppBar(
        title: Text('Waste History',
            style: TextStyle(
                color: colors.textPrimary, fontWeight: FontWeight.w800)),
        backgroundColor: colors.surface,
        elevation: 0,
        iconTheme: IconThemeData(color: colors.primary),
        actions: [
          IconButton(
            icon: _isExporting
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.primary,
                    ),
                  )
                : Icon(Icons.download, color: colors.primary),
            tooltip: 'Export CSV',
            onPressed: _isExporting
                ? null
                : () async {
                    setState(() => _isExporting = true);
                    try {
                      final range = _range ??
                          DateTimeRange(
                            start: DateTime(2020, 1, 1),
                            end: DateTime.now(),
                          );
                      await CsvExportService.exportWasteHistory(
                        context,
                        branchIds,
                        range,
                      );
                    } catch (e) {
                      if (mounted) {
                        showAppErrorDialog(
                          context,
                          Exception('Waste CSV export failed: $e'),
                        );
                      }
                    } finally {
                      if (mounted) setState(() => _isExporting = false);
                    }
                  },
          )
        ],
      ),
      body: Column(
        children: [
          _filters(),
          Expanded(
            child: StreamBuilder<List<Map<String, dynamic>>>(
              stream: _getHistoryStream(branchIds, userScope.isSuperAdmin),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const SingleChildScrollView(
                    padding: EdgeInsets.all(16),
                    child: QoreListCardSkeleton(count: 6, padding: EdgeInsets.zero),
                  );
                }
                if (snapshot.hasError) {
                  return LargeScreenErrorState(
                    title: 'Waste history could not load',
                    message:
                        'Refresh this tab. If history still does not load, contact an admin.',
                    source: 'WasteHistoryScreen.entries',
                    error: snapshot.error,
                    compact: true,
                  );
                }
                final rows = _applyFilters(snapshot.data ?? []);
                if (rows.isEmpty) {
                  return Center(
                    child: Text(
                      'No matching waste entries.',
                      style: TextStyle(color: colors.textMuted),
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: rows.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) => _entryCard(rows[i]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _filters() {
    final colors = context.appColors;
    return Container(
      color: colors.surface,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        children: [
          TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              hintText: 'Search item name...',
              prefixIcon: Icon(Icons.search, color: colors.primary),
              filled: true,
              fillColor: colors.surfaceSubtle,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: colors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: colors.primary, width: 1.5),
              ),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _reason,
                  decoration: const InputDecoration(labelText: 'Reason'),
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All')),
                    DropdownMenuItem(value: 'expired', child: Text('Expired')),
                    DropdownMenuItem(value: 'spilled', child: Text('Spilled')),
                    DropdownMenuItem(value: 'damaged', child: Text('Damaged')),
                    DropdownMenuItem(
                        value: 'overproduction', child: Text('Overproduction')),
                    DropdownMenuItem(
                        value: 'returned', child: Text('Returned')),
                    DropdownMenuItem(value: 'quality', child: Text('Quality')),
                    DropdownMenuItem(
                        value: 'contamination', child: Text('Contamination')),
                    DropdownMenuItem(value: 'other', child: Text('Other')),
                  ],
                  onChanged: (v) => setState(() => _reason = v ?? 'all'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _datePreset,
                  decoration: const InputDecoration(labelText: 'Date Range'),
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All Time')),
                    DropdownMenuItem(value: 'today', child: Text('Today')),
                    DropdownMenuItem(
                        value: 'last7', child: Text('Last 7 Days')),
                    DropdownMenuItem(
                        value: 'last30', child: Text('Last 30 Days')),
                    DropdownMenuItem(
                        value: 'custom', child: Text('Custom Range')),
                  ],
                  onChanged: (v) => _applyDatePreset(v ?? 'all'),
                ),
              ),
            ],
          ),
          if (_datePreset == 'custom' && _range != null) ...[
            const SizedBox(height: 8),
            Text(
              'Selected: ${_range!.start.toLocal().toString().split(' ').first} - ${_range!.end.toLocal().toString().split(' ').first}',
              style: TextStyle(
                  color: colors.primary,
                  fontWeight: FontWeight.bold,
                  fontSize: 12),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _minCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Min loss'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _maxCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Max loss'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static double _entryLoss(Map<String, dynamic> e) {
    final loss = (e['estimatedLoss'] as num?)?.toDouble() ?? 0.0;
    if (loss > 0) return loss;
    final qty = (e['quantity'] as num?)?.toDouble() ?? 0.0;
    final unitCost = (e['unitCost'] as num?)?.toDouble() ?? 0.0;
    return qty * unitCost;
  }

  List<Map<String, dynamic>> _applyFilters(List<Map<String, dynamic>> rows) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final min = double.tryParse(_minCtrl.text.trim());
    final max = double.tryParse(_maxCtrl.text.trim());

    return rows.where((r) {
      final name = (r['itemName'] ?? '').toString().toLowerCase();
      final reason = (r['reason'] ?? '').toString();
      final loss = _entryLoss(r);
      final dt = SafeFirestoreValue.timestamp(r['wasteDate']);

      if (q.isNotEmpty && !name.contains(q)) return false;
      if (_reason != 'all' && reason != _reason) return false;
      if (min != null && loss < min) return false;
      if (max != null && loss > max) return false;
      if (_range != null && dt != null) {
        if (dt.isBefore(_range!.start) || dt.isAfter(_range!.end)) return false;
      }
      return true;
    }).toList();
  }

  Widget _entryCard(Map<String, dynamic> e) {
    final colors = context.appColors;
    final photos = List<String>.from(e['photoUrls'] as List? ?? []);
    final dt = SafeFirestoreValue.timestamp(e['wasteDate']);
    final loss = _entryLoss(e);
    final qty = (e['quantity'] as num?)?.toDouble() ?? 0.0;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 10, y: 4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  (e['itemName'] ?? '').toString(),
                  style: TextStyle(
                      fontWeight: FontWeight.bold, color: colors.textPrimary),
                ),
              ),
              if (_deletingIds.contains(e['id'].toString()))
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.danger,
                    ),
                  ),
                )
              else
                IconButton(
                  onPressed: () => _deleteEntry(e['id'].toString()),
                  icon: Icon(Icons.delete_outline, color: colors.danger),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            "${UnitUtils.formatQuantity(qty, e['unit']?.toString())} • ${(e['reason'] ?? '').toString()}",
            style: TextStyle(color: colors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 2),
          Text(
            'Loss: QAR ${loss.toStringAsFixed(2)}',
            style: TextStyle(
              color: colors.primary,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            dt?.toLocal().toString().split('.').first ?? '-',
            style: TextStyle(color: colors.textMuted, fontSize: 12),
          ),
          if (photos.isNotEmpty) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 68,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: photos.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) => AppCachedImage(
                  imageUrl: photos[i],
                  width: 68,
                  height: 68,
                  borderRadius: BorderRadius.circular(10),
                  fallbackIcon: Icons.broken_image_outlined,
                  fallbackColor: colors.textMuted,
                  backgroundColor: colors.surfaceSubtle,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _deleteEntry(String id) async {
    final ok = await showDialog<bool>(
          context: context,
          builder: (dialogCtx) => AlertDialog(
            title: const Text('Delete Waste Entry?'),
            content: const Text(
              'This will remove the entry and reverse any inventory deductions (ingredients and prepared dish portions).',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(dialogCtx, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: dialogCtx.appColors.danger,
                  foregroundColor: dialogCtx.appColors.onPrimary,
                ),
                child: const Text('Delete'),
              ),
            ],
          ),
        ) ??
        false;
    if (!ok) return;
    if (!mounted) return;
    
    setState(() {
      _deletingIds.add(id);
    });
    
    try {
      final userScope = context.read<UserScopeService>();
      await _service.deleteWasteEntry(
        id,
        deletedBy: userScope.userIdentifier.isNotEmpty
            ? userScope.userIdentifier
            : userScope.userEmail,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Waste entry deleted'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Could not delete this waste record. Please try again.'));
      }
    } finally {
      if (mounted) {
        setState(() {
          _deletingIds.remove(id);
        });
      }
    }
  }
}
