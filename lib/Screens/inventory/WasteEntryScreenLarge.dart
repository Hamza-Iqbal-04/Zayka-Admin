import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:intl/intl.dart' as intl;
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../main.dart';
import '../../services/inventory/inventory_branch_query_helper.dart';
import '../../services/inventory/waste_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../constants.dart';

class WasteEntryScreenLarge extends StatefulWidget {
  const WasteEntryScreenLarge({super.key});

  @override
  State<WasteEntryScreenLarge> createState() => _WasteEntryScreenLargeState();
}

class _WasteEntryScreenLargeState extends State<WasteEntryScreenLarge> {
  late final WasteService _service;
  bool _serviceInitialized = false;

  final ImagePicker _picker = ImagePicker();
  final _formKey = GlobalKey<FormState>();

  final TextEditingController _qtyCtrl = TextEditingController();
  final TextEditingController _unitCtrl = TextEditingController();
  final TextEditingController _reasonNoteCtrl = TextEditingController();
  final TextEditingController _lossCtrl = TextEditingController();
  final TextEditingController _notesCtrl = TextEditingController();

  final List<XFile> _photos = [];
  final Map<String, Uint8List> _photoBytes = {};

  String _itemType = 'ingredient';
  String _reason = 'expired';
  String? _itemId;
  String _itemName = '';
  DateTime _wasteDate = DateTime.now();
  bool _isLoading = false;
  String _loadingMessage = 'Saving waste entry & updating stock balance...';
  Stream<List<Map<String, dynamic>>>? _itemsStream;
  String _itemsStreamKey = '';
  String _lastBranchKey = '';
  static const int _maxPhotos = 5;

  double? _parseNum(dynamic value) {
    if (value is num) {
      final d = value.toDouble();
      return d.isFinite ? d : null;
    }
    if (value is String) {
      final d = double.tryParse(value.trim());
      return (d != null && d.isFinite) ? d : null;
    }
    return null;
  }

