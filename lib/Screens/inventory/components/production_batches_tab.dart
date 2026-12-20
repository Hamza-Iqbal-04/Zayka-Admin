import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../Widgets/AppErrorDialog.dart';
import '../../../Widgets/LargeScreenErrorState.dart';
import '../../../Widgets/qore_shimmer.dart';
import '../../../Widgets/TimeUtils.dart';
import '../../../constants.dart';
import '../../../services/inventory/production_service.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../utils/safe_firestore_value.dart';

/// Production Batches tab for Central Kitchen — wired to [ProductionService]
/// to plan, start, complete (with actual yield & variance), and cancel batches.
class ProductionBatchesTab extends StatefulWidget {
  final List<String> branchIds;
  final bool isSuperAdmin;
  final String userEmail;
  final String searchQuery;

  const ProductionBatchesTab({
    super.key,
    required this.branchIds,
    required this.isSuperAdmin,
    required this.userEmail,
    this.searchQuery = '',
  });

  @override
  State<ProductionBatchesTab> createState() => _ProductionBatchesTabState();
}

class _ProductionBatchesTabState extends State<ProductionBatchesTab> {
  final ProductionService _service = ProductionService();
  String _statusFilter = 'all';
  String? _busyBatchId;
  Stream<List<Map<String, dynamic>>>? _batchStream;
  String _streamKey = '';

  Stream<List<Map<String, dynamic>>> _getStream() {
    final branchKey =
        (List<String>.from(widget.branchIds)..sort()).join('|');
    final nextKey = '$branchKey::${widget.isSuperAdmin}::$_statusFilter';
    if (_batchStream == null || _streamKey != nextKey) {
      _streamKey = nextKey;
      final statusArg = _statusFilter == 'all' ? null : _statusFilter;
      if (widget.isSuperAdmin && widget.branchIds.isEmpty) {
        _batchStream = _service.streamAllBatches(statusFilter: statusArg);
      } else if (widget.branchIds.isNotEmpty) {
        _batchStream = _service.streamBatchesForBranches(
          branchIds: widget.branchIds,
          statusFilter: statusArg,
          isSuperAdmin: widget.isSuperAdmin,
        );
      } else {
        _batchStream = Stream.value(<Map<String, dynamic>>[]);
      }
    }
    return _batchStream!;
  }

