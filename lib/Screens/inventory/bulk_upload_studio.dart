import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../services/inventory/bulk_import_image_uploader.dart';
import '../../services/inventory/bulk_import_models.dart';
import '../../services/inventory/bulk_import_service.dart';
import '../../services/inventory/bulk_upload_sample_builder.dart';
import '../core/ConnectionUtils.dart';

Future<BulkImportCommitResult?> showBulkUploadStudio(
  BuildContext context, {
  required BulkImportService service,
  required List<String> availableBranchIds,
  required Map<String, String> branchNames,
}) {
  return showGeneralDialog<BulkImportCommitResult>(
    context: context,
    barrierDismissible: false,
    barrierLabel: 'Bulk Upload Studio',
    pageBuilder: (context, anim1, anim2) {
      return _BulkUploadStudioDialog(
        service: service,
        availableBranchIds: availableBranchIds,
        branchNames: branchNames,
      );
    },
  );
}

class _BulkUploadStudioDialog extends StatefulWidget {
  final BulkImportService service;
  final List<String> availableBranchIds;
  final Map<String, String> branchNames;

  const _BulkUploadStudioDialog({
    required this.service,
    required this.availableBranchIds,
    required this.branchNames,
  });

  @override
  State<_BulkUploadStudioDialog> createState() => _BulkUploadStudioDialogState();
}

class _BulkUploadStudioDialogState extends State<_BulkUploadStudioDialog> {
  int _currentStep = 0; // 0: Select, 1: Preview, 2: Done
  final Set<String> _selectedBranchIds = {};
  final List<String> _branchIds = [];
  final Map<String, String> _branchNames = {};

  String? _fileName;
  Uint8List? _fileBytes;
  final List<BulkImportPickedImage> _pickedImages = [];

  BulkImportSessionPreview? _sessionPreview;
  BulkImportCommitResult? _commitResult;