  Stream<List<Map<String, dynamic>>> _getItemsStream(
    List<String> branchIds,
    bool isSuperAdmin,
  ) {
    final sorted = List<String>.from(branchIds)..sort();
    final key = '${sorted.join('|')}::$isSuperAdmin::$_itemType';
    if (_itemsStream == null || _itemsStreamKey != key) {
      _itemsStreamKey = key;
      _itemsStream = _itemType == 'ingredient'
          ? _service.streamIngredients(branchIds, isSuperAdmin: isSuperAdmin)
          : _service.streamMenuItems(branchIds, isSuperAdmin: isSuperAdmin);
    }
    return _itemsStream!;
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
    _qtyCtrl.dispose();
    _unitCtrl.dispose();
    _reasonNoteCtrl.dispose();
    _lossCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  // ── Helpers ──────────────────────────────────────────────────

  void _showError(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: context.appColors.success,
        content: Row(
          children: [
            Icon(Icons.check_circle,
                color: context.appColors.onPrimary, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
  }

  // ── Auto Calculate Loss ──────────────────────────────────────

  void _autoCalculateLoss(Map<String, dynamic> selected) {
    final qty = double.tryParse(_qtyCtrl.text.trim()) ?? 0.0;
    double unitCost = 0.0;
    if (_itemType == 'ingredient') {
      unitCost = _parseNum(selected['costPerUnit']) ??
          _parseNum(selected['unitCost']) ??
          _parseNum(selected['cost']) ??
          0.0;
    } else {
      // For prepared menu items, prefer canonical recipe/ingredient COGS (dishCost)
      // over retail menu price so food waste KPI reflects true inventory loss.
      final directCost = _parseNum(selected['dishCost']) ??
          _parseNum(selected['recipeCost']) ??
          _parseNum(selected['cost']) ??
          _parseNum(selected['costPrice']) ??
          _parseNum(selected['unitCost']);
      if (directCost != null && directCost > 0) {
        unitCost = directCost;
      } else {
        unitCost = _parseNum(selected['price']) ?? 0.0;
      }
    }
    _lossCtrl.text = (qty * unitCost).toStringAsFixed(2);
  }

  // ── Save ─────────────────────────────────────────────────────

  Future<void> _save({
    required List<String> branchIds,
    required String recordedBy,
  }) async {
    if (_isLoading) return;
    late final List<String> scopedBranchIds;
    try {
      final branchId = InventoryBranchQueryHelper.requireSingleBranchId(
        branchIds,
        action: 'logging waste',
      );
      scopedBranchIds = [branchId];
    } catch (e) {
      _showError(e.toString());
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    if (_itemId == null || _itemId!.isEmpty) {
      _showError('Please select an item to log waste for.');
      return;
    }

    final qty = double.tryParse(_qtyCtrl.text.trim()) ?? 0.0;
    if (!qty.isFinite || qty <= 0) {
      _showError('Waste quantity must be greater than zero.');
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Waste Entry',
            style: TextStyle(fontWeight: FontWeight.bold)),
        content: Text(
            'Are you sure you want to log $qty ${_unitCtrl.text.trim()} of $_itemName as waste?\n\nThis will permanently deduct the quantity from your inventory.',
            style: const TextStyle(fontSize: 15)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel',
                style: TextStyle(color: context.appColors.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: context.appColors.danger,
              foregroundColor: context.appColors.onPrimary,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Log Waste'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() {
      _isLoading = true;
      _loadingMessage = 'Saving waste entry & updating stock balance...';
    });

    final uploadedRefs = <Reference>[];
    try {
      final wasteId = FirebaseFirestore.instance
          .collection(AppConstants.collectionWasteEntries)
          .doc()
          .id;
      final urls = <String>[];

      final uploadWarnings = <String>[];
      for (int i = 0; i < _photos.length; i++) {
        if (mounted) {
          setState(() {
            _loadingMessage =
                'Uploading photo ${i + 1} of ${_photos.length}...';
          });
        }
        try {
          final photo = _photos[i];
          var bytes = _photoBytes[photo.path] ?? await photo.readAsBytes();
          if (bytes.lengthInBytes > 600 * 1024) {
            try {
              final compressed = await FlutterImageCompress.compressWithList(
                bytes,
                minHeight: 1280,
                minWidth: 1280,
                quality: 80,
              );
              if (compressed.isNotEmpty) {
                bytes = Uint8List.fromList(compressed);
              }
            } catch (_) {}
          }
          final extension = _photoExtension(photo.name);
          final ref = FirebaseStorage.instance
              .ref()
              .child('waste_entries/$wasteId/photo_$i.$extension');
          await ref.putData(
            bytes,
            SettableMetadata(contentType: _contentTypeFor(extension)),
          );
          final url = await ref.getDownloadURL();
          uploadedRefs.add(ref);
          urls.add(url);
        } catch (e) {
          uploadWarnings.add('Photo ${i + 1} could not be uploaded.');
        }
      }

      if (mounted) {
        setState(() {
          _loadingMessage = 'Saving waste entry & updating stock balance...';
        });
      }

      await _service.addWasteEntry(
        branchIds: scopedBranchIds,
        itemType: _itemType,
        itemId: _itemId!,
        itemName: _itemName,
        unit: _unitCtrl.text.trim(),
        quantity: double.tryParse(_qtyCtrl.text.trim()) ?? 0.0,
        reason: _reason,
        reasonNote: _reason == 'other' ? _reasonNoteCtrl.text.trim() : null,
        estimatedLoss: double.tryParse(_lossCtrl.text.trim()) ?? 0.0,
        wasteDate: _wasteDate,
        recordedBy: recordedBy,
        notes: [
          _notesCtrl.text.trim(),
          if (uploadWarnings.isNotEmpty) uploadWarnings.join(' '),
        ].where((part) => part.isNotEmpty).join('\n'),
        photoUrls: urls,
        entryId: wasteId,
      );

      if (uploadWarnings.isNotEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: context.appColors.warning,
              content: Text(
                'Waste saved, but ${uploadWarnings.length} photo(s) failed to upload.',
              ),
              duration: const Duration(seconds: 5),
            ),
          );
        }
      } else {
        _showSuccess('Waste entry recorded successfully!');
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      // Clean up any uploaded photos so failed writes don't leave orphaned files.
      for (final ref in uploadedRefs) {
        ref.delete().catchError((_) {});
      }
      _showError(
          'Failed to record waste entry: ${WasteService.displayError(e)}');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ════════════════════════════════════════════════════════════════
  //  BUILD
  // ════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final branchIds = branchFilter.getFilterBranchIds(userScope.branchIds);
    final branchKey = (List<String>.from(branchIds)..sort()).join('|');
    if (_lastBranchKey.isNotEmpty && _lastBranchKey != branchKey) {
      _itemId = null;
      _itemName = '';
      _unitCtrl.clear();
      _lossCtrl.clear();
    }
    _lastBranchKey = branchKey;

    final recorderId = userScope.userIdentifier.isNotEmpty
        ? userScope.userIdentifier
        : (userScope.userEmail.isNotEmpty ? userScope.userEmail : 'system');

    final colors = context.appColors;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        children: [
          Column(
            children: [
              // ── Header bar ──────────────────────────────────────
              _buildHeader(branchFilter, branchIds, recorderId),
              // ── Body ────────────────────────────────────────────
              Expanded(
                child: StreamBuilder<List<Map<String, dynamic>>>(
                  stream: _getItemsStream(branchIds, userScope.isSuperAdmin),
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'Could not load items for this branch. Please refresh and try again.',
                            style: TextStyle(color: colors.danger),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      );
                    }
                    final items = snapshot.data ?? [];
                    final activeBranchId =
                        branchIds.isNotEmpty ? branchIds.first : '';

                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Form(
                        key: _formKey,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1200),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final isStacked = constraints.maxWidth < 950;
                                final leftCol = Column(
                                  children: [
                                    _buildItemDetailsCard(
                                      items,
                                      activeBranchId: activeBranchId,
                                    ),
                                    const SizedBox(height: 20),
                                    _buildWasteReasonCard(),
                                  ],
                                );
                                final rightCol = Column(
                                  children: [
                                    _buildValueAndContextCard(),
                                    const SizedBox(height: 20),
                                    _buildPhotoProofCard(),
                                  ],
                                );

                                if (isStacked) {
                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      leftCol,
                                      const SizedBox(height: 20),
                                      rightCol,
                                    ],
                                  );
                                }

                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(flex: 2, child: leftCol),
                                    const SizedBox(width: 24),
                                    Expanded(flex: 1, child: rightCol),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          if (_isLoading)
            Positioned.fill(
              child: Container(
                color: colors.surface.withValues(alpha: 0.85),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 32, vertical: 24),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: colors.border),
                      boxShadow: colors.panelShadow(blur: 24, y: 8),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 36,
                          height: 36,
                          child: CircularProgressIndicator(
                            strokeWidth: 3,
                            color: colors.primary,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          _loadingMessage,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Please wait a moment while the entry is being recorded.',
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════
  //  HEADER
  // ══════════════════════════════════════════════════════════════

  Widget _buildHeader(
    BranchFilterService branchFilter,
    List<String> branchIds,
    String recorderId,
  ) {
    final colors = context.appColors;
    final branchLabels = branchIds.isEmpty
        ? 'No branch selected'
        : branchIds.map((id) {
            final name = branchFilter.getBranchName(id).trim();
            return name.isEmpty ? id : name;
          }).join(', ');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.border)),
        boxShadow: colors.panelShadow(blur: 8, y: 2),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.of(context).pop(),
            tooltip: 'Back',
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Log Waste Entry',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.danger.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            color: colors.danger.withValues(alpha: 0.22)),
                      ),
                      child: Text(
                        'Deduction',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: colors.danger,
                        ),
                      ),
                    ),
                  ],
                ),
                Text(
                  'Branches: $branchLabels  •  Recording as: $recorderId',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton(
            onPressed: _isLoading ? null : () => Navigator.of(context).pop(),
            style: OutlinedButton.styleFrom(
              foregroundColor: colors.primary,
              side: BorderSide(color: colors.primary.withValues(alpha: 0.35)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Cancel'),
          ),
          const SizedBox(width: 12),
          ElevatedButton.icon(
            onPressed: _isLoading
                ? null
                : () => _save(branchIds: branchIds, recordedBy: recorderId),
            icon: _isLoading
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(colors.onPrimary)),
                  )
                : const Icon(Icons.save_rounded, size: 18),
            label: const Text('Save Entry'),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              elevation: 0,
            ),
          ),
        ],
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════
  //  ITEM DETAILS
  // ══════════════════════════════════════════════════════════════