  Future<void> _openCreateDialog() async {
    if (widget.branchIds.isEmpty) {
      showAppErrorDialog(
        context,
        Exception('Select a branch before creating a production batch.'),
      );
      return;
    }
    final branchId = widget.branchIds.first;
    final created = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _CreateProductionBatchDialog(
        service: _service,
        defaultBranchId: branchId,
        createdBy: widget.userEmail,
      ),
    );
    if (created == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Production batch planned successfully.'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  Future<void> _startBatch(Map<String, dynamic> batch) async {
    final batchId = (batch['id'] ?? '').toString();
    if (batchId.isEmpty || _busyBatchId != null) return;
    setState(() => _busyBatchId = batchId);
    try {
      await _service.startProduction(
        batchId: batchId,
        startedBy: widget.userEmail,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Production batch started.'),
            backgroundColor: Colors.blue,
          ),
        );
      }
    } catch (e) {
      if (mounted) showAppErrorDialog(context, e);
    } finally {
      if (mounted) setState(() => _busyBatchId = null);
    }
  }

  Future<void> _completeBatch(Map<String, dynamic> batch) async {
    final completed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _CompleteProductionBatchDialog(
        service: _service,
        batch: batch,
        completedBy: widget.userEmail,
      ),
    );
    if (completed == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Production batch completed and stock updated.'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  Future<void> _cancelBatch(Map<String, dynamic> batch) async {
    final batchId = (batch['id'] ?? '').toString();
    if (batchId.isEmpty || _busyBatchId != null) return;
    final reasonCtrl = TextEditingController();
    final colors = context.appColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        title: Text('Cancel Production Batch?',
            style: TextStyle(color: colors.textPrimary)),
        content: TextField(
          controller: reasonCtrl,
          decoration: InputDecoration(
            labelText: 'Cancellation reason (optional)',
            hintText: 'e.g. Scheduled rescheduled, missing raw stock',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Cancel Batch'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirmed != true || !mounted) return;
    setState(() => _busyBatchId = batchId);
    try {
      await _service.cancelBatch(
        batchId: batchId,
        cancelledBy: widget.userEmail,
        reason: reason.isEmpty ? 'Cancelled by staff' : reason,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Production batch cancelled.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (mounted) showAppErrorDialog(context, e);
    } finally {
      if (mounted) setState(() => _busyBatchId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final theme = Theme.of(context);
    final query = widget.searchQuery.trim().toLowerCase();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 4, 32, 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final opt in const [
                    ('all', 'All'),
                    (AppConstants.productionStatusPlanned, 'Planned'),
                    (AppConstants.productionStatusInProgress, 'In Progress'),
                    (AppConstants.productionStatusCompleted, 'Completed'),
                    (AppConstants.productionStatusCancelled, 'Cancelled'),
                  ])
                    ChoiceChip(
                      label: Text(opt.$2),
                      selected: _statusFilter == opt.$1,
                      onSelected: (_) =>
                          setState(() => _statusFilter = opt.$1),
                    ),
                ],
              ),
              ElevatedButton.icon(
                onPressed: _openCreateDialog,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('New Production Batch'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.colorScheme.primary,
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: _getStream(),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return LargeScreenErrorState(
                  title: 'Production batches could not load',
                  message:
                      'Refresh the screen or contact an administrator if this persists.',
                  source: 'CentralKitchenScreen.productionBatches',
                  error: snapshot.error,
                );
              }
              if (!snapshot.hasData) {
                return const SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(32, 0, 32, 24),
                  child: QoreListCardSkeleton(count: 5, padding: EdgeInsets.zero),
                );
              }
              final batches = snapshot.data!.where((b) {
                if (query.isEmpty) return true;
                final hay = [
                  b['batchNumber'],
                  b['branchName'],
                  b['status'],
                  b['notes'],
                  ...(b['outputs'] as List? ?? const [])
                      .whereType<Map>()
                      .map((o) => o['itemName']),
                ].join(' ').toLowerCase();
                return hay.contains(query);
              }).toList();

              if (batches.isEmpty) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.precision_manufacturing_outlined,
                          size: 56, color: theme.dividerColor),
                      const SizedBox(height: 12),
                      Text(
                        'No production batches found',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Plan a batch to turn raw ingredients into finished stock.',
                        style: TextStyle(fontSize: 13, color: colors.textMuted),
                      ),
                    ],
                  ),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(32, 0, 32, 24),
                itemCount: batches.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (context, index) => _BatchCard(
                  batch: batches[index],
                  busy: _busyBatchId == (batches[index]['id'] ?? '').toString(),
                  onStart: () => _startBatch(batches[index]),
                  onComplete: () => _completeBatch(batches[index]),
                  onCancel: () => _cancelBatch(batches[index]),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _BatchCard extends StatelessWidget {
  final Map<String, dynamic> batch;
  final bool busy;
  final VoidCallback onStart;
  final VoidCallback onComplete;
  final VoidCallback onCancel;

  const _BatchCard({
    required this.batch,
    required this.busy,
    required this.onStart,
    required this.onComplete,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final status = (batch['status'] ?? 'planned').toString();
    final batchNumber = (batch['batchNumber'] ?? batch['id'] ?? '').toString();
    final branchName = (batch['branchName'] ?? '').toString();
    final inputs = (batch['inputs'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final outputs = (batch['outputs'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final date = SafeFirestoreValue.timestamp(batch['productionDate']) ??
        SafeFirestoreValue.timestamp(batch['createdAt']);
    final dateLabel =
        date != null ? DateFormat('dd MMM yyyy').format(date) : '—';
    final expectedYield = (batch['expectedYield'] as num?)?.toDouble() ?? 0.0;
    final actualYield = (batch['actualYield'] as num?)?.toDouble() ?? 0.0;
    final lossPct = (batch['yieldLossPercent'] as num?)?.toDouble() ?? 0.0;

    final Color statusColor = switch (status) {
      AppConstants.productionStatusPlanned => Colors.orange,
      AppConstants.productionStatusInProgress => Colors.blue,
      AppConstants.productionStatusCompleted => Colors.green,
      AppConstants.productionStatusCancelled => Colors.red,
      _ => colors.textMuted,
    };

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      batchNumber,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$branchName • $dateLabel',
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  status.replaceAll('_', ' ').toUpperCase(),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 24,
            runSpacing: 8,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('INPUTS (${inputs.length})',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: colors.textMuted)),
                  const SizedBox(height: 4),
                  for (final inp in inputs.take(3))
                    Text(
                      '• ${inp['ingredientName']}: ${inp['actualQuantity'] != null && (inp['actualQuantity'] as num) > 0 ? inp['actualQuantity'] : inp['plannedQuantity']} ${inp['unit'] ?? ''}',
                      style:
                          TextStyle(fontSize: 12, color: colors.textSecondary),
                    ),
                ],
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('OUTPUTS (${outputs.length})',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: colors.textMuted)),
                  const SizedBox(height: 4),
                  for (final out in outputs.take(3))
                    Text(
                      '• ${out['itemName']} (${out['itemType']}): ${out['actualQuantity'] != null && (out['actualQuantity'] as num) > 0 ? out['actualQuantity'] : out['expectedQuantity']} ${out['unit'] ?? ''}',
                      style:
                          TextStyle(fontSize: 12, color: colors.textSecondary),
                    ),
                ],
              ),
              if (status == AppConstants.productionStatusCompleted)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('YIELD SUMMARY',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: colors.textMuted)),
                    const SizedBox(height: 4),
                    Text(
                      'Actual: ${actualYield.toStringAsFixed(2)} (Exp: ${expectedYield.toStringAsFixed(2)})',
                      style:
                          TextStyle(fontSize: 12, color: colors.textPrimary),
                    ),
                    if (lossPct > 0.01)
                      Text(
                        'Loss: ${lossPct.toStringAsFixed(1)}%',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.orange),
                      ),
                  ],
                ),
            ],
          ),
          if (status == AppConstants.productionStatusPlanned ||
              status == AppConstants.productionStatusInProgress) ...[
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: busy ? null : onCancel,
                  style: TextButton.styleFrom(foregroundColor: Colors.red),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                if (status == AppConstants.productionStatusPlanned)
                  OutlinedButton.icon(
                    onPressed: busy ? null : onStart,
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('Start'),
                  ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: busy ? null : onComplete,
                  icon: const Icon(Icons.check_circle_outline, size: 16),
                  label: const Text('Complete Batch'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CreateProductionBatchDialog extends StatefulWidget {
  final ProductionService service;
  final String defaultBranchId;
  final String createdBy;

  const _CreateProductionBatchDialog({
    required this.service,
    required this.defaultBranchId,
    required this.createdBy,
  });

  @override
  State<_CreateProductionBatchDialog> createState() =>
      _CreateProductionBatchDialogState();
}

class _CreateProductionBatchDialogState
    extends State<_CreateProductionBatchDialog> {
  final _notesCtrl = TextEditingController();
  final _expectedYieldCtrl = TextEditingController();
  final _inputQtyCtrl = TextEditingController();
  final _outputQtyCtrl = TextEditingController();
  String? _branchId;
  String? _inputIngId;
  String _outputType = 'dish';
  String? _outputId;
  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _ingredients = [];
  List<Map<String, dynamic>> _menuItems = [];
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _branchId = widget.defaultBranchId.isNotEmpty ? widget.defaultBranchId : null;
    _loadData();
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    _expectedYieldCtrl.dispose();
    _inputQtyCtrl.dispose();
    _outputQtyCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    try {
      final db = FirebaseFirestore.instance;
      final results = await Future.wait([
        db.collection(AppConstants.collectionBranch).get(),
        db.collection(AppConstants.collectionIngredients).get(),
        db
            .collection(AppConstants.collectionMenuItems)
            .where('isAvailable', isEqualTo: true)
            .get(),
      ]);
      if (!mounted) return;
      final branches = results[0]
          .docs
          .map((d) => {'id': d.id, ...d.data()})
          .toList();
      final ingredients = results[1]
          .docs
          .map((d) => {'id': d.id, ...d.data()})
          .toList()
        ..sort((a, b) =>
            (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
      final menuItems = results[2]
          .docs
          .map((d) => {'id': d.id, ...d.data()})
          .toList()
        ..sort((a, b) =>
            (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));
      setState(() {
        _branches = branches;
        _ingredients = ingredients;
        _menuItems = menuItems;
        _branchId ??= branches
            .where((b) => b['isCentralKitchen'] == true)
            .map((b) => b['id'].toString())
            .firstOrNull ??
            (branches.isNotEmpty ? branches.first['id'].toString() : null);
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Failed to load master data: $e';
        });
      }
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final inQty = double.tryParse(_inputQtyCtrl.text.trim());
    final outQty = double.tryParse(_outputQtyCtrl.text.trim());
    if (_branchId == null || _inputIngId == null || _outputId == null) {
      setState(() => _error = 'Select branch, input ingredient, and output item.');
      return;
    }
    if (inQty == null || inQty <= 0 || outQty == null || outQty <= 0) {
      setState(() => _error = 'Input and output quantities must be positive numbers.');
      return;
    }
    final branch = _branches.firstWhere(
      (b) => b['id'] == _branchId,
      orElse: () => {'name': _branchId},
    );
    final ing = _ingredients.firstWhere((i) => i['id'] == _inputIngId);
    final outSource = _outputType == 'dish' ? _menuItems : _ingredients;
    final outItem = outSource.firstWhere((i) => i['id'] == _outputId);
    final expYield = double.tryParse(_expectedYieldCtrl.text.trim()) ?? outQty;

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.service.createBatch(
        branchId: _branchId!,
        branchName: (branch['name'] ?? _branchId!).toString(),
        productionDate: TimeUtils.nowQatar(),
        expectedYield: expYield,
        createdBy: widget.createdBy,
        notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        inputs: [
          {
            'ingredientId': ing['id'],
            'ingredientName': (ing['name'] ?? '').toString(),
            'plannedQuantity': inQty,
            'unit': (ing['unit'] ?? 'pieces').toString(),
            'costPerUnit': (ing['costPerUnit'] as num?)?.toDouble() ?? 0.0,
          },
        ],
        outputs: [
          {
            'itemType': _outputType,
            'itemId': outItem['id'],
            'itemName': (outItem['name'] ?? '').toString(),
            'expectedQuantity': outQty,
            'unit': _outputType == 'dish'
                ? 'portions'
                : (outItem['unit'] ?? 'pieces').toString(),
            'valuePerUnit': _outputType == 'dish'
                ? ((outItem['dishCost'] as num?)?.toDouble() ?? 0.0)
                : ((outItem['costPerUnit'] as num?)?.toDouble() ?? 0.0),
          },
        ],
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AlertDialog(
      backgroundColor: colors.surface,
      title: Text('Plan Production Batch',
          style: TextStyle(color: colors.textPrimary)),
      content: SizedBox(
        width: 480,
        child: _loading
            ? const SizedBox(
                height: 160, child: Center(child: CircularProgressIndicator()))
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_error != null)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(_error!,
                            style: const TextStyle(
                                color: Colors.red, fontSize: 12)),
                      ),
                    DropdownButtonFormField<String>(
                      value: _branchId,
                      decoration: const InputDecoration(labelText: 'Branch'),
                      items: _branches
                          .map((b) => DropdownMenuItem(
                                value: b['id'].toString(),
                                child: Text((b['name'] ?? b['id']).toString()),
                              ))
                          .toList(),
                      onChanged: (v) => setState(() => _branchId = v),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      value: _inputIngId,
                      isExpanded: true,
                      decoration:
                          const InputDecoration(labelText: 'Input Ingredient'),
                      items: _ingredients
                          .map((i) => DropdownMenuItem(
                                value: i['id'].toString(),
                                child: Text(
                                    '${i['name']} (${i['unit'] ?? ''})'),
                              ))
                          .toList(),
                      onChanged: (v) => setState(() => _inputIngId = v),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _inputQtyCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                          labelText: 'Planned Input Quantity'),
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      value: _outputType,
                      decoration:
                          const InputDecoration(labelText: 'Output Type'),
                      items: const [
                        DropdownMenuItem(value: 'dish', child: Text('Dish')),
                        DropdownMenuItem(
                            value: 'ingredient',
                            child: Text('Semi-Finished Ingredient')),
                      ],
                      onChanged: (v) => setState(() {
                        _outputType = v ?? 'dish';
                        _outputId = null;
                      }),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: _outputId,
                      isExpanded: true,
                      decoration:
                          const InputDecoration(labelText: 'Output Item'),
                      items: (_outputType == 'dish' ? _menuItems : _ingredients)
                          .map((i) => DropdownMenuItem(
                                value: i['id'].toString(),
                                child: Text((i['name'] ?? i['id']).toString()),
                              ))
                          .toList(),
                      onChanged: (v) => setState(() => _outputId = v),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _outputQtyCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                          labelText: 'Expected Output Quantity'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _expectedYieldCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                          labelText: 'Expected Total Yield (optional)'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _notesCtrl,
                      decoration:
                          const InputDecoration(labelText: 'Notes (optional)'),
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _loading || _submitting ? null : _submit,
          child: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Create Batch'),
        ),
      ],
    );
  }
}

class _CompleteProductionBatchDialog extends StatefulWidget {
  final ProductionService service;
  final Map<String, dynamic> batch;
  final String completedBy;

  const _CompleteProductionBatchDialog({
    required this.service,
    required this.batch,
    required this.completedBy,
  });

  @override
  State<_CompleteProductionBatchDialog> createState() =>
      _CompleteProductionBatchDialogState();
}

class _CompleteProductionBatchDialogState
    extends State<_CompleteProductionBatchDialog> {
  late final List<Map<String, dynamic>> _inputs;
  late final List<Map<String, dynamic>> _outputs;
  late final List<TextEditingController> _inputCtrls;
  late final List<TextEditingController> _outputCtrls;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _inputs = (widget.batch['inputs'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    _outputs = (widget.batch['outputs'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    _inputCtrls = _inputs
        .map((i) => TextEditingController(
            text: ((i['plannedQuantity'] as num?)?.toDouble() ?? 0).toString()))
        .toList();
    _outputCtrls = _outputs
        .map((o) => TextEditingController(
            text:
                ((o['expectedQuantity'] as num?)?.toDouble() ?? 0).toString()))
        .toList();
  }

  @override
  void dispose() {
    for (final c in _inputCtrls) {
      c.dispose();
    }
    for (final c in _outputCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final actualInputs = <Map<String, dynamic>>[];
    final actualOutputs = <Map<String, dynamic>>[];
    double totalYield = 0.0;

    for (int i = 0; i < _inputs.length; i++) {
      final parsed = double.tryParse(_inputCtrls[i].text.trim());
      if (parsed == null || parsed < 0) {
        setState(() => _error =
            'Enter a valid non-negative quantity for "${_inputs[i]['ingredientName']}".');
        return;
      }
      actualInputs.add({..._inputs[i], 'actualQuantity': parsed});
    }
    for (int i = 0; i < _outputs.length; i++) {
      final parsed = double.tryParse(_outputCtrls[i].text.trim());
      if (parsed == null || parsed < 0) {
        setState(() => _error =
            'Enter a valid non-negative quantity for "${_outputs[i]['itemName']}".');
        return;
      }
      totalYield += parsed;
      actualOutputs.add({..._outputs[i], 'actualQuantity': parsed});
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.service.completeProduction(
        batchId: (widget.batch['id'] ?? '').toString(),
        completedBy: widget.completedBy,
        actualInputs: actualInputs,
        actualOutputs: actualOutputs,
        actualYield: totalYield,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return AlertDialog(
      backgroundColor: colors.surface,
      title: Text(
        'Complete ${widget.batch['batchNumber'] ?? 'Batch'}',
        style: TextStyle(color: colors.textPrimary),
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_error != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(_error!,
                      style: const TextStyle(color: Colors.red, fontSize: 12)),
                ),
              Text('Actual Raw Inputs Consumed',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, color: colors.textPrimary)),
              const SizedBox(height: 8),
              for (int i = 0; i < _inputs.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: _inputCtrls[i],
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText:
                          '${_inputs[i]['ingredientName']} (${_inputs[i]['unit'] ?? ''})',
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Text('Actual Finished Outputs Produced',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, color: colors.textPrimary)),
              const SizedBox(height: 8),
              for (int i = 0; i < _outputs.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: _outputCtrls[i],
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText:
                          '${_outputs[i]['itemName']} (${_outputs[i]['unit'] ?? ''})',
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _submitting ? null : _submit,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
          ),
          child: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : const Text('Complete & Update Stock'),
        ),
      ],
    );
  }
}