  bool _busy = false;
  bool _overwriteExisting = true;
  String _progressMessage = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _branchIds.addAll(widget.availableBranchIds);
    _branchNames.addAll(widget.branchNames);
    if (_branchIds.isNotEmpty) {
      _selectedBranchIds.addAll(_branchIds);
    } else {
      _loadBranches();
    }
  }

  Future<void> _loadBranches() async {
    try {
      final snap = await FirebaseFirestore.instance.collection('Branch').get();
      if (!mounted) return;
      if (snap.docs.isNotEmpty) {
        setState(() {
          for (final doc in snap.docs) {
            final data = doc.data();
            final name = (data['branch_name'] ?? data['name'] ?? doc.id).toString();
            if (!_branchIds.contains(doc.id)) {
              _branchIds.add(doc.id);
              _branchNames[doc.id] = name;
            }
          }
          if (_selectedBranchIds.isEmpty) {
            _selectedBranchIds.addAll(_branchIds);
          }
        });
      } else {
        setState(() {
          _branchIds.add('main_branch');
          _branchNames['main_branch'] = 'Main Branch';
          _selectedBranchIds.add('main_branch');
        });
      }
    } catch (e) {
      debugPrint('Could not fetch branches for bulk upload: $e');
      if (mounted && _branchIds.isEmpty) {
        setState(() {
          _branchIds.add('main_branch');
          _branchNames['main_branch'] = 'Main Branch';
          _selectedBranchIds.add('main_branch');
        });
      }
    }
  }

  Future<void> _downloadSampleWorkbook() async {
    _setBusy(true, 'Preparing multi-sheet sample Excel...');
    try {
      final bytes = await BulkUploadSampleBuilder.buildSampleWorkbookBytes();
      await FileSaver.instance.saveFile(
        name: 'zayka_bulk_upload_template',
        bytes: bytes,
        fileExtension: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );
      _setProgress('Sample workbook downloaded successfully.');
    } catch (e) {
      _setError('Failed to download template: $e');
    } finally {
      _setBusy(false, '');
    }
  }

  Future<void> _downloadRecipeSampleWorkbook() async {
    _setBusy(true, 'Preparing dedicated Recipe template Excel...');
    try {
      final bytes = await BulkUploadSampleBuilder.buildRecipeSampleWorkbookBytes();
      await FileSaver.instance.saveFile(
        name: 'zayka_recipe_upload_template',
        bytes: bytes,
        fileExtension: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );
      _setProgress('Recipe sample workbook downloaded successfully.');
    } catch (e) {
      _setError('Failed to download recipe template: $e');
    } finally {
      _setBusy(false, '');
    }
  }

  Future<void> _pickSpreadsheet() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['zip', 'csv', 'xlsx', 'xls'],
        withData: true,
      );
      if (res == null || res.files.isEmpty) return;

      final file = res.files.first;
      if (file.bytes == null) {
        _setError('Could not read file data.');
        return;
      }

      setState(() {
        _fileName = file.name;
        _fileBytes = file.bytes;
        _sessionPreview = null;
        _error = null;
      });

      await _generatePreview();
    } catch (e) {
      _setError('Error picking spreadsheet: $e');
    }
  }

  Future<void> _pickImages() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: true,
        withData: true,
      );
      if (res == null || res.files.isEmpty) return;

      final newImages = <BulkImportPickedImage>[];
      for (final f in res.files) {
        if (f.bytes != null) {
          final clean = BulkImportImageUploader.normalizeName(f.name);
          newImages.add(BulkImportPickedImage(
            fileName: f.name,
            cleanName: clean,
            bytes: f.bytes!,
          ));
        }
      }

      setState(() {
        _pickedImages.addAll(newImages);
      });

      if (_fileBytes != null) {
        await _generatePreview();
      }
    } catch (e) {
      _setError('Error picking image files: $e');
    }
  }

  Future<void> _generatePreview() async {
    if (_fileBytes == null || _fileName == null) {
      _setError('Please select an Excel or ZIP file to import first.');
      return;
    }
    if (_selectedBranchIds.isEmpty) {
      if (_branchIds.isNotEmpty) {
        setState(() {
          _selectedBranchIds.addAll(_branchIds);
        });
      } else {
        _setError('Select at least one branch before parsing.');
        return;
      }
    }

    _setBusy(true, 'Parsing spreadsheet and cross-referencing data...');
    try {
      final session = await widget.service.previewImportSession(
        sessionId: DateTime.now().millisecondsSinceEpoch.toString(),
        branchIds: _selectedBranchIds.toList(),
        fileName: _fileName!,
        bytes: _fileBytes!,
        pickedImages: _pickedImages,
        onProgress: _setProgress,
      );

      setState(() {
        _sessionPreview = session;
        _currentStep = 1;
        _error = null;
      });
    } on OfflineOperationException catch (e) {
      _setError(e.message);
    } on FormatException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError('Validation error: $e');
    } finally {
      _setBusy(false, '');
    }
  }

  Future<void> _confirmAndCommit({
    bool skipErrors = false,
    bool? overwriteExisting,
    bool skipExisting = false,
  }) async {
    if (_sessionPreview == null) return;
    if (!skipErrors && !_sessionPreview!.canCommit) return;
    if (skipErrors && !_sessionPreview!.canCommitAny) return;

    final shouldOverwrite = overwriteExisting ?? _overwriteExisting;
    if (shouldOverwrite) {
      setState(() => _overwriteExisting = true);
    } else {
      setState(() => _overwriteExisting = false);
    }

    final targetCount = skipExisting
        ? _sessionPreview!.totalCreateRows
        : _sessionPreview!.totalValidRows;

    final actionMsg = skipErrors
        ? (skipExisting
            ? 'Committing $targetCount new rows (skipping existing and ${_sessionPreview!.totalErrorRows} error rows)...'
            : (shouldOverwrite
                ? 'Syncing & committing ${_sessionPreview!.totalValidRows} valid rows (skipping ${_sessionPreview!.totalErrorRows} error rows)...'
                : 'Safe-merging ${_sessionPreview!.totalValidRows} valid rows (preserving existing prices)...'))
        : (skipExisting
            ? 'Committing $targetCount new items (skipping existing)...'
            : (shouldOverwrite
                ? 'Syncing & committing all ${_sessionPreview!.totalValidRows} import items...'
                : 'Safe-merging all ${_sessionPreview!.totalValidRows} import items (preserving existing prices)...'));

    _setBusy(true, actionMsg);
    try {
      final res = await widget.service.commitImportSession(
        session: _sessionPreview!,
        onProgress: _setProgress,
        skipErrors: skipErrors,
        overwriteExisting: shouldOverwrite,
        skipExisting: skipExisting,
      );

      setState(() {
        _commitResult = res;
        _currentStep = 2;
        _error = null;
      });
    } on OfflineOperationException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError('Import failed: $e');
    } finally {
      _setBusy(false, '');
    }
  }

  void _setBusy(bool busy, String message) {
    if (!mounted) return;
    setState(() {
      _busy = busy;
      _progressMessage = message;
      if (busy) _error = null;
    });
  }

  void _setProgress(String message) {
    if (!mounted) return;
    setState(() => _progressMessage = message);
  }

  void _setError(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _busy = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final screenSize = MediaQuery.of(context).size;
    final isMobile = screenSize.width < 700;

    return Scaffold(
      backgroundColor: Colors.black.withOpacity(0.4),
      body: Center(
        child: Container(
          width: isMobile ? screenSize.width * 0.95 : (screenSize.width > 1100 ? 1040 : screenSize.width * 0.9),
          height: isMobile ? screenSize.height * 0.92 : (screenSize.height > 800 ? 760 : screenSize.height * 0.88),
          margin: EdgeInsets.all(isMobile ? 8 : 24),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(isMobile ? 14 : 20),
            boxShadow: const [
              BoxShadow(color: Colors.black26, blurRadius: 24, offset: Offset(0, 10))
            ],
          ),
          child: Column(
            children: [
              _buildHeader(theme),
              _buildStepper(theme),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
                  child: _busy
                      ? _buildBusyView(theme)
                      : _currentStep == 0
                          ? _buildStepSelect(theme)
                          : _currentStep == 1
                              ? _buildStepPreview(theme)
                              : _buildStepDone(theme),
                ),
              ),
              _buildFooter(theme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(28, 20, 28, 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withOpacity(0.2),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withOpacity(0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.cloud_upload_rounded, color: theme.colorScheme.primary, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Bulk Upload Studio',
                  style: GoogleFonts.outfit(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                Text(
                  'Import Staff, Ingredients, Recipes & Menu Items across selected branches.',
                  style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(_commitResult),
            icon: const Icon(Icons.close_rounded),
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }

  Widget _buildStepper(ThemeData theme) {
    final steps = ['1. Select & Branch', '2. Validate & Preview', '3. Import Complete'];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.3),
        border: Border(bottom: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        children: List.generate(steps.length, (idx) {
          final isSelected = _currentStep == idx;
          final isDone = _currentStep > idx;
          return Expanded(
            child: Row(
              children: [
                CircleAvatar(
                  radius: 12,
                  backgroundColor: isDone
                      ? Colors.green
                      : isSelected
                          ? theme.colorScheme.primary
                          : theme.disabledColor,
                  foregroundColor: Colors.white,
                  child: isDone
                      ? const Icon(Icons.check, size: 14)
                      : Text('${idx + 1}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
                const SizedBox(width: 8),
                Text(
                  steps[idx],
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    color: isSelected ? theme.colorScheme.primary : theme.colorScheme.onSurface,
                  ),
                ),
                if (idx < steps.length - 1)
                  const Expanded(child: Divider(indent: 12, endIndent: 12)),
              ],
            ),
          );
        }),
      ),
    );
  }

  Widget _buildStepSelect(ThemeData theme) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Branch selector header
          Row(
            children: [
              Text(
                'Select Target Branches (${_selectedBranchIds.length}/${_branchIds.length})',
                style: TextStyle(fontWeight: FontWeight.bold, color: theme.colorScheme.primary),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () {
                  setState(() {
                    _selectedBranchIds.addAll(_branchIds);
                  });
                },
                icon: const Icon(Icons.select_all_rounded, size: 16),
                label: const Text('Select All', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 4),
              TextButton.icon(
                onPressed: () {
                  setState(() {
                    if (_branchIds.isNotEmpty) {
                      _selectedBranchIds.clear();
                      _selectedBranchIds.add(_branchIds.first);
                    }
                  });
                },
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Reset', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _branchIds.map((bId) {
              final bName = _branchNames[bId] ?? bId;
              final isSel = _selectedBranchIds.contains(bId);
              return FilterChip(
                label: Text(bName),
                selected: isSel,
                selectedColor: theme.colorScheme.primaryContainer,
                checkmarkColor: theme.colorScheme.primary,
                onSelected: (val) {
                  setState(() {
                    if (val) {
                      _selectedBranchIds.add(bId);
                    } else if (_selectedBranchIds.length > 1) {
                      _selectedBranchIds.remove(bId);
                    }
                  });
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 24),

          // File upload drop-zone
          InkWell(
            onTap: _pickSpreadsheet,
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                border: Border.all(
                  color: _fileBytes != null ? Colors.green.shade400 : theme.colorScheme.primary.withOpacity(0.4),
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(16),
                color: _fileBytes != null ? Colors.green.withOpacity(0.04) : theme.colorScheme.primary.withOpacity(0.04),
              ),
              child: Column(
                children: [
                  Icon(
                    _fileBytes != null ? Icons.task_alt_rounded : Icons.folder_zip_rounded,
                    size: 48,
                    color: _fileBytes != null ? Colors.green : theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _fileName == null ? 'Click to Choose Import File (.zip, .xlsx, .csv)' : _fileName!,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _fileBytes != null
                        ? '${(_fileBytes!.lengthInBytes / 1024).toStringAsFixed(1)} KB • File loaded and ready for validation'
                        : 'For text-only, upload an Excel file. To include images, upload a ZIP containing the Excel file + Images.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: _fileBytes != null ? Colors.green.shade700 : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_fileBytes != null) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _busy ? null : _generatePreview,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('Analyze & Proceed to Preview →', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            ),
          ],
          const SizedBox(height: 16),

          // Action strip: Template & Upload Images
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _downloadSampleWorkbook,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text('Download Multi-Sheet Demo Template'),
              ),
              OutlinedButton.icon(
                onPressed: _downloadRecipeSampleWorkbook,
                icon: const Icon(Icons.menu_book_rounded, size: 18),
                label: const Text('Download Recipe Demo (Steps & Qty)'),
              ),
              // Fallback image picker for those who don't want to use ZIP
              TextButton.icon(
                onPressed: _pickImages,
                icon: const Icon(Icons.add_a_photo_outlined, size: 18),
                label: Text(
                  _pickedImages.isEmpty ? 'Attach Extra Images (Optional)' : '${_pickedImages.length} Images Attached',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),

          if (_error != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.red.withOpacity(0.3)),
              ),
              child: Text(_error!, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStepPreview(ThemeData theme) {
    final preview = _sessionPreview!;
    final totalValid = preview.totalValidRows;
    final totalCreate = preview.totalCreateRows;
    final totalUpdate = preview.totalUpdateRows;
    final totalError = preview.totalErrorRows;
    final totalWarn = preview.totalWarningRows;

    return DefaultTabController(
      length: preview.entityPreviews.length,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Summary chips
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              Chip(
                avatar: const Icon(Icons.check_circle, color: Colors.green, size: 18),
                label: Text('$totalValid Valid Rows', style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
              if (totalCreate > 0)
                Chip(
                  avatar: const Icon(Icons.add_circle_outline, color: Colors.teal, size: 18),
                  label: Text('$totalCreate New', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.teal)),
                ),
              if (totalUpdate > 0)
                Chip(
                  avatar: const Icon(Icons.published_with_changes_rounded, color: Colors.indigo, size: 18),
                  label: Text('$totalUpdate Existing', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.indigo)),
                ),
              if (totalError > 0)
                Chip(
                  avatar: const Icon(Icons.cancel, color: Colors.red, size: 18),
                  label: Text('$totalError Blocking Errors', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
                ),
              if (totalWarn > 0)
                Chip(
                  avatar: const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 18),
                  label: Text('$totalWarn Warnings', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.orange)),
                ),
              Chip(
                avatar: const Icon(Icons.image, color: Colors.blue, size: 18),
                label: Text('${_pickedImages.length} Image Files Matched'),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Overwrite Mode Interactive Banner
          if (totalUpdate > 0)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: _overwriteExisting ? Colors.indigo.withOpacity(0.08) : Colors.teal.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _overwriteExisting ? Colors.indigo.withOpacity(0.35) : Colors.teal.withOpacity(0.35),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _overwriteExisting ? Icons.published_with_changes_rounded : Icons.shield_outlined,
                    color: _overwriteExisting ? Colors.indigo.shade700 : Colors.teal.shade700,
                    size: 26,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _overwriteExisting
                              ? 'Smart Sync Mode Active ($totalUpdate existing items will update with new Excel data)'
                              : 'Safe Merge Mode Active ($totalUpdate existing items will be enriched with missing Arabic names & images)',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: _overwriteExisting ? Colors.indigo.shade900 : Colors.teal.shade900,
                            fontSize: 13,
                          ),
                        ),
                        Text(
                          _overwriteExisting
                              ? 'Arabic names, photos, recipes, and prices will sync. Custom modifiers, channel prices, and unprovided fields are safely preserved.'
                              : 'Existing items receive missing Arabic names, descriptions, and images from the file. Existing prices will NOT be modified.',
                          style: TextStyle(
                            color: _overwriteExisting ? Colors.indigo.shade700 : Colors.teal.shade700,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: _overwriteExisting,
                    onChanged: (val) => setState(() => _overwriteExisting = val),
                    activeColor: Colors.indigo,
                  ),
                ],
              ),
            ),

          if (_error != null) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.red.withOpacity(0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded, color: Colors.red),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(_error!, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            ),
          ],

          // Guidance Banner
          if (totalError > 0)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.amber.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade400),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Colors.amber.shade900),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$totalError row(s) contain validation errors. You can click "Import Valid Rows Only" below to proceed with the $totalValid valid rows, or click "Back to File" to edit your Excel file and re-upload.',
                      style: TextStyle(color: Colors.brown.shade900, fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
            )
          else
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.green.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.green.shade400),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_rounded, color: Colors.green.shade800),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'All $totalValid row(s) passed validation and are ready to commit!',
                      style: TextStyle(color: Colors.green.shade900, fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
            ),

          // Tabs
          TabBar(
            isScrollable: true,
            tabs: preview.entityPreviews.keys.map((type) {
              final ep = preview.entityPreviews[type]!;
              return Tab(
                text: '${type.displayName} (${ep.validRows}/${ep.totalRows})',
              );
            }).toList(),
          ),
          const SizedBox(height: 8),

          Expanded(
            child: TabBarView(
              children: preview.entityPreviews.keys.map((type) {
                final ep = preview.entityPreviews[type]!;
                return ListView.builder(
                  itemCount: ep.rows.length,
                  itemBuilder: (ctx, idx) {
                    final r = ep.rows[idx];
                    return Card(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      child: ListTile(
                        dense: true,
                        leading: CircleAvatar(
                          radius: 13,
                          backgroundColor: r.hasBlockingErrors
                              ? Colors.red.withOpacity(0.15)
                              : Colors.green.withOpacity(0.15),
                          child: Icon(
                            r.hasBlockingErrors
                                ? Icons.close_rounded
                                : Icons.check_rounded,
                            size: 15,
                            color: r.hasBlockingErrors
                                ? Colors.red.shade700
                                : Colors.green.shade700,
                          ),
                        ),
                        title: Text(
                          'Row ${r.rowNumber}: ${r.displayName}',
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              r.canCommit
                                  ? (r.action == 'update'
                                      ? '✓ Ready to update existing record'
                                      : '✓ Ready to create new record')
                                  : '✕ Blocked by validation error',
                              style: TextStyle(
                                color: r.canCommit ? Colors.green.shade700 : Colors.red.shade700,
                                fontWeight: FontWeight.w500,
                                fontSize: 12,
                              ),
                            ),
                            ...r.issues.map((i) {
                              return Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  '• [${i.field}] ${i.message}',
                                  style: TextStyle(
                                    color: i.isError
                                        ? Colors.red.shade700
                                        : (i.isWarning ? Colors.orange.shade800 : Colors.blueGrey),
                                    fontSize: 11,
                                  ),
                                ),
                              );
                            }),
                          ],
                        ),

                      ),
                    );
                  },
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepDone(ThemeData theme) {
    final res = _commitResult!;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.check_circle_outline_rounded, size: 72, color: Colors.green),
          const SizedBox(height: 16),
          Text('Import Completed Successfully!', style: GoogleFonts.outfit(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(20),
            constraints: const BoxConstraints(maxWidth: 480),
            width: double.infinity,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.4),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                if (res.staffCreated > 0 || res.staffUpdated > 0)
                  _resultRow('Staff / Employees', '${res.staffCreated} created, ${res.staffUpdated} updated'),
                if (res.ingredientsCreated > 0 || res.ingredientsUpdated > 0)
                  _resultRow('Ingredients', '${res.ingredientsCreated} created, ${res.ingredientsUpdated} updated'),
                if (res.recipesCreated > 0 || res.recipesUpdated > 0)
                  _resultRow('Recipes', '${res.recipesCreated} created, ${res.recipesUpdated} updated'),
                if (res.menuItemsCreated > 0 || res.menuItemsUpdated > 0)
                  _resultRow('Menu Items', '${res.menuItemsCreated} created, ${res.menuItemsUpdated} updated'),
                if (res.categoriesCreated > 0)
                  _resultRow('Categories', '${res.categoriesCreated} auto-created'),
                if (res.stockMovementsCreated > 0)
                  _resultRow('Stock Movement Ledger', '${res.stockMovementsCreated} audit entries logged'),
                if (res.imagesUploaded > 0)
                  _resultRow('Images Uploaded', '${res.imagesUploaded} files saved to Firebase Storage'),
                if (res.totalSkipped > 0)
                  _resultRow('Skipped (Error Rows)', '${res.totalSkipped} row(s) skipped'),
                if (res.totalFailed > 0)
                  _resultRow('Failed Writes', '${res.totalFailed} row(s) failed'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
          Text(value),
        ],
      ),
    );
  }

  Widget _buildBusyView(ThemeData theme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 20),
          Text(_progressMessage, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildFooter(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Left action
          if (_currentStep == 0)
            TextButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(_commitResult),
              child: const Text('Cancel'),
            )
          else if (_currentStep == 1)
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => setState(() => _currentStep = 0),
                  icon: const Icon(Icons.arrow_back_rounded, size: 18),
                  label: const Text('Back to File'),
                ),
                const SizedBox(width: 12),
                TextButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(_commitResult),
                  child: const Text('Cancel'),
                ),
              ],
            )
          else
            const SizedBox.shrink(),

          // Right action
          if (_currentStep == 0) ...[
            if (_fileBytes != null)
              FilledButton.icon(
                onPressed: _busy ? null : _generatePreview,
                icon: const Icon(Icons.arrow_forward_rounded),
                label: const Text('Analyze & Proceed to Preview →'),
              ),
          ] else if (_currentStep == 1) ...[
            if (_sessionPreview != null) ...[
              if (_sessionPreview!.canCommitAny) ...[
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // Dedicated Sync / Overwrite Existing Button
                    if (_sessionPreview!.totalUpdateRows > 0) ...[
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _confirmAndCommit(
                                  skipErrors: !_sessionPreview!.canCommit,
                                  overwriteExisting: true,
                                  skipExisting: false,
                                ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.indigo.shade800,
                          side: BorderSide(
                            color: Colors.indigo.shade300,
                            width: 1.5,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        icon: const Icon(Icons.published_with_changes_rounded, size: 18),
                        label: Text('Sync & Update (${_sessionPreview!.totalUpdateRows} Items)'),
                      ),
                      if (_sessionPreview!.totalCreateRows > 0)
                        TextButton.icon(
                          onPressed: _busy
                              ? null
                              : () => _confirmAndCommit(
                                    skipErrors: !_sessionPreview!.canCommit,
                                    overwriteExisting: false,
                                    skipExisting: true,
                                  ),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.teal.shade800,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          ),
                          icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                          label: Text('Skip Existing (${_sessionPreview!.totalCreateRows} New Only)'),
                        ),
                    ],

                    // Primary Action Button
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _confirmAndCommit(
                                skipErrors: !_sessionPreview!.canCommit,
                                overwriteExisting: _overwriteExisting,
                                skipExisting: false,
                              ),
                      style: FilledButton.styleFrom(
                        backgroundColor: !_sessionPreview!.canCommit
                            ? Colors.amber.shade800
                            : (_overwriteExisting ? Colors.indigo.shade700 : Colors.teal.shade700),
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      icon: Icon(
                        _overwriteExisting ? Icons.rocket_launch_rounded : Icons.check_circle_outline_rounded,
                        size: 18,
                      ),
                      label: Text(
                        !_sessionPreview!.canCommit
                            ? (_overwriteExisting
                                ? 'Sync & Import ${_sessionPreview!.totalValidRows} Valid Rows'
                                : 'Safe-Merge ${_sessionPreview!.totalValidRows} Valid Rows')
                            : (_overwriteExisting
                                ? 'Confirm & Sync All (${_sessionPreview!.totalValidRows} Items)'
                                : 'Confirm & Safe-Merge All (${_sessionPreview!.totalValidRows} Items)'),
                      ),
                    ),
                  ],
                ),
              ] else
                FilledButton.icon(
                  onPressed: null,
                  icon: const Icon(Icons.block_rounded),
                  label: const Text('No Valid Rows (Fix Errors First)'),
                ),
            ],
          ] else ...[
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(_commitResult),
              icon: const Icon(Icons.done_all_rounded),
              label: const Text('Done'),
            ),
          ],
        ],
      ),
    );
  }
}