  Widget _buildItemDetailsCard(
    List<Map<String, dynamic>> items, {
    required String activeBranchId,
  }) {
    final colors = context.appColors;
    return _card(
      icon: Icons.inventory_2_outlined,
      title: 'Item Details',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'ingredient',
                      icon: Icon(Icons.shopping_basket_outlined),
                      label: Text('Ingredient'),
                    ),
                    ButtonSegment(
                      value: 'menu_item',
                      icon: Icon(Icons.restaurant_menu_outlined),
                      label: Text('Menu Item'),
                    ),
                  ],
                  selected: {_itemType},
                  onSelectionChanged: (value) {
                    setState(() {
                      _itemType = value.first;
                      _itemId = null;
                      _itemName = '';
                      _unitCtrl.clear();
                      _lossCtrl.clear();
                    });
                  },
                  style: ButtonStyle(
                    backgroundColor: WidgetStateProperty.resolveWith<Color?>(
                      (Set<WidgetState> states) {
                        if (states.contains(WidgetState.selected)) {
                          return colors.primary;
                        }
                        return colors.surfaceSubtle;
                      },
                    ),
                    foregroundColor: WidgetStateProperty.resolveWith<Color?>(
                      (Set<WidgetState> states) {
                        if (states.contains(WidgetState.selected)) {
                          return colors.onPrimary;
                        }
                        return colors.primary;
                      },
                    ),
                    side: WidgetStateProperty.all(
                        BorderSide(color: colors.border)),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _buildItemSelector(items, activeBranchId: activeBranchId),
          if (_itemType == 'menu_item')
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 16, color: colors.info),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Note: Menu item waste deducts available prepared dish portions first, then linked recipe raw ingredients for any remainder.',
                      style: TextStyle(color: colors.info, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _textField(
                  controller: _qtyCtrl,
                  label: 'Quantity Wasted *',
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) {
                    if (_itemId != null && _itemId!.isNotEmpty) {
                      final selected = items.firstWhere(
                        (i) => i['id'].toString() == _itemId,
                        orElse: () => <String, dynamic>{},
                      );
                      if (selected.isNotEmpty) {
                        _autoCalculateLoss(selected);
                      }
                    }
                  },
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return 'Required';
                    final n = double.tryParse(v);
                    if (n == null || n <= 0) return '> 0';
                    return null;
                  },
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: _textField(
                  controller: _unitCtrl,
                  label: 'Unit Measurement',
                  helperText:
                      _itemType == 'menu_item' ? 'Usually "portion"' : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildItemSelector(
    List<Map<String, dynamic>> items, {
    required String activeBranchId,
  }) {
    final colors = context.appColors;
    return FormField<String>(
      validator: (v) =>
          (_itemId == null || _itemId!.isEmpty) ? 'Required' : null,
      builder: (state) {
        final hasSelection = _itemId != null && _itemId!.isNotEmpty;
        return InkWell(
          onTap: () => _showItemPickerSheet(
            items,
            state,
            activeBranchId: activeBranchId,
          ),
          borderRadius: BorderRadius.circular(10),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'Select item to log *',
              filled: true,
              fillColor: colors.surfaceSubtle,
              prefixIcon: Icon(
                  _itemType == 'ingredient'
                      ? Icons.kitchen
                      : Icons.restaurant_menu_outlined,
                  size: 20,
                  color: colors.primary.withValues(alpha: 0.65)),
              suffixIcon: Icon(Icons.keyboard_arrow_down_rounded,
                  color: colors.textMuted),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: colors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: colors.primary, width: 1.5),
              ),
              errorText: state.errorText,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            ),
            child: Text(
              hasSelection ? _itemName : 'Tap to search and select item...',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight:
                      hasSelection ? FontWeight.w600 : FontWeight.normal,
                  color: hasSelection ? colors.textPrimary : colors.textMuted),
            ),
          ),
        );
      },
    );
  }

  void _showItemPickerSheet(
    List<Map<String, dynamic>> items,
    FormFieldState<String> state, {
    required String activeBranchId,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _ItemPickerSheet(
        items: items,
        currentId: _itemId,
        itemType: _itemType,
        activeBranchId: activeBranchId,
        onSelect: (id, name, item) {
          setState(() {
            _itemId = id;
            _itemName = name;
            _unitCtrl.text = _itemType == 'ingredient'
                ? (item['unit'] ?? '').toString()
                : 'portion';
            _autoCalculateLoss(item);
          });
          state.didChange(id);
        },
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════
  //  WASTE REASON
  // ══════════════════════════════════════════════════════════════

  Widget _buildWasteReasonCard() {
    return _card(
      icon: Icons.quiz_outlined,
      title: 'Waste Reason',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _buildSelector(
                  label: 'Action Reason *',
                  value: _reason,
                  items: const [
                    'expired',
                    'spilled',
                    'damaged',
                    'overproduction',
                    'returned',
                    'quality',
                    'contamination',
                    'other'
                  ],
                  labelFn: _reasonLabel,
                  iconFn: _reasonIcon,
                  onChanged: (v) => setState(() => _reason = v),
                ),
              ),
              if (_reason != 'other') const SizedBox(width: 16),
              if (_reason != 'other') const Spacer(),
            ],
          ),
          if (_reason == 'other') ...[
            const SizedBox(height: 16),
            _textField(
              controller: _reasonNoteCtrl,
              label: 'Reason note (please specify) *',
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Required' : null,
            ),
          ],
        ],
      ),
    );
  }

  // ══════════════════════════════════════════════════════════════
  //  VALUE & CONTEXT (right column)
  // ══════════════════════════════════════════════════════════════

  Widget _buildValueAndContextCard() {
    final colors = context.appColors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(24),
        border:
            Border.all(color: colors.danger.withValues(alpha: 0.18), width: 1),
        boxShadow: colors.panelShadow(blur: 32, y: 12),
      ),
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.money_off_csred_rounded,
                  color: colors.danger, size: 22),
              const SizedBox(width: 10),
              Text('Value & Context',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: colors.textPrimary)),
            ],
          ),
          const SizedBox(height: 20),
          _textField(
            controller: _lossCtrl,
            label: 'Estimated Loss (QAR)*',
            prefixText: AppConstants.currencySymbol,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            validator: (v) {
              if (v == null || v.trim().isEmpty) return 'Required';
              final n = double.tryParse(v);
              if (n == null || n < 0) return 'Valid amount required';
              return null;
            },
          ),
          const SizedBox(height: 16),
          // Date/Time picker
          Container(
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border),
            ),
            child: ListTile(
              leading: Icon(Icons.event_outlined,
                  size: 20, color: colors.primary.withValues(alpha: 0.65)),
              title: Text('Waste date & time',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: colors.textPrimary)),
              subtitle: Text(
                intl.DateFormat('MMM dd, yyyy · hh:mm a').format(_wasteDate),
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
              trailing: IconButton(
                icon: Icon(Icons.edit_calendar_outlined,
                    color: colors.primary, size: 20),
                onPressed: _pickDateTime,
              ),
            ),
          ),
          const SizedBox(height: 16),
          _textField(
            controller: _notesCtrl,
            label: 'Additional Notes',
            maxLines: 3,
          ),
        ],
      ),
    );
  }

  Future<void> _pickDateTime() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _wasteDate,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (date == null) return;
    if (!mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_wasteDate),
    );
    if (time == null) return;
    setState(() {
      _wasteDate =
          DateTime(date.year, date.month, date.day, time.hour, time.minute);
    });
  }

  // ══════════════════════════════════════════════════════════════
  //  PHOTO PROOF (right column)
  // ══════════════════════════════════════════════════════════════

  Widget _buildPhotoProofCard() {
    final colors = context.appColors;
    return _card(
      icon: Icons.add_a_photo_outlined,
      title: 'Photo Proof',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Attaching photos of damaged or spilled items helps with record keeping and auditing.',
            style: TextStyle(fontSize: 12, color: colors.textMuted),
          ),
          const SizedBox(height: 12),
          if (_photos.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 24),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.border),
              ),
              child: Column(
                children: [
                  Icon(Icons.photo_library_outlined,
                      size: 32,
                      color: colors.textMuted.withValues(alpha: 0.65)),
                  const SizedBox(height: 8),
                  Text('No photos added',
                      style: TextStyle(color: colors.textMuted)),
                ],
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _photos.asMap().entries.map((entry) {
                final bytes = _photoBytes[entry.value.path];
                return Stack(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: colors.border),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: bytes == null || bytes.isEmpty
                            ? _photoFallback(colors)
                            : Image.memory(
                                bytes,
                                width: 80,
                                height: 80,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    _photoFallback(colors),
                              ),
                      ),
                    ),
                    Positioned(
                      top: -8,
                      right: -8,
                      child: IconButton(
                        onPressed: () => setState(() {
                          _photoBytes.remove(entry.value.path);
                          _photos.removeAt(entry.key);
                        }),
                        icon: Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colors.surface,
                          ),
                          child: Icon(
                            Icons.cancel,
                            color: colors.danger,
                            size: 20,
                          ),
                        ),
                        splashRadius: 16,
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _pickPhoto,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: const Text('Add Photo'),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.primary,
                side: BorderSide(color: colors.primary.withValues(alpha: 0.35)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickPhoto() async {
    if (_photos.length >= _maxPhotos) {
      _showError('You can attach up to $_maxPhotos photos per waste entry.');
      return;
    }
    final source = await showDialog<ImageSource>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Add Photo'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(dialogCtx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Gallery'),
              onTap: () => Navigator.pop(dialogCtx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;
    final picked = await _picker.pickImage(source: source, imageQuality: 70);
    if (picked != null && mounted) {
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      if (bytes.lengthInBytes > 10 * 1024 * 1024) {
        _showError('Photo is too large (max 10 MB).');
        return;
      }
      setState(() {
        _photos.add(picked);
        _photoBytes[picked.path] = bytes;
      });
    }
  }

  Widget _photoFallback(AppThemeColors colors) {
    return Container(
      width: 80,
      height: 80,
      color: colors.surfaceSubtle,
      child: Icon(Icons.broken_image_outlined, color: colors.textMuted),
    );
  }

  String _photoExtension(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'png';
    if (lower.endsWith('.webp')) return 'webp';
    return 'jpg';
  }

  String _contentTypeFor(String extension) {
    switch (extension) {
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      default:
        return 'image/jpeg';
    }
  }

  // ══════════════════════════════════════════════════════════════
  //  SHARED COMPONENTS
  // ══════════════════════════════════════════════════════════════

  Widget _card({
    required IconData icon,
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: colors.border, width: 1),
        boxShadow: colors.panelShadow(blur: 32, y: 12),
      ),
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: colors.primary, size: 22),
              const SizedBox(width: 10),
              Text(title,
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: colors.textPrimary,
                      letterSpacing: -0.3)),
              if (trailing != null) ...[const Spacer(), trailing],
            ],
          ),
          const SizedBox(height: 20),
          child,
        ],
      ),
    );
  }

  Widget _textField({
    required TextEditingController controller,
    required String label,
    String? prefixText,
    String? helperText,
    TextInputType? keyboardType,
    int maxLines = 1,
    String? Function(String?)? validator,
    ValueChanged<String>? onChanged,
  }) {
    final colors = context.appColors;
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      validator: validator,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        prefixText: prefixText,
        helperText: helperText,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: colors.primary, width: 2),
        ),
        filled: true,
        fillColor: colors.surfaceSubtle,
      ),
    );
  }

  Widget _buildSelector({
    required String label,
    required String value,
    required List<String> items,
    required String Function(String) labelFn,
    required IconData Function(String) iconFn,
    required void Function(String) onChanged,
  }) {
    IconData valueIcon = iconFn(value);
    final colors = context.appColors;

    return InkWell(
      onTap: () => _showPicker(label, value, items, labelFn, iconFn, onChanged),
      borderRadius: BorderRadius.circular(10),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          filled: true,
          fillColor: colors.surfaceSubtle,
          prefixIcon: Icon(valueIcon, size: 20, color: colors.primary),
          suffixIcon:
              Icon(Icons.keyboard_arrow_down_rounded, color: colors.textMuted),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: colors.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: colors.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: colors.primary, width: 1.5),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        child: Text(
          labelFn(value),
          style: TextStyle(fontSize: 14, color: colors.textPrimary),
        ),
      ),
    );
  }

  void _showPicker(
    String title,
    String current,
    List<String> items,
    String Function(String) labelFn,
    IconData Function(String) iconFn,
    void Function(String) onSelect,
  ) {
    showDialog(
      context: context,
      builder: (ctx) {
        final colors = ctx.appColors;
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: (MediaQuery.sizeOf(ctx).width - 64)
                .clamp(260.0, 400.0)
                .toDouble(),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: items.length,
              itemBuilder: (ctx, i) {
                final item = items[i];
                final selected = item == current;
                IconData itemIcon = iconFn(item);

                return ListTile(
                  onTap: () {
                    onSelect(item);
                    Navigator.pop(ctx);
                  },
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: colors.surfaceRaised,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: selected
                            ? colors.primary.withValues(alpha: 0.30)
                            : colors.border,
                      ),
                    ),
                    child: Icon(itemIcon,
                        size: 18,
                        color: selected ? colors.primary : colors.textMuted),
                  ),
                  title: Text(labelFn(item),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight:
                            selected ? FontWeight.bold : FontWeight.normal,
                        color: selected ? colors.primary : colors.textPrimary,
                      )),
                  trailing: selected
                      ? Icon(Icons.check_circle,
                          color: colors.primary, size: 20)
                      : null,
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            )
          ],
        );
      },
    );
  }

  // Same logic as before
  String _reasonLabel(String r) {
    switch (r) {
      case 'expired':
        return 'Expired';
      case 'spilled':
        return 'Spilled';
      case 'damaged':
        return 'Damaged';
      case 'overproduction':
        return 'Overproduction';
      case 'returned':
        return 'Returned';
      case 'quality':
        return 'Quality Issue';
      case 'contamination':
        return 'Contamination';
      case 'other':
        return 'Other';
      default:
        return r;
    }
  }

  IconData _reasonIcon(String r) {
    switch (r) {
      case 'expired':
        return Icons.history_toggle_off;
      case 'spilled':
        return Icons.water_drop_outlined;
      case 'damaged':
        return Icons.broken_image_outlined;
      case 'overproduction':
        return Icons.trending_up;
      case 'returned':
        return Icons.keyboard_return;
      case 'quality':
        return Icons.high_quality;
      case 'contamination':
        return Icons.warning_amber_rounded;
      case 'other':
        return Icons.category_outlined;
      default:
        return Icons.label_outline;
    }
  }
}

// ── Item Picker Sheet (matches original implementation but styled) ──

class _ItemPickerSheet extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final String? currentId;
  final String itemType;
  final String activeBranchId;
  final Function(String, String, Map<String, dynamic>) onSelect;

  const _ItemPickerSheet({
    required this.items,
    required this.currentId,
    required this.itemType,
    required this.activeBranchId,
    required this.onSelect,
  });

  @override
  State<_ItemPickerSheet> createState() => _ItemPickerSheetState();
}

class _ItemPickerSheetState extends State<_ItemPickerSheet> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final filtered = widget.items.where((i) {
      final name = (i['name'] ?? '').toString().toLowerCase();
      final idText = (i['id'] ?? '').toString().toLowerCase();
      return name.contains(_search.toLowerCase()) ||
          idText.contains(_search.toLowerCase());
    }).toList();

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Container(
          height: MediaQuery.of(context).size.height * 0.7,
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: 'Search items...',
                      prefixIcon: const Icon(Icons.search),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                      filled: true,
                      fillColor: colors.surfaceSubtle,
                      contentPadding: EdgeInsets.zero,
                    ),
                    onChanged: (v) => setState(() => _search = v),
                  ),
                ),
                const SizedBox(width: 12),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final item = filtered[i];
                final id = item['id'].toString();
                final name = item['name']?.toString() ?? 'Unnamed';
                final isSelected = widget.currentId == id;
                return ListTile(
                  selected: isSelected,
                  selectedTileColor: colors.primary.withValues(alpha: 0.10),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
                  title: Text(name,
                      style: TextStyle(
                        fontWeight:
                            isSelected ? FontWeight.bold : FontWeight.w500,
                        color: isSelected ? colors.primary : colors.textPrimary,
                      )),
                  subtitle: Text(
                      widget.itemType == 'ingredient'
                          ? () {
                              final rawStocks = item['branchStocks'];
                              final branchStock = (rawStocks is Map &&
                                      widget.activeBranchId.isNotEmpty)
                                  ? rawStocks[widget.activeBranchId]
                                  : item['currentStock'];
                              final stockVal = branchStock is num
                                  ? branchStock.toDouble().toStringAsFixed(2)
                                  : (branchStock?.toString() ?? '0');
                              return 'Stock: $stockVal ${item['unit'] ?? ''} | Cost: QAR ${item['costPerUnit'] ?? 0}';
                            }()
                          : () {
                              final cogs = item['dishCost'] ??
                                  item['recipeCost'] ??
                                  item['cost'];
                              return cogs is num && cogs > 0
                                  ? 'COGS: QAR ${cogs.toStringAsFixed(2)} | Price: QAR ${item['price'] ?? 0}'
                                  : 'Price: QAR ${item['price'] ?? 0}';
                            }(),
                      style: TextStyle(color: colors.textMuted, fontSize: 13)),
                  trailing: isSelected
                      ? Icon(Icons.check, color: colors.primary)
                      : Icon(Icons.chevron_right, color: colors.textMuted),
                  onTap: () {
                    widget.onSelect(id, name, item);
                    Navigator.pop(context);
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
  ),
);
  }
}
